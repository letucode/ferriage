/**
 * 备份日期范围选项卡片。
 * 独立 @Component 渲染，确保日期确认后选中态与说明即时刷新。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';

@Component
export struct BackupDateRangeCard {
  @Prop selected: boolean = false;
  @Prop title: ResourceStr = '';
  @Prop description: string = '';
  @Prop cardEnabled: boolean = true;
  onSelect: () => void = () => {};

  build() {
    Column({ space: 3 }) {
      Text(this.title)
        .fontSize(AppType.sub)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.selected ? AppTheme.accent : AppTheme.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (typeof this.description === 'string' ? this.description.length > 0 : true) {
        Text(this.description)
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .layoutWeight(1)
    .padding({ left: 8, right: 8, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor(this.selected ? AppTheme.accentSoft : AppTheme.surfaceCard)
    .border({ width: 1, color: this.selected ? AppTheme.accent : AppTheme.strokeSoft })
    .opacity(this.cardEnabled ? 1 : 0.5)
    .enabled(this.cardEnabled)
    .focusable(this.cardEnabled)
    .hoverEffect(HoverEffect.Highlight)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && this.cardEnabled);
    })
    .onClick(() => {
      if (this.cardEnabled) {
        this.onSelect();
      }
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event) && this.cardEnabled) {
        this.onSelect();
        return true;
      }
      return false;
    })
  }
}
