/**
 * 统一的“更多”按钮。
 * - 默认（列表）：surfaceAlt 柔实心底 + 柔和投影 + textSecondary 二点。
 * - scrim（图片/网格/瀑布）：半透明深磨砂圆 + 白色二点，避免近白底在照片上发白。
 */

import { AppTheme } from '../../common/Theme';

@Component
export struct MoreGlyphBadge {
  @Prop glyphSize: number = 16;
  @Prop badgeSize: number = 28;
  /** 覆盖在图片/缩略图上时使用深磨砂底 + 白色二点 */
  @Prop scrim: boolean = false;

  private shadowOf(): ShadowOptions {
    if (this.scrim) {
      return { radius: 0, color: Color.Transparent };
    }
    return { radius: 6, color: $r('app.color.shadow'), offsetX: 0, offsetY: 1 };
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
        .fontSize(this.glyphSize)
        .fontColor([this.scrim ? Color.White : AppTheme.textSecondary])
    }
    .width(this.badgeSize)
    .height(this.badgeSize)
    .borderRadius(this.badgeSize / 2)
    .backgroundColor(this.scrim ? 'rgba(0, 0, 0, 0.42)' : AppTheme.surfaceAlt)
    .shadow(this.shadowOf())
    .hitTestBehavior(HitTestMode.None)
  }
}
