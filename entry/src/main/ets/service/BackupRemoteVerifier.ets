/**
 * 备份远端文件校验器。
 * 按远端父目录缓存文件列表与大小，避免逐文件 PROPFIND；每次备份运行使用独立实例。
 */

import { CloudAccount, CloudFile } from '../model/Models';
import { CloudService, BackupProbeState, BackupChecksumProbe } from './CloudService';
import { ErrorMapper } from '../common/ErrorMapper';
import { BackupVerificationCapability, VerifyCapabilityState } from './BackupVerificationCapability';

/** 远端文件状态 */
export class RemoteFileState {
  /** 目录或文件不存在 */
  static readonly MISSING: string = 'missing';
  /** 存在且大小一致 */
  static readonly SAME: string = 'same';
  /** 存在但大小不一致 */
  static readonly DIFFERENT: string = 'different';
  /** 网络/权限等瞬时错误，无法确认 */
  static readonly UNKNOWN: string = 'unknown';
}

/** 远端文件校验器 */
export class BackupRemoteVerifier {
  /** 父目录 -> (文件名 -> 大小) */
  private dirs: Map<string, Map<string, number>> = new Map<string, Map<string, number>>();
  /** 目录探测失败的累计轮次（用于本轮内有限重试） */
  private probeFailures: Map<string, number> = new Map<string, number>();
  /** 单次运行内每个目录最多探测轮次，超过后才视为本轮不可用 */
  private static readonly MAX_PROBES: number = 4;

  /** 校验远端文件是否存在且大小一致 */
  async check(account: CloudAccount, remotePath: string, expectedSize: number): Promise<string> {
    // 防御：负数大小无法与远端确认真实内容，视为不可确认，避免与目录条目的 -1 标记误判为 SAME
    if (expectedSize < 0) {
      return RemoteFileState.UNKNOWN;
    }
    const dir: string = BackupRemoteVerifier.parentOf(remotePath);
    const name: string = BackupRemoteVerifier.fileNameOf(remotePath);
    if (name.length === 0) {
      return RemoteFileState.MISSING;
    }
    const files: Map<string, number> | null = await this.filesOf(account, dir);
    if (files === null) {
      return RemoteFileState.UNKNOWN;
    }
    if (!files.has(name)) {
      return RemoteFileState.MISSING;
    }
    return files.get(name) === expectedSize ? RemoteFileState.SAME : RemoteFileState.DIFFERENT;
  }

  /** 对比远端校验和与本地文件；true=不同，false=相同，null=无法校验 */
  async contentDiffers(account: CloudAccount, remotePath: string,
    localUri: string): Promise<boolean | null> {
    const capability: number =
      BackupVerificationCapability.checksumState(account.serverUrl, remotePath);
    if (capability === VerifyCapabilityState.NO) {
      // 目录级短时负向：不发起无意义的 checksum 探测
      return null;
    }
    const probe: BackupChecksumProbe =
      await CloudService.probeChecksumReliable(account, remotePath);
    if (probe.state === BackupProbeState.ERROR) {
      // 瞬时错误：不改写负缓存，交由上层按“无法确认”保守处理
      return null;
    }
    if (probe.state === BackupProbeState.UNSUPPORTED || probe.checksum.length === 0) {
      BackupVerificationCapability.noteChecksumMiss(account.serverUrl, remotePath);
      return null;
    }
    BackupVerificationCapability.noteChecksumFound(account.serverUrl, probe.checksum, remotePath);
    const same: boolean = await CloudService.verifyFileChecksum(localUri, probe.checksum);
    return !same;
  }

  /** 远端目录中是否已存在指定文件名；null=无法确认 */
  async nameExists(account: CloudAccount, dir: string, name: string): Promise<boolean | null> {
    const files: Map<string, number> | null = await this.filesOf(account, dir);
    if (files === null) {
      return null;
    }
    return files.has(name);
  }

  /** 远端目录当前是否可列举；false 表示目录级无法确认，调用方应跳过而非猜测 */
  async listAvailable(account: CloudAccount, dir: string): Promise<boolean> {
    const files: Map<string, number> | null = await this.filesOf(account, dir);
    return files !== null;
  }

  /** 上传成功后更新已缓存的目录条目（未缓存目录则忽略，避免不完整列表） */
  noteUploaded(remotePath: string, size: number): void {
    const dir: string = BackupRemoteVerifier.parentOf(remotePath);
    const name: string = BackupRemoteVerifier.fileNameOf(remotePath);
    if (name.length === 0) {
      return;
    }
    const files: Map<string, number> | undefined = this.dirs.get(dir);
    if (files !== undefined) {
      files.set(name, size);
    }
  }

  /**
   * 读取并缓存目录内容；失败时立即重试一次，仍失败则累计一次失败轮次。
   * 允许本轮内再次探测（最多 MAX_PROBES 轮），避免一次瞬时故障导致整目录降级；
   * 达到上限后才视为本轮不可用。
   */
  private async filesOf(account: CloudAccount, dir: string): Promise<Map<string, number> | null> {
    const cached: Map<string, number> | undefined = this.dirs.get(dir);
    if (cached !== undefined) {
      return cached;
    }
    const failures: number = this.probeFailures.get(dir) ?? 0;
    if (failures >= BackupRemoteVerifier.MAX_PROBES) {
      return null;
    }
    const first: Map<string, number> | null = await this.tryList(account, dir);
    if (first !== null) {
      this.probeFailures.delete(dir);
      return first;
    }
    const second: Map<string, number> | null = await this.tryList(account, dir);
    if (second !== null) {
      this.probeFailures.delete(dir);
      return second;
    }
    this.probeFailures.set(dir, failures + 1);
    return null;
  }

  /** 尝试列出并缓存目录；不存在时缓存空目录，其它错误返回 null（可重试） */
  private async tryList(account: CloudAccount, dir: string): Promise<Map<string, number> | null> {
    try {
      const list: CloudFile[] = await CloudService.listFolder(account, dir);
      const files: Map<string, number> = new Map<string, number>();
      for (let index = 0; index < list.length; index++) {
        // 目录同样计入“名称占用”，但用 -1 标记，避免同名目录被误判为同名文件 SAME
        files.set(list[index].name, list[index].isDir ? -1 : list[index].size);
      }
      this.dirs.set(dir, files);
      return files;
    } catch (error) {
      // 404 语义：CloudService.listFolder 抛出 AppError(NotFound)
      if (ErrorMapper.isNotFound(error)) {
        const empty: Map<string, number> = new Map<string, number>();
        this.dirs.set(dir, empty);
        return empty;
      }
      return null;
    }
  }

  /** 路径父目录 */
  private static parentOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index > 0 ? path.substring(0, index) : '';
  }

  /** 路径文件名 */
  private static fileNameOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index >= 0 ? path.substring(index + 1) : path;
  }
}
