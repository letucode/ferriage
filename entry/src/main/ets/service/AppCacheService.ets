/**
 * 本地缓存统计与清理。
 * 仅处理应用自身产生的预览、头像、媒体索引与动态/相册索引，不触碰账号偏好与用户文件。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AvatarService } from './AvatarService';
import { DirectEditingService } from './DirectEditingService';
import { PreviewService } from './PreviewService';
import { MetadataRepository } from './MetadataRepository';

const DOMAIN: number = 0x0000;
const TAG: string = 'NxtCloudCache';

/** 需要统计/清理的 filesDir 缓存前缀 */
const CACHE_PREFIXES: string[] = ['media_index_', 'activity_', 'albums_', 'album_photos_'];

/** 缓存服务 */
export class AppCacheService {
  /** 统计缓存目录与索引 JSON 的总大小 */
  static async size(context: common.Context): Promise<number> {
    let total: number = 0;
    total += AppCacheService.directorySize(context.cacheDir);
    try {
      const names: string[] = fileIo.listFileSync(context.filesDir);
      for (let index = 0; index < names.length; index++) {
        if (!AppCacheService.isCacheFile(names[index])) {
          continue;
        }
        total += AppCacheService.fileSize(`${context.filesDir}/${names[index]}`);
      }
    } catch (error) {
      // 目录不可读时返回已统计部分
    }
    return total;
  }

  /** 清理全部应用缓存与内存缓存 */
  static async clearAll(context: common.Context): Promise<void> {
    AppCacheService.clearDirectory(context.cacheDir);
    try {
      const names: string[] = fileIo.listFileSync(context.filesDir);
      for (let index = 0; index < names.length; index++) {
        if (!AppCacheService.isCacheFile(names[index])) {
          continue;
        }
        try {
          fileIo.unlinkSync(`${context.filesDir}/${names[index]}`);
        } catch (error) {
          // 单个文件失败不影响其余清理
        }
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'list filesDir failed');
    }
    PreviewService.trimMemory();
    PreviewService.resetFailures();
    PreviewService.resetCacheState();
    try {
      await MetadataRepository.clearAll(context);
    } catch (error) {
      // 数据库清理失败时仍保留其余缓存清理结果
    }
    AvatarService.trimMemory();
    AvatarService.resetFailures();
    DirectEditingService.reset();
  }

  /** 判断是否为可清理的索引文件 */
  private static isCacheFile(name: string): boolean {
    if (!name.endsWith('.json')) {
      return false;
    }
    for (let index = 0; index < CACHE_PREFIXES.length; index++) {
      if (name.startsWith(CACHE_PREFIXES[index])) {
        return true;
      }
    }
    return false;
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
        if (info.isDirectory()) {
          total += AppCacheService.directorySize(full);
        } else {
          total += info.size;
        }
      } catch (error) {
        // 跳过无法访问的项
      }
    }
    return total;
  }

  /** 单个文件大小 */
  private static fileSize(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return 0;
    }
  }

  /** 递归删除目录内容（保留目录本身） */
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
          AppCacheService.clearDirectory(full);
          fileIo.rmdirSync(full);
        } else {
          fileIo.unlinkSync(full);
        }
      } catch (error) {
        // 跳过无法删除的项
      }
    }
  }
}
