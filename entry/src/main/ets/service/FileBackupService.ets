/**
 * 文件备份服务。
 * 备份用户通过文件选择器授权的文件夹，按文件签名增量上传到 Nextcloud，
 * 保留“目标目录/源文件夹名/相对路径”的目录结构。
 */

import {
  abilityAccessCtrl,
  bundleManager,
  common,
  Permissions
} from '@kit.AbilityKit';
import { fileIo, fileShare, fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackupTrigger, numberedConflictName, shouldAutoCheck } from '../common/BackupContract';
import { CloudAccount } from '../model/Models';
import {
  FileBackupEntry,
  FileBackupResult,
  FileBackupSettings,
  FileBackupSource,
  FileBackupStatus,
  fileBackupSourceNameFromUri,
  normalizeFileBackupDestination,
  uniqueFileBackupSourceName
} from '../model/FileBackupSettings';
import { AccountSnapshot, AccountStore } from './AccountStore';
import { BackupNetwork } from './BackupNetwork';
import { BackupTaskKeeper } from './BackupTaskKeeper';
import { BackupRemoteVerifier, RemoteFileState } from './BackupRemoteVerifier';
import { CloudService, FileHashPair } from './CloudService';
import { FileBackupFailure, FileBackupRepository } from './FileBackupRepository';
import { FileBackupStore } from './FileBackupStore';
import { TransferStore } from './TransferStore';
import { ErrorMapper } from '../common/ErrorMapper';
import { BackupFailureClassifier, BackupFailureKind } from './BackupFailureClassifier';
import { FileBytesReader, LocalFileSnapshot } from '../common/FileBytesReader';
import {
  BackupUploadOutcome,
  BackupVerifyError,
  BackupVerifyIssue,
  BackupVerifyLevel
} from '../common/BackupVerify';
import { Strings } from '../common/Strings';
import { BackupLabelStore } from './BackupLabelStore';
import { UploadControl, UploadCanceledError } from './UploadControl';

const DOMAIN: number = 0x0000;
const TAG: string = 'FileBackup';

/** 单个文件的远端路径决策 */
class FileRemoteDecision {
  path: string = '';
  skip: boolean = false;
}
/** 扫描阶段失败计数 */
class FileScanStats {
  failed: number = 0;
}
/** 超过该大小使用分块上传 */
const CHUNK_THRESHOLD: number = 5 * 1024 * 1024;
/** 直传路径允许读入内存的上限，超出则拒绝以避免扫描后文件变大导致 OOM */
const MAX_IN_MEMORY_BYTES: number = CHUNK_THRESHOLD + 1;
/** 目录递归深度上限 */
const MAX_DEPTH: number = 64;
/** 单轮扫描条目总量上限（防止符号链接环等病态膨胀导致内存/时间失控） */
const MAX_SCAN_ENTRIES: number = 2000000;
/** 扫描时每 N 个文件更新一次扫描计数 */
const SCAN_REPORT_STEP: number = 50;
/** 持久化 URI 权限 */
const PERSIST_PERMISSION: Permissions = 'ohos.permission.FILE_ACCESS_PERSIST';

/** AppStorage 键 */
export class FileBackupKeys {
  static readonly RUNNING: string = 'fileBackupRunning';
  static readonly STATUS: string = 'fileBackupStatus';
  static readonly SCANNED: string = 'fileBackupScanned';
  static readonly TOTAL: string = 'fileBackupTotal';
  static readonly PROCESSED: string = 'fileBackupProcessed';
  static readonly SUCCESS: string = 'fileBackupSuccess';
  static readonly SKIPPED: string = 'fileBackupSkipped';
  static readonly FAILED: string = 'fileBackupFailed';
  static readonly LABEL: string = 'fileBackupLabel';
  static readonly ERROR: string = 'fileBackupError';
  static readonly ACCOUNT: string = 'fileBackupAccount';
  static readonly ACCOUNT_NAME: string = 'fileBackupAccountName';
  static readonly STOPPING: string = 'fileBackupStopping';
}

/** 文件备份服务 */
export class FileBackupService {
  private static running: boolean = false;
  private static cancelled: boolean = false;
  private static runningAccountKey: string = '';
  private static runContext: common.UIAbilityContext | null = null;
  private static uploadControl: UploadControl | null = null;
  private static idlePromise: Promise<void> | null = null;
  private static idleResolve: (() => void) | null = null;

  /** 是否正在备份 */
  static isRunning(): boolean {
    return FileBackupService.running;
  }

  /** 当前备份账号 id */
  static runningAccount(): string {
    return FileBackupService.runningAccountKey;
  }

  /** 等待本次运行结束；未运行时立即完成 */
  static whenIdle(): Promise<void> {
    if (!FileBackupService.running) {
      return Promise.resolve();
    }
    const pending: Promise<void> | null = FileBackupService.idlePromise;
    return pending !== null ? pending : Promise.resolve();
  }

  /** 用户取消当前备份：立即中止在途上传，服务在本次循环退出后收敛 */
  static cancel(): void {
    if (!FileBackupService.running) {
      FileBackupService.cancelled = false;
      return;
    }
    FileBackupService.cancelled = true;
    const control: UploadControl | null = FileBackupService.uploadControl;
    if (control !== null) {
      control.cancel();
    }
    AppStorage.setOrCreate<boolean>(FileBackupKeys.STOPPING, true);
    BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_stopping').id);
    BackupNetwork.wake();
  }

  /** 持久化权限是否已授予 */
  static hasPersistPermission(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const status = abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        info.appInfo.accessTokenId, PERSIST_PERMISSION);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  /** 请求持久化权限（如系统将其配置为用户授权权限） */
  static async requestPersistPermission(context: common.Context): Promise<boolean> {
    try {
      if (FileBackupService.hasPersistPermission()) {
        return true;
      }
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context, [PERSIST_PERMISSION]);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (error) {
      return false;
    }
  }

  /** 添加备份源：持久化授权并保存 */
  static async addSource(context: common.Context, account: CloudAccount, uri: string): Promise<string> {
    const current: FileBackupSettings = await FileBackupStore.load(context, account);
    for (let index = 0; index < current.sources.length; index++) {
      if (current.sources[index].uri === uri) {
        return current.sources[index].name;
      }
    }
    // 拒绝父子嵌套的备份源，避免同一文件被两个源重复上传
    for (let index = 0; index < current.sources.length; index++) {
      if (FileBackupService.uriCovers(current.sources[index].uri, uri) ||
        FileBackupService.uriCovers(uri, current.sources[index].uri)) {
        throw new Error('This folder overlaps an existing backup source; remove one of them first.');
      }
    }
    if (!await FileBackupService.requestPersistPermission(context)) {
      throw new Error('No persistent folder access');
    }
    const policies: fileShare.PolicyInfo[] = [{
      uri: uri,
      operationMode: fileShare.OperationMode.READ_MODE
    }];
    await fileShare.persistPermission(policies);
    const states: boolean[] = await fileShare.checkPersistentPermission(policies);
    if (states.length === 0 || !states[0]) {
      throw new Error('This folder doesn\'t support persistent access. Choose another folder.');
    }
    let addedName: string = '';
    const saved: boolean = await FileBackupStore.update(context, account,
      (target: FileBackupSettings): void => {
        const name: string = uniqueFileBackupSourceName(target.sources,
          fileBackupSourceNameFromUri(uri));
        target.sources.push({
          uri: uri,
          name: name,
          addedAt: Date.now()
        });
        addedName = name;
      });
    if (!saved) {
      throw new Error('Failed to save backup settings. Try again.');
    }
    return addedName;
  }

  /** 移除备份源并尽力撤销持久化授权 */
  static async removeSource(context: common.Context, account: CloudAccount,
    source: FileBackupSource): Promise<void> {
    const removed: boolean = await FileBackupStore.update(context, account,
      (target: FileBackupSettings): void => {
        const remaining: FileBackupSource[] = [];
        for (let index = 0; index < target.sources.length; index++) {
          if (target.sources[index].uri !== source.uri) {
            remaining.push(target.sources[index]);
          }
        }
        target.sources = remaining;
      });
    if (!removed) {
      throw new Error('Failed to read backup settings; nothing was removed');
    }
    try {
      await FileBackupRepository.open(context);
      const accountKey: string = AccountStore.accountId(account);
      await FileBackupRepository.clearFailuresForSource(accountKey, source.uri);
      // 同步清理该源的上传历史，避免设置页历史计数虚高与 DB 残留
      await FileBackupRepository.clearSourceHistory(accountKey, source.uri);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'clear source records failed');
    }
    // 仅当该目录不再被其他账号使用时才撤销全局持久授权，避免破坏其他账号的备份
    if (!await FileBackupService.isSourceUriUsedElsewhere(context, account, source.uri)) {
      await FileBackupService.revokeSource(source);
    }
  }

  /** 移除账号前撤销全部源授权（跳过仍被其他账号使用的目录） */
  static async revokeAllSources(context: common.Context, account: CloudAccount): Promise<void> {
    try {
      const settings: FileBackupSettings = await FileBackupStore.load(context, account);
      for (let index = 0; index < settings.sources.length; index++) {
        const source: FileBackupSource = settings.sources[index];
        if (!await FileBackupService.isSourceUriUsedElsewhere(context, account, source.uri)) {
          await FileBackupService.revokeSource(source);
        }
      }
    } catch (error) {
      return;
    }
  }

  /** 指定目录 URI 是否仍被其他账号的备份源使用（撤销授权前检查） */
  private static async isSourceUriUsedElsewhere(context: common.Context,
    currentAccount: CloudAccount, uri: string): Promise<boolean> {
    try {
      const snapshot: AccountSnapshot = await AccountStore.loadAll(context);
      const currentKey: string = AccountStore.accountId(currentAccount);
      for (let index = 0; index < snapshot.accounts.length; index++) {
        const other: CloudAccount = snapshot.accounts[index];
        if (AccountStore.accountId(other) === currentKey) {
          continue;
        }
        const settings: FileBackupSettings = await FileBackupStore.load(context, other);
        for (let sourceIndex = 0; sourceIndex < settings.sources.length; sourceIndex++) {
          if (settings.sources[sourceIndex].uri === uri) {
            return true;
          }
        }
      }
    } catch (error) {
      // 检查失败时不撤销授权，宁可残留授权也不误伤其他账号
      return true;
    }
    return false;
  }

  /** 撤销单个源的持久化授权 */
  private static async revokeSource(source: FileBackupSource): Promise<void> {
    try {
      const policies: fileShare.PolicyInfo[] = [{
        uri: source.uri,
        operationMode: fileShare.OperationMode.READ_MODE
      }];
      await fileShare.revokePermission(policies);
    } catch (error) {
      return;
    }
  }

  /** 判断 parent 目录是否覆盖 child（含相等）；用于阻止父子嵌套重复备份 */
  private static uriCovers(parent: string, child: string): boolean {
    let base: string = parent.trim();
    let target: string = child.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    while (target.endsWith('/')) {
      target = target.substring(0, target.length - 1);
    }
    if (base.length === 0 || target.length === 0) {
      return false;
    }
    return target === base || target.startsWith(`${base}/`);
  }

  /** 过滤被其他有效源祖先覆盖的嵌套源，保留祖先源，避免同一文件被重复上传 */
  private static dropNestedSources(sources: FileBackupSource[]): FileBackupSource[] {
    const kept: FileBackupSource[] = [];
    for (let index = 0; index < sources.length; index++) {
      const current: FileBackupSource = sources[index];
      let covered: boolean = false;
      for (let other = 0; other < sources.length; other++) {
        if (other === index) {
          continue;
        }
        const candidate: FileBackupSource = sources[other];
        if (candidate.uri !== current.uri &&
          FileBackupService.uriCovers(candidate.uri, current.uri)) {
          covered = true;
          break;
        }
      }
      if (covered) {
        hilog.warn(DOMAIN, TAG, 'skip nested backup source name=%{public}s uri=%{public}s',
          current.name, current.uri);
        continue;
      }
      kept.push(current);
    }
    return kept;
  }

  /** 相对路径中是否含隐藏段（任一段以 . 开头） */
  private static hasHiddenSegment(relativePath: string): boolean {
    const parts: string[] = relativePath.split('/');
    for (let index = 0; index < parts.length; index++) {
      if (parts[index].startsWith('.')) {
        return true;
      }
    }
    return false;
  }

  /** 清除账号上传历史 */
  static async clearHistory(context: common.Context, account: CloudAccount): Promise<void> {
    const accountKey: string = AccountStore.accountId(account);
    await FileBackupRepository.open(context);
    await FileBackupRepository.clearAccount(accountKey);
    // 同时清理“上次中断/上次完成/最近扫描”展示字段，避免清除后仍显示旧值
    try {
      await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
        target.lastRunDone = 0;
        target.lastRunTotal = 0;
        target.lastRunStoppedAt = 0;
        target.lastRunResumable = false;
        target.lastBackupAt = 0;
        target.lastCheckedAt = 0;
        target.lastFileCount = 0;
        target.lastScanFailed = 0;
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

  /** 应用启动/回前台时按配置自动检查 */
  static async resumeIfEnabled(context: common.UIAbilityContext): Promise<void> {
    try {
      if (FileBackupService.running) {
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
      const settings: FileBackupSettings = await FileBackupStore.load(context, account);
      if (!settings.enabled || settings.sources.length === 0) {
        return;
      }
      const interrupted: boolean = settings.lastRunResumable;
      if (!interrupted && !shouldAutoCheck(settings.lastCheckedAt, Date.now(),
        settings.autoIntervalMinutes)) {
        return;
      }
      await FileBackupService.start(context, account, BackupTrigger.AUTO, false);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'resume failed: %{public}s',
        error instanceof Error ? error.message : 'unknown');
    }
  }

  /** 开始备份；MANUAL 跳过节流，其余规则与 AUTO 相同 */
  static async start(context: common.UIAbilityContext, account: CloudAccount,
    trigger: string, forceReupload: boolean,
    retryFailedOnly: boolean = false, onlyKey: string = ''): Promise<FileBackupResult> {
    const result: FileBackupResult = new FileBackupResult();
    let networkRetained: boolean = false;
    let taskRetained: boolean = false;
    let runStarted: boolean = false;
    const accountKey: string = AccountStore.accountId(account);
    if (FileBackupService.running) {
      result.error = FileBackupService.runningAccountKey === accountKey
        ? Strings.text($r('app.string.backup_status_files_running').id) : Strings.text($r('app.string.backup_status_other_files').id);
      return result;
    }
    if (!account.loggedIn || account.needsReauth) {
      result.error = Strings.text($r('app.string.backup_account_unavailable').id);
      return result;
    }
    // 在置运行态之前完成 AUTO 节流判断，避免被节流的检查闪现“运行中/扫描中”；
    // 上次进程被杀遗留的 lastRunResumable=true 时立即续跑，不受节流限制
    const settings: FileBackupSettings = await FileBackupStore.load(context, account);
    if (trigger === BackupTrigger.AUTO && !settings.lastRunResumable &&
      !shouldAutoCheck(settings.lastCheckedAt, Date.now(), settings.autoIntervalMinutes)) {
      return result;
    }
    // 上面的 load 含 await，重新检查运行标志，避免并发 start 同时进入
    if (FileBackupService.running) {
      result.error = FileBackupService.runningAccountKey === accountKey
        ? Strings.text($r('app.string.backup_status_files_running').id) : Strings.text($r('app.string.backup_status_other_files').id);
      return result;
    }
    FileBackupService.running = true;
    FileBackupService.cancelled = false;
    FileBackupService.runningAccountKey = accountKey;
    FileBackupService.runContext = context;
    FileBackupService.uploadControl = new UploadControl();
    FileBackupService.idlePromise = new Promise<void>((resolve: () => void): void => {
      FileBackupService.idleResolve = resolve;
    });
    AppStorage.setOrCreate<boolean>(FileBackupKeys.STOPPING, false);
    AppStorage.setOrCreate<string>(FileBackupKeys.ACCOUNT, accountKey);
    AppStorage.setOrCreate<string>(FileBackupKeys.ACCOUNT_NAME,
      account.displayName.length > 0 ? account.displayName : account.loginName);
    AppStorage.setOrCreate<boolean>(FileBackupKeys.RUNNING, true);
    AppStorage.setOrCreate<string>(FileBackupKeys.STATUS, FileBackupStatus.SCANNING);
    BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_checking_folders').id);
    AppStorage.setOrCreate<number>(FileBackupKeys.SCANNED, 0);
    AppStorage.setOrCreate<number>(FileBackupKeys.TOTAL, 0);
    AppStorage.setOrCreate<number>(FileBackupKeys.PROCESSED, 0);
    AppStorage.setOrCreate<number>(FileBackupKeys.SUCCESS, 0);
    AppStorage.setOrCreate<number>(FileBackupKeys.SKIPPED, 0);
    AppStorage.setOrCreate<number>(FileBackupKeys.FAILED, 0);
    AppStorage.setOrCreate<string>(FileBackupKeys.ERROR, '');

    try {
      if (settings.sources.length === 0) {
        result.error = Strings.text($r('app.string.backup_need_folder').id);
        return result;
      }
      if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
        result.error = trigger === BackupTrigger.AUTO
          ? Strings.text($r('app.string.backup_status_wifi_retry').id)
          : Strings.text($r('app.string.backup_status_wifi_required').id);
        return result;
      }
      const validSources: FileBackupSource[] = await FileBackupService.activateSources(settings.sources);
      if (validSources.length === 0) {
        result.error = Strings.text($r('app.string.backup_folder_unauthorized').id);
        try {
          await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
            target.lastCheckedAt = Date.now();
          });
        } catch (throttleError) {
          // 记录节流失败不影响返回错误
        }
        return result;
      }
      // 过滤被祖先源覆盖的嵌套源，避免同一文件被重复上传（兼容修复前已有的嵌套配置）
      const scanSources: FileBackupSource[] = FileBackupService.dropNestedSources(validSources);
      const sourceRoots: Map<string, string> =
        await FileBackupService.resolveSourceRoots(context, account, settings, scanSources);

      await FileBackupRepository.open(context);
      await BackupTaskKeeper.retain(context);
      taskRetained = true;
      // 标记本轮已真正开始；进程被杀时该标志保留，回前台立即续跑
      runStarted = await FileBackupService.markRunStarted(context, account, settings.enabled);
      if (settings.wifiOnly) {
        BackupNetwork.retain();
        networkRetained = true;
        if (!await FileBackupService.waitForWifi(result)) {
          return result;
        }
      }
      BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_scanning_files').id);
      let entries: FileBackupEntry[] = [];
      const scanErrors: string[] = [];
      const scanStats: FileScanStats = new FileScanStats();
      for (let index = 0; index < scanSources.length; index++) {
        await FileBackupService.scanFolder(scanSources[index].uri, '', '',
          scanSources[index], settings.includeHidden, entries, 0, scanErrors, scanStats);
        hilog.info(DOMAIN, TAG, 'scan source done name=%{public}s entries=%{public}d',
          scanSources[index].name, entries.length);
        if (FileBackupService.cancelled) {
          break;
        }
      }
      hilog.info(DOMAIN, TAG, 'scan finished sources=%{public}d entries=%{public}d errors=%{public}d',
        scanSources.length, entries.length, scanErrors.length);
      if (FileBackupService.cancelled) {
        result.cancelled = true;
        return result;
      }
      if (entries.length >= MAX_SCAN_ENTRIES) {
        // 命中扫描总量上限（多为目录异常/符号链接环）：终止本轮，避免海量重复上传
        result.error = Strings.text($r('app.string.backup_scan_failed').id);
        return result;
      }
      result.scanFailed = scanStats.failed;
      result.scanned = entries.length;
      AppStorage.setOrCreate<number>(FileBackupKeys.SCANNED, entries.length);
      const failures: FileBackupFailure[] = await FileBackupRepository.listFailures(accountKey);
      const failureByKey: Map<string, FileBackupFailure> = new Map<string, FileBackupFailure>();
      const ignoredKeys: Set<string> = await FileBackupService.ignoredKeysSafe(accountKey);
      let targetFailureKeys: Set<string> = new Set<string>();
      const scannedKeys: Set<string> = new Set<string>();
      // 与上传历史回收口径一致：仅统计本次实际扫描的源（scanSources），
      // 避免误清被去重的嵌套源的失败项
      const scannedSourceSet: Set<string> = new Set<string>();
      for (let index = 0; index < failures.length; index++) {
        const key: string = failures[index].key();
        failureByKey.set(key, failures[index]);
        if (!ignoredKeys.has(key)) {
          targetFailureKeys.add(key);
        }
      }
      // 单条重试：只处理指定失败项，避免误清其他失败记录
      if (retryFailedOnly && onlyKey.length > 0) {
        const single: Set<string> = new Set<string>();
        if (targetFailureKeys.has(onlyKey)) {
          single.add(onlyKey);
        }
        targetFailureKeys = single;
      }
      for (let index = 0; index < scanSources.length; index++) {
        scannedSourceSet.add(scanSources[index].uri);
      }
      // 被祖先源覆盖（本轮回不去重扫描）的源：其文件由祖先源备份，失败项可安全清理
      const coveredSourceSet: Set<string> = new Set<string>();
      for (let index = 0; index < validSources.length; index++) {
        if (!scannedSourceSet.has(validSources[index].uri)) {
          coveredSourceSet.add(validSources[index].uri);
        }
      }
      for (let index = 0; index < entries.length; index++) {
        scannedKeys.add(`${entries[index].sourceUri}\u0000${entries[index].relativePath}`);
      }
      // 对账：源仍有效但本次未扫描到（文件已删除）的失败记录直接清理。
      // 有扫描错误时无法区分“文件已删除”和“临时读取失败”，保留失败记录避免误清。
      if (scanErrors.length === 0) {
        for (let index = 0; index < failures.length; index++) {
          const sourceUri: string = failures[index].sourceUri;
          const failureKey: string = failures[index].key();
          // 本次扫描到的源：文件不在则视为已删除；被祖先覆盖的源：文件已由祖先源备份，同样清理失败项
          const eligibleSource: boolean =
            scannedSourceSet.has(sourceUri) || coveredSourceSet.has(sourceUri);
          // 重试模式（尤其单条重试）只对账目标失败项，避免误清其他失败记录
          const reconcilable: boolean = !retryFailedOnly || targetFailureKeys.has(failureKey);
          if (reconcilable && !scannedKeys.has(failureKey) && eligibleSource &&
            (settings.includeHidden ||
              !FileBackupService.hasHiddenSegment(failures[index].relativePath))) {
            await FileBackupRepository.clearFailure(accountKey, sourceUri,
              failures[index].relativePath);
          }
        }
      }
      // 回收本地已删除文件的上传历史：仅在完整扫描且无扫描错误时进行，避免误删。
      // 仅遍历本次实际扫描的源（scanSources），被过滤的嵌套源记录保持不动。
      if (scanErrors.length === 0) {
        for (let index = 0; index < scanSources.length; index++) {
          const source: FileBackupSource = scanSources[index];
          const storedPaths: string[] = await FileBackupRepository.listUploadedPaths(
            accountKey, source.uri);
          for (let pathIndex = 0; pathIndex < storedPaths.length; pathIndex++) {
            const relativePath: string = storedPaths[pathIndex];
            // 关闭隐藏文件时，隐藏项本次不会被扫描，不能据此判定为“已删除”
            if (!settings.includeHidden && FileBackupService.hasHiddenSegment(relativePath)) {
              continue;
            }
            if (!scannedKeys.has(`${source.uri}\u0000${relativePath}`)) {
              await FileBackupRepository.clearUpload(accountKey, source.uri, relativePath);
            }
          }
        }
      }
      if (retryFailedOnly) {
        const filtered: FileBackupEntry[] = [];
        for (let index = 0; index < entries.length; index++) {
          const key: string = `${entries[index].sourceUri}\u0000${entries[index].relativePath}`;
          if (targetFailureKeys.has(key)) {
            filtered.push(entries[index]);
          }
        }
        entries = filtered;
        if (entries.length === 0) {
          result.empty = true;
          BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_no_retry_items').id);
          try {
            await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
              target.lastRunResumable = false;
              target.lastScanFailed = result.scanFailed;
              // 手动重试空跑也推进节流，避免回前台立即再触发一次自动检查
              target.lastCheckedAt = Date.now();
            });
          } catch (clearError) {
            hilog.warn(DOMAIN, TAG, 'clear resumable failed');
          }
          return result;
        }
      }
      // 跳过用户已忽略的文件：普通与重试模式均不再尝试，也不计入进度
      const activeEntries: FileBackupEntry[] = [];
      for (let index = 0; index < entries.length; index++) {
        const key: string = `${entries[index].sourceUri}\u0000${entries[index].relativePath}`;
        if (!ignoredKeys.has(key)) {
          activeEntries.push(entries[index]);
        }
      }
      entries = activeEntries;
      AppStorage.setOrCreate<number>(FileBackupKeys.TOTAL, entries.length);
      if (entries.length === 0) {
        if (scanErrors.length > 0) {
          result.error = Strings.text($r('app.string.backup_scan_failed').id);
          return result;
        }
        result.empty = true;
        BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_no_files').id);
        await FileBackupService.saveCompletion(context, account, 0, result.scanFailed);
        return result;
      }

      AppStorage.setOrCreate<string>(FileBackupKeys.STATUS, FileBackupStatus.UPLOADING);
      const ensuredDirs: Set<string> = new Set<string>();
      const failedDirs: Map<string, number> = new Map<string, number>();
      const usedPaths: Set<string> = new Set<string>();
      const verifier: BackupRemoteVerifier = new BackupRemoteVerifier();
      for (let index = 0; index < entries.length; index++) {
        if (FileBackupService.cancelled) {
          result.cancelled = true;
          break;
        }
        if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
          if (!await FileBackupService.waitForWifi(result)) {
            break;
          }
        }
        const entry: FileBackupEntry = entries[index];
        AppStorage.setOrCreate<string>(FileBackupKeys.LABEL, entry.relativePath);
        let remotePath: string = '';
        let skipped: boolean = false;
        let skipLevel: BackupVerifyLevel = BackupVerifyLevel.Size;
        try {
          const sourceRoot: string = sourceRoots.get(entry.sourceUri) ?? entry.sourceName;
          const targetPath: string =
            FileBackupService.remotePathOf(settings.destination, entry, sourceRoot);
          const recordedPath: string = await FileBackupRepository.findRemotePath(
            accountKey, entry.sourceUri, entry.relativePath);
          const sameLocation: boolean = recordedPath.length > 0 &&
            FileBackupService.parentOf(recordedPath) === FileBackupService.parentOf(targetPath);
          const localUnchanged: boolean = !forceReupload && recordedPath.length > 0 &&
            await FileBackupRepository.isUploaded(accountKey, entry.sourceUri,
              entry.relativePath, recordedPath, entry.size, entry.mtime);

          if (forceReupload) {
            if (sameLocation && recordedPath.length > 0) {
              // 复用本文件已记录的路径，允许覆盖自身
              remotePath = recordedPath;
            } else {
              // 换目标目录时先确认远端同名，避免覆盖无关文件（忽略 skip，强制实际上传）
              const forceDecision: FileRemoteDecision = await FileBackupService.decideRemotePath(
                account, targetPath, entry, usedPaths, verifier);
              remotePath = forceDecision.path;
            }
          } else if (localUnchanged && sameLocation) {
            const state: string = await verifier.check(account, recordedPath, entry.size);
            if (state === RemoteFileState.MISSING) {
              remotePath = recordedPath;
            } else if (state === RemoteFileState.DIFFERENT) {
              remotePath = await FileBackupService.conflictPath(account, targetPath,
                usedPaths, verifier);
            } else if (state === RemoteFileState.SAME) {
              skipped = true;
              remotePath = recordedPath;
            } else {
              // UNKNOWN：无法确认远端，按需重传，避免云端丢失后被永久跳过
              remotePath = recordedPath;
            }
          } else if (!localUnchanged && sameLocation) {
            // 本地已修改：覆盖该条目上次记录的路径（含冲突副本）
            remotePath = recordedPath;
          } else {
            const decision: FileRemoteDecision = await FileBackupService.decideRemotePath(
              account, targetPath, entry, usedPaths, verifier);
            remotePath = decision.path;
            skipped = decision.skip;
            if (skipped) {
              // decideRemotePath 仅在远端内容校验一致时返回 skip（checksum 已验证）
              skipLevel = BackupVerifyLevel.Checksum;
            }
          }
        } catch (decisionError) {
          if (FileBackupService.cancelled) {
            result.cancelled = true;
            break;
          }
          result.failed = result.failed + 1;
          const decisionText: string = decisionError instanceof Error
            ? ErrorMapper.toUserText(decisionError, $r('app.string.backup_remote_path_unknown').id) : Strings.text($r('app.string.backup_remote_path_unknown').id);
          hilog.warn(DOMAIN, TAG, 'resolve remote path failed %{public}s: %{public}s',
            entry.relativePath, decisionText);
          await FileBackupService.recordFailureSafe(accountKey, entry.sourceUri,
            entry.relativePath, '', decisionError, $r('app.string.backup_remote_path_unknown').id);
          FileBackupService.reportProgress(result);
          continue;
        }

        entry.remotePath = remotePath;
        const entryKey: string = `${entry.sourceUri}\u0000${entry.relativePath}`;
        const priorFailure: FileBackupFailure | undefined = failureByKey.get(entryKey);
        if (skipped) {
          const priorRequired: BackupVerifyLevel = priorFailure !== undefined
            ? BackupFailureClassifier.requiredLevelForFailure(
              priorFailure.reasonKind, priorFailure.requireChecksum)
            : BackupVerifyLevel.None;
          if (priorRequired > skipLevel) {
            // 之前的失败要求更高（Checksum），不能仅凭大小跳过
            skipped = false;
          } else {
            await FileBackupRepository.markUploaded(accountKey, entry.sourceUri, entry.relativePath,
              remotePath, entry.size, entry.mtime, skipLevel, Date.now());
            await FileBackupService.clearFailureSafe(accountKey, entry.sourceUri, entry.relativePath);
            result.skipped = result.skipped + 1;
            FileBackupService.reportProgress(result);
            continue;
          }
        }
        // 校验类失败：先核对远端内容，一致则不再重传（仅显式重试时执行）
        if (retryFailedOnly && priorFailure !== undefined && priorFailure.remotePath.length > 0 &&
          (BackupFailureClassifier.isVerifyKind(priorFailure.reasonKind) ||
            priorFailure.requireChecksum) &&
          FileBackupService.parentOf(priorFailure.remotePath) ===
            FileBackupService.parentOf(entry.remotePath)) {
          const snapshot: LocalFileSnapshot | null = FileBytesReader.snapshotOf(entry.uri);
          const verifySize: number = snapshot !== null ? snapshot.size : entry.size;
          const requiredLevel: BackupVerifyLevel =
            BackupFailureClassifier.requiredLevelForFailure(
              priorFailure.reasonKind, priorFailure.requireChecksum);
          const reverifyForceChecksum: boolean =
            requiredLevel === BackupVerifyLevel.Checksum;
          AppStorage.setOrCreate<string>(FileBackupKeys.LABEL,
            Strings.text($r('app.string.backup_status_reverifying').id));
          let verifiedLevel: BackupVerifyLevel = BackupVerifyLevel.None;
          let verified: boolean = false;
          try {
            let verifyMd5: string = '';
            let verifySha1: string = '';
            let verifyBytes: ArrayBuffer | null = null;
            if (verifySize > CHUNK_THRESHOLD) {
              const pair: FileHashPair = await CloudService.hashPairOfFile(entry.uri);
              verifyMd5 = pair.md5;
              verifySha1 = pair.sha1;
            } else {
              verifyBytes = FileBytesReader.read(entry.uri, MAX_IN_MEMORY_BYTES);
              verifyMd5 = await CloudService.md5Hex(verifyBytes);
            }
            verifiedLevel =
              await CloudService.verifyUploaded(account, priorFailure.remotePath, verifySize,
                verifyMd5, verifySha1, verifyBytes, reverifyForceChecksum,
                (): boolean => FileBackupService.cancelled, reverifyForceChecksum);
            verified = true;
          } catch (verifyError) {
            if (verifyError instanceof UploadCanceledError || FileBackupService.cancelled) {
              result.cancelled = true;
              break;
            }
            // 校验不通过（内容不一致/远端不可用）：继续走正常上传
          }
          if (verified && verifiedLevel >= requiredLevel) {
            entry.size = verifySize;
            entry.remotePath = priorFailure.remotePath;
            if (snapshot !== null) {
              entry.mtime = snapshot.mtime;
            }
            // 写库错误交由外层 catch 记录失败，不在这里吞掉
            await FileBackupRepository.markUploaded(accountKey, entry.sourceUri,
              entry.relativePath, priorFailure.remotePath, entry.size, entry.mtime,
              verifiedLevel, Date.now());
            verifier.noteUploaded(priorFailure.remotePath, entry.size);
            await FileBackupService.clearFailureSafe(accountKey, entry.sourceUri, entry.relativePath);
            try {
              await TransferStore.removeUploadSession(context,
                TransferStore.uploadKey(accountKey, priorFailure.remotePath, entry.size,
                  entry.mtime));
            } catch (sessionError) {
              // 旧分块会话清理失败不影响重新校验结果
            }
            result.skipped = result.skipped + 1;
            FileBackupService.reportProgress(result);
            continue;
          }
        }
        const parent: string = FileBackupService.parentOf(entry.remotePath);
        if (parent.length > 0 && !ensuredDirs.has(parent)) {
          const failedAttempts: number = failedDirs.get(parent) ?? 0;
          if (failedAttempts >= 2) {
            result.failed = result.failed + 1;
            await FileBackupService.recordFailureSafe(accountKey, entry.sourceUri,
              entry.relativePath, entry.remotePath, new Error('Remote folder creation failed'),
              $r('app.string.backup_remote_dir_failed').id,
              BackupFailureKind.RemoteUnavailable);
            FileBackupService.reportProgress(result);
            continue;
          }
          try {
            await FileBackupService.ensureRemoteFolder(account, parent);
            ensuredDirs.add(parent);
            failedDirs.delete(parent);
          } catch (folderError) {
            if (FileBackupService.cancelled) {
              result.cancelled = true;
              break;
            }
            failedDirs.set(parent, failedAttempts + 1);
            result.failed = result.failed + 1;
            const folderText: string = folderError instanceof Error
              ? folderError.message : Strings.text($r('app.string.backup_remote_dir_failed').id);
            hilog.warn(DOMAIN, TAG, 'ensure folder failed dir=%{public}s: %{public}s',
              parent, folderText);
            await FileBackupService.recordFailureSafe(accountKey, entry.sourceUri,
              entry.relativePath, entry.remotePath, folderError,
              $r('app.string.backup_remote_dir_failed').id,
              BackupFailureKind.RemoteUnavailable);
            FileBackupService.reportProgress(result);
            continue;
          }
        }
        if (FileBackupService.cancelled) {
          result.cancelled = true;
          break;
        }
        let retryRequired: BackupVerifyLevel = BackupVerifyLevel.None;
        try {
          let uploadSucceeded: boolean = false;
          let outcome: BackupUploadOutcome = new BackupUploadOutcome();
          let verifyRetried: boolean = false;
          while (true) {
            if (FileBackupService.cancelled) {
              result.cancelled = true;
              break;
            }
            if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
              if (!await FileBackupService.waitForWifi(result)) {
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
                outcome = await FileBackupService.uploadEntry(account, entry, context,
                  FileBackupService.uploadControl,
                  (uploadedBytes: number, totalBytes: number): void => {
                    if (totalBytes > 0) {
                      const percent: number = Math.min(100,
                        Math.floor(uploadedBytes * 100 / totalBytes));
                      AppStorage.setOrCreate<string>(FileBackupKeys.LABEL,
                        `${entry.relativePath} · ${percent}%`);
                    }
                  }, requireChecksum);
                uploadSucceeded = true;
                break;
            } catch (uploadError) {
              if (uploadError instanceof UploadCanceledError ||
                FileBackupService.cancelled) {
                result.cancelled = true;
                break;
              }
              if (settings.wifiOnly && !BackupNetwork.defaultIsAllowedNetwork()) {
                if (!await FileBackupService.waitForWifi(result)) {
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
              throw uploadError instanceof Error ? uploadError : new Error('File upload failed');
            }
          }
          if (result.cancelled) {
            break;
          }
          if (uploadSucceeded) {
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
            // 以实际上传大小/快照时间写历史，避免扫描后文件变化导致下次重复上传
            entry.size = outcome.uploadedSize;
            if (outcome.modifiedMs > 0) {
              entry.mtime = outcome.modifiedMs;
            }
            try {
              await FileBackupRepository.markUploaded(accountKey, entry.sourceUri,
                entry.relativePath, entry.remotePath, entry.size, entry.mtime,
                outcome.verifyLevel, Date.now());
              verifier.noteUploaded(entry.remotePath, entry.size);
            } catch (markError) {
              hilog.error(DOMAIN, TAG, 'mark uploaded failed path=%{public}s: %{public}s',
                entry.relativePath, markError instanceof Error ? markError.message : 'unknown');
              throw markError instanceof Error ? markError : new Error('Failed to record upload history');
            }
            result.uploaded = result.uploaded + 1;
            if (outcome.degraded) {
              result.verifyDegraded = result.verifyDegraded + 1;
            }
            await FileBackupService.clearFailureSafe(accountKey, entry.sourceUri,
              entry.relativePath);
          }
        } catch (uploadError) {
          if (uploadError instanceof UploadCanceledError ||
            FileBackupService.cancelled) {
            result.cancelled = true;
            break;
          }
          result.failed = result.failed + 1;
          const failureText: string = ErrorMapper.toUserText(uploadError, $r('app.string.backup_upload_failed').id);
          hilog.warn(DOMAIN, TAG, 'upload failed %{public}s: %{public}s', entry.relativePath,
            failureText);
          const checksumUnavailable: boolean = uploadError instanceof BackupVerifyError &&
            uploadError.issue === BackupVerifyIssue.ChecksumUnsupported;
          const needChecksum: boolean = !checksumUnavailable &&
            (retryRequired === BackupVerifyLevel.Checksum ||
              (priorFailure !== undefined && priorFailure.requireChecksum));
          await FileBackupService.recordFailureSafe(accountKey, entry.sourceUri,
            entry.relativePath, entry.remotePath, uploadError,
            $r('app.string.backup_upload_failed').id, null, needChecksum, checksumUnavailable);        }
        FileBackupService.reportProgress(result);
        if (result.cancelled) {
          break;
        }
      }

      if (result.error.length === 0 && !result.cancelled) {
        await FileBackupService.saveCompletion(context, account, result.scanned, result.scanFailed);
      }
      return result;
    } catch (error) {
      if (error instanceof UploadCanceledError) {
        result.cancelled = true;
      } else {
        result.error = ErrorMapper.toUserText(error, $r('app.string.backup_failed_files').id);
      }
      return result;
    } finally {
      await FileBackupService.persistRunProgress(context, account, result, runStarted);
      if (networkRetained) {
        BackupNetwork.release();
      }
      if (taskRetained) {
        await BackupTaskKeeper.release(context);
      }
      FileBackupService.running = false;
      FileBackupService.runContext = null;
      FileBackupService.runningAccountKey = '';
      FileBackupService.uploadControl = null;
      FileBackupService.cancelled = false;
      AppStorage.setOrCreate<boolean>(FileBackupKeys.RUNNING, false);
      AppStorage.setOrCreate<boolean>(FileBackupKeys.STOPPING, false);
      AppStorage.setOrCreate<string>(FileBackupKeys.STATUS, result.error.length > 0
        ? FileBackupStatus.ERROR
        : (result.cancelled ? FileBackupStatus.CANCELLED : FileBackupStatus.IDLE));
      AppStorage.setOrCreate<string>(FileBackupKeys.ERROR, result.error);
      if (result.error.length > 0) {
        BackupLabelStore.setRaw(FileBackupKeys.LABEL, result.error);
      } else if (result.cancelled) {
        BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_stopped').id);
      } else if (runStarted && !result.empty) {
        if (result.scanFailed > 0) {
          BackupLabelStore.setPlural(FileBackupKeys.LABEL,
            $r('app.plural.backup_status_completed_with_errors').id, result.scanFailed);
        } else {
          BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_completed').id);
        }
      } else if (!runStarted) {
        BackupLabelStore.setRaw(FileBackupKeys.LABEL, '');
      }
      const resolve: (() => void) | null = FileBackupService.idleResolve;
      FileBackupService.idleResolve = null;
      FileBackupService.idlePromise = null;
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
      return await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
        target.lastRunResumable = true;
      });
    } catch (error) {
      return false;
    }
  }

  /** 记录本次中断进度，供下次进入备份页展示 */
  private static async persistRunProgress(context: common.UIAbilityContext,
    account: CloudAccount, result: FileBackupResult, runStarted: boolean): Promise<void> {
    if (!runStarted) {
      return;
    }
    const total: number = AppStorage.get<number>(FileBackupKeys.TOTAL) ?? result.scanned;
    const done: number = result.uploaded + result.skipped + result.failed;
    const pending: boolean = total > 0 && done < total;
    const now: number = Date.now();
    const stoppedAt: number = (result.cancelled || (result.error.length > 0 && pending)) ? now : 0;
    try {
      await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
        target.lastRunDone = done;
        target.lastRunTotal = total;
        target.lastRunStoppedAt = stoppedAt;
        // 本轮已结束统一清除续跑标志；仅进程被杀（finally 未执行）才保留为 true
        target.lastRunResumable = false;
        target.lastScanFailed = result.scanFailed;
        if (result.cancelled || result.error.length > 0) {
          // 用户停止或出错后推进节流，避免下一次回前台立即重跑
          target.lastCheckedAt = now;
        }
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'persist run progress failed');
    }
  }

  /** 更新上传阶段进度 */
  private static reportProgress(result: FileBackupResult): void {
    const processed: number = result.uploaded + result.skipped + result.failed;
    AppStorage.setOrCreate<number>(FileBackupKeys.PROCESSED, processed);
    AppStorage.setOrCreate<number>(FileBackupKeys.SUCCESS, result.uploaded);
    AppStorage.setOrCreate<number>(FileBackupKeys.SKIPPED, result.skipped);
    AppStorage.setOrCreate<number>(FileBackupKeys.FAILED, result.failed);
  }

  /** 记录完成时间与扫描数量，保留运行期间用户修改的其他设置 */
  private static async saveCompletion(context: common.Context, account: CloudAccount,
    fileCount: number, scanFailed: number): Promise<void> {
    const now: number = Date.now();
    await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
      target.lastBackupAt = now;
      target.lastFileCount = fileCount;
      target.lastScanFailed = scanFailed;
      // 失败项交由页面“重试失败项”处理，自动检查始终按节流推进
      target.lastCheckedAt = now;
      target.lastRunStoppedAt = 0;
      target.lastRunResumable = false;
    });
  }

  /** 记录失败项（失败不影响主流程）；保存分类供页面展示 */
  private static async recordFailureSafe(accountKey: string, sourceUri: string,
    relativePath: string, remotePath: string, error: Object, fallbackResId: number,
    explicitKind: BackupFailureKind | null = null,
    requireChecksum: boolean = false, dropChecksumRequirement: boolean = false): Promise<void> {
    try {
      const kind: BackupFailureKind = explicitKind !== null
        ? explicitKind
        : BackupFailureClassifier.classify(error);
      const text: string = ErrorMapper.toUserText(error, fallbackResId);
      await FileBackupRepository.recordFailure(accountKey, sourceUri, relativePath,
        kind, remotePath, text, requireChecksum, dropChecksumRequirement);
    } catch (recordError) {
      hilog.warn(DOMAIN, TAG, 'record failure failed: %{public}s',
        recordError instanceof Error ? recordError.message : 'unknown');
    }
  }

  /** 读取忽略列表（失败不影响主流程） */
  private static async ignoredKeysSafe(accountKey: string): Promise<Set<string>> {
    try {
      return await FileBackupRepository.listIgnoredKeys(accountKey);
    } catch (error) {
      return new Set<string>();
    }
  }

  /** 清除失败项（失败不影响主流程） */
  private static async clearFailureSafe(accountKey: string, sourceUri: string,
    relativePath: string): Promise<void> {
    try {
      await FileBackupRepository.clearFailure(accountKey, sourceUri, relativePath);
    } catch (clearError) {
      hilog.warn(DOMAIN, TAG, 'clear failure failed: %{public}s',
        clearError instanceof Error ? clearError.message : 'unknown');
    }
  }

  /** 激活并校验源授权 */
  private static async activateSources(sources: FileBackupSource[]): Promise<FileBackupSource[]> {
    const valid: FileBackupSource[] = [];
    for (let index = 0; index < sources.length; index++) {
      const source: FileBackupSource = sources[index];
      const policies: fileShare.PolicyInfo[] = [{
        uri: source.uri,
        operationMode: fileShare.OperationMode.READ_MODE
      }];
      try {
        await fileShare.activatePermission(policies);
      } catch (activateError) {
        // 已激活或激活失败时继续用 check 判断
      }
      try {
        const states: boolean[] = await fileShare.checkPersistentPermission(policies);
        if (states.length > 0 && states[0]) {
          valid.push(source);
        }
        // 明确返回 false 才视为授权失效（被移除）
      } catch (checkError) {
        // 检查异常多为系统临时错误，保留该源，交由扫描阶段暴露真实错误
        valid.push(source);
      }
    }
    return valid;
  }

  /**
   * 递归扫描目录。
   * 子项 URI 始终由父级授权 URI 通过 addSegment 生成，路径仅用于加速列举与 stat 兜底，
   * 避免跨进程/特殊设备上纯路径访问不被持久授权覆盖而漏备子目录。
   */
  private static async scanFolder(folderUri: string, folderPath: string, relativeDir: string,
    source: FileBackupSource, includeHidden: boolean, output: FileBackupEntry[],
    depth: number, scanErrors: string[], stats: FileScanStats): Promise<void> {
    if (FileBackupService.cancelled) {
      return;
    }
    if (output.length >= MAX_SCAN_ENTRIES) {
      return;
    }
    if (depth > MAX_DEPTH) {
      // 超深目录不静默丢弃，记录为读取失败以便上层提示
      stats.failed = stats.failed + 1;
      if (scanErrors.length < 20) {
        const where: string = relativeDir.length > 0 ? relativeDir : source.name;
        scanErrors.push(`${where}: folder depth limit exceeded`);
      }
      return;
    }
    let currentPath: string = folderPath;
    if (currentPath.length === 0) {
      try {
        currentPath = new fileUri.FileUri(folderUri).path;
      } catch (pathError) {
        currentPath = '';
        hilog.warn(DOMAIN, TAG, 'scan FileUri.path failed: %{public}s',
          pathError instanceof Error ? pathError.message : 'unknown');
      }
    }
    let names: string[] = [];
    let usePath: boolean = false;
    if (currentPath.length > 0) {
      try {
        names = await fileIo.listFile(currentPath);
        usePath = true;
      } catch (pathListError) {
        hilog.warn(DOMAIN, TAG, 'scan list path failed: %{public}s relative=%{public}s',
          pathListError instanceof Error ? pathListError.message : 'unknown', relativeDir);
      }
    }
    if (!usePath) {
      try {
        names = await fileIo.listFile(folderUri);
      } catch (uriError) {
        const message: string = uriError instanceof Error ? uriError.message : 'unknown';
        hilog.error(DOMAIN, TAG, 'scan list uri failed: %{public}s relative=%{public}s',
          message, relativeDir);
        stats.failed = stats.failed + 1;
        if (scanErrors.length < 20) {
          const where: string = relativeDir.length > 0 ? relativeDir : source.name;
          scanErrors.push(`${where}: ${message}`);
        }
        return;
      }
    }
    for (let index = 0; index < names.length; index++) {
      if (FileBackupService.cancelled) {
        return;
      }
      if (output.length >= MAX_SCAN_ENTRIES) {
        stats.failed = stats.failed + 1;
        if (scanErrors.length < 20) {
          scanErrors.push('scan entry limit exceeded');
        }
        return;
      }
      const name: string = names[index];
      if (!includeHidden && name.startsWith('.')) {
        continue;
      }
      let childUri: string = '';
      try {
        // 始终以授权 URI 生成子项 URI（递归保持 URI 链）
        childUri = new fileUri.FileUri(folderUri).addSegment(name).toString();
      } catch (uriBuildError) {
        // 构造子项 URI 失败时跳过该项，避免整轮扫描中断
        const message: string = uriBuildError instanceof Error
          ? uriBuildError.message : 'unknown';
        hilog.warn(DOMAIN, TAG, 'scan build child uri failed: %{public}s', message);
        stats.failed = stats.failed + 1;
        if (scanErrors.length < 20) {
          const where: string = relativeDir.length > 0 ? relativeDir : source.name;
          scanErrors.push(`${where}/${name}: ${message}`);
        }
        continue;
      }
      const childPath: string = usePath
        ? FileBackupService.joinPath(currentPath, name) : '';
      const relativePath: string = relativeDir.length > 0 ? `${relativeDir}/${name}` : name;
      let stat: fileIo.Stat;
      try {
        stat = await FileBackupService.statOf(childUri, childPath);
      } catch (statError) {
        const message: string = statError instanceof Error ? statError.message : 'unknown';
        if (output.length === 0) {
          hilog.warn(DOMAIN, TAG, 'scan stat failed: %{public}s error=%{public}s depth=%{public}d',
            childUri, message, depth);
        }
        stats.failed = stats.failed + 1;
        if (scanErrors.length < 20) {
          scanErrors.push(`${relativePath}: ${message}`);
        }
        continue;
      }
      if (stat.isDirectory()) {
        await FileBackupService.scanFolder(childUri, childPath, relativePath, source,
          includeHidden, output, depth + 1, scanErrors, stats);
      } else if (stat.isFile()) {
        output.push({
          uri: childUri,
          relativePath: relativePath,
          remotePath: '',
          size: stat.size,
          mtime: stat.mtime,
          sourceUri: source.uri,
          sourceName: source.name
        });
        if (output.length % SCAN_REPORT_STEP === 0) {
          AppStorage.setOrCreate<number>(FileBackupKeys.SCANNED, output.length);
        }
      }
    }
  }

  /** stat 优先用 URI（授权更可靠），失败再回退路径 */
  private static async statOf(uri: string, path: string): Promise<fileIo.Stat> {
    try {
      return await fileIo.stat(uri);
    } catch (uriStatError) {
      if (path.length > 0) {
        return await fileIo.stat(path);
      }
      throw uriStatError instanceof Error ? uriStatError : new Error('stat failed');
    }
  }

  /** 拼接本地路径 */
  private static joinPath(parent: string, name: string): string {
    return parent.endsWith('/') ? `${parent}${name}` : `${parent}/${name}`;
  }

  /** 计算远端路径：目标目录/源根目录/相对路径 */
  private static remotePathOf(destination: string, entry: FileBackupEntry,
    sourceRoot: string): string {
    const parts: string[] = [];
    const dir: string = normalizeFileBackupDestination(destination);
    if (dir.length > 0) {
      parts.push(dir);
    }
    parts.push(sourceRoot);
    if (entry.relativePath.length > 0) {
      parts.push(entry.relativePath);
    }
    return parts.join('/');
  }

  /** 新位置或无历史：先比对远端同名内容，一致则跳过，否则决定上传路径 */
  private static async decideRemotePath(account: CloudAccount, basePath: string,
    entry: FileBackupEntry, usedPaths: Set<string>,
    verifier: BackupRemoteVerifier): Promise<FileRemoteDecision> {
    const decision: FileRemoteDecision = new FileRemoteDecision();
    let state: string = await verifier.check(account, basePath, entry.size);
    if (state === RemoteFileState.UNKNOWN) {
      // 列举瞬时失败：再探测一次再决定，降低把“暂时无法确认”当作冲突副本的概率
      state = await verifier.check(account, basePath, entry.size);
    }
    // 探测失败（UNKNOWN）时按冲突处理，绝不使用原文件名覆盖远端
    let conflict: boolean = state === RemoteFileState.DIFFERENT ||
      state === RemoteFileState.UNKNOWN;
    if (state === RemoteFileState.SAME) {
      let differs: boolean | null = await verifier.contentDiffers(account, basePath, entry.uri);
      if (differs === null) {
        // checksum 瞬时不可用：再比对一次再判定（capability=NO 时 contentDiffers 立即返回 null，代价小）
        differs = await verifier.contentDiffers(account, basePath, entry.uri);
      }
      // 只有明确相同才跳过；不同或无法校验（null）都另存冲突副本
      if (differs === false) {
        decision.path = basePath;
        decision.skip = true;
        return decision;
      }
      conflict = true;
    }
    if (conflict) {
      decision.path = await FileBackupService.conflictPath(account, basePath, usedPaths, verifier);
    } else {
      usedPaths.add(basePath);
      decision.path = basePath;
    }
    return decision;
  }

  /** 云端同名但内容不同：生成「名称 (冲突 N).ext」路径 */
  private static async conflictPath(account: CloudAccount, basePath: string,
    usedPaths: Set<string>, verifier: BackupRemoteVerifier): Promise<string> {
    const dir: string = FileBackupService.parentOf(basePath);
    const name: string = FileBackupService.fileNameOf(basePath);
    // 目录级无法列举时不做无意义的递增猜测，直接失败跳过，避免覆盖既有文件
    if (!await verifier.listAvailable(account, dir)) {
      throw new Error('Remote folder temporarily unavailable; skipped to avoid overwrite');
    }
    let counter: number = 1;
    while (counter <= 1000) {
      const candidateName: string = numberedConflictName(name, counter);
      const candidate: string = dir.length > 0 ? `${dir}/${candidateName}` : candidateName;
      if (!usedPaths.has(candidate)) {
        const exists: boolean | null = await verifier.nameExists(account, dir, candidateName);
        // 仅在明确不存在时采用；存在或无法确认（null）继续递增，绝不覆盖
        if (exists === false) {
          usedPaths.add(candidate);
          return candidate;
        }
      }
      counter = counter + 1;
    }
    // 极端情况下不再回退到原路径，避免覆盖远端原文件
    throw new Error('Cannot generate a conflict copy name; upload aborted to avoid overwrite');
  }

  /** 路径文件名 */
  private static fileNameOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index >= 0 ? path.substring(index + 1) : path;
  }

  /**
   * 解析每个源的唯一远端根目录名。
   * 正常情况下添加源时已保证名称唯一；此处在运行前兜底旧数据/外部导入的同名源。
   */
  private static async resolveSourceRoots(context: common.Context, account: CloudAccount,
    settings: FileBackupSettings, sources: FileBackupSource[]): Promise<Map<string, string>> {
    const roots: Map<string, string> = new Map<string, string>();
    const used: Set<string> = new Set<string>();
    const reserved: Set<string> = new Set<string>();
    let changed: boolean = false;
    for (let index = 0; index < sources.length; index++) {
      const name: string = sources[index].name.trim();
      reserved.add(name.length > 0 ? name : 'Folder');
    }
    for (let index = 0; index < sources.length; index++) {
      const source: FileBackupSource = sources[index];
      if (roots.has(source.uri)) {
        continue;
      }
      const base: string = source.name.trim().length > 0 ? source.name.trim() : 'Folder';
      let candidate: string = base;
      let counter: number = 2;
      while (used.has(candidate) || (candidate !== base && reserved.has(candidate))) {
        candidate = `${base} (${counter})`;
        counter = counter + 1;
      }
      used.add(candidate);
      roots.set(source.uri, candidate);
      if (candidate !== source.name) {
        changed = true;
      }
    }
    if (!changed) {
      return roots;
    }
    try {
      await FileBackupStore.update(context, account, (target: FileBackupSettings): void => {
        for (let index = 0; index < target.sources.length; index++) {
          const resolved: string | undefined = roots.get(target.sources[index].uri);
          if (resolved !== undefined) {
            target.sources[index].name = resolved;
          }
        }
      });
      for (let index = 0; index < settings.sources.length; index++) {
        const resolved: string | undefined = roots.get(settings.sources[index].uri);
        if (resolved !== undefined) {
          settings.sources[index].name = resolved;
        }
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'resolve source roots save failed: %{public}s',
        error instanceof Error ? error.message : 'unknown');
    }
    return roots;
  }

  /** 上传单个文件；返回实际上传大小、快照时间与校验等级 */
  private static async uploadEntry(account: CloudAccount, entry: FileBackupEntry,
    context: common.UIAbilityContext, control: UploadControl | null,
    onProgress: (uploadedBytes: number, totalBytes: number) => void,
    requireChecksum: boolean = false): Promise<BackupUploadOutcome> {
    const outcome: BackupUploadOutcome = new BackupUploadOutcome();
    const before: LocalFileSnapshot | null = FileBytesReader.snapshotOf(entry.uri);
    // 以当前实际大小为准：扫描后文件可能变化，不能再用旧大小切片，避免截断
    let actualSize: number = before !== null ? before.size : FileBytesReader.sizeOf(entry.uri);
    if (actualSize < 0) {
      // 无法读取当前大小时回退扫描大小，不能因此判失败
      actualSize = entry.size;
    }
    if (before !== null) {
      outcome.modifiedMs = before.mtime;
      entry.mtime = before.mtime;
    }
    if (actualSize > CHUNK_THRESHOLD) {
      const level: BackupVerifyLevel =
        await CloudService.chunkedUploadFile(account, entry.remotePath, entry.uri,
          actualSize, context, onProgress, (text: string): void => {
            AppStorage.setOrCreate<string>(FileBackupKeys.LABEL, text);
          }, control, requireChecksum);
      outcome.uploadedSize = actualSize;
      outcome.verifyLevel = level;
      outcome.degraded = level < BackupVerifyLevel.Checksum;
    } else {
      const bytes: ArrayBuffer = FileBytesReader.read(entry.uri, MAX_IN_MEMORY_BYTES);
      const md5: string = await CloudService.md5Hex(bytes);
      await CloudService.uploadFile(account, entry.remotePath, bytes, '', `MD5:${md5}`, control, 1,
        CloudService.localMtimeSeconds(entry.uri));
      const level: BackupVerifyLevel =
        await CloudService.verifyUploaded(account, entry.remotePath, bytes.byteLength, md5, '', bytes,
          true, (): boolean => control !== null && control.isCanceled(), requireChecksum);
      onProgress(bytes.byteLength, bytes.byteLength);
      outcome.uploadedSize = bytes.byteLength;
      outcome.verifyLevel = level;
      outcome.degraded = level < BackupVerifyLevel.Checksum;
    }
    const after: LocalFileSnapshot | null = FileBytesReader.snapshotOf(entry.uri);
    if (before !== null && after !== null &&
      (before.size !== after.size || before.mtime !== after.mtime)) {
      // 上传内容是开始时的快照；历史记录使用 before 元数据，下次备份会识别变化并重传
      hilog.warn(DOMAIN, TAG, 'file changed during upload %{public}s before=%{public}d/%{public}d after=%{public}d/%{public}d',
        entry.relativePath, before.size, before.mtime, after.size, after.mtime);
    }
    return outcome;
  }

  /** 逐级创建远端目录（已存在时忽略） */
  private static async ensureRemoteFolder(account: CloudAccount, dir: string): Promise<void> {
    const parts: string[] = dir.split('/');
    let current: string = '';
    for (let index = 0; index < parts.length; index++) {
      if (FileBackupService.cancelled) {
        throw new UploadCanceledError();
      }
      const part: string = parts[index].trim();
      if (part.length === 0) {
        continue;
      }
      current = current.length > 0 ? `${current}/${part}` : part;
      await CloudService.ensureFolder(account, current);
    }
  }

  /** 等待默认网络切回 Wi-Fi；取消时返回 false */
  private static async waitForWifi(result: FileBackupResult): Promise<boolean> {
    const restored: boolean = await BackupNetwork.waitForWifi(
      (): boolean => FileBackupService.cancelled,
      (): void => {
        BackupLabelStore.setText(FileBackupKeys.LABEL, $r('app.string.backup_status_paused_wifi').id);
      });
    if (!restored) {
      result.cancelled = true;
    }
    return restored;
  }

  /** 路径父目录 */
  private static parentOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index > 0 ? path.substring(0, index) : '';
  }
}
