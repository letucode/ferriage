/**
 * 备份失败详情面板（照片/文件夹共用）。
 * 展示每个失败项的名称、原因分类、处理建议与尝试次数，
 * 并提供单条重试、忽略此项与全部重试入口。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { scrollBarState } from '../../../common/UiLayout';
import { Strings } from '../../../common/Strings';
import { BackupFailureClassifier } from '../../../service/BackupFailureClassifier';
import { AppIconButton } from '../AppIconButton';

/** 单次最多展示的失败项数量，避免超长列表卡顿 */
const MAX_DISPLAY: number = 200;

/** 失败面板通用条目 */
export class BackupFailureItem {
  /** 唯一键（媒体 URI 或 sourceUri\0relativePath） */
  key: string = '';
  /** 展示名称 */
  displayName: string = '';
  /** 失败分类 */
  reasonKind: number = 0;
  /** 已尝试次数 */
  attempts: number = 0;
  /** 是否支持“重新校验”（已知远端路径的校验类失败） */
  canVerify: boolean = false;
}

@Component
export struct BackupFailureSheet {
  @Prop failures: BackupFailureItem[] = [];
  @Prop busy: boolean = false;
  onRetry: (key: string) => void = () => {};
  onRetryAll: () => void = () => {};
  onIgnore: (key: string) => void = () => {};
  onClose: () => void = () => {};
  @StorageProp('windowWidth') windowWidth: number = 360;

  private visibleFailures(): BackupFailureItem[] {
    return this.failures.length > MAX_DISPLAY ? this.failures.slice(0, MAX_DISPLAY) : this.failures;
  }

  @Builder
  FailureCard(item: BackupFailureItem) {
    Column({ space: 6 }) {
      Text(item.displayName)
        .fontSize(AppType.bodySm)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Text(BackupFailureClassifier.title(item.reasonKind))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.danger)
        .width('100%')

      Text(BackupFailureClassifier.suggestion(item.reasonKind))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .width('100%')

      Row({ space: 8 }) {
        Text(Strings.text($r('app.string.backup_failure_attempts').id, [item.attempts]))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .layoutWeight(1)

        Button($r('app.string.backup_failure_ignore'))
          .height(28)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .backgroundColor(AppTheme.inputBackground)
          .borderRadius(9)
          .enabled(!this.busy)
          .onClick((): void => {
            this.onIgnore(item.key);
          })

        Button(item.canVerify
          ? $r('app.string.backup_failure_reverify_item')
          : $r('app.string.backup_failure_retry_item'))
          .height(28)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.accent)
          .backgroundColor(AppTheme.accentSoft)
          .borderRadius(9)
          .enabled(!this.busy)
          .onClick((): void => {
            this.onRetry(item.key);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(12)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text($r('app.string.backup_failure_title'))
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary)
          .layoutWeight(1)

        AppIconButton({
          icon: $r('sys.symbol.xmark'),
          label: $r('app.string.common_close'),
          buttonSize: 30,
          iconSize: AppType.bodySm,
          buttonBackground: AppTheme.inputBackground,
          onTap: (): void => {
            this.onClose();
          }
        })
      }
      .width('100%')

      Text($r('app.string.backup_failed_items', this.failures.length))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .width('100%')

      if (this.failures.length > MAX_DISPLAY) {
        Text(Strings.text($r('app.string.backup_failure_more_items').id, [MAX_DISPLAY]))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
      }

      List({ space: 10 }) {
        ForEach(this.visibleFailures(), (item: BackupFailureItem) => {
          ListItem() {
            this.FailureCard(item)
          }
        }, (item: BackupFailureItem): string => item.key)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(scrollBarState(this.windowWidth))
      .edgeEffect(EdgeEffect.Spring)

      Button($r('app.string.backup_failure_retry_all'))
        .width('100%')
        .height(40)
        .fontSize(AppType.bodySm)
        .fontColor(Color.White)
        .backgroundColor(AppTheme.accent)
        .borderRadius(13)
        .enabled(!this.busy)
        .onClick((): void => {
          this.onRetryAll();
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 20, right: 20, top: 8, bottom: 16 })
    .backgroundColor(AppTheme.pageBackground)
  }
}
