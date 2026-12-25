/**
 * 备份页通用目标目录行。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { setHandCursor } from '../../../common/UiLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';

@Component
export struct BackupDestinationRow {
  @Prop destination: string = '';
  @Prop running: boolean = false;
  onSelect: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.folder'))
          .fontSize(AppType.headline)
          .fontColor([AppTheme.accent])
      }
      .width(36)
      .height(36)
      .borderRadius(12)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text($r('app.string.backup_target_folder'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        Text(this.destination.length > 0 ? this.destination : $r('app.string.backup_root_folder'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
    .opacity(this.running ? 0.5 : 1)
    .enabled(!this.running)
    .focusable(!this.running)
    .hoverEffect(HoverEffect.Highlight)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && !this.running);
    })
    .onClick(() => {
      if (!this.running) {
        this.onSelect();
      }
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down && !this.running &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onSelect();
        return true;
      }
      return false;
    })
  }
}
