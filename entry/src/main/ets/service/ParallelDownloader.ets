/**
 * 通用并行 Range 下载器。
 * 对支持 Range 的远端（WebDAV 文件 / 相册照片 DAV 地址）用多连接并行下载，
 * 各 worker 按绝对偏移写入同一文件，结束后校验总大小。失败由调用方回退单流下载。
 */

import { fileIo } from '@kit.CoreFileKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { CloudAccount } from '../model/Models';
import { AdaptiveRangePolicy } from './AdaptiveRangePolicy';
import { DownloadControl } from './DownloadControl';
import { HttpBinaryResult, HttpService } from './HttpService';
import { MediaDiagnostics } from './MediaDiagnostics';
import { Strings } from '../common/Strings';

/** 共享下载状态 */
interface DownloadState {
  nextOffset: number;
  completed: number;
  failed: boolean;
  lastError: string;
  httpVersion: string;
}

/** 并行 Range 下载器 */
export class ParallelDownloader {
  /** 低于该大小不走并行（单流更快、更省连接） */
  static readonly MIN_PARALLEL_BYTES: number = 4 * 1024 * 1024;
  /** 连接数（与媒体 Range 一致） */
  static readonly CONNECTIONS: number = AdaptiveRangePolicy.MAX_CONNECTIONS;

  /** 并行下载到本地文件；失败或取消时清理半成品并抛错 */
  static async download(account: CloudAccount, url: string, size: number, outputPath: string,
    onProgress: (percent: number) => void, control: DownloadControl): Promise<void> {
    if (size <= 0) {
      throw new Error('Unknown size; cannot download in parallel');
    }
    const seed: fileIo.File = fileIo.openSync(outputPath,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    fileIo.closeSync(seed);
    const state: DownloadState = {
      nextOffset: 0, completed: 0, failed: false, lastError: '', httpVersion: ''
    };
    const policy = new AdaptiveRangePolicy();
    const startedAt: number = Date.now();
    const workers: Promise<void>[] = [];
    for (let index = 0; index < ParallelDownloader.CONNECTIONS; index++) {
      workers.push(ParallelDownloader.worker(account, url, size, outputPath, policy, state,
        onProgress, control));
    }
    await Promise.all(workers);
    if (control.isCanceled()) {
      ParallelDownloader.removeFile(outputPath);
      throw new Error('Download cancelled');
    }
    if (state.failed || state.completed < size) {
      ParallelDownloader.removeFile(outputPath);
      throw new Error(state.lastError.length > 0
        ? `Parallel download failed: ${state.lastError}` : `Parallel download incomplete ${state.completed}/${size}`);
    }
    onProgress(100);
    const elapsed: number = Math.max(1, Date.now() - startedAt);
    MediaDiagnostics.log('download',
      `parallel done bytes=${size} conn=${ParallelDownloader.CONNECTIONS} ` +
      `http=${state.httpVersion.length > 0 ? state.httpVersion : 'unknown'} ` +
      `ms=${elapsed} mbps=${ParallelDownloader.mbps(size, elapsed)}`);
  }

  /** 单个下载 worker */
  private static async worker(account: CloudAccount, url: string, size: number,
    outputPath: string, policy: AdaptiveRangePolicy, state: DownloadState,
    onProgress: (percent: number) => void, control: DownloadControl): Promise<void> {
    let file: fileIo.File | null = null;
    let session: rcp.Session | null = null;
    try {
      file = fileIo.openSync(outputPath, fileIo.OpenMode.READ_WRITE);
      session = HttpService.createSession();
      while (!state.failed) {
        if (control.isCanceled()) {
          state.failed = true;
          break;
        }
        if (state.nextOffset >= size) {
          break;
        }
        const start: number = state.nextOffset;
        const chunk: number = policy.nextChunkSize(size - start);
        const end: number = Math.min(size - 1, start + chunk - 1);
        const expected: number = end - start + 1;
        state.nextOffset = end + 1;
        const begin: number = Date.now();
        let result: HttpBinaryResult | null = null;
        try {
          result = await HttpService.fetchRangeOnSession(session, url, account,
            `bytes=${start}-${end}`);
        } catch (error) {
          result = null;
        }
        const elapsed: number = Math.max(1, Date.now() - begin);
        if (result === null || result.body === undefined || result.code !== 206 ||
          result.body.byteLength !== expected) {
          if (result === null) {
            state.lastError = `range ${start}-${end} request failed`;
          } else {
            state.lastError = `range ${start}-${end} code=${result.code} ` +
              `got=${result.body !== undefined ? result.body.byteLength : -1} want=${expected}`;
          }
          policy.onResult(0, elapsed, false);
          state.failed = true;
          break;
        }
        if (state.httpVersion.length === 0 && result.httpVersion !== undefined) {
          state.httpVersion = result.httpVersion;
        }
        const written: number = fileIo.writeSync(file.fd, result.body, {
          offset: start,
          length: expected
        });        if (written !== expected) {
          state.lastError = `range ${start}-${end} wrote ${written}/${expected}`;
          policy.onResult(0, elapsed, false);
          state.failed = true;
          break;
        }
        state.completed += expected;
        onProgress(Math.min(99, Math.round(state.completed * 100 / size)));
        policy.onResult(expected, elapsed, true);
      }
    } catch (error) {
      state.failed = true;
      state.lastError = error instanceof Error ? error.message : 'Parallel download error';
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
      if (session !== null) {
        HttpService.closeSession(session);
      }
    }
  }

  /** 吞吐 MB/s（诊断用） */
  private static mbps(bytes: number, ms: number): string {
    if (bytes <= 0 || ms <= 0) {
      return '0';
    }
    const value: number = bytes / 1024 / 1024 / (ms / 1000);
    return `${Math.round(value * 10) / 10}`;
  }

  /** 删除文件（忽略异常） */
  private static removeFile(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      return;
    }
  }
}
