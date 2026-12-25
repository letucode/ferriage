import { UiFeedback } from '../common/UiFeedback';
import { PageMotion } from '../common/Motion';
import { ErrorMapper } from '../common/ErrorMapper';
/**
 * 媒体播放能力诊断页。
 * 实时展示本机 AVCodec 的视频/音频解码与编码能力。
 */

import { pasteboard } from '@kit.BasicServicesKit';
import { AppTheme, AppType } from '../common/Theme';
import { detailSidePadding, settingsContentWidthOf, scrollBarState } from '../common/UiLayout';
import {
  createEmptyMediaCapabilitySnapshot,
  MediaCapabilityService,
  MediaCapabilitySnapshot,
  MediaCodecCapability
} from '../service/MediaCapabilityService';
import { SettingsPageHeader, SettingsSectionLabel } from './components/SettingsPageChrome';
import { Strings } from '../common/Strings';

/** 媒体播放能力诊断页 */
@Component
export struct MediaCapabilitiesView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @State loading: boolean = true;
  @State errorText: string = '';
  @State snapshot: MediaCapabilitySnapshot = createEmptyMediaCapabilitySnapshot();
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    this.load(false);
  }

  /** 加载/刷新能力 */
  private async load(force: boolean): Promise<void> {
    this.loading = true;
    this.errorText = '';
    try {
      this.snapshot = await MediaCapabilityService.load(force);
    } catch (error) {
      this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
    } finally {
      this.loading = false;
    }
  }

  /** 复制完整 JSON */
  private copyAll(): void {
    const text: string = JSON.stringify(this.snapshot, null, 2);
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      UiFeedback.toastText(this.getUIContext(),
        Strings.text($r('app.string.cap_copied').id));
    }).catch(() => {
      UiFeedback.toastText(this.getUIContext(),
        Strings.text($r('app.string.cap_copy_failed').id));
    });
  }

  /** 单个编码器卡片 */
  @Builder
  CodecCard(item: MediaCodecCapability) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(item.name.length > 0 ? item.name : item.mime)
          .fontSize(AppType.sub)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(item.hardware
          ? Strings.text($r('app.string.cap_hardware').id)
          : Strings.text($r('app.string.cap_software').id))
          .fontSize(AppType.micro)
          .fontColor(item.hardware ? AppTheme.accent : AppTheme.textSecondary)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor(item.hardware ? AppTheme.accentSoft : AppTheme.surfaceAlt)
      }
      .width('100%')

      Text(item.mime)
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .width('100%')

      Text(item.detail.length > 0
        ? item.detail.replace(/;/g, '\n')
        : Strings.text($r('app.string.cap_no_detail').id))
        .fontSize(AppType.micro)
        .lineHeight(15)
        .fontColor(AppTheme.textTertiary)
        .width('100%')
    }
    .width('100%')
    .padding(12)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  /** 能力分组 */
  @Builder
  CodecGroup(label: ResourceStr, list: MediaCodecCapability[]) {
    Column({ space: 8 }) {
      SettingsSectionLabel({ label: label })
      if (list.length === 0) {
        Text($r('app.string.cap_no_codec'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
          .padding({ left: 4, top: 4, bottom: 4 })
      } else {
        ForEach(list, (item: MediaCodecCapability) => {
          this.CodecCard(item)
        }, (item: MediaCodecCapability): string => `${item.mime}|${item.name}|${item.hardware}`)
      }
    }
    .width('100%')
  }

  @StorageProp('windowWidth') windowWidth: number = 360;

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          sidePadding: this.sidePad(),
          title: $r('app.string.cap_title'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        Row({ space: 10 }) {
          Button($r('app.string.action_refresh'))
            .height(32)
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textPrimary)
            .backgroundColor(AppTheme.surfaceAlt)
            .borderRadius(16)
            .enabled(!this.loading)
            .onClick(() => {
              this.load(true);
            })
          Button($r('app.string.action_copy_all'))
            .height(32)
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.accent)
            .backgroundColor(AppTheme.accentSoft)
            .borderRadius(16)
            .enabled(!this.loading)
            .onClick(() => this.copyAll())
          Blank()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })

        if (this.loading) {
          Column({ space: 10 }) {
            LoadingProgress()
              .width(28)
              .height(28)
              .color(AppTheme.accent)
            Text($r('app.string.cap_loading'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0) {
          Column({ space: 8 }) {
            Text($r('app.string.error_load_short'))
              .fontSize(AppType.bodySm)
              .fontColor(AppTheme.textPrimary)
            Text(this.errorText)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: 12 }) {
            ListItem() {
              this.CodecGroup($r('app.string.cap_video_decode'), this.snapshot.videoDecoders)
            }
            ListItem() {
              this.CodecGroup($r('app.string.cap_video_encode'), this.snapshot.videoEncoders)
            }
            ListItem() {
              this.CodecGroup($r('app.string.cap_audio_decode'), this.snapshot.audioDecoders)
            }
            ListItem() {
              this.CodecGroup($r('app.string.cap_audio_encode'), this.snapshot.audioEncoders)
            }
            ListItem() {
              Text($r('app.string.cap_note'))
                .fontSize(AppType.micro)
                .lineHeight(16)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
                .padding({ left: 6, right: 6, top: 4 })
            }
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: this.sidePad(), right: this.sidePad(), top: 4, bottom: 24 })
          .contentEndOffset(this.bottomSafeArea + 8)
          .scrollBar(scrollBarState(this.windowWidth))
          .edgeEffect(EdgeEffect.Spring)
        }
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
