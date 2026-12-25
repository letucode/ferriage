/**
 * 备份默认选项一次性迁移。
 * 将既有账号的媒体库备份置为「按拍摄日期创建子目录（按年）」、文件备份置为「包含隐藏文件」。
 * 通过偏好标记保证只执行一次；写入失败时不置标记，下次启动/前台重试。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CloudAccount } from '../model/Models';
import { PhotoBackupSettings } from '../model/PhotoBackupSettings';
import { FileBackupSettings } from '../model/FileBackupSettings';
import { AccountSnapshot, AccountStore, PREFERENCES_STORE } from './AccountStore';
import { PhotoBackupStore } from './PhotoBackupStore';
import { FileBackupStore } from './FileBackupStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'BackupDefaultsMigration';
/** 迁移标记键：置为 true 后不再重复执行 */
const FLAG_KEY: string = 'backup_defaults_forced_v1';

/** 备份默认选项迁移 */
export class BackupDefaultsMigration {
  /** 正在执行的迁移（并发去重） */
  private static inFlight: Promise<void> | null = null;

  /** 确保迁移已应用（幂等、并发安全） */
  static ensureApplied(context: common.Context): Promise<void> {
    if (BackupDefaultsMigration.inFlight !== null) {
      return BackupDefaultsMigration.inFlight;
    }
    const task: Promise<void> = BackupDefaultsMigration.apply(context)
      .catch((): void => {})
      .then((): void => {
        BackupDefaultsMigration.inFlight = null;
      });
    BackupDefaultsMigration.inFlight = task;
    return task;
  }

  /** 执行迁移：遍历全部账号并写入新默认值 */
  private static async apply(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const applied = await store.get(FLAG_KEY, false);
      if (applied === true) {
        return;
      }
      const snapshot: AccountSnapshot = await AccountStore.loadAll(context);
      let allOk: boolean = true;
      for (let index = 0; index < snapshot.accounts.length; index++) {
        const account: CloudAccount = snapshot.accounts[index];
        const photoOk: boolean = await PhotoBackupStore.update(context, account,
          (target: PhotoBackupSettings): void => {
            target.createSubfolder = true;
            target.granularity = 'yearly';
          });
        const fileOk: boolean = await FileBackupStore.update(context, account,
          (target: FileBackupSettings): void => {
            target.includeHidden = true;
          });
        if (!photoOk || !fileOk) {
          allOk = false;
        }
      }
      if (allOk) {
        await store.put(FLAG_KEY, true);
        await store.flush();
      } else {
        hilog.warn(DOMAIN, TAG, 'partial migration, retry on next launch');
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'backup defaults migration failed');
    }
  }
}
