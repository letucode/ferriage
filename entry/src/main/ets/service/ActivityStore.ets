/**
 * 动态本地缓存。
 * 首屏先读本地 JSON 动态，再增量同步；保存最新/最旧活动 id 供分页。
 */

import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { ActivityEntry, CloudAccount, createEmptyActivity } from '../model/Models';
import { AccountIdentity } from '../common/AccountIdentity';

const ACTIVITY_TAG: string = 'ActivityStore';
const ACTIVITY_DOMAIN: number = 0x0001;

/** 动态缓存内容 */
export interface ActivityCache {
  entries: ActivityEntry[];
  newestId: number;
  oldestId: number;
}

/** 创建空缓存 */
export function createEmptyActivityCache(): ActivityCache {
  return { entries: [], newestId: 0, oldestId: 0 };
}

/** 动态缓存服务 */
export class ActivityStore {
  /** 账号缓存文件名 */
  private static fileName(account: CloudAccount): string {
    return `activity_${AccountIdentity.accountHash(account)}.json`;
  }

  /** 缓存文件完整路径 */
  private static filePath(context: common.Context, account: CloudAccount): string {
    return `${context.filesDir}/${ActivityStore.fileName(account)}`;
  }

  /** 读取缓存，失败返回空缓存 */
  static load(context: common.Context, account: CloudAccount): ActivityCache {
    const path: string = ActivityStore.filePath(context, account);
    try {
      if (!fileIo.accessSync(path)) {
        return createEmptyActivityCache();
      }
      const raw: string = fileIo.readTextSync(path);
      if (raw.length === 0) {
        return createEmptyActivityCache();
      }
      const parsed = JSON.parse(raw) as ActivityCache;
      const result: ActivityCache = createEmptyActivityCache();
      result.newestId = parsed.newestId ?? 0;
      result.oldestId = parsed.oldestId ?? 0;
      if (Array.isArray(parsed.entries)) {
        for (let index = 0; index < parsed.entries.length; index++) {
          const item: ActivityEntry = ActivityStore.normalize(parsed.entries[index]);
          if (item.id.length > 0) {
            result.entries.push(item);
          }
        }
      }
      return result;
    } catch (error) {
      hilog.warn(ACTIVITY_DOMAIN, ACTIVITY_TAG, 'load failed %{public}s', `${error}`);
      return createEmptyActivityCache();
    }
  }

  /** 保存缓存（不再截断条目；临时文件 + rename 保证原子性） */
  static save(context: common.Context, account: CloudAccount, cache: ActivityCache): void {
    const path: string = ActivityStore.filePath(context, account);
    const temp: string = `${path}.tmp`;
    try {
      const payload: ActivityCache = {
        entries: cache.entries,
        newestId: cache.newestId,
        oldestId: cache.oldestId
      };
      const file = fileIo.openSync(temp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(payload));
        try {
          fileIo.fsyncSync(file.fd);
        } catch (syncError) {
          // 部分文件系统不支持 fsync，忽略
        }
      } finally {
        fileIo.closeSync(file);
      }
      try {
        if (fileIo.accessSync(path)) {
          fileIo.unlinkSync(path);
        }
      } catch (unlinkError) {
        // 目标不存在或不可删时由 rename 覆盖
      }
      fileIo.renameSync(temp, path);
    } catch (error) {
      try {
        if (fileIo.accessSync(temp)) {
          fileIo.unlinkSync(temp);
        }
      } catch (cleanupError) {
        // 忽略临时文件清理失败
      }
      hilog.warn(ACTIVITY_DOMAIN, ACTIVITY_TAG, 'save failed %{public}s', `${error}`);
    }
  }

  /** 清空账号缓存 */
  static clear(context: common.Context, account: CloudAccount): void {
    const path: string = ActivityStore.filePath(context, account);
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      hilog.warn(ACTIVITY_DOMAIN, ACTIVITY_TAG, 'clear failed %{public}s', `${error}`);
    }
  }

  /** 归一化缓存项，兼容旧字段 */
  private static normalize(raw: ActivityEntry): ActivityEntry {
    const item: ActivityEntry = createEmptyActivity();
    item.id = raw.id ?? '';
    item.subject = raw.subject ?? '';
    item.message = raw.message ?? '';
    item.user = raw.user ?? '';
    item.objectName = raw.objectName ?? '';
    item.type = raw.type ?? '';
    item.link = raw.link ?? '';
    item.timeMs = raw.timeMs ?? 0;
    item.app = raw.app ?? '';
    item.icon = raw.icon ?? '';
    item.objectType = raw.objectType ?? '';
    item.objectId = raw.objectId ?? '';
    item.previews = Array.isArray(raw.previews) ? raw.previews : [];
    return item;
  }
}
