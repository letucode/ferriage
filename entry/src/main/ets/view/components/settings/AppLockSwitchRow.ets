/**
 * 应用锁开关配置行。
 * 独立 @Component 渲染，确保应用锁总开关变化后禁用/启用状态即时刷新。
 */

import { AppTheme, AppType } from '../../../common/Theme';

@Component
export struct AppLockSwitchRow {
  @Prop icon: Resource = $r('sys.symbol.lock');
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop isOn: boolean = false;
  @Prop rowEnabled: boolean = true;
  onChange: (value: boolean) => void = () => {};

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
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Toggle({ type: ToggleType.Switch, isOn: this.isOn })
        .selectedColor(AppTheme.accent)
        .enabled(this.rowEnabled)
        .onChange((value: boolean) => {
          this.onChange(value);
        })
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
    .opacity(this.rowEnabled ? 1 : 0.55)
  }
}
