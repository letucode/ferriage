/**
 * 带鉴权的媒体数据源。
 * 实现 media.MediaSourceLoader，为 AVPlayer 提供 WebDAV / 本地文件的 Range 数据，
 * 避免自建本地 HTTP 代理；超出请求会通过 respondData 的返回值做背压。
 */

import { fileIo } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import { HttpBinaryResult, HttpService } from './HttpService';
import { MediaDiagnostics } from './MediaDiagnostics';

const READ_CHUNK: number = 2 * 1024 * 1024;
const MAX_PENDING_READS: number = 16;

/** 单个 Range 读取请求 */
interface ReadRequest {
  offset: number;
  length: number;
}

/** 单个资源句柄 */
interface LoaderHandle {
  uuid: number;
  request: media.MediaSourceLoadingRequest;
  closed: boolean;
  busy: boolean;
  pending: ReadRequest[];
}

/** 媒体加载器 */
export class DavMediaLoader implements media.MediaSourceLoader {
  private account: CloudAccount = createEmptyAccount();
  private url: string = '';
  private localPath: string = '';
  private mimeType: string = 'video/mp4';
  private totalSize: number = 0;
  private session: rcp.Session | null = null;
  private handles: Map<number, LoaderHandle> = new Map();
  private counter: number = 0;
  private growing: boolean = false;
  private done: boolean = false;
  private failed: boolean = false;

  constructor(account: CloudAccount, url: string, localPath: string, mimeType: string,
    totalSize: number, growing: boolean = false) {
    this.account = account;
    this.url = url;
    this.localPath = localPath;
    this.mimeType = mimeType.length > 0 ? mimeType : 'video/mp4';
    this.totalSize = totalSize;
    this.growing = growing;
    if (this.localPath.length > 0 && this.totalSize <= 0 && !growing) {
      this.totalSize = DavMediaLoader.statSize(this.localPath);
    }
  }

  /** 转码任务完成，允许读取到最终 EOF */
  markComplete(): void {
    this.growing = false;
    this.done = true;
    if (this.localPath.length > 0) {
      this.totalSize = DavMediaLoader.statSize(this.localPath);
    }
  }

  /** 转码任务失败，结束挂起读取 */
  markFailed(): void {
    this.failed = true;
    this.done = true;
    this.growing = false;
  }

  /** 打开资源 */
  open = (request: media.MediaSourceLoadingRequest): number => {
    this.counter++;
    const uuid: number = Date.now() % 1000000000 + this.counter;
    const handle: LoaderHandle = {
      uuid: uuid,
      request: request,
      closed: false,
      busy: false,
      pending: []
    };
    this.handles.set(uuid, handle);
    const header: Record<string, string> = {};
    header['Content-Type'] = this.mimeType;
    header['Accept-Ranges'] = 'bytes';
    if (this.totalSize > 0 && !this.growing) {
      header['Content-Length'] = `${this.totalSize}`;
    }
    try {
      request.respondHeader(uuid, header);
    } catch (error) {
      MediaDiagnostics.warn('loader', 'respondHeader failed');
    }
    MediaDiagnostics.log('loader', `open ${this.localPath.length > 0 ? 'local' : 'dav'} size=${this.totalSize}`);
    return uuid;
  };

  /** 读取请求 */
  read = (uuid: number, requestedOffset: number, requestedLength: number): void => {
    const handle: LoaderHandle | undefined = this.handles.get(uuid);
    if (handle === undefined || handle.closed) {
      return;
    }
    if (handle.pending.length >= MAX_PENDING_READS) {
      handle.pending.shift();
      MediaDiagnostics.warn('loader', 'read queue overflow, drop oldest');
    }
    handle.pending.push({ offset: requestedOffset, length: requestedLength });
    this.pump(handle);
  };

  /** 关闭句柄 */
  close = (uuid: number): void => {
    const handle: LoaderHandle | undefined = this.handles.get(uuid);
    if (handle !== undefined) {
      handle.closed = true;
      this.handles.delete(uuid);
    }
    if (this.handles.size === 0) {
      this.release();
    }
  };

  /** 释放会话 */
  release(): void {
    if (this.session !== null) {
      HttpService.closeSession(this.session);
      this.session = null;
    }
    this.handles.clear();
  }

  /** 串行处理读取，最新请求优先 */
  private async pump(handle: LoaderHandle): Promise<void> {
    if (handle.busy || handle.closed) {
      return;
    }
    handle.busy = true;
    try {
      while (handle.pending.length > 0 && !handle.closed) {
        const next: ReadRequest | undefined = handle.pending.shift();
        if (next === undefined) {
          break;
        }
        const offset: number = next.offset;
        let length: number = next.length;
        if (!this.growing && this.totalSize > 0 && offset >= this.totalSize) {
          this.finish(handle, media.LoadingRequestError.LOADING_ERROR_SUCCESS);
          break;
        }
        if (length <= 0) {
          length = this.totalSize > 0 ? Math.min(READ_CHUNK, this.totalSize - offset) : READ_CHUNK;
        }
        if (length <= 0) {
          this.finish(handle, media.LoadingRequestError.LOADING_ERROR_SUCCESS);
          break;
        }
        const body: ArrayBuffer | null = await this.readChunk(offset, length);
        if (body === null) {
          MediaDiagnostics.warn('loader', `read failed offset=${offset} length=${length}`);
          this.finish(handle, media.LoadingRequestError.LOADING_ERROR_ACCESS_TIMEOUT);
          break;
        }
        if (body.byteLength === 0) {
          if (this.growing && !this.done && !this.failed) {
            handle.pending.unshift(next);
            await DavMediaLoader.sleep(50);
            break;
          }
          this.finish(handle, media.LoadingRequestError.LOADING_ERROR_SUCCESS);
          break;
        }
        await this.push(handle, offset, body);
        if (handle.closed) {
          break;
        }
        if (!this.growing && this.totalSize > 0 && offset + body.byteLength >= this.totalSize) {
          this.finish(handle, media.LoadingRequestError.LOADING_ERROR_SUCCESS);
          break;
        }
        if (body.byteLength < length) {
          if (this.growing && !this.done && !this.failed) {
            next.offset = offset + body.byteLength;
            next.length = length - body.byteLength;
            handle.pending.unshift(next);
            await DavMediaLoader.sleep(50);
            break;
          }
          this.finish(handle, media.LoadingRequestError.LOADING_ERROR_SUCCESS);
          break;
        }
      }
    } finally {
      handle.busy = false;
      if (handle.pending.length > 0 && !handle.closed) {
        this.pump(handle);
      }
    }
  }

  /** 推送数据并处理背压 */
  private async push(handle: LoaderHandle, offset: number, buffer: ArrayBuffer): Promise<void> {
    let sent: number = 0;
    while (sent < buffer.byteLength && !handle.closed) {
      const chunk: ArrayBuffer = sent === 0 ? buffer : buffer.slice(sent);
      let accepted: number = 0;
      try {
        accepted = handle.request.respondData(handle.uuid, offset + sent, chunk);
      } catch (error) {
        handle.closed = true;
        return;
      }
      if (accepted === -2) {
        handle.closed = true;
        return;
      }
      if (accepted === -3) {
        await DavMediaLoader.sleep(50);
        continue;
      }
      if (accepted <= 0) {
        await DavMediaLoader.sleep(20);
        continue;
      }
      sent += Math.min(accepted, chunk.byteLength);
    }
  }

  /** 读取一段数据 */
  private async readChunk(offset: number, length: number): Promise<ArrayBuffer | null> {
    if (this.localPath.length > 0) {
      if (!this.growing) {
        return DavMediaLoader.readFileChunk(this.localPath, offset, length);
      }
      const deadline: number = Date.now() + 20000;
      while (true) {
        if (this.failed) {
          return null;
        }
        const size: number = DavMediaLoader.statSize(this.localPath);
        if (size > offset) {
          const want: number = Math.min(length, size - offset);
          return DavMediaLoader.readFileChunk(this.localPath, offset, want);
        }
        if (this.done) {
          return new ArrayBuffer(0);
        }
        if (Date.now() > deadline) {
          return null;
        }
        await DavMediaLoader.sleep(50);
      }
    }
    let session: rcp.Session | null = this.session;
    if (session === null) {
      session = HttpService.createSession();
      this.session = session;
    }
    const end: number = offset + length - 1;
    try {
      const result: HttpBinaryResult = await HttpService.fetchRangeOnSession(session, this.url,
        this.account, `bytes=${offset}-${end}`);
      if (result.code >= 400 || result.body === undefined) {
        return null;
      }
      if (result.code === 200 && offset > 0) {
        return null;
      }
      const contentRange: string = result.contentRange !== undefined ? result.contentRange : '';
      if (result.code === 206 && contentRange.length > 0) {
        const start: number = DavMediaLoader.rangeStart(contentRange);
        if (start >= 0 && start !== offset) {
          MediaDiagnostics.warn('loader',
            `range mismatch offset=${offset} contentRange=${contentRange}`);
          return null;
        }
      }
      return result.body;
    } catch (error) {
      return null;
    }
  }

  /** 结束资源 */
  private finish(handle: LoaderHandle, state: media.LoadingRequestError): void {
    try {
      handle.request.finishLoading(handle.uuid, state);
    } catch (error) {
      return;
    }
  }

  /** 读取本地文件片段 */
  private static readFileChunk(path: string, offset: number, length: number): ArrayBuffer | null {
    try {
      const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const buffer: ArrayBuffer = new ArrayBuffer(length);
        const read: number = fileIo.readSync(file.fd, buffer, { offset: offset, length: length });
        return read < length ? buffer.slice(0, read) : buffer;
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      return null;
    }
  }

  /** 解析 Content-Range 起点；格式非法返回 -1 */
  private static rangeStart(contentRange: string): number {
    const prefix: number = contentRange.indexOf('bytes');
    if (prefix < 0) {
      return -1;
    }
    const dash: number = contentRange.indexOf('-', prefix);
    if (dash < 0) {
      return -1;
    }
    const startText: string = contentRange.substring(prefix + 5, dash).trim();
    const start: number = Number(startText);
    return Number.isFinite(start) ? start : -1;
  }

  /** 文件大小 */
  private static statSize(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return 0;
    }
  }

  /** 延迟 */
  private static sleep(milliseconds: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), milliseconds);
    });
  }
}
