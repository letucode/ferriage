/**
 * 文件网格单元格。
 * 文件夹/图片/文档统一为无底板预览区，图片和视频显示缩略图。
 */

import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';
import { CloudAccount, CloudFile, createEmptyAccount, createEmptyCloudFile } from '../../model/Models';
import { AppTheme, AppType } from '../../common/Theme';
import { FolderVisualState, folderIconOf } from '../../common/FileIcons';
import { CloudThumb } from './CloudThumb';
import { SelectionCheck, SelectionMenu, SelectionMenuItemSpec, SelectionOverlay } from './SelectionViews';
import { MoreGlyphBadge } from './MoreGlyphBadge';
import { setHandCursor } from '../../common/UiLayout';
import { DoubleClickTracker, isActivateKey } from '../../common/Interaction';

/** 文件网格单元格 */
@Component
export struct FileGridCell {
  @Prop file: CloudFile = createEmptyCloudFile();
  @Prop account: CloudAccount = createEmptyAccount();
  /** 焦点导航用的稳定组件 id */
  itemId: string = '';
  onTap: (file: CloudFile) => void = () => {};
  /** Ctrl/Shift 点击：返回 true 表示已处理（用于范围/切换多选） */
  onModifierTap: (file: CloudFile, ctrl: boolean, shift: boolean) => boolean = () => false;
  /** 开始拖拽：记录被拖拽文件 */
  onDragBegin: (file: CloudFile) => void = () => {};
  /** 拖拽释放到文件夹 */
  onDropOnFolder: (folder: CloudFile) => void = () => {};
  onMenuAction: (key: string) => void = () => {};
  @Prop menuItems: SelectionMenuItemSpec[] = [];
  onLongPress: (file: CloudFile) => void = () => {};
  @Prop selecting: boolean = false;
  @Prop selected: boolean = false;
  /** 父文件夹的图标状态，用于子文件夹继承 */
  @Prop inheritedFolderState: FolderVisualState = FolderVisualState.Normal;
  /** 收藏请求是否正在进行 */
  @Prop favoritePending: boolean = false;
  @State hovered: boolean = false;
  @State focused: boolean = false;
  @State menuOpen: boolean = false;
  /** 鼠标双击判定 */
  private clickTracker: DoubleClickTracker = new DoubleClickTracker();

  @Builder
  ItemMenuBuilder() {
    SelectionMenu({
      items: this.menuItems,
      onAction: (key: string): void => {
        this.onMenuAction(key);
      }
    })
  }

  /** 拖拽预览：文件名称标签 */
  @Builder
  DragPreview() {
    Text(this.file.name)
      .fontSize(AppType.sub)
      .fontColor(AppTheme.textPrimary)
      .maxLines(1)
      .constraintSize({ maxWidth: 200 })
      .padding({ left: 10, right: 12, top: 8, bottom: 8 })
      .backgroundColor(AppTheme.surface)
      .borderRadius(10)
  }

  build() {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.file.isDir) {
          Image(folderIconOf(this.file, this.inheritedFolderState))
            .width(96)
            .height(96)
            .objectFit(ImageFit.Contain)
        } else {
          CloudThumb({
            account: this.account,
            file: this.file,
            previewSize: 256,
            thumbRadius: 6,
            fallbackBackground: Color.Transparent
          })
            .width(96)
            .height(96)
        }

        if (this.file.favorite && !this.selecting) {
          Image($r('app.media.ic_star_badge'))
            .width(15.5)
            .height(15.5)
            .opacity(this.favoritePending ? 0.45 : 1)
            .position({ right: 8, top: 18 })
            .accessibilityText(this.favoritePending
        ? $r('app.string.a11y_updating_favorite') : $r('app.string.common_favorited'))
        }

        if (this.favoritePending && !this.selecting) {
          LoadingProgress()
            .width(12)
            .height(12)
            .color(AppTheme.accent)
            .position({ right: this.file.favorite ? 26 : 8, top: 19 })
            .accessibilityText($r('app.string.a11y_updating_favorite'))
        }

        if (!this.selecting) {
          Stack({ alignContent: Alignment.Center }) {
            MoreGlyphBadge({ scrim: true })
          }
          .width(40)
          .height(40)
          .borderRadius(20)
          .position({ right: 0, bottom: 0 })
          .border({ width: 2, color: Color.Transparent })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .stateStyles({
            focused: {
              .border({ width: 2, color: AppTheme.accent })
            }
          })
          .accessibilityText($r('app.string.common_more_actions'))
          .onHover((isHover: boolean) => {
            setHandCursor(isHover);
          })
          .onKeyEvent((event: KeyEvent) => {
            if (isActivateKey(event)) {
              this.menuOpen = true;
              return true;
            }
            return false;
          })
          .onClick(() => {
            this.menuOpen = true;
          })
          .bindMenu(this.menuOpen, this.ItemMenuBuilder, {
            placement: Placement.BottomRight,
            enableArrow: false,
            onDisappear: () => {
              this.menuOpen = false;
            }
          })
        }

        if (this.selecting && this.selected) {
          SelectionOverlay({ radius: 6 })
        }

        if (this.selecting) {
          SelectionCheck({
            selected: this.selected
          })
            .position({ right: 8, top: 8 })
        }
      }
      .width('100%')
      .height(96)
      .borderRadius(6)

      Text(this.file.name)
        .fontSize(AppType.bodySm)
        .lineHeight(18)
        .fontColor(AppTheme.textPrimary)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .padding({ left: 2, right: 2 })
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height(152)
    .padding({ left: 0, right: 0, top: 4 })
    .borderRadius(16)
    .backgroundColor(this.selected && this.selecting
      ? AppTheme.accentFaint : (this.hovered ? AppTheme.surfaceAlt : Color.Transparent))
    .border({ width: 2, color: this.focused ? AppTheme.accent : Color.Transparent })
    .id(this.itemId)
    .focusable(true)
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
      setHandCursor(isHover);
    })
    .onFocus(() => {
      this.focused = true;
    })
    .onBlur(() => {
      this.focused = false;
    })
    .onClick((event: ClickEvent) => {
      const ctrl: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Ctrl']) : false;
      const shift: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Shift']) : false;
      if ((ctrl || shift) && this.onModifierTap(this.file, ctrl, shift)) {
        return;
      }
      if (this.selecting) {
        this.onTap(this.file);
        return;
      }
      // 鼠标：单击仅聚焦，双击打开；触摸等来源保持单点打开
      if (event.source === SourceType.Mouse) {
        if (this.clickTracker.isDouble(this.file.path)) {
          this.onTap(this.file);
        }
        return;
      }
      this.onTap(this.file);
    })
    .bindContextMenu(this.ItemMenuBuilder, ResponseType.RightClick, {
      placement: Placement.BottomRight,
      enableArrow: false
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onTap(this.file);
        return true;
      }
      return false;
    })
    .gesture(LongPressGesture({ repeat: false, duration: 350 })
      .onAction(() => this.onLongPress(this.file)))
    .onDragStart((event: DragEvent) => {
      this.onDragBegin(this.file);
      const data: unifiedDataChannel.UnifiedData = new unifiedDataChannel.UnifiedData();
      const record: unifiedDataChannel.PlainText = new unifiedDataChannel.PlainText();
      record.textContent = this.file.path;
      data.addRecord(record);
      event.setData(data);
      return this.DragPreview;
    })
    .allowDrop([uniformTypeDescriptor.UniformDataType.PLAIN_TEXT])
    .onDrop((event: DragEvent) => {
      if (this.file.isDir) {
        this.onDropOnFolder(this.file);
      }
    })
  }
}
