/**
 * 导航栏设置页（设置二级页面）。
 * 勾选主界面底部/侧边导航中显示哪些页签；文件与设置固定显示。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { PageMotion } from '../../../common/Motion';
import { detailSidePadding, settingsContentWidthOf, scrollBarState } from '../../../common/UiLayout';
import {
  DEFAULT_NAVIGATION_TABS,
  isNavigationTabOn,
  NAVIGATION_TAB_OPTIONS,
  NavigationTabOption,
  toggleNavigationTab
} from '../../../common/NavigationTabs';
import { AccountStore } from '../../../service/AccountStore';
import { SettingsPageHeader } from '../SettingsPageChrome';

@Component
export struct NavigationTabsView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageLink('visibleTabs') visibleTabs: string = DEFAULT_NAVIGATION_TABS;
  private pathStack: NavPathStack = new NavPathStack();
  /** 用户是否已手动切换：已切换时忽略异步加载结果，避免覆盖用户操作 */
  private userToggled: boolean = false;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    AccountStore.loadAppTabs(host, this.visibleTabs).then((tabs: string): void => {
      if (this.userToggled) {
        return;
      }
      this.visibleTabs = tabs;
      AppStorage.setOrCreate<string>('visibleTabs', tabs);
    }).catch((): void => {});
  }

  /** 切换页签并即时保存到应用设置 */
  private toggle(index: number, on: boolean): void {
    this.userToggled = true;
    this.visibleTabs = toggleNavigationTab(this.visibleTabs, index, on);
    AppStorage.setOrCreate<string>('visibleTabs', this.visibleTabs);
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AccountStore.saveAppTabs(host, this.visibleTabs).catch((): void => {});
    }
  }

  /** 可配置页签对应的系统图标 */
  private iconFor(index: number): Resource {
    if (index === 1) {
      return $r('sys.symbol.star');
    }
    if (index === 2) {
      return $r('sys.symbol.picture');
    }
    if (index === 3) {
      return $r('sys.symbol.picture_2_fill');
    }
    if (index === 4) {
      return $r('sys.symbol.bolt');
    }
    return $r('sys.symbol.dot_grid_2x2');
  }

  @Builder
  /** 单个页签开关行 */
  TabRow(option: NavigationTabOption) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(this.iconFor(option.index))
          .fontSize(AppType.bodyLg)
          .fontColor([AppTheme.accent])
      }
      .width(30)
      .height(30)
      .borderRadius(10)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text(option.label)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        Text(option.description)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Toggle({ type: ToggleType.Switch, isOn: isNavigationTabOn(this.visibleTabs, option.index) })
        .selectedColor(AppTheme.accent)
        .onChange((isOn: boolean) => {
          this.toggle(option.index, isOn);
        })
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 11, bottom: 11 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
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
          title: $r('app.string.nav_title'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 10 }) {
          ListItem() {
            Text($r('app.string.nav_fixed_hint'))
              .fontSize(AppType.caption)
              .lineHeight(17)
              .fontColor(AppTheme.textTertiary)
              .width('100%')
              .padding({ left: 6, right: 6, top: 2, bottom: 4 })
          }
          ForEach(NAVIGATION_TAB_OPTIONS, (option: NavigationTabOption) => {
            ListItem() {
              this.TabRow(option)
            }
          }, (option: NavigationTabOption): string => `${option.index}`)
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
