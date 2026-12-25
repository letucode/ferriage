import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';
import {
  AppTheme,
  AppType,
  formatBytes,
  formatDateTime,
  initialsOf
} from '../../common/Theme';
import { CloudAccount, CloudFile, createEmptyAccount, createEmptyCloudFile } from '../../model/Models';
import { FolderVisualState, folderIconOf } from '../../common/FileIcons';
import { CloudThumb } from './CloudThumb';
import { Strings } from '../../common/Strings';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { SelectionCheck, SelectionMenu, SelectionMenuItemSpec } from './SelectionViews';
import { MoreGlyphBadge } from './MoreGlyphBadge';
import { setHandCursor } from '../../common/UiLayout';
import { DoubleClickTracker, isActivateKey, isEscapeKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';

/** 菜单项系统符号图标：统一 18vp，按语义着色 */
export function menuSymbol(icon: Resource, color: ResourceColor = AppTheme.textSecondary): SymbolGlyphModifier {
  const modifier = new SymbolGlyphModifier(icon);
  modifier.fontSize(AppType.titleMd);
  modifier.fontColor([color]);
  return modifier;
}

@Builder
/** 空内容构建器（@BuilderParam 默认值） */
function emptyContentBuilder() {
}

@Component
/** 玻璃质感卡片容器 */
export struct GlassCard {
  @BuilderParam content: () => void = emptyContentBuilder;
  paddingValue: number = 16;
  cardRadius: number = AppTheme.radiusLarge;
  strong: boolean = false;

  build() {
    Column() {
      this.content()
    }
    .width('100%')
    .padding(this.paddingValue)
    .backgroundColor(this.strong ? AppTheme.surface : AppTheme.surfaceAlt)
    .borderRadius(this.cardRadius)
    .border({ width: 1, color: AppTheme.stroke })
    .shadow(AppTheme.shadow)
  }
}

@Component
/** 首字母圆角头像 */
export struct InitialAvatar {
  label: string = '';
  avatarSize: number = 44;
  avatarBackground: ResourceColor = AppTheme.accent;
  fontColorValue: ResourceColor = '#FFFFFF';

  build() {
    Text(initialsOf(this.label))
      .fontSize(this.avatarSize * 0.4)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.fontColorValue)
      .textAlign(TextAlign.Center)
      .width(this.avatarSize)
      .height(this.avatarSize)
      .borderRadius(this.avatarSize / 2)
      .backgroundColor(this.avatarBackground)
  }
}

@Component
/** 分区标题 */
export struct SectionLabel {
  label: string = '';
  /** 上方间距 */
  topGap: number = 14;
  /** 下方间距 */
  bottomGap: number = 6;
  /** 左侧缩进 */
  startGap: number = 6;

  build() {
    Text(this.label)
      .fontSize(AppType.caption)
      .fontWeight(FontWeight.Medium)
      .fontColor(AppTheme.textTertiary)
      .letterSpacing(1.2)
      .width('100%')
      .padding({ left: this.startGap, top: this.topGap, bottom: this.bottomGap })
  }
}

@Component
/** 空状态占位（图标 + 标题 + 描述 + 可选操作） */
export struct EmptyState {
  title: ResourceStr = '';
  subtitle: ResourceStr = '';
  icon: Resource = $r('app.media.ic_folder');
  actionText: ResourceStr = '';
  onAction: () => void = () => {};
  /** 使用系统符号渲染图标；为 true 时忽略 icon */
  useSymbol: boolean = false;
  symbolIcon: Resource = $r('sys.symbol.magnifyingglass');

  /** ResourceStr 是否有内容：字符串按长度判断，Resource 视为有内容 */
  private hasContent(value: ResourceStr): boolean {
    return typeof value === 'string' ? value.length > 0 : true;
  }

  build() {
    Column({ space: 12 }) {
      Stack() {
        if (this.useSymbol) {
          SymbolGlyph(this.symbolIcon)
            .fontSize(30)
            .fontColor([AppTheme.accent])
        } else {
          Image(this.icon)
            .width(30)
            .height(30)
            .fillColor(AppTheme.accent)
        }
      }
      .width(68)
      .height(68)
      .borderRadius(24)
      .backgroundColor(AppTheme.accentSoft)

      Text(this.title)
        .fontSize(AppType.bodyLg)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)

      if (this.hasContent(this.subtitle)) {
        Text(this.subtitle)
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textSecondary)
          .textAlign(TextAlign.Center)
          .padding({ left: 24, right: 24 })
      }

      if (this.hasContent(this.actionText)) {
        Button(this.actionText)
          .height(38)
          .padding({ left: 20, right: 20 })
          .fontSize(AppType.sub)
          .fontColor(Color.White)
          .backgroundColor(AppTheme.accent)
          .borderRadius(19)
          .margin({ top: 4 })
          .onClick(() => this.onAction())
      }
    }
    .width('100%')
    .padding({ top: 48, bottom: 48 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
/** 加载状态占位 */
export struct LoadingState {
  message: ResourceStr = $r('app.string.common_loading');

  build() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(36)
        .height(36)
        .color(AppTheme.accent)
      Text(this.message)
        .fontSize(AppType.sub)
        .fontColor(AppTheme.textSecondary)
    }
    .width('100%')
    .padding({ top: 56, bottom: 56 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
/** 错误状态占位（带重试） */
export struct ErrorState {
  title: ResourceStr = $r('app.string.error_state_title');
  message: ResourceStr = '';
  onRetry: () => void = () => {};

  build() {
    Column({ space: 14 }) {
      Text(this.title)
        .fontSize(AppType.bodyLg)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)
      Text(this.message)
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.textSecondary)
        .textAlign(TextAlign.Center)
        .padding({ left: 28, right: 28 })
      Button($r('app.string.common_retry'))
        .height(38)
        .padding({ left: 26, right: 26 })
        .fontSize(AppType.sub)
        .fontColor(Color.White)
        .backgroundColor(AppTheme.accent)
        .borderRadius(19)
        .onClick(() => this.onRetry())
    }
    .width('100%')
    .padding({ top: 52, bottom: 52 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
/** 存储配额环形图 */
export struct QuotaRing {
  used: number = 0;
  total: number = 0;
  ringSize: number = 46;

  private percent(): number {
    if (this.total <= 0) {
      return 0;
    }
    const value: number = this.used / this.total * 100;
    return value > 100 ? 100 : value;
  }

  build() {
    Stack() {
      Progress({
        value: this.percent(),
        total: 100,
        type: ProgressType.Ring
      })
        .width(this.ringSize)
        .height(this.ringSize)
        .color(this.percent() >= 90 ? AppTheme.danger : AppTheme.accent)
        .style({ strokeWidth: 4 })
      Text(`${Math.round(this.percent())}%`)
        .fontSize(AppType.micro)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary)
    }
    .width(this.ringSize)
    .height(this.ringSize)
  }
}

@Component
/** 文件/目录列表行 */
export struct CloudFileRow {
  file: CloudFile = createEmptyCloudFile();
  account: CloudAccount | null = null;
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

  private currentAccount(): CloudAccount {
    return this.account === null ? createEmptyAccount() : this.account;
  }

  private subtitle(): string {
    if (this.favoritePending) {
      return Strings.text($r('app.string.common_updating_favorite').id);
    }
    if (this.file.hrefPath.indexOf('/trashbin/') >= 0) {
      return this.file.permissions.length > 0
        ? Strings.text($r('app.string.label_original_location').id, [this.file.permissions])
        : Strings.text($r('app.string.common_deleted').id);
    }
    const timeText: string = this.file.modifiedAt > 0 ? formatDateTime(this.file.modifiedAt) : '';
    if (this.file.isDir) {
      // 文件夹展示容量（oc:size）与最后修改时间，缺失时自动省略
      const parts: string[] = [];
      if (this.file.size > 0) {
        parts.push(formatBytes(this.file.size));
      }
      if (timeText.length > 0) {
        parts.push(timeText);
      }
      return parts.length > 0 ? parts.join(' · ') : Strings.text($r('app.string.common_folder').id);
    }
    return `${formatBytes(this.file.size)} · ${timeText}`;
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

  /** 行布局：图标/缩略图 + 名称 + 大小/时间 */
  build() {
    Row({ space: 10 }) {
      Stack() {
        if (this.file.isDir) {
          Image(folderIconOf(this.file, this.inheritedFolderState))
            .width(40)
            .height(40)
        } else {
          CloudThumb({
            account: this.currentAccount(),
            file: this.file,
            previewSize: 256,
            thumbRadius: 6,
            fallbackBackground: Color.Transparent
          })
            .width(40)
            .height(40)
        }

        if (this.file.favorite && !this.selecting) {
          Image($r('app.media.ic_star_badge'))
            .width(15)
            .height(15)
            .opacity(this.favoritePending ? 0.45 : 1)
            .position({ left: 30, top: -4 })
            .accessibilityText(this.favoritePending
            ? $r('app.string.common_updating_favorite') : $r('app.string.common_favorited'))
        }
      }
      .width(40)
      .height(40)

      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(this.file.name)
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')

        Text(this.subtitle())
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (!this.selecting) {
        Stack({ alignContent: Alignment.Center }) {
          MoreGlyphBadge()
        }
        .width(40)
        .height(40)
        .borderRadius(20)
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

      if (this.selecting) {
        Stack({ alignContent: Alignment.Center }) {
          SelectionCheck({
            selected: this.selected
          })
        }
        .width(40)
        .height(40)
      }
    }
    .width('100%')
    .padding({ left: 10, right: 8, top: 8, bottom: 8 })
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

@Component
/** 信息行（键值对） */
export struct InfoRow {
  @Prop rowLabel: ResourceStr = '';
  @Prop rowValue: string = '';
  @Prop valueColor: ResourceColor = AppTheme.textPrimary;

  build() {
    Row() {
      Text(this.rowLabel)
        .fontSize(AppType.sub)
        .fontColor(AppTheme.textSecondary)
        .flexShrink(0)
      Blank()
      Text(this.rowValue)
        .fontSize(AppType.sub)
        .fontColor(this.valueColor)
        .maxLines(2)
        .textAlign(TextAlign.End)
        .layoutWeight(1)
        .margin({ left: 16 })
    }
    .width('100%')
    .padding({ top: 7, bottom: 7 })
  }
}

/** 文本输入对话框（系统原生 CustomDialog 容器） */
@CustomDialog
export struct TextPromptDialog {
  controller?: CustomDialogController;
  dialogTitle: ResourceStr = '';
  placeholder: ResourceStr = '';
  confirmLabel: ResourceStr = $r('app.string.common_confirm');
  initialValue: string = '';
  titleIcon: Resource | null = null;
  onCancel: () => void = () => {};
  onConfirm: (value: string) => void = () => {};
  @State inputValue: string = '';

  aboutToAppear(): void {
    this.inputValue = this.initialValue;
  }

  /** 取消：交由宿主关闭控制器并做状态清理 */
  private cancel(): void {
    this.onCancel();
  }

  /** 确认：提交输入并交由宿主关闭控制器 */
  private confirm(): void {
    this.onConfirm(this.inputValue);
  }

  /** 对话框布局与确认/取消 */
  build() {
    Column({ space: 16 }) {
      Row({ space: 8 }) {
        if (this.titleIcon !== null) {
          Image(this.titleIcon)
            .width(18)
            .height(18)
            .fillColor(AppTheme.accent)
        }
        Text(this.dialogTitle)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .layoutWeight(1)
      }
      .width('100%')

      TextInput({ text: this.inputValue, placeholder: this.placeholder })
        .height(50)
        .fontSize(AppType.body)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)
        .placeholderColor(AppTheme.textTertiary)
        .padding({ left: 14, right: 14 })
        .backgroundColor(AppTheme.pageBackground)
        .borderRadius(14)
        .border({ width: 1.5, color: 'rgba(0, 130, 201, 0.45)' })
        .shadow({ radius: 8, color: 'rgba(0, 130, 201, 0.12)', offsetY: 2 })
        .enterKeyType(EnterKeyType.Done)
        .defaultFocus(true)
        .onChange((value: string) => {
          this.inputValue = value;
        })
        .onSubmit(() => {
          this.confirm();
        })

      Row({ space: 10 }) {
        Button($r('app.string.common_cancel'))
          .layoutWeight(1)
          .height(42)
          .fontSize(AppType.bodySm)
          .fontColor(AppTheme.textSecondary)
          .backgroundColor(AppTheme.inputBackground)
          .borderRadius(14)
          .onClick(() => this.cancel())
        Button(this.confirmLabel)
          .layoutWeight(1)
          .height(42)
          .fontSize(AppType.bodySm)
          .fontColor(Color.White)
          .backgroundColor(AppTheme.accent)
          .borderRadius(14)
          .onClick(() => this.confirm())
      }
      .width('100%')
    }
    .width(320)
    .constraintSize({ maxWidth: 420 })
    .padding(22)
    .backgroundColor(AppTheme.surface)
    .borderRadius(24)
    .border({ width: 1, color: AppTheme.stroke })
    .shadow(AppTheme.shadow)
    .onKeyEvent((event: KeyEvent) => {
      if (isEscapeKey(event)) {
        this.cancel();
        return true;
      }
      return false;
    })
  }
}

/** 详情面板信息行 */
export interface DetailInfoRow {
  label: ResourceStr;
  value: string;
}
@Component
/** 文件详情面板 */
export struct FileDetailSheet {
  title: string = '';
  meta: string = '';
  badge: string = '';
  badgeColor: ResourceColor = AppTheme.accent;
  /** 是否为文件夹（标题区显示文件夹图标） */
  isDir: boolean = false;
  isFavorite: boolean = false;
  canFavorite: boolean = false;
  canRename: boolean = false;
  canDownload: boolean = false;
  canDelete: boolean = false;
  /** 附加信息行（所有者、大小、动态、共享情况等） */
  @Prop detailRows: DetailInfoRow[] = [];
  bottomInset: number = 0;
  /** 面板距屏幕底部的距离（手机端用于避开悬浮 Tab 栏） */
  bottomOffset: number = 0;
  onClose: () => void = () => {};
  onDownload: () => void = () => {};
  onFavorite: () => void = () => {};
  onRename: () => void = () => {};
  onDelete: () => void = () => {};

  /** 详情面板中的信息行 */
  @Builder
  ActionItem(icon: Resource, label: ResourceStr, tint: ResourceColor, action: () => void) {
    Column({ space: 7 }) {
      Stack() {
        Image(icon)
          .width(21)
          .height(21)
          .fillColor(tint)
      }
      .width(48)
      .height(48)
      .borderRadius(16)
      .backgroundColor(AppTheme.surfaceCard)

      Text(label)
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
    }
    .layoutWeight(1)
    .padding({ top: 4, bottom: 4 })
    .borderRadius(14)
    .border({ width: 2, color: Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .accessibilityText(Strings.resolve(label))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        action();
        return true;
      }
      return false;
    })
    .onClick(() => action())
  }

  /** 面板根布局（作为 bindSheet 内容，遮罩/圆角由系统 Sheet 提供） */
  build() {
    Column({ space: 18 }) {
      Row({ space: 12 }) {
          Stack() {
            if (this.isDir) {
              Image($r('app.media.ic_folder'))
                .width(44)
                .height(44)
                .fillColor(AppTheme.accent)
            } else {
              Text(this.badge)
                .fontSize(this.badge.length > 4 ? 10 : 12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.badgeColor)
            }
          }
          .width(50)
          .height(50)
          .borderRadius(17)
          .backgroundColor(AppTheme.surface)

          Column({ space: 4 }) {
            Text(this.title)
              .fontSize(AppType.bodyLg)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textPrimary)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.meta)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_close'),
            buttonSize: 34,
            iconSize: AppType.bodyLg,
            buttonBackground: AppTheme.inputBackground,
            onTap: (): void => {
              this.onClose();
            }
          })
        }
        .width('100%')

        if (this.detailRows.length > 0) {
          Column({ space: 2 }) {
            ForEach(this.detailRows, (row: DetailInfoRow) => {
              InfoRow({ rowLabel: row.label, rowValue: row.value })
            }, (row: DetailInfoRow) => Strings.resolve(row.label) + row.value)
          }
          .width('100%')
          .padding({ left: 2, right: 2 })
        }

        if (this.canDownload || this.canFavorite || this.canRename || this.canDelete) {
        Row() {
          if (this.canDownload) {
            this.ActionItem($r('app.media.ic_download'), $r('app.string.action_download'), AppTheme.accent, () => this.onDownload())
          }
          if (this.canFavorite) {
            this.ActionItem($r('app.media.ic_star'),
              this.isFavorite ? $r('app.string.action_unfavorite') : $r('app.string.action_favorite'), AppTheme.warning,
              () => this.onFavorite())
          }
          if (this.canRename) {
            this.ActionItem($r('app.media.ic_edit'), $r('app.string.action_rename'), AppTheme.textSecondary, () => this.onRename())
          }
          if (this.canDelete) {
            this.ActionItem($r('app.media.ic_trash'), $r('app.string.common_delete'), AppTheme.danger, () => this.onDelete())
          }
        }
        .width('100%')
        }
    }
    .width('100%')
    .constraintSize({ maxHeight: '82%' })
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 20, right: 20, top: 12, bottom: 20 })
    .backgroundColor(AppTheme.pageBackground)
  }
}




























































