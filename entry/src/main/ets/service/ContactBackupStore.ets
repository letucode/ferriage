/**
 * 联系人备份配置存储。
 * 复用应用偏好文件，按账号 id 保存独立配置。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { CloudAccount } from '../model/Models';
import {
  ContactBackupSettings,
  createDefaultContactBackupSettings,
  normalizeContactBackupDestination
} from '../model/ContactBackupSettings';
import { DEFAULT_BACKUP_INTERVAL_MINUTES } from '../common/BackupContract';
import { AccountStore, PREFERENCES_STORE } from './AccountStore';
import { BackupFailureClassifier } from './BackupFailureClassifier';

/** 联系人备份配置键前缀 */
const KEY_PREFIX: string = 'contact_backup_settings_';

/** 联系人备份配置存储 */
export class ContactBackupStore {
  /** 串行化队列：避免服务与设置页并发读-改-写互相覆盖 */
  private static chain: Promise<void> = Promise.resolve();

  /** 将写操作追加到串行队列 */
  private static enqueue(work: () => Promise<void>): Promise<void> {
    const next: Promise<void> = ContactBackupStore.chain.then(work, work);
    ContactBackupStore.chain = next.then((): void => {}, (): void => {});
    return next;
  }

  /** 账号对应的配置键 */
  private static keyOf(account: CloudAccount): string {
    return `${KEY_PREFIX}${AccountStore.accountId(account)}`;
  }

  /** 账号 id 变化时迁移配置键 */
  static async renameAccount(context: common.Context, previous: CloudAccount,
    next: CloudAccount): Promise<void> {
    const previousKey: string = ContactBackupStore.keyOf(previous);
    const nextKey: string = ContactBackupStore.keyOf(next);
    if (previousKey === nextKey) {
      return;
    }
    await ContactBackupStore.enqueue(async (): Promise<void> => {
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
  private static normalize(parsed: ContactBackupSettings | null): ContactBackupSettings {
    const settings: ContactBackupSettings = createDefaultContactBackupSettings();
    if (parsed === null || parsed === undefined) {
      return settings;
    }
    settings.enabled = parsed.enabled ?? false;
    settings.destination = normalizeContactBackupDestination(parsed.destination ?? 'Contacts');
    settings.wifiOnly = parsed.wifiOnly ?? true;
    settings.lastBackupAt = typeof parsed.lastBackupAt === 'number' && parsed.lastBackupAt > 0
      ? parsed.lastBackupAt : 0;
    settings.lastFileName = parsed.lastFileName ?? '';
    settings.lastContactCount = typeof parsed.lastContactCount === 'number' &&
      parsed.lastContactCount > 0 ? parsed.lastContactCount : 0;
    settings.lastFingerprint = parsed.lastFingerprint ?? '';
    settings.lastDestination = parsed.lastDestination ?? '';
    settings.lastFailureRemotePath = parsed.lastFailureRemotePath ?? '';
    settings.lastCheckedAt = typeof parsed.lastCheckedAt === 'number' && parsed.lastCheckedAt > 0
      ? parsed.lastCheckedAt : 0;
    settings.autoIntervalMinutes = typeof parsed.autoIntervalMinutes === 'number' &&
      parsed.autoIntervalMinutes > 0 ? parsed.autoIntervalMinutes : DEFAULT_BACKUP_INTERVAL_MINUTES;
    settings.lastStoppedAt = typeof parsed.lastStoppedAt === 'number' &&
      parsed.lastStoppedAt > 0 ? parsed.lastStoppedAt : 0;
    settings.lastFailureKind = typeof parsed.lastFailureKind === 'number' &&
      parsed.lastFailureKind > 0 ? parsed.lastFailureKind : 0;
    settings.lastFailureAt = typeof parsed.lastFailureAt === 'number' &&
      parsed.lastFailureAt > 0 ? parsed.lastFailureAt : 0;
    settings.lastFailureText = parsed.lastFailureText ?? '';
    settings.lastFileSize = typeof parsed.lastFileSize === 'number' &&
      parsed.lastFileSize > 0 ? parsed.lastFileSize : 0;
    settings.lastFileSha1 = parsed.lastFileSha1 ?? '';
    settings.lastFailureFingerprint = parsed.lastFailureFingerprint ?? '';
    settings.lastFailureSize = typeof parsed.lastFailureSize === 'number' &&
      parsed.lastFailureSize > 0 ? parsed.lastFailureSize : 0;
    settings.lastFailureSha1 = parsed.lastFailureSha1 ?? '';
    // 旧配置回填：仅在确有失败记录时保留 checksum 要求
    settings.lastRequireChecksum = settings.lastFailureAt > 0 &&
      (parsed.lastRequireChecksum === true ||
        BackupFailureClassifier.requiresChecksum(settings.lastFailureKind));
    settings.lastVerifyLevel = typeof parsed.lastVerifyLevel === 'number' &&
      parsed.lastVerifyLevel > 0 ? parsed.lastVerifyLevel : 0;
    settings.lastVerifiedAt = typeof parsed.lastVerifiedAt === 'number' &&
      parsed.lastVerifiedAt > 0 ? parsed.lastVerifiedAt : 0;
    return settings;
  }

  /** 读取账号配置 */
  static async load(context: common.Context, account: CloudAccount): Promise<ContactBackupSettings> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(ContactBackupStore.keyOf(account), '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return createDefaultContactBackupSettings();
      }
      const parsed = JSON.parse(raw) as ContactBackupSettings;
      return ContactBackupStore.normalize(parsed);
    } catch (error) {
      return createDefaultContactBackupSettings();
    }
  }

  /** 严格读取：读取/解析失败返回 null，供 update 避免用默认值覆盖磁盘 */
  private static async loadForUpdate(context: common.Context,
    account: CloudAccount): Promise<ContactBackupSettings | null> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(ContactBackupStore.keyOf(account), '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return createDefaultContactBackupSettings();
      }
      try {
        const parsed = JSON.parse(raw) as ContactBackupSettings;
        return ContactBackupStore.normalize(parsed);
      } catch (parseError) {
        return null;
      }
    } catch (error) {
      return null;
    }
  }

  /** 保存账号配置（串行写入） */
  static async save(context: common.Context, account: CloudAccount,
    settings: ContactBackupSettings): Promise<void> {
    await ContactBackupStore.enqueue(async (): Promise<void> => {
      await ContactBackupStore.writeDirect(context, account, settings);
    });
  }

  /** 基于当前配置更新指定字段；读取/写入失败返回 false 且不写盘 */
  static async update(context: common.Context, account: CloudAccount,
    mutate: (target: ContactBackupSettings) => void): Promise<boolean> {
    let saved: boolean = false;
    await ContactBackupStore.enqueue(async (): Promise<void> => {
      try {
        const settings: ContactBackupSettings | null =
          await ContactBackupStore.loadForUpdate(context, account);
        if (settings === null) {
          return;
        }
        mutate(settings);
        await ContactBackupStore.writeDirect(context, account, settings);
        saved = true;
      } catch (error) {
        saved = false;
      }
    });
    return saved;
  }

  /** 直接写盘（仅供队列内部调用） */
  private static async writeDirect(context: common.Context, account: CloudAccount,
    settings: ContactBackupSettings): Promise<void> {
    const store = await preferences.getPreferences(context, PREFERENCES_STORE);
    await store.put(ContactBackupStore.keyOf(account), JSON.stringify(settings));
    await store.flush();
  }

  /** 移除账号配置 */
  static async remove(context: common.Context, account: CloudAccount): Promise<void> {
    await ContactBackupStore.enqueue(async (): Promise<void> => {
      try {
        const store = await preferences.getPreferences(context, PREFERENCES_STORE);
        await store.delete(ContactBackupStore.keyOf(account));
        await store.flush();
      } catch (error) {
        return;
      }
    });
  }
}
