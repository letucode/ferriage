/**
 * PDF 预览诊断：统一 hilog 与最近事件环形缓冲，便于定位“为什么打不开/白屏”。
 * 仅用于诊断，不参与预览就绪/失败判定；绝不记录 Authorization 值。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { Strings } from '../common/Strings';

const PDF_DOMAIN: number = 0x0000;
const PDF_TAG: string = 'PdfPreview';
const MAX_EVENTS: number = 80;

/** 诊断事件 */
export interface PdfDiagEvent {
  at: number;
  level: string;
  key: string;
  detail: string;
}

/** PDF 预览诊断 */
export class PdfPreviewDiagnostics {
  private static events: PdfDiagEvent[] = [];

  /** 普通事件 */
  static log(key: string, detail: string): void {
    hilog.info(PDF_DOMAIN, PDF_TAG, '[%{public}s] %{public}s', key, detail);
    PdfPreviewDiagnostics.push('I', key, detail);
  }

  /** 警告 */
  static warn(key: string, detail: string): void {
    hilog.warn(PDF_DOMAIN, PDF_TAG, '[%{public}s] %{public}s', key, detail);
    PdfPreviewDiagnostics.push('W', key, detail);
  }

  /** 错误 */
  static error(key: string, detail: string): void {
    hilog.error(PDF_DOMAIN, PDF_TAG, '[%{public}s] %{public}s', key, detail);
    PdfPreviewDiagnostics.push('E', key, detail);
  }

  /** 清空（每次打开 PDF 前调用，聚焦本次） */
  static clear(): void {
    PdfPreviewDiagnostics.events = [];
  }

  /** 是否为空 */
  static isEmpty(): boolean {
    return PdfPreviewDiagnostics.events.length === 0;
  }

  /** 诊断快照文本 */
  static snapshotText(): string {
    const lines: string[] = [];
    for (let index = 0; index < PdfPreviewDiagnostics.events.length; index++) {
      const item: PdfDiagEvent = PdfPreviewDiagnostics.events[index];
      const time: Date = new Date(item.at);
      lines.push(`${time.toTimeString().substring(0, 8)} ${item.level} ${item.key}: ${item.detail}`);
    }
    return lines.join('\n');
  }

  /** 基于最近事件的启发式结论（帮助快速判断根因） */
  static diagnose(): string {
    if (PdfPreviewDiagnostics.events.length === 0) {
      return Strings.textOr($r('app.string.diag_pdf_none').id,
        'No data. Open a PDF once.');
    }
    const text: string = PdfPreviewDiagnostics.detailText();
    if (text.indexOf('body-login') >= 0 || text.indexOf('/login') >= 0 ||
      text.indexOf('title=login') >= 0) {
      return Strings.text($r('app.string.diag_pdf_reason_auth').id);
    }
    if (text.indexOf('code=404') >= 0) {
      return Strings.text($r('app.string.diag_pdf_reason_route').id);
    }
    if (text.indexOf('code=403') >= 0) {
      return Strings.text($r('app.string.diag_pdf_reason_forbidden').id);
    }
    if (text.indexOf('error code=') >= 0 || text.indexOf('err_') >= 0) {
      return Strings.text($r('app.string.diag_pdf_reason_webview').id);
    }
    if (text.indexOf('content') >= 0 && text.indexOf('len=0') >= 0) {
      return Strings.text($r('app.string.diag_pdf_reason_blank').id);
    }
    if (text.indexOf('ready') >= 0) {
      return Strings.text($r('app.string.diag_pdf_reason_ready').id);
    }
      return Strings.text($r('app.string.diag_pdf_reason_unknown').id);
  }

  /** 拼接全部事件文本（小写）用于规则匹配 */
  private static detailText(): string {
    let text: string = '';
    for (let index = 0; index < PdfPreviewDiagnostics.events.length; index++) {
      text = text + ' ' + PdfPreviewDiagnostics.events[index].key + ' ' +
        PdfPreviewDiagnostics.events[index].detail;
    }
    return text.toLowerCase();
  }

  /** 记录到环形缓冲 */
  private static push(level: string, key: string, detail: string): void {
    PdfPreviewDiagnostics.events.push({
      at: Date.now(),
      level: level,
      key: key,
      detail: detail
    });
    if (PdfPreviewDiagnostics.events.length > MAX_EVENTS) {
      PdfPreviewDiagnostics.events.shift();
    }
  }
}
