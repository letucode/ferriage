/**
 * 备份说明底部面板。
 * 媒体库、联系人、文件夹备份共用：标题 + 说明分节，可滚动查看。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { scrollBarState } from '../../../common/UiLayout';
import { AppIconButton } from '../AppIconButton';
import { BackupHelpSection, BackupHelpView } from './BackupHelpView';

@Component
export struct BackupHelpSheet {
  @Prop sections: BackupHelpSection[] = [];
  onClose: () => void = () => {};
  @StorageProp('windowWidth') windowWidth: number = 360;

  build() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text($r('app.string.backup_section_help'))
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

      Scroll() {
        BackupHelpView({ sections: this.sections })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(scrollBarState(this.windowWidth))
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 20, right: 20, top: 8, bottom: 16 })
    .backgroundColor(AppTheme.pageBackground)
  }
}
