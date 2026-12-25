import { AppTheme, AppType, formatBytes, prettyHost } from '../../../common/Theme';
import { PageMotion } from '../../../common/Motion';
import { scrollBarState, setHandCursor } from '../../../common/UiLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { BackupCoordinator } from '../../../common/BackupCoordinator';
import { UiFeedback } from '../../../common/UiFeedback';
import { accountUserId, CloudAccount, createEmptyAccount } from '../../../model/Models';
import { AccountStore } from '../../../service/AccountStore';
import { AvatarBubble } from '../AvatarBubble';
import { SettingsPageHeader, SettingsPageHint } from '../SettingsPageChrome';
import { AccountCacheSection } from './AccountCacheSection';
import { Strings } from '../../../common/Strings';

/** 账号详情页：Navigation 路由，覆盖底部 Tab 栏 */
@Component
export struct AccountDetailView {
  @State pageOpacity: number = 0;
  @Prop accountId: string = '';
  @Prop accounts: CloudAccount[] = [];
  @Prop current: CloudAccount = createEmptyAccount();
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  onSwitchAccount: (id: string) => void = () => {};
  onLogout: () => void = () => {};
  onRemoveAccount: (id: string) => void = () => {};
  onReauthAccount: (account: CloudAccount) => void = () => {};
  onOpenTrash: () => void = () => {};
  onOpenCache: (id: string) => void = () => {};
  @State cacheRevision: number = 0;
  private pathStack: NavPathStack = new NavPathStack();

  /** 当前详情账号 */
  private target(): CloudAccount {
    const found: CloudAccount | null = AccountStore.findById(this.accounts, this.accountId);
    if (found !== null) {
      return found;
    }
    if (this.current.loggedIn && AccountStore.accountId(this.current) === this.accountId) {
      return this.current;
    }
    return createEmptyAccount();
  }

  /** 是否当前账号 */
  private isCurrent(item: CloudAccount): boolean {
    return this.current.loggedIn &&
      AccountStore.accountId(item) === AccountStore.accountId(this.current);
  }

  /** ResourceStr 是否有内容 */
  private hasText(value: ResourceStr): boolean {
    return typeof value === 'string' ? value.length > 0 : true;
  }

  /** 配额使用百分比 */
  private quotaPercentOf(item: CloudAccount): number {
    if (item.quotaTotal <= 0) {
      return 0;
    }
    const percent: number = item.quotaUsed / item.quotaTotal * 100;
    return percent > 100 ? 100 : percent;
  }

  /** 总空间文案 */
  private quotaTotalLabel(item: CloudAccount): string {
    if (item.quotaTotal === -3) {
      return Strings.text($r('app.string.settings_quota_unlimited').id);
    }
    if (item.quotaTotal <= 0) {
      return Strings.text($r('app.string.settings_quota_unavailable').id);
    }
    return formatBytes(item.quotaTotal);
  }

  /** 二次确认后移除账号 */
  private confirmRemoveAccount(): void {
    const target: CloudAccount = this.target();
    const backupHint: string = BackupCoordinator.isAnyRunning()
      ? Strings.text($r('app.string.settings_hint_remove').id) : '';
    UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.settings_remove_title'),
      message: Strings.text($r('app.string.settings_remove_message').id) + backupHint,
      confirmText: $r('app.string.action_remove'),
      cancelText: $r('app.string.common_cancel'),
      danger: true
    }, (): void => {
      this.onRemoveAccount(AccountStore.accountId(target));
    });
  }

  /** 二次确认后设为当前账号 */
  private confirmSwitchAccount(): void {
    const target: CloudAccount = this.target();
    const backupHint: string = BackupCoordinator.isAnyRunning()
      ? Strings.text($r('app.string.settings_hint_switch').id) : '';
    UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.settings_switch_title'),
      message: Strings.text($r('app.string.settings_switch_message').id) + backupHint,
      confirmText: $r('app.string.action_switch'),
      cancelText: $r('app.string.common_cancel'),
      danger: false
    }, (): void => {
      this.onSwitchAccount(AccountStore.accountId(target));
    });
  }

  /** 二次确认后退出登录 */
  private confirmLogout(): void {
    const backupHint: string = BackupCoordinator.isAnyRunning()
      ? Strings.text($r('app.string.settings_hint_signout').id) : '';
    UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.settings_signout_title'),
      message: Strings.text($r('app.string.settings_signout_message').id) + backupHint,
      confirmText: $r('app.string.action_signout'),
      cancelText: $r('app.string.common_cancel'),
      danger: true
    }, (): void => {
      this.onLogout();
    });
  }

  @Builder
  /** 通用设置行 */
  SettingRow(icon: Resource, title: ResourceStr, subtitle: ResourceStr, value: ResourceStr,
    danger: boolean, action: () => void, imageIcon: boolean = false) {
    Row({ space: 12 }) {
      Stack() {
        if (imageIcon) {
          Image(icon)
            .width(18)
            .height(18)
            .objectFit(ImageFit.Contain)
            .fillColor(danger ? AppTheme.danger : AppTheme.accent)
        } else {
          SymbolGlyph(icon)
            .fontSize(AppType.headline)
            .fontColor([danger ? AppTheme.danger : AppTheme.accent])
        }
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(danger ? 'rgba(217, 83, 79, 0.10)' : AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text(title)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(danger ? AppTheme.danger : AppTheme.textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.hasText(subtitle)) {
          Text(subtitle)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.hasText(value)) {
        Text(value)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .maxLines(1)
      }
      if (!danger) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(AppType.iconChevron)
          .fontColor([AppTheme.textTertiary])
      }
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onClick(action)
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        action();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 存储空间卡片 */
  StorageBlock(target: CloudAccount) {
    Column({ space: 10 }) {
      Row() {
        Text($r('app.string.settings_storage'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        Blank()
        if (target.quotaTotal > 0) {
          Text(`${Math.round(this.quotaPercentOf(target))}%`)
            .fontSize(AppType.caption)
            .fontColor(this.quotaPercentOf(target) >= 90
              ? AppTheme.danger : AppTheme.accent)
            .maxLines(1)
        }
      }
      .width('100%')

      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text($r('app.string.settings_used'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
          Text(formatBytes(target.quotaUsed))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 2 }) {
          Text($r('app.string.settings_total'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
            .textAlign(TextAlign.End)
          Text(this.quotaTotalLabel(target))
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .textAlign(TextAlign.End)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')

      if (target.quotaTotal > 0) {
        Progress({
          value: this.quotaPercentOf(target),
          total: 100,
          type: ProgressType.Linear
        })
          .width('100%')
          .height(6)
          .color(this.quotaPercentOf(target) >= 90 ? AppTheme.danger : AppTheme.accent)
          .backgroundColor(AppTheme.accentSoft)
          .borderRadius(3)
          .style({ strokeWidth: 6 })
      } else if (target.quotaTotal === -3) {
        Column()
          .width('100%')
          .height(6)
          .borderRadius(3)
          .backgroundColor(AppTheme.accentSoft)
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @Builder
  /** 详情内容 */
  DetailContent(target: CloudAccount) {
    List({ space: 12 }) {
      if (this.isCurrent(target)) {
        ListItem() {
          SettingsPageHint({ text: $r('app.string.settings_account_hint') })
        }
      }

      ListItem() {
        Row({ space: 14 }) {
          AvatarBubble({
            account: target,
            user: accountUserId(target),
            label: accountUserId(target),
            avatarSize: 64,
            avatarRadius: 18
          })
          Column({ space: 4 }) {
            Text($r('app.string.settings_username', target.loginName))
              .fontSize(AppType.body)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text($r('app.string.settings_userid', accountUserId(target)))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text($r('app.string.settings_server', prettyHost(target.serverUrl)))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            if (target.needsReauth) {
              Text($r('app.string.settings_session_expired'))
                .fontSize(AppType.caption)
                .fontColor(AppTheme.danger)
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 12, right: 16, top: 16, bottom: 16 })
        .borderRadius(AppTheme.radiusCard)
        .backgroundColor(AppTheme.surfaceCard)
        .border({ width: 1, color: AppTheme.strokeSoft })
      }

      ListItem() {
        this.StorageBlock(target)
      }

      if (!this.isCurrent(target) && !target.needsReauth) {
        ListItem() {
          this.SettingRow($r('sys.symbol.checkmark'), $r('app.string.settings_set_current'),
            $r('app.string.settings_set_current_sub'), '', false, () => {
              this.confirmSwitchAccount();
            })
        }
      }

      if (this.isCurrent(target)) {
        ListItem() {
          this.SettingRow($r('sys.symbol.trash'), $r('app.string.settings_trash'),
            $r('app.string.settings_trash_sub'), '', false, () => {
              this.onOpenTrash();
            })
        }
      }

      ListItem() {
        AccountCacheSection({
          account: target,
          mode: 'summary',
          revision: this.cacheRevision,
          onOpenDetail: (): void => {
            this.onOpenCache(this.accountId);
          }
        })
      }

      if (target.needsReauth) {
        ListItem() {
          this.SettingRow($r('sys.symbol.arrow_clockwise'), $r('app.string.settings_relogin'),
            $r('app.string.settings_relogin_sub'), '', false, () => {
              this.pathStack.pop();
              this.onReauthAccount(target);
            })
        }
      }

      if (this.isCurrent(target)) {
        ListItem() {
          this.SettingRow($r('sys.symbol.arrow_right_to_line'), $r('app.string.settings_signout'),
            $r('app.string.settings_signout_sub'), '', true, () => {
              this.confirmLogout();
            })
        }
      }
      if (!this.isCurrent(target)) {
        ListItem() {
          this.SettingRow($r('sys.symbol.person_badge_xmark_fill'), $r('app.string.settings_remove_account'),
            $r('app.string.settings_remove_sub'), '', true, () => {
              this.confirmRemoveAccount();
            })
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 16, right: 16, top: 6, bottom: 24 })
    .contentEndOffset(this.bottomSafeArea + 8)
    .scrollBar(scrollBarState(this.windowWidth))
    .edgeEffect(EdgeEffect.Spring)
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          title: this.isCurrent(this.target())
            ? $r('app.string.settings_current_account') : $r('app.string.settings_saved_accounts'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        if (this.target().serverUrl.length === 0) {
          Blank()
            .layoutWeight(1)
        } else {
          this.DetailContent(this.target())
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.pageBackground)
    }
    .hideTitleBar(true)
    .opacity(this.pageOpacity)
    .customTransition((operation: NavigationOperation, isEnter: boolean): NavDestinationTransition[] => {
      return [PageMotion.navTransition(operation, isEnter, this.getUIContext(), (value: number): void => {
        this.pageOpacity = value;
      })];
    })
    .onShown((): void => {
      this.cacheRevision++;
    })
    .backgroundColor(Color.Transparent)
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
    })
  }
}
