/**
 * 相册本地缓存。
 * 按账号保存相册列表和相册照片，首屏先显示缓存，再刷新服务端。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { CloudAccount, CloudFile } from '../model/Models';
import { PhotoAlbum, AlbumCollaborator, createEmptyPhotoAlbum } from '../model/PhotoAlbum';
import { AccountIdentity } from '../common/AccountIdentity';

/** 相册缓存 */
export class AlbumsStore {
  /** 账号哈希 */
  private static accountHash(account: CloudAccount): string {
    return AccountIdentity.accountHash(account);
  }

  /** 相册索引路径 */
  private static albumsPath(context: common.Context, account: CloudAccount): string {
    return `${context.filesDir}/albums_${AlbumsStore.accountHash(account)}.json`;
  }

  /** 相册照片路径 */
  private static photosPath(context: common.Context, account: CloudAccount, albumName: string): string {
    let hash: number = 0;
    for (let index = 0; index < albumName.length; index++) {
      hash = (hash * 31 + albumName.charCodeAt(index)) % 2147483647;
    }
    return `${context.filesDir}/album_photos_${AlbumsStore.accountHash(account)}_${hash.toString(16)}.json`;
  }

  /** 读取相册列表 */
  static async loadAlbums(context: common.Context, account: CloudAccount): Promise<PhotoAlbum[]> {
    return AlbumsStore.readAlbums(AlbumsStore.albumsPath(context, account));
  }

  /** 保存相册列表 */
  static async saveAlbums(context: common.Context, account: CloudAccount, albums: PhotoAlbum[]): Promise<void> {
    AlbumsStore.write(AlbumsStore.albumsPath(context, account), JSON.stringify(albums));
  }

  /** 读取相册照片 */
  static async loadPhotos(context: common.Context, account: CloudAccount,
    albumName: string): Promise<CloudFile[]> {
    return AlbumsStore.readPhotos(AlbumsStore.photosPath(context, account, albumName));
  }

  /** 保存相册照片 */
  static async savePhotos(context: common.Context, account: CloudAccount,
    albumName: string, photos: CloudFile[]): Promise<void> {
    AlbumsStore.write(AlbumsStore.photosPath(context, account, albumName), JSON.stringify(photos));
  }

  /** 清空账号全部相册与相册照片缓存 */
  static async clearAccount(context: common.Context, account: CloudAccount): Promise<void> {
    await AlbumsStore.clearAlbums(context, account);
    const prefix: string = `album_photos_${AlbumsStore.accountHash(account)}_`;
    try {
      const names: string[] = fileIo.listFileSync(context.filesDir);
      for (let index = 0; index < names.length; index++) {
        if (!names[index].startsWith(prefix)) {
          continue;
        }
        try {
          fileIo.unlinkSync(`${context.filesDir}/${names[index]}`);
        } catch (error) {
          // 单个文件失败不影响其余清理
        }
      }
    } catch (error) {
      return;
    }
  }

  /** 清空账号相册缓存（账号切换/删除时可选） */
  static async clearAlbums(context: common.Context, account: CloudAccount): Promise<void> {
    const path: string = AlbumsStore.albumsPath(context, account);
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      return;
    }
  }

  /** 读取 JSON 相册 */
  private static readAlbums(path: string): PhotoAlbum[] {
    try {
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const raw: string = fileIo.readTextSync(path);
      const parsed = JSON.parse(raw) as PhotoAlbum[];
      if (!Array.isArray(parsed)) {
        return [];
      }
      const result: PhotoAlbum[] = [];
      for (let index = 0; index < parsed.length; index++) {
        const item: PhotoAlbum = createEmptyPhotoAlbum();
        item.account = parsed[index].account ?? '';
        item.href = parsed[index].href ?? '';
        item.name = parsed[index].name ?? '';
        item.lastPhotoId = parsed[index].lastPhotoId ?? '';
        item.itemCount = parsed[index].itemCount ?? 0;
        item.location = parsed[index].location ?? '';
        item.dateRange = parsed[index].dateRange ?? '';
        item.startDate = parsed[index].startDate ?? 0;
        item.endDate = parsed[index].endDate ?? 0;
        item.collaborators = parsed[index].collaborators ?? '';
        const list: AlbumCollaborator[] = Array.isArray(parsed[index].collaboratorList)
          ? parsed[index].collaboratorList : [];
        item.collaboratorList = list;
        item.albumId = parsed[index].albumId ?? '';
        item.ownerId = parsed[index].ownerId ?? '';
        item.ownerDisplayName = parsed[index].ownerDisplayName ?? '';
        item.isShared = parsed[index].isShared ?? false;
        item.sharedHome = parsed[index].sharedHome ?? false;
        item.isOwnedByMe = parsed[index].isOwnedByMe ?? false;
        item.canManageShares = parsed[index].canManageShares ?? false;
        item.permissions = parsed[index].permissions ?? '';
        item.modifiedAt = parsed[index].modifiedAt ?? 0;
        item.createdAt = parsed[index].createdAt ?? 0;
        if (item.name.length > 0) {
          result.push(item);
        }
      }
      return result;
    } catch (error) {
      return [];
    }
  }

  /** 读取 JSON 照片 */
  private static readPhotos(path: string): CloudFile[] {
    try {
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const raw: string = fileIo.readTextSync(path);
      const parsed = JSON.parse(raw) as CloudFile[];
      if (!Array.isArray(parsed)) {
        return [];
      }
      for (let index = 0; index < parsed.length; index++) {
        parsed[index].displayName = parsed[index].displayName ?? '';
        parsed[index].originalPath = parsed[index].originalPath ?? '';
        parsed[index].photosPreview = parsed[index].photosPreview ?? false;
      }
      return parsed;
    } catch (error) {
      return [];
    }
  }

  /** 写入文件（临时文件 + rename，避免中断留下半截 JSON） */
  private static write(path: string, text: string): void {
    const temp: string = `${path}.tmp`;
    try {
      const file = fileIo.openSync(temp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, text);
        try {
          fileIo.fsyncSync(file.fd);
        } catch (syncError) {
          // 部分文件系统不支持 fsync，忽略
        }
      } finally {
        fileIo.closeSync(file);
      }
      try {
        if (fileIo.accessSync(path)) {
          fileIo.unlinkSync(path);
        }
      } catch (unlinkError) {
        // 目标不存在或不可删时由 rename 覆盖
      }
      fileIo.renameSync(temp, path);
    } catch (error) {
      try {
        if (fileIo.accessSync(temp)) {
          fileIo.unlinkSync(temp);
        }
      } catch (cleanupError) {
        // 忽略临时文件清理失败
      }
    }
  }
}
