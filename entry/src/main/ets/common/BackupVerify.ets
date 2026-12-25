/**
 * 备份校验公共类型。
 * 校验等级用于记录“本次上传/跳过到底确认到什么程度”，
 * 校验错误类型用于区分可重试、内容不一致与服务端不支持。
 */

/** 校验等级（持久化，值必须稳定） */
export enum BackupVerifyLevel {
  None = 0,
  Size = 1,
  Checksum = 2
}

/** 校验问题类型 */
export enum BackupVerifyIssue {
  /** 远端大小暂时无法确认（可重试） */
  SizeUnavailable = 0,
  /** 远端大小与上传内容不一致（内容问题） */
  SizeMismatch = 1,
  /** 服务端校验和与本地不一致（内容问题） */
  ChecksumMismatch = 2,
  /** 服务端不支持校验和 */
  ChecksumUnsupported = 3
}

/** 启动备份校验异常，携带细分问题类型 */
export class BackupVerifyError extends Error {
  readonly issue: BackupVerifyIssue;

  constructor(issue: BackupVerifyIssue, message: string) {
    super(message);
    this.name = 'BackupVerifyError';
    this.issue = issue;
  }

  /** 是否属于“内容不一致，值得自动重传一次” */
  static isMismatch(error: Object): boolean {
    if (!(error instanceof BackupVerifyError)) {
      return false;
    }
    return error.issue === BackupVerifyIssue.SizeMismatch ||
      error.issue === BackupVerifyIssue.ChecksumMismatch;
  }

  /** 自动重传至少需要达到的校验等级（按异常 issue） */
  static mismatchRequiredLevel(error: Object): BackupVerifyLevel {
    if (!(error instanceof BackupVerifyError)) {
      return BackupVerifyLevel.None;
    }
    if (error.issue === BackupVerifyIssue.ChecksumMismatch) {
      return BackupVerifyLevel.Checksum;
    }
    if (error.issue === BackupVerifyIssue.SizeMismatch) {
      return BackupVerifyLevel.Size;
    }
    return BackupVerifyLevel.None;
  }

  /** 取较高校验等级 */
  static maxLevel(first: BackupVerifyLevel, second: BackupVerifyLevel): BackupVerifyLevel {
    return first >= second ? first : second;
  }

  /** 未达到所需等级时用于上报的 issue（未能获得/比对校验和，或能力不足） */
  static issueForLevel(level: BackupVerifyLevel): BackupVerifyIssue {
    return level === BackupVerifyLevel.Checksum
      ? BackupVerifyIssue.ChecksumUnsupported : BackupVerifyIssue.SizeUnavailable;
  }
}

/** 单次上传结果：实际字节数、上传快照的修改时间与校验等级 */
export class BackupUploadOutcome {
  uploadedSize: number = 0;
  /** 上传前快照的修改时间（毫秒，0 表示不可用） */
  modifiedMs: number = 0;
  verifyLevel: BackupVerifyLevel = BackupVerifyLevel.None;
  /** 请求了 checksum 校验但只达到大小/无校验（用于提示） */
  degraded: boolean = false;
}
