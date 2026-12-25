/**
 * 备份服务端校验能力缓存（内存）。
 * 正向能力按 serverUrl 缓存（6 小时）；checksum 缺失采用“目录级短时负向”，
 * 避免外部存储/个别目录没有 checksum 时误伤整个服务器。
 */

/** 能力三态 */
export class VerifyCapabilityState {
  static readonly UNKNOWN: number = -1;
  static readonly NO: number = 0;
  static readonly YES: number = 1;
}

/** 单服务器能力快照 */
class ServerVerifyCapability {
  size: number = VerifyCapabilityState.UNKNOWN;
  md5: number = VerifyCapabilityState.UNKNOWN;
  sha1: number = VerifyCapabilityState.UNKNOWN;
  updatedAt: number = 0;
}

/** 服务端校验能力缓存 */
export class BackupVerificationCapability {
  private static readonly TTL_MS: number = 6 * 60 * 60 * 1000;
  /** 目录级负向有效期（短时，避免误伤其他目录/存储） */
  private static readonly NEGATIVE_TTL_MS: number = 10 * 60 * 1000;
  private static readonly CHECKSUM_MISS_LIMIT: number = 3;
  private static cache: Map<string, ServerVerifyCapability> = new Map<string, ServerVerifyCapability>();
  /** key=serverUrl\0dir，value=过期时间 */
  private static negative: Map<string, number> = new Map<string, number>();
  /** key=serverUrl\0dir，value=连续缺失次数 */
  private static misses: Map<string, number> = new Map<string, number>();

  /** 读取 size 能力（三态） */
  static sizeState(serverUrl: string): number {
    return BackupVerificationCapability.entryOf(serverUrl).size;
  }

  /** 读取 checksum 能力：目录级负向优先，其次全局正向 */
  static checksumState(serverUrl: string, remotePath: string): number {
    const key: string = BackupVerificationCapability.keyOf(serverUrl, remotePath);
    const expireAt: number | undefined = BackupVerificationCapability.negative.get(key);
    if (expireAt !== undefined) {
      if (expireAt > Date.now()) {
        return VerifyCapabilityState.NO;
      }
      BackupVerificationCapability.negative.delete(key);
    }
    const entry: ServerVerifyCapability = BackupVerificationCapability.entryOf(serverUrl);
    if (entry.md5 === VerifyCapabilityState.YES || entry.sha1 === VerifyCapabilityState.YES) {
      return VerifyCapabilityState.YES;
    }
    return VerifyCapabilityState.UNKNOWN;
  }

  /** 记录 size 探测结果 */
  static noteSize(serverUrl: string, supported: boolean): void {
    const entry: ServerVerifyCapability = BackupVerificationCapability.entryOf(serverUrl);
    entry.size = supported ? VerifyCapabilityState.YES : VerifyCapabilityState.NO;
    entry.updatedAt = Date.now();
  }

  /**
   * 记录成功返回的 checksum 算法（全局正向）。
   * 传入 remotePath 时同步解除该目录的短时负向缓存并清零 miss 计数，
   * 避免一次瞬时缺失后即使校验和恢复正常，目录仍被误判为不支持。
   */
  static noteChecksumFound(serverUrl: string, checksum: string, remotePath: string = ''): void {
    const entry: ServerVerifyCapability = BackupVerificationCapability.entryOf(serverUrl);
    const upper: string = checksum.trim().toUpperCase();
    if (upper.startsWith('MD5:')) {
      entry.md5 = VerifyCapabilityState.YES;
    } else if (upper.startsWith('SHA1:')) {
      entry.sha1 = VerifyCapabilityState.YES;
    }
    entry.updatedAt = Date.now();
    if (remotePath.length > 0) {
      const key: string = BackupVerificationCapability.keyOf(serverUrl, remotePath);
      BackupVerificationCapability.negative.delete(key);
      BackupVerificationCapability.misses.delete(key);
    }
  }

  /** 记录一次 checksum 缺失；同一目录连续达到阈值才短时降级 */
  static noteChecksumMiss(serverUrl: string, remotePath: string): void {
    const key: string = BackupVerificationCapability.keyOf(serverUrl, remotePath);
    const count: number = (BackupVerificationCapability.misses.get(key) ?? 0) + 1;
    if (count >= BackupVerificationCapability.CHECKSUM_MISS_LIMIT) {
      BackupVerificationCapability.negative.set(key,
        Date.now() + BackupVerificationCapability.NEGATIVE_TTL_MS);
      BackupVerificationCapability.misses.set(key, 0);
    } else {
      BackupVerificationCapability.misses.set(key, count);
    }
  }

  /** 清空缓存（测试或切换服务器配置时使用） */
  static reset(): void {
    BackupVerificationCapability.cache.clear();
    BackupVerificationCapability.negative.clear();
    BackupVerificationCapability.misses.clear();
  }

  /** 目录级 key（serverUrl + 父目录） */
  private static keyOf(serverUrl: string, remotePath: string): string {
    const slash: number = remotePath.lastIndexOf('/');
    const dir: string = slash > 0 ? remotePath.substring(0, slash) : '';
    return `${serverUrl}\u0000${dir}`;
  }

  /** 取得（并在过期时重建）缓存项 */
  private static entryOf(serverUrl: string): ServerVerifyCapability {
    const now: number = Date.now();
    const existing: ServerVerifyCapability | undefined =
      BackupVerificationCapability.cache.get(serverUrl);
    if (existing !== undefined && now - existing.updatedAt <= BackupVerificationCapability.TTL_MS) {
      return existing;
    }
    const created: ServerVerifyCapability = new ServerVerifyCapability();
    created.updatedAt = now;
    BackupVerificationCapability.cache.set(serverUrl, created);
    return created;
  }
}
