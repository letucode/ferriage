/**
 * 备份功能统一契约。
 * 媒体库/联系人/文件夹三种备份共用触发方式定义与自动检查节流规则。
 */

/** 备份触发方式 */
export class BackupTrigger {
  /** 用户点击「立即备份」：跳过节流，其余规则与自动一致 */
  static readonly MANUAL: string = 'manual';
  /** 应用启动或回到前台触发：受节流限制 */
  static readonly AUTO: string = 'auto';
}

/** 可选的自动检查周期（分钟） */
export const BACKUP_INTERVAL_OPTIONS: number[] = [5, 15, 30, 60];
/** 默认自动检查周期（分钟） */
export const DEFAULT_BACKUP_INTERVAL_MINUTES: number = 30;

/** 是否已到自动检查时间 */
export function shouldAutoCheck(lastCheckedAt: number, now: number,
  intervalMinutes: number): boolean {
  if (lastCheckedAt <= 0) {
    return true;
  }
  const minutes: number = intervalMinutes > 0 ? intervalMinutes : DEFAULT_BACKUP_INTERVAL_MINUTES;
  return now - lastCheckedAt >= minutes * 60 * 1000;
}

/** 统一的自动备份开关说明 */
export const BACKUP_AUTO_SUBTITLE: ResourceStr = $r('app.string.backup_auto_subtitle');

/** 统一的立即备份说明 */
export const BACKUP_ACTION_SUBTITLE: ResourceStr = $r('app.string.backup_action_subtitle');

/** 用给定后缀拼接冲突副本名：IMG.jpg + " (conflict 1)" -> IMG (conflict 1).jpg */
export function conflictNameWithSuffix(name: string, suffix: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return `${name}${suffix}`;
  }
  return `${name.substring(0, dot)}${suffix}${name.substring(dot)}`;
}

/** 冲突副本后缀：固定英文，避免云端文件名随应用语言变化 */
function conflictSuffix(counter: number): string {
  return ` (conflict ${counter})`;
}

/** 云端同名但内容不同时，生成冲突副本文件名：IMG.jpg -> IMG (conflict 1).jpg */
export function numberedConflictName(name: string, counter: number): string {
  return conflictNameWithSuffix(name, conflictSuffix(counter));
}
