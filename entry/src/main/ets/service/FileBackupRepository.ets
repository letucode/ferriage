/**
 * 文件备份上传历史仓库。
 * 记录每个账号/备份源/相对路径的文件签名，用于增量跳过。
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BackupFailureClassifier } from './BackupFailureClassifier';

const DB_NAME: string = 'file_backup.db';
const TABLE_UPLOADS: string = 'file_backup_uploads';
const TABLE_FAILURES: string = 'file_backup_failures';
const TABLE_IGNORED: string = 'file_backup_ignored';
const COLUMN_COUNT: string = 'item_count';

/** 文件备份失败项 */
export class FileBackupFailure {
  sourceUri: string = '';
  relativePath: string = '';
  lastError: string = '';
  reasonKind: number = 0;
  attempts: number = 0;
  failedAt: number = 0;
  /** 失败时已知的远端路径（用于重新校验；空串表示未知） */
  remotePath: string = '';
  /** 是否必须达到 checksum 等级才能清除（与展示原因解耦） */
  requireChecksum: boolean = false;

  /** 唯一键：源 URI + 相对路径 */
  key(): string {
    return `${this.sourceUri}\u0000${this.relativePath}`;
  }
}

/** 失败项已有元数据（用于保留 remote_path 与 checksum 要求） */
class FileFailureMeta {
  remotePath: string = '';
  reasonKind: number = 0;
  requireChecksum: boolean = false;
}

/** 文件备份上传历史仓库 */
export class FileBackupRepository {
  private static store: relationalStore.RdbStore | null = null;

  /** 打开数据库并建表 */
  static async open(context: common.Context): Promise<void> {
    if (FileBackupRepository.store !== null) {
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
        source_uri TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        remote_path TEXT NOT NULL DEFAULT '',
        size INTEGER NOT NULL DEFAULT 0,
        mtime INTEGER NOT NULL DEFAULT 0,
        verify_level INTEGER NOT NULL DEFAULT 0,
        verified_at INTEGER NOT NULL DEFAULT 0,
        uploaded_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, source_uri, relative_path)
      )`);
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
      `CREATE INDEX IF NOT EXISTS idx_file_backup_path
       ON ${TABLE_UPLOADS}(account_key, source_uri, relative_path)`);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_FAILURES} (
        account_key TEXT NOT NULL,
        source_uri TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        last_error TEXT NOT NULL DEFAULT '',
        reason_kind INTEGER NOT NULL DEFAULT 0,
        remote_path TEXT NOT NULL DEFAULT '',
        require_checksum INTEGER NOT NULL DEFAULT 0,
        attempts INTEGER NOT NULL DEFAULT 0,
        failed_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, source_uri, relative_path)
      )`);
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
        source_uri TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        ignored_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, source_uri, relative_path)
      )`);
    FileBackupRepository.store = store;
  }

  /** 获取已打开的数据库 */
  private static requireStore(): relationalStore.RdbStore {
    if (FileBackupRepository.store === null) {
      throw new Error('File backup database is not open');
    }
    return FileBackupRepository.store;
  }

  /** 查询单值数量 */
  private static async countOf(sql: string, args: relationalStore.ValueType[]): Promise<number> {
    const resultSet: relationalStore.ResultSet =
      await FileBackupRepository.requireStore().querySql(sql, args);
    try {
      if (!resultSet.goToFirstRow()) {
        return 0;
      }
      return resultSet.getLong(resultSet.getColumnIndex(COLUMN_COUNT));
    } finally {
      resultSet.close();
    }
  }

  /** 文件签名与目标路径是否已成功上传 */
  static async isUploaded(accountKey: string, sourceUri: string, relativePath: string,
    remotePath: string, size: number, mtime: number): Promise<boolean> {
    const count: number = await FileBackupRepository.countOf(
      `SELECT COUNT(*) AS ${COLUMN_COUNT} FROM ${TABLE_UPLOADS}
       WHERE account_key = ? AND source_uri = ? AND relative_path = ?
         AND remote_path = ? AND size = ? AND mtime = ?`,
      [accountKey, sourceUri, relativePath, remotePath, size, mtime]);
    return count > 0;
  }

  /** 查询该条目上次成功上传的远端路径；不存在返回空串 */
  static async findRemotePath(accountKey: string, sourceUri: string,
    relativePath: string): Promise<string> {
    const resultSet: relationalStore.ResultSet =
      await FileBackupRepository.requireStore().querySql(
        `SELECT remote_path FROM ${TABLE_UPLOADS}
         WHERE account_key = ? AND source_uri = ? AND relative_path = ?
         ORDER BY uploaded_at DESC LIMIT 1`,
        [accountKey, sourceUri, relativePath]);
    try {
      if (!resultSet.goToFirstRow()) {
        return '';
      }
      return resultSet.getString(resultSet.getColumnIndex('remote_path'));
    } finally {
      resultSet.close();
    }
  }

  /** 列出指定源已上传的相对路径（用于本地删除后的历史回收） */
  static async listUploadedPaths(accountKey: string, sourceUri: string): Promise<string[]> {
    const resultSet: relationalStore.ResultSet =
      await FileBackupRepository.requireStore().querySql(
        `SELECT relative_path FROM ${TABLE_UPLOADS}
         WHERE account_key = ? AND source_uri = ?`,
        [accountKey, sourceUri]);
    const paths: string[] = [];
    try {
      if (resultSet.goToFirstRow()) {
        do {
          paths.push(resultSet.getString(resultSet.getColumnIndex('relative_path')));
        } while (resultSet.goToNextRow());
      }
    } finally {
      resultSet.close();
    }
    return paths;
  }

  /** 删除单条上传历史 */
  static async clearUpload(accountKey: string, sourceUri: string,
    relativePath: string): Promise<void> {
    await FileBackupRepository.requireStore().executeSql(
      `DELETE FROM ${TABLE_UPLOADS}
       WHERE account_key = ? AND source_uri = ? AND relative_path = ?`,
      [accountKey, sourceUri, relativePath]);
  }

  /** 记录上传成功 */
  static async markUploaded(accountKey: string, sourceUri: string, relativePath: string,
    remotePath: string, size: number, mtime: number,
    verifyLevel: number = 0, verifiedAt: number = 0): Promise<void> {
    const values: relationalStore.ValuesBucket = {
      'account_key': accountKey,
      'source_uri': sourceUri,
      'relative_path': relativePath,
      'remote_path': remotePath,
      'size': size,
      'mtime': mtime,
      'verify_level': verifyLevel,
      'verified_at': verifiedAt,
      'uploaded_at': Date.now()
    };
    const insertTask: Promise<number> = FileBackupRepository.requireStore().insert(TABLE_UPLOADS,
      values, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    await insertTask;
  }

  /** 统计账号已上传文件数 */
  static async countUploaded(accountKey: string): Promise<number> {
    return await FileBackupRepository.countOf(
      `SELECT COUNT(*) AS ${COLUMN_COUNT} FROM ${TABLE_UPLOADS} WHERE account_key = ?`,
      [accountKey]);
  }

  /** 记录一次失败（attempts 自增）；保留旧 remotePath 与更强失败原因 */
  static async recordFailure(accountKey: string, sourceUri: string, relativePath: string,
    reasonKind: number, remotePath: string, error: string,
    requireChecksum: boolean = false, dropChecksumRequirement: boolean = false): Promise<void> {
    const attempts: number = await FileBackupRepository.failureAttempts(accountKey, sourceUri,
      relativePath);
    const prior: FileFailureMeta =
      await FileBackupRepository.existingFailureMeta(accountKey, sourceUri, relativePath);
    const finalRemotePath: string = remotePath.length > 0 ? remotePath : prior.remotePath;
    const finalRequireChecksum: boolean = dropChecksumRequirement ? false
      : (prior.requireChecksum || requireChecksum ||
        BackupFailureClassifier.requiresChecksum(reasonKind));
    await FileBackupRepository.requireStore().executeSql(
      `INSERT OR REPLACE INTO ${TABLE_FAILURES}
       (account_key, source_uri, relative_path, last_error, reason_kind, remote_path,
        require_checksum, attempts, failed_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [accountKey, sourceUri, relativePath, error, reasonKind, finalRemotePath,
        finalRequireChecksum ? 1 : 0, attempts + 1, Date.now()]);
  }

  /** 清除单个失败项 */
  static async clearFailure(accountKey: string, sourceUri: string,
    relativePath: string): Promise<void> {
    await FileBackupRepository.requireStore().executeSql(
      `DELETE FROM ${TABLE_FAILURES}
       WHERE account_key = ? AND source_uri = ? AND relative_path = ?`,
      [accountKey, sourceUri, relativePath]);
  }

  /** 列出账号全部失败项 */
  static async listFailures(accountKey: string): Promise<FileBackupFailure[]> {
    const resultSet: relationalStore.ResultSet =
      await FileBackupRepository.requireStore().querySql(
        `SELECT source_uri, relative_path, last_error, reason_kind, remote_path,
                require_checksum, attempts, failed_at
         FROM ${TABLE_FAILURES} WHERE account_key = ? ORDER BY failed_at ASC`,
        [accountKey]);
    const failures: FileBackupFailure[] = [];
    try {
      if (resultSet.goToFirstRow()) {
        do {
          const failure: FileBackupFailure = new FileBackupFailure();
          failure.sourceUri = resultSet.getString(resultSet.getColumnIndex('source_uri'));
          failure.relativePath = resultSet.getString(resultSet.getColumnIndex('relative_path'));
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

  /** 忽略单个失败项：后续备份不再尝试该文件，并从失败列表移除 */
  static async ignoreFailure(accountKey: string, sourceUri: string,
    relativePath: string): Promise<void> {
    await FileBackupRepository.requireStore().executeSql(
      `INSERT OR REPLACE INTO ${TABLE_IGNORED}
       (account_key, source_uri, relative_path, ignored_at) VALUES (?, ?, ?, ?)`,
      [accountKey, sourceUri, relativePath, Date.now()]);
    await FileBackupRepository.clearFailure(accountKey, sourceUri, relativePath);
  }

  /** 列出账号已忽略的文件键（sourceUri\0relativePath） */
  static async listIgnoredKeys(accountKey: string): Promise<Set<string>> {
    const resultSet: relationalStore.ResultSet =
      await FileBackupRepository.requireStore().querySql(
        `SELECT source_uri, relative_path FROM ${TABLE_IGNORED} WHERE account_key = ?`,
        [accountKey]);
    const keys: Set<string> = new Set<string>();
    try {
      if (resultSet.goToFirstRow()) {
        do {
          const sourceUri: string = resultSet.getString(resultSet.getColumnIndex('source_uri'));
          const relativePath: string =
            resultSet.getString(resultSet.getColumnIndex('relative_path'));
          keys.add(`${sourceUri}\u0000${relativePath}`);
        } while (resultSet.goToNextRow());
      }
    } finally {
      resultSet.close();
    }
    return keys;
  }

  /** 清空账号已忽略项 */
  static async clearIgnored(accountKey: string): Promise<void> {
    try {
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_IGNORED} WHERE account_key = ?`, [accountKey]);
    } catch (error) {
      return;
    }
  }

  /** 账号失败项数量 */
  static async countFailures(accountKey: string): Promise<number> {
    return await FileBackupRepository.countOf(
      `SELECT COUNT(*) AS ${COLUMN_COUNT} FROM ${TABLE_FAILURES} WHERE account_key = ?`,
      [accountKey]);
  }

  /** 清空账号失败项 */
  static async clearFailures(accountKey: string): Promise<void> {
    try {
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_FAILURES} WHERE account_key = ?`, [accountKey]);
    } catch (error) {
      return;
    }
  }

  /** 清空指定备份源的失败项与忽略项（移除源后调用） */
  static async clearFailuresForSource(accountKey: string, sourceUri: string): Promise<void> {
    try {
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_FAILURES} WHERE account_key = ? AND source_uri = ?`,
        [accountKey, sourceUri]);
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_IGNORED} WHERE account_key = ? AND source_uri = ?`,
        [accountKey, sourceUri]);
    } catch (error) {
      return;
    }
  }

  /** 清空指定备份源的上传历史（移除源后调用，避免历史计数虚高与残留） */
  static async clearSourceHistory(accountKey: string, sourceUri: string): Promise<void> {
    try {
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_UPLOADS} WHERE account_key = ? AND source_uri = ?`,
        [accountKey, sourceUri]);
    } catch (error) {
      return;
    }
  }

  /** 查询单条失败项已尝试次数 */
  private static async failureAttempts(accountKey: string, sourceUri: string,
    relativePath: string): Promise<number> {
    const resultSet: relationalStore.ResultSet =
      await FileBackupRepository.requireStore().querySql(
        `SELECT attempts FROM ${TABLE_FAILURES}
         WHERE account_key = ? AND source_uri = ? AND relative_path = ?`,
        [accountKey, sourceUri, relativePath]);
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
  private static async existingFailureMeta(accountKey: string, sourceUri: string,
    relativePath: string): Promise<FileFailureMeta> {
    const meta: FileFailureMeta = new FileFailureMeta();
    try {
      const resultSet: relationalStore.ResultSet =
        await FileBackupRepository.requireStore().querySql(
          `SELECT remote_path, reason_kind, require_checksum FROM ${TABLE_FAILURES}
           WHERE account_key = ? AND source_uri = ? AND relative_path = ?`,
          [accountKey, sourceUri, relativePath]);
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
      await FileBackupRepository.requireStore().executeSql(
        `UPDATE OR REPLACE ${TABLE_UPLOADS} SET account_key = ? WHERE account_key = ?`,
        [nextKey, previousKey]);
      await FileBackupRepository.requireStore().executeSql(
        `UPDATE OR REPLACE ${TABLE_FAILURES} SET account_key = ? WHERE account_key = ?`,
        [nextKey, previousKey]);
      await FileBackupRepository.requireStore().executeSql(
        `UPDATE OR REPLACE ${TABLE_IGNORED} SET account_key = ? WHERE account_key = ?`,
        [nextKey, previousKey]);
    } catch (error) {
      return;
    }
  }

  /** 清空账号上传历史与失败项 */
  static async clearAccount(accountKey: string): Promise<void> {
    try {
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_UPLOADS} WHERE account_key = ?`, [accountKey]);
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_FAILURES} WHERE account_key = ?`, [accountKey]);
      await FileBackupRepository.requireStore().executeSql(
        `DELETE FROM ${TABLE_IGNORED} WHERE account_key = ?`, [accountKey]);
    } catch (error) {
      return;
    }
  }

  /** 关闭数据库 */
  static async close(): Promise<void> {
    if (FileBackupRepository.store !== null) {
      await FileBackupRepository.store.close();
      FileBackupRepository.store = null;
    }
  }
}
