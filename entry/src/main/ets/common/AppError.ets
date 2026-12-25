/**
 * 用户可读错误模型。
 * 服务层抛出 AppError 时 message 已是本地化文案，detail 仅用于日志，
 * 从而避免 HTTP 状态码、ETag、英文 errno 等细节进入用户界面。
 * code 用于业务分支判断，禁止再依赖文案内容。
 */

import { Strings } from './Strings';

/** 错误分类 */
export enum UiErrorKind {
  Network = 0,
  Timeout = 1,
  Unauthorized = 2,
  Forbidden = 3,
  NotFound = 4,
  Conflict = 5,
  Server = 6,
  RateLimit = 7,
  Permission = 8,
  Cancelled = 9,
  Unknown = 10,
  Maintenance = 11
}

/** 业务错误码（仅用于代码分支，不直接展示） */
export enum AppErrorCode {
  None = 0,
  /** 服务器未返回断点数据 */
  NoResumeData = 1,
  /** 读取动态失败 */
  ActivityLoadFailed = 2,
  /** 路径检查失败 */
  PathCheckFailed = 3
}

/** 带分类的应用错误 */
export class AppError extends Error {
  readonly kind: UiErrorKind;
  readonly code: AppErrorCode;
  readonly messageResId: number;
  readonly httpStatus: number;
  readonly detail: string;

  constructor(kind: UiErrorKind, message: string, messageResId: number = 0,
    httpStatus: number = 0, detail: string = '', code: AppErrorCode = AppErrorCode.None) {
    super(message);
    this.name = 'AppError';
    this.kind = kind;
    this.code = code;
    this.messageResId = messageResId;
    this.httpStatus = httpStatus;
    this.detail = detail;
  }

  /** 用资源 id 构造（无参数占位符） */
  static fromResource(kind: UiErrorKind, resId: number,
    httpStatus: number = 0, detail: string = '', code: AppErrorCode = AppErrorCode.None): AppError {
    return new AppError(kind, Strings.text(resId), resId, httpStatus, detail, code);
  }

  /** 用资源 id 与占位参数构造 */
  static fromTemplate(kind: UiErrorKind, resId: number, args: Array<string | number>,
    httpStatus: number = 0, detail: string = '', code: AppErrorCode = AppErrorCode.None): AppError {
    return new AppError(kind, Strings.text(resId, args), resId, httpStatus, detail, code);
  }

  /** 按 HTTP 状态码归类 */
  static kindOfStatus(status: number): UiErrorKind {
    if (status === 401) {
      return UiErrorKind.Unauthorized;
    }
    if (status === 403) {
      return UiErrorKind.Forbidden;
    }
    if (status === 404) {
      return UiErrorKind.NotFound;
    }
    if (status === 409 || status === 412) {
      return UiErrorKind.Conflict;
    }
    if (status === 429) {
      return UiErrorKind.RateLimit;
    }
    if (status >= 500) {
      return UiErrorKind.Server;
    }
    return UiErrorKind.Unknown;
  }
}
