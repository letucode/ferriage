/**
 * 关于页面。
 * 展示应用图标、版本信息与客户端说明。
 */

import { AppTheme, AppType } from '../common/Theme';
import { PageMotion } from '../common/Motion';
import { detailSidePadding, scrollBarState, setHandCursor, settingsContentWidthOf } from '../common/UiLayout';
import { isActivateKey } from '../common/Interaction';
import { appVersionName } from '../common/AppInfo';
import { ROUTE_LICENSES } from '../model/Models';
import { AppBrandIcon } from './components/AppBrandIcon';
import { SettingsPageHeader } from './components/SettingsPageChrome';

/** 关于页 */
@Component
export struct AboutView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  /** 路由栈，用于返回上一页 */
  private pathStack: NavPathStack = new NavPathStack();
  @State appVersion: string = '';

  aboutToAppear(): void {
    this.appVersion = appVersionName();
  }

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          sidePadding: this.sidePad(),
          title: $r('app.string.about_title'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 12 }) {
          ListItem() {
            Row({ space: 14 }) {
              AppBrandIcon({ iconSize: 56, radius: 19 })

              Column({ space: 3 }) {
                Text($r('app.string.app_name'))
                  .fontSize(AppType.headline)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(AppTheme.textPrimary)
                Text($r('app.string.about_subtitle'))
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.textSecondary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text('HarmonyOS · v' + this.appVersion)
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.textSecondary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(16)
            .borderRadius(AppTheme.radiusCard)
            .backgroundColor(AppTheme.surfaceCard)
            .border({ width: 1, color: AppTheme.strokeSoft })
          }

          ListItem() {
            Row({ space: 12 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.doc'))
                  .fontSize(AppType.headline)
                  .fontColor([AppTheme.accent])
              }
              .width(36)
              .height(36)
              .borderRadius(12)
              .backgroundColor(AppTheme.accentSoft)

              Column({ space: 2 }) {
                Text($r('app.string.about_licenses_title'))
                  .fontSize(AppType.body)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppTheme.textPrimary)
                  .width('100%')
                Text($r('app.string.about_licenses_sub'))
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.textTertiary)
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(AppType.iconChevron)
                .fontColor([AppTheme.textTertiary])
            }
            .width('100%')
            .padding(16)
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
            .onKeyEvent((event: KeyEvent) => {
              if (isActivateKey(event)) {
                this.pathStack.pushPathByName(ROUTE_LICENSES, '');
                return true;
              }
              return false;
            })
            .onClick(() => {
              this.pathStack.pushPathByName(ROUTE_LICENSES, '');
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
