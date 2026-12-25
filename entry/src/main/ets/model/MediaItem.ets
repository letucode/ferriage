/**
 * 媒体条目模型。
 * 只保存媒体网格需要的轻量字段，避免把完整 CloudFile 写入本地索引；
 * 打开预览时再转换为 CloudFile 复用现有缩略图/预览能力。
 */

import { CloudFile, createEmptyCloudFile } from './Models';

/** 媒体条目 */
export interface MediaItem {
  fileId: string;
  path: string;
  name: string;
  mimeType: string;
  size: number;
  modifiedAt: number;
  createdAt: number;
  favorite: boolean;
  ownerId: string;
  ownerDisplayName: string;
  etag: string;
  /** DAV 权限字母（空串表示未知） */
  permissions: string;
  /** 挂载类型（shared/group/external，空串表示未知） */
  mountType: string;
  /** 是否 E2EE 加密 */
  isEncrypted: boolean;
  hasPreview: boolean;
  isVideo: boolean;
  isLivePhoto: boolean;
  width: number;
  height: number;
}

/** 创建空媒体条目 */
export function createEmptyMediaItem(): MediaItem {
  return {
    fileId: '',
    path: '',
    name: '',
    mimeType: '',
    size: 0,
    modifiedAt: 0,
    createdAt: 0,
    favorite: false,
    ownerId: '',
    ownerDisplayName: '',
    etag: '',
    permissions: '',
    mountType: '',
    isEncrypted: false,
    hasPreview: false,
    isVideo: false,
    isLivePhoto: false,
    width: 0,
    height: 0
  };
}

/** 转换为 CloudFile，供缩略图与预览层使用 */
export function mediaToCloudFile(item: MediaItem): CloudFile {
  const file: CloudFile = createEmptyCloudFile();
  file.name = item.name;
  file.path = item.path;
  file.hrefPath = item.path;
  file.isDir = false;
  file.size = item.size;
  file.mimeType = item.mimeType;
  file.modifiedAt = item.modifiedAt;
  file.createdAt = item.createdAt;
  file.favorite = item.favorite;
  file.ownerId = item.ownerId;
  file.ownerDisplayName = item.ownerDisplayName;
  file.etag = item.etag;
  file.permissions = item.permissions;
  file.mountType = item.mountType;
  file.isEncrypted = item.isEncrypted;
  file.fileId = item.fileId;
  file.hasPreview = item.hasPreview;
  return file;
}

const UNKNOWN_DATE_EPOCH_MS: number = 946684800000; // 2000-01-01T00:00:00Z
const MAX_TIMEZONE_OFFSET_MS: number = 14 * 60 * 60 * 1000;
const MIN_TIMEZONE_OFFSET_MS: number = -12 * 60 * 60 * 1000;
const QUARTER_HOUR_MS: number = 15 * 60 * 1000;

/**
 * 部分 Nextcloud 实例用 2000-01-01T00:00:00 表示“没有可用的拍摄/创建时间”。
 * 该值按不同时区解析后可能落在 1999-12-31T10:00Z ~ 2000-01-01T12:00Z 之间，
 * 因此按“2000-01-01 在某个时区的零点”识别，避免依赖当前设备时区。
 */
function isUnknownMediaTimestamp(ms: number): boolean {
  if (!Number.isFinite(ms) || ms <= 0) {
    return true;
  }
  const offset: number = UNKNOWN_DATE_EPOCH_MS - ms;
  return offset % QUARTER_HOUR_MS === 0 &&
    offset >= MIN_TIMEZONE_OFFSET_MS && offset <= MAX_TIMEZONE_OFFSET_MS;
}

/** 媒体有效日期：优先原始拍摄/创建时间，缺失或为哨兵值时回退修改时间 */
export function effectiveMediaDate(createdAt: number, modifiedAt: number): number {
  if (!isUnknownMediaTimestamp(createdAt)) {
    return createdAt;
  }
  if (modifiedAt > 0 && !isUnknownMediaTimestamp(modifiedAt)) {
    return modifiedAt;
  }
  return 0;
}

/** 媒体有效日期：优先原始拍摄/创建时间，缺失回退修改时间 */
export function mediaDate(item: MediaItem): number {
  return effectiveMediaDate(item.createdAt, item.modifiedAt);
}

/** 媒体是否属于图片类（Live Photo 的视频部分也算图片） */
export function isMediaImage(item: MediaItem): boolean {
  if (item.isVideo) {
    return item.isLivePhoto;
  }
  return item.mimeType.toLowerCase().startsWith('image/');
}
