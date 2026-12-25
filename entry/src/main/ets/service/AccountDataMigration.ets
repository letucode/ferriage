/**
 * 账号 id 变化时的本地数据迁移。
 * 当账号唯一标识（serverUrl|userId）发生变化（如旧数据 userId 为登录名、真实 uid 不同）时，
 * 把按 accountId / accountHash 存放的本地数据从旧键迁移到新键，避免备份配置、断点、进度、
 * 元数据与缓存“丢失”并产生孤儿数据。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import { AccountIdentity } from '../common/AccountIdentity';
import { MetadataRepository } from './MetadataRepository';
import { TransferStore } from './TransferStore';
import { PlaybackProgressStore } from './PlaybackProgressStore';
import { PhotoBackupStore } from './PhotoBackupStore';
import { FileBackupStore } from './FileBackupStore';
import { ContactBackupStore } from './ContactBackupStore';
import { PhotoBackupRepository } from './PhotoBackupRepository';
import { FileBackupRepository } from './FileBackupRepository';

/** 账号数据迁移器 */
export class AccountDataMigration {
  /** 将旧账号 id 下的本地数据迁移到新账号 id；失败项不影响其他项与登录流程 */
  static async migrate(context: common.Context, previousId: string, nextId: string): Promise<void> {
    if (previousId.length === 0 || nextId.length === 0 || previousId === nextId) {
      return;
    }
    const previousAccount: CloudAccount = AccountDataMigration.accountFromId(previousId);
    const nextAccount: CloudAccount = AccountDataMigration.accountFromId(nextId);
    // 1) 共享元数据（RDB）
    try {
      await MetadataRepository.open(context);
      await MetadataRepository.renameAccount(previousId, nextId);
    } catch (error) {
      // 元数据迁移失败不阻塞其它数据
    }
    // 2) 上传会话与下载断点
    try {
      await TransferStore.renameAccount(context, previousId, nextId);
    } catch (error) {
      // 忽略
    }
    // 3) 播放续播进度
    try {
      await PlaybackProgressStore.renameAccount(context, previousId, nextId);
    } catch (error) {
      // 忽略
    }
    // 4) 备份配置
    try {
      await PhotoBackupStore.renameAccount(context, previousAccount, nextAccount);
    } catch (error) {
      // 忽略
    }
    try {
      await FileBackupStore.renameAccount(context, previousAccount, nextAccount);
    } catch (error) {
      // 忽略
    }
    try {
      await ContactBackupStore.renameAccount(context, previousAccount, nextAccount);
    } catch (error) {
      // 忽略
    }
    // 4.1) 备份上传/失败历史仓库（避免 id 变化后重复上传已备份文件）
    try {
      await PhotoBackupRepository.open(context);
      await PhotoBackupRepository.renameAccount(previousId, nextId);
    } catch (error) {
      // 忽略
    }
    try {
      await FileBackupRepository.open(context);
      await FileBackupRepository.renameAccount(previousId, nextId);
    } catch (error) {
      // 忽略
    }
    // 5) 文件缓存（活动/相册 JSON、缩略图、头像、下载、转码目录）
    AccountDataMigration.renameFileCaches(context, previousAccount, nextAccount);
  }

  /** 由 accountId 还原出能复现同一 id 的最小账号对象 */
  private static accountFromId(id: string): CloudAccount {
    const account: CloudAccount = createEmptyAccount();
    const separator: number = id.indexOf('|');
    if (separator > 0) {
      account.serverUrl = id.substring(0, separator);
      const user: string = id.substring(separator + 1);
      account.userId = user;
      account.loginName = user;
    } else {
      account.serverUrl = id;
    }
    return account;
  }

  /** 迁移基于 accountHash 的文件缓存 */
  private static renameFileCaches(context: common.Context, previous: CloudAccount,
    next: CloudAccount): void {
    const oldHash: string = AccountIdentity.accountHash(previous);
    const newHash: string = AccountIdentity.accountHash(next);
    if (oldHash === newHash) {
      return;
    }
    const filesDir: string = context.filesDir;
    AccountDataMigration.renameIfAbsent(`${filesDir}/activity_${oldHash}.json`,
      `${filesDir}/activity_${newHash}.json`);
    AccountDataMigration.renameIfAbsent(`${filesDir}/albums_${oldHash}.json`,
      `${filesDir}/albums_${newHash}.json`);
    AccountDataMigration.renamePrefix(filesDir, `album_photos_${oldHash}_`, `album_photos_${newHash}_`);
    const cacheDir: string = context.cacheDir;
    AccountDataMigration.renameIfAbsent(`${cacheDir}/thumbs/${oldHash}`, `${cacheDir}/thumbs/${newHash}`);
    AccountDataMigration.renameIfAbsent(`${cacheDir}/avatars/${oldHash}`, `${cacheDir}/avatars/${newHash}`);
    AccountDataMigration.renameIfAbsent(`${cacheDir}/downloads/${oldHash}`, `${cacheDir}/downloads/${newHash}`);
    AccountDataMigration.renameIfAbsent(`${cacheDir}/compat/${oldHash}`, `${cacheDir}/compat/${newHash}`);
  }

  /** 目标不存在时重命名文件或目录 */
  private static renameIfAbsent(from: string, to: string): void {
    try {
      if (!fileIo.accessSync(from)) {
        return;
      }
      if (fileIo.accessSync(to)) {
        return;
      }
      fileIo.renameSync(from, to);
    } catch (error) {
      // 单项目迁移失败忽略
    }
  }

  /** 批量重命名目录下指定前缀的文件 */
  private static renamePrefix(dir: string, oldPrefix: string, newPrefix: string): void {
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (error) {
      return;
    }
    for (let index = 0; index < names.length; index++) {
      const name: string = names[index];
      if (!name.startsWith(oldPrefix)) {
        continue;
      }
      AccountDataMigration.renameIfAbsent(`${dir}/${name}`,
        `${dir}/${newPrefix}${name.substring(oldPrefix.length)}`);
    }
  }
}
