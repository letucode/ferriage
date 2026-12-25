/**
 * 文件与媒体共享元数据仓库。
 * 使用 RDB 保存目录/收藏/媒体条目，文件页与媒体页共用同一份本地数据。
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { CloudFile, createEmptyCloudFile } from '../model/Models';
import { MediaItem, createEmptyMediaItem, effectiveMediaDate } from '../model/MediaItem';
import { MediaScope } from '../model/MediaScope';

const DB_NAME: string = 'media_metadata.db';
const TABLE_ITEMS: string = 'metadata_items';
const TABLE_DIR: string = 'directory_state';
const TABLE_MEDIA: string = 'media_sync_state';
const TABLE_PREVIEW_FAIL: string = 'preview_failures';

/** 媒体同步状态 */
export interface MediaSyncState {
  accountKey: string;
  mediaPath: string;
  headSyncedAt: number;
  latestMs: number;
  serverCursorMs: number;
  serverHasMore: boolean;
  backfillCursorMs: number;
  backfillOffset: number;
  backfillDoneAt: number;
}

/** 媒体月份 */
export interface MediaMonthEntry {
  yearMonth: string;
  count: number;
  newestMs: number;
}

/** 媒体页写入结果 */
export interface MediaCommitResult {
  inserted: number;
  updated: number;
}

/** 目录同步结果 */
export interface MetadataSyncResult {
  inserted: number;
  updated: number;
  deleted: number;
}

/** 浏览筛选候选计算用的轻量文件行 */
export interface FacetRow {
  path: string;
  parentPath: string;
  name: string;
  mimeType: string;
  modifiedMs: number;
  ownerId: string;
  ownerName: string;
  favorite: boolean;
}

/** 媒体/相册筛选候选用的轻量行 */
export interface MediaFacetRow {
  path: string;
  parentPath: string;
  name: string;
  mimeType: string;
  mediaMs: number;
  ownerId: string;
  ownerName: string;
}

/** 共享元数据仓库 */
export class MetadataRepository {
  private static store: relationalStore.RdbStore | null = null;
  private static writeQueue: Promise<void> = Promise.resolve();

  /** 打开数据库并建表 */
  static async open(context: common.Context): Promise<void> {
    if (MetadataRepository.store !== null) {
      return;
    }
    const config: relationalStore.StoreConfig = {
      name: DB_NAME,
      securityLevel: relationalStore.SecurityLevel.S1
    };
    const store: relationalStore.RdbStore = await relationalStore.getRdbStore(context, config);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_ITEMS} (
        account_key TEXT NOT NULL,
        path TEXT NOT NULL,
        parent_path TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '',
        is_dir INTEGER NOT NULL DEFAULT 0,
        size INTEGER NOT NULL DEFAULT 0,
        mime_type TEXT NOT NULL DEFAULT '',
        modified_ms INTEGER NOT NULL DEFAULT 0,
        created_ms INTEGER NOT NULL DEFAULT 0,
        etag TEXT NOT NULL DEFAULT '',
        file_id TEXT NOT NULL DEFAULT '',
        favorite INTEGER NOT NULL DEFAULT 0,
        permissions TEXT NOT NULL DEFAULT '',
        has_preview INTEGER NOT NULL DEFAULT 0,
        shared INTEGER NOT NULL DEFAULT 0,
        mount_type TEXT NOT NULL DEFAULT '',
        owner_id TEXT NOT NULL DEFAULT '',
        owner_name TEXT NOT NULL DEFAULT '',
        share_types TEXT NOT NULL DEFAULT '',
        is_encrypted INTEGER NOT NULL DEFAULT 0,
        is_share_mount INTEGER NOT NULL DEFAULT 0,
        is_mounted INTEGER NOT NULL DEFAULT 0,
        is_media INTEGER NOT NULL DEFAULT 0,
        media_kind TEXT NOT NULL DEFAULT '',
        width INTEGER NOT NULL DEFAULT 0,
        height INTEGER NOT NULL DEFAULT 0,
        last_seen_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, path)
      )`);
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_metadata_dir
       ON ${TABLE_ITEMS}(account_key, parent_path, name)`);
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_metadata_media
       ON ${TABLE_ITEMS}(account_key, is_media, modified_ms DESC)`);
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_metadata_favorite
       ON ${TABLE_ITEMS}(account_key, favorite, modified_ms DESC)`);
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_metadata_fileid
       ON ${TABLE_ITEMS}(account_key, file_id)`);
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_metadata_mtime
       ON ${TABLE_ITEMS}(account_key, modified_ms)`);
    await store.executeSql(
      `CREATE INDEX IF NOT EXISTS idx_metadata_owner
       ON ${TABLE_ITEMS}(account_key, owner_id)`);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_DIR} (
        account_key TEXT NOT NULL,
        path TEXT NOT NULL,
        synced_at INTEGER NOT NULL DEFAULT 0,
        complete INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, path)
      )`);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_MEDIA} (
        account_key TEXT NOT NULL,
        media_path TEXT NOT NULL,
        head_synced_at INTEGER NOT NULL DEFAULT 0,
        latest_ms INTEGER NOT NULL DEFAULT 0,
        server_cursor_ms INTEGER NOT NULL DEFAULT 0,
        server_has_more INTEGER NOT NULL DEFAULT 0,
        backfill_cursor_ms INTEGER NOT NULL DEFAULT 0,
        backfill_offset INTEGER NOT NULL DEFAULT 0,
        backfill_done_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, media_path)
      )`);
    await store.executeSql(
      `CREATE TABLE IF NOT EXISTS ${TABLE_PREVIEW_FAIL} (
        account_key TEXT NOT NULL,
        cache_key TEXT NOT NULL,
        failed_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(account_key, cache_key)
      )`);
    MetadataRepository.store = store;
  }

  /** 关闭数据库 */
  static async close(): Promise<void> {
    if (MetadataRepository.store !== null) {
      await MetadataRepository.store.close();
      MetadataRepository.store = null;
    }
  }

  /** 获取已打开的数据库 */
  private static requireStore(): relationalStore.RdbStore {
    if (MetadataRepository.store === null) {
      throw new Error('Metadata database is not open');
    }
    return MetadataRepository.store;
  }

  /** 串行执行写操作 */
  private static async withWrite<T>(work: () => Promise<T>): Promise<T> {
    const previous: Promise<void> = MetadataRepository.writeQueue;
    let release: () => void = () => {};
    MetadataRepository.writeQueue = new Promise<void>((resolve: () => void): void => {
      release = resolve;
    });
    await previous;
    try {
      return await work();
    } finally {
      release();
    }
  }

  /** 事务包装 */
  private static async transaction(work: () => Promise<void>): Promise<void> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    store.beginTransaction();
    try {
      await work();
      store.commit();
    } catch (error) {
      try {
        store.rollBack();
      } catch (rollbackError) {
        // 回滚失败时仍抛出原始错误
      }
      if (error instanceof Error) {
        throw error;
      }
      throw new Error(`${error}`);
    }
  }

  /** 相对父目录 */
  private static parentOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index > 0 ? path.substring(0, index) : '';
  }

  /** MIME 是否为媒体 */
  private static isMediaMime(mime: string): boolean {
    const lower: string = mime.toLowerCase();
    return lower.startsWith('image/') || lower.startsWith('video/');
  }

  /** 媒体类型 */
  private static mediaKind(mime: string): string {
    const lower: string = mime.toLowerCase();
    if (lower.startsWith('video/')) {
      return 'video';
    }
    if (lower.startsWith('image/')) {
      return 'image';
    }
    return '';
  }

  /** 媒体 scope 前缀 */
  private static mediaPrefix(mediaPath: string): string {
    let value: string = mediaPath.trim();
    if (value.length === 0 || value === '/') {
      return '';
    }
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value.length > 0 ? `${value}/` : '';
  }

  /** 规范化媒体路径 */
  static normalizeMediaPath(mediaPath: string): string {
    let value: string = mediaPath.trim();
    if (value.length === 0 || value === '/') {
      return '/';
    }
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return `/${value}/`;
  }

  /** 从结果集读取字符串 */
  private static str(rs: relationalStore.ResultSet, column: string): string {
    return rs.getString(rs.getColumnIndex(column));
  }

  /** 从结果集读取数字 */
  private static num(rs: relationalStore.ResultSet, column: string): number {
    return rs.getLong(rs.getColumnIndex(column));
  }

  /** 从结果集读取布尔值 */
  private static bool(rs: relationalStore.ResultSet, column: string): boolean {
    return rs.getLong(rs.getColumnIndex(column)) === 1;
  }

  /** 结果集转换为 CloudFile */
  private static fileOf(rs: relationalStore.ResultSet): CloudFile {
    const file: CloudFile = createEmptyCloudFile();
    file.path = MetadataRepository.str(rs, 'path');
    file.name = MetadataRepository.str(rs, 'name');
    file.isDir = MetadataRepository.bool(rs, 'is_dir');
    file.size = MetadataRepository.num(rs, 'size');
    file.mimeType = MetadataRepository.str(rs, 'mime_type');
    file.modifiedAt = MetadataRepository.num(rs, 'modified_ms');
    file.createdAt = MetadataRepository.num(rs, 'created_ms');
    file.etag = MetadataRepository.str(rs, 'etag');
    file.fileId = MetadataRepository.str(rs, 'file_id');
    file.favorite = MetadataRepository.bool(rs, 'favorite');
    file.permissions = MetadataRepository.str(rs, 'permissions');
    file.hasPreview = MetadataRepository.bool(rs, 'has_preview');
    file.shared = MetadataRepository.bool(rs, 'shared');
    file.mountType = MetadataRepository.str(rs, 'mount_type');
    file.ownerId = MetadataRepository.str(rs, 'owner_id');
    file.ownerDisplayName = MetadataRepository.str(rs, 'owner_name');
    file.shareTypes = MetadataRepository.str(rs, 'share_types');
    file.isEncrypted = MetadataRepository.bool(rs, 'is_encrypted');
    file.isShareMount = MetadataRepository.bool(rs, 'is_share_mount');
    file.isMounted = MetadataRepository.bool(rs, 'is_mounted');
    file.hrefPath = file.path;
    return file;
  }

  /** 结果集转换为 MediaItem */
  private static mediaOf(rs: relationalStore.ResultSet): MediaItem {
    const item: MediaItem = createEmptyMediaItem();
    item.path = MetadataRepository.str(rs, 'path');
    item.name = MetadataRepository.str(rs, 'name');
    item.mimeType = MetadataRepository.str(rs, 'mime_type');
    item.size = MetadataRepository.num(rs, 'size');
    item.modifiedAt = MetadataRepository.num(rs, 'modified_ms');
    item.createdAt = MetadataRepository.num(rs, 'created_ms');
    item.etag = MetadataRepository.str(rs, 'etag');
    item.permissions = MetadataRepository.str(rs, 'permissions');
    item.mountType = MetadataRepository.str(rs, 'mount_type');
    item.isEncrypted = MetadataRepository.bool(rs, 'is_encrypted');
    item.fileId = MetadataRepository.str(rs, 'file_id');
    item.favorite = MetadataRepository.bool(rs, 'favorite');
    item.ownerId = MetadataRepository.str(rs, 'owner_id');
    item.ownerDisplayName = MetadataRepository.str(rs, 'owner_name');
    item.hasPreview = MetadataRepository.bool(rs, 'has_preview');
    item.isVideo = MetadataRepository.str(rs, 'media_kind') === 'video';
    item.isLivePhoto = MetadataRepository.str(rs, 'media_kind') === 'live';
    item.width = MetadataRepository.num(rs, 'width');
    item.height = MetadataRepository.num(rs, 'height');
    return item;
  }

  /** CloudFile 转为数据库值 */
  private static valuesOf(accountKey: string, file: CloudFile,
    includeDimensions: boolean = true): relationalStore.ValuesBucket {
    const values: relationalStore.ValuesBucket = {
      'account_key': accountKey,
      'path': file.path,
      'parent_path': MetadataRepository.parentOf(file.path),
      'name': file.name,
      'is_dir': file.isDir ? 1 : 0,
      'size': file.size,
      'mime_type': file.mimeType,
      'modified_ms': file.modifiedAt,
      'created_ms': file.createdAt,
      'etag': file.etag,
      'file_id': file.fileId,
      'favorite': file.favorite ? 1 : 0,
      'permissions': file.permissions,
      'has_preview': file.hasPreview ? 1 : 0,
      'shared': file.shared ? 1 : 0,
      'mount_type': file.mountType,
      'owner_id': file.ownerId,
      'owner_name': file.ownerDisplayName,
      'share_types': file.shareTypes,
      'is_share_mount': file.isShareMount ? 1 : 0,
      'is_mounted': file.isMounted ? 1 : 0,
      'is_media': MetadataRepository.isMediaMime(file.mimeType) ? 1 : 0,
      'media_kind': MetadataRepository.mediaKind(file.mimeType),
      'last_seen_at': Date.now()
    };
    if (file.isEncrypted) {
      values['is_encrypted'] = 1;
    }
    if (includeDimensions) {
      values['width'] = 0;
      values['height'] = 0;
    }
    return values;
  }

  /** 媒体条目转为数据库值 */
  private static mediaValues(accountKey: string, item: MediaItem): relationalStore.ValuesBucket {
    const file: CloudFile = createEmptyCloudFile();
    file.path = item.path;
    file.name = item.name;
    file.mimeType = item.mimeType;
    file.size = item.size;
    file.modifiedAt = item.modifiedAt;
    file.createdAt = item.createdAt;
    file.etag = item.etag;
    file.permissions = item.permissions;
    file.mountType = item.mountType;
    file.isEncrypted = item.isEncrypted;
    file.fileId = item.fileId;
    file.favorite = item.favorite;
    file.hasPreview = item.hasPreview;
    const values: relationalStore.ValuesBucket = MetadataRepository.valuesOf(accountKey, file);
    values['width'] = item.width;
    values['height'] = item.height;
    values['is_media'] = 1;
    values['media_kind'] = item.isVideo ? 'video' : 'image';
    values['owner_id'] = item.ownerId;
    values['owner_name'] = item.ownerDisplayName;
    return values;
  }

  /** 插入或更新一条媒体；存在时只更新媒体相关列，避免清空权限/挂载标记 */
  private static async upsertMedia(store: relationalStore.RdbStore, accountKey: string,
    item: MediaItem): Promise<void> {
    const narrow: relationalStore.ValuesBucket = {
      'size': item.size,
      'mime_type': item.mimeType,
      'modified_ms': item.modifiedAt,
      'created_ms': item.createdAt,
      'etag': item.etag,
      'file_id': item.fileId,
      'favorite': item.favorite ? 1 : 0,
      'has_preview': item.hasPreview ? 1 : 0,
      'is_media': 1,
      'media_kind': item.isVideo ? 'video' : 'image',
      'width': item.width,
      'height': item.height,
      'last_seen_at': Date.now()
    };
    if (item.ownerId.length > 0) {
      narrow['owner_id'] = item.ownerId;
    }
    if (item.ownerDisplayName.length > 0) {
      narrow['owner_name'] = item.ownerDisplayName;
    }
    if (item.mountType.length > 0) {
      narrow['mount_type'] = item.mountType;
    }
    if (item.permissions.length > 0) {
      narrow['permissions'] = item.permissions;
    }
    if (item.isEncrypted) {
      narrow['is_encrypted'] = 1;
    }
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('path', item.path);
    const updated: number = await store.update(narrow, predicates);
    if (updated === 0) {
      const insertTask: Promise<number> = store.insert(TABLE_ITEMS,
        MetadataRepository.mediaValues(accountKey, item),
        relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      await insertTask;
    }
  }

  /** 插入或更新一条文件；存在时保留媒体宽高，避免目录同步清空瀑布流尺寸 */
  private static async upsertFile(store: relationalStore.RdbStore, accountKey: string,
    file: CloudFile): Promise<void> {
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('path', file.path);
    const updated: number = await store.update(
      MetadataRepository.valuesOf(accountKey, file, false), predicates);
    if (updated === 0) {
      const insertTask: Promise<number> = store.insert(TABLE_ITEMS,
        MetadataRepository.valuesOf(accountKey, file, true),
        relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      await insertTask;
    }
  }

  /** 读取目录下的本地条目 */
  static async loadDirectory(accountKey: string, path: string): Promise<CloudFile[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('parent_path', path);
    predicates.orderByAsc('is_dir');
    predicates.orderByAsc('name');
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['path', 'name', 'is_dir', 'size', 'mime_type', 'modified_ms', 'created_ms', 'etag',
        'file_id', 'favorite', 'permissions', 'has_preview', 'shared', 'mount_type',
        'owner_id', 'owner_name', 'share_types', 'is_encrypted', 'is_share_mount', 'is_mounted']);
    const result: CloudFile[] = [];
    try {
      while (rs.goToNextRow()) {
        result.push(MetadataRepository.fileOf(rs));
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 读取筛选候选用的轻量文件行 */
  static async loadFacetRows(accountKey: string, scopeRoots: string[],
    favoritesOnly: boolean): Promise<FacetRow[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('is_dir', 0);
    if (favoritesOnly) {
      predicates.equalTo('favorite', 1);
    }
    const roots: string[] = MediaScope.normalize(scopeRoots);
    if (roots.length > 0) {
      predicates.beginWrap();
      for (let index = 0; index < roots.length; index++) {
        if (index > 0) {
          predicates.or();
        }
        const prefix: string = roots[index].length > 0 ? `${roots[index]}/` : '';
        predicates.greaterThanOrEqualTo('path', prefix);
        predicates.and();
        predicates.lessThan('path', `${prefix}\uFFFF`);
      }
      predicates.endWrap();
    }
    predicates.orderByDesc('modified_ms');
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['path', 'parent_path', 'name', 'mime_type', 'modified_ms', 'owner_id', 'owner_name',
        'favorite']);
    const result: FacetRow[] = [];
    try {
      while (rs.goToNextRow()) {
        result.push({
          path: MetadataRepository.str(rs, 'path'),
          parentPath: MetadataRepository.str(rs, 'parent_path'),
          name: MetadataRepository.str(rs, 'name'),
          mimeType: MetadataRepository.str(rs, 'mime_type'),
          modifiedMs: MetadataRepository.num(rs, 'modified_ms'),
          ownerId: MetadataRepository.str(rs, 'owner_id'),
          ownerName: MetadataRepository.str(rs, 'owner_name'),
          favorite: MetadataRepository.bool(rs, 'favorite')
        });
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 读取媒体/相册筛选候选行 */
  static async loadMediaFacetRows(accountKey: string, scopeRoots: string[]): Promise<MediaFacetRow[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('is_media', 1);
    const roots: string[] = MediaScope.normalize(scopeRoots);
    if (roots.length > 0) {
      predicates.beginWrap();
      for (let index = 0; index < roots.length; index++) {
        if (index > 0) {
          predicates.or();
        }
        const prefix: string = roots[index].length > 0 ? `${roots[index]}/` : '';
        predicates.greaterThanOrEqualTo('path', prefix);
        predicates.and();
        predicates.lessThan('path', `${prefix}\uFFFF`);
      }
      predicates.endWrap();
    }
    predicates.orderByDesc('modified_ms');
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['path', 'parent_path', 'name', 'mime_type', 'created_ms', 'modified_ms', 'owner_id',
        'owner_name']);
    const result: MediaFacetRow[] = [];
    try {
      while (rs.goToNextRow()) {
        const createdMs: number = MetadataRepository.num(rs, 'created_ms');
        const modifiedMs: number = MetadataRepository.num(rs, 'modified_ms');
        result.push({
          path: MetadataRepository.str(rs, 'path'),
          parentPath: MetadataRepository.str(rs, 'parent_path'),
          name: MetadataRepository.str(rs, 'name'),
          mimeType: MetadataRepository.str(rs, 'mime_type'),
          mediaMs: effectiveMediaDate(createdMs, modifiedMs),
          ownerId: MetadataRepository.str(rs, 'owner_id'),
          ownerName: MetadataRepository.str(rs, 'owner_name')
        });
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 目录最近同步时间是否仍新鲜 */
  static async isDirectoryFresh(accountKey: string, path: string, maxAgeMs: number): Promise<boolean> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_DIR);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('path', path);
    const rs: relationalStore.ResultSet = await store.query(predicates, ['synced_at']);
    try {
      if (!rs.goToNextRow()) {
        return false;
      }
      const syncedAt: number = MetadataRepository.num(rs, 'synced_at');
      return syncedAt > 0 && Date.now() - syncedAt <= maxAgeMs;
    } finally {
      rs.close();
    }
  }

  /** 读取收藏条目 */
  static async loadFavorites(accountKey: string): Promise<CloudFile[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('favorite', 1);
    predicates.orderByDesc('modified_ms');
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['path', 'name', 'is_dir', 'size', 'mime_type', 'modified_ms', 'created_ms', 'etag',
        'file_id', 'favorite', 'permissions', 'has_preview', 'shared', 'mount_type',
        'owner_id', 'owner_name', 'share_types', 'is_encrypted', 'is_share_mount', 'is_mounted']);
    const result: CloudFile[] = [];
    try {
      while (rs.goToNextRow()) {
        result.push(MetadataRepository.fileOf(rs));
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 读取媒体条目；空路径数组表示整个账号 */
  static async loadMedia(accountKey: string, mediaPaths: string[], limit: number,
    ownerOnly: boolean = false, ownerId: string = ''): Promise<MediaItem[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('is_media', 1);
    if (ownerOnly && ownerId.length > 0) {
      predicates.equalTo('owner_id', ownerId);
    }
    const paths: string[] = MediaScope.normalize(mediaPaths);
    if (paths.length > 0) {
      predicates.beginWrap();
      for (let index = 0; index < paths.length; index++) {
        if (index > 0) {
          predicates.or();
        }
        // 用路径范围代替 LIKE，避免文件夹名中的 % / _ 被当作通配符
        const prefix: string = MetadataRepository.mediaPrefix(paths[index]);
        predicates.greaterThanOrEqualTo('path', prefix);
        predicates.and();
        predicates.lessThan('path', `${prefix}\uFFFF`);
      }
      predicates.endWrap();
    }
    predicates.orderByDesc('modified_ms');
    predicates.orderByDesc('name');
    predicates.limitAs(Math.max(1, limit));
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['path', 'name', 'mime_type', 'size', 'modified_ms', 'created_ms', 'etag', 'file_id',
        'favorite', 'permissions', 'mount_type', 'owner_id', 'owner_name', 'has_preview',
        'media_kind', 'is_encrypted', 'width', 'height']);
    const result: MediaItem[] = [];
    try {
      while (rs.goToNextRow()) {
        result.push(MetadataRepository.mediaOf(rs));
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 读取媒体月份 */
  static async loadMediaMonths(accountKey: string, mediaPaths: string[]): Promise<MediaMonthEntry[]> {
    const items: MediaItem[] = await MetadataRepository.loadMedia(accountKey, mediaPaths, 100000);
    const result: MediaMonthEntry[] = [];
    const indexes: Map<string, number> = new Map();
    for (let index = 0; index < items.length; index++) {
      const date: Date = new Date(items[index].modifiedAt > 0 ? items[index].modifiedAt : 0);
      const key: string = `${date.getFullYear()}-${date.getMonth() + 1}`;
      const existing: number | undefined = indexes.get(key);
      if (existing === undefined) {
        indexes.set(key, result.length);
        result.push({
          yearMonth: `${date.getFullYear()}-${date.getMonth() + 1}`,
          count: 1,
          newestMs: items[index].modifiedAt
        });
      } else {
        result[existing].count = result[existing].count + 1;
      }
    }
    return result;
  }

  /** 同步目录；完整结果才删除本地缺失项 */
  static async syncDirectory(accountKey: string, path: string, files: CloudFile[],
    complete: boolean): Promise<MetadataSyncResult> {
    return MetadataRepository.withWrite(async (): Promise<MetadataSyncResult> => {
      const result: MetadataSyncResult = { inserted: 0, updated: 0, deleted: 0 };
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const incoming: Set<string> = new Set();
      await MetadataRepository.transaction(async (): Promise<void> => {
        for (let index = 0; index < files.length; index++) {
          incoming.add(files[index].path);
          await MetadataRepository.upsertFile(store, accountKey, files[index]);
        }
        if (complete) {
          const local: CloudFile[] = await MetadataRepository.loadDirectory(accountKey, path);
          for (let index = 0; index < local.length; index++) {
            if (!incoming.has(local[index].path)) {
              const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
              predicates.equalTo('account_key', accountKey);
              predicates.equalTo('path', local[index].path);
              await store.delete(predicates);
              result.deleted = result.deleted + 1;
            }
          }
        }
        const dirValues: relationalStore.ValuesBucket = {
          'account_key': accountKey,
          'path': path,
          'synced_at': Date.now(),
          'complete': complete ? 1 : 0
        };
        const insertTask: Promise<number> = store.insert(TABLE_DIR, dirValues,
          relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
        await insertTask;
      });
      result.inserted = files.length;
      return result;
    });
  }

  /** 同步收藏列表 */
  static async syncFavorites(accountKey: string, files: CloudFile[]): Promise<MetadataSyncResult> {
    return MetadataRepository.withWrite(async (): Promise<MetadataSyncResult> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const incoming: Set<string> = new Set();
      for (let index = 0; index < files.length; index++) {
        incoming.add(files[index].path);
      }
      await MetadataRepository.transaction(async (): Promise<void> => {
        const previous: CloudFile[] = await MetadataRepository.loadFavorites(accountKey);
        for (let index = 0; index < previous.length; index++) {
          if (!incoming.has(previous[index].path)) {
            const values: relationalStore.ValuesBucket = { 'favorite': 0 };
            const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
            predicates.equalTo('account_key', accountKey);
            predicates.equalTo('path', previous[index].path);
            await store.update(values, predicates);
          }
        }
        for (let index = 0; index < files.length; index++) {
          files[index].favorite = true;
          await MetadataRepository.upsertFile(store, accountKey, files[index]);
        }
      });
      return { inserted: files.length, updated: 0, deleted: 0 };
    });
  }

  /** 批量写入文件 */
  static async upsertFiles(accountKey: string, files: CloudFile[]): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      await MetadataRepository.transaction(async (): Promise<void> => {
        for (let index = 0; index < files.length; index++) {
          await MetadataRepository.upsertFile(store, accountKey, files[index]);
        }
      });
    });
  }

  /** 更新收藏状态 */
  static async updateFavorite(accountKey: string, path: string, favorite: boolean): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const values: relationalStore.ValuesBucket = { 'favorite': favorite ? 1 : 0 };
      const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
      predicates.equalTo('account_key', accountKey);
      predicates.equalTo('path', path);
      await store.update(values, predicates);
    });
  }

  /** 删除路径及其子项 */
  static async deletePathTree(accountKey: string, path: string): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const rows: CloudFile[] = await MetadataRepository.loadTree(accountKey, path);
      await MetadataRepository.transaction(async (): Promise<void> => {
        for (let index = 0; index < rows.length; index++) {
          const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
          predicates.equalTo('account_key', accountKey);
          predicates.equalTo('path', rows[index].path);
          await store.delete(predicates);
        }
      });
    });
  }

  /** 移动/重命名路径树 */
  static async movePathTree(accountKey: string, from: string, to: string): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const rows: CloudFile[] = await MetadataRepository.loadTree(accountKey, from);
      await MetadataRepository.transaction(async (): Promise<void> => {
        for (let index = 0; index < rows.length; index++) {
          const oldPath: string = rows[index].path;
          const nextPath: string = oldPath === from ? to : `${to}${oldPath.substring(from.length)}`;
          const values: relationalStore.ValuesBucket = {
            'path': nextPath,
            'parent_path': MetadataRepository.parentOf(nextPath),
            'name': nextPath.substring(nextPath.lastIndexOf('/') + 1)
          };
          const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
          predicates.equalTo('account_key', accountKey);
          predicates.equalTo('path', oldPath);
          await store.update(values, predicates);
        }
      });
    });
  }

  /** 读取路径树 */
  private static async loadTree(accountKey: string, path: string): Promise<CloudFile[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_ITEMS);
    predicates.equalTo('account_key', accountKey);
    // 精确路径或子树；用范围比较避免路径中的 % / _ 触发 LIKE 通配符
    const childPrefix: string = `${path}/`;
    predicates.beginWrap().equalTo('path', path).or().beginWrap()
      .greaterThanOrEqualTo('path', childPrefix)
      .and()
      .lessThan('path', `${childPrefix}\uFFFF`)
      .endWrap().endWrap();
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['path', 'name', 'is_dir', 'size', 'mime_type', 'modified_ms', 'created_ms', 'etag',
        'file_id', 'favorite', 'permissions', 'has_preview', 'shared', 'mount_type',
        'owner_id', 'owner_name', 'share_types', 'is_encrypted', 'is_share_mount', 'is_mounted']);
    const result: CloudFile[] = [];
    try {
      while (rs.goToNextRow()) {
        result.push(MetadataRepository.fileOf(rs));
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 读取媒体同步状态 */
  static async loadMediaState(accountKey: string, mediaPath: string): Promise<MediaSyncState | null> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_MEDIA);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('media_path', mediaPath);
    const rs: relationalStore.ResultSet = await store.query(predicates,
      ['account_key', 'media_path', 'head_synced_at', 'latest_ms', 'server_cursor_ms',
        'server_has_more', 'backfill_cursor_ms', 'backfill_offset', 'backfill_done_at']);
    try {
      if (!rs.goToNextRow()) {
        return null;
      }
      return {
        accountKey: MetadataRepository.str(rs, 'account_key'),
        mediaPath: MetadataRepository.str(rs, 'media_path'),
        headSyncedAt: MetadataRepository.num(rs, 'head_synced_at'),
        latestMs: MetadataRepository.num(rs, 'latest_ms'),
        serverCursorMs: MetadataRepository.num(rs, 'server_cursor_ms'),
        serverHasMore: MetadataRepository.bool(rs, 'server_has_more'),
        backfillCursorMs: MetadataRepository.num(rs, 'backfill_cursor_ms'),
        backfillOffset: MetadataRepository.num(rs, 'backfill_offset'),
        backfillDoneAt: MetadataRepository.num(rs, 'backfill_done_at')
      };
    } finally {
      rs.close();
    }
  }

  /** 提交媒体页 */
  static async commitMediaPage(accountKey: string, mediaPath: string, items: MediaItem[],
    kind: string, cursorMs: number, hasMore: boolean, latestMs: number,
    syncedAt: number): Promise<MediaCommitResult> {
    return MetadataRepository.withWrite(async (): Promise<MediaCommitResult> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      await MetadataRepository.transaction(async (): Promise<void> => {
        for (let index = 0; index < items.length; index++) {
          await MetadataRepository.upsertMedia(store, accountKey, items[index]);
        }
        const state: MediaSyncState | null = await MetadataRepository.loadMediaState(accountKey, mediaPath);
        const previousLatest: number = state !== null ? state.latestMs : 0;
        const values: relationalStore.ValuesBucket = {
          'account_key': accountKey,
          'media_path': mediaPath,
          'head_synced_at': kind === 'head' ? syncedAt : (state !== null ? state.headSyncedAt : 0),
          // 只增不减，回填更早的媒体不应把“最新时间”写回过去
          'latest_ms': Math.max(previousLatest, latestMs),
          'server_cursor_ms': kind === 'older' ? cursorMs : (state !== null ? state.serverCursorMs : 0),
          'server_has_more': kind === 'head' || kind === 'older' ? (hasMore ? 1 : 0) :
            (state !== null && state.serverHasMore ? 1 : 0),
          'backfill_cursor_ms': kind === 'backfill' ? cursorMs :
            (state !== null ? state.backfillCursorMs : 0),
          'backfill_offset': state !== null ? state.backfillOffset : 0,
          'backfill_done_at': kind === 'backfill' && !hasMore ? syncedAt :
            (state !== null ? state.backfillDoneAt : 0)
        };
        const insertTask: Promise<number> = store.insert(TABLE_MEDIA, values,
          relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
        await insertTask;
      });
      return { inserted: items.length, updated: 0 };
    });
  }

  /** 账号 id 变化时迁移全部元数据行（事务内批量 UPDATE） */
  static async renameAccount(previousKey: string, nextKey: string): Promise<void> {
    if (previousKey.length === 0 || nextKey.length === 0 || previousKey === nextKey) {
      return;
    }
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      await MetadataRepository.transaction(async (): Promise<void> => {
        await store.executeSql(
          `UPDATE ${TABLE_ITEMS} SET account_key = ? WHERE account_key = ?`, [nextKey, previousKey]);
        await store.executeSql(
          `UPDATE ${TABLE_DIR} SET account_key = ? WHERE account_key = ?`, [nextKey, previousKey]);
        await store.executeSql(
          `UPDATE ${TABLE_MEDIA} SET account_key = ? WHERE account_key = ?`, [nextKey, previousKey]);
        await store.executeSql(
          `UPDATE ${TABLE_PREVIEW_FAIL} SET account_key = ? WHERE account_key = ?`, [nextKey, previousKey]);
      });
    });
  }

  /** 清空账号数据 */
  static async clearAccount(accountKey: string): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      await MetadataRepository.transaction(async (): Promise<void> => {
        const items = new relationalStore.RdbPredicates(TABLE_ITEMS);
        items.equalTo('account_key', accountKey);
        await store.delete(items);
        const dirs = new relationalStore.RdbPredicates(TABLE_DIR);
        dirs.equalTo('account_key', accountKey);
        await store.delete(dirs);
        const media = new relationalStore.RdbPredicates(TABLE_MEDIA);
        media.equalTo('account_key', accountKey);
        await store.delete(media);
        const failures = new relationalStore.RdbPredicates(TABLE_PREVIEW_FAIL);
        failures.equalTo('account_key', accountKey);
        await store.delete(failures);
      });
    });
  }

  /** 读取账号下仍在有效期内的预览失败 key */
  static async loadPreviewFailures(accountKey: string, maxAgeMs: number): Promise<string[]> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_PREVIEW_FAIL);
    predicates.equalTo('account_key', accountKey);
    const rs: relationalStore.ResultSet = await store.query(predicates, ['cache_key', 'failed_at']);
    const result: string[] = [];
    const cutoff: number = Date.now() - maxAgeMs;
    try {
      while (rs.goToNextRow()) {
        if (MetadataRepository.num(rs, 'failed_at') >= cutoff) {
          result.push(MetadataRepository.str(rs, 'cache_key'));
        }
      }
    } finally {
      rs.close();
    }
    return result;
  }

  /** 预览失败是否仍在有效期内 */
  static async isPreviewFailed(accountKey: string, cacheKey: string): Promise<boolean> {
    const store: relationalStore.RdbStore = MetadataRepository.requireStore();
    const predicates = new relationalStore.RdbPredicates(TABLE_PREVIEW_FAIL);
    predicates.equalTo('account_key', accountKey);
    predicates.equalTo('cache_key', cacheKey);
    const rs: relationalStore.ResultSet = await store.query(predicates, ['failed_at']);
    try {
      if (!rs.goToNextRow()) {
        return false;
      }
      const failedAt: number = MetadataRepository.num(rs, 'failed_at');
      return Date.now() - failedAt < 7 * 24 * 60 * 60 * 1000;
    } finally {
      rs.close();
    }
  }

  /** 记录预览失败 */
  static async markPreviewFailed(accountKey: string, cacheKey: string): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const values: relationalStore.ValuesBucket = {
        'account_key': accountKey,
        'cache_key': cacheKey,
        'failed_at': Date.now()
      };
      const insertTask: Promise<number> = store.insert(TABLE_PREVIEW_FAIL, values,
        relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      await insertTask;
    });
  }

  /** 清除单条预览失败记录 */
  static async clearPreviewFailure(accountKey: string, cacheKey: string): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const predicates = new relationalStore.RdbPredicates(TABLE_PREVIEW_FAIL);
      predicates.equalTo('account_key', accountKey);
      predicates.equalTo('cache_key', cacheKey);
      await store.delete(predicates);
    });
  }

  /** 清除账号全部预览失败记录 */
  static async clearPreviewFailures(accountKey: string): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      const store: relationalStore.RdbStore = MetadataRepository.requireStore();
      const predicates = new relationalStore.RdbPredicates(TABLE_PREVIEW_FAIL);
      predicates.equalTo('account_key', accountKey);
      await store.delete(predicates);
    });
  }

  /** 清空全部缓存 */
  static async clearAll(context: common.Context): Promise<void> {
    await MetadataRepository.withWrite(async (): Promise<void> => {
      await MetadataRepository.close();
      await relationalStore.deleteRdbStore(context, DB_NAME);
      await MetadataRepository.open(context);
    });
  }
}
