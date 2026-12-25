/**
 * 共享本地媒体流服务。
 * 在 127.0.0.1 上同时提供两类源：
 *  - proxy：转发带鉴权的 WebDAV Range 请求（在线直连）；
 *  - file ：读取本地文件（含转码中仍在增长的文件）。
 * 进程内只绑定一次端口，供 Video / AVPlayer / FFmpeg 共同读取。
 */

import { fileIo } from '@kit.CoreFileKit';
import { socket } from '@kit.NetworkKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { CloudAccount, CloudFile, createEmptyAccount } from '../model/Models';
import { CloudService } from './CloudService';
import { AdaptiveRangePolicy } from './AdaptiveRangePolicy';
import { HttpBinaryResult, HttpService } from './HttpService';
import { MediaDiagnostics } from './MediaDiagnostics';

/** 内存滚动预取窗口（仅 proxy 使用） */
class ProxyWindow {
  /** data[0] 对应的绝对偏移；-1 表示空 */
  start: number = -1;
  data: ArrayBuffer = new ArrayBuffer(0);
}

/** 已注册的流源 */
export interface StreamEntry {
  token: string;
  /** 'proxy' | 'file' */
  kind: string;
  url: string;
  account: CloudAccount;
  path: string;
  mimeType: string;
  fileSize: number;
  growing: boolean;
  done: boolean;
  failed: boolean;
  /** 内存预取窗口 */
  window: ProxyWindow;
  /** 动态窗口大小（2MB–16MB） */
  windowSize: number;
  /** 上次发送到的绝对偏移，用于判断“连续续播” */
  lastServedEnd: number;
  /** 是否正在填充窗口（per-token 串行锁） */
  fillBusy: boolean;
  /** 等待填充完成的回调 */
  fillWaiters: (() => void)[];
  /** 是否已释放 */
  released: boolean;
  /** 上次窗口填充使用的并行连接数 */
  lastFillConnections: number;
  /** 上次窗口填充耗时（ms） */
  lastFillElapsedMs: number;
  /** 上次填充分段字节数 */
  lastFillBytes: number;
  /** 该 token 共享的 rcp 会话池 */
  sessions: rcp.Session[];
  sessionIndex: number;
  /** 1MB 块缓存 */
  blockCache: Map<number, ArrayBuffer>;
  blockOrder: number[];
  cacheBytes: number;
  inFlightBlocks: Map<number, BlockTask>;
  readAheadBytes: number;
  cacheHits: number;
  cacheMisses: number;
  blockBytes: number;
  downloadChunkBytes: number;
  cacheLimitBytes: number;
  maxConcurrentRanges: number;
  inFlightChunks: Map<number, ChunkTask>;
  etag: string;
  playerRangeRequests: number;
  sentBytes: number;
  pinnedBlock: number;
  blockRetries: number;
  requestGeneration: number;
  lastRequestStart: number;
  chunkThroughput: number;
  chunkSamples: number;
  cacheEpoch: number;
  acceptPlayerStats: boolean;
  fastInFlight: number;
  taskSeq: number;
  firstByteLatencyMs: number;
  lastSendAt: number;
  pushState: string;
}

interface BlockTask {
  id: number;
  promise: Promise<ArrayBuffer | null>;
}

interface ChunkTask {
  id: number;
  promise: Promise<void>;
}

/** 推流送达诊断 */
export interface StreamDeliveryDiag {
  pushState: string;
  playerRangeRequests: number;
  sentBytes: number;
  blockRetries: number;
  cacheHits: number;
  firstByteLatencyMs: number;
  lastSendAt: number;
  lastServedEnd: number;
  blockBytes: number;
  downloadChunkBytes: number;
  cacheLimitBytes: number;
  maxConcurrentRanges: number;
}

/** 代理 Range 调优 */
export interface StreamTuning {
  blockBytes: number;
  downloadChunkBytes: number;
  cacheLimitBytes: number;
  readAheadBytes: number;
  maxConcurrentRanges: number;
}

/** 窗口诊断快照（自检使用） */
export interface StreamDiag {
  windowSize: number;
  windowBytes: number;
  connections: number;
  elapsedMs: number;
  bytesPerSec: number;
}

/** 注册结果 */
export interface StreamSource {
  url: string;
  token: string;
}

/** 解析后的 Range */
interface StreamRange {
  start: number;
  end: number;
  hasRange: boolean;
}

/** 一次预取结果 */
interface ProxyRangeResult {
  start: number;
  end: number;
  contentStart: number;
  code: number;
  body: ArrayBuffer | undefined;
  elapsedMs: number;
}

/** 共享流服务 */
export class MediaStreamServer {
  private static instance: MediaStreamServer = new MediaStreamServer();
  private static readonly CHUNK: number = 1024 * 1024;
  private static readonly SEND_CHUNK: number = 64 * 1024;
  private static readonly RANGE_CHUNK: number = 2 * 1024 * 1024;
  private static readonly WAIT_TIMEOUT: number = 20000;
  private static readonly WINDOW_MIN: number = 2 * 1024 * 1024;
  /** 首包小窗：首帧前先取小窗口以尽快出画面，发送后增至 WINDOW_MIN */
  private static readonly FIRST_WINDOW: number = 512 * 1024;
  private static readonly WINDOW_MAX: number = 16 * 1024 * 1024;
  private static readonly WINDOW_GROW: number = 2;
  private static readonly GLOBAL_WINDOW_LIMIT: number = 32 * 1024 * 1024;
  /** 代理块缓存：1MB 块，每 token 16MB */
  private static readonly BLOCK_BYTES: number = 1024 * 1024;
  private static readonly CACHE_LIMIT_BYTES: number = 16 * 1024 * 1024;
  private static readonly DEFAULT_READ_AHEAD: number = 8 * 1024 * 1024;
  private static readonly DEFAULT_CHUNK_BYTES: number = 4 * 1024 * 1024;
  private server: socket.TCPSocketServer | null = null;
  private connections: socket.TCPSocketConnection[] = [];
  private port: number = 0;
  private starting: Promise<number> | null = null;
  private entries: Map<string, StreamEntry> = new Map();
  private counter: number = 0;
  /** 各 token 窗口内存总字节 */
  private liveWindowBytes: number = 0;

  /** 单例 */
  static shared(): MediaStreamServer {
    return MediaStreamServer.instance;
  }

  /** 当前端口（0 表示未启动） */
  currentPort(): number {
    return this.port;
  }

  /** 缓存命中数 */
  cacheHitsOf(token: string): number {
    const entry: StreamEntry | undefined = this.entries.get(token);
    return entry === undefined ? 0 : entry.cacheHits;
  }

  /** 窗口诊断快照（自检使用） */
  /** 结束 probe 干扰，开始统计 AVPlayer 请求 */
  resetDeliveryStats(token: string): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined) {
      return;
    }
    entry.playerRangeRequests = 0;
    entry.sentBytes = 0;
    entry.firstByteLatencyMs = -1;
    entry.lastSendAt = 0;
    entry.pushState = 'idle';
    entry.acceptPlayerStats = true;
  }

  /** 推流送达诊断 */
  deliveryOf(token: string): StreamDeliveryDiag {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined) {
      return {
        pushState: 'failed', playerRangeRequests: 0, sentBytes: 0, cacheHits: 0,
        blockRetries: 0, firstByteLatencyMs: -1, lastSendAt: 0, lastServedEnd: -1,
        blockBytes: 0, downloadChunkBytes: 0, cacheLimitBytes: 0, maxConcurrentRanges: 0
      };
    }
    return {
      pushState: entry.pushState,
      playerRangeRequests: entry.playerRangeRequests,
      sentBytes: entry.sentBytes,
      cacheHits: entry.cacheHits,
      blockRetries: entry.blockRetries,
      firstByteLatencyMs: entry.firstByteLatencyMs,
      lastSendAt: entry.lastSendAt,
      lastServedEnd: entry.lastServedEnd,
      blockBytes: entry.blockBytes,
      downloadChunkBytes: entry.downloadChunkBytes,
      cacheLimitBytes: entry.cacheLimitBytes,
      maxConcurrentRanges: entry.maxConcurrentRanges
    };
  }

  diagOf(token: string): StreamDiag {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined) {
      return { windowSize: 0, windowBytes: 0, connections: 0, elapsedMs: -1, bytesPerSec: 0 };
    }
    const elapsed: number = entry.lastFillElapsedMs;
    const bytesPerSec: number = elapsed > 0 ? entry.lastFillBytes * 1000 / elapsed : 0;
    return {
      windowSize: entry.windowSize,
      windowBytes: entry.window.data.byteLength,
      connections: entry.lastFillConnections,
      elapsedMs: elapsed,
      bytesPerSec: bytesPerSec
    };
  }

  /** 注册 WebDAV 直连代理源；mimeTypeOverride 非空时强制使用（如 application/pdf） */
  async registerProxy(account: CloudAccount, file: CloudFile,
    sourceUrl: string = '', mimeTypeOverride: string = ''): Promise<StreamSource> {
    const port: number = await this.ensureStarted();
    if (port === 0) {
      return { url: '', token: '' };
    }
    const token: string = this.nextToken('p');
    const mime: string = mimeTypeOverride.length > 0 ? mimeTypeOverride
      : (file.mimeType.length > 0 ? file.mimeType : 'video/mp4');
    const entry: StreamEntry = {
      token: token,
      kind: 'proxy',
      url: sourceUrl.length > 0 ? sourceUrl : CloudService.fileUrl(account, file.path),
      account: account,
      path: '',
      mimeType: mime,
      fileSize: file.size,
      growing: false,
      done: true,
      failed: false,
      window: new ProxyWindow(),
      windowSize: MediaStreamServer.FIRST_WINDOW,
      lastServedEnd: -1,
      fillBusy: false,
      fillWaiters: [],
      released: false,
      lastFillConnections: 0,
      lastFillElapsedMs: -1,
      lastFillBytes: 0,
      sessions: [],
      sessionIndex: 0,
      blockCache: new Map<number, ArrayBuffer>(),
      blockOrder: [],
      cacheBytes: 0,
      inFlightBlocks: new Map<number, BlockTask>(),
      readAheadBytes: MediaStreamServer.DEFAULT_READ_AHEAD,
      cacheHits: 0,
      cacheMisses: 0,
      blockBytes: MediaStreamServer.BLOCK_BYTES,
      downloadChunkBytes: MediaStreamServer.DEFAULT_CHUNK_BYTES,
      cacheLimitBytes: MediaStreamServer.CACHE_LIMIT_BYTES,
      maxConcurrentRanges: 4,
      inFlightChunks: new Map<number, ChunkTask>(),
      etag: file.etag,
      playerRangeRequests: 0,
      sentBytes: 0,
      pinnedBlock: -1,
      blockRetries: 0,
      requestGeneration: 0,
      lastRequestStart: -1,
      chunkThroughput: 0,
      chunkSamples: 0,
      cacheEpoch: 0,
      acceptPlayerStats: false,
      fastInFlight: 0,
      taskSeq: 0,
      firstByteLatencyMs: -1,
      lastSendAt: 0,
      pushState: 'idle'
    };
    for (let index = 0; index < AdaptiveRangePolicy.MAX_CONNECTIONS; index++) {
      entry.sessions.push(HttpService.createSession());
    }
    this.entries.set(token, entry);
    return { url: `http://127.0.0.1:${port}/${token}`, token: token };
  }

  /** 注册本地文件源；growing 表示文件可能仍在写入 */
  async registerFile(path: string, mimeType: string, fileSize: number,
    growing: boolean): Promise<StreamSource> {
    const port: number = await this.ensureStarted();
    if (port === 0 || path.length === 0) {
      return { url: '', token: '' };
    }
    const token: string = this.nextToken('f');
    let size: number = fileSize;
    if (size <= 0) {
      size = this.statSize(path);
    }
    const entry: StreamEntry = {
      token: token,
      kind: 'file',
      url: '',
      account: createEmptyAccount(),
      path: path,
      mimeType: mimeType.length > 0 ? mimeType : 'video/mp4',
      fileSize: size,
      growing: growing,
      done: !growing,
      failed: false,
      window: new ProxyWindow(),
      windowSize: MediaStreamServer.WINDOW_MIN,
      lastServedEnd: -1,
      fillBusy: false,
      fillWaiters: [],
      released: false,
      lastFillConnections: 0,
      lastFillElapsedMs: -1,
      lastFillBytes: 0,
      sessions: [],
      sessionIndex: 0,
      blockCache: new Map<number, ArrayBuffer>(),
      blockOrder: [],
      cacheBytes: 0,
      inFlightBlocks: new Map<number, BlockTask>(),
      readAheadBytes: MediaStreamServer.DEFAULT_READ_AHEAD,
      cacheHits: 0,
      cacheMisses: 0,
      blockBytes: MediaStreamServer.BLOCK_BYTES,
      downloadChunkBytes: MediaStreamServer.DEFAULT_CHUNK_BYTES,
      cacheLimitBytes: MediaStreamServer.CACHE_LIMIT_BYTES,
      maxConcurrentRanges: 4,
      inFlightChunks: new Map<number, ChunkTask>(),
      etag: '',
      playerRangeRequests: 0,
      sentBytes: 0,
      pinnedBlock: -1,
      blockRetries: 0,
      requestGeneration: 0,
      lastRequestStart: -1,
      chunkThroughput: 0,
      chunkSamples: 0,
      cacheEpoch: 0,
      acceptPlayerStats: false,
      fastInFlight: 0,
      taskSeq: 0,
      firstByteLatencyMs: -1,
      lastSendAt: 0,
      pushState: 'idle'
    };
    this.entries.set(token, entry);
    return { url: `http://127.0.0.1:${port}/${token}`, token: token };
  }

  /** 标记增长文件已完成 */
  markComplete(token: string): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined) {
      return;
    }
    entry.growing = false;
    entry.done = true;
    entry.fileSize = this.statSize(entry.path);
  }

  /** 标记增长文件失败 */
  markFailed(token: string): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined) {
      return;
    }
    entry.failed = true;
    entry.done = true;
  }

  /** 释放一个源 */
  release(token: string): void {
    if (token.length === 0) {
      return;
    }
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry !== undefined) {
      entry.released = true;
      this.liveWindowBytes -= entry.window.data.byteLength;
      if (this.liveWindowBytes < 0) {
        this.liveWindowBytes = 0;
      }
      entry.window.data = new ArrayBuffer(0);
      entry.window.start = -1;
      this.wakeFill(entry);
      for (let index = 0; index < entry.sessions.length; index++) {
        HttpService.closeSession(entry.sessions[index]);
      }
      entry.sessions = [];
      entry.blockCache.clear();
      entry.blockOrder = [];
      entry.cacheBytes = 0;
      entry.inFlightBlocks.clear();
    }
    this.entries.delete(token);
  }

  /** 确保监听已启动 */
  private async ensureStarted(): Promise<number> {
    if (this.port > 0) {
      return this.port;
    }
    if (this.starting !== null) {
      return await this.starting;
    }
    const starting: Promise<number> = this.listen();
    this.starting = starting;
    try {
      return await starting;
    } finally {
      this.starting = null;
    }
  }

  /** 扫描可用端口 */
  private async listen(): Promise<number> {
    for (let port = 18095; port <= 18165; port++) {
      const ok: boolean = await this.tryListen(port);
      if (ok) {
        this.port = port;
        return port;
      }
    }
    return 0;
  }

  /** 尝试监听指定端口 */
  private async tryListen(port: number): Promise<boolean> {
    const server: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    try {
      await server.listen({ address: '127.0.0.1', port: port, family: 1 });
    } catch (error) {
      // 端口被占用：关闭本次创建的实例，避免逐个端口尝试时泄漏
      try {
        server.close();
      } catch (closeError) {
        // 实例未进入监听态时关闭可能抛错，忽略
      }
      return false;
    }
    this.server = server;
    server.on('connect', (connection: socket.TCPSocketConnection) => {
      this.connections.push(connection);
      try {
        connection.on('close', () => {
          this.forgetConnection(connection);
        });
      } catch (error) {
        // 部分版本不支持 close 事件，连接回收依赖关闭路径
      }
      this.attach(connection);
    });
    return true;
  }

  /** 从活动连接列表移除已关闭的连接（幂等） */
  private forgetConnection(connection: socket.TCPSocketConnection): void {
    const index: number = this.connections.indexOf(connection);
    if (index >= 0) {
      this.connections.splice(index, 1);
    }
  }

  /** 读取累积的请求头（支持 keep-alive 顺序多请求） */
  private attach(connection: socket.TCPSocketConnection): void {
    let buffer: ArrayBuffer = new ArrayBuffer(0);
    let queue: Promise<void> = Promise.resolve();
    connection.on('message', (info: socket.SocketMessageInfo) => {
      buffer = MediaStreamServer.concat(buffer, info.message);
      while (true) {
        const text: string = MediaStreamServer.toText(buffer);
        const headerEnd: number = text.indexOf('\r\n\r\n');
        if (headerEnd < 0) {
          return;
        }
        const request: string = text.substring(0, headerEnd);
        buffer = buffer.slice(headerEnd + 4);
        queue = queue.then(() => {
          return this.handleRequest(connection, request);
        }).catch(() => {
          this.closeConnection(connection);
        });
      }
    });
  }

  /** 处理一次请求 */
  private async handleRequest(connection: socket.TCPSocketConnection,
    request: string): Promise<void> {
    const firstLineEnd: number = request.indexOf('\r\n');
    const firstLine: string = firstLineEnd > 0 ? request.substring(0, firstLineEnd) : request;
    const parts: string[] = firstLine.split(' ');
    const method: string = parts.length > 0 ? parts[0] : '';
    const path: string = parts.length > 1 ? parts[1] : '';
    let rawToken: string = path.startsWith('/') ? path.substring(1) : path;
    const queryIndex: number = rawToken.indexOf('?');
    if (queryIndex >= 0) {
      rawToken = rawToken.substring(0, queryIndex);
    }
    const entry: StreamEntry | undefined = this.entries.get(rawToken);
    if (entry === undefined) {
      MediaDiagnostics.warn('stream', `unknown token=${rawToken.substring(0, 6)}`);
      await this.sendResponse(connection, 404, 'text/plain', 0, '', new ArrayBuffer(0), false);
      return;
    }
    if (entry.failed) {
      MediaDiagnostics.warn('stream', `failed entry token=${rawToken.substring(0, 6)}`);
      await this.sendResponse(connection, 500, 'text/plain', 0, '', new ArrayBuffer(0), false);
      return;
    }
    if (method === 'HEAD' || method === 'OPTIONS') {
      const size: number = entry.kind === 'file' ? this.statSize(entry.path) : entry.fileSize;
      await this.sendResponse(connection, 200, entry.mimeType, size, '', new ArrayBuffer(0), true);
      return;
    }
    if (method !== 'GET') {
      await this.sendResponse(connection, 405, 'text/plain', 0, '', new ArrayBuffer(0), false);
      return;
    }
    const rangeHeader: string = this.headerValue(request, 'range');
    if (entry.kind === 'proxy') {
      await this.serveProxy(connection, entry, rangeHeader);
    } else {
      await this.serveFile(connection, entry, rangeHeader);
    }
  }

  /** 代理 WebDAV 源：内存滚动窗口切片，多连接并行预取 */
  private async serveProxy(connection: socket.TCPSocketConnection, entry: StreamEntry,
    rangeHeader: string): Promise<void> {
    const total: number = entry.fileSize;
    if (total <= 0) {
      const start: number = rangeHeader.length > 0
        ? Math.max(0, this.parseRange(rangeHeader, 0).start) : 0;
      await this.streamProxy(connection, entry, start, rangeHeader);
      return;
    }
    if (entry.acceptPlayerStats) {
      entry.playerRangeRequests = entry.playerRangeRequests + 1;
      entry.pushState = 'requested';
    }
    const hasRange: boolean = rangeHeader.length > 0;
    let start: number = 0;
    let reqEnd: number = total - 1;
    if (hasRange) {
      const range: StreamRange = this.parseRange(rangeHeader, total);
      if (range.start >= total) {
        await this.sendResponse(connection, 416, 'text/plain', 0,
          `bytes */${total}`, new ArrayBuffer(0), true);
        return;
      }
      start = Math.max(0, Math.min(range.start, total - 1));
      if (!rangeHeader.trim().endsWith('-')) {
        reqEnd = Math.max(start, Math.min(range.end, total - 1));
      }
    }
    const sendLen: number = reqEnd - start + 1;
    const partial: boolean = hasRange;
    let header: string = `HTTP/1.1 ${partial ? '206 Partial Content' : '200 OK'}\r\n` +
      `Content-Type: ${entry.mimeType}\r\n` +
      'Accept-Ranges: bytes\r\nAccess-Control-Allow-Origin: *\r\nConnection: keep-alive\r\n' +
      `Content-Length: ${sendLen}\r\n`;
    if (partial) {
      header = header + `Content-Range: bytes ${start}-${reqEnd}/${total}\r\n`;
    }
    header = header + '\r\n';
    if (!(await this.sendHeader(connection, header))) {
      this.closeConnection(connection);
      entry.pushState = 'failed';
      return;
    }
    entry.pushState = 'sending';
    if (entry.lastRequestStart >= 0 &&
      (start < entry.lastRequestStart ||
        start > entry.lastRequestStart + entry.downloadChunkBytes)) {
      entry.requestGeneration = entry.requestGeneration + 1;
    }
    entry.lastRequestStart = start;
    entry.lastServedEnd = start - 1;
    await this.pumpProxy(connection, entry, start, reqEnd);
    if (entry.lastServedEnd < reqEnd) {
      this.closeConnection(connection);
    }
  }

  /** 设置代理 Range 调优（probe 后按类型/码率） */
  setStreamTuning(token: string, tuning: StreamTuning): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined || entry.kind !== 'proxy') {
      return;
    }
    const block: number = Math.max(128 * 1024, tuning.blockBytes);
    const rawChunk: number = Math.max(block, tuning.downloadChunkBytes);
    const chunk: number = Math.ceil(rawChunk / block) * block;
    const maxRanges: number = Math.max(2, Math.min(4, tuning.maxConcurrentRanges));
    if (entry.blockBytes !== block) {
      entry.cacheEpoch = entry.cacheEpoch + 1;
      entry.blockCache.clear();
      entry.blockOrder = [];
      entry.cacheBytes = 0;
      entry.inFlightBlocks.clear();
      entry.inFlightChunks.clear();
    }
    entry.blockBytes = block;
    entry.downloadChunkBytes = chunk;
    entry.cacheLimitBytes = Math.max(block * 4, tuning.cacheLimitBytes);
    entry.readAheadBytes = Math.max(block * 4, tuning.readAheadBytes);
    entry.maxConcurrentRanges = maxRanges;
    entry.playerRangeRequests = 0;
    entry.sentBytes = 0;
    entry.firstByteLatencyMs = -1;
    entry.lastSendAt = 0;
    entry.pushState = 'idle';
    entry.acceptPlayerStats = false;
  }

  /** 设置代理读前字节数（页面按码率计算） */
  setReadAhead(token: string, bytes: number): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined || entry.kind !== 'proxy') {
      return;
    }
    const min: number = 4 * 1024 * 1024;
    const max: number = 32 * 1024 * 1024;
    entry.readAheadBytes = Math.max(min, Math.min(max, bytes));
  }

  /** 对 MP4/MOV 异步预取尾部 2MB（非 faststart 的 moov） */
  warmTail(token: string): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined || entry.kind !== 'proxy' || entry.fileSize <= 0) {
      return;
    }
    if (entry.fileSize < 50 * 1024 * 1024) {
      return;
    }
    const lower: string = entry.mimeType.toLowerCase();
    if (lower.indexOf('mp4') < 0 && lower.indexOf('quicktime') < 0) {
      return;
    }
    const blockBytes: number = entry.blockBytes;
    const tailBytes: number = entry.fileSize >= 500 * 1024 * 1024
      ? 8 * 1024 * 1024 : 4 * 1024 * 1024;
    const lastBlock: number = Math.floor((entry.fileSize - 1) / blockBytes);
    const count: number = Math.ceil(tailBytes / blockBytes);
    for (let index = 0; index < count; index++) {
      const block: number = lastBlock - index;
      if (block < 0) {
        break;
      }
      this.fetchBlockFast(entry, block).then(() => {
      }).catch(() => {
      });
    }
  }

  /** 主动预取文件头部，AVPlayer 首个 Range 可直接命中 */
  prefetchHead(token: string, bytes: number): void {
    const entry: StreamEntry | undefined = this.entries.get(token);
    if (entry === undefined || entry.kind !== 'proxy' || entry.released) {
      return;
    }
    const wanted: number = Math.max(entry.blockBytes, bytes);
    const count: number = Math.ceil(wanted / entry.blockBytes);
    for (let index = 0; index < count; index++) {
      this.fetchBlockFast(entry, index).then(() => {
      }).catch(() => {
      });
    }
  }

  /** 前台：只取 cursor 所在的精确 block，不等整个 chunk */
  private fetchBlockFast(entry: StreamEntry, index: number): Promise<ArrayBuffer | null> {
    if (index < 0 || entry.released) {
      return Promise.resolve(null);
    }
    const cached: ArrayBuffer | undefined = entry.blockCache.get(index);
    if (cached !== undefined) {
      entry.cacheHits = entry.cacheHits + 1;
      this.touchBlock(entry, index);
      return Promise.resolve(cached);
    }
    const inFlight: BlockTask | undefined = entry.inFlightBlocks.get(index);
    if (inFlight !== undefined) {
      return inFlight.promise;
    }
    entry.fastInFlight = entry.fastInFlight + 1;
    entry.taskSeq = entry.taskSeq + 1;
    const taskId: number = entry.taskSeq;
    const task: Promise<ArrayBuffer | null> =
      this.loadBlockNow(entry, index, entry.cacheEpoch, taskId);
    entry.inFlightBlocks.set(index, { id: taskId, promise: task });
    task.then(() => {
      entry.fastInFlight = Math.max(0, entry.fastInFlight - 1);
    }).catch(() => {
      entry.fastInFlight = Math.max(0, entry.fastInFlight - 1);
    });
    return task;
  }

  /** 精确拉取一个 block；用于首帧、seek、warmTail */
  private async loadBlockNow(entry: StreamEntry, index: number,
    epoch: number, taskId: number): Promise<ArrayBuffer | null> {
    try {
      if (entry.sessions.length === 0) {
        return null;
      }
      const start: number = index * entry.blockBytes;
      if (entry.fileSize > 0 && start >= entry.fileSize) {
        return null;
      }
      const end: number = entry.fileSize > 0
        ? Math.min(entry.fileSize - 1, start + entry.blockBytes - 1)
        : start + entry.blockBytes - 1;
      const expected: number = end - start + 1;
      for (let attempt = 0; attempt < 2; attempt++) {
        if (entry.released) {
          return null;
        }
        try {
          const session: rcp.Session =
            entry.sessions[entry.sessionIndex % entry.sessions.length];
          entry.sessionIndex++;
          const result: HttpBinaryResult = await HttpService.fetchRangeOnSession(session,
            entry.url, entry.account, `bytes=${start}-${end}`, 10000, 60000, entry.etag);
          if (result.code !== 206 || result.body === undefined || result.body.byteLength === 0) {
            entry.blockRetries = entry.blockRetries + 1;
            await this.delay(120);
            continue;
          }
          const contentStart: number = result.contentRange !== undefined
            ? MediaStreamServer.rangeStartOf(result.contentRange) : -1;
          const eof: boolean = entry.fileSize > 0 && end >= entry.fileSize - 1;
          const lengthOk: boolean = eof
            ? result.body.byteLength <= expected
            : result.body.byteLength === expected;
          if ((contentStart >= 0 && contentStart !== start) || !lengthOk) {
            entry.blockRetries = entry.blockRetries + 1;
            await this.delay(120);
            continue;
          }
          if (epoch !== entry.cacheEpoch) {
            return null;
          }
          this.storeBlock(entry, index, start, result.body);
          return result.body;
        } catch (error) {
          entry.blockRetries = entry.blockRetries + 1;
          await this.delay(120);
        }
      }
      return null;
    } finally {
      const current: BlockTask | undefined = entry.inFlightBlocks.get(index);
      if (current !== undefined && current.id === taskId) {
        entry.inFlightBlocks.delete(index);
      }
    }
  }

  /** 后台预取：按下载 chunk 拉取并拆块，不阻塞前台 */
  private prefetchChunk(entry: StreamEntry, blockIndex: number,
    generation: number = -1, epoch: number = -1): void {
    if (blockIndex < 0 || entry.released) {
      return;
    }
    const start: number = blockIndex * entry.blockBytes;
    const chunkIndex: number = Math.floor(start / entry.downloadChunkBytes);
    if (entry.inFlightChunks.get(chunkIndex) !== undefined) {
      return;
    }
    const taskId: number = entry.taskSeq + 1;
    entry.taskSeq = taskId;
    const task: Promise<void> =
      this.loadChunk(entry, chunkIndex, generation, epoch, taskId);
    entry.inFlightChunks.set(chunkIndex, { id: taskId, promise: task });
  }

  /** 获取一个缓存块（优先缓存，在途去重） */
  private fetchBlock(entry: StreamEntry, index: number): Promise<ArrayBuffer | null> {
    if (index < 0 || entry.released) {
      return Promise.resolve(null);
    }
    const cached: ArrayBuffer | undefined = entry.blockCache.get(index);
    if (cached !== undefined) {
      entry.cacheHits = entry.cacheHits + 1;
      this.touchBlock(entry, index);
      return Promise.resolve(cached);
    }
    const blockStart: number = index * entry.blockBytes;
    const chunkIndex: number = Math.floor(blockStart / entry.downloadChunkBytes);
    let chunkTask: ChunkTask | undefined = entry.inFlightChunks.get(chunkIndex);
    if (chunkTask === undefined) {
      const taskId: number = entry.taskSeq + 1;
      entry.taskSeq = taskId;
      const promise: Promise<void> = this.loadChunk(entry, chunkIndex,
        entry.requestGeneration, entry.cacheEpoch, taskId);
      chunkTask = { id: taskId, promise: promise };
      entry.inFlightChunks.set(chunkIndex, chunkTask);
    }
    return chunkTask.promise.then((): ArrayBuffer | null => {
      const loaded: ArrayBuffer | undefined = entry.blockCache.get(index);
      if (loaded !== undefined) {
        entry.cacheHits = entry.cacheHits + 1;
        this.touchBlock(entry, index);
        return loaded;
      }
      return null;
    });
  }

  /** 从 WebDAV 拉取一个下载 chunk，并拆成缓存块 */
  private async loadChunk(entry: StreamEntry, chunkIndex: number,
    generation: number = -1, epoch: number = -1, taskId: number = -1): Promise<void> {
    try {
      if (entry.sessions.length === 0) {
        return;
      }
      if (generation >= 0 && generation !== entry.requestGeneration) {
        return;
      }
      const chunkBytes: number = entry.downloadChunkBytes;
      const chunkBegin: number = Date.now();
      const start: number = chunkIndex * chunkBytes;
      if (entry.fileSize > 0 && start >= entry.fileSize) {
        return;
      }
      const end: number = entry.fileSize > 0
        ? Math.min(entry.fileSize - 1, start + chunkBytes - 1)
        : start + chunkBytes - 1;
      for (let attempt = 0; attempt < 2; attempt++) {
        if (entry.released) {
          return;
        }
        try {
          const session: rcp.Session =
            entry.sessions[entry.sessionIndex % entry.sessions.length];
          entry.sessionIndex++;
          const result: HttpBinaryResult = await HttpService.fetchRangeOnSession(session,
            entry.url, entry.account, `bytes=${start}-${end}`, 10000, 60000, entry.etag);
          if (result.code !== 206 || result.body === undefined || result.body.byteLength === 0) {
            entry.blockRetries = entry.blockRetries + 1;
            await this.delay(120);
            continue;
          }
          const contentStart: number = result.contentRange !== undefined
            ? MediaStreamServer.rangeStartOf(result.contentRange) : -1;
          const expected: number = end - start + 1;
          const eof: boolean = entry.fileSize > 0 && end >= entry.fileSize - 1;
          const lengthOk: boolean = eof
            ? result.body.byteLength <= expected
            : result.body.byteLength === expected;
          if ((contentStart >= 0 && contentStart !== start) || !lengthOk) {
            entry.blockRetries = entry.blockRetries + 1;
            await this.delay(120);
            continue;
          }
          entry.cacheMisses = entry.cacheMisses + 1;
          if (generation >= 0 && generation !== entry.requestGeneration) {
            return;
          }
          if (epoch >= 0 && epoch !== entry.cacheEpoch) {
            return;
          }
          this.storeChunk(entry, start, result.body);
          this.updateChunkTuning(entry, result.body.byteLength,
            Math.max(1, Date.now() - chunkBegin));
          return;
        } catch (error) {
          await this.delay(120);
        }
      }
    } finally {
      const current: ChunkTask | undefined = entry.inFlightChunks.get(chunkIndex);
      if (taskId < 0 || (current !== undefined && current.id === taskId)) {
        entry.inFlightChunks.delete(chunkIndex);
      }
    }
  }

  /** 按 chunk 下载吞吐调整 chunk/并发，不改变 block 缓存键 */
  private updateChunkTuning(entry: StreamEntry, bytes: number, elapsedMs: number): void {
    if (bytes <= 0 || elapsedMs <= 0) {
      return;
    }
    const current: number = bytes * 1000 / elapsedMs;
    entry.chunkThroughput = entry.chunkSamples === 0
      ? current : entry.chunkThroughput * 0.7 + current * 0.3;
    entry.chunkSamples = entry.chunkSamples + 1;
    if (entry.chunkSamples % 8 !== 0) {
      return;
    }
    if (entry.inFlightChunks.size > 1) {
      return;
    }
    const desired: number = entry.chunkThroughput * 1500 / entry.blockBytes;
    const blocks: number = Math.max(2, Math.min(16, Math.floor(desired)));
    const nextChunk: number = Math.min(8 * 1024 * 1024,
      Math.max(1024 * 1024, blocks * entry.blockBytes));
    entry.downloadChunkBytes = nextChunk;
    entry.maxConcurrentRanges = entry.chunkThroughput < 512 * 1024 ? 2 : 4;
  }

  /** 把下载 chunk 按 blockBytes 拆块写入缓存 */
  private storeChunk(entry: StreamEntry, start: number, body: ArrayBuffer): void {
    let offset: number = 0;
    while (offset < body.byteLength) {
      const absolute: number = start + offset;
      const blockIndex: number = Math.floor(absolute / entry.blockBytes);
      const blockStart: number = blockIndex * entry.blockBytes;
      const inBlock: number = absolute - blockStart;
      const take: number = Math.min(body.byteLength - offset, entry.blockBytes - inBlock);
      if (take <= 0) {
        break;
      }
      const slice: ArrayBuffer = body.slice(offset, offset + take);
      this.storeBlock(entry, blockIndex, blockStart, slice);
      offset += take;
    }
  }

  /** 写入块缓存并淘汰最旧 */
  private storeBlock(entry: StreamEntry, index: number, start: number,
    body: ArrayBuffer): void {
    const old: ArrayBuffer | undefined = entry.blockCache.get(index);
    if (old !== undefined) {
      entry.cacheBytes -= old.byteLength;
    }
    entry.blockCache.set(index, body);
    entry.cacheBytes += body.byteLength;
    this.touchBlock(entry, index);
    while (entry.cacheBytes > entry.cacheLimitBytes && entry.blockOrder.length > 0) {
      const oldest: number | undefined = entry.blockOrder.shift();
      if (oldest === undefined || oldest === index || oldest === entry.pinnedBlock) {
        continue;
      }
      const removed: ArrayBuffer | undefined = entry.blockCache.get(oldest);
      if (removed !== undefined) {
        entry.cacheBytes -= removed.byteLength;
        entry.blockCache.delete(oldest);
      }
    }
  }

  /** LRU 触碰 */
  private touchBlock(entry: StreamEntry, index: number): void {
    const position: number = entry.blockOrder.indexOf(index);
    if (position >= 0) {
      entry.blockOrder.splice(position, 1);
    }
    entry.blockOrder.push(index);
  }

  /** 简单延迟（块重试） */
  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  /**
   * 块式边下边发：按 blockBytes 取块，块内切片发送；预取读前窗口。
   */
  private async pumpProxy(connection: socket.TCPSocketConnection, entry: StreamEntry,
    start: number, endLimit: number): Promise<void> {
    const blockBytes: number = entry.blockBytes;
    const readAheadBlocks: number = Math.max(2,
      Math.min(32, Math.ceil(entry.readAheadBytes / blockBytes)));
    let cursor: number = start;
    let filledBytes: number = 0;
    const fillBegin: number = Date.now();
    entry.lastFillConnections = entry.sessions.length;
    try {
      while (endLimit < 0 || cursor <= endLimit) {
        if (entry.released) {
          break;
        }
        const blockIndex: number = Math.floor(cursor / blockBytes);
        entry.pinnedBlock = blockIndex;
        const fastTask: Promise<ArrayBuffer | null> =
          this.fetchBlockFast(entry, blockIndex);
        const baseChunk: number = Math.floor(blockIndex * blockBytes / entry.downloadChunkBytes);
        const chunkLimit: number = entry.fastInFlight > 0
          ? Math.max(1, entry.maxConcurrentRanges - 1) : entry.maxConcurrentRanges;
        for (let index = 0; index < readAheadBlocks; index++) {
          if (endLimit >= 0 && (blockIndex + index) * blockBytes > endLimit) {
            break;
          }
          const candidateChunk: number = Math.floor(
            (blockIndex + index) * blockBytes / entry.downloadChunkBytes);
          if (candidateChunk >= baseChunk + chunkLimit) {
            break;
          }
          this.prefetchChunk(entry, blockIndex + index, entry.requestGeneration,
            entry.cacheEpoch);
        }
        const block: ArrayBuffer | null = await fastTask;
        if (block === null) {
          break;
        }
        if (entry.released) {
          break;
        }
        const blockStart: number = blockIndex * blockBytes;
        const offsetInBlock: number = cursor - blockStart;
        if (offsetInBlock < 0 || offsetInBlock >= block.byteLength) {
          break;
        }
        let sendEnd: number = blockStart + block.byteLength - 1;
        if (entry.fileSize > 0) {
          sendEnd = Math.min(sendEnd, entry.fileSize - 1);
        }
        if (endLimit >= 0) {
          sendEnd = Math.min(sendEnd, endLimit);
        }
        if (sendEnd < cursor) {
          break;
        }
        const slice: ArrayBuffer = block.slice(offsetInBlock, sendEnd - blockStart + 1);
        if (!(await this.sendBodyChunked(connection, slice))) {
          break;
        }
        filledBytes += slice.byteLength;
        if (entry.acceptPlayerStats) {
          entry.sentBytes = entry.sentBytes + slice.byteLength;
          if (entry.firstByteLatencyMs < 0) {
            entry.firstByteLatencyMs = Date.now() - fillBegin;
          }
          entry.lastSendAt = Date.now();
          entry.pushState = 'sending';
        }
        entry.lastServedEnd = sendEnd;
        cursor = sendEnd + 1;
        if (block.byteLength < blockBytes &&
          (entry.fileSize <= 0 || blockStart + block.byteLength >= entry.fileSize)) {
          break;
        }
      }
    } finally {
      entry.lastFillBytes = filledBytes;
      entry.lastFillElapsedMs = Math.max(1, Date.now() - fillBegin);
      if (entry.readAheadBytes > entry.windowSize) {
        entry.windowSize = entry.readAheadBytes;
      }
      entry.pushState = endLimit >= 0 && entry.lastServedEnd < endLimit ? 'failed' : 'done';
      entry.pinnedBlock = -1;
    }
  }

  /** 校验分段响应：状态码、Content-Range 起点、长度 */
  private static segmentOk(item: ProxyRangeResult, endLimit: number,
    fileSize: number): boolean {
    if (item.body === undefined || item.body.byteLength === 0) {
      return false;
    }
    if (endLimit >= 0) {
      if (item.code !== 206) {
        return false;
      }
      if (item.contentStart >= 0 && item.contentStart !== item.start) {
        return false;
      }
      return true;
    }
    if (item.code >= 200 && item.code < 300) {
      if (item.code === 200 && item.start !== 0) {
        return false;
      }
      if (item.code === 200 && fileSize > 0 && item.body.byteLength !== fileSize) {
        return false;
      }
      return true;
    }
    return false;
  }

  /** 窗口是否覆盖区间 */
  private windowCovers(entry: StreamEntry, start: number, end: number): boolean {
    if (entry.window.start < 0) {
      return false;
    }
    const len: number = entry.window.data.byteLength;
    return start >= entry.window.start && end <= entry.window.start + len - 1;
  }

  /** 全局内存上限：必要时清理空闲窗口并收缩需求 */
  private enforceGlobalLimit(neededBytes: number, exceptToken: string): number {
    if (this.liveWindowBytes + neededBytes <= MediaStreamServer.GLOBAL_WINDOW_LIMIT) {
      return neededBytes;
    }
    this.entries.forEach((other: StreamEntry, token: string) => {
      if (this.liveWindowBytes + neededBytes <= MediaStreamServer.GLOBAL_WINDOW_LIMIT) {
        return;
      }
      if (token === exceptToken || other.fillBusy || other.window.data.byteLength === 0) {
        return;
      }
      this.liveWindowBytes -= other.window.data.byteLength;
      other.window.data = new ArrayBuffer(0);
      other.window.start = -1;
    });
    if (this.liveWindowBytes + neededBytes <= MediaStreamServer.GLOBAL_WINDOW_LIMIT) {
      return neededBytes;
    }
    const available: number = MediaStreamServer.GLOBAL_WINDOW_LIMIT - this.liveWindowBytes;
    return available > MediaStreamServer.WINDOW_MIN ? available : MediaStreamServer.WINDOW_MIN;
  }

  /** 并行填充窗口，保序拼接 */
  private async fillWindow(entry: StreamEntry, start: number,
    targetBytes: number): Promise<ArrayBuffer> {
    const total: number = entry.fileSize;
    let target: number = targetBytes;
    if (total > 0) {
      target = Math.min(target, total - start);
    }
    if (target <= 0) {
      return new ArrayBuffer(0);
    }
    const end: number = start + target - 1;
    const policy = new AdaptiveRangePolicy();
    const sessions: rcp.Session[] = [];
    for (let index = 0; index < AdaptiveRangePolicy.MAX_CONNECTIONS; index++) {
      sessions.push(HttpService.createSession());
    }
    const buffer: Uint8Array = new Uint8Array(end - start + 1);
    let filled: number = 0;
    const fillBegin: number = Date.now();
    try {
      while (start + filled <= end) {
        if (entry.released) {
          break;
        }
        const count: number = Math.min(policy.connections(), sessions.length);
        const promises: Promise<ProxyRangeResult>[] = [];
        let batchEnd: number = start + filled;
        for (let index = 0; index < count; index++) {
          if (batchEnd > end) {
            break;
          }
          const chunk: number = policy.nextChunkSize(end - batchEnd + 1);
          const subEnd: number = Math.min(end, batchEnd + chunk - 1);
          promises.push(this.fetchProxyRange(sessions[index], entry, batchEnd, subEnd));
          batchEnd = subEnd + 1;
        }
        if (promises.length === 0) {
          break;
        }
        const batch: ProxyRangeResult[] = await Promise.all(promises);
        entry.lastFillConnections = batch.length;
        let segCursor: number = start + filled;
        let stop: boolean = false;
        for (let index = 0; index < batch.length; index++) {
          const item: ProxyRangeResult = batch[index];
          // 仅接受 206；服务端对“从 0 开始且覆盖整个文件”的请求返回 200 时也兼容
          const fullBody: boolean = item.code === 200 && item.start === 0 && total > 0 &&
            item.body !== undefined && item.body.byteLength === total;
          if ((item.code !== 206 && !fullBody) || item.body === undefined ||
            item.body.byteLength === 0) {
            policy.onResult(0, item.elapsedMs, false);
            stop = true;
            break;
          }
          const expected: number = item.end - item.start + 1;
          if (item.body.byteLength < expected) {
            policy.onResult(item.body.byteLength, item.elapsedMs, false);
            stop = true;
            break;
          }
          buffer.set(new Uint8Array(item.body).subarray(0, expected), segCursor - start);
          segCursor += expected;
          policy.onResult(expected, item.elapsedMs, true);
        }
        if (stop) {
          break;
        }
        filled = segCursor - start;
      }
    } finally {
      for (let index = 0; index < sessions.length; index++) {
        HttpService.closeSession(sessions[index]);
      }
    }
    entry.lastFillElapsedMs = Date.now() - fillBegin;
    MediaDiagnostics.log('stream',
      `fill start=${start} len=${filled} conn=${entry.lastFillConnections} ms=${entry.lastFillElapsedMs}`);
    if (filled <= 0) {
      return new ArrayBuffer(0);
    }
    return buffer.buffer.slice(0, filled);
  }

  /** 确保窗口覆盖所需区间（动态增长/回退 + per-token 串行锁） */
  private async ensureWindow(entry: StreamEntry, neededStart: number,
    neededEnd: number): Promise<boolean> {
    if (entry.released) {
      return false;
    }
    if (this.windowCovers(entry, neededStart, neededEnd)) {
      return true;
    }
    if (entry.lastServedEnd >= 0 && neededStart === entry.lastServedEnd + 1) {
      entry.windowSize = Math.min(MediaStreamServer.WINDOW_MAX,
        entry.windowSize * MediaStreamServer.WINDOW_GROW);
    } else {
      entry.windowSize = MediaStreamServer.WINDOW_MIN;
    }
    while (entry.fillBusy) {
      await this.waitFill(entry);
      if (entry.released) {
        return false;
      }
      if (this.windowCovers(entry, neededStart, neededEnd)) {
        return true;
      }
    }
    entry.fillBusy = true;
    try {
      let target: number = Math.max(entry.windowSize, neededEnd - neededStart + 1);
      target = this.enforceGlobalLimit(target, entry.token);
      const oldLen: number = entry.window.data.byteLength;
      let data: ArrayBuffer = await this.fillWindow(entry, neededStart, target);
      if (entry.released) {
        return false;
      }
      // 一次网络抖动就会让整窗作废；先原样重试一次，再判定失败
      if (data.byteLength === 0) {
        MediaDiagnostics.warn('stream', `window refill retry start=${neededStart}`);
        data = await this.fillWindow(entry, neededStart, target);
        if (entry.released) {
          return false;
        }
      }
      this.liveWindowBytes += data.byteLength - oldLen;
      if (data.byteLength === 0) {
        entry.window.data = new ArrayBuffer(0);
        entry.window.start = -1;
        return false;
      }
      entry.window.start = neededStart;
      entry.window.data = data;
      return this.windowCovers(entry, neededStart, neededEnd);
    } finally {
      entry.fillBusy = false;
      this.wakeFill(entry);
    }
  }

  /** 等待窗口填充完成 */
  private waitFill(entry: StreamEntry): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      entry.fillWaiters.push(resolve);
    });
  }

  /** 唤醒等待者 */
  private wakeFill(entry: StreamEntry): void {
    const waiters: (() => void)[] = entry.fillWaiters;
    entry.fillWaiters = [];
    for (let index = 0; index < waiters.length; index++) {
      waiters[index]();
    }
  }

  /** 代理整文件连续流；start 用于 bytes=<offset>- 的尾部请求 */
  private async streamProxy(connection: socket.TCPSocketConnection, entry: StreamEntry,
    startOffset: number = 0, rangeHeader: string = ''): Promise<void> {
    const total: number = entry.fileSize;
    const start: number = Math.max(0, startOffset);
    const ranged: boolean = rangeHeader.length > 0;
    const contentLength: number = total > start ? total - start : 0;
    let header: string = `HTTP/1.1 ${ranged ? '206 Partial Content' : '200 OK'}\r\n` +
      `Content-Type: ${entry.mimeType}\r\n` +
      'Accept-Ranges: bytes\r\nAccess-Control-Allow-Origin: *\r\nConnection: keep-alive\r\n';
    if (total > 0) {
      header = header + `Content-Length: ${contentLength}\r\n`;
    }
    if (ranged && total > 0) {
      header = header + `Content-Range: bytes ${start}-${total - 1}/${total}\r\n`;
    }
    header = header + '\r\n';
    if (!(await this.sendHeader(connection, header))) {
      MediaDiagnostics.warn('stream', 'stream proxy header send failed');
      this.closeConnection(connection);
      return;
    }
    try {
      await this.pumpProxy(connection, entry, start, total > 0 ? total - 1 : -1);
    } finally {
      this.closeConnection(connection);
    }
  }

  /** 预取一段代理数据 */
  private async fetchProxyRange(session: rcp.Session, entry: StreamEntry, start: number,
    end: number): Promise<ProxyRangeResult> {
    const begin: number = Date.now();
    try {
      const result: HttpBinaryResult = await HttpService.fetchRangeOnSession(session,
        entry.url, entry.account, `bytes=${start}-${end}`);
      return {
        start: start,
        end: end,
        contentStart: result.contentRange !== undefined
          ? MediaStreamServer.rangeStartOf(result.contentRange) : -1,
        code: result.code,
        body: result.body,
        elapsedMs: Math.max(1, Date.now() - begin)
      };
    } catch (error) {
      return {
        start: start,
        end: end,
        contentStart: -1,
        code: -1,
        body: undefined,
        elapsedMs: Math.max(1, Date.now() - begin)
      };
    }
  }

  /** 本地文件源 */
  private async serveFile(connection: socket.TCPSocketConnection, entry: StreamEntry,
    rangeHeader: string): Promise<void> {
    if (rangeHeader.length === 0) {
      await this.streamFile(connection, entry);
      return;
    }
    if (entry.growing && !entry.done) {
      // 增长文件的开放区间请求（bytes=0-）必须持续流式输出，
      // 否则按当前大小返回有限片段会被播放器当作文件结束。
      const openRange: StreamRange = this.parseRange(rangeHeader, 0);
      if (rangeHeader.trim().endsWith('-') && openRange.start <= 0) {
        await this.streamFile(connection, entry);
        return;
      }
    }
    const range: StreamRange = this.parseRange(rangeHeader, this.statSize(entry.path));
    const needed: number = range.start + 1;
    let size: number = this.statSize(entry.path);
    if (size < needed && entry.growing && !entry.done) {
      size = await this.waitForSize(entry, needed);
    }
    if (size <= 0) {
      await this.sendResponse(connection, 503, 'text/plain', 0, '', new ArrayBuffer(0), false);
      return;
    }
    if (range.start >= size) {
      await this.sendResponse(connection, 416, 'text/plain', 0,
        `bytes */${size}`, new ArrayBuffer(0), true);
      return;
    }
    let end: number = Math.min(range.end, size - 1);
    end = Math.min(end, range.start + MediaStreamServer.RANGE_CHUNK - 1);
    const length: number = end - range.start + 1;
    const body: ArrayBuffer | null = this.readChunk(entry.path, range.start, length);
    if (body === null) {
      await this.sendResponse(connection, 500, 'text/plain', 0, '', new ArrayBuffer(0), false);
      return;
    }
    const contentRange: string = `bytes ${range.start}-${end}/${size}`;
    await this.sendResponse(connection, 206, entry.mimeType, body.byteLength, contentRange, body, true);
  }

  /** 本地整文件连续流（含增长文件） */
  private async streamFile(connection: socket.TCPSocketConnection, entry: StreamEntry): Promise<void> {
    let header: string = `HTTP/1.1 200 OK\r\nContent-Type: ${entry.mimeType}\r\n` +
      'Accept-Ranges: bytes\r\nAccess-Control-Allow-Origin: *\r\nConnection: keep-alive\r\n';
    const known: boolean = !entry.growing && entry.done;
    const total: number = this.statSize(entry.path);
    if (known && total > 0) {
      header = header + `Content-Length: ${total}\r\n`;
    }
    header = header + '\r\n';
    if (!(await this.sendHeader(connection, header))) {
      MediaDiagnostics.warn('stream', 'stream file header send failed');
      this.closeConnection(connection);
      return;
    }
    let offset: number = 0;
    let idleSince: number = Date.now();
    while (true) {
      let size: number = this.statSize(entry.path);
      if (size <= offset) {
        if (entry.failed || (!entry.growing && entry.done) ||
          Date.now() - idleSince > MediaStreamServer.WAIT_TIMEOUT) {
          break;
        }
        await this.sleep(200);
        continue;
      }
      idleSince = Date.now();
      const length: number = Math.min(MediaStreamServer.CHUNK, size - offset);
      const body: ArrayBuffer | null = this.readChunk(entry.path, offset, length);
      if (body === null) {
        break;
      }
      if (!(await this.sendBodyChunked(connection, body))) {
        MediaDiagnostics.warn('stream', `stream file body send failed offset=${offset}`);
        break;
      }
      offset += body.byteLength;
      if (known && offset >= total) {
        break;
      }
    }
    this.closeConnection(connection);
  }

  /** 等待文件增长到指定大小 */
  private async waitForSize(entry: StreamEntry, needed: number): Promise<number> {
    const deadline: number = Date.now() + MediaStreamServer.WAIT_TIMEOUT;
    while (true) {
      const size: number = this.statSize(entry.path);
      if (size >= needed && size > 0) {
        return size;
      }
      if (entry.failed || (!entry.growing && entry.done) || Date.now() > deadline) {
        return size;
      }
      await this.sleep(200);
    }
  }

  /** 发送完整响应（头 + 体） */
  private async sendResponse(connection: socket.TCPSocketConnection, code: number,
    contentType: string, contentLength: number, contentRange: string, body: ArrayBuffer,
    partial: boolean): Promise<void> {
    const status: string = code === 200 ? '200 OK' : (code === 206 ? '206 Partial Content' :
      (code === 404 ? '404 Not Found' : (code === 405 ? '405 Method Not Allowed' :
        (code === 416 ? '416 Range Not Satisfiable' : `${code} Error`))));
    let header: string = `HTTP/1.1 ${status}\r\nContent-Type: ${contentType}\r\n` +
      'Accept-Ranges: bytes\r\nAccess-Control-Allow-Origin: *\r\nConnection: keep-alive\r\n';
    if ((code === 200 || code === 206) && contentLength > 0) {
      header = header + `Content-Length: ${contentLength}\r\n`;
    }
    if (partial && contentRange.length > 0) {
      header = header + `Content-Range: ${contentRange}\r\n`;
    }
    header = header + '\r\n';
    if (!(await this.sendHeader(connection, header))) {
      MediaDiagnostics.warn('stream', `response header send failed code=${code}`);
      this.closeConnection(connection);
      return;
    }
    if (code !== 200 && code !== 206) {
      this.closeConnection(connection);
      return;
    }
    if (code === 200 && body.byteLength === 0 && contentLength > 0) {
      // HEAD：只发头
      this.closeConnection(connection);
      return;
    }
    if (body.byteLength > 0) {
      if (!(await this.sendBodyChunked(connection, body))) {
        MediaDiagnostics.warn('stream',
          `response body send failed code=${code} size=${body.byteLength}`);
      }
    }
    this.closeConnection(connection);
  }

  /** 发送响应头 */
  private async sendHeader(connection: socket.TCPSocketConnection, header: string): Promise<boolean> {
    try {
      const bytes: Uint8Array = MediaStreamServer.encode(header);
      await connection.send({ data: bytes.buffer });
      return true;
    } catch (error) {
      return false;
    }
  }

  /** 发送响应体；按小块发送，避免一次性塞满 socket 发送队列 */
  private async sendBodyChunked(connection: socket.TCPSocketConnection,
    body: ArrayBuffer): Promise<boolean> {
    let offset: number = 0;
    while (offset < body.byteLength) {
      const end: number = Math.min(offset + MediaStreamServer.SEND_CHUNK, body.byteLength);
      const slice: ArrayBuffer = body.slice(offset, end);
      try {
        await connection.send({ data: slice });
      } catch (error) {
        return false;
      }
      offset = end;
    }
    return true;
  }

  /** 关闭连接 */
  private closeConnection(connection: socket.TCPSocketConnection): void {
    try {
      connection.close();
    } catch (error) {
      // 已关闭时忽略
    }
    this.forgetConnection(connection);
  }

  /** 读取文件片段 */
  private readChunk(path: string, offset: number, length: number): ArrayBuffer | null {
    if (length <= 0) {
      return new ArrayBuffer(0);
    }
    try {
      const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const buffer: ArrayBuffer = new ArrayBuffer(length);
        const read: number = fileIo.readSync(file.fd, buffer, { offset: offset, length: length });
        if (read < length) {
          return buffer.slice(0, read);
        }
        return buffer;
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      return null;
    }
  }

  /** 文件大小 */
  private statSize(path: string): number {
    if (path.length === 0) {
      return 0;
    }
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return 0;
    }
  }

  /** 解析 Content-Range 起点；非法返回 -1 */
  private static rangeStartOf(contentRange: string): number {
    const prefix: number = contentRange.indexOf('bytes');
    if (prefix < 0) {
      return -1;
    }
    const dash: number = contentRange.indexOf('-', prefix);
    if (dash < 0) {
      return -1;
    }
    const start: number = Number(contentRange.substring(prefix + 5, dash).trim());
    return Number.isFinite(start) ? start : -1;
  }

  /** 解析 Range 头 */
  private parseRange(value: string, fileSize: number): StreamRange {
    if (value.length === 0) {
      return { start: 0, end: fileSize > 0 ? fileSize - 1 : MediaStreamServer.RANGE_CHUNK - 1,
        hasRange: false };
    }
    const dash: number = value.indexOf('-');
    if (dash < 0) {
      return { start: 0, end: fileSize > 0 ? fileSize - 1 : MediaStreamServer.RANGE_CHUNK - 1,
        hasRange: false };
    }
    const startText: string = value.substring(value.indexOf('=') + 1, dash).trim();
    const endText: string = value.substring(dash + 1).trim();
    // 后缀区间 bytes=-N：返回文件末尾 N 字节
    if (startText.length === 0 && endText.length > 0 && fileSize > 0) {
      const suffix: number = Number(endText);
      if (Number.isFinite(suffix) && suffix > 0) {
        const length: number = Math.min(suffix, fileSize);
        return { start: fileSize - length, end: fileSize - 1, hasRange: true };
      }
    }
    let start: number = startText.length > 0 ? Number(startText) : 0;
    let end: number = endText.length > 0 ? Number(endText) :
      (fileSize > 0 ? fileSize - 1 : start + MediaStreamServer.RANGE_CHUNK - 1);
    if (!Number.isFinite(start) || start < 0) {
      start = 0;
    }
    if (!Number.isFinite(end) || end < start) {
      end = start + MediaStreamServer.RANGE_CHUNK - 1;
    }
    if (fileSize > 0 && end > fileSize - 1) {
      end = fileSize - 1;
    }
    return { start: start, end: end, hasRange: true };
  }

  /** 读取请求头（按行匹配，避免 if-range 命中 range 子串） */
  private headerValue(request: string, name: string): string {
    const prefix: string = `${name.toLowerCase()}:`;
    const lines: string[] = request.split('\r\n');
    for (let index = 0; index < lines.length; index++) {
      const line: string = lines[index];
      if (line.toLowerCase().startsWith(prefix)) {
        return line.substring(line.indexOf(':') + 1).trim();
      }
    }
    return '';
  }

  /** 生成 token */
  private nextToken(prefix: string): string {
    this.counter++;
    const stamp: string = Date.now().toString(36);
    return `${prefix}${stamp}${this.counter}`;
  }

  /** 延迟 */
  private sleep(milliseconds: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), milliseconds);
    });
  }

  /** 拼接 ArrayBuffer */
  private static concat(first: ArrayBuffer, second: ArrayBuffer): ArrayBuffer {
    if (first.byteLength === 0) {
      return second;
    }
    const total: Uint8Array = new Uint8Array(first.byteLength + second.byteLength);
    total.set(new Uint8Array(first), 0);
    total.set(new Uint8Array(second), first.byteLength);
    return total.buffer;
  }

  /** 请求头转字符串 */
  private static toText(data: ArrayBuffer): string {
    const bytes: Uint8Array = new Uint8Array(data);
    let text: string = '';
    const limit: number = Math.min(bytes.length, 8192);
    for (let index = 0; index < limit; index++) {
      text = text + String.fromCharCode(bytes[index]);
    }
    return text;
  }

  /** 字符串转字节 */
  private static encode(text: string): Uint8Array {
    const bytes: Uint8Array = new Uint8Array(text.length);
    for (let index = 0; index < text.length; index++) {
      bytes[index] = text.charCodeAt(index) & 0xFF;
    }
    return bytes;
  }
}
