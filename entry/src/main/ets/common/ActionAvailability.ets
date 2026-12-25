import { CloudAccount, CloudFile } from '../model/Models';
import { MediaItem } from '../model/MediaItem';
import { PhotoAlbum } from '../model/PhotoAlbum';
import { canDelete, canMove, canRead, canRename, canShare } from './FilePermissions';

/** 单个条目的动作可用性 */
export interface ActionAvailability {
  favorite: boolean;
  activity: boolean;
  share: boolean;
  rename: boolean;
  download: boolean;
  move: boolean;
  copy: boolean;
  delete: boolean;
  remove: boolean;
  restore: boolean;
}

/** 未知条目的默认可用性（全部可用） */
export function emptyAvailability(): ActionAvailability {
  return {
    favorite: true,
    activity: true,
    share: true,
    rename: true,
    download: true,
    move: true,
    copy: true,
    delete: true,
    remove: true,
    restore: true
  };
}

/** 文件/文件夹的动作可用性 */
export function availabilityOfFile(file: CloudFile, account: CloudAccount,
  sharingEnabled: boolean, reshareEnabled: boolean): ActionAvailability {
  return {
    favorite: true,
    activity: true,
    share: canShare(file.ownerId, file.permissions, file.isShareMount, file.mountType,
      account, sharingEnabled, reshareEnabled, file.isEncrypted),
    rename: canRename(file.permissions),
    download: canRead(file.permissions),
    move: canMove(file.permissions),
    copy: canRead(file.permissions),
    delete: canDelete(file.permissions),
    remove: canDelete(file.permissions),
    restore: true
  };
}

/** 媒体的动作可用性 */
export function availabilityOfMedia(item: MediaItem, account: CloudAccount,
  sharingEnabled: boolean, reshareEnabled: boolean): ActionAvailability {
  return {
    favorite: true,
    activity: true,
    share: canShare(item.ownerId, item.permissions, false, item.mountType,
      account, sharingEnabled, reshareEnabled, item.isEncrypted),
    rename: canRename(item.permissions),
    download: canRead(item.permissions),
    move: canMove(item.permissions),
    copy: canRead(item.permissions),
    delete: canDelete(item.permissions),
    remove: false,
    restore: false
  };
}

/** 相册的动作可用性 */
export function availabilityOfAlbum(album: PhotoAlbum): ActionAvailability {
  return {
    favorite: false,
    activity: false,
    share: album.canManageShares,
    // 协作相册不可重命名；DELETE 语义是“退出相册”，不当作删除提供
    rename: !album.sharedHome && canRename(album.permissions),
    download: canRead(album.permissions),
    move: false,
    copy: false,
    delete: !album.sharedHome && canDelete(album.permissions),
    remove: false,
    restore: false
  };
}

/** 相册照片的动作可用性；“移出”按相册权限判断 */
export function availabilityOfPhoto(photo: CloudFile, album: PhotoAlbum | null): ActionAvailability {
  const albumPermissions: string = album !== null ? album.permissions : '';
  return {
    favorite: false,
    activity: false,
    share: false,
    rename: false,
    download: canRead(photo.permissions),
    move: false,
    copy: false,
    delete: false,
    remove: canDelete(albumPermissions),
    restore: false
  };
}

/** 多选：每项都必须允许 */
export function allAvailability(items: ActionAvailability[]): ActionAvailability {
  if (items.length === 0) {
    return {
      favorite: false,
      activity: false,
      share: false,
      rename: false,
      download: false,
      move: false,
      copy: false,
      delete: false,
      remove: false,
      restore: false
    };
  }
  const first: ActionAvailability = items[0];
  const result: ActionAvailability = {
    favorite: first.favorite,
    activity: first.activity,
    share: first.share,
    rename: first.rename,
    download: first.download,
    move: first.move,
    copy: first.copy,
    delete: first.delete,
    remove: first.remove,
    restore: first.restore
  };
  for (let index = 1; index < items.length; index++) {
    const item: ActionAvailability = items[index];
    result.favorite = result.favorite && item.favorite;
    result.activity = result.activity && item.activity;
    result.share = result.share && item.share;
    result.rename = result.rename && item.rename;
    result.download = result.download && item.download;
    result.move = result.move && item.move;
    result.copy = result.copy && item.copy;
    result.delete = result.delete && item.delete;
    result.remove = result.remove && item.remove;
    result.restore = result.restore && item.restore;
  }
  return result;
}
