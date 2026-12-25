import { AppTheme, AppType } from '../../common/Theme';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';

/** 底部弹窗统一布局栅格 */
export const SHEET_LEFT_INSET: number = 16;
export const SHEET_RIGHT_INSET: number = 12;
export const SHEET_ICON_SIZE: number = 32;
export const SHEET_ICON_GAP: number = 12;
export const SHEET_TEXT_INSET: number = 60;
export const SHEET_TRAILING_SLOT: number = 28;
export const SHEET_ROW_HEIGHT: number = 52;
export const SHEET_SINGLE_ROW_HEIGHT: number = 48;
export const SHEET_HEADER_HEIGHT: number = 44;
export const SHEET_DIVIDER_LEFT: number = 60;
export const SHEET_DIVIDER_RIGHT: number = 16;

/** 筛选面板统一头部：标题 + 关闭按钮 */
@Component
export struct FilterSheetHeader {
  @Prop title: ResourceStr = '';
  onClose: () => void = () => {};

  build() {
    Row({ space: 10 }) {
      Text(this.title)
        .fontSize(AppType.bodyLg)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)
        .layoutWeight(1)
      AppIconButton({
        icon: $r('sys.symbol.xmark'),
        label: $r('app.string.common_close'),
        buttonSize: 32,
        iconSize: AppType.bodySm,
        buttonBackground: AppTheme.inputBackground,
        onTap: (): void => {
          this.onClose();
        }
      })
    }
    .width('100%')
    .height(SHEET_HEADER_HEIGHT)
    .alignItems(VerticalAlign.Center)
  }
}

/** 筛选面板统一选项行：图标 + 文案 + 勾选，固定 46vp 行高 */
@Component
export struct FilterChoiceRow {
  @Prop label: string = '';
  @Prop icon: Resource = $r('sys.symbol.folder');
  /** 图标为系统 Symbol */
  @Prop symbolIcon: boolean = false;
  /** 普通图片图标是否按主题色着色 */
  @Prop tintIcon: boolean = false;
  @Prop checked: boolean = false;
  @Prop rowEnabled: boolean = true;
  onTap: () => void = () => {};

  build() {
    Row({ space: SHEET_ICON_GAP }) {
      Stack() {
        if (this.symbolIcon) {
          SymbolGlyph(this.icon)
            .fontSize(AppType.bodyLg)
            .fontColor([AppTheme.accent])
        } else if (this.tintIcon) {
          Image(this.icon)
            .width(AppType.bodyLg)
            .height(AppType.bodyLg)
            .objectFit(ImageFit.Contain)
            .fillColor(AppTheme.accent)
        } else {
          Image(this.icon)
            .width(AppType.bodyLg)
            .height(AppType.bodyLg)
            .objectFit(ImageFit.Contain)
        }
      }
      .width(SHEET_ICON_SIZE)
      .height(SHEET_ICON_SIZE)
      .borderRadius(SHEET_ICON_SIZE / 2)
      .backgroundColor(AppTheme.accentSoft)

      Text(this.label)
        .fontSize(AppType.sub)
        .fontColor(this.rowEnabled ? AppTheme.textPrimary : AppTheme.textTertiary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Stack() {
        if (this.checked) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(AppType.bodyLg)
            .fontColor([AppTheme.accent])
        }
      }
      .width(SHEET_TRAILING_SLOT)
      .height(SHEET_TRAILING_SLOT)
      .alignContent(Alignment.Center)
    }
    .width('100%')
    .height(SHEET_SINGLE_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .opacity(this.rowEnabled ? 1 : 0.45)
    .border({ width: 2, color: Color.Transparent })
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
      if (isActivateKey(event) && this.rowEnabled) {
        this.onTap();
        return true;
      }
      return false;
    })
    .onClick(() => {
      if (this.rowEnabled) {
        this.onTap();
      }
    })
  }
}
