import { CloudFile } from '../model/Models';

/** 文件夹图标的视觉状态 */
export enum FolderVisualState {
  Normal = 0,
  SharedWithMe = 1,
  Public = 2,
  Shared = 3,
  Group = 4,
  External = 5,
  Encrypted = 6
}

/** shareTypes 是否为逗号分隔列表中的指定值 */
function hasShareType(shareTypes: string, value: string): boolean {
  if (shareTypes.length === 0) {
    return false;
  }
  const types: string[] = shareTypes.split(',');
  for (let index = 0; index < types.length; index++) {
    if (types[index].trim() === value) {
      return true;
    }
  }
  return false;
}

/**
 * 文件/目录自身的视觉状态，优先级对齐 iOS：
 * 加密 > 共享给我 > 公开链接 > 我共享出去 > 群组 > 外部挂载 > 普通
 */
function ownFolderVisualOf(file: CloudFile): FolderVisualState {
  if (file.isEncrypted) {
    return FolderVisualState.Encrypted;
  }
  if (file.isShareMount) {
    return FolderVisualState.SharedWithMe;
  }
  if (hasShareType(file.shareTypes, '3')) {
    return FolderVisualState.Public;
  }
  if (file.shareTypes.length > 0) {
    return FolderVisualState.Shared;
  }
  const mount: string = file.mountType.toLowerCase();
  if (mount === 'group') {
    return FolderVisualState.Group;
  }
  if (file.isMounted) {
    return FolderVisualState.External;
  }
  return FolderVisualState.Normal;
}

/** 计算文件夹视觉状态：自身状态优先，否则继承父文件夹状态 */
export function folderVisualOf(file: CloudFile,
  inherited: FolderVisualState = FolderVisualState.Normal): FolderVisualState {
  const own: FolderVisualState = ownFolderVisualOf(file);
  return own === FolderVisualState.Normal ? inherited : own;
}

/** 根据文件夹视觉状态返回图标资源 */
export function folderIconOf(file: CloudFile,
  inherited: FolderVisualState = FolderVisualState.Normal): Resource {
  const state: FolderVisualState = folderVisualOf(file, inherited);
  if (state === FolderVisualState.SharedWithMe) {
    return $r('app.media.ic_ft_folder_shared_with_me');
  }
  if (state === FolderVisualState.Public) {
    return $r('app.media.ic_ft_folder_public');
  }
  if (state === FolderVisualState.Shared) {
    return $r('app.media.ic_ft_folder_shared');
  }
  if (state === FolderVisualState.Group) {
    return $r('app.media.ic_ft_folder_group');
  }
  if (state === FolderVisualState.External) {
    return $r('app.media.ic_ft_folder_external');
  }
  if (state === FolderVisualState.Encrypted) {
    return $r('app.media.ic_ft_folder_encrypted');
  }
  return $r('app.media.ic_ft_folder');
}
