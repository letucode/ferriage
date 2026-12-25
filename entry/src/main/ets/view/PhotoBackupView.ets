import { UiFeedback } from '../common/UiFeedback';
import { PageMotion } from '../common/Motion';
/**
 * 媒体库备份设置页。
 * 配置照片/视频备份、Wi-Fi、目标目录、子目录、起始日期与强制重新上传，
 * 并展示扫描/上传进度与操作入口。
 */

import { common } from '@kit.AbilityKit';
import { AppTheme, AppType } from '../common/Theme';
import { detailSidePadding, settingsContentWidthOf, scrollBarState } from '../common/UiLayout';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import {
  createDefaultPhotoBackupSettings,
  normalizePhotoBackupDestination,
  PHOTO_BACKUP_DEFAULT_DESTINATION,
  PhotoBackupGranularity,
  PhotoBackupResult,
  PhotoBackupSettings
} from '../model/PhotoBackupSettings';
import { AccountStore } from '../service/AccountStore';
import { PhotoBackupFailure, PhotoBackupRepository } from '../service/PhotoBackupRepository';
import { PhotoBackupService } from '../service/PhotoBackupService';
import { CloudService } from '../service/CloudService';
import { PhotoBackupStore } from '../service/PhotoBackupStore';
import { FolderPickerSheet } from './components/FolderPickerSheet';
import { SettingsPageHeader, SettingsPageHint, SettingsSectionLabel } from './components/SettingsPageChrome';
import { BackupToggleRow } from './components/backup/BackupToggleRow';
import { BackupActionCard } from './components/backup/BackupActionCard';
import { BackupIntervalCard } from './components/backup/BackupIntervalCard';
import { BackupDestinationRow } from './components/backup/BackupDestinationRow';
import { BackupRecordRow } from './components/backup/BackupRecordRow';
import { BackupDateRangeCard } from './components/backup/BackupDateRangeCard';
import { BackupSubfolderCard } from './components/backup/BackupSubfolderCard';
import { BackupHelpSection } from './components/backup/BackupHelpView';
import { BackupHelpSheet } from './components/backup/BackupHelpSheet';
import { BackupFailureSheet, BackupFailureItem } from './components/backup/BackupFailureSheet';
import { BackupFailureClassifier } from '../service/BackupFailureClassifier';
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
import { BACKUP_AUTO_SUBTITLE, BackupTrigger } from '../common/BackupContract';

/** 媒体库备份页说明 */
const PHOTO_HELP_SECTIONS: BackupHelpSection[] = [
  {
    title: $r('app.string.backup_content'),
    lines: [
      $r('app.string.photo_help_content_1'),
      $r('app.string.photo_help_content_2'),
      $r('app.string.photo_help_content_3'),
      $r('app.string.photo_help_content_4')
    ]
  },
  {
    title: $r('app.string.backup_auto_check'),
    lines: [
      $r('app.string.photo_help_auto_1'),
      $r('app.string.photo_help_auto_2'),
      $r('app.string.photo_help_auto_3'),
      $r('app.string.photo_help_auto_4')
    ]
  },
  {
    title: $r('app.string.backup_incremental_title'),
    lines: [
      $r('app.string.photo_help_incremental_1'),
      $r('app.string.photo_help_incremental_2'),
      $r('app.string.photo_help_incremental_3'),
      $r('app.string.photo_help_incremental_4'),
      $r('app.string.photo_help_incremental_5'),
      $r('app.string.photo_help_incremental_6')
    ]
  },
  {
    title: $r('app.string.photo_help_cleanup_title'),
    lines: [
      $r('app.string.photo_help_cleanup_1'),
      $r('app.string.photo_help_cleanup_2')
    ]
  }
];

/** 媒体库备份页 */
@Component
export struct PhotoBackupView {
  @State pageOpacity: number = 0;
  @Prop @Watch('onAccountChanged') account: CloudAccount = createEmptyAccount();
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('photoBackupRunning') @Watch('onRunningChanged') running: boolean = false;
  @StorageProp('photoBackupDone') processed: number = 0;
  @StorageProp('photoBackupTotal') total: number = 0;
  @StorageProp('photoBackupSuccess') success: number = 0;
  @StorageProp('photoBackupSkipped') skipped: number = 0;
  @StorageProp('photoBackupFailed') failed: number = 0;
  @StorageProp('photoBackupLabel') progressLabel: string = '';
  @StorageProp('photoBackupError') serviceError: string = '';
  @StorageProp('backupBackgroundActive') backgroundActive: boolean = false;
  @StorageProp('backupBackgroundError') backgroundError: string = '';
  @StorageProp('photoBackupAccount') runningAccountId: string = '';
  @StorageProp('photoBackupAccountName') runningAccountName: string = '';
  @StorageProp('photoBackupStopping') stopping: boolean = false;
  @State settings: PhotoBackupSettings = createDefaultPhotoBackupSettings();
  @State permissionGranted: boolean = false;
  @State historyCount: number = 0;
  @State failedCount: number = 0;
  @State failures: PhotoBackupFailure[] = [];
  @State failureVisible: boolean = false;
  @State failureBusy: boolean = false;
  @State rangeFromDate: boolean = false;
  @State showFolderPicker: boolean = false;
  @State helpVisible: boolean = false;
  @State actionBusy: boolean = false;
  /** 本次立即备份是否强制重新上传（一次性，不写入配置） */
  @State forceReuploadOnce: boolean = false;
  /** 系统日期弹窗确认后待应用的起始日期 */
  private pendingSinceMs: number = 0;
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
      this.permissionGranted = PhotoBackupService.hasPhotoPermission();
      this.loadSettings(context);
      this.refreshHistory(context);
    }
  }

  /** 账号变化（切换/后台刷新）时重新加载该账号的设置与历史 */
  private onAccountChanged(): void {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    this.permissionGranted = PhotoBackupService.hasPhotoPermission();
    this.loadSettings(context).catch((): void => {});
    this.refreshHistory(context).catch((): void => {});
  }

  /** 读取配置 */
  private async loadSettings(context: common.Context): Promise<void> {
    const settings: PhotoBackupSettings = await PhotoBackupStore.load(context, this.account);
    this.settings = settings;
    this.rangeFromDate = settings.sinceMs > 0;
  }

  /** 刷新已备份数量与失败项详情 */
  private async refreshHistory(context: common.Context): Promise<void> {
    try {
      await PhotoBackupRepository.open(context);
      const accountKey: string = AccountStore.accountId(this.account);
      this.historyCount = await PhotoBackupRepository.countUploaded(accountKey);
      const failures: PhotoBackupFailure[] = await PhotoBackupRepository.listFailures(accountKey);
      this.failures = failures;
      this.failedCount = failures.length;
    } catch (error) {
      this.historyCount = 0;
      this.failedCount = 0;
      this.failures = [];
    }
  }

  /** 备份运行状态变化：结束后刷新配置与失败/历史计数 */
  private onRunningChanged(): void {
    if (this.running) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    this.loadSettings(context).catch((): void => {});
    this.refreshHistory(context).catch((): void => {});
  }

  /** 复制配置，便于整体替换触发刷新 */
  private copySettings(): PhotoBackupSettings {
    const source: PhotoBackupSettings = this.settings;
    return {
      enabled: source.enabled,
      uploadImages: source.uploadImages,
      uploadVideos: source.uploadVideos,
      wifiOnly: source.wifiOnly,
      destination: source.destination,
      createSubfolder: source.createSubfolder,
      granularity: source.granularity,
      sinceMs: source.sinceMs,
      lastCompletedAt: source.lastCompletedAt,
      lastCheckedAt: source.lastCheckedAt,
      autoIntervalMinutes: source.autoIntervalMinutes,
      lastRunDone: source.lastRunDone,
      lastRunTotal: source.lastRunTotal,
      lastRunStoppedAt: source.lastRunStoppedAt,
      lastRunResumable: source.lastRunResumable
    };
  }

  /** 修改配置并保存：只落盘本次变更字段，避免覆盖服务写入的运行状态 */
  private updateSettings(mutate: (target: PhotoBackupSettings) => void): void {
    const next: PhotoBackupSettings = this.copySettings();
    mutate(next);
    this.settings = next;
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    PhotoBackupStore.update(context, this.account, mutate)
      .then((saved: boolean): void => {
        if (!saved) {
          this.loadSettings(context).catch((): void => {});
        }
      })
      .catch((): void => {
        this.loadSettings(context).catch((): void => {});
      });
  }

  /** 应用选择的备份目录：确认默认目录时若不存在则静默创建 */
  private async applyDestination(path: string): Promise<void> {
    const normalized: string = normalizePhotoBackupDestination(path);
    if (normalized === PHOTO_BACKUP_DEFAULT_DESTINATION) {
      try {
        await CloudService.ensureFolder(this.account, normalized);
      } catch (error) {
        // 创建失败提示，但仍保存目标；备份运行时会再次 ensureFolder 兜底
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      }
    }
    this.updateSettings((target: PhotoBackupSettings): void => {
      target.destination = normalized;
    });
    this.showFolderPicker = false;
  }

  /** 请求照片和视频访问权限 */
  private async ensurePermission(): Promise<boolean> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return false;
    }
    if (this.permissionGranted) {
      return true;
    }
    const granted: boolean = await PhotoBackupService.requestPhotoPermission(context);
    this.permissionGranted = granted;
    if (!granted) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_photos_permission').id);
    }
    return granted;
  }

  /** 开始一次备份 */
  private async startBackup(retryFailedOnly: boolean = false): Promise<void> {
    if (this.actionBusy) {
      return;
    }
    if (this.isThisAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_running_photos').id);
      return;
    }
    if (this.isOtherAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stop_other').id,
        [this.runningNameLabel()]);
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined) {
      return;
    }
    if (retryFailedOnly && this.failedCount === 0) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_no_retryable').id);
      return;
    }
    this.actionBusy = true;
    try {
      if (!await this.ensurePermission()) {
        return;
      }
      if (!this.settings.uploadImages && !this.settings.uploadVideos) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_content_none_hint').id);
        return;
      }
      const force: boolean = this.forceReuploadOnce;
      this.forceReuploadOnce = false;
      PhotoBackupService.start(context, this.account, BackupTrigger.MANUAL, force, retryFailedOnly)
        .then((result: PhotoBackupResult): void => {
          if (result.error.length > 0) {
            this.toast(result.error);
          } else if (result.cancelled) {
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopped_photos').id);
          } else if (retryFailedOnly && result.failed > 0) {
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_retry_still_failed').id,
              [result.failed]);
            this.failureVisible = true;
          } else {
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_photos_done').id,
        [result.done, result.skipped, result.failed]);
            if (result.verifyDegraded > 0) {
              UiFeedback.toast(this.getUIContext(), $r('app.string.backup_verify_degraded_toast').id,
                [result.verifyDegraded]);
            }
          }
          this.loadSettings(context);
          this.refreshHistory(context);
        }).catch((error: Error): void => {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      });
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_backup_start').id);
    } finally {
      this.actionBusy = false;
    }
  }

  /** 停止当前备份，不修改自动备份设置 */
  private stopBackup(): void {
    if (this.stopping) {
      return;
    }
    PhotoBackupService.cancel();
    UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopping_now').id);
  }

  /** 仅重试指定失败项 */
  private async retryOne(uri: string): Promise<void> {
    if (this.failureBusy) {
      return;
    }
    if (this.isThisAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_running_photos').id);
      return;
    }
    if (this.isOtherAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stop_other').id,
        [this.runningNameLabel()]);
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined) {
      return;
    }
    this.failureBusy = true;
    try {
      if (!await this.ensurePermission()) {
        return;
      }
      const result: PhotoBackupResult =
        await PhotoBackupService.start(context, this.account, BackupTrigger.MANUAL, false, true, uri);
      if (result.error.length > 0) {
        this.toast(result.error);
      } else if (result.empty) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_no_retryable').id);
      } else if (result.failed > 0) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_retry_item_failed').id);
      } else if (result.cancelled) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopped_photos').id);
      } else {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_retry_item_done').id);
      }
      this.loadSettings(context);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
    } finally {
      this.failureBusy = false;
      await this.refreshHistory(context);
    }
  }

  /** 忽略指定失败项：后续备份不再尝试该媒体 */
  private async ignoreOne(uri: string): Promise<void> {
    if (this.failureBusy) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    this.failureBusy = true;
    try {
      await PhotoBackupRepository.ignoreFailure(AccountStore.accountId(this.account), uri);
      await this.refreshHistory(context);
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_failure_ignore_done').id);
      if (this.failures.length === 0) {
        this.failureVisible = false;
      }
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
    } finally {
      this.failureBusy = false;
    }
  }

  /** 重试全部失败项 */
  private retryAll(): void {
    this.failureVisible = false;
    this.startBackup(true);
  }

  /** 自动备份开关：只控制启动/回前台是否自动运行；先落盘再启动 */
  private async setAutoEnabled(on: boolean): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    if (on && !await this.ensurePermission()) {
      const denied: PhotoBackupSettings = this.copySettings();
      denied.enabled = false;
      this.settings = denied;
      await PhotoBackupStore.update(context, this.account, (target: PhotoBackupSettings): void => {
        target.enabled = false;
      });
      return;
    }
    const next: PhotoBackupSettings = this.copySettings();
    next.enabled = on;
    this.settings = next;
    const saved: boolean = await PhotoBackupStore.update(context, this.account,
      (target: PhotoBackupSettings): void => {
        target.enabled = on;
      });
    if (!saved) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_save_failed').id);
      this.loadSettings(context).catch((): void => {});
      return;
    }
    if (on) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_auto_enabled').id);
      this.startBackup();
    }
  }

  /** 设置照片备份开关：与视频相互独立，可同时关闭 */
  private setUploadImages(on: boolean): void {
    this.updateSettings((target: PhotoBackupSettings): void => {
      target.uploadImages = on;
    });
    if (!this.settings.uploadImages && !this.settings.uploadVideos) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_content_none_hint').id);
    }
  }

  /** 设置视频备份开关：与照片相互独立，可同时关闭 */
  private setUploadVideos(on: boolean): void {
    this.updateSettings((target: PhotoBackupSettings): void => {
      target.uploadVideos = on;
    });
    if (!this.settings.uploadImages && !this.settings.uploadVideos) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_content_none_hint').id);
    }
  }

  /** 选择全部或指定日期 */
  private setRangeAll(): void {
    this.rangeFromDate = false;
    this.updateSettings((target: PhotoBackupSettings): void => {
      target.sinceMs = 0;
    });
  }

  /** 选择起始日期：弹窗消失后再写入，避免关闭动画期间刷新丢失 */
  private pickStartDate(): void {
    this.pendingSinceMs = 0;
    const now: Date = new Date();
    const selected: Date = this.settings.sinceMs > 0 ? new Date(this.settings.sinceMs) : now;
    DatePickerDialog.show({
      start: new Date(2000, 0, 1),
      end: now,
      selected: selected,
      onDateAccept: (value: Date) => {
        this.pendingSinceMs = this.startOfDay(value);
      },
      onDidDisappear: (): void => {
        this.applyPendingDate();
      }
    });
  }

  /** 应用日期弹窗的确认结果 */
  private applyPendingDate(): void {
    const value: number = this.pendingSinceMs;
    this.pendingSinceMs = 0;
    if (value <= 0) {
      return;
    }
    this.rangeFromDate = true;
    this.updateSettings((target: PhotoBackupSettings): void => {
      target.sinceMs = value;
    });
    UiFeedback.toast(this.getUIContext(), $r('app.string.backup_since_date').id,
        [this.formatDay(value)]);
  }

  /** 当天 00:00 */
  private startOfDay(date: Date): number {
    return new Date(date.getFullYear(), date.getMonth(), date.getDate(), 0, 0, 0, 0).getTime();
  }

  /** 设置子目录粒度 */
  private setGranularity(value: PhotoBackupGranularity): void {
    this.updateSettings((target: PhotoBackupSettings): void => {
      target.granularity = value;
    });
  }

  /** 清除增量记录 */
  private confirmClearHistory(): void {
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_clear_history_title'),
      message: $r('app.string.dialog_clear_history_media_message'),
      confirmText: $r('app.string.common_clear'),
      danger: true
    }, (): void => {
      this.clearHistory();
    });
  }

  /** 执行清空历史 */
  private async clearHistory(): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    await PhotoBackupService.clearHistory(context, this.account);
    await this.loadSettings(context);
    await this.refreshHistory(context);
    UiFeedback.toast(this.getUIContext(), $r('app.string.backup_history_cleared').id);
  }

  /** 文案：最近完成时间 */
  private lastCompletedLabel(): string {
    if (this.settings.lastCompletedAt <= 0) {
      return Strings.text($r('app.string.backup_not_checked').id);
    }
    return Strings.text($r('app.string.backup_last_check').id,
        [this.formatDate(this.settings.lastCompletedAt)]);
  }

  /** 文案：备份时间范围 */
  private rangeLabel(): string {
    if (this.settings.sinceMs <= 0) {
      return Strings.text($r('app.string.backup_all_dates').id);
    }
    return Strings.text($r('app.string.backup_since_from').id,
        [this.formatDay(this.settings.sinceMs)]);
  }

  /** 文案：指定日期卡片说明 */
  private rangeChoiceDescription(): string {
    if (this.rangeFromDate && this.settings.sinceMs > 0) {
      return Strings.text($r('app.string.backup_start_label').id,
        [this.formatDay(this.settings.sinceMs)]);
    }
    return Strings.text($r('app.string.backup_pick_start').id);
  }

  /** 日期格式化：仅日期 */
  private formatDay(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    return Formatters.date(ms);
  }

  /** 进度百分比 */
  private progressPercent(): number {
    if (this.total <= 0) {
      return 0;
    }
    return Math.min(100, Math.floor(this.processed * 100 / this.total));
  }

  /** 日期格式化 */
  private formatDate(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    return Formatters.dateTime(ms);
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 状态卡片标题 */
  private statusTitle(): ResourceStr {
    if (this.running) {
      if (this.isThisAccountRunning()) {
        return this.stopping ? $r('app.string.backup_stopping') : $r('app.string.backup_running_media');
      }
      return $r('app.string.backup_running_for', this.runningNameLabel());
    }
    return this.settings.enabled ? $r('app.string.backup_auto_enabled') : $r('app.string.backup_media_title');
  }

  /** 当前账号是否正在备份 */
  private isThisAccountRunning(): boolean {
    return this.running && this.runningAccountId.length > 0 &&
      this.runningAccountId === AccountStore.accountId(this.account);
  }

  /** 是否有其他账号正在备份 */
  private isOtherAccountRunning(): boolean {
    return this.running && !this.isThisAccountRunning();
  }

  /** 运行中备份账号的显示名 */
  private runningNameLabel(): string {
    return this.runningAccountName.length > 0
      ? this.runningAccountName : Strings.text($r('app.string.backup_other_account').id);
  }

  /** 上次中断进度文案 */
  private stoppedProgressLabel(): string {
    if (this.settings.lastRunStoppedAt <= 0 || this.settings.lastRunTotal <= 0) {
      return '';
    }
    return Strings.text($r('app.string.backup_last_stopped').id,
        [this.settings.lastRunDone, this.settings.lastRunTotal]);
  }

  @Builder
  /** 状态卡片 */
  StatusCard() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.picture'))
          .fontSize(AppType.displaySm)
          .fontColor([this.running ? AppTheme.accent : AppTheme.textSecondary])
        Column({ space: 2 }) {
          Text(this.statusTitle())
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text(this.running
            ? (this.isThisAccountRunning()
              ? (this.backgroundActive ? $r('app.string.backup_background_running')
          : $r('app.string.backup_foreground_only'))
              : $r('app.string.backup_other_account_hint'))
            : this.lastCompletedLabel())
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      if (!this.permissionGranted) {
        Column({ space: 8 }) {
          Text($r('app.string.perm_photos_rationale'))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          Button($r('app.string.action_grant_photos'))
            .width('100%')
            .height(38)
            .fontSize(AppType.sub)
            .fontColor(Color.White)
            .backgroundColor(AppTheme.accent)
            .borderRadius(12)
            .onClick(() => {
              this.ensurePermission();
            })
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(AppTheme.accentSoft)
      } else if (this.isThisAccountRunning()) {
        Column({ space: 8 }) {
          Row() {
            Text(`${this.processed}/${this.total}`)
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(`${this.progressPercent()}%`)
              .fontSize(AppType.captionLg)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.accent)
          }
          .width('100%')

          Progress({
            value: this.progressPercent(),
            total: 100,
            type: ProgressType.Linear
          })
            .width('100%')
            .height(6)
            .color(AppTheme.accent)
            .backgroundColor(AppTheme.accentSoft)
            .borderRadius(3)
            .style({ strokeWidth: 6 })

          Text(this.progressLabel)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')

          Row({ space: 12 }) {
            Text($r('app.string.backup_uploaded', this.success))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
            Text($r('app.string.backup_skipped', this.skipped))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
            Text($r('app.string.backup_failed_count', this.failed))
              .fontSize(AppType.caption)
              .fontColor(this.failed > 0 ? AppTheme.danger : AppTheme.textSecondary)
          }
          .width('100%')
        }
        .width('100%')
      } else if (this.isOtherAccountRunning()) {
        Column({ space: 6 }) {
          Text($r('app.string.backup_running_progress', this.runningNameLabel(), this.processed, this.total))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          Text($r('app.string.backup_stop_other_hint'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
        }
        .width('100%')
      } else {
        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.backup_recorded_media'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(Strings.plural($r('app.plural.backup_count_items').id,
              this.historyCount, [this.historyCount]))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textPrimary)
          }
          .width('100%')
          Row() {
            Text($r('app.string.backup_date_range'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(this.rangeLabel())
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textPrimary)
          }
          .width('100%')
          if (this.stoppedProgressLabel().length > 0) {
            Text(this.stoppedProgressLabel())
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
              .width('100%')
          }
          if (this.failedCount > 0) {
            Row({ space: 8 }) {
              Text($r('app.string.backup_failed_items', this.failedCount))
                .fontSize(AppType.caption)
                .fontColor(AppTheme.danger)
                .layoutWeight(1)
              Button($r('app.string.backup_failure_view_reason'))
                .height(30)
                .fontSize(AppType.caption)
                .fontColor(AppTheme.textPrimary)
                .backgroundColor(AppTheme.inputBackground)
                .borderRadius(10)
                .onClick((): void => {
                  this.failureVisible = true;
                })
              Button($r('app.string.backup_retry_failed'))
                .height(30)
                .fontSize(AppType.caption)
                .fontColor(AppTheme.accent)
                .backgroundColor(AppTheme.accentSoft)
                .borderRadius(10)
                .onClick((): void => {
                  this.startBackup(true);
                })
            }
            .width('100%')
          }
        }
        .width('100%')
      }

      if (this.serviceError.length > 0 && !this.running) {
        Text(this.serviceError)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.danger)
          .width('100%')
      }

      if (this.running && this.backgroundError.length > 0) {
        Text(this.backgroundError)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.danger)
          .width('100%')
      }

      if (this.running) {
        Button(this.stopping
          ? $r('app.string.backup_stopping')
          : (this.isOtherAccountRunning()
        ? $r('app.string.backup_stop_account', this.runningNameLabel())
        : $r('app.string.backup_stop')))
          .width('100%')
          .height(40)
          .fontSize(AppType.bodySm)
          .fontColor(Color.White)
          .backgroundColor(AppTheme.danger)
          .borderRadius(13)
          .enabled(!this.stopping)
          .onClick(() => {
            this.stopBackup();
          })
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @StorageProp('windowWidth') windowWidth: number = 360;

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  @Builder
  /** 说明面板 */
  HelpSheet() {
    BackupHelpSheet({
      sections: PHOTO_HELP_SECTIONS,
      onClose: (): void => {
        this.helpVisible = false;
      }
    })
  }

  /** 远端路径是否仍位于当前目标目录下 */
  private destinationContains(remotePath: string): boolean {
    const dest: string = this.settings.destination;
    if (dest.length === 0) {
      return true;
    }
    return remotePath === dest || remotePath.startsWith(`${dest}/`);
  }

  /** 失败项转为通用面板条目 */
  private failureItems(): BackupFailureItem[] {
    const items: BackupFailureItem[] = [];
    for (let index = 0; index < this.failures.length; index++) {
      const failure: PhotoBackupFailure = this.failures[index];
      const item: BackupFailureItem = new BackupFailureItem();
      item.key = failure.uri;
      item.displayName = BackupFailureClassifier.failureDisplayName(failure.uri, failure.displayName);
      item.reasonKind = failure.reasonKind;
      item.attempts = failure.attempts;
      item.canVerify = failure.remotePath.length > 0 &&
        (BackupFailureClassifier.isVerifyKind(failure.reasonKind) || failure.requireChecksum) &&
        this.destinationContains(failure.remotePath);
      items.push(item);
    }
    return items;
  }

  @Builder
  /** 失败详情面板 */
  FailureSheet() {
    BackupFailureSheet({
      failures: this.failureItems(),
      busy: this.failureBusy,
      onRetry: (key: string): void => {
        this.retryOne(key);
      },
      onRetryAll: (): void => {
        this.retryAll();
      },
      onIgnore: (key: string): void => {
        this.ignoreOne(key);
      },
      onClose: (): void => {
        this.failureVisible = false;
      }
    })
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Center }) {
        Column() {
          SettingsPageHeader({
            sidePadding: this.sidePad(),
            title: $r('app.string.backup_media_title'),
            topInset: this.topSafeArea,
            showHelp: true,
            onHelp: (): void => {
              this.helpVisible = true;
            },
            onBack: (): void => {
              this.pathStack.pop();
            }
          })

          List({ space: 12 }) {
            ListItem() {
              SettingsPageHint({ text: $r('app.string.backup_photo_hint') })
            }

            ListItem() {
              this.StatusCard()
            }

            ListItem() {
              BackupActionCard({
                running: this.isThisAccountRunning(),
                subtitle: $r('app.string.backup_photo_subtitle'),
                actionEnabled: !this.actionBusy && !this.isOtherAccountRunning(),
                forceReupload: this.forceReuploadOnce,
                forceEnabled: !this.running,
                disabledHint: this.isOtherAccountRunning()
                  ? Strings.text($r('app.string.backup_stop_first').id, [this.runningNameLabel()]) : '',
                onToggleForce: (on: boolean): void => {
                  this.forceReuploadOnce = on;
                },
                onAction: (): void => {
                  this.startBackup();
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_auto_check') })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.arrow_clockwise'),
                rowTitle: $r('app.string.backup_auto_check_row'),
                rowSubtitle: BACKUP_AUTO_SUBTITLE,
                rowOn: this.settings.enabled,
                rowEnabled: true,
                onChange: (on: boolean): void => {
                  this.setAutoEnabled(on);
                }
              })
            }
            ListItem() {
              BackupIntervalCard({
                minutes: this.settings.autoIntervalMinutes,
                intervalEnabled: !this.isThisAccountRunning(),
                onSelect: (minutes: number): void => {
                  this.updateSettings((target: PhotoBackupSettings): void => {
                    target.autoIntervalMinutes = minutes;
                  });
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_content') })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.picture'),
                rowTitle: $r('app.string.backup_photos'),
                rowSubtitle: $r('app.string.backup_photos_sub'),
                rowOn: this.settings.uploadImages,
                rowEnabled: !this.isThisAccountRunning(),
                onChange: (on: boolean): void => {
                  this.setUploadImages(on);
                }
              })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.video'),
                rowTitle: $r('app.string.backup_videos'),
                rowSubtitle: $r('app.string.backup_videos_sub'),
                rowOn: this.settings.uploadVideos,
                rowEnabled: !this.isThisAccountRunning(),
                onChange: (on: boolean): void => {
                  this.setUploadVideos(on);
                }
              })
            }
            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_time_range') })
            }
            ListItem() {
              Row({ space: 8 }) {
                BackupDateRangeCard({
                  selected: !this.rangeFromDate,
                  title: Strings.text($r('app.string.date_all').id),
                  description: Strings.text($r('app.string.backup_all_dates_desc').id),
                  cardEnabled: !this.isThisAccountRunning(),
                  onSelect: (): void => {
                    this.setRangeAll();
                  }
                })
                BackupDateRangeCard({
                  selected: this.rangeFromDate,
                  title: Strings.text($r('app.string.backup_specific_date').id),
                  description: this.rangeChoiceDescription(),
                  cardEnabled: !this.isThisAccountRunning(),
                  onSelect: (): void => {
                    this.pickStartDate();
                  }
                })
              }
              .width('100%')
            }
            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_location') })
            }
            ListItem() {
              BackupDestinationRow({
                destination: this.settings.destination,
                running: this.isThisAccountRunning(),
                onSelect: (): void => {
                  this.showFolderPicker = true;
                }
              })
            }
            ListItem() {
              BackupSubfolderCard({
                subfolderOn: this.settings.createSubfolder,
                granularity: this.settings.granularity,
                cardEnabled: !this.isThisAccountRunning(),
                onToggle: (on: boolean): void => {
                  this.updateSettings((target: PhotoBackupSettings): void => {
                    target.createSubfolder = on;
                  });
                },
                onSelect: (granularity: PhotoBackupGranularity): void => {
                  this.setGranularity(granularity);
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_options') })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.wifi'),
                rowTitle: $r('app.string.backup_wifi_only'),
                rowSubtitle: $r('app.string.backup_wifi_only_sub'),
                rowOn: this.settings.wifiOnly,
                rowEnabled: !this.isThisAccountRunning(),
                onChange: (on: boolean): void => {
                  this.updateSettings((target: PhotoBackupSettings): void => {
                    target.wifiOnly = on;
                  });
                }
              })
            }


            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_incremental') })
            }
            ListItem() {
              BackupRecordRow({
                rowIcon: $r('sys.symbol.picture'),
                title: $r('app.string.backup_media_records'),
                subtitle: Strings.plural($r('app.plural.backup_recorded_count').id,
                  this.historyCount, [this.historyCount]),
                actionLabel: $r('app.string.action_clear'),
                recordEnabled: !this.isThisAccountRunning(),
                onAction: (): void => {
                  this.confirmClearHistory();
                }
              })
            }

          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: this.sidePad(), right: this.sidePad(), top: 6, bottom: 24 })
          .contentEndOffset(this.bottomSafeArea + 8)
          .scrollBar(scrollBarState(this.windowWidth))
          .edgeEffect(EdgeEffect.Spring)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(AppTheme.pageBackground)
        .bindSheet($$this.helpVisible, this.HelpSheet, {
          preferType: SheetType.BOTTOM,
          detents: [SheetSize.MEDIUM, SheetSize.LARGE],
          dragBar: true,
          showClose: false,
          backgroundColor: AppTheme.pageBackground,
          onDisappear: (): void => {
            this.helpVisible = false;
          }
        })

        if (this.showFolderPicker) {
          FolderPickerSheet({
            account: this.account,
            title: $r('app.string.backup_choose_dir'),
            initialPath: this.settings.destination,
            defaultFolderName: PHOTO_BACKUP_DEFAULT_DESTINATION,
            needsFileCreate: true,
            needsFolderCreate: true,
            rootLabel: $r('app.string.backup_account_root'),
            onSelect: (path: string): void => {
              this.applyDestination(path);
            },
            onCancel: (): void => {
              this.showFolderPicker = false;
            }
          })
        }
      }
      .width('100%')
      .height('100%')
      .bindSheet($$this.failureVisible, this.FailureSheet, {
        preferType: SheetType.BOTTOM,
        detents: [SheetSize.MEDIUM, SheetSize.LARGE],
        dragBar: true,
        showClose: false,
        backgroundColor: AppTheme.pageBackground,
        onDisappear: (): void => {
          this.failureVisible = false;
        }
      })
    }
    .hideTitleBar(true)
    .opacity(this.pageOpacity)
    .customTransition((operation: NavigationOperation, isEnter: boolean): NavDestinationTransition[] => {
      return [PageMotion.navTransition(operation, isEnter, this.getUIContext(), (value: number): void => {
        this.pageOpacity = value;
      })];
    })
    .backgroundColor(Color.Transparent)
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
    })
  }
}
