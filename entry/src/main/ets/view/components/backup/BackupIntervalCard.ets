/**
 * 自动检查周期选择卡片。
 * 三套备份各自保存周期；仅作为启动/回前台检查的节流阈值，不是后台定时任务。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import {
  BACKUP_INTERVAL_OPTIONS,
  DEFAULT_BACKUP_INTERVAL_MINUTES
} from '../../../common/BackupContract';
import { Strings } from '../../../common/Strings';
import { setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';

@Component
export struct BackupIntervalCard {
  @Prop minutes: number = DEFAULT_BACKUP_INTERVAL_MINUTES;
  @Prop intervalEnabled: boolean = true;
  onSelect: (minutes: number) => void = () => {};

  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.clock'))
            .fontSize(AppType.headline)
            .fontColor([this.intervalEnabled ? AppTheme.accent : AppTheme.textTertiary])
        }
        .width(36)
        .height(36)
        .borderRadius(12)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 3 }) {
          Text($r('app.string.backup_interval'))
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.intervalEnabled ? AppTheme.textPrimary : AppTheme.textTertiary)
          Text($r('app.string.backup_interval_desc'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      Row({ space: 8 }) {
        ForEach(BACKUP_INTERVAL_OPTIONS, (option: number) => {
          Column() {
            Text(Strings.plural($r('app.plural.backup_minutes').id, option, [option]))
              .fontSize(AppType.sub)
              .fontWeight(this.minutes === option ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.minutes === option ? AppTheme.accent : AppTheme.textPrimary)
              .maxLines(1)
          }
          .layoutWeight(1)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .borderRadius(12)
          .backgroundColor(this.minutes === option ? AppTheme.accentSoft : AppTheme.surfaceAlt)
          .border({ width: 1,
            color: this.minutes === option ? AppTheme.accent : AppTheme.strokeSoft })
          .opacity(this.intervalEnabled ? 1 : 0.5)
          .enabled(this.intervalEnabled)
          .focusable(this.intervalEnabled)
          .hoverEffect(HoverEffect.Highlight)
          .stateStyles({
            focused: {
              .border({ width: 2, color: AppTheme.accent })
            }
          })
          .onHover((isHover: boolean) => {
            setHandCursor(isHover && this.intervalEnabled);
          })
          .onClick(() => {
            if (this.intervalEnabled && this.minutes !== option) {
              this.onSelect(option);
            }
          })
          .onKeyEvent((event: KeyEvent) => {
            if (isActivateKey(event) && this.intervalEnabled) {
              this.onSelect(option);
              return true;
            }
            return false;
          })
        }, (option: number): string => `${option}`)
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }
}
