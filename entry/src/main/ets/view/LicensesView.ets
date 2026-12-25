/**
 * 开源许可与第三方组件页。
 * 全部为本地静态说明，不包含外部链接。
 */

import { AppTheme, AppType } from '../common/Theme';
import { PageMotion } from '../common/Motion';
import { detailSidePadding, settingsContentWidthOf, scrollBarState } from '../common/UiLayout';
import { SettingsPageHeader } from './components/SettingsPageChrome';

/** 单个开源组件条目 */
class LicenseEntry {
  readonly name: ResourceStr;
  readonly license: ResourceStr;
  readonly note: ResourceStr;

  constructor(name: ResourceStr, license: ResourceStr, note: ResourceStr) {
    this.name = name;
    this.license = license;
    this.note = note;
  }
}

const LICENSE_ENTRIES: LicenseEntry[] = [
  new LicenseEntry('FFmpeg', 'LGPL-2.1-or-later', $r('app.string.licenses_note_ffmpeg')),
  new LicenseEntry('libvpx', 'BSD-3-Clause', $r('app.string.licenses_note_libvpx')),
  new LicenseEntry('openh264', 'BSD-2-Clause', $r('app.string.licenses_note_openh264')),
  new LicenseEntry('libaom (AV1)', 'BSD-2-Clause', $r('app.string.licenses_note_libaom')),
  new LicenseEntry('LAME (libmp3lame)', 'LGPL-2.1', $r('app.string.licenses_note_lame')),
  new LicenseEntry('libogg', 'BSD-3-Clause', $r('app.string.licenses_note_libogg')),
  new LicenseEntry('libvorbis', 'BSD-3-Clause', $r('app.string.licenses_note_libvorbis')),
  new LicenseEntry('Kvazaar', 'LGPL-2.1', $r('app.string.licenses_note_kvazaar')),
  new LicenseEntry($r('app.string.licenses_other_name'), $r('app.string.licenses_other_license'), $r('app.string.licenses_note_other'))
];

/** 开源许可页 */
@Component
export struct LicensesView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  private pathStack: NavPathStack = new NavPathStack();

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
          title: $r('app.string.licenses_title'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 12 }) {
          ForEach(LICENSE_ENTRIES, (entry: LicenseEntry) => {
            ListItem() {
              Column({ space: 6 }) {
                Row({ space: 8 }) {
                  Text(entry.name)
                    .fontSize(AppType.sub)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(AppTheme.textPrimary)
                    .layoutWeight(1)
                  Text(entry.license)
                    .fontSize(AppType.micro)
                    .fontColor(AppTheme.accent)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(6)
                    .backgroundColor(AppTheme.accentSoft)
                }
                .width('100%')

                Text(entry.note)
                  .fontSize(AppType.caption)
                  .lineHeight(18)
                  .fontColor(AppTheme.textSecondary)
                  .width('100%')
              }
              .width('100%')
              .padding(16)
              .borderRadius(AppTheme.radiusCard)
              .backgroundColor(AppTheme.surfaceCard)
              .border({ width: 1, color: AppTheme.strokeSoft })
            }
          }, (entry: LicenseEntry, index: number): string => `${index}`)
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
