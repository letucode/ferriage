import { UiFeedback } from '../common/UiFeedback';
import { PageMotion } from '../common/Motion';
/**
 * 联系人备份设置页。
 * 展示权限、最近备份与运行状态，支持手动备份和自动检查开关。
 */

import { common } from '@kit.AbilityKit';
import { AppTheme, AppType } from '../common/Theme';
import { detailSidePadding, settingsContentWidthOf, scrollBarState } from '../common/UiLayout';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import {
  CONTACT_BACKUP_DEFAULT_DESTINATION,
  ContactBackupResult,
  ContactBackupSettings,
  createDefaultContactBackupSettings,
  normalizeContactBackupDestination
} from '../model/ContactBackupSettings';
import { ContactBackupService, ContactReverifyResult } from '../service/ContactBackupService';
import { CloudService } from '../service/CloudService';
import { ContactBackupStore } from '../service/ContactBackupStore';
import { AccountStore } from '../service/AccountStore';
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
import { BACKUP_AUTO_SUBTITLE, BackupTrigger } from '../common/BackupContract';
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';

/** 联系人备份页说明 */
const CONTACT_HELP_SECTIONS: BackupHelpSection[] = [
  {
    title: $r('app.string.backup_content'),
    lines: [
      $r('app.string.contact_help_content_1'),
      $r('app.string.contact_help_content_2'),
      $r('app.string.contact_help_content_3')
    ]
  },
  {
    title: $r('app.string.backup_auto_check'),
    lines: [
      $r('app.string.contact_help_auto_1'),
      $r('app.string.contact_help_auto_2'),
      $r('app.string.contact_help_auto_3'),
      $r('app.string.contact_help_auto_4')
    ]
  },
  {
    title: $r('app.string.contact_help_fingerprint_title'),
    lines: [
      $r('app.string.contact_help_fingerprint_1'),
      $r('app.string.contact_help_fingerprint_2'),
      $r('app.string.contact_help_fingerprint_3'),
      $r('app.string.contact_help_fingerprint_4')
    ]
  },
  {
    title: $r('app.string.contact_help_cleanup_title'),
    lines: [
      $r('app.string.contact_help_cleanup_1'),
      $r('app.string.contact_help_cleanup_2')
    ]
  }
];

/** 联系人备份页 */
@Component
export struct ContactBackupView {
  @State pageOpacity: number = 0;
  @Prop @Watch('onAccountChanged') account: CloudAccount = createEmptyAccount();
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('contactBackupRunning') @Watch('onRunningChanged') running: boolean = false;
  @StorageProp('contactBackupLabel') progressLabel: string = '';
  @StorageProp('contactBackupCount') runningCount: number = 0;
  @StorageProp('contactBackupError') serviceError: string = '';
  @StorageProp('contactBackupAccount') runningAccountId: string = '';
  @StorageProp('contactBackupAccountName') runningAccountName: string = '';
  @StorageProp('contactBackupStopping') stopping: boolean = false;
  @StorageProp('backupBackgroundError') backgroundError: string = '';
  @State settings: ContactBackupSettings = createDefaultContactBackupSettings();
  @State permissionGranted: boolean = false;
  @State showFolderPicker: boolean = false;
  @State helpVisible: boolean = false;
  @State actionBusy: boolean = false;
  @State reverifying: boolean = false;
  /** 本次立即备份是否强制重新上传（一次性，不写入配置） */
  @State forceReuploadOnce: boolean = false;
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
      this.permissionGranted = ContactBackupService.hasContactsPermission();
      this.loadSettings(context);
    }
  }

  /** 账号变化（切换/后台刷新）时重新加载该账号的设置 */
  private onAccountChanged(): void {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    this.permissionGranted = ContactBackupService.hasContactsPermission();
    this.loadSettings(context).catch((): void => {});
  }

  /** 读取配置 */
  private async loadSettings(context: common.Context): Promise<void> {
    this.settings = await ContactBackupStore.load(context, this.account);
  }

  /** 备份运行状态变化：结束后刷新配置（自动运行完成时也能更新） */
  private onRunningChanged(): void {
    if (this.running) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    this.loadSettings(context).catch((): void => {});
  }

  /** 复制配置，便于整体替换触发刷新 */
  private copySettings(): ContactBackupSettings {
    const source: ContactBackupSettings = this.settings;
    return {
      enabled: source.enabled,
      destination: source.destination,
      wifiOnly: source.wifiOnly,
      lastBackupAt: source.lastBackupAt,
      lastFileName: source.lastFileName,
      lastContactCount: source.lastContactCount,
      lastFingerprint: source.lastFingerprint,
      lastDestination: source.lastDestination,
      lastFailureRemotePath: source.lastFailureRemotePath,
      lastCheckedAt: source.lastCheckedAt,
      autoIntervalMinutes: source.autoIntervalMinutes,
      lastStoppedAt: source.lastStoppedAt,
      lastFailureKind: source.lastFailureKind,
      lastFailureAt: source.lastFailureAt,
      lastFailureText: source.lastFailureText,
      lastFileSize: source.lastFileSize,
      lastFileSha1: source.lastFileSha1,
      lastFailureFingerprint: source.lastFailureFingerprint,
      lastFailureSize: source.lastFailureSize,
      lastFailureSha1: source.lastFailureSha1,
      lastRequireChecksum: source.lastRequireChecksum,
      lastVerifyLevel: source.lastVerifyLevel,
      lastVerifiedAt: source.lastVerifiedAt
    };
  }

  /** 修改并保存配置：只落盘本次变更字段，避免覆盖服务写入的运行状态 */
  private updateSettings(mutate: (target: ContactBackupSettings) => void): void {
    const next: ContactBackupSettings = this.copySettings();
    mutate(next);
    this.settings = next;
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
    ContactBackupStore.update(context, this.account, mutate)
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
    const normalized: string = normalizeContactBackupDestination(path);
    if (normalized === CONTACT_BACKUP_DEFAULT_DESTINATION) {
      try {
        await CloudService.ensureFolder(this.account, normalized);
      } catch (error) {
        // 创建失败提示，但仍保存目标；备份运行时会再次 ensureFolder 兜底
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      }
    }
    this.updateSettings((target: ContactBackupSettings): void => {
      target.destination = normalized;
    });
    this.showFolderPicker = false;
  }

  /** 请求联系人权限 */
  private async ensurePermission(): Promise<boolean> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return false;
    }
    if (this.permissionGranted) {
      return true;
    }
    const granted: boolean = await ContactBackupService.requestContactsPermission(context);
    this.permissionGranted = granted;
    if (!granted) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_contacts_permission').id);
    }
    return granted;
  }

  /** 是否可对上次文件执行“重新校验” */
  private canReverify(): boolean {
    return this.settings.lastFileName.length > 0 &&
      (BackupFailureClassifier.isVerifyKind(this.settings.lastFailureKind) ||
        this.settings.lastRequireChecksum);
  }

  /** 重新校验上次上传的 vCard，不重新上传 */
  private async reverify(): Promise<void> {
    if (this.reverifying) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined) {
      return;
    }
    this.reverifying = true;
    try {
      const result: ContactReverifyResult =
        await ContactBackupService.reverifyLast(context, this.account);
      if (result.ok) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.backup_reverify_passed').id);
      } else {
        UiFeedback.toastText(this.getUIContext(), result.error.length > 0
          ? result.error : Strings.text($r('app.string.backup_reverify_failed').id));
      }
      await this.loadSettings(context);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
    } finally {
      this.reverifying = false;
    }
  }

  /** 立即备份：与自动备份使用同一套增量规则，仅跳过节流 */
  private async startBackup(): Promise<void> {
    if (this.actionBusy) {
      return;
    }
    if (this.isThisAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_running_contacts').id);
      return;
    }
    if (this.isOtherAccountRunning()) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stop_other').id,
        [this.runningNameLabel()]);
      return;
    }
    this.actionBusy = true;
    try {
      if (!await this.ensurePermission()) {
        return;
      }
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context === undefined) {
        return;
      }
      const force: boolean = this.forceReuploadOnce;
      this.forceReuploadOnce = false;
      ContactBackupService.start(context, this.account, BackupTrigger.MANUAL, force)
        .then((result: ContactBackupResult): void => {
          if (result.cancelled) {
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopped_contacts').id);
          } else if (result.error.length > 0) {
            this.toast(result.error);
          } else if (result.skipped) {
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_contact_no_change').id);
          } else {
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_contacts_done').id,
            [result.contactCount]);
          }
          this.loadSettings(context);
        }).catch((error: Error): void => {
          UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
        });
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_backup_start').id);
    } finally {
      this.actionBusy = false;
    }
  }

  /** 自动检查开关：先落盘再启动 */
  private async setAutoEnabled(on: boolean): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    if (on && !await this.ensurePermission()) {
      const denied: ContactBackupSettings = this.copySettings();
      denied.enabled = false;
      this.settings = denied;
      await ContactBackupStore.update(context, this.account, (target: ContactBackupSettings): void => {
        target.enabled = false;
      });
      return;
    }
    const next: ContactBackupSettings = this.copySettings();
    next.enabled = on;
    this.settings = next;
    const saved: boolean = await ContactBackupStore.update(context, this.account,
      (target: ContactBackupSettings): void => {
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

  /** 重置内容指纹二次确认 */
  private confirmResetFingerprint(): void {
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_reset_fingerprint_title'),
      message: $r('app.string.dialog_reset_fingerprint_message'),
      confirmText: $r('app.string.common_reset'),
      danger: true
    }, (): void => {
      this.resetFingerprint();
    });
  }

  /** 执行指纹重置 */
  private async resetFingerprint(): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    await ContactBackupService.resetFingerprint(context, this.account);
    await this.loadSettings(context);
    UiFeedback.toast(this.getUIContext(), $r('app.string.backup_fingerprint_reset').id);
  }

  /** 最近备份时间 */
  private lastBackupLabel(): string {
    const value: number = this.settings.lastBackupAt;
    if (value <= 0) {
      return Strings.text($r('app.string.backup_not_completed').id);
    }
    return Strings.text($r('app.string.backup_last_completed').id, [this.formatDate(value)]);
  }

  /** 最近备份文件名 */
  private lastFileName(): string {
    return this.settings.lastFileName;
  }

  /** 最近联系人数量 */
  private lastCount(): number {
    if (this.running) {
      return this.runningCount;
    }
    return this.settings.lastContactCount;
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

  /** 上次中断提示 */
  private stoppedProgressLabel(): string {
    const value: number = this.settings.lastStoppedAt;
    if (value <= 0) {
      return '';
    }
    return Strings.text($r('app.string.backup_last_interrupted').id, [this.formatDate(value)]);
  }

  /** 是否展示上次失败原因（跨重启保留） */
  private hasFailureDetail(): boolean {
    return this.serviceError.length > 0 || this.settings.lastFailureAt > 0;
  }

  @Builder
  /** 状态卡片 */
  StatusCard() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.person'))
          .fontSize(AppType.displaySm)
          .fontColor([this.running ? AppTheme.accent : AppTheme.textSecondary])
        Column({ space: 2 }) {
          Text(this.running
            ? (this.isThisAccountRunning()
              ? (this.stopping ? Strings.text($r('app.string.backup_stopping').id) : Strings.text($r('app.string.backup_contacts_running').id))
              : Strings.text($r('app.string.backup_for_account').id, [this.runningNameLabel()]))
            : (this.settings.enabled ? Strings.text($r('app.string.backup_auto_on').id) : Strings.text($r('app.string.settings_contact_backup').id)))
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text(this.running
            ? (this.isThisAccountRunning() ? Strings.text($r('app.string.backup_foreground_only').id)
        : Strings.text($r('app.string.backup_other_running_hint').id))
            : this.lastBackupLabel())
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      if (!this.permissionGranted) {
        Column({ space: 8 }) {
          Text($r('app.string.perm_contacts_rationale'))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          Button($r('app.string.action_grant_contacts'))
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
        Row({ space: 10 }) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(AppTheme.accent)
          Text(this.progressLabel)
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.runningCount > 0) {
            Text($r('app.string.backup_contacts_read', this.runningCount))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
          }
        }
        .width('100%')
      } else if (this.isOtherAccountRunning()) {
        Column({ space: 6 }) {
          Text($r('app.string.backup_running_contacts_for', this.runningNameLabel()))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          Text($r('app.string.backup_stop_other_contacts_hint'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
        }
        .width('100%')
      } else {
        Column({ space: 4 }) {
          Row() {
            Text($r('app.string.backup_files_title'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(this.lastFileName().length > 0
          ? this.lastFileName() : $r('app.string.backup_none'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          Row() {
            Text($r('app.string.backup_contact_count'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(this.lastCount() > 0 ? Strings.plural($r('app.plural.backup_count_people').id,
              this.lastCount(), [this.lastCount()]) : '—')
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
        }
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
            if (this.stopping) {
              return;
            }
            ContactBackupService.cancel();
            UiFeedback.toast(this.getUIContext(), $r('app.string.backup_stopping_now').id);
          })
      }

      if (this.hasFailureDetail() && !this.running) {
        Column({ space: 6 }) {
          Text(BackupFailureClassifier.title(this.settings.lastFailureKind))
            .fontSize(AppType.captionLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.danger)
            .width('100%')
          Text(BackupFailureClassifier.suggestion(this.settings.lastFailureKind))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          Row({ space: 8 }) {
            if (this.canReverify()) {
              Button($r('app.string.backup_failure_reverify_item'))
                .height(34)
                .fontSize(AppType.caption)
                .fontColor(AppTheme.textPrimary)
                .backgroundColor(AppTheme.surfaceCard)
                .borderRadius(10)
                .enabled(!this.reverifying)
                .onClick((): void => {
                  this.reverify();
                })
            }
            Button($r('app.string.backup_failure_retry_backup'))
              .layoutWeight(1)
              .height(34)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.accent)
              .backgroundColor(AppTheme.accentSoft)
              .borderRadius(10)
              .onClick((): void => {
                this.startBackup();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(AppTheme.inputBackground)
      }

      if (this.running && this.backgroundError.length > 0) {
        Text(this.backgroundError)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.danger)
          .width('100%')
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
      sections: CONTACT_HELP_SECTIONS,
      onClose: (): void => {
        this.helpVisible = false;
      }
    })
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Center }) {
        Column() {
          SettingsPageHeader({
            sidePadding: this.sidePad(),
            title: $r('app.string.backup_contact_title'),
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
              SettingsPageHint({ text: $r('app.string.backup_contact_hint') })
            }

            ListItem() {
              this.StatusCard()
            }

            ListItem() {
              BackupActionCard({
                running: this.isThisAccountRunning(),
                subtitle: $r('app.string.backup_contact_action_subtitle'),
                forceSubtitle: $r('app.string.backup_contact_force_subtitle'),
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
                  this.updateSettings((target: ContactBackupSettings): void => {
                    target.autoIntervalMinutes = minutes;
                  });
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
                  this.updateSettings((target: ContactBackupSettings): void => {
                    target.wifiOnly = on;
                  });
                }
              })
            }

            ListItem() {
              SettingsSectionLabel({ label: $r('app.string.backup_section_records') })
            }
            ListItem() {
              BackupRecordRow({
                rowIcon: $r('sys.symbol.person_badge_checkmark'),
                title: $r('app.string.backup_fingerprint'),
                subtitle: $r('app.string.backup_fingerprint_hint'),
                actionLabel: $r('app.string.common_reset'),
                recordEnabled: !this.isThisAccountRunning(),
                onAction: (): void => {
                  this.confirmResetFingerprint();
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
            defaultFolderName: CONTACT_BACKUP_DEFAULT_DESTINATION,
            needsFileCreate: true,
            needsFolderCreate: true,
            rootLabel: $r('app.string.backup_root_folder'),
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
