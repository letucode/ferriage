/**
 * HTTP 请求服务。
 * 基于 RemoteCommunicationKit（rcp）实现任意 HTTP 方法（含 WebDAV 的 PROPFIND/PROPPATCH/MOVE 等），
 * 统一处理 Basic 认证、DAV/OCS/JSON 请求头与二进制下载。
 */

import { rcp } from '@kit.RemoteCommunicationKit';
import { util } from '@kit.ArkTS';
import { CloudAccount } from '../model/Models';
import { appLanguageTag, appUserAgent } from '../common/AppInfo';
import { DownloadControl } from './DownloadControl';
import { UploadControl, UploadCanceledError } from './UploadControl';
import { AppError, UiErrorKind } from '../common/AppError';
import { ErrorMapper } from '../common/ErrorMapper';

/** 文本响应结果：状态码与响应体文本 */
export interface HttpTextResult {
  code: number;
  text: string;
}

/** 二进制响应结果：状态码、内容类型与响应体 */
export interface HttpBinaryResult {
  code: number;
  contentType: string;
  body?: ArrayBuffer;
  contentRange?: string;
  /** 实际协商的 HTTP 版本：1.0/1.1/2/3/unknown */
  httpVersion?: string;
}

/** 文本响应结果（含响应头，供 WebDAV 分页使用） */
export interface HttpTextHeaderResult {
  code: number;
  text: string;
  headers: Record<string, string>;
}

/** 可取消的二进制请求句柄 */
export class CancelableBinary {
  private session: rcp.Session;
  private request: rcp.Request;
  result: Promise<HttpBinaryResult>;

  constructor(session: rcp.Session, request: rcp.Request, result: Promise<HttpBinaryResult>) {
    this.session = session;
    this.request = request;
    this.result = result;
  }

  /** 取消请求并释放会话 */
  cancel(): void {
    try {
      this.session.cancel(this.request);
    } catch (error) {
      // 请求已完成时忽略
    }
    try {
      this.session.close();
    } catch (error) {
      // 会话已关闭时忽略
    }
  }
}

/** HTTP 请求服务 */
export class HttpService {
  /** 生成 Basic 认证头内容 */
  static basicAuth(user: string, password: string): string {
    const helper = new util.Base64Helper();
    const encoder = new util.TextEncoder();
    const bytes = encoder.encodeInto(`${user}:${password}`);
    return `Basic ${helper.encodeToStringSync(bytes)}`;
  }

  /** 使用账号信息生成认证头 */
  static authHeader(account: CloudAccount): string {
    return HttpService.basicAuth(account.loginName, account.appPassword);
  }

  /** WebDAV 请求头（含 Depth，用于 PROPFIND） */
  static davHeaders(account: CloudAccount, depth: string): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['authorization'] = HttpService.authHeader(account);
    headers['depth'] = depth;
    headers['content-type'] = 'application/xml; charset=utf-8';
    headers['accept'] = 'text/xml, application/xml';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /** WebDAV 请求头（不带 Depth，用于 REPORT/PROPPATCH） */
  static davHeadersWithoutDepth(account: CloudAccount): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['authorization'] = HttpService.authHeader(account);
    headers['content-type'] = 'application/xml; charset=utf-8';
    headers['accept'] = 'text/xml, application/xml';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /** MOVE 请求头，携带目标地址并允许覆盖 */
  static moveHeaders(account: CloudAccount, destination: string): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['authorization'] = HttpService.authHeader(account);
    headers['destination'] = destination;
    headers['overwrite'] = 'T';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /**
   * Nextcloud OCS 接口请求头。
   * OCS 以 `OCS-APIRequest: true` + `Accept: application/json` 作为现代约定；
   * 各调用仍保留 `?format=json` 以兼容旧式客户端，属可逐步过渡项。
   */
  static ocsHeaders(account: CloudAccount): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['authorization'] = HttpService.authHeader(account);
    headers['ocs-apirequest'] = 'true';
    headers['accept'] = 'application/json';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /** 匿名 JSON 请求头（登录流程使用） */
  static jsonHeaders(): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['accept'] = 'application/json';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /** 表单请求头（登录轮询使用） */
  static formHeaders(): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['content-type'] = 'application/x-www-form-urlencoded';
    headers['accept'] = 'application/json';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /** 二进制下载请求头 */
  static binaryHeaders(account: CloudAccount): rcp.RequestHeaders {
    const headers: rcp.RequestHeaders = {};
    headers['authorization'] = HttpService.authHeader(account);
    headers['accept'] = '*/*';
    headers['accept-encoding'] = 'identity';
    headers['user-agent'] = appUserAgent();
    headers['accept-language'] = appLanguageTag();
    return headers;
  }

  /** 发送文本请求并返回状态码与响应文本（异常转为可读错误上抛） */
  static async sendText(url: string, method: string, headers: rcp.RequestHeaders,
    body?: string): Promise<HttpTextResult> {
    try {
      const session = rcp.createSession();
      try {
        const request: rcp.Request = body === undefined
          ? new rcp.Request(url, method, headers)
          : new rcp.Request(url, method, headers, body);
        request.configuration = HttpService.timeoutConfig(10000, 60000);
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        const text: string | null = response.toString();
        return { code: response.statusCode, text: text === null ? '' : text };
      } finally {
        session.close();
      }
    } catch (error) {
      throw HttpService.networkError(error);
    }
  }

  /** 发送带超时的文本请求（用于轻量可达性探测） */
  static async sendTextWithTimeout(url: string, method: string, headers: rcp.RequestHeaders,
    timeoutMs: number): Promise<HttpTextResult> {
    try {
      const session = rcp.createSession();
      try {
        const request = new rcp.Request(url, method, headers);
        const config: rcp.Configuration = {
          transfer: {
            timeout: {
              connectMs: timeoutMs,
              transferMs: timeoutMs
            }
          }
        };
        request.configuration = config;
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        const text: string | null = response.toString();
        return { code: response.statusCode, text: text === null ? '' : text };
      } finally {
        session.close();
      }
    } catch (error) {
      throw HttpService.networkError(error);
    }
  }

  /** 发送文本请求并返回状态码、文本与分页响应头 */
  static async sendTextWithHeaders(url: string, method: string, headers: rcp.RequestHeaders,
    body?: string): Promise<HttpTextHeaderResult> {
    try {
      const session = rcp.createSession();
      try {
        const request: rcp.Request = body === undefined
          ? new rcp.Request(url, method, headers)
          : new rcp.Request(url, method, headers, body);
        request.configuration = HttpService.timeoutConfig(10000, 60000);
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        const text: string | null = response.toString();
        const resultHeaders: Record<string, string> = {};
        const paginate: string | string[] | undefined = response.headers['x-nc-paginate'];
        const token: string | string[] | undefined = response.headers['x-nc-paginate-token'];
        if (typeof paginate === 'string') {
          resultHeaders['x-nc-paginate'] = paginate;
        }
        if (typeof token === 'string') {
          resultHeaders['x-nc-paginate-token'] = token;
        }
        const activityFirst: string | string[] | undefined = response.headers['x-activity-first-known'];
        const activityLast: string | string[] | undefined = response.headers['x-activity-last-given'];
        if (typeof activityFirst === 'string') {
          resultHeaders['x-activity-first-known'] = activityFirst;
        }
        if (typeof activityLast === 'string') {
          resultHeaders['x-activity-last-given'] = activityLast;
        }
        return {
          code: response.statusCode,
          text: text === null ? '' : text,
          headers: resultHeaders
        };
      } finally {
        session.close();
      }
    } catch (error) {
      throw HttpService.networkError(error);
    }
  }

  /** 在已有会话上发送二进制内容（PUT/POST），返回状态码 */
  static async sendBytesOnSession(session: rcp.Session, url: string, method: string,
    headers: rcp.RequestHeaders, body: ArrayBuffer): Promise<number> {
    const request = new rcp.Request(url, method, headers, body);
    request.configuration = HttpService.timeoutConfig(15000, 120000);
    const response = await session.fetch(request);
    if (HttpService.isMaintenance(response)) {
      throw HttpService.maintenanceError();
    }
    return response.statusCode;
  }

  /** 发送二进制内容（PUT/POST），返回状态码 */
  static async sendBytes(url: string, method: string, headers: rcp.RequestHeaders,
    body: ArrayBuffer): Promise<number> {
    try {
      const session = rcp.createSession();
      try {
        const request = new rcp.Request(url, method, headers, body);
        request.configuration = HttpService.timeoutConfig(15000, 120000);
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        return response.statusCode;
      } finally {
        session.close();
      }
    } catch (error) {
      throw HttpService.networkError(error);
    }
  }

  /**
   * 在已有会话上发送可取消的二进制内容（PUT/POST），返回状态码。
   * 会话由调用方持有与关闭，本方法只绑定/解绑取消控制。
   */
  static async sendBytesOnSessionWithControl(session: rcp.Session, url: string, method: string,
    headers: rcp.RequestHeaders, body: ArrayBuffer, control: UploadControl, token: number,
    connectMs: number = 15000, transferMs: number = 120000): Promise<number> {
    if (control.isCanceled()) {
      throw new UploadCanceledError();
    }
    const request = new rcp.Request(url, method, headers, body);
    request.configuration = HttpService.timeoutConfig(connectMs, transferMs);
    control.attach(token, session, request);
    try {
      const response = await session.fetch(request);
      if (HttpService.isMaintenance(response)) {
        throw HttpService.maintenanceError();
      }
      return response.statusCode;
    } catch (error) {
      if (control.isCanceled()) {
        throw new UploadCanceledError();
      }
      throw HttpService.networkError(error);
    } finally {
      control.detach(token);
    }
  }

  /**
   * 发送可取消的二进制内容（PUT/POST），返回状态码。
   * control 被取消时会关闭会话，在途请求抛出 UploadCanceledError。
   */
  static async sendBytesWithControl(url: string, method: string, headers: rcp.RequestHeaders,
    body: ArrayBuffer, control: UploadControl, token: number,
    connectMs: number = 15000, transferMs: number = 120000): Promise<number> {
    if (control.isCanceled()) {
      throw new UploadCanceledError();
    }
    const session = rcp.createSession();
    const request = new rcp.Request(url, method, headers, body);
    request.configuration = HttpService.timeoutConfig(connectMs, transferMs);
    control.attach(token, session, request);
    try {
      const response = await session.fetch(request);
      if (HttpService.isMaintenance(response)) {
        throw HttpService.maintenanceError();
      }
      return response.statusCode;
    } catch (error) {
      if (control.isCanceled()) {
        throw new UploadCanceledError();
      }
      throw HttpService.networkError(error);
    } finally {
      control.detach(token);
      try {
        session.close();
      } catch (closeError) {
        // 会话已关闭时忽略
      }
    }
  }
  /** 判断响应是否为 Nextcloud 维护模式（503 + x-nextcloud-maintenance-mode: 1） */
  private static isMaintenance(response: rcp.Response): boolean {
    if (response.statusCode !== 503) {
      return false;
    }
    const raw: string | string[] | undefined = response.headers['x-nextcloud-maintenance-mode'];
    if (typeof raw === 'string') {
      return raw === '1' || raw.toLowerCase() === 'true';
    }
    if (Array.isArray(raw)) {
      return raw.length > 0 && (raw[0] === '1' || raw[0].toLowerCase() === 'true');
    }
    return false;
  }

  /** 维护模式错误（沿用 AppError 以保留本地化文案） */
  private static maintenanceError(): AppError {
    return AppError.fromResource(UiErrorKind.Maintenance, $r('app.string.error_maintenance').id,
      503, 'server in maintenance mode');
  }

  /** 把传输层异常转换为用户可读的网络错误；原始信息只写入日志 */
  private static networkError(error: Object): AppError {
    if (error instanceof AppError) {
      return error;
    }
    const raw: string = ErrorMapper.rawText(error);
    const timedOut: boolean = raw.toLowerCase().indexOf('timeout') >= 0;
    if (timedOut) {
      return AppError.fromResource(UiErrorKind.Timeout, $r('app.string.error_timeout').id, 0, raw);
    }
    return AppError.fromResource(UiErrorKind.Network, $r('app.string.error_network').id, 0, raw);
  }

  /** 组装连接/传输超时配置，避免请求无限挂起 */
  private static timeoutConfig(connectMs: number, transferMs: number): rcp.Configuration {
    return {
      transfer: {
        timeout: {
          connectMs: connectMs,
          transferMs: transferMs
        }
      }
    };
  }

  /** 下载二进制内容，非 2xx 时返回 undefined */
  static async getBytes(url: string, account: CloudAccount): Promise<ArrayBuffer | undefined> {
    try {
      const session = rcp.createSession();
      try {
        const request = new rcp.Request(url, 'GET', HttpService.binaryHeaders(account));
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        if (response.statusCode >= 200 && response.statusCode < 300) {
          return response.body;
        }
        return undefined;
      } finally {
        session.close();
      }
    } catch (error) {
      throw HttpService.networkError(error);
    }
  }

  /** 下载二进制内容并返回状态码、Content-Type 与响应体（用于需要校验响应类型的场景） */
  static async getBinary(url: string, account: CloudAccount): Promise<HttpBinaryResult> {
    const session = rcp.createSession();
    try {
      const request = new rcp.Request(url, 'GET', HttpService.binaryHeaders(account));
      request.configuration = HttpService.timeoutConfig(10000, 60000);
      const response = await session.fetch(request);
      if (HttpService.isMaintenance(response)) {
        throw HttpService.maintenanceError();
      }
      const rawType: string | string[] | undefined = response.headers['content-type'];
      const contentType: string = typeof rawType === 'string' ? rawType : '';
      return { code: response.statusCode, contentType: contentType, body: response.body };
    } catch (error) {
      throw HttpService.networkError(error);
    } finally {
      session.close();
    }
  }

  /** 启动可取消的二进制下载 */
  static startBinary(url: string, account: CloudAccount): CancelableBinary {
    const session = rcp.createSession();
    const request = new rcp.Request(url, 'GET', HttpService.binaryHeaders(account));
    request.configuration = HttpService.timeoutConfig(10000, 30000);
    const result: Promise<HttpBinaryResult> = (async (): Promise<HttpBinaryResult> => {
      try {
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        const rawType: string | string[] | undefined = response.headers['content-type'];
        const contentType: string = typeof rawType === 'string' ? rawType : '';
        return { code: response.statusCode, contentType: contentType, body: response.body };
      } catch (error) {
        throw HttpService.networkError(error);
      } finally {
        try {
          session.close();
        } catch (closeError) {
          // 会话已关闭时忽略
        }
      }
    })();
    return new CancelableBinary(session, request, result);
  }

  /** 创建可复用的会话（供媒体 Range 连续读取） */
  static createSession(): rcp.Session {
    return rcp.createSession();
  }

  /** 关闭会话（忽略异常） */
  static closeSession(session: rcp.Session): void {
    try {
      session.close();
    } catch (error) {
      return;
    }
  }

  /** 在指定会话上按 Range 请求二进制内容 */
  static async fetchRangeOnSession(session: rcp.Session, url: string, account: CloudAccount,
    range: string, connectMs: number = 10000, transferMs: number = 60000,
    ifRange: string = ''): Promise<HttpBinaryResult> {
    const headers: rcp.RequestHeaders = HttpService.binaryHeaders(account);
    if (range.length > 0) {
      headers['range'] = range;
    }
    if (ifRange.length > 0 && !ifRange.startsWith('W/')) {
      headers['if-range'] = ifRange;
    }
    const request = new rcp.Request(url, 'GET', headers);
    request.configuration = HttpService.timeoutConfig(connectMs, transferMs);
    const response = await session.fetch(request);
    if (HttpService.isMaintenance(response)) {
      throw HttpService.maintenanceError();
    }
    const rawType: string | string[] | undefined = response.headers['content-type'];
    const contentType: string = typeof rawType === 'string' ? rawType : '';
    const rawRange: string | string[] | undefined = response.headers['content-range'];
    const contentRange: string = typeof rawRange === 'string' ? rawRange : '';
    return {
      code: response.statusCode,
      contentType: contentType,
      body: response.body,
      contentRange: contentRange,
      httpVersion: response.httpVersion !== undefined ? response.httpVersion : 'unknown'
    };
  }

  /** 按 Range 请求二进制内容，返回状态码、Content-Type、Content-Range 与响应体 */
  static async getBinaryRange(url: string, account: CloudAccount,
    range: string): Promise<HttpBinaryResult> {
    const session = rcp.createSession();
    try {
      return await HttpService.fetchRangeOnSession(session, url, account, range);
    } catch (error) {
      throw HttpService.networkError(error);
    } finally {
      session.close();
    }
  }

  /** 流式下载到指定目标（文件路径或写入器），支持进度、断点与取消，返回 HTTP 状态码 */
  static async downloadTo(url: string, account: CloudAccount, target: rcp.DownloadToFile,
    onProgress: (totalSize: number, transferredSize: number) => void,
    rangeStart: number = 0, ifRangeEtag: string = '',
    control: DownloadControl | null = null, identityEncoding: boolean = false,
    acceptMediaType: string = ''): Promise<number> {
    try {
      const session = rcp.createSession();
      try {
        const headers: rcp.RequestHeaders = HttpService.binaryHeaders(account);
        if (identityEncoding) {
          headers['accept-encoding'] = 'identity';
        }
        if (acceptMediaType.length > 0) {
          headers['accept'] = acceptMediaType;
        }
        if (rangeStart > 0) {
          headers['range'] = `bytes=${rangeStart}-`;
          if (ifRangeEtag.length > 0) {
            headers['if-range'] = ifRangeEtag;
          }
        }
        const request = new rcp.Request(url, 'GET', headers);
        request.destination = target;
        request.configuration = {
          transfer: {
            timeout: {
              connectMs: 10000,
              transferMs: 600000
            }
          },
          tracing: {
            httpEventsHandler: {
              onDownloadProgress: (totalSize: number, transferredSize: number) => {
                onProgress(totalSize, transferredSize);
              }
            }
          }
        };
        if (control !== null) {
          control.attach(session, request);
        }
        if (control !== null && control.isCanceled()) {
          throw AppError.fromResource(UiErrorKind.Cancelled, $r('app.string.error_cancelled').id);
        }
        const response = await session.fetch(request);
        if (HttpService.isMaintenance(response)) {
          throw HttpService.maintenanceError();
        }
        return response.statusCode;
      } finally {
        if (control !== null) {
          control.detach();
        }
        try {
          session.close();
        } catch (closeError) {
          // 会话已在取消时关闭
        }
      }
    } catch (error) {
      if (control !== null && control.isCanceled()) {
        throw AppError.fromResource(UiErrorKind.Cancelled, $r('app.string.error_cancelled').id);
      }
      throw HttpService.networkError(error);
    }
  }
}

