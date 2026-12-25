import { AppTheme } from '../../../common/Theme';
import { PageMotion } from '../../../common/Motion';
import { scrollBarState } from '../../../common/UiLayout';
import { CloudAccount, createEmptyAccount } from '../../../model/Models';
import { AccountStore } from '../../../service/AccountStore';
import { SettingsPageHeader } from '../SettingsPageChrome';
import { AccountCacheSection } from './AccountCacheSection';

/** 账号缓存管理页：Navigation 路由，覆盖底部 Tab 栏 */
@Component
export struct AccountCacheView {
  @State pageOpacity: number = 0;
  @Prop accountId: string = '';
  @Prop accounts: CloudAccount[] = [];
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  private pathStack: NavPathStack = new NavPathStack();

  /** 当前缓存账号 */
  private target(): CloudAccount {
    const found: CloudAccount | null = AccountStore.findById(this.accounts, this.accountId);
    if (found !== null) {
      return found;
    }
    return createEmptyAccount();
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          title: $r('app.string.settings_cache'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 10 }) {
          ListItem() {
            AccountCacheSection({
              account: this.target(),
              mode: 'detail'
            })
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 6, bottom: 24 })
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
