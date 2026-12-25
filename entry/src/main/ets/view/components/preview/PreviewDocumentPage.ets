/**
 * 文本 / 代码 / 在线文档预览页。
 */

import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { AppTheme, AppType, FileKind } from '../../../common/Theme';
import { PREVIEW_DOCUMENT_BOTTOM_OFFSET, PREVIEW_DOCUMENT_TOP_OFFSET } from './PreviewLayout';
import { PreviewItem, createEmptyPreviewItem } from './PreviewTypes';
import { Strings } from '../../../common/Strings';
import { PdfPreviewDiagnostics } from '../../../service/PdfPreviewDiagnostics';
import { MediaStreamServer } from '../../../service/MediaStreamServer';

/** 语法高亮片段 */
interface DocSyntaxToken {
  text: string;
  color: ResourceColor;
  bold: boolean;
}

/** 文档预览页 */
@Component
export struct PreviewDocumentPage {
  @Prop item: PreviewItem = createEmptyPreviewItem();
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @Prop leftInset: number = 0;
  @Prop rightInset: number = 0;
  /** Nextcloud 服务器协议：http/https；在线文档跳转协议必须一致 */
  @Prop expectedScheme: string = '';
  /** 内容旋转角度：0 / 90 / 180 / 270 */
  @Prop rotation: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageProp('windowHeight') windowHeight: number = 800;
  onServerFailed: () => void = () => {};
  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  onContentFailed: (failed: boolean) => void = () => {};
  /** 错误区点击：显示顶栏 */
  onRevealChrome: () => void = () => {};
  @State areaWidth: number = 0;
  @State areaHeight: number = 0;
  @State textContent: string = '';
  @State textLoaded: boolean = false;
  @State tokens: DocSyntaxToken[] = [];
  @State webLoading: boolean = true;
  @State webProgress: number = 0;
  @State @Watch('onWebFailedChanged') webFailed: boolean = false;  private webController: webview.WebviewController = new webview.WebviewController();
  private webPollTimer: number = -1;
  private webTimeoutTimer: number = -1;
  private webReadyTimer: number = -1;
  /** 整页加载看门狗：超过阈值仍未就绪则回退 */
  private webWatchdogTimer: number = -1;
  private webPageLoaded: boolean = false;
  private pageSeq: number = 0;
  private serverFailedFired: boolean = false;
  private generation: number = 0;
  /** 是否已尝试过备用查看器 URL */
  private triedFallback: boolean = false;
  /** 当前应展示的目标 URL（用于忽略 about:blank 等中间导航） */
  private currentTargetUrl: string = '';
  /** 本次加载开始时间（诊断用时） */
  private loadStartedAt: number = 0;

  aboutToAppear(): void {
    if (this.item.serverUrl.length > 0) {
      this.resetWebState();
    } else {
      this.loadText();
    }
  }

  aboutToDisappear(): void {
    this.stopWebTimers();
    const token: string = this.item.proxyToken !== undefined ? this.item.proxyToken : '';
    if (token.length > 0) {
      MediaStreamServer.shared().release(token);
    }
  }

  /* ---------------- 文本 ---------------- */

  /** 读取文本内容 */
  private loadText(): void {
    this.generation = this.generation + 1;
    this.textLoaded = false;
    this.tokens = [];
    try {
      const bytes: Uint8Array = this.readFileBytes(this.item.localPath, 2 * 1024 * 1024);
      let content: string = this.decodeText(bytes);
      this.textContent = content.length > 200000
        ? content.substring(0, 200000) + Strings.text($r('app.string.preview_doc_truncated').id)
        : content;
      if (this.item.kind === FileKind.Code && this.textContent.length <= 20000) {
        this.tokens = this.highlight(this.textContent, this.fileExtension());
      } else {
        this.tokens = [];
      }
    } catch (error) {
      this.textContent = Strings.text($r('app.string.preview_doc_read_failed').id);
      this.tokens = [];
    } finally {
      this.textLoaded = true;
    }
  }

  /** 读取文件字节 */
  private readFileBytes(path: string, maxBytes: number): Uint8Array {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const length: number = Math.min(size, maxBytes);
      const buffer = new ArrayBuffer(length);
      if (length > 0) {
        fileIo.readSync(file.fd, buffer, { offset: 0, length: length });
      }
      return new Uint8Array(buffer);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 字节解码：BOM → UTF-8 → GB18030 */
  private decodeText(bytes: Uint8Array): string {
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      return util.TextDecoder.create('utf-8').decodeToString(bytes.subarray(3));
    }
    if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
      return util.TextDecoder.create('utf-16le').decodeToString(bytes.subarray(2));
    }
    if (bytes.length >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
      return util.TextDecoder.create('utf-16be').decodeToString(bytes.subarray(2));
    }
    try {
      return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes);
    } catch (error) {
      return util.TextDecoder.create('gb18030').decodeToString(bytes);
    }
  }

  /** 扩展名 */
  private fileExtension(): string {
    const dot: number = this.item.file.name.lastIndexOf('.');
    return dot >= 0 ? this.item.file.name.substring(dot + 1).toLowerCase() : '';
  }

  /** 文档内容顶部留白（状态栏 + 顶栏） */
  private documentContentTop(): number {
    return this.topInset + PREVIEW_DOCUMENT_TOP_OFFSET;
  }

  /** 文档内容底部留白（系统安全区 + 悬浮胶囊） */
  private documentContentBottom(): number {
    const safeBottom: number = Math.max(0, this.bottomInset);
    return safeBottom + PREVIEW_DOCUMENT_BOTTOM_OFFSET;
  }

  /** 是否为 90°/270° 旋转 */
  private isQuarterTurn(): boolean {
    return this.rotation === 90 || this.rotation === 270;
  }

  /** 旋转舞台宽度（90/270 交换实测宽高） */
  private stageWidth(): number {
    const width: number = this.areaWidth > 0 ? this.areaWidth : this.windowWidth;
    const height: number = this.areaHeight > 0 ? this.areaHeight : this.windowHeight;
    return this.isQuarterTurn() ? height : width;
  }

  /** 旋转舞台高度（90/270 交换实测宽高） */
  private stageHeight(): number {
    const width: number = this.areaWidth > 0 ? this.areaWidth : this.windowWidth;
    const height: number = this.areaHeight > 0 ? this.areaHeight : this.windowHeight;
    return this.isQuarterTurn() ? width : height;
  }

  /** 文档内容内边距：旋转后改用四边对称安全值 */
  private documentPadding(text: boolean): Padding {
    if (!this.isQuarterTurn()) {
      return {
        left: text ? this.leftInset + 16 : this.leftInset,
        right: text ? this.rightInset + 16 : this.rightInset,
        top: this.documentContentTop(),
        bottom: this.documentContentBottom()
      };
    }
    const safe: number = Math.max(this.leftInset, this.rightInset,
      this.topInset, this.bottomInset) + 16;
    return { left: safe, right: safe, top: safe, bottom: safe };
  }

  /** 轻量语法高亮（主题色） */
  private highlight(content: string, ext: string): DocSyntaxToken[] {
    const keywordSet: string[] = this.keywordsOf(ext);
    if (keywordSet.length === 0) {
      return [];
    }
    const hashComment: boolean = ext === 'py' || ext === 'sh' || ext === 'yaml' ||
      ext === 'yml' || ext === 'conf' || ext === 'ini';
    const htmlTag: boolean = ext === 'html' || ext === 'htm' || ext === 'xml';
    const tokens: DocSyntaxToken[] = [];
    let plain: string = '';
    let index: number = 0;
    const flushPlain = (): void => {
      if (plain.length > 0) {
        tokens.push({ text: plain, color: AppTheme.textPrimary, bold: false });
        plain = '';
      }
    };
    while (index < content.length) {
      const ch: string = content.charAt(index);
      if (ch === '/' && content.charAt(index + 1) === '/') {
        flushPlain();
        let end: number = content.indexOf('\n', index);
        if (end < 0) {
          end = content.length;
        }
        tokens.push({ text: content.substring(index, end), color: AppTheme.textTertiary, bold: false });
        index = end;
        continue;
      }
      if (ch === '/' && content.charAt(index + 1) === '*') {
        flushPlain();
        let end: number = content.indexOf('*/', index + 2);
        end = end < 0 ? content.length : end + 2;
        tokens.push({ text: content.substring(index, end), color: AppTheme.textTertiary, bold: false });
        index = end;
        continue;
      }
      if (hashComment && ch === '#') {
        flushPlain();
        let end: number = content.indexOf('\n', index);
        if (end < 0) {
          end = content.length;
        }
        tokens.push({ text: content.substring(index, end), color: AppTheme.textTertiary, bold: false });
        index = end;
        continue;
      }
      if (htmlTag && ch === '<') {
        flushPlain();
        let end: number = content.indexOf('>', index);
        end = end < 0 ? content.length : end + 1;
        tokens.push({ text: content.substring(index, end), color: AppTheme.danger, bold: false });
        index = end;
        continue;
      }
      if (ch === '"' || ch === '\'' || ch === '`') {
        flushPlain();
        let cursor: number = index + 1;
        while (cursor < content.length) {
          if (content.charAt(cursor) === '\\') {
            cursor = cursor + 2;
            continue;
          }
          if (content.charAt(cursor) === ch) {
            cursor++;
            break;
          }
          cursor++;
        }
        tokens.push({ text: content.substring(index, cursor), color: AppTheme.success, bold: false });
        index = cursor;
        continue;
      }
      if (ch >= '0' && ch <= '9') {
        flushPlain();
        let cursor: number = index + 1;
        while (cursor < content.length && /[0-9a-fA-FxX.]/.test(content.charAt(cursor))) {
          cursor++;
        }
        tokens.push({ text: content.substring(index, cursor), color: AppTheme.warning, bold: false });
        index = cursor;
        continue;
      }
      if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_' || ch === '$') {
        let cursor: number = index + 1;
        while (cursor < content.length) {
          const next: string = content.charAt(cursor);
          if ((next >= 'a' && next <= 'z') || (next >= 'A' && next <= 'Z') ||
            (next >= '0' && next <= '9') || next === '_' || next === '$') {
            cursor++;
          } else {
            break;
          }
        }
        const word: string = content.substring(index, cursor);
        if (this.inList(keywordSet, word)) {
          flushPlain();
          tokens.push({ text: word, color: AppTheme.accent, bold: true });
        } else {
          plain = plain + word;
        }
        index = cursor;
        continue;
      }
      plain = plain + ch;
      index++;
    }
    flushPlain();
    return tokens;
  }

  /** 关键字集合 */
  private keywordsOf(ext: string): string[] {
    if (ext === 'js' || ext === 'ts' || ext === 'json' || ext === 'kt' || ext === 'java') {
      return ['function', 'const', 'let', 'var', 'return', 'if', 'else', 'for', 'while',
        'class', 'interface', 'import', 'export', 'new', 'this', 'true', 'false', 'null',
        'undefined', 'async', 'await', 'try', 'catch', 'throw', 'public', 'private', 'static',
        'extends', 'implements', 'package', 'void', 'int', 'string', 'boolean'];
    }
    if (ext === 'py') {
      return ['def', 'class', 'import', 'from', 'return', 'if', 'elif', 'else', 'for', 'while',
        'try', 'except', 'finally', 'with', 'as', 'lambda', 'True', 'False', 'None', 'and',
        'or', 'not', 'in', 'is'];
    }
    if (ext === 'c' || ext === 'cpp' || ext === 'h') {
      return ['int', 'char', 'float', 'double', 'void', 'return', 'if', 'else', 'for', 'while',
        'class', 'struct', 'include', 'define', 'const', 'static', 'public', 'private', 'namespace'];
    }
    if (ext === 'html' || ext === 'htm' || ext === 'xml' || ext === 'css' ||
      ext === 'sh' || ext === 'yaml' || ext === 'yml' || ext === 'conf' || ext === 'ini') {
      return ['#'];
    }
    return [];
  }

  /** 是否包含 */
  private inList(list: string[], value: string): boolean {
    for (let index = 0; index < list.length; index++) {
      if (list[index] === value) {
        return true;
      }
    }
    return false;
  }

  /* ---------------- 在线文档 ---------------- */

  /** 重置 Web 状态 */
  private resetWebState(): void {
    this.stopWebTimers();
    this.webLoading = true;
    this.webProgress = 0;
    this.webFailed = false;
    this.webPageLoaded = false;
    this.pageSeq = 0;
    this.serverFailedFired = false;
    this.triedFallback = false;
    this.currentTargetUrl = this.item.serverUrl;
    this.loadStartedAt = Date.now();
  }

  /** 初始加载地址：需附带认证头时先用空白页，再由控制器带头上送 */
  private webSrcForLoad(): string {
    return this.needsAuthLoad() ? 'about:blank' : this.item.serverUrl;
  }

  /** 是否需要为本页附加 Authorization 认证头 */
  private needsAuthLoad(): boolean {
    return this.item.authHeader !== undefined && this.item.authHeader.length > 0;
  }

  /** 加载指定 URL（需要时带 Basic 认证头）；失败走备用回退 */
  private loadUrlReady(url: string): void {
    this.loadStartedAt = Date.now();
    PdfPreviewDiagnostics.log('load', `url=${url} auth=${this.needsAuthLoad() ? 'yes' : 'no'}`);
    try {
      if (this.needsAuthLoad()) {
        const auth: string = this.item.authHeader !== undefined ? this.item.authHeader : '';
        const headers: Array<webview.WebHeader> = [{ headerKey: 'Authorization', headerValue: auth }];
        this.webController.loadUrl(url, headers);
      } else {
        this.webController.loadUrl(url);
      }
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'loadUrl failed';
      PdfPreviewDiagnostics.error('load', `error=${message}`);
      this.tryFallbackOrFail('load-exception');
    }
  }

  /** 是否为空白/中间导航 URL（about:blank 等），需忽略其事件 */
  private isBlankUrl(url: string): boolean {
    const lower: string = url.trim().toLowerCase();
    return lower.length === 0 || lower === 'about:blank' || lower.indexOf('about:blank') === 0;
  }

  /** 主 URL 失败时先尝试备用查看器 URL，仍失败才判定失败 */
  private tryFallbackOrFail(reason: string = 'fail'): void {
    if (this.serverFailedFired) {
      return;
    }
    const fb: string = this.item.fallbackUrl !== undefined ? this.item.fallbackUrl : '';
    PdfPreviewDiagnostics.warn('fallback',
      `reason=${reason} from=${this.currentTargetUrl} to=${fb.length > 0 ? fb : 'none'}`);
    if (!this.triedFallback && fb.length > 0) {
      this.triedFallback = true;
      this.stopWebTimers();
      this.serverFailedFired = false;
      this.webFailed = false;
      this.webLoading = true;
      this.webProgress = 0;
      this.webPageLoaded = false;
      this.currentTargetUrl = fb;
      this.startLoadWatchdog();
      this.loadUrlReady(fb);
      return;
    }
    this.fireServerFailed();
  }

  /** 停止 Web 定时器 */
  private stopWebTimers(): void {
    if (this.webPollTimer >= 0) {
      clearTimeout(this.webPollTimer);
      this.webPollTimer = -1;
    }
    if (this.webTimeoutTimer >= 0) {
      clearTimeout(this.webTimeoutTimer);
      this.webTimeoutTimer = -1;
    }
    if (this.webReadyTimer >= 0) {
      clearTimeout(this.webReadyTimer);
      this.webReadyTimer = -1;
    }
    if (this.webWatchdogTimer >= 0) {
      clearTimeout(this.webWatchdogTimer);
      this.webWatchdogTimer = -1;
    }
  }

  /** 启动整页加载看门狗：到点仍未就绪则判定失败并回退 */
  private startLoadWatchdog(): void {
    if (this.serverFailedFired || this.webWatchdogTimer >= 0) {
      return;
    }
    this.webWatchdogTimer = setTimeout(() => {
      this.webWatchdogTimer = -1;
      if (this.serverFailedFired || !this.webLoading) {
        return;
      }
      this.tryFallbackOrFail('timeout');
    }, 25000);
  }

  /** 服务端文档失败 */
  private fireServerFailed(): void {
    if (this.serverFailedFired) {
      return;
    }
    this.serverFailedFired = true;
    this.webPageLoaded = false;
    this.webFailed = true;
    this.webLoading = false;
    this.stopWebTimers();
    PdfPreviewDiagnostics.error('fail',
      `url=${this.currentTargetUrl} elapsed=${Date.now() - this.loadStartedAt}ms`);
    this.onServerFailed();
  }

  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  private onWebFailedChanged(): void {
    this.onContentFailed(this.webFailed);
  }

  /** 提取 URL 协议；相对路径返回空串 */
  private schemeOf(url: string): string {
    const lower: string = url.toLowerCase();
    if (lower.startsWith('https://')) {
      return 'https';
    }
    if (lower.startsWith('http://')) {
      return 'http';
    }
    return '';
  }

  /** 在线文档跳转后协议是否与 Nextcloud 不一致（回环 127.0.0.1/localhost 放行） */
  private isSchemeMismatch(url: string): boolean {
    if (this.isLoopbackUrl(url)) {
      return false;
    }
    if (this.expectedScheme.length === 0) {
      return false;
    }
    const scheme: string = this.schemeOf(url);
    if (scheme.length === 0) {
      return false;
    }
    return scheme !== this.expectedScheme;
  }

  /** 本机回环地址（WebDAV 回环代理 PDF 流） */
  private isLoopbackUrl(url: string): boolean {
    const lower: string = url.toLowerCase();
    return lower.startsWith('http://127.0.0.1') || lower.startsWith('http://localhost');
  }

  /**
   * 页面加载完成后短暂稳定再标记就绪。
   * 采用 WebView 生命周期事件判定，不注入脚本读取 DOM。
   */
  private scheduleMarkReady(): void {
    if (this.serverFailedFired || !this.webLoading) {
      return;
    }
    if (this.webReadyTimer >= 0) {
      clearTimeout(this.webReadyTimer);
      this.webReadyTimer = -1;
    }
    this.webReadyTimer = setTimeout(() => {
      this.webReadyTimer = -1;
      if (!this.serverFailedFired) {
        this.markWebReady();
      }
    }, 400);
  }

  /** 标记文档就绪 */
  private markWebReady(): void {
    if (!this.webLoading) {
      return;
    }
    this.webPageLoaded = true;
    this.webLoading = false;
    this.webProgress = 100;
    this.stopWebTimers();
    PdfPreviewDiagnostics.log('ready',
      `url=${this.currentTargetUrl} elapsed=${Date.now() - this.loadStartedAt}ms`);
    if (this.item.kind === FileKind.Pdf) {
      this.probeWebContent();
    }
  }

  /** 诊断专用：读取页面 title/正文长度/是否含嵌入对象（不参与就绪/失败判定） */
  private probeWebContent(): void {
    const script: string = `(function(){try{var b=document.body;` +
      `var t=document.title||'';` +
      `var len=(b&&b.innerText)?b.innerText.length:0;` +
      `var emb=document.querySelector('embed,iframe,object,canvas')?'1':'0';` +
      `return JSON.stringify({title:t,len:len,embed:emb});}catch(e){return '';}})()`;
    this.webController.runJavaScript(script).then((result: string) => {
      if (result.length > 0) {
        PdfPreviewDiagnostics.log('content', result);
      }
    }).catch(() => {
    });
  }

  /** 在线文档加载遮罩 */
  @Builder
  WebLoading() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(34)
        .height(34)
        .color(AppTheme.accent)
      Text(Strings.text($r('app.string.preview_doc_loading').id, [this.webProgress]) + '%')
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.textSecondary)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(AppTheme.previewBackground)
  }

  /** 在线文档失败态 */
  @Builder
  WebError() {
    Column({ space: 12 }) {
      Image($r('app.media.ic_ft_application'))
        .width(36)
        .height(36)
        .fillColor(AppTheme.textTertiary)
      Text($r('app.string.preview_doc_failed'))
        .fontSize(AppType.bodySm)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)
      Button($r('app.string.common_retry'))
        .height(34)
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.accent)
        .backgroundColor(AppTheme.accentSoft)
        .borderRadius(17)
        .padding({ left: 18, right: 18 })
        .onClick(() => {
          this.webFailed = false;
          this.webLoading = true;
          this.webProgress = 0;
          this.webPageLoaded = false;
          this.serverFailedFired = false;
          this.triedFallback = false;
          this.currentTargetUrl = this.item.serverUrl;
          this.startLoadWatchdog();
          this.loadUrlReady(this.item.serverUrl);
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(AppTheme.previewBackground)
    .onClick(() => this.onRevealChrome())
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Top }) {
        if (this.item.serverUrl.length > 0) {
        Column() {
          Web({ src: this.webSrcForLoad(), controller: this.webController })
            .width('100%')
            .layoutWeight(1)
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .mixedMode(MixedMode.All)
            .zoomAccess(true)
            .initialScale(this.item.kind === FileKind.Pdf ? 50 : 100)
            .onControllerAttached(() => {
              PdfPreviewDiagnostics.log('attach', `auth=${this.needsAuthLoad() ? 'yes' : 'no'}`);
              if (this.needsAuthLoad()) {
                this.loadUrlReady(this.item.serverUrl);
              }
            })
            .onPageBegin((event: OnPageBeginEvent) => {
              if (this.isBlankUrl(event.url)) {
                return;
              }
              PdfPreviewDiagnostics.log('begin', `url=${event.url} expected=${this.expectedScheme}`);
              this.pageSeq = this.pageSeq + 1;
              this.webPageLoaded = false;
              this.webLoading = true;
              this.webProgress = 0;
              this.startLoadWatchdog();
              let reason: string = '';
              if (this.isSchemeMismatch(event.url)) {
                reason = 'scheme-mismatch';
              } else if (event.url.indexOf('/login') >= 0) {
                reason = 'login-redirect';
              }
              if (reason.length > 0) {
                this.tryFallbackOrFail(reason);
              }
            })
            .onProgressChange((event: OnProgressChangeEvent) => {
              let currentUrl: string = '';
              try {
                currentUrl = this.webController.getUrl();
              } catch (error) {
                currentUrl = '';
              }
              if (this.isBlankUrl(currentUrl)) {
                return;
              }
              this.webProgress = event.newProgress;
              if (event.newProgress >= 100) {
                this.webPageLoaded = true;
                PdfPreviewDiagnostics.log('progress', `100 url=${currentUrl}`);
                this.scheduleMarkReady();
              }
            })
            .onPageEnd(() => {
              if (this.serverFailedFired) {
                return;
              }
              let currentUrl: string = '';
              try {
                currentUrl = this.webController.getUrl();
              } catch (error) {
                currentUrl = '';
              }
              if (this.isBlankUrl(currentUrl)) {
                return;
              }
              PdfPreviewDiagnostics.log('end',
                `url=${currentUrl} elapsed=${Date.now() - this.loadStartedAt}ms`);
              if (currentUrl !== this.currentTargetUrl && this.currentTargetUrl.length > 0) {
                PdfPreviewDiagnostics.log('redirect',
                  `from=${this.currentTargetUrl} to=${currentUrl}`);
              }
              if (currentUrl.indexOf('/login') >= 0 || this.isSchemeMismatch(currentUrl)) {
                this.tryFallbackOrFail('login-or-mismatch');
                return;
              }
              this.webPageLoaded = true;
              this.scheduleMarkReady();
            })
            .onErrorReceive((event: OnErrorReceiveEvent) => {
              const main: boolean = event.request.isMainFrame();
              PdfPreviewDiagnostics.warn('error',
                `code=${event.error.getErrorCode()} info=${event.error.getErrorInfo()} ` +
                `url=${event.request.getRequestUrl()} main=${main ? '1' : '0'}`);
              if (main) {
                this.tryFallbackOrFail('error');
              }
            })
            .onHttpErrorReceive((event: OnHttpErrorReceiveEvent) => {
              const main: boolean = event.request.isMainFrame();
              const status: number = event.response.getResponseCode();
              PdfPreviewDiagnostics.warn('http',
                `status=${status} url=${event.request.getRequestUrl()} main=${main ? '1' : '0'}`);
              if (main && status >= 400) {
                this.tryFallbackOrFail(`http-${status}`);
              }
            })
            .onConsole((event: OnConsoleEvent) => {
              const msg: string = event.message.getMessage();
              PdfPreviewDiagnostics.warn('console',
                `${msg} @${event.message.getSourceId()}:${event.message.getLineNumber()}`);
              return false;
            })
            .onSslErrorEventReceive((event: OnSslErrorEventReceiveEvent) => {
              event.handler.handleConfirm();
            })
        }
        .width('100%')
        .height('100%')
        .padding(this.documentPadding(false))
        if (this.webLoading) {
          this.WebLoading()
        }
        if (this.webFailed) {
          this.WebError()
        }
      } else if (!this.textLoaded) {
        LoadingProgress()
          .width(30)
          .height(30)
          .color(AppTheme.accent)
      } else {
        Scroll() {
          if (this.tokens.length > 0) {
            Text() {
              ForEach(this.tokens, (token: DocSyntaxToken) => {
                Span(token.text)
                  .fontColor(token.color)
                  .fontWeight(token.bold ? FontWeight.Medium : FontWeight.Normal)
              }, (token: DocSyntaxToken, index: number) => `${index}`)
            }
            .fontSize(AppType.sub)
            .lineHeight(20)
            .fontFamily('monospace')
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .padding(this.documentPadding(true))
          } else {
            Text(this.textContent)
              .fontSize(AppType.sub)
              .lineHeight(20)
              .fontFamily(this.item.kind === FileKind.Code ? 'monospace' : 'HarmonyOS Sans')
              .fontColor(AppTheme.textPrimary)
              .width('100%')
              .copyOption(CopyOptions.LocalDevice)
              .padding(this.documentPadding(true))
          }
        }
        .width('100%')
        .height('100%')
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
      }
      }
      .width(this.stageWidth())
      .height(this.stageHeight())
      .rotate({ angle: this.rotation, centerX: '50%', centerY: '50%' })
    }
    .width('100%')
    .height('100%')
    .onAreaChange((oldArea: Area, newArea: Area) => {
      this.areaWidth = Number(newArea.width);
      this.areaHeight = Number(newArea.height);
    })
    .backgroundColor(AppTheme.previewBackground)
  }
}
