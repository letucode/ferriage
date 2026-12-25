import { AppTheme } from '../../common/Theme';
import { Strings } from '../../common/Strings';
import { FilterChoiceRow, FilterSheetHeader } from './FilterSheetChrome';

/**
 * 媒体类型筛选面板（单选：全部 / 图片 / 视频）。
 * 点击即时生效：「全部」表示图片+视频不限，「图片」/「视频」仅显示对应类型。
 * 底层仍以 selectedModes 表示：[] 或两项全选=不限，仅一项=对应类型。
 */
@Component
export struct MediaTypeFilterSheet {
  @Link selectedModes: string[];
  onToggle: () => void = () => {};
  onCancel: () => void = () => {};

  /** 当前是否“不限”：两项同选或同不选均视为全部 */
  private isAll(): boolean {
    const images: boolean = this.selectedModes.indexOf('images') >= 0;
    const videos: boolean = this.selectedModes.indexOf('videos') >= 0;
    return images === videos;
  }

  /** 当前单选值：all / images / videos */
  private currentMode(): string {
    const images: boolean = this.selectedModes.indexOf('images') >= 0;
    const videos: boolean = this.selectedModes.indexOf('videos') >= 0;
    if (images === videos) {
      return 'all';
    }
    return images ? 'images' : 'videos';
  }

  /** 设置为指定单选值；已是该值时不重复触发 */
  private selectMode(mode: string): void {
    if (this.currentMode() === mode) {
      return;
    }
    if (mode === 'images') {
      this.selectedModes = ['images'];
    } else if (mode === 'videos') {
      this.selectedModes = ['videos'];
    } else {
      this.selectedModes = [];
    }
    this.onToggle();
  }

  @Builder
  ModeRow(label: Resource, icon: Resource, mode: string) {
    FilterChoiceRow({
      label: Strings.text(label.id),
      icon: icon,
      symbolIcon: true,
      tintIcon: false,
      checked: mode === 'all' ? this.isAll() : this.currentMode() === mode,
      rowEnabled: true,
      onTap: (): void => {
        this.selectMode(mode);
      }
    })
  }

  @Builder
  RowDivider() {
    Divider()
      .color(AppTheme.strokeSoft)
      .margin({ left: 12, right: 12 })
  }

  build() {
    Column({ space: 12 }) {
      FilterSheetHeader({
        title: $r('app.string.media_type_sheet_title'),
        onClose: (): void => {
          this.onCancel();
        }
      })

      Scroll() {
        Column({ space: 0 }) {
          this.ModeRow($r('app.string.media_type_all'), $r('sys.symbol.square_grid_2x2'), 'all')
          this.RowDivider()
          this.ModeRow($r('app.string.file_type_images'), $r('sys.symbol.picture'), 'images')
          this.RowDivider()
          this.ModeRow($r('app.string.file_type_videos'), $r('sys.symbol.video'), 'videos')
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor(AppTheme.surfaceCard)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}
