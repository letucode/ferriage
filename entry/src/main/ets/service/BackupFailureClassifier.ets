/**
 * 备份失败项分类与文案（媒体库、文件夹、联系人备份共用）。
 * 把底层异常（AppError / 普通 Error）归为可操作的失败类型，
 * 由各备份页展示原因与处理建议。
 */

import { AppError, UiErrorKind } from '../common/AppError';
import { BackupVerifyError, BackupVerifyIssue, BackupVerifyLevel } from '../common/BackupVerify';
import { Strings } from '../common/Strings';

/** 备份失败类型（持久化到数据库/配置，值必须稳定） */
export enum BackupFailureKind {
  Unknown = 0,
  Auth = 1,
  Forbidden = 2,
  Permission = 3,
  Network = 4,
  Timeout = 5,
  Server = 6,
  StorageFull = 7,
  Conflict = 8,
  RateLimit = 9,
  MediaChanged = 10,
  RemoteUnavailable = 11,
  UploadVerifyFailed = 12,
  VerifySizeUnavailable = 13,
  VerifyChecksumMismatch = 14,
  VerifyUnsupported = 15,
  VerifySizeMismatch = 16
}

/** 失败分类器 */
export class BackupFailureClassifier {
  /** 根据异常推断失败类型 */
  static classify(error: Object): BackupFailureKind {
    if (error instanceof BackupVerifyError) {
      return BackupFailureClassifier.fromVerifyIssue(error.issue);
    }
    if (error instanceof AppError) {
      if (error.httpStatus === 507) {
        return BackupFailureKind.StorageFull;
      }
      return BackupFailureClassifier.fromKind(error.kind);
    }
    const message: string = error instanceof Error ? error.message : '';
    if (message.length === 0) {
      return BackupFailureKind.Unknown;
    }
    const httpCode: number = BackupFailureClassifier.httpCodeOf(message);
    if (httpCode > 0) {
      return BackupFailureClassifier.fromStatus(httpCode);
    }
    const lower: string = message.toLowerCase();
    if (lower.includes('size mismatch') || lower.includes('checksum') ||
      lower.includes('verification failed')) {
      return BackupFailureKind.UploadVerifyFailed;
    }
    if (lower.includes('file changed') || lower.includes('incomplete read') ||
      lower.includes('read chunk')) {
      return BackupFailureKind.MediaChanged;
    }
    if (lower.includes('temporarily unavailable') || lower.includes('merge chunks') ||
      lower.includes('upload folder')) {
      return BackupFailureKind.RemoteUnavailable;
    }
    return BackupFailureKind.Unknown;
  }

  /** 是否为校验类失败（可优先“重新校验”） */
  static isVerifyKind(kind: number): boolean {
    return kind === BackupFailureKind.UploadVerifyFailed ||
      kind === BackupFailureKind.VerifySizeUnavailable ||
      kind === BackupFailureKind.VerifyChecksumMismatch ||
      kind === BackupFailureKind.VerifyUnsupported ||
      kind === BackupFailureKind.VerifySizeMismatch;
  }

  /** 是否必须达到 checksum 等级才能清除（更强原因） */
  static requiresChecksum(kind: number): boolean {
    return kind === BackupFailureKind.VerifyChecksumMismatch ||
      kind === BackupFailureKind.UploadVerifyFailed;
  }

  /** 重新校验/重试成功至少需要达到的校验等级 */
  static requiredVerifyLevel(kind: number): BackupVerifyLevel {
    if (kind === BackupFailureKind.VerifyChecksumMismatch ||
      kind === BackupFailureKind.UploadVerifyFailed) {
      return BackupVerifyLevel.Checksum;
    }
    if (kind === BackupFailureKind.VerifySizeUnavailable ||
      kind === BackupFailureKind.VerifyUnsupported ||
      kind === BackupFailureKind.VerifySizeMismatch) {
      return BackupVerifyLevel.Size;
    }
    return BackupVerifyLevel.None;
  }

  /** 失败项实际要求的最低校验等级（展示原因 + 独立 checksum 要求） */
  static requiredLevelForFailure(kind: number, requireChecksum: boolean): BackupVerifyLevel {
    return requireChecksum ? BackupVerifyLevel.Checksum
      : BackupFailureClassifier.requiredVerifyLevel(kind);
  }

  /** 失败原因标题 */
  static title(kind: number): string {
    return Strings.text(BackupFailureClassifier.titleResId(kind));
  }

  /** 失败处理建议 */
  static suggestion(kind: number): string {
    return Strings.text(BackupFailureClassifier.suggestionResId(kind));
  }

  /** 文件名兜底：优先数据库保存的名称，其次取 URI 末段 */
  static failureDisplayName(uri: string, storedName: string): string {
    if (storedName.length > 0) {
      return storedName;
    }
    const slash: number = uri.lastIndexOf('/');
    const tail: string = slash >= 0 ? uri.substring(slash + 1) : uri;
    const query: number = tail.indexOf('?');
    const name: string = query >= 0 ? tail.substring(0, query) : tail;
    return name.length > 0 ? name : Strings.text($r('app.string.backup_failure_media_fallback').id);
  }

  /** 校验异常分类映射 */
  private static fromVerifyIssue(issue: BackupVerifyIssue): BackupFailureKind {
    if (issue === BackupVerifyIssue.SizeUnavailable) {
      return BackupFailureKind.VerifySizeUnavailable;
    }
    if (issue === BackupVerifyIssue.SizeMismatch) {
      return BackupFailureKind.VerifySizeMismatch;
    }
    if (issue === BackupVerifyIssue.ChecksumMismatch) {
      return BackupFailureKind.VerifyChecksumMismatch;
    }
    if (issue === BackupVerifyIssue.ChecksumUnsupported) {
      return BackupFailureKind.VerifyUnsupported;
    }
    return BackupFailureKind.UploadVerifyFailed;
  }

  /** AppError 分类映射 */
  private static fromKind(kind: UiErrorKind): BackupFailureKind {
    if (kind === UiErrorKind.Unauthorized) {
      return BackupFailureKind.Auth;
    }
    if (kind === UiErrorKind.Forbidden) {
      return BackupFailureKind.Forbidden;
    }
    if (kind === UiErrorKind.Permission) {
      return BackupFailureKind.Permission;
    }
    if (kind === UiErrorKind.Network) {
      return BackupFailureKind.Network;
    }
    if (kind === UiErrorKind.Timeout) {
      return BackupFailureKind.Timeout;
    }
    if (kind === UiErrorKind.Server) {
      return BackupFailureKind.Server;
    }
    if (kind === UiErrorKind.Conflict) {
      return BackupFailureKind.Conflict;
    }
    if (kind === UiErrorKind.NotFound) {
      return BackupFailureKind.RemoteUnavailable;
    }
    if (kind === UiErrorKind.RateLimit) {
      return BackupFailureKind.RateLimit;
    }
    return BackupFailureKind.Unknown;
  }

  /** HTTP 状态码映射 */
  private static fromStatus(status: number): BackupFailureKind {
    if (status === 401) {
      return BackupFailureKind.Auth;
    }
    if (status === 403) {
      return BackupFailureKind.Forbidden;
    }
    if (status === 507) {
      return BackupFailureKind.StorageFull;
    }
    if (status === 404) {
      return BackupFailureKind.RemoteUnavailable;
    }
    if (status === 409 || status === 412 || status === 423) {
      return BackupFailureKind.Conflict;
    }
    if (status === 429) {
      return BackupFailureKind.RateLimit;
    }
    if (status >= 500) {
      return BackupFailureKind.Server;
    }
    return BackupFailureKind.Unknown;
  }

  /** 从错误文案中提取 HTTP 状态码 */
  private static httpCodeOf(message: string): number {
    const match: RegExpExecArray | null = new RegExp('HTTP\\s*(\\d{3})', 'i').exec(message);
    if (match === null) {
      return 0;
    }
    const value: number = Number.parseInt(match[1], 10);
    return Number.isNaN(value) ? 0 : value;
  }

  private static titleResId(kind: number): number {
    if (kind === BackupFailureKind.Auth) {
      return $r('app.string.backup_reason_auth_title').id;
    }
    if (kind === BackupFailureKind.Forbidden) {
      return $r('app.string.backup_reason_forbidden_title').id;
    }
    if (kind === BackupFailureKind.Permission) {
      return $r('app.string.backup_reason_permission_title').id;
    }
    if (kind === BackupFailureKind.Network) {
      return $r('app.string.backup_reason_network_title').id;
    }
    if (kind === BackupFailureKind.Timeout) {
      return $r('app.string.backup_reason_timeout_title').id;
    }
    if (kind === BackupFailureKind.Server) {
      return $r('app.string.backup_reason_server_title').id;
    }
    if (kind === BackupFailureKind.StorageFull) {
      return $r('app.string.backup_reason_storage_title').id;
    }
    if (kind === BackupFailureKind.Conflict) {
      return $r('app.string.backup_reason_conflict_title').id;
    }
    if (kind === BackupFailureKind.RateLimit) {
      return $r('app.string.backup_reason_rate_title').id;
    }
    if (kind === BackupFailureKind.MediaChanged) {
      return $r('app.string.backup_reason_changed_title').id;
    }
    if (kind === BackupFailureKind.UploadVerifyFailed) {
      return $r('app.string.backup_reason_verify_title').id;
    }
    if (kind === BackupFailureKind.VerifySizeUnavailable) {
      return $r('app.string.backup_reason_verify_unavailable_title').id;
    }
    if (kind === BackupFailureKind.VerifyChecksumMismatch) {
      return $r('app.string.backup_reason_verify_mismatch_title').id;
    }
    if (kind === BackupFailureKind.VerifySizeMismatch) {
      return $r('app.string.backup_reason_verify_size_title').id;
    }
    if (kind === BackupFailureKind.VerifyUnsupported) {
      return $r('app.string.backup_reason_verify_unsupported_title').id;
    }
    if (kind === BackupFailureKind.RemoteUnavailable) {
      return $r('app.string.backup_reason_remote_title').id;
    }
    return $r('app.string.backup_reason_unknown_title').id;
  }

  private static suggestionResId(kind: number): number {
    if (kind === BackupFailureKind.Auth) {
      return $r('app.string.backup_reason_auth_suggestion').id;
    }
    if (kind === BackupFailureKind.Forbidden) {
      return $r('app.string.backup_reason_forbidden_suggestion').id;
    }
    if (kind === BackupFailureKind.Permission) {
      return $r('app.string.backup_reason_permission_suggestion').id;
    }
    if (kind === BackupFailureKind.Network) {
      return $r('app.string.backup_reason_network_suggestion').id;
    }
    if (kind === BackupFailureKind.Timeout) {
      return $r('app.string.backup_reason_timeout_suggestion').id;
    }
    if (kind === BackupFailureKind.Server) {
      return $r('app.string.backup_reason_server_suggestion').id;
    }
    if (kind === BackupFailureKind.StorageFull) {
      return $r('app.string.backup_reason_storage_suggestion').id;
    }
    if (kind === BackupFailureKind.Conflict) {
      return $r('app.string.backup_reason_conflict_suggestion').id;
    }
    if (kind === BackupFailureKind.RateLimit) {
      return $r('app.string.backup_reason_rate_suggestion').id;
    }
    if (kind === BackupFailureKind.MediaChanged) {
      return $r('app.string.backup_reason_changed_suggestion').id;
    }
    if (kind === BackupFailureKind.UploadVerifyFailed) {
      return $r('app.string.backup_reason_verify_suggestion').id;
    }
    if (kind === BackupFailureKind.VerifySizeUnavailable) {
      return $r('app.string.backup_reason_verify_unavailable_suggestion').id;
    }
    if (kind === BackupFailureKind.VerifyChecksumMismatch) {
      return $r('app.string.backup_reason_verify_mismatch_suggestion').id;
    }
    if (kind === BackupFailureKind.VerifySizeMismatch) {
      return $r('app.string.backup_reason_verify_size_suggestion').id;
    }
    if (kind === BackupFailureKind.VerifyUnsupported) {
      return $r('app.string.backup_reason_verify_unsupported_suggestion').id;
    }
    if (kind === BackupFailureKind.RemoteUnavailable) {
      return $r('app.string.backup_reason_remote_suggestion').id;
    }
    return $r('app.string.backup_reason_unknown_suggestion').id;
  }
}
