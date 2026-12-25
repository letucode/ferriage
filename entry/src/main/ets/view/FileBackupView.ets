import { UiFeedback } from '../common/UiFeedback';
import { PageMotion } from '../common/Motion';
/**
 * 文件夹备份设置页。
 * 管理用户授权的备份文件夹、手动/自动备份、目标目录与选项。
 */

import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
import { common } from '@kit.AbilityKit';
import { fileShare, picker } from '@kit.CoreFileKit';
import { AppTheme, AppType } from '../common/Theme';
import { detailSidePadding, scrollBarState, setHandCursor, settingsContentWidthOf } from '../common/UiLayout';
import { isActivateKey } from '../common/Interaction';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import {
  createDefaultFileBackupSettings,
  FILE_BACKUP_DEFAULT_DESTINATION,
  FileBackupResult,
  FileBackupSettings,
  FileBackupSource,
  normalizeFileBackupDestination
} from '../model/FileBackupSettings';
import { AccountStore } from '../service/AccountStore';
import { FileBackupFailure, FileBackupRepository } from '../service/FileBackupRepository';
import { FileBackupService } from '../service/FileBackupService';
import { CloudService } from '../service/CloudService';
import { FileBackupStore } from '../service/FileBackupStore';
import { BackupFailureClassifier } from '../service/BackupFailureClassifier';
import { FolderPickerSheet } from './components/FolderPickerSheet';
import { SettingsPageHeader, SettingsPageHint, SettingsSectionLabel } from './components/SettingsPageChrome';
import { BackupToggleRow } from './components/backup/BackupToggleRow';
import { BackupActionCard } from './components/backup/BackupActionCard';
import { BackupIntervalCard } from './components/backup/BackupIntervalCard';
import { BackupDestinationRow } from './components/backup/BackupDestinationRow';
import { BackupRecordRow } from './components/backup/BackupRecordRow';
import { BackupHelpSection } from './components/backup/BackupHelpView';
import { BackupHelpSheet } from './components/backup/BackupHelpSheet';
import { BackupFailureSheet, BackupFailureItem } from './components/backup/BackupFailureSheet';
import { BACKUP_AUTO_SUBTITLE, BackupTrigger } from '../common/BackupContract';

/** 文件夹备份页说明 */
const FILE_HELP_SECTIONS: BackupHelpSection[] = [
  {
    title: $r('app.string.backup_content'),
    lines: [
      $r('app.string.file_help_content_1'),
      $r('app.string.file_help_content_2'),
      $r('app.string.file_help_content_3'),
      $r('app.string.file_help_content_4')
    ]
  },
  {
    title: $r('app.string.backup_auto_check'),
    lines: [
      $r('app.string.file_help_auto_1'),
      $r('app.string.file_help_auto_2'),
      $r('app.string.file_help_auto_3'),
      $r('app.string.file_help_auto_4')
    ]
  },
  {
    title: $r('app.string.backup_incremental_title'),
    lines: [
      $r('app.string.file_help_incremental_1'),
      $r('app.string.file_help_incremental_2'),
      $r('app.string.file_help_incremental_3'),
      $r('app.string.file_help_incremental_4'),
      $r('app.string.file_help_incremental_5'),
      $r('app.string.file_help_incremental_6'),
      $r('app.string.file_help_incremental_7')
    ]
  },
  {
    title: $r('app.string.file_help_cleanup_title'),
    lines: [
      $r('app.string.file_help_cleanup_1'),
      $r('app.string.file_help_cleanup_2'),
      $r('app.string.file_help_cleanup_3')
    ]
  }
];

/** 文件夹备份页 */
@Component
export struct FileBackupView {
  @State pageOpacity: number = 0;
  @Prop @Watch('onAccountChanged') account: CloudAccount = createEmptyAccount();
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('fileBackupRunning') @Watch('onRunningChanged') running: boolean = false;
  @StorageProp('fileBackupScanned') scanned: number = 0;
  @StorageProp('fileBackupTotal') total: number = 0;
  @StorageProp('fileBackupProcessed') processed: number = 0;
  @StorageProp('fileBackupSuccess') success: number = 0;
  @StorageProp('fileBackupSkipped') skipped: number = 0;
  @StorageProp('fileBackupFailed') failed: number = 0;
  @StorageProp('fileBackupLabel') progressLabel: string = '';
  @StorageProp('fileBackupError') serviceError: string = '';
  @StorageProp('backupBackgroundActive') backgroundActive: boolean = false;
  @StorageProp('backupBackgroundError') backgroundError: string = '';
  @StorageProp('fileBackupAccount') runningAccountId: string = '';
  @StorageProp('fileBackupAccountName') runningAccountName: string = '';
  @StorageProp('fileBackupStopping') stopping: boolean = false;
  @State settings: FileBackupSettings = createDefaultFileBackupSettings();
  @State invalidUris: string[] = [];
  @State historyCount: number = 0;
  @State failedCount: number = 0;
  @State failures: FileBackupFailure[] = [];
  @State failureVisible: boolean = false;
  @State failureBusy: boolean = false;
  @State showFolderPicker: boolean = false;
  @State helpVisible: boolean = false;
  @State actionBusy: boolean = false;
  @State addingSource: boolean = false;
  /** 本次立即备份是否强制重新上传（一次性，不写入配置） */
  @State forceReuploadOnce: boolean = false;
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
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
    this.loadSettings(context).catch((): void => {});
    this.refreshHistory(context).catch((): void => {});
  }

  /** 读取配置并校验源授权 */
  private async loadSettings(context: common.Context): Promise<void> {
    this.settings = await FileBackupStore.load(context, this.account);
    await this.validateSources();
  }

  /** 校验各源持久化授权是否有效 */
  private async validateSources(): Promise<void> {
    const invalid: string[] = [];
    for (let index = 0; index < this.settings.sources.length; index++) {
      const source: FileBackupSource = this.settings.sources[index];
      const policies: fileShare.PolicyInfo[] = [{
        uri: source.uri,
        operationMode: fileShare.OperationMode.READ_MODE
      }];
      try {
        await fileShare.activatePermission(policies);
      } catch (activateError) {
        // 激活失败不直接判定，交由 check 结果决定（与服务端 activateSources 一致）
      }
      try {
        const states: boolean[] = await fileShare.checkPersistentPermission(policies);
        if (states.length === 0 || !states[0]) {
          invalid.push(source.uri);
        }
      } catch (checkError) {
        // 检查异常多为系统临时错误，与服务端一致：保留该源，不误标未授权
      }
    }
    this.invalidUris = invalid;
  }

  /** 刷新已上传文件数量与失败项详情 */
  private async refreshHistory(context: common.Context): Promise<void> {
    try {
      await FileBackupRepository.open(context);
      const accountKey: string = AccountStore.accountId(this.account);
      this.historyCount = await FileBackupRepository.countUploaded(accountKey);
      const failures: FileBackupFailure[] = await FileBackupRepository.listFailures(accountKey);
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
  private copySettings(): FileBackupSettings {
    const source: FileBackupSettings = this.settings;
    return {
      enabled: source.enabled,
      wifiOnly: source.wifiOnly,
      destination: source.destination,
      sources: source.sources,
      includeHidden: source.includeHidden,
      lastBackupAt: source.lastBackupAt,
      lastCheckedAt: source.lastCheckedAt,
      autoIntervalMinutes: source.autoIntervalMinutes,
      lastFileCount: source.lastFileCount,
      lastScanFailed: source.lastScanFailed,
      lastRunDone: source.lastRunDone,
      lastRunTotal: source.lastRunTotal,
      lastRunStoppedAt: source.lastRunStoppedAt,
      lastRunResumable: source.lastRunResumable
    };
  }

  /** 修改并保存配置：只落盘本次变更字段，避免覆盖服务写入的运行状态 */
  private updateSettings(mutate: (target: FileBackupSettings) => void): void {
    const next: FileBackupSettings = this.copySettings();
    mutate(next);
    this.settings = next;
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
    FileBackupStore.update(context, this.account, mutate)
      .then((saved: boolean): void => {
        if (!saved) {
          this.loadSettings(context).catch((): void => {});
        }
      })
      .catch((): void => {
        this.loadSettings(context).catch((): void => {});
      });
  }
  }

  /** 应用选择的备份目录：确认默认目录时若不存在则静默创建 */
  private async applyDestination(path: string): Promise<void> {
    const normalized: string = normalizeFileBackupDestination(path);
    if (normalized === FILE_BACKUP_DEFAULT_DESTINATION) {
      try {
        await CloudService.ensureFolder(this.account, normalized);
      } catch (error) {
        // 创建失败提示，但仍保存目标；备份运行时会再次 ensureFolder 兜底
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      }
    }
    this.updateSettings((target: FileBackupSettings): void => {
      target.destination = normalized;
    });
    this.showFolderPicker = false;
  }

  /** 添加备份文件夹 */
  private async addFolder(): Promise<void> {
    if (this.addingSource) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined) {
      return;
    }
    this.addingSource = true;
    try {
      const options = new picker.DocumentSelectOptions();
      options.selectMode = picker.DocumentSelectMode.FOLDER;
      options.maxSelectNumber = 1;
      const uris: string[] = await new picker.DocumentViewPicker(context).select(options);
      if (uris.length === 0) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_select_folder_hint').id);
        return;
      }
      const name: string = await FileBackupService.addSource(context, this.account, uris[0]);
      await this.loadSettings(context);
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_folder_added').id, [name]);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_add_folder').id);
    } finally {
      this.addingSource = false;
    }
  }

  /** 二次确认后移除备份源 */
  private confirmRemoveSource(source: FileBackupSource): void {
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_remove_source_title'),
      message: $r('app.string.dialog_remove_source_message', source.name),
      confirmText: $r('app.string.common_remove'),
      danger: true
    }, (): void => {
      this.removeSource(source);
    });
  }

  /** 执行移除 */
  private async removeSource(source: FileBackupSource): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    try {
      await FileBackupService.removeSource(context, this.account, source);
      await this.loadSettings(context);
      await this.refreshHistory(context);
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_folder_removed').id);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_remove_folder').id);
    }
  }

  /** 开始手动备份 */
  private async startBackup(retryFailedOnly: boolean = false): Promise<void> {
    if (this.actionBusy) {
      return;
    }
    if (this.isThisAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_running_files').id);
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
    if (this.settings.sources.length === 0) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_need_folder').id);
      return;
    }
    if (retryFailedOnly && this.failedCount === 0) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_no_retryable').id);
      return;
    }
    this.actionBusy = true;
    try {
      const force: boolean = this.forceReuploadOnce;
      this.forceReuploadOnce = false;
      FileBackupService.start(context, this.account, BackupTrigger.MANUAL, force, retryFailedOnly)
        .then((result: FileBackupResult): void => {
        if (result.error.length > 0) {
          this.toast(result.error);
        } else if (result.cancelled) {
          UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopped_files').id);
        } else if (retryFailedOnly && result.failed > 0) {
          UiFeedback.toast(this.getUIContext(), $r('app.string.backup_retry_still_failed').id,
            [result.failed]);
          this.failureVisible = true;
        } else {
          UiFeedback.toast(this.getUIContext(), $r('app.string.backup_files_done').id,
        [result.uploaded, result.skipped, result.failed]);
          if (result.scanFailed > 0) {
            UiFeedback.toastText(this.getUIContext(),
              Strings.plural($r('app.plural.backup_scan_failed_items').id,
                result.scanFailed, [result.scanFailed]));
          }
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

  /** 停止当前备份 */
  private stopBackup(): void {
    if (this.stopping) {
      return;
    }
    FileBackupService.cancel();
    UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopping_now').id);
  }

  /** 失败项展示名：源名 / 相对路径 */
  private failureDisplayName(failure: FileBackupFailure): string {
    let sourceName: string = '';
    for (let index = 0; index < this.settings.sources.length; index++) {
      if (this.settings.sources[index].uri === failure.sourceUri) {
        sourceName = this.settings.sources[index].name;
        break;
      }
    }
    return sourceName.length > 0
      ? `${sourceName} / ${failure.relativePath}` : failure.relativePath;
  }

  /** 按 key 查找失败项 */
  private findFailure(key: string): FileBackupFailure | null {
    for (let index = 0; index < this.failures.length; index++) {
      if (this.failures[index].key() === key) {
        return this.failures[index];
      }
    }
    return null;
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
      const failure: FileBackupFailure = this.failures[index];
      const item: BackupFailureItem = new BackupFailureItem();
      item.key = failure.key();
      item.displayName = this.failureDisplayName(failure);
      item.reasonKind = failure.reasonKind;
      item.attempts = failure.attempts;
      item.canVerify = failure.remotePath.length > 0 &&
        (BackupFailureClassifier.isVerifyKind(failure.reasonKind) || failure.requireChecksum) &&
        this.destinationContains(failure.remotePath);
      items.push(item);
    }
    return items;
  }

  /** 仅重试指定失败项 */
  private async retryOne(key: string): Promise<void> {
    if (this.failureBusy) {
      return;
    }
    if (this.isThisAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_running_files').id);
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
      const result: FileBackupResult =
        await FileBackupService.start(context, this.account, BackupTrigger.MANUAL, false, true, key);
      if (result.error.length > 0) {
        this.toast(result.error);
      } else if (result.empty) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_no_retryable').id);
      } else if (result.failed > 0) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_retry_item_failed').id);
      } else if (result.cancelled) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopped_files').id);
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

  /** 忽略指定失败项：后续备份不再尝试该文件 */
  private async ignoreOne(key: string): Promise<void> {
    if (this.failureBusy) {
      return;
    }
    const failure: FileBackupFailure | null = this.findFailure(key);
    const context = this.getUIContext().getHostContext();
    if (failure === null || context === undefined) {
      return;
    }
    this.failureBusy = true;
    try {
      await FileBackupRepository.ignoreFailure(AccountStore.accountId(this.account),
        failure.sourceUri, failure.relativePath);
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
    return Strings.text($r('app.string.backup_last_processed').id, [this.settings.lastRunDone, this.settings.lastRunTotal]);
  }

  /** 自动备份开关：先落盘再启动，避免服务读到旧配置 */
  private async setAutoEnabled(on: boolean): Promise<void> {
    if (on && this.settings.sources.length === 0) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_need_folder').id);
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    const next: FileBackupSettings = this.copySettings();
    next.enabled = on;
    this.settings = next;
    const saved: boolean = await FileBackupStore.update(context, this.account,
      (target: FileBackupSettings): void => {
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

  /** 清除增量记录 */
  private confirmClearHistory(): void {
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_clear_history_title'),
      message: $r('app.string.dialog_clear_history_files_message'),
      confirmText: $r('app.string.common_clear'),
      danger: true
    }, (): void => {
      this.clearHistory();
    });
  }

  /** 执行清除历史 */
  private async clearHistory(): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    await FileBackupService.clearHistory(context, this.account);
    await this.loadSettings(context);
    await this.refreshHistory(context);
    UiFeedback.toast(this.getUIContext(), $r('app.string.backup_history_cleared').id);
  }

  /** 最近备份文案 */
  private lastBackupLabel(): string {
    if (this.settings.lastBackupAt <= 0) {
      return Strings.text($r('app.string.backup_not_checked').id);
    }
    return Strings.text($r('app.string.backup_last_checked').id, [this.formatDate(this.settings.lastBackupAt)]);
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

  @Builder
  /** 状态卡片 */
  StatusCard() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.folder'))
          .fontSize(AppType.displaySm)
          .fontColor([this.running ? AppTheme.accent : AppTheme.textSecondary])
        Column({ space: 2 }) {
          Text(this.running
            ? (this.isThisAccountRunning()
              ? (this.stopping ? Strings.text($r('app.string.backup_stopping').id) : Strings.text($r('app.string.backup_folder_running').id))
              : Strings.text($r('app.string.backup_for_account').id, [this.runningNameLabel()]))
            : (this.settings.enabled ? Strings.text($r('app.string.backup_auto_on').id) : Strings.text($r('app.string.settings_file_backup').id)))
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text(this.running
            ? (this.isThisAccountRunning()
              ? (this.backgroundActive ? Strings.text($r('app.string.backup_background_active').id) : Strings.text($r('app.string.backup_foreground_only').id))
              : Strings.text($r('app.string.backup_other_running_hint').id))
            : this.lastBackupLabel())
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      if (this.isThisAccountRunning()) {
        Column({ space: 8 }) {
          Row() {
            Text(this.total > 0 ? $r('app.string.backup_files_progress', this.processed, this.total)
          : $r('app.string.backup_scanned', this.scanned))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(this.total > 0 ? Strings.text($r('app.string.backup_percent').id, [this.progressPercent()]) + '%'
          : Strings.text($r('app.string.backup_scanning').id))
              .fontSize(AppType.captionLg)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.accent)
          }
          .width('100%')

          Progress({
            value: this.total > 0 ? this.progressPercent() : 0,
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
          Text($r('app.string.backup_running_files_for', this.runningNameLabel(), this.processed, this.total))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          Text($r('app.string.backup_stop_other_files_hint'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
        }
        .width('100%')
      } else {
        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.backup_recent_scan_count'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(this.settings.lastFileCount > 0
          ? Strings.plural($r('app.plural.backup_count_items').id,
            this.settings.lastFileCount, [this.settings.lastFileCount]) : '—')
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textPrimary)
          }
          .width('100%')
          Row() {
            Text($r('app.string.backup_section_records'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text($r('app.string.backup_history_count_files', this.historyCount))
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
          if (this.invalidUris.length > 0) {
            Text(Strings.plural($r('app.plural.backup_unauthorized_sources').id,
              this.invalidUris.length, [this.invalidUris.length]))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.danger)
              .width('100%')
          }
          if (this.settings.lastScanFailed > 0) {
            Text(Strings.plural($r('app.plural.backup_scan_failed_items').id,
              this.settings.lastScanFailed, [this.settings.lastScanFailed]))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.danger)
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
          ? Strings.text($r('app.string.backup_stopping_short').id)
          : (this.isOtherAccountRunning()
        ? Strings.text($r('app.string.backup_stop_for_account').id, [this.runningNameLabel()]) : Strings.text($r('app.string.backup_stop').id)))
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

  @Builder
  /** 备份源行 */
  SourceRow(source: FileBackupSource) {
    Row({ space: 10 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.folder'))
          .fontSize(AppType.bodyLg)
          .fontColor([this.invalidUris.indexOf(source.uri) >= 0 ? AppTheme.danger : AppTheme.accent])
      }
      .width(34)
      .height(34)
      .borderRadius(11)
      .backgroundColor(this.invalidUris.indexOf(source.uri) >= 0
        ? 'rgba(217, 83, 79, 0.10)' : AppTheme.accentSoft)

      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(source.name)
            .fontSize(AppType.bodySm)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.invalidUris.indexOf(source.uri) >= 0) {
            Text($r('app.string.backup_unauthorized'))
              .fontSize(AppType.microXs)
              .fontColor(AppTheme.danger)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
              .backgroundColor('rgba(217, 83, 79, 0.10)')
          }
        }
        .width('100%')

        Text(this.invalidUris.indexOf(source.uri) >= 0
          ? $r('app.string.backup_unauthorized_hint') : $r('app.string.backup_source_readable'))
          .fontSize(AppType.micro)
          .fontColor(this.invalidUris.indexOf(source.uri) >= 0 ? AppTheme.danger : AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text($r('app.string.common_remove'))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.danger)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .borderRadius(9)
        .backgroundColor('rgba(217, 83, 79, 0.08)')
        .border({ width: 2, color: Color.Transparent })
        .hoverEffect(HoverEffect.Highlight)
        .enabled(!this.running)
        .opacity(this.running ? 0.5 : 1)
        .focusable(!this.running)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.danger })
          }
        })
        .onHover((isHover: boolean) => {
          setHandCursor(isHover && !this.running);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (!this.running && isActivateKey(event)) {
            this.confirmRemoveSource(source);
            return true;
          }
          return false;
        })
        .onClick(() => {
          if (!this.running) {
            this.confirmRemoveSource(source);
          }
        })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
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
      sections: FILE_HELP_SECTIONS,
      onClose: (): void => {
        this.helpVisible = false;
      }
    })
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
            title: $r('app.string.backup_folder_title'),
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
              SettingsPageHint({ text: $r('app.string.backup_file_hint') })
            }

            ListItem() {
              this.StatusCard()
            }

            ListItem() {
              BackupActionCard({
                running: this.isThisAccountRunning(),
                actionEnabled: !this.actionBusy && this.settings.sources.length > 0 &&
                  !this.isOtherAccountRunning(),
                disabledHint: this.settings.sources.length === 0
                  ? Strings.text($r('app.string.backup_add_source_hint').id)
                  : (this.isOtherAccountRunning()
                    ? Strings.text($r('app.string.backup_stop_first').id, [this.runningNameLabel()]) : ''),
                forceReupload: this.forceReuploadOnce,
                forceEnabled: !this.running,
                onToggleForce: (on: boolean): void => {
                  this.forceReuploadOnce = on;
                },
                onAction: (): void => {
                  this.startBackup();
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_section_auto') })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.arrow_clockwise'),
                rowTitle: $r('app.string.backup_auto_check'),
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
                  this.updateSettings((target: FileBackupSettings): void => {
                    target.autoIntervalMinutes = minutes;
                  });
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_section_content') })
            }
            if (this.settings.sources.length === 0) {
              ListItem() {
                Column({ space: 4 }) {
                  Text($r('app.string.backup_not_added'))
                    .fontSize(AppType.sub)
                    .fontColor(AppTheme.textSecondary)
                  Text($r('app.string.backup_add_folder_hint'))
                    .fontSize(AppType.caption)
                    .fontColor(AppTheme.textTertiary)
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 14, bottom: 14 })
                .borderRadius(AppTheme.radiusCard)
                .backgroundColor(AppTheme.surfaceCard)
                .border({ width: 1, color: AppTheme.strokeSoft })
              }
            }
            ForEach(this.settings.sources, (source: FileBackupSource) => {
              ListItem() {
                this.SourceRow(source)
              }
            }, (source: FileBackupSource): string => source.uri)
            ListItem() {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.folder_badge_plus'))
                  .fontSize(AppType.bodyLg)
                  .fontColor([AppTheme.accent])
                Text(this.addingSource ? $r('app.string.backup_adding') : $r('app.string.backup_add_folder'))
                  .fontSize(AppType.bodySm)
                  .fontColor(AppTheme.accent)
              }
              .width('100%')
              .height(44)
              .justifyContent(FlexAlign.Center)
              .borderRadius(AppTheme.radiusCard)
              .backgroundColor(AppTheme.accentSoft)
              .border({ width: 1, color: AppTheme.accent })
              .hoverEffect(HoverEffect.Highlight)
              .opacity(this.addingSource ? 0.5 : 1)
              .enabled(!this.addingSource && !this.running)
              .focusable(!this.addingSource && !this.running)
              .stateStyles({
                focused: {
                  .border({ width: 2, color: AppTheme.accent })
                }
              })
              .onHover((isHover: boolean) => {
                setHandCursor(isHover && !this.addingSource && !this.running);
              })
              .onKeyEvent((event: KeyEvent) => {
                if (!this.addingSource && !this.running && isActivateKey(event)) {
                  this.addFolder();
                  return true;
                }
                return false;
              })
              .onClick(() => {
                if (!this.addingSource && !this.running) {
                  this.addFolder();
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_section_location') })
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
              SettingsSectionLabel({ label: $r('app.string.backup_section_options') })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.wifi'),
                rowTitle: $r('app.string.backup_option_wifi'),
                rowSubtitle: $r('app.string.backup_option_wifi_hint'),
                rowOn: this.settings.wifiOnly,
                rowEnabled: !this.isThisAccountRunning(),
                onChange: (on: boolean): void => {
                  this.updateSettings((target: FileBackupSettings): void => {
                    target.wifiOnly = on;
                  });
                }
              })
            }
            ListItem() {
              BackupToggleRow({
                rowIcon: $r('sys.symbol.eye_slash'),
                rowTitle: $r('app.string.backup_option_hidden'),
                rowSubtitle: $r('app.string.backup_option_hidden_hint'),
                rowOn: this.settings.includeHidden,
                rowEnabled: !this.isThisAccountRunning(),
                onChange: (on: boolean): void => {
                  this.updateSettings((target: FileBackupSettings): void => {
                    target.includeHidden = on;
                  });
                }
              })
            }
            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_section_records') })
            }
            ListItem() {
              BackupRecordRow({
                rowIcon: $r('sys.symbol.doc_text'),
                title: $r('app.string.backup_file_records'),
                subtitle: $r('app.string.backup_history_count_files', this.historyCount),
                actionLabel: $r('app.string.common_clear'),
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
            title: $r('app.string.backup_select_root'),
            initialPath: this.settings.destination,
            defaultFolderName: FILE_BACKUP_DEFAULT_DESTINATION,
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
