/**
 * 媒体库备份服务。
 * 扫描本机照片/视频，按本地媒体 URI 去重后上传到当前 Nextcloud 账号；
 * 备份期间申请 DATA_TRANSFER 长时任务，支持进度、取消与前台自动续跑。
 */

import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { dataSharePredicates } from '@kit.ArkData';
import { CloudAccount } from '../model/Models';
import {
  PhotoBackupGranularity,
  photoBackupNumberedName,
  PhotoBackupResult,
  PhotoBackupSettings,
  PhotoBackupStatus,
  photoBackupSubfolder,
  sanitizePhotoBackupFileName
} from '../model/PhotoBackupSettings';
import { BackupTrigger, numberedConflictName, shouldAutoCheck } from '../common/BackupContract';
import { AccountStore } from './AccountStore';
import { BackupNetwork } from './BackupNetwork';
import { BackupTaskKeeper } from './BackupTaskKeeper';
import { BackupRemoteVerifier, RemoteFileState } from './BackupRemoteVerifier';
import { CloudService, FileHashPair } from './CloudService';
import { TransferStore } from './TransferStore';
import {
  PhotoBackupFailure,
  PhotoBackupRepository,
  PhotoBackupUploadRecord
} from './PhotoBackupRepository';
import { BackupFailureClassifier, BackupFailureKind } from './BackupFailureClassifier';
import {
  BackupUploadOutcome,
  BackupVerifyError,
  BackupVerifyIssue,
  BackupVerifyLevel
} from '../common/BackupVerify';
import { PhotoBackupStore } from './PhotoBackupStore';
import { ErrorMapper } from '../common/ErrorMapper';
import { FileBytesReader, LocalFileSnapshot } from '../common/FileBytesReader';
import { Strings } from '../common/Strings';
import { BackupLabelStore } from './BackupLabelStore';
import { UploadControl, UploadCanceledError } from './UploadControl';

const DOMAIN: number = 0x0000;
const TAG: string = 'PhotoBackup';

/** 超过该大小使用分块上传（与文件页保持一致） */
const CHUNK_THRESHOLD: number = 5 * 1024 * 1024;
/** 直传路径允许读入内存的上限，超出则拒绝以避免扫描后文件变大导致 OOM */
const MAX_IN_MEMORY_BYTES: number = CHUNK_THRESHOLD + 1;
/** 单批读取的媒体数量 */
const SCAN_BATCH: number = 200;
/** 媒体库读取权限 */
const PHOTO_PERMISSION: Permissions = 'ohos.permission.READ_IMAGEVIDEO';

/** 单个媒体的远端路径决策 */
class PhotoRemoteDecision {
  path: string = '';
  skip: boolean = false;
}

/** AppStorage 键 */
export class PhotoBackupKeys {
  static readonly RUNNING: string = 'photoBackupRunning';
  static readonly STATUS: string = 'photoBackupStatus';
  static readonly DONE: string = 'photoBackupDone';
  static readonly TOTAL: string = 'photoBackupTotal';
  static readonly SUCCESS: string = 'photoBackupSuccess';
  static readonly SKIPPED: string = 'photoBackupSkipped';
  static readonly FAILED: string = 'photoBackupFailed';
  static readonly LABEL: string = 'photoBackupLabel';
  static readonly ERROR: string = 'photoBackupError';
  static readonly ACCOUNT: string = 'photoBackupAccount';
  static readonly ACCOUNT_NAME: string = 'photoBackupAccountName';
  static readonly STOPPING: string = 'photoBackupStopping';
}

/** 媒体库备份服务 */
export class PhotoBackupService {
  private static running: boolean = false;
  private static cancelled: boolean = false;
  private static runningAccountKey: string = '';
  private static runContext: common.UIAbilityContext | null = null;
  private static uploadControl: UploadControl | null = null;
  private static idlePromise: Promise<void> | null = null;
  private static idleResolve: (() => void) | null = null;

  /** 是否正在备份 */
  static isRunning(): boolean {
    return PhotoBackupService.running;
  }

  /** 当前备份账号 id */
  static runningAccount(): string {
    return PhotoBackupService.runningAccountKey;
  }

  /** 等待本次运行结束；未运行时立即完成 */
  static whenIdle(): Promise<void> {
    if (!PhotoBackupService.running) {
      return Promise.resolve();
    }
    const pending: Promise<void> | null = PhotoBackupService.idlePromise;
    return pending !== null ? pending : Promise.resolve();
  }

  /** 是否具备媒体库读取权限（不触发弹窗） */
  static hasPhotoPermission(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const status = abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        info.appInfo.accessTokenId, PHOTO_PERMISSION);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  /** 请求媒体库读取权限 */
  static async requestPhotoPermission(context: common.Context): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context, [PHOTO_PERMISSION]);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (error) {
      return false;
    }
  }

  /** 用户取消当前备份：立即中止在途上传，服务在本次循环退出后收敛 */
  static cancel(): void {
    if (!PhotoBackupService.running) {
      PhotoBackupService.cancelled = false;
      return;
    }
    PhotoBackupService.cancelled = true;
    const control: UploadControl | null = PhotoBackupService.uploadControl;
    if (control !== null) {
      control.cancel();
    }
    AppStorage.setOrCreate<boolean>(PhotoBackupKeys.STOPPING, true);
    BackupLabelStore.setText(PhotoBackupKeys.LABEL, $r('app.string.backup_stopping').id);
    BackupNetwork.wake();
  }

  /** 应用启动/回前台时按配置自动续跑 */
  static async resumeIfEnabled(context: common.UIAbilityContext): Promise<void> {
    try {
      if (PhotoBackupService.running || !PhotoBackupService.hasPhotoPermission()) {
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
      const settings: PhotoBackupSettings = await PhotoBackupStore.load(context, account);
      if (!settings.enabled) {
        return;
      }
      const interrupted: boolean = settings.lastRunResumable;
      if (!interrupted && !shouldAutoCheck(settings.lastCheckedAt, Date.now(),
        settings.autoIntervalMinutes)) {
        return;
      }
      await PhotoBackupService.start(context, account, BackupTrigger.AUTO, false);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'resume failed: %{public}s',
        error instanceof Error ? error.message : 'unknown');
    }
  }

  /** 清除账号上传历史 */
  static async clearHistory(context: common.Context, account: CloudAccount): Promise<void> {
    const accountKey: string = AccountStore.accountId(account);
    await PhotoBackupRepository.open(context);
    await PhotoBackupRepository.clearAccount(accountKey);
    // 同时清理“上次中断/上次完成”展示字段，避免清除后仍显示旧进度与旧时间
    try {
      await PhotoBackupStore.update(context, account, (target: PhotoBackupSettings): void => {
        target.lastRunDone = 0;
        target.lastRunTotal = 0;
        target.lastRunStoppedAt = 0;
        target.lastRunResumable = false;
        target.lastCompletedAt = 0;
        target.lastCheckedAt = 0;
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'reset run progress failed');
    }
    // 清理该账号的分块上传会话与下载断点，避免清历史后仍残留未完成会话
    try {
      await TransferStore.clearAccount(context, accountKey);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'clear transfer sessions failed');
    }
  }

  /** 开始备份 */
  static async start(context: common.UIAbilityContext, account: CloudAccount,
    trigger: string, forceReupload: boolean,
    retryFailedOnly: boolean = false, onlyUri: string = ''): Promise<PhotoBackupResult> {
    const result: PhotoBackupResult = new PhotoBackupResult();
    let networkRetained: boolean = false;
    let taskRetained: boolean = false;
    let runStarted: boolean = false;
    const accountKey: string = AccountStore.accountId(account);
    if (PhotoBackupService.running) {
      result.error = PhotoBackupService.runningAccountKey === accountKey
        ? Strings.text($r('app.string.backup_status_photo_running').id) : Strings.text($r('app.string.backup_status_other_photo').id);
      return result;
    }
    if (!account.loggedIn || account.needsReauth) {
      result.error = Strings.text($r('app.string.backup_account_unavailable').id);
      return result;
    }
    // 在置运行态之前完成 AUTO 节流判断，避免被节流的检查闪现“运行中/扫描中”；
    // 上次进程被杀遗留的 lastRunResumable=true 时立即续跑，不受节流限制
    const settings: PhotoBackupSettings = await PhotoBackupStore.load(context, account);
    if (trigger === BackupTrigger.AUTO && !settings.lastRunResumable &&
      !shouldAutoCheck(settings.lastCheckedAt, Date.now(), settings.autoIntervalMinutes)) {
      return result;
    }
    // 上面的 load 含 await，重新检查运行标志，避免并发 start 同时进入
    if (PhotoBackupService.running) {
      result.error = PhotoBackupService.runningAccountKey === accountKey
        ? Strings.text($r('app.string.backup_status_photo_running').id) : Strings.text($r('app.string.backup_status_other_photo').id);
      return result;
    }
    // 照片与视频可同时关闭：都不选时不备份，仅返回提示，不置运行态避免状态抖动
    if (!settings.uploadImages && !settings.uploadVideos) {
      result.empty = true;
      result.error = Strings.text($r('app.string.backup_content_none_hint').id);
      return result;
    }
    PhotoBackupService.running = true;
    PhotoBackupService.cancelled = false;
    PhotoBackupService.runningAccountKey = accountKey;
    PhotoBackupService.runContext = context;
    PhotoBackupService.uploadControl = new UploadControl();
    PhotoBackupService.idlePromise = new Promise<void>((resolve: () => void): void => {
      PhotoBackupService.idleResolve = resolve;
    });
    AppStorage.setOrCreate<boolean>(PhotoBackupKeys.STOPPING, false);
    AppStorage.setOrCreate<string>(PhotoBackupKeys.ACCOUNT, accountKey);
    AppStorage.setOrCreate<string>(PhotoBackupKeys.ACCOUNT_NAME,
      account.displayName.length > 0 ? account.displayName : account.loginName);
    AppStorage.setOrCreate<boolean>(PhotoBackupKeys.RUNNING, true);
    AppStorage.setOrCreate<string>(PhotoBackupKeys.ERROR, '');
    AppStorage.setOrCreate<string>(PhotoBackupKeys.STATUS, PhotoBackupStatus.SCANNING);
    BackupLabelStore.setText(PhotoBackupKeys.LABEL, $r('app.string.backup_status_scanning_media').id);
    AppStorage.setOrCreate<number>(PhotoBackupKeys.DONE, 0);
    AppStorage.setOrCreate<number>(PhotoBackupKeys.TOTAL, 0);
    AppStorage.setOrCreate<number>(PhotoBackupKeys.SUCCESS, 0);
    AppStorage.setOrCreate<number>(PhotoBackupKeys.SKIPPED, 0);
    AppStorage.setOrCreate<number>(PhotoBackupKeys.FAILED, 0);

    try {
      if (!await PhotoBackupService.requestPhotoPermission(context)) {
        result.error = Strings.text($r('app.string.backup_photos_permission').id);
        return result;
      }
      if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
        result.error = trigger === BackupTrigger.AUTO
          ? Strings.text($r('app.string.backup_status_wifi_retry').id)
          : Strings.text($r('app.string.backup_status_wifi_required').id);
        return result;
      }

      await PhotoBackupRepository.open(context);
      await BackupTaskKeeper.retain(context);
      taskRetained = true;
      // 标记本轮已真正开始；进程被杀时该标志保留，回前台立即续跑
      runStarted = await PhotoBackupService.markRunStarted(context, account, settings.enabled);
      if (settings.wifiOnly) {
        BackupNetwork.retain();
        networkRetained = true;
        if (!await PhotoBackupService.waitForWifi(result)) {
          return result;
        }
      }
      await PhotoBackupService.runBackup(context, account, settings, result, forceReupload,
        retryFailedOnly, onlyUri);
      if (result.error.length === 0 && !result.cancelled) {
        const completedAt: number = Date.now();
        await PhotoBackupStore.update(context, account, (target: PhotoBackupSettings): void => {
          target.lastCompletedAt = completedAt;
          // 失败项交由页面“重试失败项”处理，自动检查始终按节流推进
          target.lastCheckedAt = completedAt;
          target.lastRunStoppedAt = 0;
          target.lastRunResumable = false;
        });
      }
      return result;
    } catch (error) {
      if (error instanceof UploadCanceledError) {
        result.cancelled = true;
      } else {
        result.error = ErrorMapper.toUserText(error, $r('app.string.backup_failed_photos').id);
      }
      return result;
    } finally {
      await PhotoBackupService.persistRunProgress(context, account, result, runStarted);
      if (networkRetained) {
        BackupNetwork.release();
      }
      if (taskRetained) {
        await BackupTaskKeeper.release(context);
      }
      PhotoBackupService.running = false;
      PhotoBackupService.runContext = null;
      PhotoBackupService.runningAccountKey = '';
      PhotoBackupService.uploadControl = null;
      PhotoBackupService.cancelled = false;
      AppStorage.setOrCreate<boolean>(PhotoBackupKeys.RUNNING, false);
      AppStorage.setOrCreate<boolean>(PhotoBackupKeys.STOPPING, false);
      AppStorage.setOrCreate<string>(PhotoBackupKeys.STATUS, result.error.length > 0
        ? PhotoBackupStatus.ERROR
        : (result.cancelled ? PhotoBackupStatus.CANCELLED : PhotoBackupStatus.IDLE));
      AppStorage.setOrCreate<string>(PhotoBackupKeys.ERROR, result.error);
      if (result.error.length > 0) {
        BackupLabelStore.setRaw(PhotoBackupKeys.LABEL, result.error);
      } else if (result.cancelled) {
        BackupLabelStore.setText(PhotoBackupKeys.LABEL, $r('app.string.backup_status_stopped').id);
      } else if (runStarted && !result.empty) {
        BackupLabelStore.setText(PhotoBackupKeys.LABEL, $r('app.string.backup_status_completed').id);
      } else if (!runStarted) {
        BackupLabelStore.setRaw(PhotoBackupKeys.LABEL, '');
      }
      const resolve: (() => void) | null = PhotoBackupService.idleResolve;
      PhotoBackupService.idleResolve = null;
      PhotoBackupService.idlePromise = null;
      if (resolve !== null) {
        resolve();
      }
    }
  }

  /**
   * 标记本轮已真正开始；仅自动备份开启时才写“可续跑”标志，
   * 避免手动运行被系统杀掉后残留 resumable。进程被杀时该标志保留，用于下次回前台立即续跑。
   */
  private static async markRunStarted(context: common.Context,
    account: CloudAccount, enabled: boolean): Promise<boolean> {
    if (!enabled) {
      return true;
    }
    try {
      return await PhotoBackupStore.update(context, account, (target: PhotoBackupSettings): void => {
        target.lastRunResumable = true;
      });
    } catch (error) {
      return false;
    }
  }

  /** 记录本次中断进度，供下次进入备份页展示 */
  private static async persistRunProgress(context: common.UIAbilityContext,
    account: CloudAccount, result: PhotoBackupResult, runStarted: boolean): Promise<void> {
    if (!runStarted) {
      return;
    }
    const total: number = AppStorage.get<number>(PhotoBackupKeys.TOTAL) ?? 0;
    const done: number = result.done + result.skipped + result.failed;
    const pending: boolean = total > 0 && done < total;
    const now: number = Date.now();
    const stoppedAt: number = (result.cancelled || (result.error.length > 0 && pending)) ? now : 0;
    try {
      await PhotoBackupStore.update(context, account, (target: PhotoBackupSettings): void => {
        target.lastRunDone = done;
        target.lastRunTotal = total;
        target.lastRunStoppedAt = stoppedAt;
        // 本轮已结束统一清除续跑标志；仅进程被杀（finally 未执行）才保留为 true
        target.lastRunResumable = false;
        if (result.cancelled || result.error.length > 0) {
          // 用户停止或出错后推进节流，避免下一次回前台立即重跑
          target.lastCheckedAt = now;
        }
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'persist run progress failed');
    }
  }

  /** 媒体有效日期：拍摄时间优先，缺失时回退修改时间（毫秒） */
  private static mediaDateMs(asset: photoAccessHelper.PhotoAsset): number {
    const takenMsValue: number = PhotoBackupService.numberValue(
      asset.get(photoAccessHelper.PhotoKeys.DATE_TAKEN_MS));
    const takenSec: number = PhotoBackupService.numberValue(
      asset.get(photoAccessHelper.PhotoKeys.DATE_TAKEN));
    const takenMs: number = takenMsValue > 0 ? takenMsValue : (takenSec > 0 ? takenSec * 1000 : 0);
    if (takenMs > 0) {
      return takenMs;
    }
    const modifiedMsValue: number = PhotoBackupService.numberValue(
      asset.get(photoAccessHelper.PhotoKeys.DATE_MODIFIED_MS));
    const modifiedSec: number = PhotoBackupService.numberValue(
      asset.get(photoAccessHelper.PhotoKeys.DATE_MODIFIED));
    return modifiedMsValue > 0 ? modifiedMsValue : modifiedSec * 1000;
  }

  /** 统计有效日期不早于 sinceMs 的媒体数量 */
  private static async countInRange(
    fetchResult: photoAccessHelper.FetchResult<photoAccessHelper.PhotoAsset>,
    sinceMs: number): Promise<number> {
    let total: number = 0;
    const all: number = fetchResult.getCount();
    for (let start = 0; start < all; start += SCAN_BATCH) {
      if (PhotoBackupService.cancelled) {
        break;
      }
      const count: number = Math.min(SCAN_BATCH, all - start);
      const batch: photoAccessHelper.PhotoAsset[] =
        await fetchResult.getRangeObjects(start, count);
      for (let index = 0; index < batch.length; index++) {
        if (PhotoBackupService.mediaDateMs(batch[index]) >= sinceMs) {
          total = total + 1;
        }
      }
    }
    return total;
  }

  /** 扫描并逐项上传 */
  private static async runBackup(context: common.UIAbilityContext, account: CloudAccount,
    settings: PhotoBackupSettings, result: PhotoBackupResult, forceReupload: boolean,
    retryFailedOnly: boolean, onlyUri: string = ''): Promise<void> {
    const accountKey: string = AccountStore.accountId(account);
    let failureUris: Set<string> = new Set<string>();
    let failureList: PhotoBackupFailure[] = [];
    const failureByUri: Map<string, PhotoBackupFailure> = new Map<string, PhotoBackupFailure>();
    const ignored: Set<string> = await PhotoBackupService.ignoredUrisSafe(accountKey);
    // 无论普通备份还是重试，都加载失败记录用于校验等级门槛
    failureList = await PhotoBackupRepository.listFailures(accountKey);
    for (let index = 0; index < failureList.length; index++) {
      const failure: PhotoBackupFailure = failureList[index];
      failureByUri.set(failure.uri, failure);
      if (retryFailedOnly && !ignored.has(failure.uri)) {
        failureUris.add(failure.uri);
      }
    }
    if (retryFailedOnly && onlyUri.length > 0) {
      const single: Set<string> = new Set<string>();
      if (failureUris.has(onlyUri)) {
        single.add(onlyUri);
      }
      failureUris = single;
    }
    const helper = photoAccessHelper.getPhotoAccessHelper(context);
    const predicates = new dataSharePredicates.DataSharePredicates();
    if (!retryFailedOnly && settings.uploadImages && !settings.uploadVideos) {
      predicates.equalTo(photoAccessHelper.PhotoKeys.PHOTO_TYPE, photoAccessHelper.PhotoType.IMAGE);
    } else if (!retryFailedOnly && !settings.uploadImages && settings.uploadVideos) {
      predicates.equalTo(photoAccessHelper.PhotoKeys.PHOTO_TYPE, photoAccessHelper.PhotoType.VIDEO);
    }
    const sinceMs: number = settings.sinceMs > 0 ? settings.sinceMs : 0;
    if (!retryFailedOnly && sinceMs > 0) {
      // 安全超集：拍摄日期或修改日期任一满足即纳入，随后在应用内按有效日期精确过滤
      const sinceSec: number = Math.floor(sinceMs / 1000);
      predicates.beginWrap();
      predicates.greaterThanOrEqualTo(photoAccessHelper.PhotoKeys.DATE_TAKEN, sinceSec);
      predicates.or();
      predicates.greaterThanOrEqualTo(photoAccessHelper.PhotoKeys.DATE_MODIFIED, sinceSec);
      predicates.endWrap();
    }
    predicates.orderByAsc(photoAccessHelper.PhotoKeys.DATE_ADDED);
    const options: photoAccessHelper.FetchOptions = {
      fetchColumns: [
        photoAccessHelper.PhotoKeys.URI,
        photoAccessHelper.PhotoKeys.DISPLAY_NAME,
        photoAccessHelper.PhotoKeys.PHOTO_TYPE,
        photoAccessHelper.PhotoKeys.SIZE,
        photoAccessHelper.PhotoKeys.DATE_ADDED,
        photoAccessHelper.PhotoKeys.DATE_ADDED_MS,
        photoAccessHelper.PhotoKeys.DATE_MODIFIED,
        photoAccessHelper.PhotoKeys.DATE_MODIFIED_MS,
        photoAccessHelper.PhotoKeys.DATE_TAKEN,
        photoAccessHelper.PhotoKeys.DATE_TAKEN_MS
      ],
      predicates: predicates
    };
    const fetchResult: photoAccessHelper.FetchResult<photoAccessHelper.PhotoAsset> =
      await helper.getAssets(options);
    try {
      let total: number = (sinceMs > 0 && !retryFailedOnly)
        ? await PhotoBackupService.countInRange(fetchResult, sinceMs)
        : fetchResult.getCount();
      if (retryFailedOnly) {
        total = failureUris.size;
      }
      AppStorage.setOrCreate<number>(PhotoBackupKeys.TOTAL, total);
      AppStorage.setOrCreate<string>(PhotoBackupKeys.STATUS, PhotoBackupStatus.UPLOADING);
      if (PhotoBackupService.cancelled) {
        result.cancelled = true;
        return;
      }
      if (total === 0) {
        result.empty = true;
        BackupLabelStore.setText(PhotoBackupKeys.LABEL,
          retryFailedOnly
            ? $r('app.string.backup_status_no_retry_items').id
            : $r('app.string.backup_status_no_media').id);
        if (retryFailedOnly) {
          try {
            await PhotoBackupStore.update(context, account, (target: PhotoBackupSettings): void => {
              target.lastRunResumable = false;
            });
          } catch (clearError) {
            hilog.warn(DOMAIN, TAG, 'clear resumable failed');
          }
        }
        return;
      }
      const usedPaths: Set<string> = new Set<string>();
      const ensuredDirs: Set<string> = new Set<string>();
      const failedDirs: Map<string, number> = new Map<string, number>();
      const seenUris: Set<string> = new Set<string>();
      const verifier: BackupRemoteVerifier = new BackupRemoteVerifier();
      let processed: number = 0;
      const scannedCount: number = fetchResult.getCount();
      for (let start = 0; start < scannedCount; start += SCAN_BATCH) {
        if (PhotoBackupService.cancelled) {
          result.cancelled = true;
          break;
        }
        const count: number = Math.min(SCAN_BATCH, scannedCount - start);
        const batch: photoAccessHelper.PhotoAsset[] =
          await fetchResult.getRangeObjects(start, count);
        for (let index = 0; index < batch.length; index++) {
          if (PhotoBackupService.cancelled) {
            result.cancelled = true;
            break;
          }
          if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
            if (!await PhotoBackupService.waitForWifi(result)) {
              break;
            }
          }
          const asset: photoAccessHelper.PhotoAsset = batch[index];
          const uri: string = asset.uri;
          if (ignored.has(uri)) {
            continue;
          }
          if (retryFailedOnly && !failureUris.has(uri)) {
            continue;
          }
          // 重试模式跳过了类型谓词，这里按当前照片/视频开关过滤，保持与配置一致
          const photoType: number = PhotoBackupService.numberValue(
            asset.get(photoAccessHelper.PhotoKeys.PHOTO_TYPE));
          if (photoType === photoAccessHelper.PhotoType.IMAGE && !settings.uploadImages) {
            continue;
          }
          if (photoType === photoAccessHelper.PhotoType.VIDEO && !settings.uploadVideos) {
            continue;
          }
          // 类型过滤后再登记：被类型开关禁用的失败项不纳入 seenUris，结尾对账时会被清除
          if (retryFailedOnly) {
            seenUris.add(uri);
          }
          // 仅在重试模式收集（用于结尾失败项对账）；非重试模式无需全量 Set
          const name: string = sanitizePhotoBackupFileName(asset.displayName);
          const displayName: string = asset.displayName;
          const size: number = PhotoBackupService.numberValue(
            asset.get(photoAccessHelper.PhotoKeys.SIZE));
          const mediaDateMs: number = PhotoBackupService.mediaDateMs(asset);
          if (!retryFailedOnly && sinceMs > 0 && mediaDateMs < sinceMs) {
            continue;
          }
          const modifiedSec: number = PhotoBackupService.numberValue(
            asset.get(photoAccessHelper.PhotoKeys.DATE_MODIFIED));
          const modifiedMsValue: number = PhotoBackupService.numberValue(
            asset.get(photoAccessHelper.PhotoKeys.DATE_MODIFIED_MS));
          const modifiedMs: number = modifiedMsValue > 0 ? modifiedMsValue : modifiedSec * 1000;

          processed = processed + 1;
          AppStorage.setOrCreate<number>(PhotoBackupKeys.DONE, processed);
          AppStorage.setOrCreate<string>(PhotoBackupKeys.LABEL, name);

          let remotePath: string = '';
          let skipped: boolean = false;
          let skipLevel: BackupVerifyLevel = BackupVerifyLevel.Size;
          try {
            const record: PhotoBackupUploadRecord | null =
              await PhotoBackupRepository.findUpload(accountKey, uri);
            const targetDir: string = PhotoBackupService.targetDir(settings, mediaDateMs);
            const sameDir: boolean = record !== null && record.remotePath.length > 0 &&
              PhotoBackupService.parentOf(record.remotePath) === targetDir;

            if (forceReupload) {
              if (sameDir && record !== null) {
                remotePath = record.remotePath;
              } else {
                remotePath = await PhotoBackupService.resolveRemotePath(account, accountKey, settings,
                  name, uri, mediaDateMs, usedPaths, verifier, false);
              }
            } else if (record !== null) {
              // 旧记录（modified_ms 为 0）无法比较修改时间，仅按大小视为未变，避免升级后全量重传
              const unchanged: boolean = record.size === size &&
                (record.modifiedMs > 0 ? record.modifiedMs === modifiedMs : true);
              if (unchanged && sameDir) {
                const state: string = await verifier.check(account, record.remotePath, size);
                if (state === RemoteFileState.MISSING) {
                  remotePath = record.remotePath;
                } else if (state === RemoteFileState.DIFFERENT) {
                  remotePath = await PhotoBackupService.resolveRemotePath(account, accountKey, settings,
                    name, uri, mediaDateMs, usedPaths, verifier, true);
                } else if (state === RemoteFileState.SAME) {
                  skipped = true;
                  remotePath = record.remotePath;
                } else {
                  // UNKNOWN：无法确认远端，按需重传，避免云端丢失后被永久跳过
                  remotePath = record.remotePath;
                }
              } else if (!unchanged && sameDir) {
                // 本地已修改：覆盖该媒体上次记录的路径（含冲突副本）
                remotePath = record.remotePath;
              } else {
                const decision: PhotoRemoteDecision =
                  await PhotoBackupService.decideRemotePath(account, accountKey, settings,
                    name, uri, size, mediaDateMs, usedPaths, verifier);
                remotePath = decision.path;
                skipped = decision.skip;
                if (skipped) {
                  // decideRemotePath 仅在远端内容校验一致时返回 skip
                  skipLevel = BackupVerifyLevel.Checksum;
                }
              }
            } else {
              const decision: PhotoRemoteDecision =
                await PhotoBackupService.decideRemotePath(account, accountKey, settings,
                  name, uri, size, mediaDateMs, usedPaths, verifier);
              remotePath = decision.path;
              skipped = decision.skip;
              if (skipped) {
                skipLevel = BackupVerifyLevel.Checksum;
              }
            }
          } catch (decisionError) {
            if (PhotoBackupService.cancelled) {
              result.cancelled = true;
              break;
            }
            result.failed = result.failed + 1;
            AppStorage.setOrCreate<number>(PhotoBackupKeys.FAILED, result.failed);
            const decisionText: string = decisionError instanceof Error
              ? ErrorMapper.toUserText(decisionError, $r('app.string.backup_remote_path_unknown').id) : Strings.text($r('app.string.backup_remote_path_unknown').id);
            hilog.warn(DOMAIN, TAG, 'resolve remote path failed %{public}s: %{public}s',
              name, decisionText);
            await PhotoBackupService.recordFailureSafe(accountKey, uri, displayName, '',
              decisionError, $r('app.string.backup_remote_path_unknown').id);
            continue;
          }

          const priorFailure: PhotoBackupFailure | undefined = failureByUri.get(uri);
          if (skipped) {
            const priorRequired: BackupVerifyLevel = priorFailure !== undefined
              ? BackupFailureClassifier.requiredLevelForFailure(
                priorFailure.reasonKind, priorFailure.requireChecksum)
              : BackupVerifyLevel.None;
            if (priorRequired > skipLevel) {
              // 记录未变但之前的失败要求更高（如 ChecksumMismatch），不能仅凭大小跳过
              skipped = false;
            } else {
              await PhotoBackupRepository.markUploaded(accountKey, uri, remotePath, size,
                mediaDateMs, modifiedMs, skipLevel, Date.now());
              await PhotoBackupService.clearFailureSafe(accountKey, uri);
              result.skipped = result.skipped + 1;
              AppStorage.setOrCreate<number>(PhotoBackupKeys.SKIPPED, result.skipped);
              continue;
            }
          }

          // 校验类失败：先核对远端内容，一致则不再重传（仅显式重试时执行）
          if (retryFailedOnly && priorFailure !== undefined && priorFailure.remotePath.length > 0 &&
            (BackupFailureClassifier.isVerifyKind(priorFailure.reasonKind) ||
              priorFailure.requireChecksum) &&
            PhotoBackupService.parentOf(priorFailure.remotePath) ===
              PhotoBackupService.parentOf(remotePath)) {
            const snapshot: LocalFileSnapshot | null = FileBytesReader.snapshotOf(uri);
            const verifySize: number = snapshot !== null ? snapshot.size : size;
            const requiredLevel: BackupVerifyLevel =
              BackupFailureClassifier.requiredLevelForFailure(
                priorFailure.reasonKind, priorFailure.requireChecksum);
            const reverifyForceChecksum: boolean =
              requiredLevel === BackupVerifyLevel.Checksum;
            AppStorage.setOrCreate<string>(PhotoBackupKeys.LABEL,
              Strings.text($r('app.string.backup_status_reverifying').id));
            let verifiedLevel: BackupVerifyLevel = BackupVerifyLevel.None;
            let verified: boolean = false;
            try {
              let verifyMd5: string = '';
              let verifySha1: string = '';
              let verifyBytes: ArrayBuffer | null = null;
              if (verifySize > CHUNK_THRESHOLD) {
                const pair: FileHashPair = await CloudService.hashPairOfFile(uri);
                verifyMd5 = pair.md5;
                verifySha1 = pair.sha1;
              } else {
                verifyBytes = FileBytesReader.read(uri, MAX_IN_MEMORY_BYTES);
                verifyMd5 = await CloudService.md5Hex(verifyBytes);
              }
              verifiedLevel =
                await CloudService.verifyUploaded(account, priorFailure.remotePath, verifySize,
                  verifyMd5, verifySha1, verifyBytes, reverifyForceChecksum,
                  (): boolean => PhotoBackupService.cancelled, reverifyForceChecksum);
              verified = true;
            } catch (verifyError) {
              if (verifyError instanceof UploadCanceledError || PhotoBackupService.cancelled) {
                result.cancelled = true;
                break;
              }
              // 校验不通过（内容不一致/远端不可用）：继续走正常上传
            }
            if (verified && verifiedLevel >= requiredLevel) {
              // 写库错误交由外层 catch 记录失败，不在这里吞掉
              remotePath = priorFailure.remotePath;
              await PhotoBackupRepository.markUploaded(accountKey, uri, priorFailure.remotePath,
                verifySize, mediaDateMs, modifiedMs, verifiedLevel, Date.now());
              verifier.noteUploaded(priorFailure.remotePath, verifySize);
              await PhotoBackupService.clearFailureSafe(accountKey, uri);
              try {
                await TransferStore.removeUploadSession(context,
                  TransferStore.uploadKey(accountKey, priorFailure.remotePath, verifySize,
                    snapshot !== null ? snapshot.mtime : 0));
              } catch (sessionError) {
                // 旧分块会话清理失败不影响重新校验结果
              }
              result.skipped = result.skipped + 1;
              AppStorage.setOrCreate<number>(PhotoBackupKeys.SKIPPED, result.skipped);
              continue;
            }
          }

          // 不再因“扫描后大小变化”直接失败：上传时按实际大小分流，
          // 分块路径使用实际大小切片，避免旧大小导致的截断。

          const remoteDir: string = PhotoBackupService.parentOf(remotePath);
          if (remoteDir.length > 0 && !ensuredDirs.has(remoteDir)) {
            const failedAttempts: number = failedDirs.get(remoteDir) ?? 0;
            if (failedAttempts >= 2) {
              result.failed = result.failed + 1;
              AppStorage.setOrCreate<number>(PhotoBackupKeys.FAILED, result.failed);
              await PhotoBackupService.recordFailureSafe(accountKey, uri, displayName, remotePath,
                new Error('Remote folder creation failed'),
                $r('app.string.backup_remote_dir_failed').id,
                BackupFailureKind.RemoteUnavailable);
              continue;
            }
            const ensured: boolean = await PhotoBackupService.ensureRemoteFolder(account, remoteDir);
            if (ensured) {
              ensuredDirs.add(remoteDir);
              failedDirs.delete(remoteDir);
            } else {
              failedDirs.set(remoteDir, failedAttempts + 1);
              result.failed = result.failed + 1;
              AppStorage.setOrCreate<number>(PhotoBackupKeys.FAILED, result.failed);
              await PhotoBackupService.recordFailureSafe(accountKey, uri, displayName, remotePath,
                new Error('Remote folder creation failed'),
                $r('app.string.backup_remote_dir_failed').id,
                BackupFailureKind.RemoteUnavailable);
              continue;
            }
          }
          if (PhotoBackupService.cancelled) {
            result.cancelled = true;
            break;
          }

          let retryRequired: BackupVerifyLevel = BackupVerifyLevel.None;
          try {
            let uploaded: boolean = false;
            let outcome: BackupUploadOutcome = new BackupUploadOutcome();
            let verifyRetried: boolean = false;
            while (!uploaded) {
              if (PhotoBackupService.cancelled) {
                result.cancelled = true;
                break;
              }
              if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
                if (!await PhotoBackupService.waitForWifi(result)) {
                  break;
                }
              }
              try {
                const requireChecksum: boolean =
                  retryRequired === BackupVerifyLevel.Checksum ||
                  (priorFailure !== undefined &&
                    BackupFailureClassifier.requiredLevelForFailure(
                      priorFailure.reasonKind, priorFailure.requireChecksum) ===
                    BackupVerifyLevel.Checksum);
                outcome = await PhotoBackupService.uploadAsset(account, uri, remotePath, size,
                  context, PhotoBackupService.uploadControl,
                  (uploadedBytes: number, totalBytes: number): void => {
                    if (totalBytes > 0) {
                      const percent: number = Math.min(100,
                        Math.floor(uploadedBytes * 100 / totalBytes));
                      AppStorage.setOrCreate<string>(PhotoBackupKeys.LABEL,
                        `${name} · ${percent}%`);
                    }
                  }, requireChecksum);
                uploaded = true;
              } catch (uploadError) {
                if (uploadError instanceof UploadCanceledError ||
                  PhotoBackupService.cancelled) {
                  result.cancelled = true;
                  break;
                }
                if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
                  if (!await PhotoBackupService.waitForWifi(result)) {
                    break;
                  }
                  continue;
                }
                if (!verifyRetried && BackupVerifyError.isMismatch(uploadError)) {
                  // 内容校验不一致：自动重传一次（分块会话已在底层清理）
                  verifyRetried = true;
                  retryRequired = BackupVerifyError.mismatchRequiredLevel(uploadError);
                  continue;
                }
                throw uploadError instanceof Error ? uploadError : new Error('Media upload failed');
              }
            }
            if (result.cancelled) {
              break;
            }
            if (!uploaded) {
              throw new Error('Media upload failed');
            }
            const priorRequired: BackupVerifyLevel = priorFailure !== undefined
              ? BackupFailureClassifier.requiredLevelForFailure(
                priorFailure.reasonKind, priorFailure.requireChecksum)
              : BackupVerifyLevel.None;
            const requiredLevel: BackupVerifyLevel =
              BackupVerifyError.maxLevel(priorRequired, retryRequired);
            if (outcome.verifyLevel < requiredLevel) {
              throw new BackupVerifyError(BackupVerifyError.issueForLevel(requiredLevel),
                'Uploaded content remained unverified');
            }
            // 照片增量判断使用媒体库 DATE_MODIFIED_MS，不能写入文件系统 mtime
            await PhotoBackupRepository.markUploaded(accountKey, uri, remotePath,
              outcome.uploadedSize, mediaDateMs, modifiedMs,
              outcome.verifyLevel, Date.now());
            verifier.noteUploaded(remotePath, outcome.uploadedSize);
            if (outcome.degraded) {
              result.verifyDegraded = result.verifyDegraded + 1;
            }
            result.done = result.done + 1;
            AppStorage.setOrCreate<number>(PhotoBackupKeys.SUCCESS, result.done);
            await PhotoBackupService.clearFailureSafe(accountKey, uri);
          } catch (uploadError) {
            if (uploadError instanceof UploadCanceledError ||
              PhotoBackupService.cancelled) {
              result.cancelled = true;
              break;
            }
            result.failed = result.failed + 1;
            AppStorage.setOrCreate<number>(PhotoBackupKeys.FAILED, result.failed);
            const failureText: string = ErrorMapper.toUserText(uploadError, $r('app.string.backup_upload_failed').id);
            hilog.warn(DOMAIN, TAG, 'upload failed %{public}s: %{public}s', name, failureText);
            const checksumUnavailable: boolean = uploadError instanceof BackupVerifyError &&
              uploadError.issue === BackupVerifyIssue.ChecksumUnsupported;
            const needChecksum: boolean = !checksumUnavailable &&
              (retryRequired === BackupVerifyLevel.Checksum ||
                (priorFailure !== undefined && priorFailure.requireChecksum));
            await PhotoBackupService.recordFailureSafe(accountKey, uri, displayName, remotePath,
              uploadError, $r('app.string.backup_upload_failed').id, null, needChecksum,
              checksumUnavailable);
          }
        }
        if (result.error.length > 0 || result.cancelled) {
          break;
        }
      }
      if (retryFailedOnly && !PhotoBackupService.cancelled) {
        // 媒体已不存在的失败项即使在空库时也应清理，避免永久残留；
        // 单条重试时只对账本次目标项，避免误清其他失败记录。
        for (let index = 0; index < failureList.length; index++) {
          const failedUri: string = failureList[index].uri;
          if (failureUris.has(failedUri) && !seenUris.has(failedUri)) {
            await PhotoBackupRepository.clearFailure(accountKey, failedUri);
          }
        }
        // 进度以实际处理数为准，避免因部分失败项被排除而虚报 100%
        AppStorage.setOrCreate<number>(PhotoBackupKeys.DONE, processed);
      }
    } finally {
      fetchResult.close();
    }
  }

  /** 当前配置下媒体应归属的远端目录 */
  private static targetDir(settings: PhotoBackupSettings, mediaDateMs: number): string {
    let dir: string = settings.destination;
    if (settings.createSubfolder) {
      const granularity: PhotoBackupGranularity = settings.granularity;
      const sub: string = photoBackupSubfolder(mediaDateMs, granularity);
      dir = dir.length > 0 ? `${dir}/${sub}` : sub;
    }
    return dir;
  }

  /** 计算远端路径；conflict=true 时使用「(冲突 N)」保留云端同名文件 */
  private static async resolveRemotePath(account: CloudAccount, accountKey: string,
    settings: PhotoBackupSettings, originalName: string, uri: string, mediaDateMs: number,
    usedPaths: Set<string>, verifier: BackupRemoteVerifier, conflict: boolean): Promise<string> {
    const dir: string = PhotoBackupService.targetDir(settings, mediaDateMs);
    // 目录级无法列举时不做猜测，直接失败跳过，避免覆盖既有文件
    if (!await verifier.listAvailable(account, dir)) {
      throw new Error('Remote folder temporarily unavailable; skipped to avoid overwrite');
    }
    let name: string = originalName;
    let remotePath: string = dir.length > 0 ? `${dir}/${name}` : name;
    if (conflict) {
      // 先尝试原名，只有明确不存在才复用
      const originalTaken: boolean = usedPaths.has(remotePath) ||
        await PhotoBackupRepository.isRemotePathTaken(accountKey, remotePath, uri);
      const originalExists: boolean | null = originalTaken
        ? true : await verifier.nameExists(account, dir, originalName);
      if (!originalTaken && originalExists === false) {
        usedPaths.add(remotePath);
        return remotePath;
      }
      // 生成冲突副本名：仅明确不存在才采用；被占用或无法确认（null）都继续递增
      let counter: number = 1;
      while (counter <= 1000) {
        name = numberedConflictName(originalName, counter);
        remotePath = dir.length > 0 ? `${dir}/${name}` : name;
        const takenByLocal: boolean = usedPaths.has(remotePath) ||
          await PhotoBackupRepository.isRemotePathTaken(accountKey, remotePath, uri);
        if (takenByLocal) {
          counter = counter + 1;
          continue;
        }
        const existsRemote: boolean | null = await verifier.nameExists(account, dir, name);
        if (existsRemote !== false) {
          counter = counter + 1;
          continue;
        }
        usedPaths.add(remotePath);
        return remotePath;
      }
      throw new Error('Cannot generate a conflict copy name; upload aborted to avoid overwrite');
    } else {
      // 目录级无法列举时不做递增猜测，直接失败跳过，避免空转与覆盖既有文件
      if (!await verifier.listAvailable(account, dir)) {
        throw new Error('Remote folder temporarily unavailable; skipped to avoid overwrite');
      }
      let counter: number = 1;
      while (usedPaths.has(remotePath) ||
        await PhotoBackupRepository.isRemotePathTaken(accountKey, remotePath, uri) ||
        (await verifier.nameExists(account, dir, name)) !== false) {
        name = photoBackupNumberedName(originalName, counter);
        counter = counter + 1;
        if (counter > 1000) {
          throw new Error('Cannot generate an available filename; upload aborted to avoid overwrite');
        }
        remotePath = dir.length > 0 ? `${dir}/${name}` : name;
      }
    }
    usedPaths.add(remotePath);
    return remotePath;
  }

  /** 新位置或无历史：先比对远端同名内容，一致则跳过，否则决定上传路径 */
  private static async decideRemotePath(account: CloudAccount, accountKey: string,
    settings: PhotoBackupSettings, originalName: string, uri: string, size: number,
    mediaDateMs: number, usedPaths: Set<string>,
    verifier: BackupRemoteVerifier): Promise<PhotoRemoteDecision> {
    const decision: PhotoRemoteDecision = new PhotoRemoteDecision();
    const dir: string = PhotoBackupService.targetDir(settings, mediaDateMs);
    const basePath: string = dir.length > 0 ? `${dir}/${originalName}` : originalName;
    let state: string = await verifier.check(account, basePath, size);
    if (state === RemoteFileState.UNKNOWN) {
      // 列举瞬时失败：再探测一次再决定，降低把“暂时无法确认”当作冲突副本的概率
      state = await verifier.check(account, basePath, size);
    }
    // 探测失败（UNKNOWN）时按冲突处理，另存副本，绝不覆盖原文件
    let conflict: boolean = state === RemoteFileState.DIFFERENT ||
      state === RemoteFileState.UNKNOWN;
    if (state === RemoteFileState.SAME) {
      let differs: boolean | null = await verifier.contentDiffers(account, basePath, uri);
      if (differs === null) {
        // checksum 瞬时不可用：再比对一次再判定（capability=NO 时 contentDiffers 立即返回 null，代价小）
        differs = await verifier.contentDiffers(account, basePath, uri);
      }
      // 只有明确相同才跳过；不同或无法校验（null）都另存冲突副本
      if (differs === false) {
        decision.path = basePath;
        decision.skip = true;
        return decision;
      }
      conflict = true;
    }
    decision.path = await PhotoBackupService.resolveRemotePath(account, accountKey, settings,
      originalName, uri, mediaDateMs, usedPaths, verifier, conflict);
    return decision;
  }

  /** 上传单个媒体文件；返回实际上传大小、快照时间与校验等级 */
  private static async uploadAsset(account: CloudAccount, uri: string, remotePath: string,
    size: number, context: common.UIAbilityContext, control: UploadControl | null,
    onProgress: (uploadedBytes: number, totalBytes: number) => void,
    requireChecksum: boolean = false): Promise<BackupUploadOutcome> {
    const outcome: BackupUploadOutcome = new BackupUploadOutcome();
    const before: LocalFileSnapshot | null = FileBytesReader.snapshotOf(uri);
    // 以当前实际大小为准：扫描后文件可能增大/变小，不能再用旧大小切片，避免截断
    let actualSize: number = before !== null ? before.size : FileBytesReader.sizeOf(uri);
    if (actualSize < 0) {
      // 无法读取当前大小时回退扫描大小，不能因此判失败
      actualSize = size;
    }
    if (before !== null) {
      outcome.modifiedMs = before.mtime;
    }
    if (actualSize > CHUNK_THRESHOLD) {
      const level: BackupVerifyLevel =
        await CloudService.chunkedUploadFile(account, remotePath, uri, actualSize, context, onProgress,
          (text: string): void => {
            AppStorage.setOrCreate<string>(PhotoBackupKeys.LABEL, text);
          }, control, requireChecksum);
      outcome.uploadedSize = actualSize;
      outcome.verifyLevel = level;
      outcome.degraded = level < BackupVerifyLevel.Checksum;
    } else {
      const bytes: ArrayBuffer = FileBytesReader.read(uri, MAX_IN_MEMORY_BYTES);
      const md5: string = await CloudService.md5Hex(bytes);
      await CloudService.uploadFile(account, remotePath, bytes, '', `MD5:${md5}`, control, 1,
        CloudService.localMtimeSeconds(uri));
      const level: BackupVerifyLevel =
        await CloudService.verifyUploaded(account, remotePath, bytes.byteLength, md5, '', bytes,
          true, (): boolean => control !== null && control.isCanceled(), requireChecksum);
      onProgress(bytes.byteLength, bytes.byteLength);
      outcome.uploadedSize = bytes.byteLength;
      outcome.verifyLevel = level;
      outcome.degraded = level < BackupVerifyLevel.Checksum;
    }
    const after: LocalFileSnapshot | null = FileBytesReader.snapshotOf(uri);
    if (before !== null && after !== null &&
      (before.size !== after.size || before.mtime !== after.mtime)) {
      // 上传内容是开始时的快照；历史记录使用 before 元数据，下次备份会识别变化并重传
      hilog.warn(DOMAIN, TAG, 'media changed during upload %{public}s before=%{public}d/%{public}d after=%{public}d/%{public}d',
        uri, before.size, before.mtime, after.size, after.mtime);
    }
    return outcome;
  }

  /** 逐级创建远端目录（已存在时忽略）；成功返回 true */
  private static async ensureRemoteFolder(account: CloudAccount, dir: string): Promise<boolean> {
    try {
      const parts: string[] = dir.split('/');
      let current: string = '';
      for (let index = 0; index < parts.length; index++) {
        if (PhotoBackupService.cancelled) {
          throw new UploadCanceledError();
        }
        const part: string = parts[index].trim();
        if (part.length === 0) {
          continue;
        }
        current = current.length > 0 ? `${current}/${part}` : part;
        await CloudService.ensureFolder(account, current);
      }
      return true;
    } catch (error) {
      if (error instanceof UploadCanceledError) {
        throw error;
      }
      return false;
    }
  }

  /** 等待默认网络切回 Wi-Fi；取消时返回 false */
  private static async waitForWifi(result: PhotoBackupResult): Promise<boolean> {
    const restored: boolean = await BackupNetwork.waitForWifi(
      (): boolean => PhotoBackupService.cancelled,
      (): void => {
        BackupLabelStore.setText(PhotoBackupKeys.LABEL, $r('app.string.backup_status_paused_wifi').id);
      });
    if (!restored) {
      result.cancelled = true;
    }
    return restored;
  }

  /** 记录失败项（失败不影响主流程）；保存文件名与分类供页面展示 */
  private static async recordFailureSafe(accountKey: string, uri: string, displayName: string,
    remotePath: string, error: Object, fallbackResId: number,
    explicitKind: BackupFailureKind | null = null,
    requireChecksum: boolean = false, dropChecksumRequirement: boolean = false): Promise<void> {
    try {
      const kind: BackupFailureKind = explicitKind !== null
        ? explicitKind
        : BackupFailureClassifier.classify(error);
      const text: string = ErrorMapper.toUserText(error, fallbackResId);
      await PhotoBackupRepository.recordFailure(accountKey, uri, displayName, kind, remotePath,
        text, requireChecksum, dropChecksumRequirement);
    } catch (recordError) {
      hilog.warn(DOMAIN, TAG, 'record failure failed: %{public}s',
        recordError instanceof Error ? recordError.message : 'unknown');
    }
  }

  /** 读取忽略列表（失败不影响主流程） */
  private static async ignoredUrisSafe(accountKey: string): Promise<Set<string>> {
    try {
      return await PhotoBackupRepository.listIgnoredUris(accountKey);
    } catch (error) {
      return new Set<string>();
    }
  }

  /** 清除失败项（失败不影响主流程） */
  private static async clearFailureSafe(accountKey: string, uri: string): Promise<void> {
    try {
      await PhotoBackupRepository.clearFailure(accountKey, uri);
    } catch (clearError) {
      hilog.warn(DOMAIN, TAG, 'clear failure failed: %{public}s',
        clearError instanceof Error ? clearError.message : 'unknown');
    }
  }

  /** 媒体属性数值转换 */
  private static numberValue(value: photoAccessHelper.MemberType): number {
    if (typeof value === 'number') {
      return value;
    }
    if (typeof value === 'string') {
      const parsed: number = Number(value);
      return isNaN(parsed) ? 0 : parsed;
    }
    return 0;
  }

  /** 路径父目录 */
  private static parentOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index > 0 ? path.substring(0, index) : '';
  }
}
