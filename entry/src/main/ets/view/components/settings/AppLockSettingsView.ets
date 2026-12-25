/**
 * 应用锁设置页。
 * 展示应用锁总开关、修改密码、生物识别、启动解锁与隐私遮罩。
 */

import { AppTheme } from '../../../common/Theme';
import { PageMotion } from '../../../common/Motion';
import { Strings } from '../../../common/Strings';
import { detailSidePadding, settingsContentWidthOf, scrollBarState } from '../../../common/UiLayout';
import { SettingsPageHeader, SettingsPageHint } from '../SettingsPageChrome';
import { AppLockSection } from './AppLockSection';

@Component
export struct AppLockSettingsView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  private pathStack: NavPathStack = new NavPathStack();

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
          title: Strings.text($r('app.string.app_lock_title').id),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 10 }) {
          ListItem() {
            SettingsPageHint({ text: $r('app.string.app_lock_hint') })
          }

          ListItem() {
            AppLockSection({ mode: 'detail' })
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
