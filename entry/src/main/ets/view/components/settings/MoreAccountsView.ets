/**
 * 已退出账号。
 * 仅列出本机已退出登录的账号，点击进入详情后再决定是否切换为当前账号。
 */

import { AppTheme, AppType, prettyHost } from '../../../common/Theme';
import { PageMotion } from '../../../common/Motion';
import { detailSidePadding, settingsContentWidthOf, scrollBarState, setHandCursor } from '../../../common/UiLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { accountUserId, CloudAccount, createEmptyAccount } from '../../../model/Models';
import { AccountStore } from '../../../service/AccountStore';
import { AvatarBubble } from '../AvatarBubble';
import { SettingsPageHeader } from '../SettingsPageChrome';
import { Strings } from '../../../common/Strings';

@Component
export struct MoreAccountsView {
  @State pageOpacity: number = 0;
  @Prop accounts: CloudAccount[] = [];
  @Prop current: CloudAccount = createEmptyAccount();
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  onOpenAccount: (id: string) => void = () => {};
  private pathStack: NavPathStack = new NavPathStack();

  /** 是否当前账号 */
  private isCurrent(item: CloudAccount): boolean {
    return this.current.loggedIn &&
      AccountStore.accountId(item) === AccountStore.accountId(this.current);
  }

  /** 已退出账号：排除当前账号 */
  private savedAccounts(): CloudAccount[] {
    const result: CloudAccount[] = [];
    for (let index = 0; index < this.accounts.length; index++) {
      if (!this.isCurrent(this.accounts[index])) {
        result.push(this.accounts[index]);
      }
    }
    return result;
  }

  /** 查看账号详情 */
  private handle(item: CloudAccount): void {
    if (this.isCurrent(item)) {
      return;
    }
    this.onOpenAccount(AccountStore.accountId(item));
  }

  @Builder
  /** 账号行 */
  AccountRow(item: CloudAccount) {
    Row({ space: 12 }) {
      AvatarBubble({
        account: item,
        user: accountUserId(item),
        label: accountUserId(item),
        avatarSize: 42,
        avatarRadius: 14
      })

      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(item.displayName.length > 0 ? item.displayName : item.loginName)
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (item.needsReauth) {
            Text($r('app.string.settings_need_login'))
              .fontSize(AppType.microXs)
              .fontColor(AppTheme.danger)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
              .backgroundColor('rgba(217, 83, 79, 0.10)')
          } else {
            Text($r('app.string.settings_signed_out'))
              .fontSize(AppType.microXs)
              .fontColor(AppTheme.textSecondary)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
              .backgroundColor(AppTheme.inputBackground)
          }
        }
        .width('100%')

        Text(`${item.loginName} · ${prettyHost(item.serverUrl)}`)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
    .focusable(true)
    .hoverEffect(HoverEffect.Highlight)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onClick(() => {
      this.handle(item);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.handle(item);
        return true;
      }
      return false;
    })
  }

  @StorageProp('windowWidth') windowWidth: number = 360;

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          sidePadding: this.sidePad(),
          title: Strings.text($r('app.string.settings_saved_accounts').id),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 10 }) {
          ForEach(this.savedAccounts(), (item: CloudAccount) => {
            ListItem() {
              this.AccountRow(item)
            }
          }, (item: CloudAccount): string => AccountStore.accountId(item))
          if (this.savedAccounts().length === 0) {
            ListItem() {
              Text($r('app.string.more_no_saved_accounts'))
                .fontSize(AppType.caption)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding({ top: 24 })
            }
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
