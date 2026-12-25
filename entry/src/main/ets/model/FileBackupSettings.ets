/**
 * 文件备份配置模型。
 * 备份源为用户通过系统文件选择器授权的文件夹，配置按账号独立保存。
 */

/** 备份源文件夹 */
export interface FileBackupSource {
  /** DocumentViewPicker 返回的目录 URI */
  uri: string;
  /** 显示名，同时作为远端一级目录名 */
  name: string;
  /** 添加时间（毫秒） */
  addedAt: number;
}

/** 文件备份配置 */
export interface FileBackupSettings {
  /** 自动备份开关 */
  enabled: boolean;
  /** 仅 Wi-Fi */
  wifiOnly: boolean;
  /** 目标远端目录（无前导斜杠，空串表示账号根目录） */
  destination: string;
  /** 备份源列表 */
  sources: FileBackupSource[];
  /** 是否包含隐藏文件/目录 */
  includeHidden: boolean;
  /** 最近成功备份时间 */
  lastBackupAt: number;
  /** 最近自动检查时间（节流） */
  lastCheckedAt: number;
  /** 自动检查周期（分钟） */
  autoIntervalMinutes: number;
  /** 最近一次扫描的文件数量 */
  lastFileCount: number;
  /** 最近一次扫描读取失败的条数 */
  lastScanFailed: number;
  /** 上次中断时已处理数量 */
  lastRunDone: number;
  /** 上次中断时的总数 */
  lastRunTotal: number;
  /** 上次中断时间（毫秒，0 表示最近一次是正常完成） */
  lastRunStoppedAt: number;
  /** 上次中断是否可在回前台时立即续跑（用户主动停止/校验错误为 false） */
  lastRunResumable: boolean;
}

/** 文件备份执行结果 */
export class FileBackupResult {
  /** 扫描到的文件数 */
  scanned: number = 0;
  /** 成功上传数 */
  uploaded: number = 0;
  /** 历史命中跳过数 */
  skipped: number = 0;
  /** 失败数 */
  failed: number = 0;
  /** 扫描阶段读取失败的条数 */
  scanFailed: number = 0;
  /** 是否被取消 */
  cancelled: boolean = false;
  /** 本轮是否有可处理的工作项（false 表示无文件/无重试项，用于保留专用状态文案） */
  empty: boolean = false;
  /** 错误信息 */
  error: string = '';
  /** 本轮请求了内容校验但仅完成大小校验的数量 */
  verifyDegraded: number = 0;
}

/** 文件备份状态常量 */
export class FileBackupStatus {
  static readonly IDLE: string = 'idle';
  static readonly SCANNING: string = 'scanning';
  static readonly UPLOADING: string = 'uploading';
  static readonly ERROR: string = 'error';
  static readonly CANCELLED: string = 'cancelled';
}

/** 扫描得到的文件条目 */
export interface FileBackupEntry {
  uri: string;
  relativePath: string;
  remotePath: string;
  size: number;
  mtime: number;
  sourceUri: string;
  sourceName: string;
}

/** 文件夹备份默认目标目录 */
export const FILE_BACKUP_DEFAULT_DESTINATION: string = 'FilesBackup';

/** 创建默认文件备份配置 */
export function createDefaultFileBackupSettings(): FileBackupSettings {
  return {
    enabled: false,
    wifiOnly: true,
    destination: FILE_BACKUP_DEFAULT_DESTINATION,
    sources: [],
    includeHidden: true,
    lastBackupAt: 0,
    lastCheckedAt: 0,
    autoIntervalMinutes: 30,
    lastFileCount: 0,
    lastScanFailed: 0,
    lastRunDone: 0,
    lastRunTotal: 0,
    lastRunStoppedAt: 0,
    lastRunResumable: false
  };
}

/** 规范化目标目录：去首尾斜杠 */
export function normalizeFileBackupDestination(value: string): string {
  let path: string = value.trim();
  while (path.startsWith('/')) {
    path = path.substring(1);
  }
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

/** 从目录 URI 推导显示名 */
export function fileBackupSourceNameFromUri(uri: string): string {
  let value: string = uri;
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  let name: string = value.substring(value.lastIndexOf('/') + 1);
  try {
    name = decodeURIComponent(name);
  } catch (error) {
    name = value.substring(value.lastIndexOf('/') + 1);
  }
  return name.length > 0 ? name : 'Folder';
}

/** 生成账号内唯一的源显示名 */
export function uniqueFileBackupSourceName(sources: FileBackupSource[], desired: string): string {
  const base: string = desired.length > 0 ? desired : 'Folder';
  let name: string = base;
  let counter: number = 2;
  while (true) {
    let exists: boolean = false;
    for (let index = 0; index < sources.length; index++) {
      if (sources[index].name === name) {
        exists = true;
        break;
      }
    }
    if (!exists) {
      return name;
    }
    name = `${base} (${counter})`;
    counter = counter + 1;
  }
}
