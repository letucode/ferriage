import { UiFeedback } from '../common/UiFeedback';
import { PageMotion } from '../common/Motion';
/**
 * 诊断页。
 * 汇总媒体播放能力、媒体播放诊断与 PDF 预览诊断。
 */

import { pasteboard } from '@kit.BasicServicesKit';
import { AppTheme, AppType } from '../common/Theme';
import { detailSidePadding, scrollBarState, setHandCursor, settingsContentWidthOf } from '../common/UiLayout';
import { isActivateKey } from '../common/Interaction';
import { ROUTE_MEDIA_CAPABILITIES } from '../model/Models';
import { FfmpegBridge } from '../service/FfmpegBridge';
import { MediaDiagnostics } from '../service/MediaDiagnostics';
import { MediaPlaybackDiagnostics } from '../service/MediaPlaybackDiagnostics';
import { MediaNetworkPolicy } from '../service/MediaNetworkPolicy';
import { PdfPreviewDiagnostics } from '../service/PdfPreviewDiagnostics';
import { InfoRow } from './components/CommonViews';
import { Strings } from '../common/Strings';
import { SettingsPageHeader, SettingsSectionLabel } from './components/SettingsPageChrome';

/** 诊断页 */
@Component
export struct DiagnosticsView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @State forceProgressive: boolean = MediaNetworkPolicy.isForceProgressive();
  private pathStack: NavPathStack = new NavPathStack();

  /** 媒体播放诊断块 */
  @Builder
  MediaBlock() {
    Column({ space: 10 }) {
      InfoRow({ rowLabel: $r('app.string.diag_engine'), rowValue: MediaDiagnostics.engineText() })
      InfoRow({ rowLabel: $r('app.string.diag_ffmpeg_version'), rowValue: FfmpegBridge.versionText() })
      Text(FfmpegBridge.configurationText())
        .fontSize(AppType.micro)
        .lineHeight(15)
        .fontColor(AppTheme.textTertiary)
        .width('100%')
        .maxLines(6)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(MediaPlaybackDiagnostics.text())
        .fontSize(AppType.micro)
        .lineHeight(15)
        .fontColor(AppTheme.textSecondary)
        .width('100%')
        .maxLines(12)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row() {
        Text($r('app.string.diag_force_progressive'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.forceProgressive })
          .onChange((isOn: boolean) => {
            this.forceProgressive = isOn;
            MediaNetworkPolicy.setForceProgressive(isOn);
          })
      }
      .width('100%')
      Row() {
        Text($r('app.string.diag_copy_desc'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .layoutWeight(1)
        Button($r('app.string.action_copy'))
          .height(30)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.accent)
          .backgroundColor(AppTheme.surfaceAlt)
          .borderRadius(15)
          .onClick(() => {
            const text: string = MediaPlaybackDiagnostics.text() + '\n\n' +
              MediaDiagnostics.snapshot();
            const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
            pasteboard.getSystemPasteboard().setData(data).then(() => {
              UiFeedback.toastText(this.getUIContext(),
                Strings.text($r('app.string.diag_copied').id));
            }).catch(() => {
              MediaDiagnostics.log('diag', text);
              UiFeedback.toastText(this.getUIContext(),
                Strings.text($r('app.string.diag_written_log').id));
            });
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @StorageProp('windowWidth') windowWidth: number = 360;

  /** PDF 预览诊断块 */
  @Builder
  PdfBlock() {
    Column({ space: 10 }) {
      Text(PdfPreviewDiagnostics.diagnose())
        .fontSize(AppType.caption)
        .lineHeight(16)
        .fontColor(AppTheme.textPrimary)
        .width('100%')
      if (!PdfPreviewDiagnostics.isEmpty()) {
        Text(PdfPreviewDiagnostics.snapshotText())
          .fontSize(AppType.micro)
          .lineHeight(15)
          .fontColor(AppTheme.textSecondary)
          .width('100%')
          .maxLines(14)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Row() {
        Text($r('app.string.diag_copy_desc'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .layoutWeight(1)
        Button($r('app.string.action_copy'))
          .height(30)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.accent)
          .backgroundColor(AppTheme.surfaceAlt)
          .borderRadius(15)
          .onClick(() => {
            const text: string = PdfPreviewDiagnostics.diagnose() + '\n' +
              PdfPreviewDiagnostics.snapshotText();
            const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
            pasteboard.getSystemPasteboard().setData(data).then(() => {
              UiFeedback.toastText(this.getUIContext(),
                Strings.text($r('app.string.diag_copied').id));
            }).catch(() => {
              PdfPreviewDiagnostics.log('diag', text);
              UiFeedback.toastText(this.getUIContext(),
                Strings.text($r('app.string.diag_written_log').id));
            });
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          sidePadding: this.sidePad(),
          title: $r('app.string.diag_title'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 12 }) {
          ListItem() {
            SettingsSectionLabel({ label: $r('app.string.diag_capability_title') })
          }
          ListItem() {
            Row({ space: 10 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.play_video'))
                  .fontSize(AppType.headline)
                  .fontColor([AppTheme.accent])
              }
              .width(36)
              .height(36)
              .borderRadius(12)
              .backgroundColor(AppTheme.accentSoft)

              Column({ space: 4 }) {
                Text($r('app.string.diag_capability_title'))
                  .fontSize(AppType.bodySm)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppTheme.textPrimary)
                Text($r('app.string.diag_capability_sub'))
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.textSecondary)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text($r('app.string.action_view'))
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.accent)
            }
            .width('100%')
            .padding(14)
            .borderRadius(AppTheme.radiusCard)
            .backgroundColor(AppTheme.surfaceCard)
            .border({ width: 1, color: AppTheme.strokeSoft })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .stateStyles({
              focused: {
                .border({ width: 2, color: AppTheme.accent })
              }
            })
            .onHover((isHover: boolean) => {
              setHandCursor(isHover);
            })
            .onKeyEvent((event: KeyEvent) => {
              if (isActivateKey(event)) {
                this.pathStack.pushPathByName(ROUTE_MEDIA_CAPABILITIES, '');
                return true;
              }
              return false;
            })
            .onClick(() => {
              this.pathStack.pushPathByName(ROUTE_MEDIA_CAPABILITIES, '');
            })
          }

          ListItem() {
            SettingsSectionLabel({ label: $r('app.string.diag_media_title') })
          }
          ListItem() {
            this.MediaBlock()
          }

          ListItem() {
            SettingsSectionLabel({ label: $r('app.string.diag_pdf_title') })
          }
          ListItem() {
            this.PdfBlock()
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: this.sidePad(), right: this.sidePad(), top: 6, bottom: 24 })
        .contentEndOffset(this.bottomSafeArea + 8)
        .scrollBar(scrollBarState(this.windowWidth))
        .edgeEffect(EdgeEffect.Spring)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.pageBackground)
    }
    .hideTitleBar(true)
    .opacity(this.pageOpacity)
    .customTransition((operation: NavigationOperation, isEnter: boolean): NavDestinationTransition[] => {
      return [PageMotion.navTransition(operation, isEnter, this.getUIContext(), (value: number): void => {
        this.pageOpacity = value;
      })];
    })
    .backgroundColor(Color.Transparent)
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
    })
  }
}
