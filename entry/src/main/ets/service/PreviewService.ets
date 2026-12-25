/**
 * 文件预览/缩略图服务（对齐 nextcloud/ios 的预览缓存机制）。
 * - 服务器预览接口生成缩略图：优先 fileId，缺失时回退 file 路径；
 * - 磁盘缓存：cacheDir/thumbs/{尺寸}_{账号+文件+etag 哈希}.thumb；
 * - 内存缓存：PixelMap，按插入顺序淘汰（上限 200）；
 * - 并发控制：同时最多 3 个网络请求；同一文件同一尺寸去重请求；
 * - 失败标记：本次会话内不再重复请求，由界面回退类型图标。
 */

import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CloudAccount, CloudFile } from '../model/Models';
import { AccountIdentity } from '../common/AccountIdentity';
import { HttpService, HttpBinaryResult, CancelableBinary } from './HttpService';
import { MetadataRepository } from './MetadataRepository';
import { FileSearchService } from './FileSearchService';

const PREVIEW_TAG: string = 'PreviewService';
const PREVIEW_DOMAIN: number = 0x0001;

/** 预览图尺寸 */
export interface PreviewDimensions {
  width: number;
  height: number;
}

/** 缩略图请求优先级 */
export enum PreviewPriority {
  Visible = 0,
  Nearby = 1,
  Background = 2
}

interface PreviewWaiter {
  key: string;
  priority: number;
  resolve: () => void;
}

interface DiskEntry {
  size: number;
  mtime: number;
}

/** 预览/缩略图服务 */
export class PreviewService {
  /** 内存缓存：key -> PixelMap */
  private static pixels: Map<string, image.PixelMap> = new Map();
  /** 内存缓存字节数 */
  private static pixelBytes: Map<string, number> = new Map();
  private static cachedBytes: number = 0;
  /** 正在解码的请求（去重） */
  private static pendingPixels: Map<string, Promise<image.PixelMap | undefined>> = new Map();
  /** 正在下载的请求（去重） */
  private static pendingPaths: Map<string, Promise<string>> = new Map();
  /** 活动下载句柄 */
  private static activeHandles: Map<string, CancelableBinary> = new Map();
  /** 已取消的请求 */
  private static canceled: Set<string> = new Set();
  /** 失败标记：避免对无预览文件反复请求 */
  private static failed: Set<string> = new Set();
  /** 当前进行中的网络请求数 */
  private static activeRequests: number = 0;
  /** 等待中的请求唤醒队列 */
  private static waiters: Array<PreviewWaiter> = [];
  private static readonly MAX_CACHED_PIXELS: number = 200;
  private static readonly MAX_CACHE_BYTES: number = 64 * 1024 * 1024;
  private static readonly MAX_CONCURRENT: number = 3;
  private static readonly MAX_DISK_BYTES: number = 256 * 1024 * 1024;
  private static lastTrim: number = 0;
  private static failureAccountKey: string = '';
  private static failuresLoaded: boolean = false;
  private static scrolling: boolean = false;
  private static diskIndex: Map<string, DiskEntry> = new Map();
  private static diskBytes: number = 0;
  private static diskDir: string = '';
  private static readonly FAILURE_TTL: number = 7 * 24 * 60 * 60 * 1000;
  /** 相册原图兜底上限：超过则放弃，避免为缩略图下载超大原图 */
  private static readonly MAX_FALLBACK_BYTES: number = 8 * 1024 * 1024;

  /** 是否支持缩略图（图片与视频，非目录） */
  static supports(file: CloudFile): boolean {
    if (file.isDir || file.path.length === 0) {
      return false;
    }
    const mime: string = file.mimeType.toLowerCase();
    return mime.startsWith('image/') || mime.startsWith('video/');
  }

  /** 尺寸档位：列表 256 / 相册 512 / 大图 1024 */
  static tierSize(size: number): number {
    if (size <= 300) {
      return 256;
    }
    if (size <= 700) {
      return 512;
    }
    return 1024;
  }

  /** 清空失败标记（下拉刷新时允许重新尝试） */
  static resetFailures(account?: CloudAccount): void {
    PreviewService.failed.clear();
    PreviewService.failuresLoaded = true;
    if (account !== undefined) {
      const accountKey: string = PreviewService.accountKeyOf(account);
      PreviewService.failureAccountKey = accountKey;
      MetadataRepository.clearPreviewFailures(accountKey).catch((): void => {});
    }
  }

  /** 账号 key */
  private static accountKeyOf(account: CloudAccount): string {
    const user: string = account.userId.length > 0 ? account.userId : account.loginName;
    return `${account.serverUrl}|${user}`;
  }

  /** 持久化失败 key 版本前缀 */
  private static failureKey(key: string): string {
    return `v2|${key}`;
  }

  /** 按账号预加载持久化失败记录 */
  private static async ensureFailures(account: CloudAccount): Promise<void> {
    const accountKey: string = PreviewService.accountKeyOf(account);
    if (PreviewService.failuresLoaded && PreviewService.failureAccountKey === accountKey) {
      return;
    }
    PreviewService.failed.clear();
    try {
      const keys: string[] = await MetadataRepository.loadPreviewFailures(
        accountKey, PreviewService.FAILURE_TTL);
      for (let index = 0; index < keys.length; index++) {
        if (keys[index].startsWith('v2|')) {
          PreviewService.failed.add(keys[index].substring(3));
        }
      }
    } catch (error) {
      // 数据库未打开时退化为仅内存
    }
    PreviewService.failureAccountKey = accountKey;
    PreviewService.failuresLoaded = true;
  }

  /** 记录失败：内存立即生效，RDB 异步写入 */
  private static markFailed(account: CloudAccount, key: string): void {
    PreviewService.failed.add(key);
    MetadataRepository.markPreviewFailed(PreviewService.accountKeyOf(account), PreviewService.failureKey(key))
      .catch((): void => {});
  }

  /** 成功后清除该 key 的旧失败记录 */
  private static clearFailure(account: CloudAccount, key: string): void {
    if (!PreviewService.failed.has(key)) {
      return;
    }
    PreviewService.failed.delete(key);
    MetadataRepository.clearPreviewFailure(PreviewService.accountKeyOf(account), PreviewService.failureKey(key))
      .catch((): void => {});
  }

  /** 清空全部缓存状态（用于清理缓存） */
  static resetCacheState(): void {
    PreviewService.trimMemory();
    PreviewService.diskIndex.clear();
    PreviewService.diskBytes = 0;
    PreviewService.diskDir = '';
    PreviewService.lastTrim = 0;
  }

  /** 指定账号磁盘缩略图占用 */
  static accountCacheSize(cacheDir: string, account: CloudAccount): number {
    return PreviewService.directorySize(PreviewService.accountDir(cacheDir, account));
  }

  /** 递归统计目录大小 */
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
        total += info.isDirectory() ? PreviewService.directorySize(full) : info.size;
      } catch (error) {
        // 忽略单项失败
      }
    }
    return total;
  }

  /** 删除指定账号的磁盘缩略图与内存缓存 */
  static clearAccount(cacheDir: string, account: CloudAccount): void {
    PreviewService.trimMemory();
    PreviewService.resetCacheState();
    const dir: string = PreviewService.accountDir(cacheDir, account);
    try {
      if (!fileIo.accessSync(dir)) {
        return;
      }
      const names: string[] = fileIo.listFileSync(dir);
      for (let index = 0; index < names.length; index++) {
        try {
          fileIo.unlinkSync(`${dir}/${names[index]}`);
        } catch (error) {
          // 单个文件失败不影响其余清理
        }
      }
      fileIo.rmdirSync(dir);
    } catch (error) {
      return;
    }
  }

  /** 释放内存中的 PixelMap（离开页面/切后台） */
  static trimMemory(): void {
    PreviewService.pixels.forEach((pixel: image.PixelMap): void => {
      try {
        pixel.release();
      } catch (error) {
        // 已释放时忽略
      }
    });
    PreviewService.pixels.clear();
    PreviewService.pixelBytes.clear();
    PreviewService.cachedBytes = 0;
  }

  /** 确保缩略图文件已缓存，返回本地路径；失败返回空串 */
  static async previewPath(account: CloudAccount, file: CloudFile, size: number,
    cacheDir: string, priority: PreviewPriority = PreviewPriority.Visible): Promise<string> {
    if (!PreviewService.supports(file) || cacheDir.length === 0) {
      return '';
    }
    const key: string = PreviewService.cacheKey(account, file, size);
    PreviewService.canceled.delete(key);
    await PreviewService.ensureFailures(account);
    if (PreviewService.failed.has(key)) {
      return '';
    }
    const target: string = `${PreviewService.accountDir(cacheDir, account)}/${key}.thumb`;
    if (PreviewService.fileExists(target)) {
      try {
        fileIo.utimes(target, Date.now());
        if (PreviewService.diskDir === PreviewService.accountDir(cacheDir, account)) {
          PreviewService.rememberDisk(target, fileIo.statSync(target).size, Date.now());
        }
      } catch (touchError) {
        // 更新时间失败不影响读取
      }
      return target;
    }
    const inflight: Promise<string> | undefined = PreviewService.pendingPaths.get(key);
    if (inflight !== undefined) {
      return inflight;
    }
    const task: Promise<string> = PreviewService.fetchToFile(account, file, size, cacheDir, key, target, priority);
    PreviewService.pendingPaths.set(key, task);
    try {
      return await task;
    } finally {
      PreviewService.pendingPaths.delete(key);
    }
  }

  /** 读取缩略图宽高，用于原始比例瀑布流布局 */
  static async dimensions(account: CloudAccount, file: CloudFile, size: number,
    cacheDir: string): Promise<PreviewDimensions | undefined> {
    const path: string = await PreviewService.previewPath(account, file, size, cacheDir,
      PreviewPriority.Background);
    if (path.length === 0) {
      return undefined;
    }
    const source: image.ImageSource = image.createImageSource(path);
    try {
      const info: image.ImageInfo = await source.getImageInfo();
      if (info.size.width > 0 && info.size.height > 0) {
        return { width: info.size.width, height: info.size.height };
      }
      return undefined;
    } catch (error) {
      return undefined;
    } finally {
      source.release();
    }
  }

  /** 获取缩略图 PixelMap（优先内存缓存，其次磁盘缓存，最后网络） */
  static async previewPixel(account: CloudAccount, file: CloudFile, size: number,
    cacheDir: string, priority: PreviewPriority = PreviewPriority.Visible): Promise<image.PixelMap | undefined> {
    if (!PreviewService.supports(file) || cacheDir.length === 0) {
      return undefined;
    }
    const key: string = PreviewService.cacheKey(account, file, size);
    const cached: image.PixelMap | undefined = PreviewService.pixels.get(key);
    if (cached !== undefined) {
      PreviewService.pixels.delete(key);
      PreviewService.pixels.set(key, cached);
      return cached;
    }
    const inflight: Promise<image.PixelMap | undefined> | undefined = PreviewService.pendingPixels.get(key);
    if (inflight !== undefined) {
      return inflight;
    }
    const task: Promise<image.PixelMap | undefined> =
      PreviewService.decode(account, file, size, cacheDir, key, priority);
    PreviewService.pendingPixels.set(key, task);
    try {
      return await task;
    } finally {
      PreviewService.pendingPixels.delete(key);
    }
  }

  /** 预取缩略图到磁盘（用于媒体网格可见窗口） */
  static async prefetch(account: CloudAccount, file: CloudFile, size: number,
    cacheDir: string): Promise<void> {
    await PreviewService.previewPath(account, file, size, cacheDir, PreviewPriority.Nearby);
  }

  /** 取消指定 key 的排队/活动请求 */
  static cancel(key: string): void {
    PreviewService.cancelKey(key);
  }

  /** 取消单个 key：标记、唤醒等待者并中止活动句柄 */
  private static cancelKey(key: string): void {
    PreviewService.canceled.add(key);
    for (let index = PreviewService.waiters.length - 1; index >= 0; index--) {
      if (PreviewService.waiters[index].key === key) {
        const waiter: PreviewWaiter = PreviewService.waiters[index];
        PreviewService.waiters.splice(index, 1);
        waiter.resolve();
      }
    }
    const handle: CancelableBinary | undefined = PreviewService.activeHandles.get(key);
    if (handle !== undefined) {
      handle.cancel();
      PreviewService.activeHandles.delete(key);
    }
  }

  /** 取消全部缩略图请求 */
  static cancelAll(): void {
    const keys: string[] = [];
    for (let index = 0; index < PreviewService.waiters.length; index++) {
      keys.push(PreviewService.waiters[index].key);
    }
    PreviewService.activeHandles.forEach((_handle: CancelableBinary, key: string): void => {
      keys.push(key);
    });
    for (let index = 0; index < keys.length; index++) {
      PreviewService.cancelKey(keys[index]);
    }
    PreviewService.waiters = [];
    PreviewService.pendingPaths.clear();
    PreviewService.pendingPixels.clear();
    // activeRequests 由各在途任务的 finally 中 release() 递减，避免计数被重置后并发失控
  }

  /** 生成缓存键：尺寸 + 账号/文件/etag 哈希 */
  private static cacheKey(account: CloudAccount, file: CloudFile, size: number): string {
    const tier: number = PreviewService.tierSize(size);
    const source: string = `${account.serverUrl}|${PreviewService.accountKeyOf(account)}|${file.fileId}|${file.path}|${file.etag}|${file.photosPreview ? 'photos2' : 'core'}|ratio`;
    return `${tier}_${PreviewService.hashOf(source)}`;
  }

  /** 账号目录名（与 AccountIdentity 命名空间一致，避免哈希碰撞串用） */
  private static accountDir(cacheDir: string, account: CloudAccount): string {
    return `${cacheDir}/thumbs/${AccountIdentity.accountHash(account)}`;
  }

  /** 对外暴露请求 key，供组件取消 */
  static requestKey(account: CloudAccount, file: CloudFile, size: number): string {
    return PreviewService.cacheKey(account, file, size);
  }

  /** 字符串哈希（用于缓存文件名） */
  private static hashOf(text: string): string {
    let hash: number = 0;
    for (let index = 0; index < text.length; index++) {
      hash = (hash * 31 + text.charCodeAt(index)) % 2147483647;
    }
    return hash.toString(16);
  }

  /**
   * 生成预览接口地址。
   * 优先 fileId（现代 `/core/preview`）；缺失时按需解析 fileId；仍无则回退 legacy `preview.png?file=`。
   */
  private static async previewUrl(account: CloudAccount, file: CloudFile, size: number): Promise<string> {
    let fileId: string = file.fileId;
    if (fileId.length === 0) {
      try {
        const found: CloudFile | null = await FileSearchService.findByPath(account, file.path);
        if (found !== null) {
          fileId = found.fileId;
        }
      } catch (error) {
        fileId = '';
      }
    }
    if (fileId.length > 0) {
      if (file.photosPreview) {
        // 相册成员（含他人共享的协作相册）：Photos 预览接口按相册成员关系鉴权
        return `${account.serverUrl}/index.php/apps/photos/api/v1/preview/` +
          `${encodeURIComponent(fileId)}?x=${size}&y=${size}`;
      }
      return `${account.serverUrl}/index.php/core/preview?fileId=${encodeURIComponent(fileId)}` +
        `&x=${size}&y=${size}&a=1&forceIcon=0`;
    }
    // legacy 路径式预览（参数为 file）；文件缺 fileId 时的最后兜底
    return `${account.serverUrl}/index.php/core/preview.png?file=${encodeURIComponent('/' + file.path)}` +
      `&x=${size}&y=${size}&a=1`;
  }

  /** 下载并写入磁盘缓存 */
  private static async fetchToFile(account: CloudAccount, file: CloudFile, size: number,
    cacheDir: string, key: string, target: string,
    priority: PreviewPriority = PreviewPriority.Visible): Promise<string> {
    const tier: number = PreviewService.tierSize(size);
    const dir: string = PreviewService.accountDir(cacheDir, account);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (dirError) {
      return '';
    }
    await PreviewService.acquire(key, priority);
    if (PreviewService.canceled.has(key)) {
      PreviewService.canceled.delete(key);
      PreviewService.release();
      return '';
    }
    try {
      const url: string = await PreviewService.previewUrl(account, file, tier);
      const handle: CancelableBinary = HttpService.startBinary(url, account);
      PreviewService.activeHandles.set(key, handle);
      const result: HttpBinaryResult = await handle.result;
      if (PreviewService.canceled.has(key)) {
        PreviewService.canceled.delete(key);
        return '';
      }
      if (result.code < 200 || result.code >= 300 || result.body === undefined) {
        hilog.warn(PREVIEW_DOMAIN, PREVIEW_TAG,
          `preview failed status=%{public}d body=%{public}s path=%{public}s`,
          result.code, result.body === undefined ? 'none' : 'ok', file.path);
        // 协作相册中的他人照片：Photos 预览接口可能 404，回退为相册 DAV 原图
        if (result.code === 403 || result.code === 404) {
          const saved: boolean =
            await PreviewService.fetchOriginalToFile(account, file, target, key);
          if (saved) {
            PreviewService.trimDisk(dir);
            return target;
          }
        }
        // 仅永久性错误才落库，避免一次 5xx/限流让缩略图空白 7 天
        if (PreviewService.isPermanentFailure(result.code)) {
          PreviewService.markFailed(account, key);
        }
        return '';
      }
      if (!PreviewService.looksLikeImage(result.contentType, result.body)) {
        hilog.warn(PREVIEW_DOMAIN, PREVIEW_TAG,
          `preview not image type=%{public}s path=%{public}s`, result.contentType, file.path);
        PreviewService.markFailed(account, key);
        return '';
      }
      if (PreviewService.canceled.has(key)) {
        PreviewService.canceled.delete(key);
        return '';
      }
      const temp: string = `${target}.tmp`;
      const cacheFile = fileIo.openSync(temp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(cacheFile.fd, result.body);
      } finally {
        fileIo.closeSync(cacheFile);
      }
      if (fileIo.statSync(temp).size <= 0) {
        PreviewService.removeFile(temp);
        PreviewService.markFailed(account, key);
        return '';
      }
      PreviewService.removeFile(target);
      fileIo.renameSync(temp, target);
      PreviewService.rememberDisk(target, fileIo.statSync(target).size, Date.now());
      PreviewService.clearFailure(account, key);
      PreviewService.trimDisk(dir);
      return target;
    } catch (error) {
      if (!PreviewService.canceled.has(key)) {
        PreviewService.removeFile(target);
        // 网络抖动/超时不落库，后续可见时再重试
        hilog.warn(PREVIEW_DOMAIN, PREVIEW_TAG, `preview error %{public}s`, `${error}`);
      }
      PreviewService.canceled.delete(key);
      return '';
    } finally {
      PreviewService.activeHandles.delete(key);
      PreviewService.release();
    }
  }

  /** 是否具备相册原图兜底条件 */
  private static canFetchOriginal(file: CloudFile): boolean {
    return file.photosPreview && file.hrefPath.length > 0 &&
      file.mimeType.toLowerCase().startsWith('image/') &&
      file.pixelWidth > 0 && file.pixelHeight > 0;
  }

  /** 相册成员原图兜底：预览接口 403/404 时按 DAV href 直取原图（仅图片且尺寸已知） */
  private static async fetchOriginalToFile(account: CloudAccount, file: CloudFile,
    target: string, key: string): Promise<boolean> {
    if (!PreviewService.canFetchOriginal(file)) {
      return false;
    }
    // size=0 表示服务端未提供长度：仍允许尝试，但同样受下载结果大小上限保护
    if (file.size > PreviewService.MAX_FALLBACK_BYTES) {
      hilog.warn(PREVIEW_DOMAIN, PREVIEW_TAG,
        'preview original fallback skipped (size=%{public}d) path=%{public}s',
        file.size, file.path);
      return false;
    }
    let url: string = '';
    try {
      url = PreviewService.davUrlOf(account, file.hrefPath);
    } catch (error) {
      return false;
    }
    try {
      const handle: CancelableBinary = HttpService.startBinary(url, account);
      const result: HttpBinaryResult = await handle.result;
      if (PreviewService.canceled.has(key)) {
        PreviewService.canceled.delete(key);
        return false;
      }
      if (result.code < 200 || result.code >= 300 || result.body === undefined) {
        return false;
      }
      if (result.body.byteLength <= 0 || result.body.byteLength > PreviewService.MAX_FALLBACK_BYTES) {
        return false;
      }
      const contentType: string = result.contentType.toLowerCase();
      if (contentType.length > 0 && contentType !== 'application/octet-stream' &&
        !contentType.startsWith('image/')) {
        return false;
      }
      const temp: string = `${target}.tmp`;
      const cacheFile = fileIo.openSync(temp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(cacheFile.fd, result.body);
      } finally {
        fileIo.closeSync(cacheFile);
      }
      if (fileIo.statSync(temp).size <= 0) {
        PreviewService.removeFile(temp);
        return false;
      }
      PreviewService.removeFile(target);
      fileIo.renameSync(temp, target);
      PreviewService.rememberDisk(target, fileIo.statSync(target).size, Date.now());
      PreviewService.clearFailure(account, key);
      hilog.info(PREVIEW_DOMAIN, PREVIEW_TAG,
        'preview original fallback path=%{public}s', file.path);
      return true;
    } catch (error) {
      hilog.warn(PREVIEW_DOMAIN, PREVIEW_TAG,
        'preview original fallback failed %{public}s', `${error}`);
      return false;
    }
  }

  /** 将 DAV href（可能含空格/Unicode）编码为完整 URL */
  private static davUrlOf(account: CloudAccount, hrefPath: string): string {
    let base: string = account.serverUrl;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    const clean: string = hrefPath.startsWith('/') ? hrefPath : `/${hrefPath}`;
    const encoded: string = clean.split('/')
      .map((part: string): string => encodeURIComponent(part))
      .join('/');
    return `${base}${encoded}`;
  }

  /** 按原图尺寸与目标档位计算解码尺寸（不放大） */
  private static decodeBounds(file: CloudFile, size: number): image.Size | undefined {
    if (file.pixelWidth <= 0 || file.pixelHeight <= 0) {
      return undefined;
    }
    const tier: number = PreviewService.tierSize(size);
    const scale: number = Math.min(tier / file.pixelWidth, tier / file.pixelHeight, 1);
    return {
      width: Math.max(1, Math.round(file.pixelWidth * scale)),
      height: Math.max(1, Math.round(file.pixelHeight * scale))
    };
  }

  /** 解码磁盘缩略图为 PixelMap 并放入内存缓存 */
  private static async decode(account: CloudAccount, file: CloudFile, size: number,
    cacheDir: string, key: string, priority: PreviewPriority = PreviewPriority.Visible): Promise<image.PixelMap | undefined> {
    const path: string = await PreviewService.previewPath(account, file, size, cacheDir, priority);
    if (path.length === 0) {
      return undefined;
    }
    const source: image.ImageSource = image.createImageSource(path);
    try {
      const bounds: image.Size | undefined = PreviewService.decodeBounds(file, size);
      let pixel: image.PixelMap;
      if (bounds !== undefined) {
        const options: image.DecodingOptions = { desiredSize: bounds };
        pixel = await source.createPixelMap(options);
      } else {
        pixel = await source.createPixelMap();
      }
      if (PreviewService.canceled.has(key)) {
        PreviewService.canceled.delete(key);
        try {
          pixel.release();
        } catch (releaseError) {
          // 已释放时忽略
        }
        return undefined;
      }
      PreviewService.remember(key, pixel, size);
      return pixel;
    } catch (error) {
      PreviewService.removeFile(path);
      // 相册原图兜底解码失败时标记失败，避免每次渲染重复下载同一原图
      if (file.photosPreview && file.hrefPath.length > 0) {
        PreviewService.markFailed(account, key);
        hilog.warn(PREVIEW_DOMAIN, PREVIEW_TAG,
          'preview decode failed, fallback disabled for path=%{public}s', file.path);
      }
      return undefined;
    } finally {
      source.release();
    }
  }

  /** 写入内存缓存；按真实字节预算淘汰最旧项 */
  private static remember(key: string, pixel: image.PixelMap, size: number): void {
    let bytes: number = 0;
    try {
      bytes = pixel.getPixelBytesNumber();
    } catch (error) {
      const tier: number = PreviewService.tierSize(size);
      bytes = tier * tier * 4;
    }
    if (bytes <= 0) {
      const tier: number = PreviewService.tierSize(size);
      bytes = tier * tier * 4;
    }
    if (bytes > PreviewService.MAX_CACHE_BYTES) {
      return;
    }
    while ((PreviewService.cachedBytes + bytes > PreviewService.MAX_CACHE_BYTES ||
      PreviewService.pixels.size >= PreviewService.MAX_CACHED_PIXELS) &&
      PreviewService.pixels.size > 0) {
      PreviewService.evictOldest();
    }
    PreviewService.pixels.set(key, pixel);
    PreviewService.pixelBytes.set(key, bytes);
    PreviewService.cachedBytes = PreviewService.cachedBytes + bytes;
  }

  /** 淘汰最久未使用的一项（Map 插入顺序 + 命中时移动到末尾） */
  private static evictOldest(): void {
    let oldest: string = '';
    PreviewService.pixels.forEach((_value: image.PixelMap, itemKey: string): void => {
      if (oldest.length === 0) {
        oldest = itemKey;
      }
    });
    if (oldest.length === 0) {
      return;
    }
    const oldPixel: image.PixelMap | undefined = PreviewService.pixels.get(oldest);
    if (oldPixel !== undefined) {
      try {
        oldPixel.release();
      } catch (error) {
        // 已释放时忽略
      }
    }
    const oldBytes: number = PreviewService.pixelBytes.get(oldest) ?? 0;
    PreviewService.cachedBytes = Math.max(0, PreviewService.cachedBytes - oldBytes);
    PreviewService.pixels.delete(oldest);
    PreviewService.pixelBytes.delete(oldest);
  }

  /** 记录磁盘条目 */
  private static rememberDisk(path: string, size: number, mtime: number): void {
    const previous: DiskEntry | undefined = PreviewService.diskIndex.get(path);
    if (previous !== undefined) {
      PreviewService.diskBytes -= previous.size;
    }
    PreviewService.diskIndex.set(path, { size: size, mtime: mtime });
    PreviewService.diskBytes += size;
  }

  /** 按容量预算清理磁盘缩略图（使用索引，不每次扫描目录） */
  private static trimDisk(dir: string): void {
    const now: number = Date.now();
    if (now - PreviewService.lastTrim < 60000) {
      return;
    }
    PreviewService.lastTrim = now;
    try {
      if (PreviewService.diskDir !== dir || PreviewService.diskIndex.size === 0) {
        PreviewService.diskIndex.clear();
        PreviewService.diskBytes = 0;
        PreviewService.diskDir = dir;
        const names: string[] = fileIo.listFileSync(dir);
        for (let index = 0; index < names.length; index++) {
          const full: string = `${dir}/${names[index]}`;
          if (full.endsWith('.tmp')) {
            PreviewService.removeFile(full);
            continue;
          }
          try {
            const info = fileIo.statSync(full);
            PreviewService.rememberDisk(full, info.size, info.mtime);
          } catch (statError) {
            // 跳过无法访问的文件
          }
        }
      }
      if (PreviewService.diskBytes <= PreviewService.MAX_DISK_BYTES) {
        return;
      }
      const paths: string[] = [];
      PreviewService.diskIndex.forEach((entry: DiskEntry, path: string): void => {
        paths.push(path);
      });
      paths.sort((a: string, b: string): number => {
        const left: DiskEntry | undefined = PreviewService.diskIndex.get(a);
        const right: DiskEntry | undefined = PreviewService.diskIndex.get(b);
        return (left !== undefined ? left.mtime : 0) - (right !== undefined ? right.mtime : 0);
      });
      for (let index = 0; index < paths.length && PreviewService.diskBytes > PreviewService.MAX_DISK_BYTES; index++) {
        PreviewService.removeFile(paths[index]);
      }
    } catch (error) {
      // 目录不可读时跳过
    }
  }

  /** 判断预览失败是否为永久性（仅永久错误才落库） */
  private static isPermanentFailure(code: number): boolean {
    return code === 403 || code === 404 || code === 410 || code === 415;
  }

  /** 判断响应是否为图片（Content-Type 或文件头魔数） */
  private static looksLikeImage(contentType: string, body: ArrayBuffer): boolean {
    if (contentType.toLowerCase().startsWith('image/')) {
      return true;
    }
    const bytes: Uint8Array = new Uint8Array(body);
    if (bytes.length < 4) {
      return false;
    }
    if (bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF) {
      return true;
    }
    if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47) {
      return true;
    }
    if (bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46) {
      return true;
    }
    return false;
  }

  /** 判断文件是否存在 */
  private static fileExists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (error) {
      return false;
    }
  }

  /** 删除文件（忽略错误） */
  private static removeFile(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
      const entry: DiskEntry | undefined = PreviewService.diskIndex.get(path);
      if (entry !== undefined) {
        PreviewService.diskBytes = Math.max(0, PreviewService.diskBytes - entry.size);
        PreviewService.diskIndex.delete(path);
      }
    } catch (error) {
      return;
    }
  }

  /** 滚动状态：滚动中只放行可见请求 */
  static setScrolling(value: boolean): void {
    PreviewService.scrolling = value;
    if (!value) {
      while (PreviewService.activeRequests < PreviewService.MAX_CONCURRENT &&
        PreviewService.waiters.length > 0) {
        const next: PreviewWaiter = PreviewService.waiters.shift() as PreviewWaiter;
        PreviewService.activeRequests++;
        next.resolve();
      }
    }
  }

  /** 系统低内存时按 LRU 淘汰一半内存缓存，保留最近可见的缩略图 */
  static handleMemoryPressure(): void {
    const targetBytes: number = Math.floor(PreviewService.MAX_CACHE_BYTES / 2);
    const targetCount: number = Math.max(16, Math.floor(PreviewService.MAX_CACHED_PIXELS / 2));
    while ((PreviewService.cachedBytes > targetBytes ||
      PreviewService.pixels.size > targetCount) && PreviewService.pixels.size > 0) {
      PreviewService.evictOldest();
    }
  }

  /** 获取网络请求并发令牌 */
  private static acquire(key: string, priority: PreviewPriority): Promise<void> {
    if (PreviewService.scrolling && priority !== PreviewPriority.Visible) {
      return new Promise<void>((resolve: () => void) => {
        PreviewService.waiters.push({ key: key, priority: priority, resolve: resolve });
        PreviewService.waiters.sort((a: PreviewWaiter, b: PreviewWaiter): number => a.priority - b.priority);
      });
    }
    if (PreviewService.activeRequests < PreviewService.MAX_CONCURRENT) {
      PreviewService.activeRequests++;
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void) => {
      PreviewService.waiters.push({ key: key, priority: priority, resolve: resolve });
      PreviewService.waiters.sort((a: PreviewWaiter, b: PreviewWaiter): number => a.priority - b.priority);
    });
  }

  /** 释放并发令牌并唤醒等待者 */
  private static release(): void {
    if (!PreviewService.scrolling && PreviewService.waiters.length > 0) {
      const next: PreviewWaiter = PreviewService.waiters.shift() as PreviewWaiter;
      next.resolve();
      return;
    }
    if (PreviewService.activeRequests > 0) {
      PreviewService.activeRequests--;
    }
  }
}
