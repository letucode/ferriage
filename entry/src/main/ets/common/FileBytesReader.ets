/**
 * 本地文件字节读取工具。
 * 备份链路共用：一次性读取 URI 全部字节，超过上限直接抛错以避免 OOM。
 */

import { fileIo } from '@kit.CoreFileKit';

/** 流式读取块大小 */
const READ_STEP: number = 256 * 1024;

/** 本地文件快照：大小与修改时间 */
export class LocalFileSnapshot {
  size: number = 0;
  mtime: number = 0;
}

/** 文件字节读取器 */
export class FileBytesReader {
  /** 读取本地文件当前快照；URI stat 失败时回退 fd stat，仍失败返回 null */
  static snapshotOf(uri: string): LocalFileSnapshot | null {
    try {
      const stat: fileIo.Stat = fileIo.statSync(uri);
      const snapshot: LocalFileSnapshot = new LocalFileSnapshot();
      snapshot.size = stat.size;
      snapshot.mtime = stat.mtime;
      return snapshot;
    } catch (uriError) {
      // 部分媒体/文档 URI 仅支持打开后按 fd 取大小，继续回退
    }
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      const snapshot: LocalFileSnapshot = new LocalFileSnapshot();
      snapshot.size = stat.size;
      snapshot.mtime = stat.mtime;
      return snapshot;
    } catch (error) {
      return null;
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 读取本地文件当前大小；URI stat 失败时回退 fd stat，仍失败返回 -1 */
  static sizeOf(uri: string): number {
    const snapshot: LocalFileSnapshot | null = FileBytesReader.snapshotOf(uri);
    return snapshot !== null ? snapshot.size : -1;
  }

  /** 读取 URI 全部字节；超过 maxBytes 抛错 */
  static read(uri: string, maxBytes: number): ArrayBuffer {
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      if (size > maxBytes) {
        throw new Error('File too large to buffer; will retry next time');
      }
      if (size > 0) {
        const buffer: ArrayBuffer = new ArrayBuffer(size);
        const target: Uint8Array = new Uint8Array(buffer);
        let total: number = 0;
        while (total < size) {
          const remaining: number = size - total;
          const temp: ArrayBuffer = new ArrayBuffer(remaining);
          const got: number = fileIo.readSync(file.fd, temp, { offset: total, length: remaining });
          if (got <= 0) {
            break;
          }
          target.set(new Uint8Array(temp, 0, got), total);
          total = total + got;
        }
        if (total !== size) {
          throw new Error(`Incomplete read ${total}/${size}`);
        }
        return buffer;
      }
      const parts: Uint8Array[] = [];
      let total: number = 0;
      while (true) {
        const temp: ArrayBuffer = new ArrayBuffer(READ_STEP);
        const got: number = fileIo.readSync(file.fd, temp);
        if (got <= 0) {
          break;
        }
        parts.push(new Uint8Array(temp, 0, got));
        total = total + got;
        if (total > maxBytes) {
          throw new Error('File too large to buffer; will retry next time');
        }
      }
      const buffer: ArrayBuffer = new ArrayBuffer(total);
      const target: Uint8Array = new Uint8Array(buffer);
      let offset: number = 0;
      for (let index = 0; index < parts.length; index++) {
        target.set(parts[index], offset);
        offset = offset + parts[index].length;
      }
      return buffer;
    } finally {
      fileIo.closeSync(file);
    }
  }
}
