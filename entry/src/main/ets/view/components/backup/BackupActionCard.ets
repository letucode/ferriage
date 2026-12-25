/**
 * 备份页通用「立即备份」卡片。
 * 三页按钮与说明一致；「本次强制重新上传」为一次性选项，不写入配置。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { BACKUP_ACTION_SUBTITLE } from '../../../common/BackupContract';
import { Strings } from '../../../common/Strings';

@Component
export struct BackupActionCard {
  @Prop title: ResourceStr = $r('app.string.action_backup_now');
  @Prop subtitle: ResourceStr = $r('app.string.backup_action_subtitle');
  @Prop forceSubtitle: ResourceStr = $r('app.string.backup_force_subtitle');
  @Prop running: boolean = false;
  @Prop actionEnabled: boolean = true;
  @Prop forceReupload: boolean = false;
  @Prop forceEnabled: boolean = true;
  @Prop disabledHint: ResourceStr = '';
  onToggleForce: (on: boolean) => void = () => {};
  onAction: () => void = () => {};

  private hasText(value: ResourceStr): boolean {
    return typeof value === 'string' ? value.length > 0 : true;
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.arrow_up_to_line'))
            .fontSize(AppType.headline)
            .fontColor([AppTheme.accent])
        }
        .width(36)
        .height(36)
        .borderRadius(12)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 2 }) {
          Text(this.title)
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text(this.subtitle)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')

      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text($r('app.string.backup_force_reupload'))
            .fontSize(AppType.sub)
            .fontColor(this.forceEnabled ? AppTheme.textPrimary : AppTheme.textTertiary)
          Text(this.forceSubtitle)
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Toggle({ type: ToggleType.Switch, isOn: this.forceReupload })
          .selectedColor(AppTheme.accent)
          .enabled(this.forceEnabled)
          .onChange((isOn: boolean) => this.onToggleForce(isOn))
      }
      .width('100%')
      .padding({ top: 2 })

      Button(this.running
          ? Strings.text($r('app.string.backup_running_short').id)
          : Strings.resolve(this.title))
        .width('100%')
        .height(40)
        .fontSize(AppType.bodySm)
        .fontColor(Color.White)
        .backgroundColor(AppTheme.accent)
        .borderRadius(13)
        .enabled(this.actionEnabled && !this.running)
        .opacity((this.actionEnabled && !this.running) ? 1 : 0.5)
        .onClick(() => {
          if (this.actionEnabled && !this.running) {
            this.onAction();
          }
        })

      if (!this.running && !this.actionEnabled && this.hasText(this.disabledHint)) {
        Text(this.disabledHint)
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textSecondary)
          .width('100%')
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }
}
