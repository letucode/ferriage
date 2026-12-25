/**
 * 媒体并行 Range 自检。
 * 由 EntryAbility 读取 want 参数（aa start --ps selftest 1）触发：
 * 自动发现当前账号内的一个视频与一个音频文件，对本地代理发起受控有界 Range 请求，
 * 校验字节与直连基线一致、窗口动态增长(2MB→最高16MB)、填充并发(≥2)，
 * 输出结构化 PASS/FAIL 日志供外部脚本断言。只读远端，不修改任何文件。
 */

import { CloudAccount, CloudFile } from '../model/Models';
import { CloudService } from './CloudService';
import { HttpBinaryResult, HttpService } from './HttpService';
import { MediaDiagnostics } from './MediaDiagnostics';
import { MediaStreamServer, StreamDiag, StreamSource } from './MediaStreamServer';

const WINDOW_MIN: number = 2 * 1024 * 1024;
const SAMPLE_BYTES: number = 64 * 1024;
const READ_CHUNK: number = 1024 * 1024;
const MAX_DRIVE_BYTES: number = 18 * 1024 * 1024;
const MAX_DRIVE_STEPS: number = 24;
const DISCOVER_DEPTH: number = 3;
const FOLDER_BUDGET: number = 16;
const WINDOW_GROW_THRESHOLD: number = 4 * 1024 * 1024;

/** 发现结果 */
interface MediaDiscovery {
  video: CloudFile | null;
  audio: CloudFile | null;
}

/** 单项自检结果 */
interface SelfTestResult {
  label: string;
  status: string;
  reason: string;
  maxWindow: number;
  maxConn: number;
}

/** 媒体并行 Range 自检 */
export class MediaRangeSelfTest {
  /** 入口：自检视频与音频 */
  static async run(account: CloudAccount): Promise<void> {
    if (!account.loggedIn) {
      MediaDiagnostics.log('selftest', 'FAIL no-account');
      return;
    }
    try {
      MediaDiagnostics.log('selftest',
        `begin server=${account.serverUrl} user=${account.userId}`);
      const found: MediaDiscovery = await MediaRangeSelfTest.discover(account);
      const video: SelfTestResult = await MediaRangeSelfTest.probeMedia(account, found.video, 'video');
      const audio: SelfTestResult = await MediaRangeSelfTest.probeMedia(account, found.audio, 'audio');
      MediaDiagnostics.log('selftest', `done video=${video.status} audio=${audio.status}`);
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'unknown';
      MediaDiagnostics.error('selftest', `ERROR ${message}`);
    }
  }

  /** 发现一个视频与一个音频文件 */
  private static async discover(account: CloudAccount): Promise<MediaDiscovery> {
    const result: MediaDiscovery = { video: null, audio: null };
    const roots: string[] = ['', 'Photos', 'Movies', 'Music', 'Documents', 'Documents/Music'];
    for (let index = 0; index < account.mediaPaths.length; index++) {
      const path: string = account.mediaPaths[index];
      if (path.length > 0 && roots.indexOf(path) < 0) {
        roots.push(path);
      }
    }
    for (let index = 0; index < roots.length; index++) {
      if (result.video !== null && result.audio !== null) {
        break;
      }
      try {
        const items: CloudFile[] = await CloudService.listFolder(account, roots[index]);
        await MediaRangeSelfTest.scan(account, items, result, DISCOVER_DEPTH, FOLDER_BUDGET);
      } catch (error) {
        continue;
      }
    }
    return result;
  }

  /** 递归扫描目录 */
  private static async scan(account: CloudAccount, items: CloudFile[], result: MediaDiscovery,
    depth: number, budget: number): Promise<void> {
    const folders: CloudFile[] = [];
    for (let index = 0; index < items.length; index++) {
      if (result.video !== null && result.audio !== null) {
        return;
      }
      const item: CloudFile = items[index];
      if (item.isDir) {
        if (depth > 0) {
          folders.push(item);
        }
        continue;
      }
      if (result.video === null && MediaRangeSelfTest.isVideo(item)) {
        result.video = item;
        continue;
      }
      if (result.audio === null && MediaRangeSelfTest.isAudio(item)) {
        result.audio = item;
      }
    }
    const limit: number = Math.min(folders.length, budget);
    for (let index = 0; index < limit; index++) {
      if (result.video !== null && result.audio !== null) {
        return;
      }
      try {
        const children: CloudFile[] = await CloudService.listFolder(account, folders[index].path);
        await MediaRangeSelfTest.scan(account, children, result, depth - 1, budget);
      } catch (error) {
        continue;
      }
    }
  }

  /** 视频判定 */
  private static isVideo(file: CloudFile): boolean {
    if (file.mimeType.startsWith('video/')) {
      return true;
    }
    const name: string = file.name.toLowerCase();
    return name.endsWith('.mp4') || name.endsWith('.mov') || name.endsWith('.m4v') ||
      name.endsWith('.mkv') || name.endsWith('.webm') || name.endsWith('.avi') ||
      name.endsWith('.3gp') || name.endsWith('.ts');
  }

  /** 音频判定 */
  private static isAudio(file: CloudFile): boolean {
    if (file.mimeType.startsWith('audio/')) {
      return true;
    }
    const name: string = file.name.toLowerCase();
    return name.endsWith('.mp3') || name.endsWith('.m4a') || name.endsWith('.aac') ||
      name.endsWith('.flac') || name.endsWith('.ogg') || name.endsWith('.opus') ||
      name.endsWith('.wav') || name.endsWith('.mka');
  }

  /** 单个媒体自检 */
  private static async probeMedia(account: CloudAccount, file: CloudFile | null,
    label: string): Promise<SelfTestResult> {
    if (file === null) {
      MediaDiagnostics.log('selftest', `${label} SKIP reason=no-file`);
      return { label: label, status: 'SKIP', reason: 'no-file', maxWindow: 0, maxConn: 0 };
    }
    const proxy: StreamSource = await MediaStreamServer.shared().registerProxy(account, file);
    if (proxy.url.length === 0 || proxy.token.length === 0) {
      MediaDiagnostics.log('selftest', `${label} FAIL file=${file.name} reason=proxy`);
      return { label: label, status: 'FAIL', reason: 'proxy', maxWindow: 0, maxConn: 0 };
    }
    const size: number = file.size > 0 ? file.size : 0;
    let bytesOk: boolean = false;
    let rangeOk: boolean = true;
    let maxWindow: number = 0;
    let maxConn: number = 0;
    try {
      const sampleEnd: number = size > 0 ? Math.min(size - 1, SAMPLE_BYTES - 1)
        : SAMPLE_BYTES - 1;
      const range: string = `bytes=0-${sampleEnd}`;
      const baseline: HttpBinaryResult | null = await MediaRangeSelfTest.safeRange(
        CloudService.fileUrl(account, file.path), account, range);
      const proxied: HttpBinaryResult | null = await MediaRangeSelfTest.safeRange(
        proxy.url, account, range);
      bytesOk = MediaRangeSelfTest.sameBytes(baseline, proxied);
      if (!bytesOk) {
        MediaDiagnostics.warn('selftest',
          `${label} baseline mismatch code=${proxied === null ? -1 : proxied.code}`);
      }
      const seed: StreamDiag = MediaStreamServer.shared().diagOf(proxy.token);
      if (seed.windowSize > maxWindow) {
        maxWindow = seed.windowSize;
      }
      if (seed.connections > maxConn) {
        maxConn = seed.connections;
      }
      let cursor: number = 0;
      let read: number = 0;
      let steps: number = 0;
      while (cursor < size && read < MAX_DRIVE_BYTES && steps < MAX_DRIVE_STEPS) {
        const end: number = Math.min(size - 1, cursor + READ_CHUNK - 1);
        const expected: number = end - cursor + 1;
        const part: HttpBinaryResult | null = await MediaRangeSelfTest.safeRange(
          proxy.url, account, `bytes=${cursor}-${end}`);
        const got: number = part !== null && part.body !== undefined ? part.body.byteLength : -1;
        const code: number = part !== null ? part.code : -1;
        if (part === null || code < 200 || code >= 300 || got !== expected) {
          rangeOk = false;
          MediaDiagnostics.warn('selftest',
            `${label} range fail cursor=${cursor} expected=${expected} got=${got} code=${code}`);
          break;
        }
        read += expected;
        cursor = end + 1;
        steps += 1;
        const diag: StreamDiag = MediaStreamServer.shared().diagOf(proxy.token);
        if (diag.windowSize > maxWindow) {
          maxWindow = diag.windowSize;
        }
        if (diag.connections > maxConn) {
          maxConn = diag.connections;
        }
      }
    } finally {
      MediaStreamServer.shared().release(proxy.token);
    }
    let windowOk: boolean = true;
    if (size > WINDOW_GROW_THRESHOLD) {
      windowOk = maxWindow > WINDOW_MIN;
    }
    // 小文件一次 Range 就取完，无法体现多连接，不据此判失败
    const needConn: boolean = size > WINDOW_GROW_THRESHOLD;
    const pass: boolean = bytesOk && rangeOk && windowOk && (!needConn || maxConn >= 2);
    let reason: string = '';
    if (!bytesOk) {
      reason = 'bytes';
    } else if (!rangeOk) {
      reason = 'range';
    } else if (!windowOk) {
      reason = 'window';
    } else if (needConn && maxConn < 2) {
      reason = 'conn';
    }
    const status: string = pass ? 'PASS' : 'FAIL';
    const suffix: string = pass ? '' : ` reason=${reason}`;
    MediaDiagnostics.log('selftest',
      `${label} ${status} file=${file.name} size=${size} bytesOK=${bytesOk ? 1 : 0} ` +
      `rangeOK=${rangeOk ? 1 : 0} maxWin=${maxWindow} maxConn=${maxConn}${suffix}`);
    return { label: label, status: status, reason: reason, maxWindow: maxWindow, maxConn: maxConn };
  }

  /** 安全 Range 请求（异常返回 null） */
  private static async safeRange(url: string, account: CloudAccount,
    range: string): Promise<HttpBinaryResult | null> {
    try {
      return await HttpService.getBinaryRange(url, account, range);
    } catch (error) {
      return null;
    }
  }

  /** 比对两段字节是否完全一致 */
  private static sameBytes(first: HttpBinaryResult | null, second: HttpBinaryResult | null): boolean {
    if (first === null || second === null) {
      return false;
    }
    if (first.code < 200 || first.code >= 300 || second.code < 200 || second.code >= 300) {
      return false;
    }
    const left: ArrayBuffer | undefined = first.body;
    const right: ArrayBuffer | undefined = second.body;
    if (left === undefined || right === undefined) {
      return false;
    }
    if (left.byteLength !== right.byteLength || left.byteLength === 0) {
      return false;
    }
    const a: Uint8Array = new Uint8Array(left);
    const b: Uint8Array = new Uint8Array(right);
    for (let index = 0; index < a.length; index++) {
      if (a[index] !== b[index]) {
        return false;
      }
    }
    return true;
  }
}
