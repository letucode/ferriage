/**
 * 媒体库备份上传历史仓库。
 * 使用独立 RDB 记录每个账号已成功上传的本地媒体 URI，实现增量备份与远端重名避让。
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BackupFailureClassifier } from './BackupFailureClassifier';

const DB_NAME: string = 'photo_backup.db';
const TABLE_UPLOADS: string = 'photo_backup_uploads';
const TABLE_FAILURES: string = 'photo_backup_failures';
const TABLE_IGNORED: string = 'photo_backup_ignored';
const COLUMN_COUNT: string = 'item_count';

/** 媒体库备份失败项 */
export class PhotoBackupFailure {
  uri: string = '';
  displayName: string = '';
  lastError: string = '';
  reasonKind: number = 0;
  attempts: number = 0;
  failedAt: number = 0;
  /** 失败时已知的远端路径（用于重新校验；空串表示未知） */
  remotePath: string = '';
  /** 是否必须达到 checksum 等级才能清除（与展示原因解耦） */
  requireChecksum: boolean = false;
}

/** 失败项已有元数据（用于保留 remote_path 与 checksum 要求） */
class PhotoFailureMeta {
  remotePath: string = '';
  reasonKind: number = 0;
  requireChecksum: boolean = false;
}

/** 媒体库备份上传记录 */
export class PhotoBackupUploadRecord {
  /** 上次上传的远端路径 */
  remotePath: string = '';
  /** 上次上传的文件大小 */
  size: number = 0;
  /** 上次上传时的媒体修改时间（毫秒，0 表示旧记录） */
  modifiedMs: number = 0;
  /** 校验等级（0=无，1=大小，2=校验和） */
  verifyLevel: number = 0;
  /** 校验时间（毫秒） */
  verifiedAt: number = 0;
}

/** 媒体库备份上传历史仓库 */
export class PhotoBackupRepository {
  private static store: relationalStore.RdbStore | null = null;

  /** 打开数据库并建表 */
  static async open(context: common.Context): Promise<void> {
    if (PhotoBackupRepository.store !== null) {
      return;
    }
    const config: relationalStore.StoreConfig = {
      name: DB_NAME,
      securityLevel: relationalStore.SecurityLevel.S1
    };
    const store: relationalStore.RdbStore = await relationalStore.getRdbStore(context, config);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_UPLOADS} (
        account_key TEXT NOT NULL,
        uri TEXT NOT NULL,
        remote_path TEXT NOT NULL DEFAULT '',
        size INTEGER NOT NULL DEFAULT 0,
        date_added_ms INTEGER NOT NULL DEFAULT 0,
        modified_ms INTEGER NOT NULL DEFAULT 0,
        verify_level INTEGER NOT NULL DEFAULT 0,
        verified_at INTEGER NOT NULL DEFAULT 0,
        uploaded_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, uri)
      )`);
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_UPLOADS} ADD COLUMN modified_ms INTEGER NOT NULL DEFAULT 0`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_UPLOADS} ADD COLUMN verify_level INTEGER NOT NULL DEFAULT 0`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_UPLOADS} ADD COLUMN verified_at INTEGER NOT NULL DEFAULT 0`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_photo_backup_path
       ON ${TABLE_UPLOADS}(account_key, remote_path)`);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_FAILURES} (
        account_key TEXT NOT NULL,
        uri TEXT NOT NULL,
        display_name TEXT NOT NULL DEFAULT '',
        last_error TEXT NOT NULL DEFAULT '',
        reason_kind INTEGER NOT NULL DEFAULT 0,
        remote_path TEXT NOT NULL DEFAULT '',
        require_checksum INTEGER NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0,
        failed_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, uri)
      )`);
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_FAILURES} ADD COLUMN display_name TEXT NOT NULL DEFAULT ''`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_FAILURES} ADD COLUMN reason_kind INTEGER NOT NULL DEFAULT 0`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_FAILURES} ADD COLUMN remote_path TEXT NOT NULL DEFAULT ''`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    try {
      await store.executeSql(
        `ALTER TABLE ${TABLE_FAILURES} ADD COLUMN require_checksum INTEGER NOT NULL DEFAULT 0`);
    } catch (error) {
      // 新表或已迁移时列已存在，忽略
    }
    try {
      // 回填旧记录：UploadVerifyFailed(12)/VerifyChecksumMismatch(14) 必须 checksum
      await store.executeSql(
        `UPDATE ${TABLE_FAILURES} SET require_checksum = 1
         WHERE reason_kind IN (12, 14) AND require_checksum = 0`);
    } catch (error) {
      // 回填失败不影响后续启动重试
    }
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_IGNORED} (
        account_key TEXT NOT NULL,
        uri TEXT NOT NULL,
        ignored_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, uri)
      )`);
    PhotoBackupRepository.store = store;
  }

  /** 获取已打开的数据库 */
  private static requireStore(): relationalStore.RdbStore {
    if (PhotoBackupRepository.store === null) {
      throw new Error('Media backup database is not open');
    }
    return PhotoBackupRepository.store;
  }

  /** 查询单值数量 */
  private static async countOf(sql: string, args: relationalStore.ValueType[]): Promise<number> {
    const resultSet: relationalStore.ResultSet =
      await PhotoBackupRepository.requireStore().querySql(sql, args);
    try {
      if (!resultSet.goToFirstRow()) {
        return 0;
      }
      return resultSet.getLong(resultSet.getColumnIndex(COLUMN_COUNT));
    } finally {
      resultSet.close();
    }
  }

  /** 查询本地媒体的上传记录；不存在返回 null */
  static async findUpload(accountKey: string, uri: string): Promise<PhotoBackupUploadRecord | null> {
    const resultSet: relationalStore.ResultSet =
      await PhotoBackupRepository.requireStore().querySql(
        `SELECT remote_path, size, modified_ms, verify_level, verified_at FROM ${TABLE_UPLOADS}
         WHERE account_key = ? AND uri = ?`,
        [accountKey, uri]);
    try {
      if (!resultSet.goToFirstRow()) {
        return null;
      }
      const record: PhotoBackupUploadRecord = new PhotoBackupUploadRecord();
      record.remotePath = resultSet.getString(resultSet.getColumnIndex('remote_path'));
      record.size = resultSet.getLong(resultSet.getColumnIndex('size'));
      record.modifiedMs = resultSet.getLong(resultSet.getColumnIndex('modified_ms'));
      record.verifyLevel = resultSet.getLong(resultSet.getColumnIndex('verify_level'));
      record.verifiedAt = resultSet.getLong(resultSet.getColumnIndex('verified_at'));
      return record;
    } finally {
      resultSet.close();
    }
  }

  /** 远端路径是否已被其他本地媒体占用 */
  static async isRemotePathTaken(accountKey: string, remotePath: string,
    currentUri: string): Promise<boolean> {
    const count: number = await PhotoBackupRepository.countOf(
      `SELECT COUNT(*) AS ${COLUMN_COUNT} FROM ${TABLE_UPLOADS}
       WHERE account_key = ? AND remote_path = ? AND uri <> ?`,
      [accountKey, remotePath, currentUri]);
    return count > 0;
  }

  /** 记录上传成功（mediaDateMs 为媒体有效日期：拍摄优先，缺失回退修改） */
  static async markUploaded(accountKey: string, uri: string, remotePath: string, size: number,
    mediaDateMs: number, modifiedMs: number,
    verifyLevel: number = 0, verifiedAt: number = 0): Promise<void> {
    await PhotoBackupRepository.requireStore().executeSql(
      `INSERT OR REPLACE INTO ${TABLE_UPLOADS}
       (account_key, uri, remote_path, size, date_added_ms, modified_ms,
        verify_level, verified_at, uploaded_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [accountKey, uri, remotePath, size, mediaDateMs, modifiedMs,
        verifyLevel, verifiedAt, Date.now()]);
  }

  /** 统计账号已上传数量 */
  static async countUploaded(accountKey: string): Promise<number> {
    return await PhotoBackupRepository.countOf(
      `SELECT COUNT(*) AS ${COLUMN_COUNT} FROM ${TABLE_UPLOADS} WHERE account_key = ?`,
      [accountKey]);
  }

  /** 记录一次失败（attempts 自增）；保留 remotePath 与 checksum 要求，展示原因用本次真实原因 */
  static async recordFailure(accountKey: string, uri: string, displayName: string,
    reasonKind: number, remotePath: string, error: string,
    requireChecksum: boolean = false, dropChecksumRequirement: boolean = false): Promise<void> {
    const attempts: number = await PhotoBackupRepository.failureAttempts(accountKey, uri);
    const prior: PhotoFailureMeta = await PhotoBackupRepository.existingFailureMeta(accountKey, uri);
    const finalRemotePath: string = remotePath.length > 0 ? remotePath : prior.remotePath;
    const finalRequireChecksum: boolean = dropChecksumRequirement ? false
      : (prior.requireChecksum || requireChecksum ||
        BackupFailureClassifier.requiresChecksum(reasonKind));
    await PhotoBackupRepository.requireStore().executeSql(
      `INSERT OR REPLACE INTO ${TABLE_FAILURES}
       (account_key, uri, display_name, last_error, reason_kind, remote_path,
        require_checksum, attempts, failed_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [accountKey, uri, displayName, error, reasonKind, finalRemotePath,
        finalRequireChecksum ? 1 : 0, attempts + 1, Date.now()]);
  }

  /** 清除单个失败项 */
  static async clearFailure(accountKey: string, uri: string): Promise<void> {
    await PhotoBackupRepository.requireStore().executeSql(
      `DELETE FROM ${TABLE_FAILURES} WHERE account_key = ? AND uri = ?`,
      [accountKey, uri]);
  }

  /** 列出账号全部失败项 */
  static async listFailures(accountKey: string): Promise<PhotoBackupFailure[]> {
    const resultSet: relationalStore.ResultSet =
      await PhotoBackupRepository.requireStore().querySql(
        `SELECT uri, display_name, last_error, reason_kind, remote_path, require_checksum,
                attempts, failed_at
         FROM ${TABLE_FAILURES} WHERE account_key = ? ORDER BY failed_at ASC`,
        [accountKey]);
    const failures: PhotoBackupFailure[] = [];
    try {
      if (resultSet.goToFirstRow()) {
        do {
          const failure: PhotoBackupFailure = new PhotoBackupFailure();
          failure.uri = resultSet.getString(resultSet.getColumnIndex('uri'));
          failure.displayName = resultSet.getString(resultSet.getColumnIndex('display_name'));
          failure.lastError = resultSet.getString(resultSet.getColumnIndex('last_error'));
          failure.reasonKind = resultSet.getLong(resultSet.getColumnIndex('reason_kind'));
          failure.remotePath = resultSet.getString(resultSet.getColumnIndex('remote_path'));
          failure.requireChecksum =
            resultSet.getLong(resultSet.getColumnIndex('require_checksum')) === 1;
          failure.attempts = resultSet.getLong(resultSet.getColumnIndex('attempts'));
          failure.failedAt = resultSet.getLong(resultSet.getColumnIndex('failed_at'));
          failures.push(failure);
        } while (resultSet.goToNextRow());
      }
    } finally {
      resultSet.close();
    }
    return failures;
  }

  /** 忽略单个失败项：后续备份不再尝试该媒体，并从失败列表移除 */
  static async ignoreFailure(accountKey: string, uri: string): Promise<void> {
    await PhotoBackupRepository.requireStore().executeSql(
      `INSERT OR REPLACE INTO ${TABLE_IGNORED} (account_key, uri, ignored_at) VALUES (?, ?, ?)`,
      [accountKey, uri, Date.now()]);
    await PhotoBackupRepository.clearFailure(accountKey, uri);
  }

  /** 列出账号已忽略的媒体 URI */
  static async listIgnoredUris(accountKey: string): Promise<Set<string>> {
    const resultSet: relationalStore.ResultSet =
      await PhotoBackupRepository.requireStore().querySql(
        `SELECT uri FROM ${TABLE_IGNORED} WHERE account_key = ?`,
        [accountKey]);
    const uris: Set<string> = new Set<string>();
    try {
      if (resultSet.goToFirstRow()) {
        do {
          uris.add(resultSet.getString(resultSet.getColumnIndex('uri')));
        } while (resultSet.goToNextRow());
      }
    } finally {
      resultSet.close();
    }
    return uris;
  }

  /** 清空账号已忽略项 */
  static async clearIgnored(accountKey: string): Promise<void> {
    try {
      await PhotoBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_IGNORED} WHERE account_key = ?`, [accountKey]);
    } catch (error) {
      return;
    }
  }

  /** 账号失败项数量 */
  static async countFailures(accountKey: string): Promise<number> {
    return await PhotoBackupRepository.countOf(
      `SELECT COUNT(*) AS ${COLUMN_COUNT} FROM ${TABLE_FAILURES} WHERE account_key = ?`,
      [accountKey]);
  }

  /** 清空账号失败项 */
  static async clearFailures(accountKey: string): Promise<void> {
    try {
      await PhotoBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_FAILURES} WHERE account_key = ?`, [accountKey]);
    } catch (error) {
      return;
    }
  }

  /** 查询单条失败项已尝试次数 */
  private static async failureAttempts(accountKey: string, uri: string): Promise<number> {
    const resultSet: relationalStore.ResultSet =
      await PhotoBackupRepository.requireStore().querySql(
        `SELECT attempts FROM ${TABLE_FAILURES} WHERE account_key = ? AND uri = ?`,
        [accountKey, uri]);
    try {
      if (!resultSet.goToFirstRow()) {
        return 0;
      }
      return resultSet.getLong(resultSet.getColumnIndex('attempts'));
    } finally {
      resultSet.close();
    }
  }

  /** 查询失败项已有元数据；查询失败返回空元数据，避免影响失败记录写入 */
  private static async existingFailureMeta(accountKey: string, uri: string): Promise<PhotoFailureMeta> {
    const meta: PhotoFailureMeta = new PhotoFailureMeta();
    try {
      const resultSet: relationalStore.ResultSet =
        await PhotoBackupRepository.requireStore().querySql(
          `SELECT remote_path, reason_kind, require_checksum FROM ${TABLE_FAILURES}
           WHERE account_key = ? AND uri = ?`,
          [accountKey, uri]);
      try {
        if (resultSet.goToFirstRow()) {
          meta.remotePath = resultSet.getString(resultSet.getColumnIndex('remote_path'));
          meta.reasonKind = resultSet.getLong(resultSet.getColumnIndex('reason_kind'));
          meta.requireChecksum =
            resultSet.getLong(resultSet.getColumnIndex('require_checksum')) === 1;
        }
      } finally {
        resultSet.close();
      }
    } catch (error) {
      // 查询失败时回退为空元数据，保证新失败仍可记录
    }
    return meta;
  }

  /** 账号 id 变化时迁移上传历史与失败项（UPDATE OR REPLACE 规避主键冲突） */
  static async renameAccount(previousKey: string, nextKey: string): Promise<void> {
    if (previousKey.length === 0 || nextKey.length === 0 || previousKey === nextKey) {
      return;
    }
    try {
      await PhotoBackupRepository.requireStore().executeSql(
        `UPDATE OR REPLACE ${TABLE_UPLOADS} SET account_key = ? WHERE account_key = ?`,
        [nextKey, previousKey]);
      await PhotoBackupRepository.requireStore().executeSql(
        `UPDATE OR REPLACE ${TABLE_FAILURES} SET account_key = ? WHERE account_key = ?`,
        [nextKey, previousKey]);
      await PhotoBackupRepository.requireStore().executeSql(
        `UPDATE OR REPLACE ${TABLE_IGNORED} SET account_key = ? WHERE account_key = ?`,
        [nextKey, previousKey]);
    } catch (error) {
      return;
    }
  }

  /** 清空账号上传历史与失败项 */
  static async clearAccount(accountKey: string): Promise<void> {
    try {
      await PhotoBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_UPLOADS} WHERE account_key = ?`, [accountKey]);
      await PhotoBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_FAILURES} WHERE account_key = ?`, [accountKey]);
      await PhotoBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_IGNORED} WHERE account_key = ?`, [accountKey]);
    } catch (error) {
      return;
    }
  }

  /** 关闭数据库 */
  static async close(): Promise<void> {
    if (PhotoBackupRepository.store !== null) {
      await PhotoBackupRepository.store.close();
      PhotoBackupRepository.store = null;
    }
  }
}
