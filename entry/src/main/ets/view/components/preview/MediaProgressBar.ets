import { AppTheme } from '../../../common/Theme';

/**
 * 统一播放进度条。
 * 轨道映射到可播放区间 [basePositionMs, durationMs]：圆点最左即可播放起点，
 * 因此存在转码起点（base>0）时也能拖到最左端，不回弹。
 * 仅保留灰底轨 + 实色已播放段 + 圆点，不再绘制缓冲段，避免残留白色横条。
 */
@Component
export struct MediaProgressBar {
  @Prop positionMs: number = 0;
  @Prop durationMs: number = 0;
  /** 可播放起点（转码起点）；0 表示从视频开头可播 */
  @Prop basePositionMs: number = 0;
  onScrubStart: (value: number) => void = () => {};
  onScrubMove: (value: number) => void = () => {};
  onScrubEnd: (value: number) => void = () => {};

  /** 已播放比例：按可播放区间计算，最左即 base */
  private playedPercent(): number {
    const span: number = this.durationMs - this.basePositionMs;
    if (span <= 0) {
      return 0;
    }
    const value: number = (this.positionMs - this.basePositionMs) / span * 100;
    return Math.min(100, Math.max(0, value));
  }

  /** Slider 上界：时长未知时兜底，保证 max > min */
  private sliderMax(): number {
    return this.durationMs > this.basePositionMs ? this.durationMs : this.basePositionMs + 1;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(4)
          .backgroundColor('rgba(255, 255, 255, 0.18)')
        Row()
          .width(`${this.playedPercent()}%`)
          .height(4)
          .backgroundColor(AppTheme.accentLight)
      }
      .width('100%')
      .height(4)
      .borderRadius(2)
      .clip(true)

      Slider({ value: this.positionMs, min: this.basePositionMs, max: this.sliderMax() })
        .width('100%')
        .height(22)
        .trackThickness(2)
        .blockSize({ width: 12, height: 12 })
        .selectedColor(Color.Transparent)
        .trackColor(Color.Transparent)
        .blockColor(Color.White)
        .accessibilityText($r('app.string.preview_seek_hint'))
        .onChange((value: number, mode: SliderChangeMode) => {
          if (mode === SliderChangeMode.Begin) {
            this.onScrubStart(value);
          } else if (mode === SliderChangeMode.Moving) {
            this.onScrubMove(value);
          } else {
            this.onScrubEnd(value);
          }
        })
    }
    .width('100%')
    .height(22)
  }
}
