/**
 * 播放进度续播存储：按账号 + 文件记录上次位置（毫秒）。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

const STORE_NAME: string = 'media_playback_progress';

/** 续播进度 */
export class PlaybackProgressStore {
  /** 读取上次位置，无记录返回 0 */
  static async load(context: common.Context, key: string): Promise<number> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(key, 0);
      return typeof raw === 'number' && Number.isFinite(raw) && raw > 0 ? raw : 0;
    } catch (error) {
      return 0;
    }
  }

  /** 保存位置 */
  static async save(context: common.Context, key: string, positionMs: number): Promise<void> {
    if (key.length === 0 || !Number.isFinite(positionMs) || positionMs < 0) {
      return;
    }
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(key, Math.floor(positionMs));
      await store.flush();
    } catch (error) {
      return;
    }
  }

  /** 清除记录 */
  static async clear(context: common.Context, key: string): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.delete(key);
      await store.flush();
    } catch (error) {
      return;
    }
  }

  /** 清除指定账号的全部播放进度 */
  static async clearAccount(context: common.Context, accountId: string): Promise<void> {
    if (accountId.length === 0) {
      return;
    }
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw: Object = await store.getAll();
      const all: Record<string, Object> = raw as Record<string, Object>;
      const keys: string[] = Object.keys(all);
      const prefix: string = `${accountId}|`;
      for (let index = 0; index < keys.length; index++) {
        if (keys[index].startsWith(prefix)) {
          await store.delete(keys[index]);
        }
      }
      await store.flush();
    } catch (error) {
      return;
    }
  }

  /** 账号 id 变化时迁移全部续播进度键 */
  static async renameAccount(context: common.Context, previousId: string, nextId: string): Promise<void> {
    if (previousId.length === 0 || nextId.length === 0 || previousId === nextId) {
      return;
    }
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw: Object = await store.getAll();
      const all: Record<string, Object> = raw as Record<string, Object>;
      const keys: string[] = Object.keys(all);
      const previousPrefix: string = `${previousId}|`;
      const nextPrefix: string = `${nextId}|`;
      let changed: boolean = false;
      for (let index = 0; index < keys.length; index++) {
        if (!keys[index].startsWith(previousPrefix)) {
          continue;
        }
        const value: Object = all[keys[index]];
        if (typeof value === 'number') {
          const nextKey: string = `${nextPrefix}${keys[index].substring(previousPrefix.length)}`;
          // 目标键已存在（补跑场景）时保留新值，避免旧进度回退
          if (typeof all[nextKey] !== 'number') {
            await store.put(nextKey, value);
          }
          await store.delete(keys[index]);
          changed = true;
        }
      }
      if (changed) {
        await store.flush();
      }
    } catch (error) {
      return;
    }
  }

  /** 当前账号进度条数 */
  static async countAccount(context: common.Context, accountId: string): Promise<number> {
    if (accountId.length === 0) {
      return 0;
    }
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw: Object = await store.getAll();
      const all: Record<string, Object> = raw as Record<string, Object>;
      const keys: string[] = Object.keys(all);
      const prefix: string = `${accountId}|`;
      let count: number = 0;
      for (let index = 0; index < keys.length; index++) {
        if (keys[index].startsWith(prefix)) {
          count++;
        }
      }
      return count;
    } catch (error) {
      return 0;
    }
  }
}
