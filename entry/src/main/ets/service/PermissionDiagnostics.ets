/** 权限诊断快照 */
export interface PermissionSnapshot {
  timeMs: number;
  source: string;
  path: string;
  permissions: string;
  ownerId: string;
  mountType: string;
  isDir: boolean;
  sharingEnabled: boolean;
  reshareEnabled: boolean;
}

/** 权限诊断：仅保存在内存，供诊断页查看最近判定输入 */
export class PermissionDiagnostics {
  private static readonly MAX_ENTRIES: number = 10;
  private static entries: PermissionSnapshot[] = [];

  /** 记录一次条目权限输入 */
  static record(source: string, path: string, permissions: string, ownerId: string,
    mountType: string, isDir: boolean, sharingEnabled: boolean, reshareEnabled: boolean): void {
    const entry: PermissionSnapshot = {
      timeMs: Date.now(),
      source: source,
      path: path,
      permissions: permissions,
      ownerId: ownerId,
      mountType: mountType,
      isDir: isDir,
      sharingEnabled: sharingEnabled,
      reshareEnabled: reshareEnabled
    };
    PermissionDiagnostics.entries.unshift(entry);
    if (PermissionDiagnostics.entries.length > PermissionDiagnostics.MAX_ENTRIES) {
      PermissionDiagnostics.entries.pop();
    }
  }

  /** 是否没有记录 */
  static isEmpty(): boolean {
    return PermissionDiagnostics.entries.length === 0;
  }

  /** 生成可复制的文本快照 */
  static snapshotText(): string {
    if (PermissionDiagnostics.entries.length === 0) {
      return '';
    }
    const lines: string[] = [];
    for (let index = 0; index < PermissionDiagnostics.entries.length; index++) {
      const entry: PermissionSnapshot = PermissionDiagnostics.entries[index];
      const time: Date = new Date(entry.timeMs);
      const clock: string = `${time.getHours()}:${time.getMinutes()}:${time.getSeconds()}`;
      lines.push(`${clock} [${entry.source}] ${entry.isDir ? 'dir' : 'file'} ${entry.path}`);
      lines.push(`  permissions=${entry.permissions.length > 0 ? entry.permissions : '-'}` +
        ` owner=${entry.ownerId.length > 0 ? entry.ownerId : '-'}` +
        ` mount=${entry.mountType.length > 0 ? entry.mountType : '-'}` +
        ` sharing=${entry.sharingEnabled ? 'on' : 'off'}` +
        ` resharing=${entry.reshareEnabled ? 'on' : 'off'}`);
    }
    return lines.join('\n');
  }

  /** 清空记录 */
  static clear(): void {
    PermissionDiagnostics.entries = [];
  }
}
