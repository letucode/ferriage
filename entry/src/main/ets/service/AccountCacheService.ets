/**
 * 账号级缓存统计与清理：切换账号只重置内存态，删除账号时清理其全部本地数据。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { CloudAccount } from '../model/Models';
import { AccountIdentity } from '../common/AccountIdentity';
import { ActivityStore } from './ActivityStore';
import { AlbumsStore } from './AlbumsStore';
import { AvatarService } from './AvatarService';
import { DirectEditingService } from './DirectEditingService';
import { DownloadService } from './DownloadService';
import { MediaPlaybackService } from './MediaPlaybackService';
import { MetadataRepository } from './MetadataRepository';
import { PlaybackProgressStore } from './PlaybackProgressStore';
import { PreviewService } from './PreviewService';
import { TransferStore } from './TransferStore';

/** 账号缓存占用明细 */
export class AccountCacheUsage {
  totalBytes: number = 0;
  previewBytes: number = 0;
  avatarBytes: number = 0;
  transcodeBytes: number = 0;
  activityBytes: number = 0;
  albumBytes: number = 0;
  downloadBytes: number = 0;
}

/** 账号缓存清理 */
export class AccountCacheService {
  /** 与 AccountStore 保持一致的账号唯一标识 */
  static accountId(account: CloudAccount): string {
    return AccountIdentity.accountId(account);
  }

  /** 与 ActivityStore/AlbumsStore 一致的缓存哈希 */
  private static cacheHash(account: CloudAccount): string {
    return AccountIdentity.accountHash(account);
  }

  /** 统计当前账号缓存 */
  static async usage(context: common.Context, account: CloudAccount): Promise<AccountCacheUsage> {
    const usage: AccountCacheUsage = new AccountCacheUsage();
    usage.previewBytes = PreviewService.accountCacheSize(context.cacheDir, account);
    usage.avatarBytes = AvatarService.sizeOfAccount(context.cacheDir, account);
    usage.transcodeBytes = MediaPlaybackService.accountCacheSize(context, account);
    usage.downloadBytes = DownloadService.accountCacheSize(context, account);
    usage.activityBytes = AccountCacheService.activityBytes(context, account);
    usage.albumBytes = AccountCacheService.albumBytes(context, account);
    usage.totalBytes = usage.previewBytes + usage.avatarBytes + usage.transcodeBytes +
      usage.downloadBytes + usage.activityBytes + usage.albumBytes;
    return usage;
  }

  /** 动态索引占用 */
  static activityBytes(context: common.Context, account: CloudAccount): number {
    const hash: string = AccountCacheService.cacheHash(account);
    return AccountCacheService.fileSize(`${context.filesDir}/activity_${hash}.json`);
  }

  /** 相册索引占用 */
  static albumBytes(context: common.Context, account: CloudAccount): number {
    const hash: string = AccountCacheService.cacheHash(account);
    return AccountCacheService.fileSize(`${context.filesDir}/albums_${hash}.json`) +
      AccountCacheService.prefixSize(context.filesDir, `album_photos_${hash}_`);
  }

  /** 清理预览与缩略图 */
  static clearPreview(context: common.Context, account: CloudAccount): void {
    try {
      PreviewService.clearAccount(context.cacheDir, account);
    } catch (error) {
      // 单项清理失败不影响其余项
    }
    PreviewService.trimMemory();
    PreviewService.resetFailures();
    PreviewService.resetCacheState();
  }

  /** 清理头像缓存 */
  static clearAvatars(context: common.Context, account: CloudAccount): void {
    try {
      AvatarService.clearAccount(context.cacheDir, account);
    } catch (error) {
      // 单项清理失败不影响其余项
    }
    AvatarService.trimMemory();
    AvatarService.resetFailures();
  }

  /** 清理音频/视频转码缓存 */
  static clearTranscodes(context: common.Context, account: CloudAccount): void {
    try {
      MediaPlaybackService.clearAccountCache(context, account);
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /** 清理下载临时文件 */
  static clearDownloads(context: common.Context, account: CloudAccount): void {
    try {
      DownloadService.clearAccountCache(context, account);
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /** 清理动态索引 */
  static clearActivity(context: common.Context, account: CloudAccount): void {
    try {
      ActivityStore.clear(context, account);
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /** 清理相册索引 */
  static async clearAlbums(context: common.Context, account: CloudAccount): Promise<void> {
    try {
      await AlbumsStore.clearAccount(context, account);
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /** 清理媒体/文件索引数据库 */
  static async clearIndex(context: common.Context, account: CloudAccount): Promise<void> {
    try {
      await MetadataRepository.clearAccount(AccountCacheService.accountId(account));
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /** 清理播放进度（续播位置） */
  static async clearPlayback(context: common.Context, account: CloudAccount): Promise<void> {
    try {
      await PlaybackProgressStore.clearAccount(context, AccountCacheService.accountId(account));
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /** 清理上传会话与下载断点 */
  static async clearTransfers(context: common.Context, account: CloudAccount): Promise<void> {
    try {
      await TransferStore.clearAccount(context, AccountCacheService.accountId(account));
    } catch (error) {
      // 单项清理失败不影响其余项
    }
  }

  /**
   * 清理账号的安全缓存（不含播放进度与传输断点）。
   * 注意：这里只清磁盘缓存，不重置全局会话内存/不停止媒体播放；
   * 会话重置由切号/退出/删除当前账号的入口显式调用 resetSession()。
   */
  static async clearSafe(context: common.Context, account: CloudAccount): Promise<void> {
    AccountCacheService.clearPreview(context, account);
    AccountCacheService.clearAvatars(context, account);
    AccountCacheService.clearTranscodes(context, account);
    AccountCacheService.clearDownloads(context, account);
    AccountCacheService.clearActivity(context, account);
    await AccountCacheService.clearAlbums(context, account);
    await AccountCacheService.clearIndex(context, account);
  }

  /** 清理指定账号的全部本地缓存（仅磁盘，不重置会话/不停止播放） */
  static async clearAccount(context: common.Context, account: CloudAccount): Promise<void> {
    await AccountCacheService.clearSafe(context, account);
    await AccountCacheService.clearPlayback(context, account);
    await AccountCacheService.clearTransfers(context, account);
  }

  /** 切换账号时重置仅存于内存的会话状态 */
  static resetSession(): void {
    PreviewService.trimMemory();
    PreviewService.resetFailures();
    PreviewService.resetCacheState();
    AvatarService.trimMemory();
    AvatarService.resetFailures();
    DirectEditingService.reset();
    // 切号/删除后停止上一账号可能仍在运行的转码/渐进媒体任务
    MediaPlaybackService.cancelActive();
  }

  private static fileSize(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return 0;
    }
  }

  private static prefixSize(dir: string, prefix: string): number {
    let total: number = 0;
    try {
      const names: string[] = fileIo.listFileSync(dir);
      for (let index = 0; index < names.length; index++) {
        if (!names[index].startsWith(prefix)) {
          continue;
        }
        total += AccountCacheService.fileSize(`${dir}/${names[index]}`);
      }
    } catch (error) {
      return total;
    }
    return total;
  }
}
