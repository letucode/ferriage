/**
 * 联系人备份配置模型。
 * 配置按账号独立保存，不修改 CloudAccount 结构。
 */

/** 联系人备份配置 */
export interface ContactBackupSettings {
  /** 自动检查开关 */
  enabled: boolean;
  /** 目标远端目录（无前导斜杠，空串表示账号根目录） */
  destination: string;
  /** 是否仅允许 Wi-Fi */
  wifiOnly: boolean;
  /** 最近成功备份时间（毫秒） */
  lastBackupAt: number;
  /** 最近上传文件名 */
  lastFileName: string;
  /** 最近备份的联系人数量 */
  lastContactCount: number;
  /** 最近一次 vCard 内容 MD5 */
  lastFingerprint: string;
  /** 最近一次成功备份的目标目录（用于跨目录指纹跳过判断，空串表示旧数据） */
  lastDestination: string;
  /** 最近一次失败上传的远端路径（用于重新校验，空串表示未知） */
  lastFailureRemotePath: string;
  /** 最近一次自动检查时间（节流用） */
  lastCheckedAt: number;
  /** 自动检查周期（分钟） */
  autoIntervalMinutes: number;
  /** 上次中断时间（毫秒，0 表示最近一次是正常完成） */
  lastStoppedAt: number;
  /** 上次失败分类（0=Unknown，用于跨重启展示可操作原因） */
  lastFailureKind: number;
  /** 上次失败时间（毫秒，0 表示无失败或最近一次已成功） */
  lastFailureAt: number;
  /** 上次失败文案（本地化，仅供展示） */
  lastFailureText: string;
  /** 最近一次成功上传的字节数（0 表示未知） */
  lastFileSize: number;
  /** 最近一次成功上传的 vCard SHA1（空串表示未知） */
  lastFileSha1: string;
  /** 最近一次失败上传尝试的 vCard MD5（空串表示未知） */
  lastFailureFingerprint: string;
  /** 最近一次失败上传尝试的字节数（0 表示未知） */
  lastFailureSize: number;
  /** 最近一次失败上传尝试的 vCard SHA1（空串表示未知） */
  lastFailureSha1: string;
  /** 是否必须达到 checksum 等级才能清除（与展示原因解耦） */
  lastRequireChecksum: boolean;
  /** 最近一次成功备份/跳过的校验等级（0=无，1=大小，2=校验和） */
  lastVerifyLevel: number;
  /** 最近一次校验时间（毫秒） */
  lastVerifiedAt: number;
}

/** 联系人备份默认目标目录 */
export const CONTACT_BACKUP_DEFAULT_DESTINATION: string = 'Contacts';

/** 创建默认联系人备份配置 */
export function createDefaultContactBackupSettings(): ContactBackupSettings {
  return {
    enabled: false,
    destination: CONTACT_BACKUP_DEFAULT_DESTINATION,
    wifiOnly: true,
    lastBackupAt: 0,
    lastFileName: '',
    lastContactCount: 0,
    lastFingerprint: '',
    lastDestination: '',
    lastFailureRemotePath: '',
    lastCheckedAt: 0,
    autoIntervalMinutes: 30,
    lastStoppedAt: 0,
    lastFailureKind: 0,
    lastFailureAt: 0,
    lastFailureText: '',
    lastFileSize: 0,
    lastFileSha1: '',
    lastFailureFingerprint: '',
    lastFailureSize: 0,
    lastFailureSha1: '',
    lastRequireChecksum: false,
    lastVerifyLevel: 0,
    lastVerifiedAt: 0
  };
}

/** 联系人备份执行结果 */
export class ContactBackupResult {
  /** 联系人数 */
  contactCount: number = 0;
  /** 上传文件名 */
  fileName: string = '';
  /** 内容未变化而跳过上传 */
  skipped: boolean = false;
  /** 是否被用户取消 */
  cancelled: boolean = false;
  /** 错误信息（空串表示无错误） */
  error: string = '';
}

/** 联系人备份状态常量 */
export class ContactBackupStatus {
  static readonly IDLE: string = 'idle';
  static readonly SCANNING: string = 'scanning';
  static readonly UPLOADING: string = 'uploading';
  static readonly ERROR: string = 'error';
}

/** 规范化目标目录：去首尾斜杠 */
export function normalizeContactBackupDestination(value: string): string {
  let path: string = value.trim();
  while (path.startsWith('/')) {
    path = path.substring(1);
  }
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

/** 生成带时间戳的备份文件名 */
export function contactBackupFileName(date: Date): string {
  const year: string = `${date.getFullYear()}`;
  const month: number = date.getMonth() + 1;
  const day: number = date.getDate();
  const hour: number = date.getHours();
  const minute: number = date.getMinutes();
  const second: number = date.getSeconds();
  const monthText: string = month < 10 ? `0${month}` : `${month}`;
  const dayText: string = day < 10 ? `0${day}` : `${day}`;
  const hourText: string = hour < 10 ? `0${hour}` : `${hour}`;
  const minuteText: string = minute < 10 ? `0${minute}` : `${minute}`;
  const secondText: string = second < 10 ? `0${second}` : `${second}`;
  return `contacts_${year}${monthText}${dayText}_${hourText}${minuteText}${secondText}.vcf`;
}

/** 为同一秒内的重复备份生成不冲突文件名 */
export function contactBackupNumberedFileName(fileName: string, counter: number): string {
  const dot: number = fileName.lastIndexOf('.');
  if (dot <= 0) {
    return `${fileName}_${counter}`;
  }
  return `${fileName.substring(0, dot)}_${counter}${fileName.substring(dot)}`;
}
