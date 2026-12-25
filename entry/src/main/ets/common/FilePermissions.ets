import { CloudAccount, accountUserId } from '../model/Models';

/** 归一化 DAV 权限串：大写并去掉分隔符，便于统一匹配 */
function normalize(permissions: string): string {
  return permissions.toUpperCase().replace(/[^A-Z]/g, '');
}

/** 是否包含某个动作权限字母；空串或仅含状态字母（S/M）时视为未知，按可用处理 */
function hasActionPermission(permissions: string, letter: string): boolean {
  const value: string = normalize(permissions);
  if (value.length === 0) {
    return true;
  }
  if (value.indexOf('R') < 0 && value.indexOf('D') < 0 && value.indexOf('N') < 0 &&
    value.indexOf('V') < 0 && value.indexOf('C') < 0 && value.indexOf('K') < 0 &&
    value.indexOf('G') < 0 && value.indexOf('W') < 0) {
    return true;
  }
  return value.indexOf(letter) >= 0;
}

/** 是否有读取权限：兼容服务器使用 G 或 R 表示可读 */
export function canRead(permissions: string): boolean {
  return hasActionPermission(permissions, 'G') || hasActionPermission(permissions, 'R');
}

/** 是否有删除权限 */
export function canDelete(permissions: string): boolean {
  return hasActionPermission(permissions, 'D');
}

/** 是否有重命名权限 */
export function canRename(permissions: string): boolean {
  return hasActionPermission(permissions, 'N');
}

/** 是否有移动权限 */
export function canMove(permissions: string): boolean {
  return hasActionPermission(permissions, 'V');
}

/** 是否有创建文件权限 */
export function canCreateFile(permissions: string): boolean {
  return hasActionPermission(permissions, 'C');
}

/** 是否有创建文件夹权限；旧服务器只给 C 时回退允许 */
export function canCreateFolder(permissions: string): boolean {
  if (hasActionPermission(permissions, 'K')) {
    return true;
  }
  const value: string = normalize(permissions);
  return value.length > 0 && value.indexOf('K') < 0 && value.indexOf('C') >= 0;
}

/** 是否具备任意创建权限 */
export function canCreateAny(permissions: string): boolean {
  return canCreateFile(permissions) || canCreateFolder(permissions);
}

/** 是否为“共享给我”的内容（他人拥有，且位于共享挂载内） */
export function isReceivedShare(ownerId: string, permissions: string, isShareMount: boolean,
  mountType: string, account: CloudAccount): boolean {
  if (ownerId.length > 0 && ownerId === accountUserId(account)) {
    return false;
  }
  if (mountType === 'shared') {
    return true;
  }
  if (mountType === 'group' || mountType === 'external') {
    return false;
  }
  if (isShareMount) {
    return true;
  }
  if (ownerId.length === 0) {
    return false;
  }
  return normalize(permissions).indexOf('S') >= 0;
}

/** 是否允许共享：共享 API 可用、非 E2EE，且共享给我的内容在关闭二次共享时禁用 */
export function canShare(ownerId: string, permissions: string, isShareMount: boolean,
  mountType: string, account: CloudAccount, sharingEnabled: boolean,
  reshareEnabled: boolean, isEncrypted: boolean = false): boolean {
  if (!sharingEnabled || isEncrypted) {
    return false;
  }
  if (reshareEnabled) {
    return true;
  }
  return !isReceivedShare(ownerId, permissions, isShareMount, mountType, account);
}
