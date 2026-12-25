/**
 * 应用内法务阅读页。
 * LegalDocumentContent：纯内容组件，供路由页复用；
 * LegalDocumentView：NavDestination 包装，供设置页路由使用。
 */

import { AppTheme, AppType } from '../common/Theme';
import { PageMotion } from '../common/Motion';
import { detailSidePadding, scrollBarState, settingsContentWidthOf } from '../common/UiLayout';
import { Strings } from '../common/Strings';
import { LegalDocument, LegalDocKind, LegalSection } from '../model/LegalDocument';
import { LegalDocumentService } from '../service/LegalDocumentService';
import { SettingsPageHeader } from './components/SettingsPageChrome';

/** 法务文档内容区（可嵌入任意容器） */
@Component
export struct LegalDocumentContent {
  kind: LegalDocKind = LegalDocKind.Privacy;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onBack: () => void = () => {};
  @StorageProp('windowWidth') windowWidth: number = 360;
  @State doc: LegalDocument = new LegalDocument();
  @State loaded: boolean = false;

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  /** 标题：文件内标题优先，否则按类型回退 */
  private docTitle(): ResourceStr {
    if (this.doc.title.length > 0) {
      return this.doc.title;
    }
    return this.kind === LegalDocKind.Agreement
      ? $r('app.string.legal_doc_agreement_title')
      : $r('app.string.legal_doc_privacy_title');
  }

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      this.loaded = true;
      return;
    }
    LegalDocumentService.load(host, this.kind).then((loadedDoc: LegalDocument): void => {
      this.doc = loadedDoc;
      this.loaded = true;
    }).catch((): void => {
      this.loaded = true;
    });
  }

  build() {
    Column() {
      SettingsPageHeader({
        sidePadding: this.sidePad(),
        title: this.docTitle(),
        topInset: this.topInset,
        onBack: (): void => {
          this.onBack();
        }
      })

      Scroll() {
        Column({ space: 12 }) {
          if (!this.loaded) {
            Text($r('app.string.legal_doc_loading'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
              .width('100%')
          } else if (this.doc.sections.length === 0) {
            Text($r('app.string.legal_doc_empty'))
              .fontSize(AppType.caption)
              .lineHeight(18)
              .fontColor(AppTheme.textSecondary)
              .width('100%')
          } else {
            if (this.doc.version.length > 0) {
              Text(Strings.text($r('app.string.legal_doc_version_fmt').id, [this.doc.version]))
                .fontSize(AppType.micro)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
            }
            if (this.doc.effectiveDate.length > 0) {
              Text(Strings.text($r('app.string.legal_doc_effective_fmt').id, [this.doc.effectiveDate]))
                .fontSize(AppType.micro)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
            }
            ForEach(this.doc.sections, (section: LegalSection, sectionIndex: number): void => {
              Column({ space: 8 }) {
                if (section.title.length > 0) {
                  Text(section.title)
                    .fontSize(AppType.sub)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(AppTheme.textPrimary)
                    .width('100%')
                    .margin({ top: 6 })
                }
                ForEach(section.paragraphs, (para: string, paraIndex: number): void => {
                  Text(para)
                    .fontSize(AppType.caption)
                    .lineHeight(19)
                    .fontColor(AppTheme.textSecondary)
                    .width('100%')
                }, (para: string, paraIndex: number): string => `${sectionIndex}-${paraIndex}`)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }, (section: LegalSection, sectionIndex: number): string => `${sectionIndex}-${section.title}`)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: this.sidePad(), right: this.sidePad(), top: 6, bottom: 24 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(scrollBarState(this.windowWidth))
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: this.bottomInset })
    .backgroundColor(AppTheme.pageBackground)
  }
}

/** 路由版：作为 Navigation 的 NavDestination 使用 */
@Component
export struct LegalDocumentView {
  @State pageOpacity: number = 0;
  kind: LegalDocKind = LegalDocKind.Privacy;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  private pathStack: NavPathStack = new NavPathStack();

  build() {
    NavDestination() {
      LegalDocumentContent({
        kind: this.kind,
        topInset: this.topSafeArea,
        bottomInset: this.bottomSafeArea,
        onBack: (): void => {
          this.pathStack.pop();
        }
      })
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
