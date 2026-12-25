/**
 * 应用数据备份/恢复扩展 Ability。
 * 目前仅记录日志占位，后续可在此接入账号与偏好数据的备份逻辑。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackupExtensionAbility, BundleVersion } from '@kit.CoreFileKit';

/** 日志域 */
const DOMAIN = 0x0000;

/** 备份扩展 Ability */
export default class EntryBackupAbility extends BackupExtensionAbility {
  /** 备份触发（占位实现） */
  async onBackup() {
    hilog.info(DOMAIN, 'testTag', 'onBackup ok');
    await Promise.resolve();
  }

  /** 恢复触发（占位实现） */
  async onRestore(bundleVersion: BundleVersion) {
    hilog.info(DOMAIN, 'testTag', 'onRestore ok %{public}s', JSON.stringify(bundleVersion));
    await Promise.resolve();
  }
}
