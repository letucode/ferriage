import { AppTheme, AppType, AppSpace } from '../../common/Theme';
import { PageMotion } from '../../common/Motion';
import { AppIconButton } from './AppIconButton';

/** 设置类二级页统一标题栏 */
@Component
export struct SettingsPageHeader {
  @Prop title: ResourceStr = '';
  @Prop subtitle: string = '';
  @Prop topInset: number = 0;
  /** 左右内边距：宽屏路由页传入与正文一致的居中留白；默认 16（内联设置页） */
  @Prop sidePadding: number = AppSpace.md;
  /** 是否在右上角显示帮助按钮 */
  @Prop showHelp: boolean = false;
  onBack: () => void = () => {};
  onHelp: () => void = () => {};

  build() {
    Row({ space: 8 }) {
      AppIconButton({
        icon: $r('sys.symbol.chevron_left'),
        label: $r('app.string.a11y_back'),
        buttonSize: 40,
        iconSize: AppType.titleMd,
        onTap: (): void => {
          // 转场进行中忽略重复返回，避免连续弹栈
          if (PageMotion.isActive()) {
            return;
          }
          this.onBack();
        }
      })

      Column({ space: 1 }) {
        Text(this.title)
          .fontSize(AppType.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.showHelp) {
        AppIconButton({
          icon: $r('sys.symbol.questionmark_circle'),
          label: $r('app.string.backup_help_button'),
          buttonSize: 40,
          iconSize: AppType.titleMd,
          onTap: (): void => {
            this.onHelp();
          }
        })
      }
    }
    .width('100%')
    .height(this.topInset + (this.subtitle.length > 0 ? 64 : 56))
    .padding({ left: this.sidePadding, right: this.sidePadding, top: this.topInset + 8 })
    .backgroundColor(AppTheme.pageBackground)
  }
}

/** 设置类二级页统一分区标题 */
@Component
export struct SettingsSectionLabel {
  @Prop label: ResourceStr = '';

  build() {
    Text(this.label)
      .fontSize(AppType.captionLg)
      .fontWeight(FontWeight.Medium)
      .fontColor(AppTheme.textSecondary)
      .width('100%')
      .padding({ left: 6, top: 6, bottom: 2 })
  }
}

/** 设置类二级页顶部提示行 */
@Component
export struct SettingsPageHint {
  @Prop text: ResourceStr = '';

  build() {
    Text(this.text)
      .fontSize(AppType.caption)
      .lineHeight(18)
      .fontColor(AppTheme.textTertiary)
      .width('100%')
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
  }
}
