import { CloudAccount, CloudFile } from '../model/Models';
import { PhotoAlbum } from '../model/PhotoAlbum';

/** 他人共享给我的协作相册（我是协作者） */
export function albumSharedWithMe(album: PhotoAlbum): boolean {
  return album.sharedHome || (album.isShared && !album.isOwnedByMe);
}

/** 我拥有并共享给他人的相册 */
export function albumSharedByMe(album: PhotoAlbum): boolean {
  return !album.sharedHome && album.isShared && album.isOwnedByMe;
}

/**
 * 是否可收藏相册照片。
 * 服务端只允许文件所有者通过相册节点 PROPPATCH oc:favorite；
 * 协作相册中他人上传的照片不可收藏。
 */
export function canFavoriteAlbumPhoto(photo: CloudFile, album: PhotoAlbum | null,
  account: CloudAccount): boolean {
  if (album === null || !album.sharedHome) {
    return true;
  }
  if (photo.originalPath.length > 0) {
    return true;
  }
  const self: string = account.userId.length > 0 ? account.userId : account.loginName;
  return photo.ownerId.length > 0 && photo.ownerId === self;
}
