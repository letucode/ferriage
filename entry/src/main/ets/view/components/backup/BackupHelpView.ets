/**
 * 备份说明分节视图。
 * 媒体库、联系人、文件夹备份共用：小标题 + 要点列表。
 */

import { AppTheme, AppType } from '../../../common/Theme';

/** 说明分节 */
export interface BackupHelpSection {
  /** 分节标题 */
  title: ResourceStr;
  /** 分节要点 */
  lines: ResourceStr[];
}

@Component
export struct BackupHelpView {
  @Prop sections: BackupHelpSection[] = [];

  build() {
    Column({ space: 10 }) {
      ForEach(this.sections, (section: BackupHelpSection) => {
        Column({ space: 4 }) {
          Text(section.title)
            .fontSize(AppType.caption)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textSecondary)
            .width('100%')
          ForEach(section.lines, (line: ResourceStr, index: number) => {
            Row({ space: 4 }) {
              Text('·')
                .fontSize(AppType.micro)
                .lineHeight(16)
                .fontColor(AppTheme.textTertiary)
              Text(line)
                .fontSize(AppType.micro)
                .lineHeight(16)
                .fontColor(AppTheme.textTertiary)
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }, (line: ResourceStr, index: number): string => `${index}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (section: BackupHelpSection, index: number): string => `${index}`)
    }
    .width('100%')
    .padding({ left: 6, right: 6, top: 4, bottom: 4 })
  }
}
