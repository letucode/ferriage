import { AppTheme, FileKind, fileKindIcon } from '../../common/Theme';
import { Strings } from '../../common/Strings';
import { FilterChoiceRow, FilterSheetHeader } from './FilterSheetChrome';

/**
 * 文件类型筛选面板（多选）。
 * 勾选/取消勾选即时生效：点击后立即写回选中集合并回调 onToggle，页面即时刷新。
 * 不选任何类型时不按类型筛选，显示全部文件与文件夹。
 */
@Component
export struct FileTypeSheet {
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
    this.selectedModes = next;
    this.onToggle();
  }

  @Builder
  TypeRow(label: Resource, icon: Resource, mode: string) {
    FilterChoiceRow({
      label: Strings.text(label.id),
      icon: icon,
      symbolIcon: false,
      tintIcon: false,
      checked: this.selectedModes.indexOf(mode) >= 0,
      rowEnabled: true,
      onTap: (): void => {
        this.toggleMode(mode);
      }
    })
  }

  /** 清空类型筛选（不限） */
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
        title: $r('app.string.file_type_sheet_title'),
        onClose: (): void => {
          this.onCancel();
        }
      })

      Scroll() {
        Column({ space: 0 }) {
          FilterChoiceRow({
            label: Strings.text($r('app.string.file_type_all').id),
            icon: $r('sys.symbol.square_grid_2x2'),
            symbolIcon: true,
            tintIcon: false,
            checked: this.selectedModes.length === 0,
            rowEnabled: true,
            onTap: (): void => {
              this.selectAllTypes();
            }
          })
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_documents'), fileKindIcon(FileKind.Word), 'documents')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_sheets'), fileKindIcon(FileKind.Sheet), 'sheets')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_slides'), fileKindIcon(FileKind.Slides), 'slides')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_pdf'), fileKindIcon(FileKind.Pdf), 'pdf')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_folders'), fileKindIcon(FileKind.Folder), 'folders')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_text'), fileKindIcon(FileKind.Text), 'text')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_code'), fileKindIcon(FileKind.Code), 'code')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_audio'), fileKindIcon(FileKind.Audio), 'audio')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_images'), fileKindIcon(FileKind.Image), 'images')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_videos'), fileKindIcon(FileKind.Video), 'videos')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_archives'), fileKindIcon(FileKind.Archive), 'archives')
          this.RowDivider()
          this.TypeRow($r('app.string.file_type_other'), fileKindIcon(FileKind.Generic), 'other')
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor(AppTheme.surfaceCard)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}
