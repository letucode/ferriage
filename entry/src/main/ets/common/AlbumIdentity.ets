import { PhotoAlbum } from '../model/PhotoAlbum';

/** 相册稳定身份：优先 DAV href，缺失时按来源 + 名称回退 */
export function albumKeyOf(album: PhotoAlbum): string {
  return album.href.length > 0
    ? album.href
    : `${album.sharedHome ? 'sharedalbums' : 'albums'}:${album.name}`;
}

/** 是否为 Photos 相册集合根（albums/ 或 sharedalbums/），兼容尾斜杠与子目录部署 */
export function isAlbumHomeHref(href: string): boolean {
  let value: string = href.trim();
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return /(?:^|\/)photos\/[^/]+\/(?:albums|sharedalbums)$/.test(value);
}

/** 相册排序用日期（毫秒）：修改时间优先，回退到照片区间/创建时间 */
export function albumSortDateOf(album: PhotoAlbum): number {
  if (album.modifiedAt > 0) {
    return album.modifiedAt;
  }
  if (album.endDate > 0) {
    return album.endDate * 1000;
  }
  if (album.startDate > 0) {
    return album.startDate * 1000;
  }
  return album.createdAt;
}
