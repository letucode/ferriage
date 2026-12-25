/**
 * 媒体库备份配置模型。
 * 配置按账号独立保存，不修改 CloudAccount 结构，避免账号数据迁移。
 */

/** 子目录粒度：按日/月/年 */
export type PhotoBackupGranularity = 'daily' | 'monthly' | 'yearly';

/** 媒体库备份配置 */
export interface PhotoBackupSettings {
  /** 自动备份总开关 */
  enabled: boolean;
  /** 是否上传照片 */
  uploadImages: boolean;
  /** 是否上传视频 */
  uploadVideos: boolean;
  /** 是否仅允许 Wi-Fi */
  wifiOnly: boolean;
  /** 目标远端目录（无前导斜杠，空串表示账号根目录） */
  destination: string;
  /** 是否按日期创建子目录 */
  createSubfolder: boolean;
  /** 子目录粒度 */
  granularity: PhotoBackupGranularity;
  /** 起始时间（毫秒，0 表示全部媒体） */
  sinceMs: number;
  /** 最近一次成功完成时间（毫秒） */
  lastCompletedAt: number;
  /** 最近一次自动检查时间（节流用） */
  lastCheckedAt: number;
  /** 自动检查周期（分钟） */
  autoIntervalMinutes: number;
  /** 上次中断时已处理数量 */
  lastRunDone: number;
  /** 上次中断时的总数 */
  lastRunTotal: number;
  /** 上次中断时间（毫秒，0 表示最近一次是正常完成） */
  lastRunStoppedAt: number;
  /** 上次中断是否可在回前台时立即续跑（用户主动停止/校验错误为 false） */
  lastRunResumable: boolean;
}

/** 媒体库备份默认目标目录 */
export const PHOTO_BACKUP_DEFAULT_DESTINATION: string = 'Photos';

/** 创建默认媒体库备份配置 */
export function createDefaultPhotoBackupSettings(): PhotoBackupSettings {
  return {
    enabled: false,
    uploadImages: true,
    uploadVideos: true,
    wifiOnly: true,
    destination: PHOTO_BACKUP_DEFAULT_DESTINATION,
    createSubfolder: true,
    granularity: 'yearly',
    sinceMs: 0,
    lastCompletedAt: 0,
    lastCheckedAt: 0,
    autoIntervalMinutes: 30,
    lastRunDone: 0,
    lastRunTotal: 0,
    lastRunStoppedAt: 0,
    lastRunResumable: false
  };
}

/** 媒体库备份执行结果 */
export class PhotoBackupResult {
  /** 成功上传数量 */
  done: number = 0;
  /** 历史命中跳过的数量 */
  skipped: number = 0;
  /** 失败数量 */
  failed: number = 0;
  /** 是否被用户取消 */
  cancelled: boolean = false;
  /** 本轮是否有可处理的工作项（false 表示空库/无重试项，用于保留专用状态文案） */
  empty: boolean = false;
  /** 终止错误（空串表示无错误） */
  error: string = '';
  /** 本轮请求了内容校验但仅完成大小校验的数量 */
  verifyDegraded: number = 0;
}

/** 媒体库备份运行状态常量 */
export class PhotoBackupStatus {
  static readonly IDLE: string = 'idle';
  static readonly SCANNING: string = 'scanning';
  static readonly UPLOADING: string = 'uploading';
  static readonly ERROR: string = 'error';
  static readonly CANCELLED: string = 'cancelled';
}

/** 规范化目标目录：去首尾斜杠 */
export function normalizePhotoBackupDestination(value: string): string {
  let path: string = value.trim();
  while (path.startsWith('/')) {
    path = path.substring(1);
  }
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

/** 将毫秒时间格式化为分层日期目录：年 / 年/月 / 年/月/日 */
export function photoBackupSubfolder(dateMs: number, granularity: PhotoBackupGranularity): string {
  if (dateMs <= 0) {
    // 无拍摄/修改时间：使用稳定目录，避免随当前时间漂移造成重复上传
    return 'unknown';
  }
  const date: Date = new Date(dateMs);
  const year: string = `${date.getFullYear()}`;
  const month: number = date.getMonth() + 1;
  const day: number = date.getDate();
  const monthText: string = month < 10 ? `0${month}` : `${month}`;
  if (granularity === 'yearly') {
    return year;
  }
  if (granularity === 'daily') {
    const dayText: string = day < 10 ? `0${day}` : `${day}`;
    return `${year}/${monthText}/${dayText}`;
  }
  return `${year}/${monthText}`;
}

/** 清理远端文件名中的非法字符 */
export function sanitizePhotoBackupFileName(name: string): string {
  let value: string = name.trim();
  if (value.length === 0) {
    value = `photo_${Date.now()}`;
  }
  const invalid: string[] = ['\\', '/', ':', '*', '?', '"', '\'', '`', '<', '>', '|', '{', '}', '[', ']'];
  for (let index = 0; index < invalid.length; index++) {
    value = value.split(invalid[index]).join('_');
  }
  if (value.length > 200) {
    const dot: number = value.lastIndexOf('.');
    // 仅当扩展名较短时才作为扩展名保留，避免负长度或结果超长
    const ext: string = dot > 0 && value.length - dot <= 20 ? value.substring(dot) : '';
    const maxBase: number = Math.max(1, 200 - ext.length);
    value = value.substring(0, maxBase) + ext;
  }
  return value;
}

/** 在文件名扩展名前追加序号 */
export function photoBackupNumberedName(name: string, counter: number): string {
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return `${name} (${counter})`;
  }
  return `${name.substring(0, dot)} (${counter})${name.substring(dot)}`;
}
