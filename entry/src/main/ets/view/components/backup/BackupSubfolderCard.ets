/**
 * 媒体库备份子目录卡片。
 * 同一张卡片内包含「按拍摄日期创建子目录」开关与年/年月/年月日粒度选项。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { PhotoBackupGranularity, photoBackupSubfolder } from '../../../model/PhotoBackupSettings';
import { BackupDateRangeCard } from './BackupDateRangeCard';

@Component
export struct BackupSubfolderCard {
  @Prop subfolderOn: boolean = true;
  @Prop granularity: PhotoBackupGranularity = 'yearly';
  @Prop cardEnabled: boolean = true;
  onToggle: (on: boolean) => void = () => {};
  onSelect: (granularity: PhotoBackupGranularity) => void = () => {};

  /** 粒度示例：以当前日期生成 */
  private exampleOf(granularity: PhotoBackupGranularity): string {
    return `${photoBackupSubfolder(Date.now(), granularity)}/`;
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.calendar'))
            .fontSize(AppType.headline)
            .fontColor([this.cardEnabled ? AppTheme.accent : AppTheme.textTertiary])
        }
        .width(36)
        .height(36)
        .borderRadius(12)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 3 }) {
          Text($r('app.string.backup_subfolder_title'))
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.cardEnabled ? AppTheme.textPrimary : AppTheme.textTertiary)
          Text($r('app.string.backup_subfolder_sub'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Toggle({ type: ToggleType.Switch, isOn: this.subfolderOn })
          .selectedColor(AppTheme.accent)
          .enabled(this.cardEnabled)
          .onChange((isOn: boolean) => this.onToggle(isOn))
      }
      .width('100%')

      if (this.subfolderOn) {
        Row({ space: 8 }) {
          BackupDateRangeCard({
            selected: this.granularity === 'yearly',
            title: $r('app.string.backup_by_year'),
            description: this.exampleOf('yearly'),
            cardEnabled: this.cardEnabled,
            onSelect: (): void => {
              this.onSelect('yearly');
            }
          })
          BackupDateRangeCard({
            selected: this.granularity === 'monthly',
            title: $r('app.string.backup_by_month'),
            description: this.exampleOf('monthly'),
            cardEnabled: this.cardEnabled,
            onSelect: (): void => {
              this.onSelect('monthly');
            }
          })
          BackupDateRangeCard({
            selected: this.granularity === 'daily',
            title: $r('app.string.backup_by_day'),
            description: this.exampleOf('daily'),
            cardEnabled: this.cardEnabled,
            onSelect: (): void => {
              this.onSelect('daily');
            }
          })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }
}
