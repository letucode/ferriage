/**
 * 文件备份配置存储。
 * 复用应用偏好文件，按账号 id 保存独立配置与备份源列表。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { CloudAccount } from '../model/Models';
import {
  createDefaultFileBackupSettings,
  FileBackupSettings,
  FileBackupSource,
  normalizeFileBackupDestination
} from '../model/FileBackupSettings';
import { DEFAULT_BACKUP_INTERVAL_MINUTES } from '../common/BackupContract';
import { AccountStore, PREFERENCES_STORE } from './AccountStore';

/** 文件备份配置键前缀 */
const KEY_PREFIX: string = 'file_backup_settings_';

/** 文件备份配置存储 */
export class FileBackupStore {
  /** 串行化队列：避免服务与设置页并发读-改-写互相覆盖 */
  private static chain: Promise<void> = Promise.resolve();

  /** 将写操作追加到串行队列 */
  private static enqueue(work: () => Promise<void>): Promise<void> {
    const next: Promise<void> = FileBackupStore.chain.then(work, work);
    FileBackupStore.chain = next.then((): void => {}, (): void => {});
    return next;
  }

  /** 账号对应的配置键 */
  private static keyOf(account: CloudAccount): string {
    return `${KEY_PREFIX}${AccountStore.accountId(account)}`;
  }

  /** 账号 id 变化时迁移配置键 */
  static async renameAccount(context: common.Context, previous: CloudAccount,
    next: CloudAccount): Promise<void> {
    const previousKey: string = FileBackupStore.keyOf(previous);
    const nextKey: string = FileBackupStore.keyOf(next);
    if (previousKey === nextKey) {
      return;
    }
    await FileBackupStore.enqueue(async (): Promise<void> => {
      try {
        const store = await preferences.getPreferences(context, PREFERENCES_STORE);
        const raw = await store.get(previousKey, '');
        if (typeof raw === 'string' && raw.length > 0) {
          const existing = await store.get(nextKey, '');
          // 目标已存在（补跑场景）时保留较新的值，只清理旧键，避免回退
          if (typeof existing !== 'string' || existing.length === 0) {
            await store.put(nextKey, raw);
          }
          await store.delete(previousKey);
          await store.flush();
        }
      } catch (error) {
        return;
      }
    });
  }

  /** 校验并补全配置字段 */
  private static normalize(parsed: FileBackupSettings | null): FileBackupSettings {
    const settings: FileBackupSettings = createDefaultFileBackupSettings();
    if (parsed === null || parsed === undefined) {
      return settings;
    }
    settings.enabled = parsed.enabled ?? false;
    settings.wifiOnly = parsed.wifiOnly ?? true;
    settings.destination = normalizeFileBackupDestination(parsed.destination ?? 'FilesBackup');
    settings.includeHidden = parsed.includeHidden ?? true;
    settings.lastBackupAt = typeof parsed.lastBackupAt === 'number' && parsed.lastBackupAt > 0
      ? parsed.lastBackupAt : 0;
    settings.lastCheckedAt = typeof parsed.lastCheckedAt === 'number' && parsed.lastCheckedAt > 0
      ? parsed.lastCheckedAt : 0;
    settings.autoIntervalMinutes = typeof parsed.autoIntervalMinutes === 'number' &&
      parsed.autoIntervalMinutes > 0 ? parsed.autoIntervalMinutes : DEFAULT_BACKUP_INTERVAL_MINUTES;
    settings.lastFileCount = typeof parsed.lastFileCount === 'number' && parsed.lastFileCount > 0
      ? parsed.lastFileCount : 0;
    settings.lastScanFailed = typeof parsed.lastScanFailed === 'number' && parsed.lastScanFailed > 0
      ? parsed.lastScanFailed : 0;
    settings.lastRunDone = typeof parsed.lastRunDone === 'number' && parsed.lastRunDone > 0
      ? parsed.lastRunDone : 0;
    settings.lastRunTotal = typeof parsed.lastRunTotal === 'number' && parsed.lastRunTotal > 0
      ? parsed.lastRunTotal : 0;
    settings.lastRunStoppedAt = typeof parsed.lastRunStoppedAt === 'number' &&
      parsed.lastRunStoppedAt > 0 ? parsed.lastRunStoppedAt : 0;
    settings.lastRunResumable = parsed.lastRunResumable === true;
    const sources: FileBackupSource[] = [];
    if (parsed.sources !== undefined && parsed.sources !== null) {
      for (let index = 0; index < parsed.sources.length; index++) {
        const source: FileBackupSource = parsed.sources[index];
        if (source === undefined || source === null || source.uri === undefined || source.uri.length === 0) {
          continue;
        }
        sources.push({
          uri: source.uri,
          name: source.name !== undefined && source.name.length > 0 ? source.name : 'Folder',
          addedAt: typeof source.addedAt === 'number' ? source.addedAt : 0
        });
      }
    }
    settings.sources = sources;
    return settings;
  }

  /** 读取账号配置 */
  static async load(context: common.Context, account: CloudAccount): Promise<FileBackupSettings> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(FileBackupStore.keyOf(account), '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return createDefaultFileBackupSettings();
      }
      const parsed = JSON.parse(raw) as FileBackupSettings;
      return FileBackupStore.normalize(parsed);
    } catch (error) {
      return createDefaultFileBackupSettings();
    }
  }

  /** 严格读取：读取/解析失败返回 null，供 update 避免用默认值覆盖磁盘 */
  private static async loadForUpdate(context: common.Context,
    account: CloudAccount): Promise<FileBackupSettings | null> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(FileBackupStore.keyOf(account), '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return createDefaultFileBackupSettings();
      }
      try {
        const parsed = JSON.parse(raw) as FileBackupSettings;
        return FileBackupStore.normalize(parsed);
      } catch (parseError) {
        return null;
      }
    } catch (error) {
      return null;
    }
  }

  /** 保存账号配置（串行写入） */
  static async save(context: common.Context, account: CloudAccount,
    settings: FileBackupSettings): Promise<void> {
    await FileBackupStore.enqueue(async (): Promise<void> => {
      await FileBackupStore.writeDirect(context, account, settings);
    });
  }

  /** 基于当前配置更新指定字段；读取/写入失败返回 false 且不写盘 */
  static async update(context: common.Context, account: CloudAccount,
    mutate: (target: FileBackupSettings) => void): Promise<boolean> {
    let saved: boolean = false;
    await FileBackupStore.enqueue(async (): Promise<void> => {
      try {
        const settings: FileBackupSettings | null =
          await FileBackupStore.loadForUpdate(context, account);
        if (settings === null) {
          return;
        }
        mutate(settings);
        await FileBackupStore.writeDirect(context, account, settings);
        saved = true;
      } catch (error) {
        saved = false;
      }
    });
    return saved;
  }

  /** 直接写盘（仅供队列内部调用） */
  private static async writeDirect(context: common.Context, account: CloudAccount,
    settings: FileBackupSettings): Promise<void> {
    const store = await preferences.getPreferences(context, PREFERENCES_STORE);
    await store.put(FileBackupStore.keyOf(account), JSON.stringify(settings));
    await store.flush();
  }

  /** 移除账号配置 */
  static async remove(context: common.Context, account: CloudAccount): Promise<void> {
    await FileBackupStore.enqueue(async (): Promise<void> => {
      try {
        const store = await preferences.getPreferences(context, PREFERENCES_STORE);
        await store.delete(FileBackupStore.keyOf(account));
        await store.flush();
      } catch (error) {
        return;
      }
    });
  }
}
