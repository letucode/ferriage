/**
 * 备份页通用增量记录行。
 * 相册、联系人、文件夹备份共用，统一记录标题、说明与清除/重置操作样式。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { setHandCursor } from '../../../common/UiLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';

@Component
export struct BackupRecordRow {
  @Prop rowIcon: Resource = $r('sys.symbol.list_bullet');
  @Prop title: ResourceStr = '';
  @Prop subtitle: ResourceStr = '';
  @Prop actionLabel: ResourceStr = $r('app.string.common_clear');
  @Prop recordEnabled: boolean = true;
  onAction: () => void = () => {};

  build() {
    Row({ space: 10 }) {
      Stack() {
        SymbolGlyph(this.rowIcon)
          .fontSize(AppType.headline)
          .fontColor([this.recordEnabled ? AppTheme.accent : AppTheme.textTertiary])
      }
      .width(36)
      .height(36)
      .borderRadius(12)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(AppType.bodySm)
          .fontColor(AppTheme.textPrimary)
        Text(this.subtitle)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(this.actionLabel)
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.danger)
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .borderRadius(10)
        .backgroundColor('rgba(217, 83, 79, 0.08)')
        .enabled(this.recordEnabled)
        .opacity(this.recordEnabled ? 1 : 0.5)
        .focusable(this.recordEnabled)
        .hoverEffect(HoverEffect.Highlight)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.accent })
          }
        })
        .onHover((isHover: boolean) => {
          setHandCursor(isHover && this.recordEnabled);
        })
        .onClick(() => {
          if (this.recordEnabled) {
            this.onAction();
          }
        })
        .onKeyEvent((event: KeyEvent) => {
          if (event.type === KeyType.Down && this.recordEnabled &&
            (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
            this.onAction();
            return true;
          }
          return false;
        })
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }
}
