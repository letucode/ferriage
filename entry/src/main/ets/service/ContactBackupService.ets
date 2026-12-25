/**
 * 联系人备份服务。
 * 读取本机联系人生成 vCard 3.0 汇总文件，计算内容指纹后上传到 Nextcloud；
 * 支持手动备份与启动/回前台自动检查（按配置周期节流）。
 */

import {
  abilityAccessCtrl,
  bundleManager,
  common,
  Permissions
} from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { contact } from '@kit.ContactsKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackupTrigger, shouldAutoCheck } from '../common/BackupContract';
import { CloudAccount } from '../model/Models';
import {
  contactBackupFileName,
  contactBackupNumberedFileName,
  ContactBackupResult,
  ContactBackupSettings,
  ContactBackupStatus,
  normalizeContactBackupDestination
} from '../model/ContactBackupSettings';
import { AccountStore } from './AccountStore';
import { BackupNetwork } from './BackupNetwork';
import { BackupTaskKeeper } from './BackupTaskKeeper';
import { BackupRemoteVerifier, RemoteFileState } from './BackupRemoteVerifier';
import { CloudService, BackupProbeState, BackupChecksumProbe } from './CloudService';
import { ContactBackupStore } from './ContactBackupStore';
import { ErrorMapper } from '../common/ErrorMapper';
import { BackupFailureClassifier, BackupFailureKind } from './BackupFailureClassifier';
import { BackupVerificationCapability, VerifyCapabilityState } from './BackupVerificationCapability';
import { BackupVerifyError, BackupVerifyLevel } from '../common/BackupVerify';
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
import { BackupLabelStore } from './BackupLabelStore';
import { UploadControl, UploadCanceledError } from './UploadControl';

const DOMAIN: number = 0x0000;
const TAG: string = 'ContactBackup';
/** 联系人读取权限 */
const CONTACTS_PERMISSION: Permissions = 'ohos.permission.READ_CONTACTS';

/** AppStorage 键 */
export class ContactBackupKeys {
  static readonly RUNNING: string = 'contactBackupRunning';
  static readonly STATUS: string = 'contactBackupStatus';
  static readonly LABEL: string = 'contactBackupLabel';
  static readonly COUNT: string = 'contactBackupCount';
  static readonly ERROR: string = 'contactBackupError';
  static readonly ACCOUNT: string = 'contactBackupAccount';
  static readonly ACCOUNT_NAME: string = 'contactBackupAccountName';
  static readonly STOPPING: string = 'contactBackupStopping';
}

/** 联系人 vCard 载荷 */
class ContactVCardPayload {
  contactsCount: number = 0;
  bytes: ArrayBuffer = new ArrayBuffer(0);
  fingerprint: string = '';
  sha1: string = '';
}

/** 联系人重新校验结果 */
export class ContactReverifyResult {
  ok: boolean = false;
  verifyLevel: number = 0;
  error: string = '';
}

/** 联系人备份服务 */
export class ContactBackupService {
  private static running: boolean = false;
  private static cancelled: boolean = false;
  private static runningAccountKey: string = '';
  private static uploadControl: UploadControl | null = null;
  private static idlePromise: Promise<void> | null = null;
  private static idleResolve: (() => void) | null = null;

  /** 是否正在备份 */
  static isRunning(): boolean {
    return ContactBackupService.running;
  }

  /** 当前备份账号 id */
  static runningAccount(): string {
    return ContactBackupService.runningAccountKey;
  }

  /** 等待本次运行结束；未运行时立即完成 */
  static whenIdle(): Promise<void> {
    if (!ContactBackupService.running) {
      return Promise.resolve();
    }
    const pending: Promise<void> | null = ContactBackupService.idlePromise;
    return pending !== null ? pending : Promise.resolve();
  }

  /** 用户停止当前备份：立即中止在途上传 */
  static cancel(): void {
    if (!ContactBackupService.running) {
      ContactBackupService.cancelled = false;
      return;
    }
    ContactBackupService.cancelled = true;
    const control: UploadControl | null = ContactBackupService.uploadControl;
    if (control !== null) {
      control.cancel();
    }
    AppStorage.setOrCreate<boolean>(ContactBackupKeys.STOPPING, true);
    BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_stopping').id);
    BackupNetwork.wake();
  }

  /** 是否具备联系人读取权限（不触发弹窗） */
  static hasContactsPermission(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const status = abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        info.appInfo.accessTokenId, CONTACTS_PERMISSION);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  /** 请求联系人读取权限 */
  static async requestContactsPermission(context: common.Context): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context, [CONTACTS_PERMISSION]);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (error) {
      return false;
    }
  }

  /** 应用启动/回前台时按配置自动检查 */
  static async resumeIfEnabled(context: common.UIAbilityContext): Promise<void> {
    try {
      if (ContactBackupService.running || !ContactBackupService.hasContactsPermission()) {
        return;
      }
      await AccountStore.whenIdle();
      // 防御：确保账号 id 迁移完成后再启动，避免用新 id 读旧键导致全量重传
      await AccountStore.resumePendingMigration(context);
      const snapshot = await AccountStore.loadAll(context);
      const account: CloudAccount | null =
        AccountStore.findById(snapshot.accounts, snapshot.currentId);
      if (account === null || !account.loggedIn || account.needsReauth) {
        return;
      }
      const settings: ContactBackupSettings = await ContactBackupStore.load(context, account);
      if (!settings.enabled) {
        return;
      }
      if (!shouldAutoCheck(settings.lastCheckedAt, Date.now(), settings.autoIntervalMinutes)) {
        return;
      }
      await ContactBackupService.start(context, account, BackupTrigger.AUTO, false);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'resume failed: %{public}s',
        error instanceof Error ? error.message : 'unknown');
    }
  }

  /** 重置内容指纹，下次备份重新上传 vCard */
  static async resetFingerprint(context: common.Context, account: CloudAccount): Promise<void> {
    await ContactBackupStore.update(context, account, (target: ContactBackupSettings): void => {
      target.lastFingerprint = '';
    });
  }

  /** 执行联系人备份；MANUAL 时请求权限并跳过节流，其余规则与 AUTO 相同 */
  static async start(context: common.UIAbilityContext, account: CloudAccount,
    trigger: string, forceReupload: boolean): Promise<ContactBackupResult> {
    const result: ContactBackupResult = new ContactBackupResult();
    let networkRetained: boolean = false;
    let taskRetained: boolean = false;
    let noContacts: boolean = false;
    let failureKind: BackupFailureKind = BackupFailureKind.Unknown;
    let uploadVerifyLevel: BackupVerifyLevel = BackupVerifyLevel.None;
    let retryRequired: BackupVerifyLevel = BackupVerifyLevel.None;
    let requireChecksum: boolean = false;
    let failureRemotePath: string = '';
    let attemptedFingerprint: string = '';
    let attemptedSize: number = 0;
    let attemptedSha1: string = '';
    const accountKey: string = AccountStore.accountId(account);
    if (ContactBackupService.running) {
      result.error = ContactBackupService.runningAccountKey === accountKey
        ? Strings.text($r('app.string.backup_status_contact_running').id) : Strings.text($r('app.string.backup_status_other_contact').id);
      return result;
    }
      if (!account.loggedIn || account.needsReauth) {
        result.error = Strings.text($r('app.string.backup_account_unavailable').id);
        failureKind = BackupFailureKind.Auth;
        return result;
      }
    ContactBackupService.running = true;
    ContactBackupService.cancelled = false;
    ContactBackupService.runningAccountKey = accountKey;
    ContactBackupService.uploadControl = new UploadControl();
    ContactBackupService.idlePromise = new Promise<void>((resolve: () => void): void => {
      ContactBackupService.idleResolve = resolve;
    });
    AppStorage.setOrCreate<boolean>(ContactBackupKeys.STOPPING, false);
    AppStorage.setOrCreate<string>(ContactBackupKeys.ACCOUNT, accountKey);
    AppStorage.setOrCreate<string>(ContactBackupKeys.ACCOUNT_NAME,
      account.displayName.length > 0 ? account.displayName : account.loginName);
    AppStorage.setOrCreate<boolean>(ContactBackupKeys.RUNNING, true);
    AppStorage.setOrCreate<string>(ContactBackupKeys.STATUS, ContactBackupStatus.SCANNING);
    BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_reading_contacts').id);
    AppStorage.setOrCreate<number>(ContactBackupKeys.COUNT, 0);
    AppStorage.setOrCreate<string>(ContactBackupKeys.ERROR, '');

    try {
      if (trigger === BackupTrigger.MANUAL) {
        if (!await ContactBackupService.requestContactsPermission(context)) {
          result.error = Strings.text($r('app.string.backup_contacts_permission').id);
          failureKind = BackupFailureKind.Permission;
          return result;
        }
      } else if (!ContactBackupService.hasContactsPermission()) {
        result.error = Strings.text($r('app.string.backup_contacts_permission').id);
        failureKind = BackupFailureKind.Permission;
        return result;
      }

      const settings: ContactBackupSettings = await ContactBackupStore.load(context, account);
      // 普通备份/自动备份也遵守上次失败的最低校验等级（原因与 checksum 要求解耦）
      requireChecksum = settings.lastFailureAt > 0 &&
        (settings.lastRequireChecksum ||
          BackupFailureClassifier.requiresChecksum(settings.lastFailureKind));
      retryRequired = requireChecksum
        ? BackupVerifyLevel.Checksum
        : (settings.lastFailureAt > 0 && BackupFailureClassifier.isVerifyKind(settings.lastFailureKind)
          ? BackupFailureClassifier.requiredVerifyLevel(settings.lastFailureKind)
          : BackupVerifyLevel.None);
      if (trigger === BackupTrigger.AUTO &&
        !shouldAutoCheck(settings.lastCheckedAt, Date.now(), settings.autoIntervalMinutes)) {
        return result;
      }
      if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
        result.error = trigger === BackupTrigger.AUTO
          ? Strings.text($r('app.string.backup_status_wifi_retry').id)
          : Strings.text($r('app.string.backup_status_wifi_required').id);
        failureKind = BackupFailureKind.Network;
        return result;
      }
      await BackupTaskKeeper.retain(context);
      taskRetained = true;
      if (settings.wifiOnly) {
        BackupNetwork.retain();
        networkRetained = true;
        if (!await ContactBackupService.waitForWifi(result)) {
          return result;
        }
      }

      let payload: ContactVCardPayload;
      try {
        payload = await ContactBackupService.buildPayload(context);
      } catch (queryError) {
        result.error = ErrorMapper.toUserText(queryError, $r('app.string.backup_read_contacts_failed').id);
        failureKind = BackupFailureClassifier.classify(queryError);
        return result;
      }
      result.contactCount = payload.contactsCount;
      AppStorage.setOrCreate<number>(ContactBackupKeys.COUNT, result.contactCount);
      if (result.contactCount === 0) {
        // 没有联系人不是错误：正常结束并给出中性提示
        noContacts = true;
        BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_no_contacts').id);
        return result;
      }
      attemptedFingerprint = payload.fingerprint;
      attemptedSize = payload.bytes.byteLength;
      attemptedSha1 = payload.sha1;

      BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_generating_vcard').id);
      const bytes: ArrayBuffer = payload.bytes;
      const fingerprint: string = payload.fingerprint;

      const dir: string = normalizeContactBackupDestination(settings.destination);
      // 目录变更后不能再沿用旧文件名判定“未变化”；空串视为旧数据，允许跳过
      const sameDestination: boolean = settings.lastDestination.length === 0 ||
        settings.lastDestination === dir;
      if (!forceReupload && fingerprint === settings.lastFingerprint &&
        settings.lastFileName.length > 0 && sameDestination) {
        const lastPath: string = dir.length > 0
          ? `${dir}/${settings.lastFileName}` : settings.lastFileName;
        const verifier: BackupRemoteVerifier = new BackupRemoteVerifier();
        const state: string = await verifier.check(account, lastPath, bytes.byteLength);
        // 只有明确一致才跳过；UNKNOWN（探测失败）时继续备份，避免云端丢失后永远不再上传
        let sameContent: boolean = state === RemoteFileState.SAME;
        let checksumVerified: boolean = false;
        if (sameContent) {
          // 服务端提供 MD5 时严格比对内容，避免仅大小相同导致的误跳过；无 MD5 时回退到大小判断
          const capability: number =
            BackupVerificationCapability.checksumState(account.serverUrl, lastPath);
          if (capability !== VerifyCapabilityState.NO ||
            retryRequired === BackupVerifyLevel.Checksum) {
            const probe: BackupChecksumProbe =
              await CloudService.probeChecksumReliable(account, lastPath);
            if (probe.state === BackupProbeState.ERROR) {
              // 瞬时错误：不改写负缓存，checksumVerified 保持 false（沿用大小结果的既有保护逻辑）
            } else if (probe.state === BackupProbeState.UNSUPPORTED ||
              probe.checksum.length === 0) {
              BackupVerificationCapability.noteChecksumMiss(account.serverUrl, lastPath);
            } else {
              BackupVerificationCapability.noteChecksumFound(account.serverUrl, probe.checksum, lastPath);
              const upperChecksum: string = probe.checksum.toUpperCase();
              if (upperChecksum.startsWith('MD5:')) {
                checksumVerified = upperChecksum === `MD5:${fingerprint}`.toUpperCase();
                sameContent = checksumVerified;
              } else if (upperChecksum.startsWith('SHA1:')) {
                // 部分服务端只返回 SHA1；用同一份 vCard 字节复核，避免无谓重传
                try {
                  const actual: string = await CloudService.hashBytesHex(bytes, 'SHA1');
                  checksumVerified = upperChecksum === `SHA1:${actual}`.toUpperCase();
                } catch (hashError) {
                  checksumVerified = false;
                }
                sameContent = checksumVerified;
              }
            }
          }
        }
        if (sameContent && retryRequired === BackupVerifyLevel.Checksum && !checksumVerified) {
          // 上次内容不一致未解决：不能仅凭大小跳过
          sameContent = false;
        }
        if (sameContent) {
          result.skipped = true;
          const checkedAt: number = Date.now();
          await ContactBackupStore.update(context, account,
            (target: ContactBackupSettings): void => {
              target.lastCheckedAt = checkedAt;
              target.lastStoppedAt = 0;
              target.lastVerifyLevel = checksumVerified
                ? BackupVerifyLevel.Checksum : BackupVerifyLevel.Size;
              target.lastVerifiedAt = checkedAt;
              target.lastFileSize = attemptedSize;
              target.lastFileSha1 = attemptedSha1;
            });
          BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_contacts_unchanged').id);
          return result;
        }
      }

      if (dir.length > 0) {
        // ensureFolder 内部先检查存在再创建；真实错误（401/403/5xx）会向上抛出
        await CloudService.ensureFolder(account, dir);
      }
      // 内容未变且能证明上次失败尝试的就是同一内容、同目录：复用其远端路径覆盖重传，
      // 避免在“校验和瞬时不可用”窗口内反复新建时间戳文件造成重复。
      let reuseFailurePath: string = '';
      if (settings.lastFailureRemotePath.length > 0 &&
        settings.lastFailureFingerprint.length > 0 &&
        settings.lastFailureFingerprint === fingerprint) {
        const failureSlash: number = settings.lastFailureRemotePath.lastIndexOf('/');
        const failureDir: string = failureSlash > 0
          ? settings.lastFailureRemotePath.substring(0, failureSlash) : '';
        if (failureDir === dir) {
          reuseFailurePath = settings.lastFailureRemotePath;
        }
      }
      let fileName: string = '';
      let remotePath: string = '';
      if (reuseFailurePath.length > 0) {
        const slash: number = reuseFailurePath.lastIndexOf('/');
        fileName = slash >= 0 ? reuseFailurePath.substring(slash + 1) : reuseFailurePath;
        remotePath = reuseFailurePath;
      } else {
        fileName = await ContactBackupService.uniqueFileName(account, dir,
          contactBackupFileName(new Date()));
        remotePath = dir.length > 0 ? `${dir}/${fileName}` : fileName;
      }
      failureRemotePath = remotePath;

      AppStorage.setOrCreate<string>(ContactBackupKeys.STATUS, ContactBackupStatus.UPLOADING);
      AppStorage.setOrCreate<string>(ContactBackupKeys.LABEL, fileName);
      if (ContactBackupService.cancelled) {
        result.cancelled = true;
        return result;
      }
      let verifyRetried: boolean = false;
      while (true) {
        if (ContactBackupService.cancelled) {
          result.cancelled = true;
          return result;
        }
        if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
          if (!await ContactBackupService.waitForWifi(result)) {
            return result;
          }
        }
        try {
          await CloudService.uploadFile(account, remotePath, bytes, '', `MD5:${fingerprint}`,
            ContactBackupService.uploadControl, 1);
          uploadVerifyLevel = await CloudService.verifyUploaded(account, remotePath,
            bytes.byteLength, fingerprint, '', bytes,
            true,
            (): boolean => {
              const control: UploadControl | null = ContactBackupService.uploadControl;
              return control !== null && control.isCanceled();
            },
            retryRequired === BackupVerifyLevel.Checksum);
          break;
        } catch (uploadError) {
          if (uploadError instanceof UploadCanceledError ||
            ContactBackupService.cancelled) {
            result.cancelled = true;
            return result;
          }
          if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
            if (!await ContactBackupService.waitForWifi(result)) {
              return result;
            }
            continue;
          }
          if (!verifyRetried && BackupVerifyError.isMismatch(uploadError)) {
            verifyRetried = true;
            retryRequired = BackupVerifyError.maxLevel(retryRequired,
              BackupVerifyError.mismatchRequiredLevel(uploadError));
            if (retryRequired === BackupVerifyLevel.Checksum) {
              requireChecksum = true;
            }
            continue;
          }
          throw uploadError instanceof Error ? uploadError : new Error('Contact upload failed');
        }
      }

      if (uploadVerifyLevel < retryRequired) {
        throw new BackupVerifyError(BackupVerifyError.issueForLevel(retryRequired),
          'Contact upload remained unverified');
      }

      const cancelledDuringUpload: boolean = ContactBackupService.cancelled;
      if (cancelledDuringUpload) {
        result.cancelled = true;
        return result;
      }
      result.fileName = fileName;
      const completedAt: number = Date.now();
      await ContactBackupStore.update(context, account,
        (target: ContactBackupSettings): void => {
          target.lastBackupAt = completedAt;
          target.lastFileName = fileName;
          target.lastContactCount = result.contactCount;
          target.lastFingerprint = fingerprint;
          target.lastDestination = dir;
          target.lastCheckedAt = completedAt;
          target.lastStoppedAt = 0;
          target.lastVerifyLevel = uploadVerifyLevel;
          target.lastVerifiedAt = completedAt;
          target.lastFileSize = attemptedSize;
          target.lastFileSha1 = attemptedSha1;
        });
      return result;
    } catch (error) {
      if (error instanceof UploadCanceledError) {
        result.cancelled = true;
      } else {
        result.error = ErrorMapper.toUserText(error, $r('app.string.backup_failed_contacts').id);
        failureKind = BackupFailureClassifier.classify(error);
      }
      return result;
    } finally {
      if (networkRetained) {
        BackupNetwork.release();
      }
      if (taskRetained) {
        await BackupTaskKeeper.release(context);
      }
      ContactBackupService.running = false;
      ContactBackupService.runningAccountKey = '';
      ContactBackupService.uploadControl = null;
      AppStorage.setOrCreate<boolean>(ContactBackupKeys.RUNNING, false);
      AppStorage.setOrCreate<boolean>(ContactBackupKeys.STOPPING, false);
      AppStorage.setOrCreate<string>(ContactBackupKeys.STATUS, result.error.length > 0
        ? ContactBackupStatus.ERROR : ContactBackupStatus.IDLE);
      AppStorage.setOrCreate<string>(ContactBackupKeys.ERROR, result.error);
      if (result.error.length > 0) {
        BackupLabelStore.setRaw(ContactBackupKeys.LABEL, result.error);
      } else if (result.cancelled) {
        BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_stopped').id);
      } else if (noContacts) {
        BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_no_contacts').id);
      } else if (result.skipped) {
        BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_contacts_unchanged').id);
      } else {
        BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_completed').id);
      }
      ContactBackupService.cancelled = false;
      try {
        const stoppedAt: number = Date.now();
        await ContactBackupStore.update(context, account,
          (target: ContactBackupSettings): void => {
            // 仅用户取消/中断标记为“上次中断”；错误由 ERROR/LABEL 展示
            target.lastStoppedAt = result.cancelled ? stoppedAt : 0;
            if (result.error.length > 0) {
              // 持久化失败分类与独立 checksum 要求，跨重启展示真实原因
              target.lastFailureKind = failureKind;
              target.lastFailureAt = stoppedAt;
              target.lastFailureText = result.error;
              // 本次上传已成功但无法获得校验和（VerifyUnsupported）时，降级不再强求 checksum，
              // 避免历史 checksum 失败后再无法取到校验和导致永久失败；真实内容不一致仍保持要求。
              const checksumUnavailable: boolean =
                failureKind === BackupFailureKind.VerifyUnsupported;
              target.lastRequireChecksum = checksumUnavailable ? false
                : (requireChecksum || BackupFailureClassifier.requiresChecksum(failureKind));
              if (failureRemotePath.length > 0) {
                target.lastFailureRemotePath = failureRemotePath;
              }
              if (attemptedFingerprint.length > 0) {
                target.lastFailureFingerprint = attemptedFingerprint;
                target.lastFailureSize = attemptedSize;
                target.lastFailureSha1 = attemptedSha1;
              }
            } else if (!result.cancelled && !noContacts) {
              // 仅成功/跳过时清除失败；取消不解决失败，无联系人时也未验证，均保留原记录
              target.lastFailureKind = 0;
              target.lastFailureAt = 0;
              target.lastFailureText = '';
              target.lastRequireChecksum = false;
              target.lastFailureRemotePath = '';
              target.lastFailureFingerprint = '';
              target.lastFailureSize = 0;
              target.lastFailureSha1 = '';
            }
            if (result.cancelled || result.error.length > 0 || noContacts) {
              // 停止/出错/无联系人均推进节流，避免下一次回前台立即重跑
              target.lastCheckedAt = stoppedAt;
            }
          });
      } catch (persistError) {
        hilog.warn(DOMAIN, TAG, 'persist stopped time failed');
      }
      const resolve: (() => void) | null = ContactBackupService.idleResolve;
      ContactBackupService.idleResolve = null;
      ContactBackupService.idlePromise = null;
      if (resolve !== null) {
        resolve();
      }
    }
  }

  /** 重新校验上次成功上传的 vCard（不重新上传） */
  static async reverifyLast(context: common.UIAbilityContext,
    account: CloudAccount): Promise<ContactReverifyResult> {
    const result: ContactReverifyResult = new ContactReverifyResult();
    if (ContactBackupService.running) {
      result.error = Strings.text($r('app.string.backup_status_contact_running').id);
      return result;
    }
    if (!account.loggedIn || account.needsReauth) {
      result.error = Strings.text($r('app.string.backup_account_unavailable').id);
      return result;
    }
    const settings: ContactBackupSettings = await ContactBackupStore.load(context, account);
    if (settings.lastFailureRemotePath.length === 0 &&
      settings.lastFileName.length === 0) {
      result.error = Strings.text($r('app.string.backup_reverify_no_file').id);
      return result;
    }
    const priorKind: number = settings.lastFailureKind;
    const priorRequireChecksum: boolean = settings.lastRequireChecksum ||
      BackupFailureClassifier.requiresChecksum(priorKind);
    const requiredLevel: number = priorRequireChecksum
      ? BackupVerifyLevel.Checksum
      : (BackupFailureClassifier.isVerifyKind(priorKind)
        ? BackupFailureClassifier.requiredVerifyLevel(priorKind) : BackupVerifyLevel.None);
    const forceChecksum: boolean = requiredLevel === BackupVerifyLevel.Checksum;

    // 选择校验目标与期望签名：优先使用上传时持久化的签名，
    // 避免“重新校验”因联系人后续变化而与历史文件内容不符导致误判。
    let remotePath: string = '';
    let expectedMd5: string = '';
    let expectedSize: number = 0;
    let expectedSha1: string = '';
    let useStored: boolean = false;
    let payload: ContactVCardPayload | null = null;
    if (settings.lastFailureRemotePath.length > 0 &&
      settings.lastFailureFingerprint.length > 0 && settings.lastFailureSize > 0) {
      remotePath = settings.lastFailureRemotePath;
      expectedMd5 = settings.lastFailureFingerprint;
      expectedSize = settings.lastFailureSize;
      expectedSha1 = settings.lastFailureSha1;
      useStored = true;
    } else if (settings.lastFileName.length > 0 &&
      settings.lastFingerprint.length > 0 && settings.lastFileSize > 0) {
      const baseDir: string = settings.lastDestination.length > 0
        ? settings.lastDestination : settings.destination;
      const dir: string = normalizeContactBackupDestination(baseDir);
      remotePath = dir.length > 0
        ? `${dir}/${settings.lastFileName}` : settings.lastFileName;
      expectedMd5 = settings.lastFingerprint;
      expectedSize = settings.lastFileSize;
      expectedSha1 = settings.lastFileSha1;
      useStored = true;
    }

    let verifyPath: string = remotePath;
    try {
      if (!useStored) {
        // 历史数据无持久化签名：退化为按当前内容校验；仅对“上次成功文件”做内容漂移保护。
        if (!await ContactBackupService.requestContactsPermission(context)) {
          result.error = Strings.text($r('app.string.backup_contacts_permission').id);
          return result;
        }
        payload = await ContactBackupService.buildPayload(context);
        if (payload.contactsCount === 0) {
          result.error = Strings.text($r('app.string.backup_status_no_contacts').id);
          return result;
        }
        remotePath = settings.lastFailureRemotePath;
        if (remotePath.length === 0) {
          if (settings.lastFingerprint.length > 0 &&
            payload.fingerprint !== settings.lastFingerprint) {
            // 当前联系人已与上次成功文件不同，不能拿不同内容做校验；提示重新备份
            result.error = Strings.text($r('app.string.backup_reverify_content_changed').id);
            return result;
          }
          const baseDir: string = settings.lastDestination.length > 0
            ? settings.lastDestination : settings.destination;
          const dir: string = normalizeContactBackupDestination(baseDir);
          remotePath = dir.length > 0
            ? `${dir}/${settings.lastFileName}` : settings.lastFileName;
        }
        expectedMd5 = payload.fingerprint;
        expectedSize = payload.bytes.byteLength;
        expectedSha1 = payload.sha1;
      }
      verifyPath = remotePath;
      const control: UploadControl = new UploadControl();
      const localBytes: ArrayBuffer | null = payload !== null ? payload.bytes : null;
      const level: number = await CloudService.verifyUploaded(account, remotePath,
        expectedSize, expectedMd5, expectedSha1, localBytes,
        forceChecksum,
        (): boolean => control.isCanceled(),
        forceChecksum);
      const now: number = Date.now();
      if (level < requiredLevel) {
        // 等级不足：不清除失败，保持原有更强原因
        const text: string = Strings.text($r('app.string.backup_reverify_failed').id);
        result.error = text;
        await ContactBackupStore.update(context, account,
          (target: ContactBackupSettings): void => {
            target.lastFailureKind = priorKind !== BackupFailureKind.Unknown
              ? priorKind : BackupFailureKind.VerifySizeUnavailable;
            target.lastFailureAt = now;
            target.lastFailureText = text;
            target.lastRequireChecksum = priorRequireChecksum;
            target.lastFailureRemotePath = remotePath;
            if (payload !== null) {
              target.lastFailureFingerprint = payload.fingerprint;
              target.lastFailureSize = payload.bytes.byteLength;
              target.lastFailureSha1 = payload.sha1;
            }
          });
        return result;
      }
      const slash: number = remotePath.lastIndexOf('/');
      const verifiedName: string = slash >= 0 ? remotePath.substring(slash + 1) : remotePath;
      const verifiedDir: string = slash > 0 ? remotePath.substring(0, slash) : '';
      await ContactBackupStore.update(context, account,
        (target: ContactBackupSettings): void => {
          target.lastVerifyLevel = level;
          target.lastVerifiedAt = now;
          target.lastFailureKind = 0;
          target.lastFailureAt = 0;
          target.lastFailureText = '';
          target.lastRequireChecksum = false;
          target.lastFailureRemotePath = '';
          target.lastFailureFingerprint = '';
          target.lastFailureSize = 0;
          target.lastFailureSha1 = '';
          // 校验通过的远端文件即新的有效基线，避免下次重复上传
          target.lastFileName = verifiedName;
          target.lastDestination = verifiedDir;
          target.lastFingerprint = expectedMd5;
          target.lastFileSize = expectedSize;
          target.lastFileSha1 = expectedSha1;
          if (payload !== null) {
            target.lastContactCount = payload.contactsCount;
            target.lastBackupAt = now;
          }
          target.lastStoppedAt = 0;
          target.lastCheckedAt = now;
        });
      result.ok = true;
      result.verifyLevel = level;
      return result;
    } catch (error) {
      const kind: BackupFailureKind = BackupFailureClassifier.classify(error);
      // 无法获得校验和（VerifyUnsupported）时降级，不再残留过强的 checksum 要求；
      // 真实内容不一致（VerifyChecksumMismatch）仍保留要求。
      const checksumUnavailable: boolean = kind === BackupFailureKind.VerifyUnsupported;
      const nextRequireChecksum: boolean = !checksumUnavailable &&
        (priorRequireChecksum || BackupFailureClassifier.requiresChecksum(kind));
      const text: string = Strings.text($r('app.string.backup_reverify_failed').id);
      const now: number = Date.now();
      result.error = text;
      await ContactBackupStore.update(context, account,
        (target: ContactBackupSettings): void => {
          target.lastFailureKind = kind;
          target.lastFailureAt = now;
          target.lastFailureText = text;
          target.lastRequireChecksum = nextRequireChecksum;
          if (verifyPath.length > 0) {
            target.lastFailureRemotePath = verifyPath;
          }
          if (payload !== null) {
            target.lastFailureFingerprint = payload.fingerprint;
            target.lastFailureSize = payload.bytes.byteLength;
            target.lastFailureSha1 = payload.sha1;
          }
        });
      return result;
    }
  }

  /** 读取联系人并生成 vCard 载荷 */
  private static async buildPayload(context: common.Context): Promise<ContactVCardPayload> {
    const payload: ContactVCardPayload = new ContactVCardPayload();
    const contacts: contact.Contact[] = await ContactBackupService.queryContacts(context);
    payload.contactsCount = contacts.length;
    if (contacts.length === 0) {
      return payload;
    }
    const vcard: string = ContactBackupService.buildVCard(contacts);
    const encoded: Uint8Array = new util.TextEncoder().encodeInto(vcard);
    const bytes: ArrayBuffer = new ArrayBuffer(encoded.length);
    new Uint8Array(bytes).set(encoded);
    payload.bytes = bytes;
    payload.fingerprint = await CloudService.md5Hex(bytes);
    payload.sha1 = await CloudService.hashBytesHex(bytes, 'SHA1');
    return payload;
  }

  /** 查询全部联系人；vCard 生成阶段只写入所需字段 */
  private static queryContacts(context: common.Context): Promise<contact.Contact[]> {
    return new Promise<contact.Contact[]>((resolve: (value: contact.Contact[]) => void,
      reject: (reason: Error) => void): void => {
      hilog.info(DOMAIN, TAG, 'queryContacts begin api=%{public}s', typeof contact.queryContacts);
      try {
        hilog.info(DOMAIN, TAG, 'queryContacts invoked (all attributes)');
        contact.queryContacts(context, (error: BusinessError, data: contact.Contact[]) => {
          if (error) {
            hilog.error(DOMAIN, TAG, 'queryContacts failed code=%{public}d message=%{public}s',
              error.code, error.message);
            reject(new Error(error.message));
            return;
          }
          const list: contact.Contact[] = data ?? [];
          hilog.info(DOMAIN, TAG, 'queryContacts ok count=%{public}d', list.length);
          list.sort((a: contact.Contact, b: contact.Contact): number =>
            Formatters.compareRaw(a.key ?? '', b.key ?? ''));
          hilog.info(DOMAIN, TAG, 'queryContacts sorted count=%{public}d', list.length);
          resolve(list);
        });
      } catch (invokeError) {
        const message: string = invokeError instanceof Error
          ? invokeError.message : 'unknown';
        hilog.error(DOMAIN, TAG, 'queryContacts invoke failed: %{public}s', message);
        reject(new Error(message));
      }
    });
  }

  /** 生成时间戳文件名，避免覆盖已有文件 */
  private static async uniqueFileName(account: CloudAccount, dir: string,
    baseName: string): Promise<string> {
    let name: string = baseName;
    let counter: number = 1;
    while (await CloudService.exists(account, dir.length > 0 ? `${dir}/${name}` : name)) {
      name = contactBackupNumberedFileName(baseName, counter);
      counter = counter + 1;
      if (counter > 1000) {
        // 不再返回可能已存在的名字，避免覆盖远端文件
        throw new Error('Cannot generate a unique contact backup filename');
      }
    }
    return name;
  }

  /** 生成 vCard 3.0 汇总文本（按 75 octets 折行） */
  private static buildVCard(contacts: contact.Contact[]): string {
    const lines: string[] = [];
    for (let index = 0; index < contacts.length; index++) {
      ContactBackupService.appendVCard(lines, contacts[index]);
    }
    const folded: string[] = [];
    for (let index = 0; index < lines.length; index++) {
      const chunks: string[] = ContactBackupService.foldLine(lines[index]);
      for (let chunkIndex = 0; chunkIndex < chunks.length; chunkIndex++) {
        folded.push(chunks[chunkIndex]);
      }
    }
    return folded.join('\r\n') + '\r\n';
  }

  /** 按 UTF-8 75 octets 折行，续行以空格开头（不拆分多字节字符） */
  private static foldLine(line: string): string[] {
    const encoder = new util.TextEncoder();
    const chunks: string[] = [];
    let current: string = '';
    let currentBytes: number = 0;
    let limit: number = 75;
    for (let index = 0; index < line.length;) {
      const code: number | undefined = line.codePointAt(index);
      const width: number = code !== undefined && code > 0xFFFF ? 2 : 1;
      const ch: string = line.substring(index, index + width);
      const bytes: number = encoder.encodeInto(ch).length;
      if (currentBytes + bytes > limit) {
        chunks.push(current);
        current = ' ';
        currentBytes = 1;
        limit = 74;
      }
      current = current + ch;
      currentBytes = currentBytes + bytes;
      index = index + width;
    }
    chunks.push(current);
    return chunks;
  }

  /** 追加单个联系人 */
  private static appendVCard(lines: string[], item: contact.Contact): void {
    lines.push('BEGIN:VCARD');
    lines.push('VERSION:3.0');
    lines.push('PRODID:-//Ferriage//Contacts Backup//CN');

    const fullName: string = ContactBackupService.fullNameOf(item);
    lines.push(`FN:${ContactBackupService.escape(fullName)}`);

    const family: string = item.name?.familyName ?? '';
    const given: string = item.name?.givenName ?? '';
    const middle: string = item.name?.middleName ?? '';
    const prefix: string = item.name?.namePrefix ?? '';
    const suffix: string = item.name?.nameSuffix ?? '';
    // 部分联系人只有 fullName（无结构化分量）；N 为空会导致部分导入端丢失姓名，回退到 fullName
    const hasStructuredName: boolean = family.length > 0 || given.length > 0 ||
      middle.length > 0 || prefix.length > 0 || suffix.length > 0;
    const nFamily: string = hasStructuredName ? family : fullName;
    lines.push(`N:${ContactBackupService.escape(nFamily)};${ContactBackupService.escape(given)};` +
      `${ContactBackupService.escape(middle)};${ContactBackupService.escape(prefix)};` +
      `${ContactBackupService.escape(suffix)}`);

    if (item.nickName !== undefined && item.nickName.nickName !== undefined &&
      item.nickName.nickName.length > 0) {
      lines.push(`NICKNAME:${ContactBackupService.escape(item.nickName.nickName)}`);
    }

    if (item.phoneNumbers !== undefined) {
      for (let index = 0; index < item.phoneNumbers.length; index++) {
        const phone: contact.PhoneNumber = item.phoneNumbers[index];
        if (phone.phoneNumber.length === 0) {
          continue;
        }
        lines.push(`TEL;TYPE=${ContactBackupService.phoneType(phone.labelId)}:` +
          `${ContactBackupService.escape(phone.phoneNumber)}`);
      }
    }

    if (item.emails !== undefined) {
      for (let index = 0; index < item.emails.length; index++) {
        const email: contact.Email = item.emails[index];
        if (email.email.length === 0) {
          continue;
        }
        lines.push(`EMAIL;TYPE=${ContactBackupService.emailType(email.labelId)}:` +
          `${ContactBackupService.escape(email.email)}`);
      }
    }

    if (item.postalAddresses !== undefined) {
      for (let index = 0; index < item.postalAddresses.length; index++) {
        const address: contact.PostalAddress = item.postalAddresses[index];
        const components: string[] = [
          address.pobox ?? '',
          address.neighborhood ?? '',
          address.street ?? address.postalAddress ?? '',
          address.city ?? '',
          address.region ?? '',
          address.postcode ?? '',
          address.country ?? ''
        ];
        const parts: string[] = [];
        for (let partIndex = 0; partIndex < components.length; partIndex++) {
          parts.push(ContactBackupService.escape(components[partIndex]));
        }
        lines.push(`ADR;TYPE=${ContactBackupService.addressType(address.labelId)}:` +
          parts.join(';'));
      }
    }

    if (item.organization !== undefined) {
      if (item.organization.name.length > 0) {
        lines.push(`ORG:${ContactBackupService.escape(item.organization.name)}`);
      }
      const title: string = item.organization.title ?? '';
      if (title.length > 0) {
        lines.push(`TITLE:${ContactBackupService.escape(title)}`);
      }
    }

    if (item.note !== undefined && item.note.noteContent.length > 0) {
      lines.push(`NOTE:${ContactBackupService.escape(item.note.noteContent)}`);
    }

    if (item.websites !== undefined) {
      for (let index = 0; index < item.websites.length; index++) {
        const website: contact.Website = item.websites[index];
        if (website.website.length > 0) {
          lines.push(`URL:${ContactBackupService.escape(website.website)}`);
        }
      }
    }

    if (item.events !== undefined) {
      for (let index = 0; index < item.events.length; index++) {
        const event: contact.Event = item.events[index];
        if (event.labelId === contact.Event.EVENT_BIRTHDAY && event.eventDate.length > 0) {
          lines.push(`BDAY:${ContactBackupService.escape(event.eventDate)}`);
          break;
        }
      }
    }

    lines.push('END:VCARD');
  }

  /** 计算联系人显示名 */
  private static fullNameOf(item: contact.Contact): string {
    let name: string = item.name?.fullName ?? '';
    name = name.trim();
    if (name.length > 0) {
      return name;
    }
    const given: string = item.name?.givenName ?? '';
    const family: string = item.name?.familyName ?? '';
    name = `${given}${family}`.trim();
    if (name.length > 0) {
      return name;
    }
    if (item.phoneNumbers !== undefined && item.phoneNumbers.length > 0) {
      return item.phoneNumbers[0].phoneNumber;
    }
    return 'Unnamed contact';
  }

  /** 电话类型映射 */
  private static phoneType(labelId?: number): string {
    if (labelId === 2 || labelId === 17) {
      return 'CELL';
    }
    if (labelId === 1) {
      return 'HOME';
    }
    if (labelId === 3 || labelId === 10) {
      return 'WORK';
    }
    if (labelId === 4 || labelId === 5 || labelId === 13) {
      return 'FAX';
    }
    if (labelId === 6 || labelId === 18) {
      return 'PAGER';
    }
    return 'VOICE';
  }

  /** 邮箱类型映射 */
  private static emailType(labelId?: number): string {
    if (labelId === 1) {
      return 'HOME';
    }
    if (labelId === 2 || labelId === 17) {
      return 'WORK';
    }
    return 'INTERNET';
  }

  /** 地址类型映射 */
  private static addressType(labelId?: number): string {
    if (labelId === 1) {
      return 'HOME';
    }
    if (labelId === 2) {
      return 'WORK';
    }
    return 'OTHER';
  }

  /** 等待默认网络切回 Wi-Fi；取消时返回 false */
  private static async waitForWifi(result: ContactBackupResult): Promise<boolean> {
    const restored: boolean = await BackupNetwork.waitForWifi(
      (): boolean => ContactBackupService.cancelled,
      (): void => {
        BackupLabelStore.setText(ContactBackupKeys.LABEL, $r('app.string.backup_status_paused_wifi').id);
      });
    if (!restored) {
      result.cancelled = true;
    }
    return restored;
  }

  /** vCard 文本转义 */
  private static escape(value: string): string {
    let result: string = value;
    result = result.split('\\').join('\\\\');
    result = result.split(';').join('\\;');
    result = result.split(',').join('\\,');
    result = result.split('\r\n').join('\\n');
    result = result.split('\n').join('\\n');
    result = result.split('\r').join('\\n');
    return result;
  }
}
