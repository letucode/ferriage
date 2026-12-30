/**
 * 用户头像服务。
 * 从 Nextcloud 头像接口下载并缓存到本地，内存保留少量 PixelMap；失败回退首字母。
 */

import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { CloudAccount } from '../model/Models';
import { AccountIdentity } from '../common/AccountIdentity';
import { HttpBinaryResult, HttpService } from './HttpService';

/** 头像服务 */
export class AvatarService {
  private static readonly SIZE: number = 96;
  private static readonly MAX_MEMORY: number = 60;
  /** 磁盘头像有效期：超时后重新下载，避免服务端换头像后永久显示旧图 */
  private static readonly TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
  private static pixels: Map<string, image.PixelMap> = new Map();
  private static pending: Map<string, Promise<image.PixelMap | undefined>> = new Map();
  private static failed: Set<string> = new Set();

  /** 读取头像 PixelMap；失败返回 undefined */
  static async load(account: CloudAccount, user: string, cacheDir: string): Promise<image.PixelMap | undefined> {
    if (user.length === 0 || cacheDir.length === 0) {
      return undefined;
    }
    const key: string = AvatarService.cacheKey(account, user);
    const cached: image.PixelMap | undefined = AvatarService.pixels.get(key);
    if (cached !== undefined) {
      // 命中后移到末尾，保持 LRU 顺序
      AvatarService.pixels.delete(key);
      AvatarService.pixels.set(key, cached);
      return cached;
    }
    if (AvatarService.failed.has(key)) {
      return undefined;
    }
    const inflight: Promise<image.PixelMap | undefined> | undefined = AvatarService.pending.get(key);
    if (inflight !== undefined) {
      return inflight;
    }
    const task: Promise<image.PixelMap | undefined> =
      AvatarService.fetchAndDecode(account, user, cacheDir, key);
    AvatarService.pending.set(key, task);
    try {
      return await task;
    } finally {
      AvatarService.pending.delete(key);
    }
  }

  /** 释放内存头像（离开页面/切后台） */
  static trimMemory(): void {
    AvatarService.pixels.forEach((pixel: image.PixelMap): void => {
      try {
        pixel.release();
      } catch (error) {
        // 已释放时忽略
      }
    });
    AvatarService.pixels.clear();
  }

  /** 清空失败标记（下拉刷新时允许重试） */
  static resetFailures(): void {
    AvatarService.failed.clear();
  }

  /** 头像缓存键 */
  private static cacheKey(account: CloudAccount, user: string): string {
    const source: string = `${account.serverUrl}|${account.userId}|${user}`;
    let hash: number = 0;
    for (let index = 0; index < source.length; index++) {
      hash = (hash * 31 + source.charCodeAt(index)) % 2147483647;
    }
    return hash.toString(16);
  }

  /** 账号头像缓存目录 */
  private static accountDir(cacheDir: string, account: CloudAccount): string {
    return `${cacheDir}/avatars/${AccountIdentity.accountHash(account)}`;
  }

  /** 账号头像缓存大小 */
  static sizeOfAccount(cacheDir: string, account: CloudAccount): number {
    return AvatarService.directorySize(AvatarService.accountDir(cacheDir, account));
  }

  /** 清理账号头像缓存 */
  static clearAccount(cacheDir: string, account: CloudAccount): void {
    AvatarService.clearDirectory(AvatarService.accountDir(cacheDir, account));
    AvatarService.trimMemory();
    AvatarService.resetFailures();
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
        total += info.isDirectory() ? AvatarService.directorySize(full) : info.size;
      } catch (error) {
        // 忽略无法访问项
      }
    }
    return total;
  }

  /** 递归删除目录内容 */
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
          AvatarService.clearDirectory(full);
          fileIo.rmdirSync(full);
        } else {
          fileIo.unlinkSync(full);
        }
      } catch (error) {
        // 忽略单项失败
      }
    }
  }

  /** 下载并解码，优先磁盘缓存 */
  private static async fetchAndDecode(account: CloudAccount, user: string, cacheDir: string,
    key: string): Promise<image.PixelMap | undefined> {
    const dir: string = AvatarService.accountDir(cacheDir, account);
    const target: string = `${dir}/${key}.img`;
    try {
      if (!await fileIo.access(dir)) {
        try {
          await fileIo.mkdir(dir, true);
        } catch (error) {
          // 其他头像请求可能已创建同一目录
          if (!await fileIo.access(dir)) {
            return undefined;
          }
        }
      }
    } catch (error) {
      return undefined;
    }
    let data: ArrayBuffer | undefined = undefined;
    let stale: ArrayBuffer | undefined = undefined;
    try {
      const info: fileIo.Stat = await fileIo.stat(target);
      if (info.size > 0) {
        const mtimeMs: number = info.mtime < 100000000000 ? info.mtime * 1000 : info.mtime;
        const fresh: boolean = Date.now() - mtimeMs <= AvatarService.TTL_MS;
        const file: fileIo.File = await fileIo.open(target, fileIo.OpenMode.READ_ONLY);
        try {
          const buffer: ArrayBuffer = new ArrayBuffer(info.size);
          await fileIo.read(file.fd, buffer);
          if (fresh) {
            data = buffer;
          } else {
            stale = buffer;
          }
        } finally {
          await fileIo.close(file);
        }
      }
    } catch (error) {
      data = undefined;
    }
    if (data === undefined || data.byteLength === 0) {
      try {
        const url: string = `${account.serverUrl}/index.php/avatar/` +
          `${encodeURIComponent(user)}/${AvatarService.SIZE}`;
        const result: HttpBinaryResult = await HttpService.getBinary(url, account);
        if (result.code < 200 || result.code >= 300 || result.body === undefined ||
          result.body.byteLength === 0) {
          if (stale !== undefined && stale.byteLength > 0) {
            data = stale;
          } else {
            AvatarService.failed.add(key);
            return undefined;
          }
        } else {
          data = result.body;
        }
        if (data !== undefined && data.byteLength > 0 && result.body !== undefined) {
          try {
            const file: fileIo.File = await fileIo.open(target,
              fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
            try {
              await fileIo.write(file.fd, data);
            } finally {
              await fileIo.close(file);
            }
          } catch (error) {
            // 磁盘缓存失败不影响展示
          }
        }
      } catch (error) {
        if (stale !== undefined && stale.byteLength > 0) {
          data = stale;
        } else {
          AvatarService.failed.add(key);
          return undefined;
        }
      }
    }
    try {
      const source: image.ImageSource = image.createImageSource(data);
      try {
        const pixel: image.PixelMap = await source.createPixelMap();
        if (AvatarService.pixels.size >= AvatarService.MAX_MEMORY) {
          const first: string | undefined = AvatarService.pixels.keys().next().value;
          if (first !== undefined) {
            const oldest: image.PixelMap | undefined = AvatarService.pixels.get(first);
            if (oldest !== undefined) {
              try {
                oldest.release();
              } catch (releaseError) {
                // 已释放时忽略
              }
            }
            AvatarService.pixels.delete(first);
          }
        }
        AvatarService.pixels.set(key, pixel);
        return pixel;
      } finally {
        source.release();
      }
    } catch (error) {
      AvatarService.failed.add(key);
      return undefined;
    }
  }
}
