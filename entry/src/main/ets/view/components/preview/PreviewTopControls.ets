import { LengthMetrics } from '@kit.ArkUI';
import { AppTheme, AppType } from '../../../common/Theme';
import { Strings } from '../../../common/Strings';
import { compactMenuWidthOf, compactMenuMaxWidth } from '../CompactMenuMetrics';
import { AppIconButton } from '../AppIconButton';

/**
 * 预览顶栏：返回（左） / 居中标题 / 四点菜单（右）。
 * 使用两个 Blank 等分剩余空间，保证标题在竖屏、横屏下都相对窗口居中，四点菜单始终贴右。
 */
@Component
export struct PreviewTopControls {
  @Prop title: string = '';
  @Prop meta: string = '';
  @Prop topInset: number = 0;
  @Prop leftInset: number = 0;
  @Prop rightInset: number = 0;
  /** 当前布局宽度；0 表示取物理窗口宽度（旋转后由父级传入宽高互换后的宽度） */
  @Prop layoutWidth: number = 0;
  /** 当前文件是否允许共享 */
  @Prop shareEnabled: boolean = true;
  @StorageProp('windowWidth') windowWidth: number = 360;
  onBack: () => void = () => {};
  onShare: () => void = () => {};
  onDownload: () => void = () => {};
  @State menuOpen: boolean = false;

  /** 标题胶囊最大宽度：扣除左右按钮与分边安全区，避免宽屏拉伸、窄屏挤压 */
  private titleWidth(): number {
    const baseWidth: number = this.layoutWidth > 0 ? this.layoutWidth : this.windowWidth;
    const available: number = baseWidth - this.leftInset - this.rightInset - 2 * (40 + 16 + 12);
    return Math.max(120, Math.min(340, available));
  }

  private menuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.action_share').id),
      Strings.text($r('app.string.action_download').id)
    ], 120,
      compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  MenuActionContent(label: string, icon: Resource, enabled: boolean) {
    Row({ space: 10 }) {
      Image(icon)
        .width(16)
        .height(16)
      Text(label)
        .fontSize(AppType.sub)
        .fontColor(AppTheme.textPrimary)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(38)
    .padding({ left: 8, right: 8 })
    .opacity(enabled ? 1 : 0.4)
  }

  @Builder
  MenuAction(label: string, icon: Resource, action: () => void, enabled: boolean = true) {
    MenuItem(() => {
      this.MenuActionContent(label, icon, enabled)
    })
      .enabled(enabled)
      .onClick(action)
  }

  @Builder
  PreviewMenu() {
    Menu() {
      this.MenuAction(Strings.text($r('app.string.action_share').id), $r('app.media.ic_share'),
        () => this.onShare(), this.shareEnabled)
      this.MenuAction(Strings.text($r('app.string.action_download').id), $r('app.media.ic_download'), () => this.onDownload())
    }
    .width(this.menuWidth())
    .radius(18)
    .font({
      size: 13,
      family: 'HarmonyOS Sans',
      weight: FontWeight.Regular
    })
    .menuItemDivider({ strokeWidth: LengthMetrics.vp(0) })
    .menuItemGroupDivider({ strokeWidth: LengthMetrics.vp(0) })
  }

  @Builder
  BackButton() {
    AppIconButton({
      icon: $r('sys.symbol.chevron_left'),
      label: $r('app.string.preview_back'),
      dark: true,
      buttonSize: 40,
      iconSize: AppType.titleMd,
      buttonBackground: AppTheme.previewChromeBackground,
      onTap: (): void => {
        this.onBack();
      }
    })
  }

  @Builder
  MenuButton() {
    AppIconButton({
      icon: $r('sys.symbol.dot_grid_2x2'),
      label: $r('app.string.common_more_actions'),
      dark: true,
      buttonSize: 40,
      iconSize: AppType.titleMd,
      buttonBackground: AppTheme.previewChromeBackground,
      onTap: (): void => {
        this.menuOpen = true;
      }
    })
      .bindMenu(this.menuOpen, this.PreviewMenu(), {
        onDisappear: () => {
          this.menuOpen = false;
        }
      })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Row() {
        this.BackButton()
        Blank()
        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(AppType.bodySm)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.previewChromeText)
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (this.meta.length > 0) {
            Text(this.meta)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.previewChromeTextSecondary)
              .textAlign(TextAlign.Center)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .width(this.titleWidth())
        .height(44)
        .padding({ left: 12, right: 12 })
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(22)
        .backgroundColor(AppTheme.previewChromeBackground)
        Blank()
        this.MenuButton()
      }
      .width('100%')
      .padding({
        left: this.leftInset + 16,
        right: this.rightInset + 16,
        top: this.topInset + 8,
        bottom: 8
      })
    }
    .width('100%')
  }
}
