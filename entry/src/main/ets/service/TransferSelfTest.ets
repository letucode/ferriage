/**
 * 上传/下载回环自检。
 * 由 EntryAbility 读取 want 参数（aa start --ps selftest transfer）触发：
 * 生成小文件(约200KB，单 PUT)与大文件(约12MB，并行分块上传)，
 * 上传后校验远端大小，再下载回本地比对 MD5 与大小，最后清理。
 * 用于自动验证并行传输与"上传损坏修复"是否生效。只写临时文件并自清理。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { CloudAccount } from '../model/Models';
import { CloudService } from './CloudService';
import { DownloadControl } from './DownloadControl';
import { MediaDiagnostics } from './MediaDiagnostics';
import { ParallelDownloader } from './ParallelDownloader';

const SMALL_SIZE: number = 200 * 1024;
const LARGE_SIZE: number = 64 * 1024 * 1024;

/** 上传下载回环自检 */
export class TransferSelfTest {
  /** 入口 */
  static async run(context: common.UIAbilityContext, account: CloudAccount): Promise<void> {
    if (!account.loggedIn) {
      MediaDiagnostics.log('selftest', 'FAIL no-account');
      return;
    }
    const dir: string = `${context.cacheDir}/selftest`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (error) {
      MediaDiagnostics.error('selftest', 'mkdir fail');
      return;
    }
    MediaDiagnostics.log('selftest', `transfer begin server=${account.serverUrl}`);
    try {
      await CloudService.ensureFolder(account, 'Selftest');
    } catch (error) {
      MediaDiagnostics.warn('selftest', 'ensure folder failed');
    }
    const stamp: number = Date.now();
    const smallPath: string = `${dir}/small-${stamp}.bin`;
    const largePath: string = `${dir}/large-${stamp}.bin`;
    try {
      await TransferSelfTest.roundTrip(context, account, smallPath, SMALL_SIZE, 'small', true, stamp);
      await TransferSelfTest.roundTrip(context, account, largePath, LARGE_SIZE, 'large', false, stamp);
      MediaDiagnostics.log('selftest', 'transfer done');
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'unknown';
      MediaDiagnostics.error('selftest', `transfer ERROR ${message}`);
    } finally {
      TransferSelfTest.remove(smallPath);
      TransferSelfTest.remove(largePath);
      TransferSelfTest.remove(`${smallPath}.back`);
      TransferSelfTest.remove(`${largePath}.back`);
    }
  }

  /** 单个文件上传+下载回环 */
  private static async roundTrip(context: common.UIAbilityContext, account: CloudAccount,
    localPath: string, size: number, label: string, singlePut: boolean, stamp: number): Promise<void> {
    TransferSelfTest.writePattern(localPath, size);
    const localMd5: string = await CloudService.md5OfFile(localPath);
    const remoteName: string = `selftest-${label}-${stamp}.bin`;
    const remotePath: string = `Selftest/${remoteName}`;
    const uploadStart: number = Date.now();
    let uploadOk: boolean = false;
    let uploadError: string = '';
    try {
      if (singlePut) {
        const bytes: ArrayBuffer = TransferSelfTest.readAll(localPath, size);
        await CloudService.uploadFile(account, remotePath, bytes, '', `MD5:${localMd5}`);
      } else {
        await CloudService.chunkedUploadFile(account, remotePath, localPath, size, context,
          (uploaded: number, total: number): void => {});
      }
      uploadOk = true;
    } catch (error) {
      uploadError = error instanceof Error ? error.message : 'upload fail';
    }
    const uploadMs: number = Date.now() - uploadStart;
    const remoteSize: number = uploadOk ? await CloudService.remoteSize(account, remotePath) : -1;
    const sizeOk: boolean = remoteSize === size;
    const uploadPass: boolean = uploadOk && sizeOk;
    const uploadReason: string = uploadPass ? '' : ` reason=${uploadOk ? 'size' : uploadError}`;
    MediaDiagnostics.log('selftest',
      `upload ${uploadPass ? 'PASS' : 'FAIL'} kind=${label} size=${size} local=${localMd5} ` +
      `remote=${remoteSize} ms=${uploadMs} mbps=${TransferSelfTest.mbps(size, uploadMs)}${uploadReason}`);

    const downloadPath: string = `${localPath}.back`;
    const downloadStart: number = Date.now();
    let downloadOk: boolean = false;
    let downloadError: string = '';
    if (uploadPass) {
      try {
        if (singlePut) {
          const got: ArrayBuffer | undefined = await CloudService.downloadBytes(account, remotePath);
          if (got === undefined) {
            throw new Error('download empty');
          }
          TransferSelfTest.writeAll(downloadPath, got);
        } else {
          const control = new DownloadControl();
          await ParallelDownloader.download(account, CloudService.fileUrl(account, remotePath), size,
            downloadPath, (percent: number): void => {}, control);
        }
        const gotMd5: string = await CloudService.md5OfFile(downloadPath);
        const gotSize: number = TransferSelfTest.sizeOf(downloadPath);
        downloadOk = gotMd5 === localMd5 && gotSize === size;
        if (!downloadOk) {
          downloadError = `md5/size ${gotMd5}/${gotSize}`;
        }
      } catch (error) {
        downloadError = error instanceof Error ? error.message : 'download fail';
      }
    } else {
      downloadError = 'upload failed';
    }
    const downloadMs: number = Date.now() - downloadStart;
    const downloadReason: string = downloadOk ? '' : ` reason=${downloadError}`;
    MediaDiagnostics.log('selftest',
      `download ${downloadOk ? 'PASS' : 'FAIL'} kind=${label} size=${size} ms=${downloadMs} ` +
      `mbps=${TransferSelfTest.mbps(size, downloadMs)}${downloadReason}`);

    if (uploadOk) {
      try {
        await CloudService.deleteByPath(account, remotePath);
      } catch (error) {
        MediaDiagnostics.warn('selftest', 'cleanup fail');
      }
    }
    TransferSelfTest.remove(downloadPath);
  }

  /** 吞吐 MB/s（诊断用） */
  private static mbps(bytes: number, ms: number): string {
    if (bytes <= 0 || ms <= 0) {
      return '0';
    }
    const value: number = bytes / 1024 / 1024 / (ms / 1000);
    return `${Math.round(value * 10) / 10}`;
  }

  /** 写入可复现的伪随机内容 */
  private static writePattern(path: string, size: number): void {
    const file: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      const step: number = 1024 * 1024;
      let offset: number = 0;
      while (offset < size) {
        const length: number = Math.min(step, size - offset);
        const buffer: ArrayBuffer = new ArrayBuffer(length);
        const view: Uint8Array = new Uint8Array(buffer);
        for (let index = 0; index < length; index++) {
          view[index] = ((offset + index) * 31 + 7) & 0xff;
        }
        fileIo.writeSync(file.fd, buffer, { offset: offset, length: length });
        offset += length;
      }
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 读取整个文件到内存 */
  private static readAll(path: string, size: number): ArrayBuffer {
    const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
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
        total += got;
      }
      if (total !== size) {
        throw new Error(`readAll ${total}/${size}`);
      }
      return buffer;
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 写入内存字节到文件 */
  private static writeAll(path: string, bytes: ArrayBuffer): void {
    const file: fileIo.File = fileIo.openSync(path,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, bytes, { offset: 0, length: bytes.byteLength });
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 文件大小 */
  private static sizeOf(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return -1;
    }
  }

  /** 删除文件 */
  private static remove(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      return;
    }
  }
}
