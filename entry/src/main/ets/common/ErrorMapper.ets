/**
 * 错误映射：把任意异常转换为用户可读文案。
 * 规则：AppError 直接使用其本地化 message；其余异常只输出兜底文案，
 * 原始信息仅写入日志，绝不进入用户界面。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppError, AppErrorCode, UiErrorKind } from './AppError';
import { Strings } from './Strings';

/** 日志域 */
const DOMAIN: number = 0x0000;
/** 日志标签 */
const TAG: string = 'ErrorMapper';

/** 错误映射 */
export class ErrorMapper {
  /** 错误分类；未知异常统一归为 Unknown */
  static kindOf(error: Object): UiErrorKind {
    if (error instanceof AppError) {
      return error.kind;
    }
    return UiErrorKind.Unknown;
  }

  /** 业务错误码；非 AppError 返回 None */
  static codeOf(error: Object): AppErrorCode {
    if (error instanceof AppError) {
      return error.code;
    }
    return AppErrorCode.None;
  }

  /** 是否为用户主动取消 */
  static isCancelled(error: Object): boolean {
    return ErrorMapper.kindOf(error) === UiErrorKind.Cancelled;
  }

  /** 是否为认证失效（需要重新登录） */
  static isUnauthorized(error: Object): boolean {
    return ErrorMapper.kindOf(error) === UiErrorKind.Unauthorized;
  }

  /** 远端内容不存在 */
  static isNotFound(error: Object): boolean {
    return ErrorMapper.kindOf(error) === UiErrorKind.NotFound;
  }

  /** 转为用户可读文案；未知异常使用兜底资源 */
  static toUserText(error: Object, fallbackResId: number): string {
    if (error instanceof AppError) {
      ErrorMapper.logDetail(error);
      return error.message;
    }
    hilog.warn(DOMAIN, TAG, 'unmapped error: %{public}s', ErrorMapper.rawText(error));
    return Strings.text(fallbackResId);
  }

  /** 按错误分类取资源文案 */
  static messageOfKind(kind: UiErrorKind): string {
    if (kind === UiErrorKind.Network) {
      return Strings.text($r('app.string.error_network').id);
    }
    if (kind === UiErrorKind.Timeout) {
      return Strings.text($r('app.string.error_timeout').id);
    }
    if (kind === UiErrorKind.Unauthorized) {
      return Strings.text($r('app.string.error_unauthorized').id);
    }
    if (kind === UiErrorKind.Forbidden) {
      return Strings.text($r('app.string.error_forbidden').id);
    }
    if (kind === UiErrorKind.NotFound) {
      return Strings.text($r('app.string.error_not_found').id);
    }
    if (kind === UiErrorKind.Conflict) {
      return Strings.text($r('app.string.error_conflict').id);
    }
    if (kind === UiErrorKind.Server) {
      return Strings.text($r('app.string.error_server').id);
    }
    if (kind === UiErrorKind.RateLimit) {
      return Strings.text($r('app.string.error_rate_limited').id);
    }
    if (kind === UiErrorKind.Permission) {
      return Strings.text($r('app.string.error_permission').id);
    }
    if (kind === UiErrorKind.Cancelled) {
      return Strings.text($r('app.string.error_cancelled').id);
    }
    if (kind === UiErrorKind.Maintenance) {
      return Strings.text($r('app.string.error_maintenance').id);
    }
    return Strings.text($r('app.string.error_generic').id);
  }

  /** 按业务错误码取资源文案 */
  static messageOfCode(code: AppErrorCode): string {
    if (code === AppErrorCode.PathCheckFailed) {
      return Strings.text($r('app.string.error_check_target').id);
    }
    if (code === AppErrorCode.ActivityLoadFailed) {
      return Strings.text($r('app.string.error_load').id);
    }
    if (code === AppErrorCode.NoResumeData) {
      return Strings.text($r('app.string.error_download').id);
    }
    return Strings.text($r('app.string.error_generic').id);
  }

  /** 原始错误文本，仅供日志使用 */
  static rawText(error: Object): string {
    if (error instanceof Error) {
      return error.message;
    }
    return 'non-error';
  }

  private static logDetail(error: AppError): void {
    if (error.detail.length === 0) {
      return;
    }
    hilog.warn(DOMAIN, TAG, 'kind=%{public}d code=%{public}d status=%{public}d detail=%{public}s',
      error.kind, error.code, error.httpStatus, error.detail);
  }
}
