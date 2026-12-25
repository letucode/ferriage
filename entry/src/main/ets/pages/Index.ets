import { UiFeedback } from '../common/UiFeedback';
import { CapabilityStore } from '../service/CapabilityStore';
/**
 * 应用根页面。
 * 负责：启动时恢复多账号列表 → 始终进入主界面（无当前账号时为游客态）；
 * 通过 Navigation 管理设置页、关于页与登录页路由；背景固定为纯白色。
 */

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  CloudAccount,
  ROUTE_ABOUT,
  ROUTE_ACCOUNT_CACHE,
  ROUTE_ACCOUNT_DETAIL,
  ROUTE_ACCOUNTS,
  ROUTE_APP_LOCK,
  ROUTE_CONTACT_BACKUP,
  ROUTE_DIAGNOSTICS,
  ROUTE_FILE_BACKUP,
  ROUTE_KEEP_SCREEN,
  ROUTE_LANGUAGE,
  ROUTE_LICENSES,
  ROUTE_LOGIN,
  ROUTE_MEDIA_CAPABILITIES,
  ROUTE_NAVIGATION,
  ROUTE_PHOTO_BACKUP,
  ROUTE_PRIVACY_POLICY,
  ROUTE_THEME,
  ROUTE_TRASH,
  ROUTE_USER_AGREEMENT,
  createEmptyAccount
} from '../model/Models';
import { LegalDocKind } from '../model/LegalDocument';
import { AccountSnapshot, AccountStore } from '../service/AccountStore';
import { AccountCacheService } from '../service/AccountCacheService';
import { AccountHealthService } from '../service/AccountHealthService';
import { MetadataRepository } from '../service/MetadataRepository';
import { AppCacheService } from '../service/AppCacheService';
import { AppLockService, AppLockSettings } from '../service/AppLockService';
import { AppearanceService } from '../service/AppearanceService';
import { DisplaySettingsService } from '../service/DisplaySettingsService';
import { ContactBackupStore } from '../service/ContactBackupStore';
import { ContactBackupService } from '../service/ContactBackupService';
import { PhotoBackupService } from '../service/PhotoBackupService';
import { FileBackupRepository } from '../service/FileBackupRepository';
import { TransferStore } from '../service/TransferStore';
import { FileBackupService } from '../service/FileBackupService';
import { FileBackupStore } from '../service/FileBackupStore';
import { PhotoBackupRepository } from '../service/PhotoBackupRepository';
import { PhotoBackupStore } from '../service/PhotoBackupStore';
import { AppTheme } from '../common/Theme';
import { BackCoordinator } from '../common/BackCoordinator';
import { PageMotion } from '../common/Motion';
import { BackupCoordinator, BackupRunningInfo } from '../common/BackupCoordinator';
import { AboutView } from '../view/AboutView';
import { ContactBackupView } from '../view/ContactBackupView';
import { DiagnosticsView } from '../view/DiagnosticsView';
import { FileBackupView } from '../view/FileBackupView';
import { MediaCapabilitiesView } from '../view/MediaCapabilitiesView';
import { LegalDocumentView } from '../view/LegalDocumentView';
import { LicensesView } from '../view/LicensesView';
import { LoginView } from '../view/LoginView';
import { MainView } from '../view/MainView';
import { PhotoBackupView } from '../view/PhotoBackupView';
import { TrashView } from '../view/TrashView';
import { AppLockSettingsView } from '../view/components/settings/AppLockSettingsView';
import { AccountDetailView } from '../view/components/settings/AccountDetailView';
import { AccountCacheView } from '../view/components/settings/AccountCacheView';
import { MoreAccountsView } from '../view/components/settings/MoreAccountsView';
import { NavigationTabsView } from '../view/components/settings/NavigationTabsView';
import { OptionSelectView } from '../view/components/settings/OptionSelectView';
import { LockScreen } from '../view/components/LockScreen';
import { GlobalPreviewHost } from '../view/components/preview/GlobalPreviewHost';
import { PreviewLauncher } from '../view/components/preview/PreviewLauncher';
import { Strings } from '../common/Strings';

/** 全屏白色背景层 */
@Component
struct AmbientBackground {
  build() {
    Column() {
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBackground)
  }
}

/** 根页面 */
@Entry
@Component
struct Index {
  /** 当前账号（空账号表示游客态） */
  @State current: CloudAccount = createEmptyAccount();
  /** 已保存的全部账号 */
  @State accounts: CloudAccount[] = [];
  /** 本地账号恢复完成标记 */
  @State ready: boolean = false;
  /** 是否显示应用锁 */
  @State locked: boolean = false;
  /** 锁屏是否显示指纹解锁入口 */
  @StorageProp('appLockFingerprint') lockFingerprint: boolean = false;
  /** 锁屏是否显示人脸解锁入口 */
  @StorageProp('appLockFace') lockFace: boolean = false;
  /** 后台返回时由 EntryAbility 置位 */
  @StorageProp('appLocked') appLocked: boolean = false;
  /** 应用锁是否开启，用于忽略后台标记 */
  @StorageProp('appLockEnabled') lockEnabled: boolean = false;
  /** 切换账号时是否正在等待备份停止 */
  @State switching: boolean = false;
  /** 切换账号等待期间的提示文案 */
  @State switchNotice: string = '';
  /** 当前账号 id，空串表示游客态 */
  private currentId: string = '';
  /** 账号详情/缓存路由当前指向的账号 id */
  @State accountDetailId: string = '';
  /** 后台停止其他账号备份的任务链，避免并发停止相互覆盖 */
  private backupStopTask: Promise<void> = Promise.resolve();
  /** 页面路由栈 */
  private pathStack: NavPathStack = new NavPathStack();
  /** 宽限期到期后关闭预览的定时器；短时返回时取消 */
  private previewCloseTimer: number = -1;
  /** EnterAbility 发出后台事件：宽限期内保留预览，到期后再关闭 */
  private backgroundListener = (): void => {
    hilog.info(0x0000, 'NxtCloudUI', 'background event received');
    if (AppStorage.get<boolean>('appLockEnabled') !== true) {
      return;
    }
    if (this.previewCloseTimer !== -1) {
      clearTimeout(this.previewCloseTimer);
      this.previewCloseTimer = -1;
    }
    this.previewCloseTimer = setTimeout(() => {
      this.previewCloseTimer = -1;
      PreviewLauncher.requestClose();
    }, AppLockService.BACKGROUND_GRACE_MS);
  };

  /** 当前是否需要显示应用锁（用于锁定时禁用底层交互） */
  private isLockVisible(): boolean {
    return this.locked || (this.appLocked && this.lockEnabled);
  }

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      host.eventHub.on('appBackgrounded', this.backgroundListener);
    }
    AccountStore.setMutationListener((id: string, account: CloudAccount): void => {
      this.replaceAccountInMemory(id, account);
    });
    if (host !== undefined) {
      MetadataRepository.open(host).catch((): void => {});
    }
    this.restoreAccounts();
  }

  /** 页面回到前台时决定是否上锁；短暂返回（宽限期内）跳过锁定 */
  onPageShow(): void {
    // 回前台即取消宽限期到期关闭预览的定时器，保留短时返回的预览
    if (this.previewCloseTimer !== -1) {
      clearTimeout(this.previewCloseTimer);
      this.previewCloseTimer = -1;
    }
    const appLocked: boolean = AppStorage.get<boolean>('appLocked') === true;
    const lockEnabled: boolean = AppStorage.get<boolean>('appLockEnabled') === true;
    const bgAt: number = AppStorage.get<number>('appBackgroundAtUptime') ?? 0;
    const now: number = AppLockService.uptimeNowMs();
    const shortReturn: boolean = bgAt > 0 && now >= bgAt &&
      (now - bgAt) < AppLockService.BACKGROUND_GRACE_MS;
    AppStorage.setOrCreate<number>('appBackgroundAtUptime', 0);
    if (!lockEnabled) {
      // 应用锁已关闭：清除可能残留的后台锁定标记
      if (appLocked) {
        AppStorage.setOrCreate<boolean>('appLocked', false);
      }
      return;
    }
    // 本就未解锁（锁定态切后台）：保持锁定
    if (this.locked) {
      return;
    }
    if (!appLocked) {
      return;
    }
    if (shortReturn) {
      // 宽限期内返回：不上锁，并清除后台加锁意图
      AppStorage.setOrCreate<boolean>('appLocked', false);
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) {
        AppLockService.setPendingLockSync(host, false);
      }
      return;
    }
    // 回到前台立即关闭可能残留的预览覆盖层，确保锁屏不被遮挡
    PreviewLauncher.requestClose();
    const hideSeq: number = AppStorage.get<number>('previewHardHideSeq') ?? 0;
    AppStorage.setOrCreate<number>('previewHardHideSeq', hideSeq + 1);
    this.locked = true;
  }

  aboutToDisappear(): void {
    if (this.previewCloseTimer !== -1) {
      clearTimeout(this.previewCloseTimer);
      this.previewCloseTimer = -1;
    }
    AccountStore.setMutationListener(null);
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      host.eventHub.off('appBackgrounded', this.backgroundListener);
    }
  }

  /** 返回键：锁屏优先拦截；预览覆盖层由 onWillDismiss 自行分层处理 */
  onBackPress(): boolean {
    if (this.locked || (this.appLocked && this.lockEnabled)) {
      return true;
    }
    // 账号切换遮罩期间拦截返回，避免打断切换或误切 Tab / 退到后台
    if (this.switching) {
      return true;
    }
    if (this.pathStack.size() > 0) {
      // 转场保护窗口内忽略重复返回，避免连续弹栈导致空白/半透明页
      if (PageMotion.isActive()) {
        return true;
      }
      const names: string[] = this.pathStack.getAllPathName();
      const topName: string = names.length > 0 ? names[names.length - 1] : '';
      // 回收站路由：先让 FilesView 关闭内部弹层/多选/搜索，再退出页面
      if (topName === ROUTE_TRASH && BackCoordinator.handle()) {
        return true;
      }
      this.pathStack.pop();
      return true;
    }
    return BackCoordinator.handle();
  }

  /** 从本地偏好恢复账号列表，恢复后直接进入主界面 */
  private async restoreAccounts(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    try {
      if (host !== undefined) {
        // 先确保应用锁状态，避免后续读取异常导致冷启动漏锁
        await this.prepareLockState(host);
        await AppearanceService.applyStored(host);
        // 补跑上次未完成的账号 id 迁移（幂等）
        await AccountStore.resumePendingMigration(host);
        const snapshot: AccountSnapshot = await AccountStore.loadAll(host);
        this.applySnapshot(snapshot);
        this.checkCurrentHealth();
        // 在 ready 置位前预置页签配置，避免主界面首帧用默认值渲染出已隐藏页签的闪现
        const tabs: string = await AccountStore.loadAppTabs(host, this.current.visibleTabs);
        AppStorage.setOrCreate<string>('visibleTabs', tabs);
        const screenMode: string = await DisplaySettingsService.loadMode(host);
        AppStorage.setOrCreate<string>('keepScreenMode', screenMode);
      }
    } catch (error) {
      hilog.error(0x0000, 'NxtCloudUI', 'restoreAccounts failed');
    } finally {
      // 无论读取是否异常都进入主界面，避免白屏；锁状态已尽量提前准备
      this.ready = true;
    }
  }

  /** 读取应用锁配置；必须在 ready 之前完成，避免主界面内容闪现 */
  private async prepareLockState(host: common.Context): Promise<void> {
    const settings: AppLockSettings = await AppLockService.loadSettings(host);
    AppStorage.setOrCreate<boolean>('appLockFingerprint', settings.fingerprintEnabled);
    AppStorage.setOrCreate<boolean>('appLockFace', settings.faceEnabled);
    AppStorage.setOrCreate<boolean>('appLockEnabled', settings.enabled);
    // 后台加锁意图在进程被回收后仍保留：即使关闭“启动时锁定”，冷启动也要解锁
    const pending: boolean = await AppLockService.isPendingLock(host);
    if (settings.enabled && (settings.requireOnStart || pending)) {
      this.locked = true;
    }
  }

  /** 后台检查当前账号凭据；状态变化时刷新列表（保留 UI 当前账号） */
  private checkCurrentHealth(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || !this.current.loggedIn) {
      return;
    }
    AccountHealthService.check(host, this.current).then(async (changed: boolean): Promise<void> => {
      if (changed) {
        await AccountStore.whenIdle();
        const snapshot: AccountSnapshot = await AccountStore.loadAll(host);
        this.applySnapshot(snapshot, true);
      }
    }).catch((): void => {});
  }

  /** 应用账号快照；preserveCurrent 时忽略磁盘上更旧的 currentId */
  private applySnapshot(snapshot: AccountSnapshot, preserveCurrent: boolean = false): void {
    if (preserveCurrent) {
      // 登录刚完成时 currentId 可能先于磁盘快照更新；优先信任内存 id，
      // 仅在它为空时回退到 current 自身的 accountId。
      let memoryId: string = this.currentId;
      if (memoryId === '' && this.current.loggedIn) {
        memoryId = AccountStore.accountId(this.current);
      }
      if (memoryId !== '') {
        const keep: CloudAccount | null = AccountStore.findById(snapshot.accounts, memoryId);
        if (keep !== null) {
          this.accounts = snapshot.accounts;
          this.current = keep;
          this.currentId = memoryId;
          return;
        }
        // 磁盘快照落后于内存（如刚新增账号尚未落盘）：保留内存当前账号，
        // 合并快照并按 accountId 去重，避免当前账号重复出现。
        if (this.current.loggedIn) {
          const currentAccountId: string = AccountStore.accountId(this.current);
          if (snapshot.accounts.length > 0) {
            const merged: CloudAccount[] = [this.current];
            for (let index = 0; index < snapshot.accounts.length; index++) {
              const snapshotId: string = AccountStore.accountId(snapshot.accounts[index]);
              if (snapshotId !== memoryId && snapshotId !== currentAccountId) {
                merged.push(snapshot.accounts[index]);
              }
            }
            this.accounts = merged;
          }
          this.currentId = memoryId;
          // 快照为空时保留现有 this.accounts，避免账号列表从 UI 暂时消失
          return;
        }
        // 内存当前账号未登录且磁盘暂无该 id：快照为空时保留内存，避免清空
        if (snapshot.accounts.length === 0) {
          return;
        }
      }
      // 无法确认当前账号：仅在快照非空时采用磁盘列表，避免误清空
      if (snapshot.accounts.length > 0) {
        this.accounts = snapshot.accounts;
        this.currentId = snapshot.currentId;
        const found: CloudAccount | null =
          AccountStore.findById(snapshot.accounts, snapshot.currentId);
        this.current = found !== null ? found : createEmptyAccount();
      }
      return;
    }
    this.accounts = snapshot.accounts;
    this.currentId = snapshot.currentId;
    const found: CloudAccount | null = AccountStore.findById(snapshot.accounts, snapshot.currentId);
    this.current = found !== null ? found : createEmptyAccount();
  }

  /**
   * 账号偏好落盘后同步内存列表。
   * 当前账号也同步为新对象，使 needsReauth/displayName 等字段回流 UI；
   * 下游对同 id 变化按"同账号刷新"处理，不会重置二级页。
   */
  private replaceAccountInMemory(id: string, account: CloudAccount): void {
    const next: CloudAccount[] = this.accounts.slice(0);
    for (let index = 0; index < next.length; index++) {
      if (AccountStore.accountId(next[index]) === id) {
        next[index] = account;
        this.accounts = next;
        if (this.currentId === id) {
          this.current = account;
        }
        return;
      }
    }
  }

  /** 立即把账号设为当前账号（内存先行，落盘异步） */
  private applyCurrentAccount(account: CloudAccount, id: string): void {
    const existing: CloudAccount | null = AccountStore.findById(this.accounts, id);
    const next: CloudAccount[] = this.accounts.slice(0);
    let target: CloudAccount;
    if (existing !== null) {
      // 用新对象替换，确保 this.current 引用变化以触发下游 @Prop/@Watch 刷新
      target = JSON.parse(JSON.stringify(existing)) as CloudAccount;
      target.serverUrl = account.serverUrl;
      target.loginName = account.loginName;
      target.userId = account.userId;
      target.displayName = account.displayName;
      target.appPassword = account.appPassword;
      target.quotaUsed = account.quotaUsed;
      target.quotaTotal = account.quotaTotal;
      target.quotaFree = account.quotaFree;
      for (let index = 0; index < next.length; index++) {
        if (AccountStore.accountId(next[index]) === id) {
          next[index] = target;
          break;
        }
      }
    } else {
      target = account;
      next.push(account);
    }
    target.loggedIn = true;
    target.needsReauth = false;
    this.accounts = next;
    this.currentId = id;
    this.current = target;
    this.pathStack.clear();
  }

  /** 登录前若存在同一账号（按 serverUrl + loginName/userId 匹配）正在备份，返回其 id */
  private runningOldAccountIdForLogin(account: CloudAccount,
    accounts: CloudAccount[]): string {
    const userId: string = account.userId !== '' ? account.userId : account.loginName;
    for (let index = 0; index < accounts.length; index++) {
      const candidate: CloudAccount = accounts[index];
      const candidateUser: string = candidate.userId !== '' ? candidate.userId : candidate.loginName;
      if (candidate.serverUrl === account.serverUrl &&
        (candidate.loginName === account.loginName || candidateUser === userId)) {
        const candidateId: string = AccountStore.accountId(candidate);
        if (this.isBackingUpAccount(candidateId)) {
          return candidateId;
        }
      }
    }
    return '';
  }

  /** 登录成功：先把内存当前账号切到新账号，再关闭登录页，落盘后对齐一次设置页 */
  private handleLoggedIn(account: CloudAccount): void {
    const id: string = AccountStore.accountId(account);
    // 记录登录前的内存态，落盘失败时回滚，避免界面停留在未保存的账号
    const previousCurrent: CloudAccount = this.current;
    const previousId: string = this.currentId;
    const previousAccounts: CloudAccount[] = this.accounts;
    // 登录可能改变账号 id（userId 变化）并触发本地数据迁移；若该账号正在备份，
    // 需先停止并等待其收敛，避免迁移与运行中的备份并发写入
    const oldRunningId: string = this.runningOldAccountIdForLogin(account, previousAccounts);
    this.stopOtherBackupsForSwitch(id);
    AccountCacheService.resetSession();
    const existed: boolean = AccountStore.findById(this.accounts, id) !== null;
    // 先写内存当前账号；applyCurrentAccount 内部会关闭登录页。
    // 若先清路由，设置页 aboutToAppear 会带着旧快照刷新，覆盖刚登录的账号。
    this.applyCurrentAccount(account, id);
    if (existed) {
      this.showToast(Strings.text($r('app.string.account_exists_updated').id));
    }
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    // 仅当旧 id 与新 id 不同（会发生迁移）且其备份在运行时，才停止并等待收敛
    const stopBeforeMigrate: Promise<void> =
      (oldRunningId.length > 0 && oldRunningId !== id)
        ? BackupCoordinator.stopAccountAndWait(oldRunningId, 10000).then((): void => {})
        : Promise.resolve();
    let persistedId: string = id;
    stopBeforeMigrate
      .then((): Promise<string> => AccountStore.upsert(host, account))
      .then((nextId: string): Promise<boolean> => {
        persistedId = nextId.length > 0 ? nextId : id;
        if (persistedId !== id) {
          this.currentId = persistedId;
        }
        return AccountStore.setCurrentFast(host, persistedId);
      })
      .then((ok: boolean): void => {
        if (!ok) {
          throw new Error('Failed to set current account');
        }
        // 登录/重登成功后补触发一次自动备份检查（服务内部有 running/节流/权限守卫）
        const ctx: common.UIAbilityContext = host as common.UIAbilityContext;
        PhotoBackupService.resumeIfEnabled(ctx).catch((): void => {});
        ContactBackupService.resumeIfEnabled(ctx).catch((): void => {});
        FileBackupService.resumeIfEnabled(ctx).catch((): void => {});
        // 落盘后从磁盘对齐一次，确保设置页/根内容刷新（等价于切 Tab 的刷新）
        setTimeout((): void => {
          this.refreshAccounts();
        }, 0);
      })
      .catch((): void => {
        // 仅在仍处于本次登录结果时才回滚，避免覆盖后续切号
        if (this.currentId === persistedId) {
          this.current = previousCurrent;
          this.currentId = previousId;
          this.accounts = previousAccounts;
          this.refreshAccounts();
        }
        this.showToast(Strings.text($r('app.string.account_save_failed').id));
      });
  }

  /** 运行中的备份是否全部属于指定账号 */
  private allRunningBelongTo(infos: BackupRunningInfo[], id: string): boolean {
    if (id.length === 0 || infos.length === 0) {
      return false;
    }
    for (let index = 0; index < infos.length; index++) {
      if (infos[index].accountId !== id) {
        return false;
      }
    }
    return true;
  }

  /** 除指定账号外，正在备份的账号显示名（无则空串） */
  private otherRunningName(targetId: string): string {
    const infos: BackupRunningInfo[] = BackupCoordinator.runningInfos();
    for (let index = 0; index < infos.length; index++) {
      if (infos[index].accountId !== targetId && infos[index].accountName.length > 0) {
        return infos[index].accountName;
      }
    }
    return '';
  }

  /**
   * 立即中止其他账号正在运行的备份，但不阻塞界面：
   * 先同步取消在途上传（进度由服务自身持久化保留），再后台等待服务收敛并清理瞬时状态。
   * targetId 为即将切换到的账号；keepTarget 为 true 时，正在备份该账号则不打断
   * （用于同一账号重新登录），退出登录时必须传 false。
   */
  private stopOtherBackupsForSwitch(targetId: string, keepTarget: boolean = true): void {
    if (!BackupCoordinator.isAnyRunning()) {
      // 无备份运行时也清除上一账号残留的错误/标签文案，避免跨账号显示
      BackupCoordinator.clearTransient(true);
      return;
    }
    const infos: BackupRunningInfo[] = BackupCoordinator.runningInfos();
    if (keepTarget && this.allRunningBelongTo(infos, targetId)) {
      return;
    }
    // 仅停止“非目标账号”的备份，避免把即将切换到的账号自身备份一起取消
    const stopIds: string[] = [];
    for (let index = 0; index < infos.length; index++) {
      const accountId: string = infos[index].accountId;
      if (accountId.length === 0) {
        continue;
      }
      if (keepTarget && accountId === targetId) {
        continue;
      }
      if (stopIds.indexOf(accountId) < 0) {
        stopIds.push(accountId);
      }
    }
    if (stopIds.length === 0) {
      return;
    }
    const name: string = this.otherRunningName(targetId);
    const label: string = name.length > 0 ? name : Strings.text($r('app.string.backup_other_account').id);
    this.showToast(Strings.text($r('app.string.backup_stopping_for_account').id, [label]));
    this.backupStopTask = this.backupStopTask
      .then(async (): Promise<void> => {
        for (let index = 0; index < stopIds.length; index++) {
          await BackupCoordinator.stopAccountAndWait(stopIds[index], 10000);
        }
        // 超时也清理瞬时状态，避免界面长期卡在“正在停止”
        BackupCoordinator.clearTransient(true);
      })
      .catch((): void => {});
  }

  /**
   * 移除账号前只暂停该账号自己的备份并等待退出，不影响其他账号的备份。
   */
  private async pauseAccountBackupForRemove(id: string): Promise<boolean> {
    if (!this.isBackingUpAccount(id)) {
      return true;
    }
    const target: CloudAccount | null = AccountStore.findById(this.accounts, id);
    const label: string = target !== null && target.displayName.length > 0
      ? target.displayName : Strings.text($r('app.string.backup_account_label').id);
    this.switching = true;
    this.switchNotice = Strings.text($r('app.string.backup_stopping_ellipsis').id);
    let finished: boolean = await BackupCoordinator.stopAccountAndWait(id, 10000);
    if (!finished) {
      // 备份仍未收敛（如大文件哈希阶段），再等一次，尽量在清理前停止
      finished = await BackupCoordinator.stopAccountAndWait(id, 30000);
    }
    BackupCoordinator.clearTransient(true);
    this.switching = false;
    this.switchNotice = '';
    if (!finished) {
      this.showToast(Strings.text($r('app.string.backup_cleanup_skipped').id, [label]));
    }
    return finished;
  }

  /** 指定账号是否正在执行备份 */
  private isBackingUpAccount(id: string): boolean {
    const infos: BackupRunningInfo[] = BackupCoordinator.runningInfos();
    for (let index = 0; index < infos.length; index++) {
      if (infos[index].accountId === id) {
        return true;
      }
    }
    return false;
  }

  /** 切换当前账号：界面立即切换，备份停止与当前账号 id 落盘在后台完成 */
  private switchAccount(id: string): void {
    const target: CloudAccount | null = AccountStore.findById(this.accounts, id);
    if (target === null) {
      return;
    }
    const previousId: string = this.currentId;
    const previousAccount: CloudAccount = this.current;
    this.stopOtherBackupsForSwitch(id);
    AccountCacheService.resetSession();
    this.currentId = id;
    this.current = target;
    this.pathStack.clear();
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AccountStore.setCurrentFast(host, id).then((ok: boolean): void => {
        if (ok) {
          UiFeedback.toast(this.getUIContext(), $r('app.string.toast_account_switched').id);
        } else {
          // 落盘失败：仅当没有更新的切号时才回滚内存，保持界面与磁盘一致
          if (this.currentId === id) {
            this.currentId = previousId;
            this.current = previousAccount;
          }
          UiFeedback.toast(this.getUIContext(), $r('app.string.error_save').id);
        }
      }).catch((error: Object): void => {
        if (this.currentId === id) {
          this.currentId = previousId;
          this.current = previousAccount;
        }
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_save').id);
      });
    }
    this.checkCurrentHealth();
  }

  /** 退出当前账号：立即回到游客态，备份停止与落盘在后台完成 */
  private logoutCurrent(): void {
    CapabilityStore.clear();
    const previousId: string = this.currentId;
    const previousAccount: CloudAccount = this.current;
    this.stopOtherBackupsForSwitch('', false);
    AccountCacheService.resetSession();
    this.current = createEmptyAccount();
    this.currentId = '';
    this.pathStack.clear();
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AccountStore.setCurrentFast(host, '')
        .then((ok: boolean): void => {
          if (ok) {
            UiFeedback.toast(this.getUIContext(), $r('app.string.toast_logged_out').id);
          } else {
            // 落盘失败：仅在仍处于本次退出态时回滚，避免覆盖后续账号切换
            if (this.currentId === '') {
              this.currentId = previousId;
              this.current = previousAccount;
            }
            UiFeedback.toast(this.getUIContext(), $r('app.string.error_save').id);
          }
        })
        .catch((error: Object): void => {
          if (this.currentId === '') {
            this.currentId = previousId;
            this.current = previousAccount;
          }
          UiFeedback.error(this.getUIContext(), error, $r('app.string.error_save').id);
        });
    }
  }

  /** 轻提示 */
  private showToast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 移除账号（连同凭据与缓存） */
  private async removeAccount(id: string): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    const target: CloudAccount | null = AccountStore.findById(this.accounts, id);
    if (target !== null) {
      // 备份未在超时内停止时阻止删除，避免后台收尾与删除账号/清库并发竞争
      const stopped: boolean = await this.pauseAccountBackupForRemove(id);
      if (!stopped) {
        const label: string = target.displayName.length > 0 ? target.displayName : target.loginName;
        UiFeedback.toastText(this.getUIContext(),
          Strings.text($r('app.string.settings_remove_blocked_backup').id, [label]));
        return;
      }
    }
    try {
      const removed: boolean = await AccountStore.remove(host, id);
      if (!removed) {
        // 落盘失败：账号仍在，不清缓存、不提示成功，避免界面与磁盘不一致
        UiFeedback.toast(this.getUIContext(), $r('app.string.error_remove').id);
        return;
      }
      // 账号已成功移除后再清理其缓存与备份数据，避免删除失败时误清用户数据
      if (target !== null) {
        await AccountCacheService.clearAccount(host, target);
        await this.clearBackupData(host, target);
      }
      // 删除的是当前账号：同步重置会话内存并停止其媒体任务（删除已退出账号则不影响当前播放）
      if (id === this.currentId) {
        AccountCacheService.resetSession();
      }
      // 无其他备份运行时清除可能残留的备份错误/标签，避免显示已删账号的状态
      if (!BackupCoordinator.isAnyRunning()) {
        BackupCoordinator.clearTransient(true);
      }
      this.applySnapshot(await AccountStore.loadAll(host));
      if (this.accounts.length === 0) {
        await AppCacheService.clearAll(host);
        AppStorage.setOrCreate<string>('filesScope', 'all');
      }
      this.pathStack.clear();
      UiFeedback.toast(this.getUIContext(), $r('app.string.toast_account_removed').id);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_remove').id);
    }
  }

  /** 清理指定账号的备份配置、上传历史与授权（在备份确认停止后调用） */
  private async clearBackupData(host: common.Context, target: CloudAccount): Promise<void> {
    try {
      await ContactBackupStore.remove(host, target);
      await FileBackupService.revokeAllSources(host, target);
      await FileBackupStore.remove(host, target);
      await FileBackupRepository.open(host);
      await FileBackupRepository.clearAccount(AccountStore.accountId(target));
      await PhotoBackupRepository.open(host);
      await PhotoBackupRepository.clearAccount(AccountStore.accountId(target));
      await PhotoBackupStore.remove(host, target);
      // 清理该账号的分块上传会话与下载断点，避免残留与重新添加账号后命中过期会话
      await TransferStore.clearAccount(host, AccountStore.accountId(target));
    } catch (cleanupError) {
      // 备份记录清理失败不应阻止移除账号
    }
  }

  /** 重新登录指定账号：预填服务器与登录名 */
  private reauthAccount(account: CloudAccount): void {
    AppStorage.setOrCreate<string>('loginPrefillServer', account.serverUrl);
    AppStorage.setOrCreate<string>('loginPrefillUser', account.loginName);
    this.openLogin();
  }

  /** 刷新账号列表（用于显示重新登录标记） */
  private async refreshAccounts(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    await AccountStore.whenIdle();
    this.applySnapshot(await AccountStore.loadAll(host), true);
  }

  /** 清除指定账号本地缓存 */
  private async clearAccountCache(account: CloudAccount): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    await AccountCacheService.clearAccount(host, account);
  }

  /** 打开登录页（添加账号） */
  private openLogin(): void {
    this.pathStack.pushPathByName(ROUTE_LOGIN, '');
  }

  /** 打开关于页 */
  private openAbout(): void {
    this.pathStack.pushPathByName(ROUTE_ABOUT, '');
  }

  /** 打开应用锁设置页 */
  private openAppLock(): void {
    this.pathStack.pushPathByName(ROUTE_APP_LOCK, '');
  }

  /** 打开已退出账号页 */
  private openAccounts(): void {
    this.pathStack.pushPathByName(ROUTE_ACCOUNTS, '');
  }

  /** 打开指定账号详情页 */
  private openAccountDetail(id: string): void {
    this.accountDetailId = id;
    this.pathStack.pushPathByName(ROUTE_ACCOUNT_DETAIL, '');
  }

  /** 打开指定账号的缓存管理页 */
  private openAccountCache(id: string): void {
    this.accountDetailId = id;
    this.pathStack.pushPathByName(ROUTE_ACCOUNT_CACHE, '');
  }

  /** 打开回收站路由 */
  private openTrash(): void {
    this.pathStack.pushPathByName(ROUTE_TRASH, '');
  }

  /** 打开导航栏设置页 */
  private openNavigation(): void {
    this.pathStack.pushPathByName(ROUTE_NAVIGATION, '');
  }

  /** 打开主题模式页 */
  private openTheme(): void {
    this.pathStack.pushPathByName(ROUTE_THEME, '');
  }

  /** 打开屏幕常亮页 */
  private openKeepScreen(): void {
    this.pathStack.pushPathByName(ROUTE_KEEP_SCREEN, '');
  }

  /** 打开语言设置页 */
  private openLanguage(): void {
    this.pathStack.pushPathByName(ROUTE_LANGUAGE, '');
  }

  /** 打开诊断页 */
  private openDiagnostics(): void {
    this.pathStack.pushPathByName(ROUTE_DIAGNOSTICS, '');
  }

  /** 打开媒体库备份页 */
  private openPhotoBackup(): void {
    this.pathStack.pushPathByName(ROUTE_PHOTO_BACKUP, '');
  }

  /** 打开联系人备份页 */
  private openContactBackup(): void {
    this.pathStack.pushPathByName(ROUTE_CONTACT_BACKUP, '');
  }

  /** 打开文件备份页 */
  private openFileBackup(): void {
    this.pathStack.pushPathByName(ROUTE_FILE_BACKUP, '');
  }

  /** 路由表：NAME → 页面 */
  @Builder
  PageMap(name: string) {
    if (name === ROUTE_ABOUT) {
      AboutView()
    } else if (name === ROUTE_APP_LOCK) {
      AppLockSettingsView()
    } else if (name === ROUTE_ACCOUNTS) {
      MoreAccountsView({
        accounts: this.accounts,
        current: this.current,
        onOpenAccount: (id: string): void => {
          this.openAccountDetail(id);
        }
      })
    } else if (name === ROUTE_ACCOUNT_DETAIL) {
      AccountDetailView({
        accountId: this.accountDetailId,
        accounts: this.accounts,
        current: this.current,
        onSwitchAccount: (id: string): void => {
          this.switchAccount(id);
        },
        onLogout: (): void => {
          this.logoutCurrent();
        },
        onRemoveAccount: (id: string): void => {
          this.removeAccount(id);
        },
        onReauthAccount: (account: CloudAccount): void => {
          this.reauthAccount(account);
        },
        onOpenTrash: (): void => {
          this.openTrash();
        },
        onOpenCache: (id: string): void => {
          this.openAccountCache(id);
        }
      })
    } else if (name === ROUTE_ACCOUNT_CACHE) {
      AccountCacheView({
        accountId: this.accountDetailId,
        accounts: this.accounts
      })
    } else if (name === ROUTE_TRASH) {
      TrashView({ account: this.current })
    } else if (name === ROUTE_NAVIGATION) {
      NavigationTabsView()
    } else if (name === ROUTE_THEME) {
      OptionSelectView({ kind: 'theme' })
    } else if (name === ROUTE_KEEP_SCREEN) {
      OptionSelectView({ kind: 'awake' })
    } else if (name === ROUTE_LANGUAGE) {
      OptionSelectView({ kind: 'language' })
    } else if (name === ROUTE_DIAGNOSTICS) {
      DiagnosticsView()
    } else if (name === ROUTE_MEDIA_CAPABILITIES) {
      MediaCapabilitiesView()
    } else if (name === ROUTE_PHOTO_BACKUP) {
      PhotoBackupView({ account: this.current })
    } else if (name === ROUTE_CONTACT_BACKUP) {
      ContactBackupView({ account: this.current })
    } else if (name === ROUTE_FILE_BACKUP) {
      FileBackupView({ account: this.current })
    } else if (name === ROUTE_LICENSES) {
      LicensesView()
    } else if (name === ROUTE_PRIVACY_POLICY) {
      LegalDocumentView({ kind: LegalDocKind.Privacy })
    } else if (name === ROUTE_USER_AGREEMENT) {
      LegalDocumentView({ kind: LegalDocKind.Agreement })
    } else if (name === ROUTE_LOGIN) {
      LoginView({
        onLoggedIn: (account: CloudAccount): void => {
          this.handleLoggedIn(account);
        },
        onCancel: (): void => {
          this.pathStack.pop();
        }
      })
    }
  }

  build() {
    Stack() {
      AmbientBackground()

      Navigation(this.pathStack) {
        Stack() {
          if (!this.ready) {
            Column() {
            }
            .width('100%')
            .height('100%')
          } else {
            MainView({
              account: this.current,
              accounts: this.accounts,
              onAddAccount: (): void => {
                this.openLogin();
              },
              onRefreshAccounts: (): void => {
                this.refreshAccounts();
              },
              onOpenAbout: () => {
                this.openAbout();
              },
              onOpenAppLock: (): void => {
                this.openAppLock();
              },
              onOpenAccounts: (): void => {
                this.openAccounts();
              },
              onOpenAccountDetail: (id: string): void => {
                this.openAccountDetail(id);
              },
              onOpenNavigation: (): void => {
                this.openNavigation();
              },
              onOpenTheme: (): void => {
                this.openTheme();
              },
              onOpenKeepScreen: (): void => {
                this.openKeepScreen();
              },
              onOpenLanguage: (): void => {
                this.openLanguage();
              },
              onOpenDiagnostics: (): void => {
                this.openDiagnostics();
              },
              onOpenPhotoBackup: (): void => {
                this.openPhotoBackup();
              },
              onOpenContactBackup: (): void => {
                this.openContactBackup();
              },
              onOpenFileBackup: (): void => {
                this.openFileBackup();
              },
              onRequestLogin: () => {
                this.openLogin();
              }
            })
          }
        }
        .width('100%')
        .height('100%')
      }
      .hideTitleBar(true)
      .mode(NavigationMode.Stack)
      .navDestination(this.PageMap)
      .backgroundColor(Color.Transparent)
      .width('100%')
      .height('100%')
      .enabled(!this.isLockVisible())

      GlobalPreviewHost()

      if (this.switching) {
        Stack({ alignContent: Alignment.Center }) {
          Column() {
          }
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0, 0, 0, 0.25)')

          Column({ space: 14 }) {
            LoadingProgress()
              .width(36)
              .height(36)
              .color(AppTheme.accent)
            Text(this.switchNotice.length > 0
            ? this.switchNotice : $r('app.string.backup_stopping'))
              .fontSize(14)
              .fontColor(AppTheme.textPrimary)
              .maxLines(3)
              .textAlign(TextAlign.Center)
          }
          .width(280)
          .padding(20)
          .borderRadius(AppTheme.radiusCard)
          .backgroundColor(AppTheme.surfaceCard)
          .border({ width: 1, color: AppTheme.strokeSoft })
          .shadow({ radius: 24, color: 'rgba(0, 0, 0, 0.12)', offsetY: 8 })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Block)
        .enabled(!this.isLockVisible())
      }

      if (this.locked || (this.appLocked && this.lockEnabled)) {
        LockScreen({
          fingerprintEnabled: this.lockFingerprint,
          faceEnabled: this.lockFace,
          onUnlocked: (): void => {
            this.locked = false;
            AppStorage.setOrCreate<boolean>('appLocked', false);
            const host = this.getUIContext().getHostContext();
            if (host !== undefined) {
              AppLockService.setPendingLock(host, false).catch((): void => {});
            }
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}





