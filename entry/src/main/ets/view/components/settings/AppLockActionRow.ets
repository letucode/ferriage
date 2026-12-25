/**
 * 应用锁操作行。
 * 独立 @Component 渲染，确保应用锁总开关变化后禁用/启用状态即时刷新。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { setHandCursor } from '../../../common/UiLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';

@Component
export struct AppLockActionRow {
  @Prop icon: Resource = $r('sys.symbol.key');
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop rowEnabled: boolean = true;
  onSelect: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(this.icon)
          .fontSize(AppType.headline)
          .fontColor([this.rowEnabled ? AppTheme.accent : AppTheme.textTertiary])
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.rowEnabled ? AppTheme.textPrimary : AppTheme.textTertiary)
        Text(this.subtitle)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
    .opacity(this.rowEnabled ? 1 : 0.55)
    .enabled(this.rowEnabled)
    .focusable(this.rowEnabled)
    .hoverEffect(HoverEffect.Highlight)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && this.rowEnabled);
    })
    .onClick(() => {
      if (this.rowEnabled) {
        this.onSelect();
      }
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down && this.rowEnabled &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onSelect();
        return true;
      }
      return false;
    })
  }
}
