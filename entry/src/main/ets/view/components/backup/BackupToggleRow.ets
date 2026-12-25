/**
 * 备份页通用开关行。
 * 相册、联系人、文件夹备份共用，保证三页样式一致。
 */

import { AppTheme, AppType } from '../../../common/Theme';

@Component
export struct BackupToggleRow {
  @Prop rowIcon: Resource = $r('sys.symbol.gearshape');
  @Prop rowTitle: ResourceStr = '';
  @Prop rowSubtitle: ResourceStr = '';
  @Prop rowOn: boolean = false;
  @Prop rowEnabled: boolean = true;
  onChange: (on: boolean) => void = () => {};

  build() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(this.rowIcon)
          .fontSize(AppType.headline)
          .fontColor([this.rowEnabled ? AppTheme.accent : AppTheme.textTertiary])
      }
      .width(36)
      .height(36)
      .borderRadius(12)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 3 }) {
        Text(this.rowTitle)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.rowEnabled ? AppTheme.textPrimary : AppTheme.textTertiary)
        if (typeof this.rowSubtitle === 'string' ? this.rowSubtitle.length > 0 : true) {
          Text(this.rowSubtitle)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Toggle({ type: ToggleType.Switch, isOn: this.rowOn })
        .selectedColor(AppTheme.accent)
        .enabled(this.rowEnabled)
        .onChange((isOn: boolean) => this.onChange(isOn))
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
    .opacity(this.rowEnabled ? 1 : 0.5)
  }
}
