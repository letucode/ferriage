import { AppTheme } from '../../common/Theme';
import { Strings } from '../../common/Strings';
import { FilterChoiceRow, FilterSheetHeader } from './FilterSheetChrome';

/**
 * 动态类型筛选面板（多选）。
 * 勾选/取消勾选即时生效：点击后立即写回选中集合并回调 onToggle，页面即时刷新。
 * 不选任何类型时不按类型筛选，显示全部动态。
 */
@Component
export struct ActivityTypeSheet {
  @Link selectedModes: string[];
  onToggle: () => void = () => {};
  onCancel: () => void = () => {};

  /** 切换类型选中态：已在集合中则移除，否则追加；重新赋值以触发父组件同步 */
  private toggleMode(mode: string): void {
    const next: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.selectedModes.length; index++) {
      const current: string = this.selectedModes[index];
      if (current === mode) {
        found = true;
      } else {
        next.push(current);
      }
    }
    if (!found) {
      next.push(mode);
    }
    // 四类全部选中等价于不限
    this.selectedModes = next.length >= 4 ? [] : next;
    this.onToggle();
  }

  @Builder
  TypeRow(label: Resource, icon: Resource, mode: string) {
    FilterChoiceRow({
      label: Strings.text(label.id),
      icon: icon,
      symbolIcon: false,
      tintIcon: true,
      checked: this.selectedModes.indexOf(mode) >= 0,
      rowEnabled: true,
      onTap: (): void => {
        this.toggleMode(mode);
      }
    })
  }

  /** 清空动态类型筛选（不限） */
  private selectAllTypes(): void {
    if (this.selectedModes.length === 0) {
      return;
    }
    this.selectedModes = [];
    this.onToggle();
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
        title: $r('app.string.activity_type_sheet_title'),
        onClose: (): void => {
          this.onCancel();
        }
      })

      Scroll() {
        Column({ space: 0 }) {
          FilterChoiceRow({
            label: Strings.text($r('app.string.common_unlimited').id),
            icon: $r('sys.symbol.bolt'),
            symbolIcon: true,
            tintIcon: false,
            checked: this.selectedModes.length === 0,
            rowEnabled: true,
            onTap: (): void => {
              this.selectAllTypes();
            }
          })
          this.RowDivider()
          this.TypeRow($r('app.string.activity_type_favorite'), $r('app.media.ic_star'), 'favorite')
          this.RowDivider()
          this.TypeRow($r('app.string.activity_type_file_change'), $r('app.media.ic_edit'), 'change')
          this.RowDivider()
          this.TypeRow($r('app.string.activity_type_share'), $r('app.media.ic_share'), 'share')
          this.RowDivider()
          this.TypeRow($r('app.string.activity_type_other'), $r('app.media.ic_ft_file'), 'other')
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
