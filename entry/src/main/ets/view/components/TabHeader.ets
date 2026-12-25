/**
 * 统一紧凑 TAB 标题栏。
 * 所有 TAB 使用同一规格：24vp 标题 + 11vp 副标题，固定 56vp 头部；
 * 默认不提供返回按钮；文件/收藏页可在左侧按需显示返回入口，标题也可点击打开路径菜单。
 */

import { AppTheme, AppType, AppSpace } from '../../common/Theme';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';

/** 操作按钮组宽度（40 圆钮 + 8 间距） */
export function tabHeaderActionsWidth(count: number): number {
  return count > 0 ? count * 40 + (count - 1) * 8 : 0;
}

@Component
export struct TabHeader {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop topInset: number = 0;
  /** 标题可点击（如打开路径菜单） */
  @Prop titleClickable: boolean = false;
  /** 右上操作组宽度，用于标题避让 */
  @Prop trailingWidth: number = 0;
  /** 是否显示左侧返回按钮 */
  @Prop showBack: boolean = false;
  onTitleTap: () => void = () => {};
  onBack: () => void = () => {};

  build() {
    Row() {
      if (this.showBack) {
        AppIconButton({
          icon: $r('sys.symbol.chevron_left'),
          label: $r('app.string.a11y_back'),
          buttonSize: 40,
          iconSize: AppType.titleMd,
          onTap: (): void => {
            this.onBack();
          }
        })
          .margin({ right: 8 })
      }

      Column({ space: 2 }) {
        Row({ space: 4 }) {
          Text(this.title)
            .fontSize(AppType.title)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')

        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .layoutWeight(1)
      .padding({ right: this.trailingWidth > 0 ? this.trailingWidth + 8 : 0 })
      .alignItems(HorizontalAlign.Start)
      .borderRadius(8)
      .border({ width: 2, color: Color.Transparent })
      .focusable(this.titleClickable)
      .stateStyles({
        focused: {
          .border({ width: 2, color: AppTheme.accent })
        }
      })
      .hoverEffect(this.titleClickable ? HoverEffect.Highlight : HoverEffect.None)
      .onHover((isHover: boolean) => {
        if (this.titleClickable) {
          setHandCursor(isHover);
        }
      })
      .onClick(() => {
        if (this.titleClickable) {
          this.onTitleTap();
        }
      })
      .onKeyEvent((event: KeyEvent) => {
        if (this.titleClickable && isActivateKey(event)) {
          this.onTitleTap();
          return true;
        }
        return false;
      })
    }
    .width('100%')
    .height(this.topInset + 56)
    .padding({ left: AppSpace.md, right: AppSpace.md, top: this.topInset + 8 })
    .backgroundColor(AppTheme.pageBackground)
  }
}
