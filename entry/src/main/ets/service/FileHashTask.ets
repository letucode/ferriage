/**
 * 文件哈希后台任务。
 * 在 TaskPool 中流式计算大文件哈希，避免占用 UI 线程并与上传 I/O 竞争。
 */

import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

/** TaskPool 中的文件哈希计算 */
@Concurrent
export function hashFileTask(path: string, algorithm: string): string {
  const md = cryptoFramework.createMd(algorithm);
  const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const size: number = fileIo.statSync(file.fd).size;
    const step: number = 1024 * 1024;
    let offset: number = 0;
    while (offset < size) {
      const length: number = Math.min(step, size - offset);
      const chunk: ArrayBuffer = new ArrayBuffer(length);
      const target: Uint8Array = new Uint8Array(chunk);
      let total: number = 0;
      while (total < length) {
        const part: ArrayBuffer = new ArrayBuffer(length - total);
        const got: number = fileIo.readSync(file.fd, part, {
          offset: offset + total,
          length: length - total
        });
        if (got <= 0) {
          throw new Error(`Failed to read file ${total}/${length}`);
        }
        target.set(new Uint8Array(part, 0, got), total);
        total += got;
      }
      md.updateSync({ data: target });
      offset += length;
    }
  } finally {
    fileIo.closeSync(file);
  }
  const digest: cryptoFramework.DataBlob = md.digestSync();
  let hex: string = '';
  for (let index = 0; index < digest.data.length; index++) {
    hex = hex + digest.data[index].toString(16).padStart(2, '0');
  }
  return hex;
}

/** TaskPool 中一次读取同时计算两个哈希，返回 "hexA|hexB" */
@Concurrent
export function hashFilePairTask(path: string, algoA: string, algoB: string): string {
  const mdA = cryptoFramework.createMd(algoA);
  const mdB = cryptoFramework.createMd(algoB);
  const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const size: number = fileIo.statSync(file.fd).size;
    const step: number = 1024 * 1024;
    let offset: number = 0;
    while (offset < size) {
      const length: number = Math.min(step, size - offset);
      const chunk: ArrayBuffer = new ArrayBuffer(length);
      const target: Uint8Array = new Uint8Array(chunk);
      let total: number = 0;
      while (total < length) {
        const part: ArrayBuffer = new ArrayBuffer(length - total);
        const got: number = fileIo.readSync(file.fd, part, {
          offset: offset + total,
          length: length - total
        });
        if (got <= 0) {
          throw new Error(`Failed to read file ${total}/${length}`);
        }
        target.set(new Uint8Array(part, 0, got), total);
        total += got;
      }
      mdA.updateSync({ data: target });
      mdB.updateSync({ data: target });
      offset += length;
    }
  } finally {
    fileIo.closeSync(file);
  }
  const digestA: cryptoFramework.DataBlob = mdA.digestSync();
  const digestB: cryptoFramework.DataBlob = mdB.digestSync();
  let hexA: string = '';
  for (let index = 0; index < digestA.data.length; index++) {
    hexA = hexA + digestA.data[index].toString(16).padStart(2, '0');
  }
  let hexB: string = '';
  for (let index = 0; index < digestB.data.length; index++) {
    hexB = hexB + digestB.data[index].toString(16).padStart(2, '0');
  }
  return `${hexA}|${hexB}`;
}

