/**
 * 用户下载统一服务。
 * 先选择保存位置，再流式下载；文件与相册照片支持断点续传，所有任务支持进度与取消。
 */

import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { zlib, BusinessError } from '@kit.BasicServicesKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { CloudAccount, CloudFile } from '../model/Models';
import { PhotoAlbum, createEmptyPhotoAlbum } from '../model/PhotoAlbum';
import { AccountIdentity } from '../common/AccountIdentity';
import { AccountStore } from './AccountStore';
import { AlbumsService } from './AlbumsService';
import { CloudService } from './CloudService';
import { DownloadControl } from './DownloadControl';
import { MediaDiagnostics } from './MediaDiagnostics';
import { ParallelDownloader } from './ParallelDownloader';
import { TransferPerf } from './TransferPerf';
import { TransferStore } from './TransferStore';
import { ErrorMapper } from '../common/ErrorMapper';
import { albumKeyOf } from '../common/AlbumIdentity';
import { albumPhotoDisplayName } from '../common/AlbumPhotoName';
import { AppError, AppErrorCode, UiErrorKind } from '../common/AppError';
import { Strings } from '../common/Strings';

/** 下载条目类型 */
export enum DownloadItemKind {
  File,
  FolderZip,
  AlbumPhoto,
  AlbumArchive
}

/** 下载最终状态 */
export enum DownloadStatus {
  Saved,
  Canceled,
  Failed
}

/** 单个下载条目 */
export class DownloadItem {
  kind: DownloadItemKind;
  key: string;
  fileName: string;
  remoteName: string;
  remotePath: string;
  albumName: string;
  size: number;
  etag: string;
  album: PhotoAlbum;

  constructor(kind: DownloadItemKind, key: string, fileName: string, remoteName: string,
    remotePath: string, albumName: string, size: number, etag: string, album: PhotoAlbum) {
    this.kind = kind;
    this.key = key;
    this.fileName = fileName;
    this.remoteName = remoteName;
    this.remotePath = remotePath;
    this.albumName = albumName;
    this.size = size;
    this.etag = etag;
    this.album = album;
  }
}

/** 下载进度回调 */
export class DownloadCallbacks {
  onStage: (text: string) => void = () => {};
  onProgress: (percent: number) => void = () => {};
  /** 进度不可测量时通知 UI 切换为不确定（恒动）动画；true=不确定，false=可测量 */
  onIndeterminate: (indeterminate: boolean) => void = () => {};
}

/** 下载结果 */
export class DownloadResult {
  status: DownloadStatus;
  savedCount: number;
  totalCount: number;
  message: string;

  constructor(status: DownloadStatus, savedCount: number, totalCount: number, message: string) {
    this.status = status;
    this.savedCount = savedCount;
    this.totalCount = totalCount;
    this.message = message;
  }
}

interface CacheState {
  path: string;
  startOffset: number;
  checkpointKey: string;
}

/** 文件夹本地兜底打包：文件总数与递归深度上限 */
const MAX_FOLDER_FILES: number = 20000;
const MAX_FOLDER_DEPTH: number = 32;

/** 递归列目录栈节点 */
interface FolderScanEntry {
  path: string;
  depth: number;
}

export class DownloadService {
  /** 文件下载条目 */
  static fileItem(file: CloudFile): DownloadItem {
    return new DownloadItem(DownloadItemKind.File, `file:${file.path}`,
      DownloadService.safeName(file.name), file.name, file.path, '', file.size, file.etag,
      createEmptyPhotoAlbum());
  }

  /** 文件夹 ZIP 下载条目 */
  static folderZipItem(folder: CloudFile): DownloadItem {
    return new DownloadItem(DownloadItemKind.FolderZip, `folder:${folder.path}`,
      `${DownloadService.safeName(folder.name)}.zip`, '', folder.path, '', folder.size, folder.etag,
      createEmptyPhotoAlbum());
  }

  /** 相册照片下载条目 */
  static albumPhotoItem(album: PhotoAlbum, photo: CloudFile): DownloadItem {
    return new DownloadItem(DownloadItemKind.AlbumPhoto,
      `album-photo:${albumKeyOf(album)}:${photo.name}`,
      DownloadService.safeName(albumPhotoDisplayName(photo)), photo.name, photo.path,
      album.name, photo.size, photo.etag, album);
  }

  /** 相册 ZIP 下载条目 */
  static albumArchiveItem(album: PhotoAlbum): DownloadItem {
    return new DownloadItem(DownloadItemKind.AlbumArchive, `album-archive:${albumKeyOf(album)}`,
      `${DownloadService.safeName(album.name)}.zip`, '', '', album.name, 0, '', album);
  }

  /** 执行选择位置并下载全部条目 */
  static async download(context: common.UIAbilityContext, account: CloudAccount,
    items: DownloadItem[], control: DownloadControl,
    callbacks: DownloadCallbacks): Promise<DownloadResult> {
    const totalStart: number = Date.now();
    if (items.length === 0) {
      return new DownloadResult(DownloadStatus.Saved, 0, 0, '');
    }
    // 相册照片使用原始文件名后可能出现重名，保存选择器要求名称唯一
    const names: string[] = [];
    for (let index = 0; index < items.length; index++) {
      const base: string = items[index].fileName.length > 0 ? items[index].fileName : 'file';
      const name: string = DownloadService.uniqueName(names, base, index);
      names.push(name);
      items[index].fileName = name;
    }
    let uris: string[] = [];
    const pickerStart: number = Date.now();
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = names;
      uris = await new picker.DocumentViewPicker(context).save(options);
      TransferPerf.log('download_picker',
        `files=${items.length} selected=${uris.length} ms=${Date.now() - pickerStart}`);
    } catch (error) {
      return new DownloadResult(DownloadStatus.Failed, 0, items.length,
        Strings.text($r('app.string.error_cannot_open_save_location').id));
    }
    if (uris.length !== items.length) {
      return new DownloadResult(DownloadStatus.Canceled, 0, items.length, '');
    }
    callbacks.onProgress(0);
    let savedCount: number = 0;
    // 整体进度按大小加权：所有条目大小已知时按字节，否则回退平均分片
    let totalWeight: number = 0;
    let allSized: boolean = items.length > 0;
    for (let k = 0; k < items.length; k++) {
      if (items[k].size > 0) {
        totalWeight += items[k].size;
      } else {
        allSized = false;
      }
    }
    let completedWeight: number = 0;
    for (let index = 0; index < items.length; index++) {
      if (control.isCanceled()) {
        return new DownloadResult(DownloadStatus.Canceled, savedCount, items.length, '');
      }
      const item: DownloadItem = items[index];
      const itemName: string = DownloadService.displayName(item);
      const downloadingLabel: string = items.length > 1
        ? Strings.text($r('app.string.transfer_stage_downloading').id, [index + 1, items.length, itemName])
        : Strings.text($r('app.string.transfer_stage_downloading_single').id, [itemName]);
      const packagingLabel: string = items.length > 1
        ? Strings.text($r('app.string.transfer_stage_packaging_batch').id, [index + 1, items.length, itemName])
        : Strings.text($r('app.string.transfer_stage_packaging_single').id, [itemName]);
      const savingLabel: string = items.length > 1
        ? Strings.text($r('app.string.transfer_stage_saving_batch').id, [index + 1, items.length])
        : Strings.text($r('app.string.transfer_stage_saving').id);
      callbacks.onStage(downloadingLabel);
      const basePercent: number = Math.floor(index * 100 / items.length);
      const spanPercent: number = 100 / items.length;
      const itemStart: number = Date.now();
      try {
        await DownloadService.downloadItem(context, account, item, uris[index], control,
          (percent: number): void => {
            let overall: number;
            if (allSized && totalWeight > 0) {
              const done: number = completedWeight + item.size * percent / 100;
              overall = Math.min(99, Math.floor(done * 100 / totalWeight));
            } else {
              overall = Math.min(99, Math.floor(basePercent + percent * spanPercent / 100));
            }
            callbacks.onProgress(overall);
          },
          (text: string): void => {
            callbacks.onStage(text);
          },
          (flag: boolean): void => {
            callbacks.onIndeterminate(flag);
          },
          packagingLabel, downloadingLabel, savingLabel);
        TransferPerf.log('download_item',
          `index=${index + 1} size=${item.size} ms=${Date.now() - itemStart}`);
        savedCount++;
        completedWeight += item.size > 0 ? item.size : 0;
      } catch (error) {
        if (control.isCanceled()) {
          return new DownloadResult(DownloadStatus.Canceled, savedCount, items.length, '');
        }
        const message: string = ErrorMapper.toUserText(error, $r('app.string.error_download').id);
        return new DownloadResult(DownloadStatus.Failed, savedCount, items.length, message);
      }
    }
    callbacks.onProgress(100);
    TransferPerf.log('download_total',
      `files=${items.length} ms=${Date.now() - totalStart}`);
    return new DownloadResult(DownloadStatus.Saved, savedCount, items.length, '');
  }

  private static async downloadItem(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem, uri: string, control: DownloadControl,
    onProgress: (percent: number) => void,
    onStage: (text: string) => void,
    onIndeterminate: (indeterminate: boolean) => void,
    packagingLabel: string, downloadingLabel: string, savingLabel: string): Promise<void> {
    if (item.kind === DownloadItemKind.FolderZip) {
      await DownloadService.downloadFolderZip(context, account, item, uri, control,
        onProgress, onStage, onIndeterminate, packagingLabel, downloadingLabel, savingLabel);
      return;
    }
    if (item.kind === DownloadItemKind.AlbumArchive) {
      try {
        await DownloadService.downloadAlbumArchive(context, account, item, uri, control, onProgress);
      } catch (error) {
        DownloadService.removeTarget(uri);
        throw new Error(error instanceof Error ? error.message : 'Failed to download album');
      }
      return;
    }
    const checksumPromise: Promise<string> = item.kind === DownloadItemKind.File
      ? CloudService.remoteChecksum(account, item.remotePath).catch((): string => '')
      : Promise.resolve('');
    const cache: string = await DownloadService.downloadResumable(context, account, item, control, onProgress, '');
    if (control.isCanceled()) {
      throw new Error('Download cancelled');
    }
    onStage(savingLabel);
    const checksum: string = await checksumPromise;
    try {
      await DownloadService.copyAndVerifyToUri(cache, uri, item.size, checksum);
    } catch (error) {
      DownloadService.removeFile(cache);
      await DownloadService.clearCheckpoint(context, account, item);
      DownloadService.removeTarget(uri);
      throw new Error(error instanceof Error ? error.message : 'Download verification failed');
    }
    if (control.isCanceled()) {
      DownloadService.removeTarget(uri);
      throw new Error('Download cancelled');
    }
    const cleanupStart: number = Date.now();
    DownloadService.removeFile(cache);
    await DownloadService.clearCheckpoint(context, account, item);
    TransferPerf.log('download_cleanup',
      `size=${item.size} ms=${Date.now() - cleanupStart}`);
  }

  private static async downloadFolderZip(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem, uri: string, control: DownloadControl,
    onProgress: (percent: number) => void, onStage: (text: string) => void,
    onIndeterminate: (indeterminate: boolean) => void,
    packagingLabel: string, downloadingLabel: string, savingLabel: string): Promise<void> {
    const cacheRoot: string =
      `${DownloadService.accountDir(context, account)}/folder_${DownloadService.hash(item.key)}`;
    DownloadService.ensureDir(cacheRoot);
    const zipPath: string = `${cacheRoot}.zip`;
    DownloadService.removeFile(zipPath);
    try {
      // 服务器打包：先“正在打包”（转圈），首个数据块到达后切“正在下载”（有真实/估算大小则进度条）
      onStage(packagingLabel);
      onIndeterminate(true);
      const serverOk: boolean = await DownloadService.tryServerFolderZip(account, item, zipPath,
        control, onProgress, onIndeterminate,
        (): void => {
          onStage(downloadingLabel);
        });
      if (control.isCanceled()) {
        throw new Error('Download cancelled');
      }
      if (serverOk) {
        onIndeterminate(false);
        onProgress(96);
      } else {
        TransferPerf.log('folder_zip', `mode=local key=${item.key}`);
        // 本地打包：先“正在下载”（逐文件真实进度），再“正在打包”（转圈）
        onStage(downloadingLabel);
        await DownloadService.buildFolderZipLocally(context, account, item, zipPath, control,
          onProgress, onStage, onIndeterminate, packagingLabel);
      }
      if (control.isCanceled()) {
        throw new Error('Download cancelled');
      }
      onStage(savingLabel);
      onProgress(98);
      DownloadService.copyToUri(zipPath, uri);
      onProgress(100);
    } catch (error) {
      DownloadService.removeTarget(uri);
      throw error instanceof Error ? error : new Error('Failed to download folder');
    } finally {
      DownloadService.removeFile(zipPath);
      DownloadService.removeTree(cacheRoot);
    }
  }

  /** 服务端文件夹 ZIP 写入缓存并校验；失败自动重试一次，仍无效返回 false */
  private static async tryServerFolderZip(account: CloudAccount, item: DownloadItem, zipPath: string,
    control: DownloadControl, onProgress: (percent: number) => void,
    onIndeterminate: (indeterminate: boolean) => void,
    onFirstByte: () => void): Promise<boolean> {
    for (let attempt = 0; attempt < 2; attempt++) {
      if (control.isCanceled()) {
        return false;
      }
      // 每次尝试先回到不确定态（“正在打包”），避免重试时进度条回跳
      onIndeterminate(true);
      DownloadService.removeFile(zipPath);
      let target: fileIo.File | null = null;
      let transferred: boolean = false;
      let started: boolean = false;
      try {
        target = fileIo.openSync(zipPath,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        // 以实际写入字节驱动进度（该服务器 ZIP 为 chunked，无 Content-Length 也不触发 onDownloadProgress）
        const destination: rcp.DownloadToFile = {
          kind: 'file',
          file: DownloadService.fileWriter(target, control, (totalBytes: number): void => {
            if (!started) {
              started = true;
              onFirstByte();   // 首个数据块到达：文案切到“正在下载”
            }
            if (item.size > 0) {
              onIndeterminate(false);
              onProgress(Math.min(90, Math.floor(totalBytes * 100 / item.size)));
            }
          })
        };
        await CloudService.downloadFolderZipTo(account, item.remotePath, destination,
          (totalSize: number, transferredSize: number): void => {
            // 若服务器仍提供真实总大小，优先使用真实百分比
            if (totalSize > 0) {
              onIndeterminate(false);
              onProgress(Math.min(90, Math.floor(transferredSize * 100 / totalSize)));
            }
          }, 0, '', control);
        transferred = true;
      } catch (error) {
        transferred = false;
        TransferPerf.log('folder_zip',
          `mode=server ok=false attempt=${attempt + 1} error=${error instanceof Error ? error.message : 'unknown'}`);
      } finally {
        if (target !== null) {
          try {
            fileIo.closeSync(target);
          } catch (closeError) {
            // 忽略关闭失败
          }
        }
      }
      if (control.isCanceled()) {
        return false;
      }
      if (transferred && DownloadService.validateZipArchive(zipPath)) {
        let size: number = 0;
        try {
          size = fileIo.statSync(zipPath).size;
        } catch (statError) {
          size = 0;
        }
        TransferPerf.log('folder_zip', `mode=server ok=true attempt=${attempt + 1} size=${size}`);
        return true;
      }
      // 传输完成但内容不是有效 ZIP：记录大小与首字节形态，便于定位（HTML/gzip/其它）
      DownloadService.logInvalidZip(attempt + 1, zipPath);
    }
    return false;
  }

  /** 记录无效 ZIP 的大小与首字节特征（HTML/gzip/PK/其它）用于诊断 */
  private static logInvalidZip(attempt: number, zipPath: string): void {
    let size: number = 0;
    try {
      size = fileIo.statSync(zipPath).size;
    } catch (statError) {
      size = 0;
    }
    let head: string = '';
    let kind: string = 'other';
    if (size > 0) {
      try {
        const file: fileIo.File = fileIo.openSync(zipPath, fileIo.OpenMode.READ_ONLY);
        try {
          const buffer: ArrayBuffer = new ArrayBuffer(16);
          const read: number = fileIo.readSync(file.fd, buffer, { offset: 0, length: 16 });
          const bytes: Uint8Array = new Uint8Array(buffer);
          let hex: string = '';
          for (let i = 0; i < read; i++) {
            const value: number = bytes[i];
            hex += value < 16 ? `0${value.toString(16)}` : value.toString(16);
          }
          head = hex;
          if (read >= 2 && bytes[0] === 0x50 && bytes[1] === 0x4B) {
            kind = 'zip';
          } else if (read >= 2 && bytes[0] === 0x1F && bytes[1] === 0x8B) {
            kind = 'gzip';
          } else if (read >= 1 && bytes[0] === 0x3C) {
            kind = 'html';
          } else if (read >= 1 && bytes[0] === 0x7B) {
            kind = 'json';
          }
        } finally {
          fileIo.closeSync(file);
        }
      } catch (readError) {
        head = '';
      }
    }
    TransferPerf.log('folder_zip',
      `mode=server invalid attempt=${attempt} size=${size} kind=${kind} head=${head}`);
  }

  /** 本地兜底：递归下载文件夹内文件到缓存树，再打包为 ZIP */
  private static async buildFolderZipLocally(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem, zipPath: string, control: DownloadControl,
    onProgress: (percent: number) => void, onStage: (text: string) => void,
    onIndeterminate: (indeterminate: boolean) => void, packagingLabel: string): Promise<void> {
    const cacheRoot: string =
      `${DownloadService.accountDir(context, account)}/folder_${DownloadService.hash(item.key)}`;
    DownloadService.removeTree(cacheRoot);
    DownloadService.ensureDir(cacheRoot);
    const folderName: string = DownloadService.folderBaseName(item);
    const rootDir: string = `${cacheRoot}/${folderName}`;
    DownloadService.ensureDir(rootDir);
    // 收集阶段无进度，保持不确定动画
    const files: CloudFile[] = await DownloadService.collectFolderFiles(account, item.remotePath, control);
    let totalBytes: number = 0;
    for (let index = 0; index < files.length; index++) {
      if (files[index].size > 0) {
        totalBytes += files[index].size;
      }
    }
    // 开始逐文件下载，切换为确定进度
    onIndeterminate(false);
    onProgress(0);
    let doneBytes: number = 0;
    for (let index = 0; index < files.length; index++) {
      if (control.isCanceled()) {
        throw new Error('Download cancelled');
      }
      const child: CloudFile = files[index];
      const relative: string = DownloadService.relativeOf(item.remotePath, child.path);
      const childPath: string = `${rootDir}/${relative}`;
      const parent: string = DownloadService.parentOf(childPath);
      if (parent.length > 0) {
        DownloadService.ensureDir(parent);
      }
      const childItem: DownloadItem = new DownloadItem(DownloadItemKind.File,
        `folder-child:${item.key}:${relative}`, child.name, child.name, child.path, '',
        child.size, child.etag, createEmptyPhotoAlbum());
      const baseBytes: number = doneBytes;
      const spanBytes: number = child.size > 0 ? child.size : 0;
      await DownloadService.downloadResumable(context, account, childItem, control,
        (percent: number): void => {
          if (totalBytes > 0) {
            const current: number = baseBytes + spanBytes * percent / 100;
            onProgress(Math.min(90, Math.floor(current * 90 / totalBytes)));
          } else if (files.length > 0) {
            const current: number = index + percent / 100;
            onProgress(Math.min(90, Math.floor(current * 90 / files.length)));
          }
        }, childPath);
      doneBytes += spanBytes;
      await DownloadService.clearCheckpoint(context, account, childItem);
    }
    // 打包阶段无进度，用不确定动画 + “正在打包”文案（zlib 回调异步，转圈可刷新）
    onIndeterminate(true);
    onStage(packagingLabel);
    DownloadService.removeFile(zipPath);
    await DownloadService.zipFolder(cacheRoot, zipPath);
    if (!DownloadService.validateZipArchive(zipPath)) {
      throw AppError.fromResource(UiErrorKind.Unknown,
        $r('app.string.error_folder_download_failed').id, 0, 'folder archive invalid');
    }
    TransferPerf.log('folder_zip', `mode=local files=${files.length} bytes=${totalBytes}`);
    onIndeterminate(false);
    onProgress(98);
  }

  /** 递归列出文件夹内的全部文件（含多级子目录） */
  private static async collectFolderFiles(account: CloudAccount, folderPath: string,
    control: DownloadControl): Promise<CloudFile[]> {
    const result: CloudFile[] = [];
    const stack: FolderScanEntry[] = [{ path: folderPath, depth: 0 }];
    while (stack.length > 0) {
      if (control.isCanceled()) {
        throw new Error('Download cancelled');
      }
      const entry: FolderScanEntry | undefined = stack.pop();
      if (entry === undefined) {
        break;
      }
      if (entry.depth > MAX_FOLDER_DEPTH) {
        throw AppError.fromResource(UiErrorKind.Unknown,
          $r('app.string.error_folder_download_failed').id, 0, 'folder too deep');
      }
      const children: CloudFile[] = await CloudService.listFolder(account, entry.path);
      for (let index = 0; index < children.length; index++) {
        const child: CloudFile = children[index];
        if (child.isDir) {
          stack.push({ path: child.path, depth: entry.depth + 1 });
        } else {
          result.push(child);
          if (result.length > MAX_FOLDER_FILES) {
            throw AppError.fromResource(UiErrorKind.Unknown,
              $r('app.string.error_folder_download_failed').id, 0, 'too many folder files');
          }
        }
      }
    }
    return result;
  }

  /** ZIP 完整性校验：PK 头 + 尾部 EOCD 签名 */
  private static validateZipArchive(path: string): boolean {
    try {
      const info = fileIo.statSync(path);
      if (info.size <= 4) {
        return false;
      }
      const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const head: ArrayBuffer = new ArrayBuffer(4);
        const headRead: number = fileIo.readSync(file.fd, head, { offset: 0, length: 4 });
        const headBytes: Uint8Array = new Uint8Array(head);
        if (headRead < 2 || headBytes[0] !== 0x50 || headBytes[1] !== 0x4B) {
          return false;
        }
        const tailLength: number = Math.min(info.size, 22 + 65535);
        const tailStart: number = info.size - tailLength;
        const tail: ArrayBuffer = new ArrayBuffer(tailLength);
        const tailRead: number = fileIo.readSync(file.fd, tail,
          { offset: tailStart, length: tailLength });
        return DownloadService.hasZipEnd(new Uint8Array(tail), tailRead);
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      return false;
    }
  }

  /** 在尾部字节中查找 End Of Central Directory 签名 */
  private static hasZipEnd(bytes: Uint8Array, length: number): boolean {
    for (let index = 0; index + 4 <= length; index++) {
      if (bytes[index] === 0x50 && bytes[index + 1] === 0x4B &&
        bytes[index + 2] === 0x05 && bytes[index + 3] === 0x06) {
        return true;
      }
    }
    return false;
  }

  /** 远端文件夹名（作为 ZIP 顶层目录） */
  private static folderBaseName(item: DownloadItem): string {
    const path: string = item.remotePath;
    const index: number = path.lastIndexOf('/');
    const name: string = index >= 0 ? path.substring(index + 1) : path;
    return DownloadService.safeName(name.length > 0 ? name : 'folder');
  }

  /** 下载文案展示名：文件夹用 folderBaseName（无 .zip），文件/照片用原始名 */
  private static displayName(item: DownloadItem): string {
    if (item.kind === DownloadItemKind.FolderZip) {
      return DownloadService.folderBaseName(item);
    }
    return item.remoteName.length > 0 ? item.remoteName : item.fileName;
  }

  /** 子文件相对文件夹根的路径 */
  private static relativeOf(folderPath: string, childPath: string): string {
    const prefix: string = folderPath.length > 0 ? `${folderPath}/` : '';
    if (prefix.length > 0 && childPath.startsWith(prefix)) {
      return childPath.substring(prefix.length);
    }
    const index: number = childPath.lastIndexOf('/');
    return index >= 0 ? childPath.substring(index + 1) : childPath;
  }

  /** 文件所在目录 */
  private static parentOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index > 0 ? path.substring(0, index) : '';
  }

  private static async downloadAlbumArchive(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem, uri: string, control: DownloadControl,
    onProgress: (percent: number) => void): Promise<void> {
    const photos: CloudFile[] = await AlbumsService.listPhotos(account, item.album);
    if (photos.length === 0) {
      throw new Error('Album is empty');
    }
    const cacheFolder: string =
      `${DownloadService.accountDir(context, account)}/album_${DownloadService.hash(item.key)}`;
    DownloadService.ensureDir(cacheFolder);
    const checkpointKeys: string[] = [];
    const photoNames: string[] = [];
    for (let index = 0; index < photos.length; index++) {
      if (control.isCanceled()) {
        throw new Error('Download cancelled');
      }
      const photo: CloudFile = photos[index];
      const photoName: string = DownloadService.uniqueName(photoNames,
        DownloadService.safeName(albumPhotoDisplayName(photo)), index);
      photoNames.push(photoName);
      const photoItem: DownloadItem = DownloadService.albumPhotoItem(item.album, photo);
      checkpointKeys.push(DownloadService.checkpointKeyOf(account, photoItem));
      onProgress(Math.floor(index * 90 / photos.length));
      await DownloadService.downloadResumable(context, account, photoItem, control,
        (percent: number): void => {
          onProgress(Math.min(90, Math.floor((index + percent / 100) * 90 / photos.length)));
        }, `${cacheFolder}/${photoName}`);
    }
    if (control.isCanceled()) {
      throw new Error('Download cancelled');
    }
    onProgress(93);
    const zipPath: string = `${cacheFolder}.zip`;
    DownloadService.removeFile(zipPath);
    await DownloadService.zipFolder(cacheFolder, zipPath);
    if (control.isCanceled()) {
      DownloadService.removeFile(zipPath);
      throw new Error('Download cancelled');
    }
    onProgress(99);
    try {
      DownloadService.copyToUri(zipPath, uri);
    } catch (error) {
      DownloadService.removeFile(zipPath);
      DownloadService.removeTarget(uri);
      throw new Error(error instanceof Error ? error.message : 'Failed to write album archive');
    }
    if (control.isCanceled()) {
      DownloadService.removeFile(zipPath);
      DownloadService.removeTarget(uri);
      throw new Error('Download cancelled');
    }
    DownloadService.removeFile(zipPath);
    DownloadService.removeTree(cacheFolder);
    for (let index = 0; index < checkpointKeys.length; index++) {
      await TransferStore.removeCheckpoint(context, checkpointKeys[index]);
    }
  }

  /** 下载文件/照片到缓存，返回完整缓存路径；失败或取消时保留断点 */
  private static async downloadResumable(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem, control: DownloadControl, onProgress: (percent: number) => void,
    forcedCachePath: string): Promise<string> {
    const checkpointStart: number = Date.now();
    let cache: CacheState = await DownloadService.loadCacheState(context, account, item, forcedCachePath);
    TransferPerf.log('download_checkpoint',
      `size=${item.size} start=${cache.startOffset} ms=${Date.now() - checkpointStart}`);
    if (cache.startOffset > 0 && item.size > 0 && cache.startOffset >= item.size &&
      fileIo.accessSync(cache.path)) {
      return cache.path;
    }
    if (cache.startOffset === 0 && item.size >= ParallelDownloader.MIN_PARALLEL_BYTES &&
      !control.isCanceled()) {
      const url: string = DownloadService.sourceUrl(account, item);
      const transferStart: number = Date.now();
      try {
        await ParallelDownloader.download(account, url, item.size, cache.path,
          (percent: number): void => onProgress(percent), control);
        const parallelMs: number = Date.now() - transferStart;
        TransferPerf.log('download_transfer',
          `mode=parallel scheme=${DownloadService.schemeOf(account)} bytes=${item.size} ` +
          `ms=${parallelMs} mbps=${DownloadService.mbps(item.size, parallelMs)}`);
        await DownloadService.clearCheckpoint(context, account, item);
        return cache.path;
      } catch (parallelError) {
        if (control.isCanceled()) {
          throw new Error('Download cancelled');
        }
        const message: string = parallelError instanceof Error
          ? parallelError.message : 'Parallel download failed';
        MediaDiagnostics.warn('download', `parallel fallback: ${message}`);
        TransferPerf.log('download_parallel_fallback',
          `scheme=${DownloadService.schemeOf(account)} bytes=${item.size} reason=${message}`);
      }
    }
    for (let attempt = 0; attempt < 2; attempt++) {
      if (control.isCanceled()) {
        throw new Error('Download cancelled');
      }
      let cacheFile: fileIo.File | null = null;
      let writtenTotal: number = cache.startOffset;
      const transferStart: number = Date.now();
      try {
        const mode: number = fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE |
          (cache.startOffset > 0 ? 0 : fileIo.OpenMode.TRUNC);
        cacheFile = fileIo.openSync(cache.path, mode);
        fileIo.lseek(cacheFile.fd, cache.startOffset, fileIo.WhenceType.SEEK_SET);
        const target: rcp.DownloadToFile = {
          kind: 'file',
          file: DownloadService.fileWriter(cacheFile, control)
        };
        if (item.kind === DownloadItemKind.AlbumPhoto) {
          await AlbumsService.downloadAlbumPhotoTo(account, item.albumName, item.remoteName, target,
            (totalSize: number, transferredSize: number): void => {
              writtenTotal = cache.startOffset + transferredSize;
              DownloadService.reportRangeProgress(onProgress, cache.startOffset, item.size,
                totalSize, transferredSize);
            }, cache.startOffset, item.etag, control, item.album.sharedHome);
        } else {
          await CloudService.downloadFileTo(account, item.remotePath, target,
            (totalSize: number, transferredSize: number): void => {
              writtenTotal = cache.startOffset + transferredSize;
              DownloadService.reportRangeProgress(onProgress, cache.startOffset, item.size,
                totalSize, transferredSize);
            }, cache.startOffset, item.etag, control);
        }
        const streamMs: number = Date.now() - transferStart;
        TransferPerf.log('download_transfer',
          `mode=stream scheme=${DownloadService.schemeOf(account)} bytes=${item.size} ` +
          `start=${cache.startOffset} ms=${streamMs} ` +
          `mbps=${DownloadService.mbps(item.size - cache.startOffset, streamMs)}`);
        if (control.isCanceled()) {
          throw new Error('Download cancelled');
        }
        fileIo.closeSync(cacheFile);
        cacheFile = null;
        return cache.path;
      } catch (error) {
        if (cacheFile !== null) {
          try {
            fileIo.closeSync(cacheFile);
          } catch (closeError) {
            // 忽略关闭失败
          }
        }
        if (control.isCanceled()) {
          await DownloadService.saveCheckpoint(context, item, cache, writtenTotal);
          throw new Error('Download cancelled');
        }
        if (error instanceof AppError && error.code === AppErrorCode.NoResumeData &&
          cache.startOffset > 0 && attempt === 0) {
          await DownloadService.clearCheckpoint(context, account, item);
          DownloadService.removeFile(cache.path);
          cache = {
            path: forcedCachePath.length > 0
              ? forcedCachePath : DownloadService.cachePath(context, account, item),
            startOffset: 0,
            checkpointKey: DownloadService.checkpointKeyOf(account, item)
          };
          continue;
        }
        await DownloadService.saveCheckpoint(context, item, cache, writtenTotal);
        throw new Error(ErrorMapper.toUserText(error, $r('app.string.error_download').id));
      }
    }
    throw new Error('Download failed');
  }

  /** 账号协议（诊断用） */
  private static schemeOf(account: CloudAccount): string {
    return account.serverUrl.toLowerCase().startsWith('https://') ? 'https' : 'http';
  }

  /** 吞吐 MB/s（诊断用） */
  private static mbps(bytes: number, ms: number): string {
    if (bytes <= 0 || ms <= 0) {
      return '0';
    }
    const value: number = bytes / 1024 / 1024 / (ms / 1000);
    return `${Math.round(value * 10) / 10}`;
  }

  /** 解析下载源地址（普通文件 / 相册照片） */
  private static sourceUrl(account: CloudAccount, item: DownloadItem): string {    if (item.kind === DownloadItemKind.AlbumPhoto) {
      return AlbumsService.albumFileUrl(account, item.albumName, item.remoteName,
        item.album.sharedHome);
    }
    return CloudService.fileUrl(account, item.remotePath);
  }

  private static async loadCacheState(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem, forcedCachePath: string): Promise<CacheState> {
    const checkpointKey: string = DownloadService.checkpointKeyOf(account, item);
    const fallbackPath: string = forcedCachePath.length > 0
      ? forcedCachePath : DownloadService.cachePath(context, account, item);
    let cachePath: string = fallbackPath;
    let startOffset: number = 0;
    try {
      const checkpoint = await TransferStore.loadCheckpoint(context, checkpointKey);
      const pathMatches: boolean = forcedCachePath.length === 0 || checkpoint === null ||
        checkpoint.cachePath === forcedCachePath;
      if (checkpoint !== null && checkpoint.etag === item.etag && pathMatches &&
        fileIo.accessSync(checkpoint.cachePath)) {
        cachePath = checkpoint.cachePath;
        startOffset = checkpoint.bytesWritten;
      } else if (checkpoint !== null) {
        await TransferStore.removeCheckpoint(context, checkpointKey);
        if (fileIo.accessSync(checkpoint.cachePath)) {
          fileIo.unlinkSync(checkpoint.cachePath);
        }
      }
    } catch (error) {
      startOffset = 0;
    }
    return {
      path: cachePath,
      startOffset: startOffset,
      checkpointKey: checkpointKey
    };
  }

  private static async saveCheckpoint(context: common.UIAbilityContext, item: DownloadItem,
    cache: CacheState, writtenTotal: number): Promise<void> {
    if (writtenTotal <= 0) {
      return;
    }
    try {
      await TransferStore.saveCheckpoint(context, {
        key: cache.checkpointKey,
        etag: item.etag,
        bytesWritten: writtenTotal,
        cachePath: cache.path,
        updatedAt: Date.now()
      });
    } catch (error) {
      // 断点保存失败不阻断取消/错误返回
    }
  }

  private static async clearCheckpoint(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem): Promise<void> {
    try {
      await TransferStore.removeCheckpoint(context, DownloadService.checkpointKeyOf(account, item));
    } catch (error) {
      // 忽略断点清理失败
    }
  }

  private static checkpointKeyOf(account: CloudAccount, item: DownloadItem): string {
    return TransferStore.downloadKey(AccountStore.accountId(account), item.key);
  }

  /** 账号下载临时目录 */
  private static accountDir(context: common.Context, account: CloudAccount): string {
    return `${context.cacheDir}/downloads/${AccountIdentity.accountHash(account)}`;
  }

  private static cachePath(context: common.UIAbilityContext, account: CloudAccount,
    item: DownloadItem): string {
    const dir: string = DownloadService.accountDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (error) {
      return `${context.cacheDir}/dl_${DownloadService.hash(item.key)}_${item.fileName}`;
    }
    return `${dir}/dl_${DownloadService.hash(item.key)}_${item.fileName}`;
  }

  /** 账号下载临时缓存大小 */
  static accountCacheSize(context: common.Context, account: CloudAccount): number {
    return DownloadService.directorySize(DownloadService.accountDir(context, account));
  }

  /** 清理账号下载临时缓存 */
  static clearAccountCache(context: common.Context, account: CloudAccount): void {
    DownloadService.clearDirectory(DownloadService.accountDir(context, account));
  }

  private static directorySize(path: string): number {
    let total: number = 0;
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(path);
    } catch (error) {
      return 0;
    }
    for (let index = 0; index < names.length; index++) {
      const full: string = `${path}/${names[index]}`;
      try {
        const info = fileIo.statSync(full);
        total += info.isDirectory() ? DownloadService.directorySize(full) : info.size;
      } catch (error) {
        // 忽略单项失败
      }
    }
    return total;
  }

  private static clearDirectory(path: string): void {
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(path);
    } catch (error) {
      return;
    }
    for (let index = 0; index < names.length; index++) {
      const full: string = `${path}/${names[index]}`;
      try {
        const info = fileIo.statSync(full);
        if (info.isDirectory()) {
          DownloadService.clearDirectory(full);
          fileIo.rmdirSync(full);
        } else {
          fileIo.unlinkSync(full);
        }
      } catch (error) {
        // 忽略单项失败
      }
    }
  }

  private static fileWriter(file: fileIo.File, control: DownloadControl,
    onWritten: ((totalBytes: number) => void) | null = null): rcp.WriteFile {
    let totalBytes: number = 0;
    const writer: rcp.WriteFile = {
      write: (buffer: ArrayBuffer): Promise<void | number> => {
        if (control.isCanceled()) {
          throw new Error('Download cancelled');
        }
        const written: number = fileIo.writeSync(file.fd, buffer);
        totalBytes += written;
        if (onWritten !== null) {
          onWritten(totalBytes);
        }
        return Promise.resolve(written);
      }
    };
    return writer;
  }

  private static reportBytes(onProgress: (percent: number) => void,
    totalSize: number, transferredSize: number): void {
    if (totalSize > 0) {
      onProgress(Math.min(99, Math.floor(transferredSize * 100 / totalSize)));
    }
  }

  private static reportRangeProgress(onProgress: (percent: number) => void, baseBytes: number,
    expectedSize: number, totalSize: number, transferredSize: number): void {
    const total: number = totalSize > 0 ? baseBytes + totalSize : expectedSize;
    if (total > 0) {
      onProgress(Math.min(99, Math.floor((baseBytes + transferredSize) * 100 / total)));
    }
  }

  /** 校验大小，并在写入目标文件的同时计算哈希 */
  private static async copyAndVerifyToUri(source: string, uri: string,
    expectedSize: number, checksum: string): Promise<void> {
    let sourceSize: number = 0;
    try {
      sourceSize = fileIo.statSync(source).size;
    } catch (error) {
      throw new Error('Download file not found');
    }
    if (expectedSize > 0 && sourceSize !== expectedSize) {
      throw new Error(`Download size mismatch (${sourceSize}/${expectedSize})`);
    }
    const colon: number = checksum.indexOf(':');
    let algorithm: string = '';
    let expected: string = '';
    if (colon > 0) {
      const candidate: string = checksum.substring(0, colon).trim().toUpperCase();
      if (candidate === 'MD5' || candidate === 'SHA1') {
        algorithm = candidate;
        expected = checksum.substring(colon + 1).trim().toLowerCase();
      }
    }
    if (algorithm.length === 0 || expected.length === 0) {
      DownloadService.copyToUri(source, uri);
      TransferPerf.log('download_verify', `size=${sourceSize} checksum=none ms=0`);
      return;
    }
    const verifyStart: number = Date.now();
    const md = cryptoFramework.createMd(algorithm);
    const sourceFile: fileIo.File = fileIo.openSync(source, fileIo.OpenMode.READ_ONLY);
    let targetFile: fileIo.File | null = null;
    try {
      targetFile = fileIo.openSync(uri,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      let copied: number = 0;
      const step: number = 1024 * 1024;
      while (copied < sourceSize) {
        const length: number = Math.min(step, sourceSize - copied);
        const buffer: ArrayBuffer = new ArrayBuffer(length);
        const got: number = fileIo.readSync(sourceFile.fd, buffer,
          { offset: copied, length: length });
        if (got <= 0) {
          break;
        }
        const slice: ArrayBuffer = buffer.slice(0, got);
        await md.update({ data: new Uint8Array(slice) });
        const written: number = fileIo.writeSync(targetFile.fd, slice);
        if (written !== got) {
          throw new Error('Failed to write to save location');
        }
        copied = copied + got;
      }
      if (copied !== sourceSize) {
        throw new Error('Incomplete write to save location');
      }
      const digest = await md.digest();
      let actual: string = '';
      for (let index = 0; index < digest.data.length; index++) {
        actual = actual + digest.data[index].toString(16).padStart(2, '0');
      }
      const ok: boolean = actual === expected;
      TransferPerf.log('download_verify',
        `size=${sourceSize} checksum=${algorithm} ok=${ok} ms=${Date.now() - verifyStart}`);
      if (!ok) {
        throw new Error('Download verification failed: file differs from the server');
      }
    } finally {
      fileIo.closeSync(sourceFile);
      if (targetFile !== null) {
        fileIo.closeSync(targetFile);
      }
    }
  }

  private static copyToUri(source: string, uri: string): void {
    let size: number = 0;
    try {
      size = fileIo.statSync(source).size;
    } catch (error) {
      size = 0;
    }
    const copyStart: number = Date.now();
    const target = fileIo.openSync(uri,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.copyFileSync(source, target.fd);
    } finally {
      fileIo.closeSync(target);
    }
    TransferPerf.log('download_copy', `size=${size} ms=${Date.now() - copyStart}`);
  }

  private static async zipFolder(folder: string, zipPath: string): Promise<void> {
    const zipOptions: zlib.Options = {
      // 仅做 ZIP 封装，不做 CPU 压缩：本地兜底也快
      level: zlib.CompressLevel.COMPRESS_LEVEL_NO_COMPRESSION,
      memLevel: zlib.MemLevel.MEM_LEVEL_DEFAULT
    };
    await new Promise<void>((resolve: () => void, reject: (reason: Error) => void) => {
      zlib.compressFile(folder, zipPath, zipOptions, (error: BusinessError) => {
        if (error !== undefined && error !== null) {
          reject(new Error(error.message));
        } else {
          resolve();
        }
      });
    });
  }

  private static uniqueName(existing: string[], base: string, index: number): string {
    const used: Set<string> = new Set<string>();
    for (let usedIndex = 0; usedIndex < existing.length; usedIndex++) {
      used.add(existing[usedIndex]);
    }
    const fallback: string = base.length > 0 ? base : `file_${index + 1}`;
    let name: string = fallback;
    let suffix: number = index + 1;
    while (used.has(name)) {
      name = `${suffix}_${fallback}`;
      suffix++;
    }
    return name;
  }

  private static safeName(name: string): string {
    const cleaned: string = name.replace(new RegExp('[\\\\/:*?"<>|]', 'g'), '_');
    return cleaned.length > 0 ? cleaned : 'file';
  }

  private static hash(value: string): string {
    let hash: number = 0;
    for (let index = 0; index < value.length; index++) {
      hash = (hash * 31 + value.charCodeAt(index)) % 2147483647;
    }
    return Math.abs(hash).toString(16);
  }

  private static ensureDir(path: string): void {
    try {
      if (!fileIo.accessSync(path)) {
        fileIo.mkdirSync(path, true);
      }
    } catch (error) {
      // 目录已存在或创建失败时由后续打开操作报错
    }
  }

  private static removeFile(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      // 忽略清理失败
    }
  }

  private static removeTarget(uri: string): void {
    try {
      fileIo.unlinkSync(uri);
    } catch (error) {
      // 目标 URI 可能不支持删除
    }
  }

  private static removeTree(path: string): void {
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      if (fileIo.statSync(path).isDirectory()) {
        const names: string[] = fileIo.listFileSync(path);
        for (let index = 0; index < names.length; index++) {
          DownloadService.removeTree(`${path}/${names[index]}`);
        }
        fileIo.rmdirSync(path);
      } else {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      // 忽略清理失败
    }
  }
}
