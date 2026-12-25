/**
 * 应用入口 Ability。
 * 负责设置浅色模式、开启沉浸式全屏、读取安全区与窗口尺寸写入 AppStorage，
 * 并加载首页 pages/Index。
 */

import {
  AbilityConstant,
  bundleManager,
  Configuration,
  ConfigurationConstant,
  UIAbility,
  Want
} from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { display, window } from '@kit.ArkUI';
import { CloudAccount } from '../model/Models';
import { AccountSnapshot, AccountStore } from '../service/AccountStore';
import { AppearanceService } from '../service/AppearanceService';
import { AppLockService, AppLockSettings } from '../service/AppLockService';
import { DisplaySettingsService } from '../service/DisplaySettingsService';
import { MediaDiagnostics } from '../service/MediaDiagnostics';
import { ContactBackupService } from '../service/ContactBackupService';
import { FileBackupService } from '../service/FileBackupService';
import { BackupDefaultsMigration } from '../service/BackupDefaultsMigration';
import { MediaRangeSelfTest } from '../service/MediaRangeSelfTest';
import { PhotoBackupService } from '../service/PhotoBackupService';
import { PreviewService } from '../service/PreviewService';
import { DirectEditingService } from '../service/DirectEditingService';
import { TransferSelfTest } from '../service/TransferSelfTest';
import { DeviceMediaProfileStore } from '../service/DeviceMediaProfile';
import { Strings } from '../common/Strings';
import { AppLanguage, LanguageService } from '../service/LanguageService';

/** 日志域 */
const DOMAIN = 0x0000;
/** 日志标签 */
const TAG = 'NxtcloudAbility';

/** 主 EntryAbility */
export default class EntryAbility extends UIAbility {
  /** 主窗口引用，用于销毁时移除窗口事件监听 */
  private mainWindowRef: window.Window | null = null;
  /** 当前窗口是否处于激活（前台）状态；用于丢弃迟到的后台遮罩 */
  private windowActive: boolean = true;
  /** 窗口激活状态变化：失活时提前上遮罩，激活时恢复，避免任务切换器快照泄露 */
  private onWindowEvent = (event: window.WindowEventType): void => {
    if (event === window.WindowEventType.WINDOW_INACTIVE) {
      this.windowActive = false;
      this.applyBackgroundPrivacy();
    } else if (event === window.WindowEventType.WINDOW_ACTIVE) {
      this.windowActive = true;
      AppLockService.applyPrivacyScreen(this.context, false).catch((): void => {});
    }
  };
  /** 窗口尺寸变化：实时读取密度后同步指标 */
  private onWindowSizeChange = (size: window.Size): void => {
    const win: window.Window | null = this.mainWindowRef;
    if (win !== null) {
      this.syncWindowMetricsNow(win);
    }
  };
  /** 避让区变化：实时读取密度后同步指标 */
  private onAvoidAreaChange = (options: window.AvoidAreaOptions): void => {
    const win: window.Window | null = this.mainWindowRef;
    if (win !== null) {
      this.syncWindowMetricsNow(win);
    }
  };

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    Strings.initFromContext(this.context);
    LanguageService.prepareColdStart(this.context).catch((): void => {});
    LanguageService.startSystemLanguageWatcher(this.context).catch((): void => {});
    BackupDefaultsMigration.ensureApplied(this.context).catch((): void => {});
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onCreate');
    MediaDiagnostics.log('engine', MediaDiagnostics.engineText());
    DeviceMediaProfileStore.ensure(this.context).catch((): void => {});
    const systemDark: boolean = this.context.config.colorMode ===
      ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate<boolean>('systemDarkMode', systemDark);
    AppearanceService.applyStored(this.context);
    this.maybeRunSelfTest(want);
  }

  /** 收到新 Want（应用已在运行时由 aa start 触发） */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.maybeRunSelfTest(want);
  }

  /** 若 want 携带 selftest 参数则异步运行自检；仅调试构建生效，避免 release 被第三方触发 */
  private maybeRunSelfTest(want: Want): void {
    if (!this.isDebuggable()) {
      return;
    }
    const params: Record<string, Object> | undefined = want.parameters;
    if (params === undefined) {
      return;
    }
    const raw: Object | undefined = params['selftest'];
    if (raw === undefined || typeof raw !== 'string') {
      return;
    }
    const value: string = raw;
    if (value.length === 0) {
      return;
    }
    MediaDiagnostics.log('selftest', `requested=${value}`);
    this.triggerSelfTest(value);
  }

  /** 当前 HAP 是否为调试构建 */
  private isDebuggable(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      return info.appInfo.debug === true;
    } catch (error) {
      return false;
    }
  }

  /** 加载当前账号并按模式运行自检（异常不外抛） */
  private async triggerSelfTest(mode: string): Promise<void> {
    try {
      const snapshot: AccountSnapshot = await AccountStore.loadAll(this.context);
      const account: CloudAccount | null =
        AccountStore.findById(snapshot.accounts, snapshot.currentId);
      if (account === null) {
        MediaDiagnostics.log('selftest', 'FAIL no-account');
        return;
      }
      if (mode === 'transfer') {
        await TransferSelfTest.run(this.context, account);
        return;
      }
      await MediaRangeSelfTest.run(account);
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'unknown';
      MediaDiagnostics.error('selftest', `trigger ${message}`);
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onDestroy');
    LanguageService.stopSystemLanguageWatcher().catch((): void => {});
    DisplaySettingsService.stopWatcher();
  }

  /** 系统内存压力：释放缩略图内存缓存 */
  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    hilog.warn(DOMAIN, TAG, 'memory level %{public}d', level);
    PreviewService.handleMemoryPressure();
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.applyImmersiveWindow(windowStage);
    this.loadRootContent(windowStage);
  }

  /** 加载根页面并启动本地设置监听 */
  private async loadRootContent(windowStage: window.WindowStage): Promise<void> {
    // 内容加载前先应用已保存主题，避免首帧按系统主题渲染造成闪屏
    try {
      await AppearanceService.applyStored(this.context);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'apply stored appearance before load failed');
    }
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load content: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, '%{public}s', 'Content loaded');
      LanguageService.load(this.context).then((tag: string): void => {
        LanguageService.applyNow(this.context, tag);
      }).catch((): void => {});
      // 标题栏高度需在 loadContent 之后读取才准确，这里补一次同步
      try {
        const mainWindow = windowStage.getMainWindowSync();
        const density = display.getDefaultDisplaySync().densityPixels;
        this.syncWindowMetrics(mainWindow, density);
      } catch (syncError) {
        hilog.warn(DOMAIN, TAG, 'sync metrics after load failed');
      }
    });
    this.syncPrivacyAndKeepScreen();
    DisplaySettingsService.startWatcher(this.context);
  }

  /** 应用隐私遮罩与屏幕常亮设置（前台恢复截图能力，隐私由后台快照时临时开启） */
  private async syncPrivacyAndKeepScreen(): Promise<void> {
    const settings: AppLockSettings = await AppLockService.loadSettings(this.context);
    try {
      const mainWindow = await window.getLastWindow(this.context);
      try {
        await mainWindow.setWindowPrivacyMode(false);
      } catch (privacyError) {
        hilog.warn(DOMAIN, TAG, 'privacy mode failed');
      }
      const mode: string = await DisplaySettingsService.loadMode(this.context);
      // 预览覆盖层仍打开时，保持预览的强制常亮，避免回前台被用户模式覆盖而熄屏
      const effectiveMode: string = DisplaySettingsService.effectiveMode(mode);
      try {
        await DisplaySettingsService.applyWithWindow(mainWindow, effectiveMode);
      } catch (keepError) {
        hilog.warn(DOMAIN, TAG, 'keep screen failed');
      }
      AppStorage.setOrCreate<string>('keepScreenMode', mode);
      AppStorage.setOrCreate<boolean>('appLockEnabled', settings.enabled);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'window unavailable');
    }
  }

  /** 进入后台时按设置开启隐私遮罩，避免任务切换器显示内容 */
  private async applyBackgroundPrivacy(): Promise<void> {
    const settings: AppLockSettings = await AppLockService.loadSettings(this.context);
    // 读取期间可能已回到前台：此时不能再上遮罩，否则会拦截前台截图/录屏
    if (this.windowActive) {
      return;
    }
    if (settings.enabled && settings.privacyScreen) {
      await AppLockService.applyPrivacyScreen(this.context, true);
    }
  }

  /** 开启沉浸式布局并同步安全区/窗口尺寸到 AppStorage，供页面自适应使用 */
  private applyImmersiveWindow(windowStage: window.WindowStage): void {
    try {
      const mainWindow = windowStage.getMainWindowSync();
      this.mainWindowRef = mainWindow;
      mainWindow.setWindowLayoutFullScreen(true).catch(() => {
        hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen rejected');
      });
      this.syncWindowMetricsNow(mainWindow);

      // 监听窗口尺寸与避让区变化（旋转、分屏、折叠、系统栏显隐）
      mainWindow.on('windowSizeChange', this.onWindowSizeChange);
      // 失活时提前开启隐私遮罩，避免 onBackground 晚于任务切换器快照
      mainWindow.on('windowEvent', this.onWindowEvent);
      mainWindow.on('avoidAreaChange', this.onAvoidAreaChange);
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'applyImmersiveWindow failed');
    }
  }

  /** 实时读取当前显示密度并同步窗口指标（显示缩放变化时需即时生效） */
  private syncWindowMetricsNow(win: window.Window): void {
    try {
      const density: number = display.getDefaultDisplaySync().densityPixels;
      this.syncWindowMetrics(win, density);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'read density failed');
    }
  }

  /** 同步窗口宽高与系统栏/刘海/导航安全区 */
  private syncWindowMetrics(win: window.Window, density: number): void {
    if (density <= 0) {
      return;
    }
    try {
      const rect = win.getWindowProperties().windowRect;
      AppStorage.setOrCreate('windowWidth', Math.round(rect.width / density));
      AppStorage.setOrCreate('windowHeight', Math.round(rect.height / density));

      const systemArea = this.avoidArea(win, window.AvoidAreaType.TYPE_SYSTEM);
      const cutoutArea = this.avoidArea(win, window.AvoidAreaType.TYPE_CUTOUT);
      const indicatorArea = this.avoidArea(win, window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const topPx = Math.max(systemArea.topRect.height, cutoutArea.topRect.height);
      // PC 任务栏/窗口底栏属于 TYPE_SYSTEM 底部，需与导航指示器取最大值
      const bottomPx = Math.max(systemArea.bottomRect.height, indicatorArea.bottomRect.height);
      // PC/平板自由窗口的系统标题栏（全屏/最小化/关闭按钮）不计入 AvoidArea，单独读取
      let decorTop: number = 0;
      try {
        if (win.getWindowDecorVisible()) {
          decorTop = win.getWindowDecorHeight();
        }
      } catch (decorError) {
        decorTop = 0;
      }
      AppStorage.setOrCreate('topSafeArea', Math.max(Math.round(topPx / density), decorTop));
      AppStorage.setOrCreate('bottomSafeArea', Math.round(bottomPx / density));
      // 横屏挖孔/系统栏位于左右两侧时，为导航栏与预览顶栏预留空间
      const leftPx = Math.max(systemArea.leftRect.width, cutoutArea.leftRect.width);
      const rightPx = Math.max(systemArea.rightRect.width, cutoutArea.rightRect.width);
      AppStorage.setOrCreate('leftSafeArea', Math.round(leftPx / density));
      AppStorage.setOrCreate('rightSafeArea', Math.round(rightPx / density));
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'syncWindowMetrics failed');
    }
  }

  /** 读取避让区；全屏隐藏系统栏时仍保留逻辑安全区 */
  private avoidArea(win: window.Window, type: window.AvoidAreaType): window.AvoidArea {
    try {
      return win.getWindowAvoidAreaIgnoringVisibility(type);
    } catch (error) {
      try {
        return win.getWindowAvoidArea(type);
      } catch (fallbackError) {
        return {
          visible: false,
          topRect: { left: 0, top: 0, width: 0, height: 0 },
          rightRect: { left: 0, top: 0, width: 0, height: 0 },
          bottomRect: { left: 0, top: 0, width: 0, height: 0 },
          leftRect: { left: 0, top: 0, width: 0, height: 0 }
        };
      }
    }
  }


  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageDestroy');
    DisplaySettingsService.stopWatcher();
    if (this.mainWindowRef !== null) {
      try {
        this.mainWindowRef.off('windowEvent', this.onWindowEvent);
        this.mainWindowRef.off('windowSizeChange', this.onWindowSizeChange);
        this.mainWindowRef.off('avoidAreaChange', this.onAvoidAreaChange);
      } catch (error) {
        // 窗口已销毁时忽略
      }
      this.mainWindowRef = null;
    }
  }

  /** 系统深浅色变化时同步系统栏与外观状态 */
  onConfigurationUpdate(newConfig: Configuration): void {
    const systemDark: boolean = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppearanceService.onSystemColorModeChanged(this.context, systemDark);
    const preference: string = AppStorage.get<string>('appLanguage') ?? AppLanguage.FollowSystem;
    const language: string = newConfig.language !== undefined ? newConfig.language : '';
    if (preference === AppLanguage.FollowSystem && language.length > 0) {
      LanguageService.onSystemLanguageChanged(this.context, language);
    }
  }

  /** 触发三种备份的自动检查（服务内部有运行与节流守卫，可安全重复调用） */
  private resumeBackups(): void {
    PhotoBackupService.resumeIfEnabled(this.context).catch((): void => {});
    ContactBackupService.resumeIfEnabled(this.context).catch((): void => {});
    FileBackupService.resumeIfEnabled(this.context).catch((): void => {});
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onForeground');
    this.windowActive = true;
    AppStorage.setOrCreate<boolean>('appForeground', true);
    // 后台期间系统深浅色可能已变化；跟随系统时回到前台补一次同步
    AppearanceService.syncSystemMode(this.context).catch((): void => {});
    this.syncPrivacyAndKeepScreen();
    // 先补跑账号 id 迁移（幂等），完成后再触发自动备份，避免用新 id 读旧键导致全量重传
    AccountStore.resumePendingMigration(this.context)
      .catch((): void => {})
      .then((): Promise<void> => BackupDefaultsMigration.ensureApplied(this.context))
      .catch((): void => {})
      .then((): void => {
        this.resumeBackups();
      });
    AccountStore.loadAll(this.context).then((snapshot: AccountSnapshot): void => {
      const current = AccountStore.findById(snapshot.accounts, snapshot.currentId);
      if (current !== null) {
        DirectEditingService.warm(current).catch((): void => {});
      }
    }).catch((): void => {});
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onBackground');
    this.windowActive = false;
    AppStorage.setOrCreate<boolean>('appForeground', false);
    AppStorage.setOrCreate<boolean>('appLocked', true);
    // 记录后台时刻，供回前台时判断是否处于宽限期
    AppStorage.setOrCreate<number>('appBackgroundAtUptime', AppLockService.uptimeNowMs());
    // 同步持久化后台加锁意图：进程被系统回收前必须落盘，保证冷启动仍需解锁
    AppLockService.setPendingLockSync(this.context, true);
    this.context.eventHub.emit('appBackgrounded');
    this.applyBackgroundPrivacy();
  }
}

