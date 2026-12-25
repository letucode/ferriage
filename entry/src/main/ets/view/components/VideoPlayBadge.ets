import { AppType } from '../../common/Theme';

/** 视频缩略图居中播放按钮，供各网格统一样式 */
@Component
export struct VideoPlayBadge {
  @Prop badgeSize: number = 36;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r('sys.symbol.play_fill'))
        .fontSize(AppType.titleMd)
        .fontColor([Color.White])
    }
    .width(this.badgeSize)
    .height(this.badgeSize)
    .borderRadius(this.badgeSize / 2)
    .backgroundColor('rgba(0, 0, 0, 0.46)')
    .hitTestBehavior(HitTestMode.None)
    .accessibilityText($r('app.string.a11y_video'))
  }
}
