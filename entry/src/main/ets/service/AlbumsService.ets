/**
 * Nextcloud Photos 服务端相册服务。
 * 相册与照片均走 /remote.php/dav/photos/{user}/albums/ 虚拟目录。
 */

import { rcp } from '@kit.RemoteCommunicationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CloudAccount, CloudFile } from '../model/Models';
import { AlbumDateRangeRaw, AlbumCollaborator, PhotoAlbum, createEmptyPhotoAlbum } from '../model/PhotoAlbum';
import { HttpService, HttpTextResult } from './HttpService';
import { CloudService } from './CloudService';
import { AppError, AppErrorCode, UiErrorKind } from '../common/AppError';
import { DownloadControl } from './DownloadControl';
import { DavParser, normalizeXml, unescapeXml } from './DavParser';
import { Formatters } from '../common/Formatters';
import { albumKeyOf, isAlbumHomeHref } from '../common/AlbumIdentity';

const ALBUM_IMPORT_ROOT: string = 'Album import';
const ALBUM_UNTITLED: string = 'Untitled album';
const ALBUM_UNKNOWN_SHARER: string = 'Unknown sharer';

/** 本人拥有的相册集合 */
const ALBUMS_HOME: string = 'albums';
/** 他人共享给我（协作）的相册集合 */
const SHARED_ALBUMS_HOME: string = 'sharedalbums';

const ALBUM_BODY: string =
  '<?xml version="1.0"?>' +
  '<d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">' +
  '<d:prop><d:getlastmodified/><d:creationdate/><nc:creation_time/>' +
  '<nc:last-photo/><nc:nbItems/><nc:location/><nc:dateRange/><nc:collaborators/>' +
  '<oc:fileid/><oc:permissions/></d:prop>' +
  '</d:propfind>';

const ALBUM_FILE_BODY: string =
  '<?xml version="1.0" encoding="UTF-8"?>' +
  '<d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">' +
  '<d:prop><d:getlastmodified/><d:creationdate/><nc:creation_time/>' +
  '<d:getcontentlength/><d:getcontenttype/><d:resourcetype/>' +
  '<d:getetag/><oc:fileid/><oc:favorite/><oc:permissions/><nc:has-preview/>' +
  '<nc:file-name/><nc:photos-collection-file-original-filename/>' +
  '<oc:owner-id/><oc:owner-display-name/><nc:mount-type/><nc:is-encrypted/>' +
  '<nc:metadata-photos-size/><nc:metadata-photos-original_date_time/></d:prop>' +
  '</d:propfind>';

/** 相册日期区间（已归一化） */
interface AlbumDateRange {
  start: number;
  end: number;
}

/** 相册列表加载结果：sharedLoaded=false 表示协作相册集合本次未成功读取 */
export interface AlbumListLoadResult {
  albums: PhotoAlbum[];
  sharedLoaded: boolean;
}

/** 加入相册结果 */
export interface AlbumAddOutcome {
  added: boolean;
  /** 是否走了“归档为自己 Photos 副本”的兜底 */
  fallbackCopied: boolean;
}

/** 服务端协作者原始结构（字段随版本兼容） */
interface AlbumCollaboratorRaw {
  id?: number | string;
  shareId?: number | string;
  user?: string;
  shareWith?: string;
  principal?: string;
  displayname?: string;
  displayName?: string;
  type?: number | string;
  shareType?: number;
  permissions?: number;
  isOwner?: boolean;
  owner?: boolean;
}

/** 相册 DAV 服务 */
export class AlbumsService {
  /** 相册根地址（shared=true 时为 sharedalbums） */
  private static albumsUrl(account: CloudAccount, shared: boolean = false): string {
    const home: string = shared ? SHARED_ALBUMS_HOME : ALBUMS_HOME;
    return `${AlbumsService.serverBase(account.serverUrl)}/remote.php/dav/photos/` +
      `${encodeURIComponent(account.userId)}/${home}/`;
  }

  /** 单个相册地址 */
  private static albumUrl(account: CloudAccount, albumName: string,
    shared: boolean = false): string {
    return `${AlbumsService.albumsUrl(account, shared)}${encodeURIComponent(albumName)}/`;
  }

  /** 相册成员文件地址 */
  static albumPhotoUrl(account: CloudAccount, albumName: string, fileName: string,
    shared: boolean = false): string {
    return AlbumsService.albumFileUrl(account, albumName, fileName, shared);
  }

  /** 相册成员文件地址 */
  /** 相册文件 DAV 地址（供下载/并行 Range 使用） */
  static albumFileUrl(account: CloudAccount, albumName: string, fileName: string,
    shared: boolean = false): string {
    return `${AlbumsService.albumUrl(account, albumName, shared)}${encodeURIComponent(fileName)}`;
  }

  /** 原文件地址 */
  private static sourceUrl(account: CloudAccount, relativePath: string): string {
    const clean: string = relativePath.split('/')
      .filter((part: string): boolean => part.length > 0)
      .map((part: string): string => encodeURIComponent(part))
      .join('/');
    return `${AlbumsService.serverBase(account.serverUrl)}/remote.php/dav/files/` +
      `${encodeURIComponent(account.userId)}/${clean}`;
  }

  /** 读取相册列表：本人相册 + 他人共享给我的协作相册 */
  static async listAlbums(account: CloudAccount): Promise<PhotoAlbum[]> {
    const result: AlbumListLoadResult = await AlbumsService.listAlbumsDetailed(account);
    return result.albums;
  }

  /**
   * 读取相册列表并标记协作相册集合是否成功加载。
   * sharedalbums 失败不影响本人相册，但调用方据此保留上一份协作相册缓存。
   */
  static async listAlbumsDetailed(account: CloudAccount): Promise<AlbumListLoadResult> {
    const own: PhotoAlbum[] = await AlbumsService.fetchHome(account, false);
    let shared: PhotoAlbum[] = [];
    let sharedLoaded: boolean = false;
    try {
      shared = await AlbumsService.fetchHome(account, true);
      sharedLoaded = true;
    } catch (error) {
      // 旧版 Photos 没有 sharedalbums 时视为无协作相册，不影响本人相册
      hilog.warn(0x0001, 'Albums', 'shared albums unavailable: %{public}s', `${error}`);
      shared = [];
    }
    const albums: PhotoAlbum[] = AlbumsService.mergeAlbums(own, shared);
    albums.sort((a: PhotoAlbum, b: PhotoAlbum): number =>
      Formatters.compareNames(a.name, b.name));
    hilog.info(0x0001, 'Albums', 'list own=%{public}d shared=%{public}d loaded=%{public}s',
      own.length, shared.length, `${sharedLoaded}`);
    return { albums: albums, sharedLoaded: sharedLoaded };
  }

  /** 读取单个相册集合 */
  private static async fetchHome(account: CloudAccount, shared: boolean): Promise<PhotoAlbum[]> {
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.albumsUrl(account, shared), 'PROPFIND',
      HttpService.davHeaders(account, '1'), ALBUM_BODY);
    if (response.code !== 207 && response.code !== 200) {
      throw new Error(`Failed to load ${shared ? 'shared albums' : 'albums'} (HTTP ${response.code})`);
    }
    return AlbumsService.parseAlbums(response.text, account, shared);
  }

  /** 合并两个集合：按稳定身份去重，同名但来源不同视为不同相册 */
  private static mergeAlbums(own: PhotoAlbum[], shared: PhotoAlbum[]): PhotoAlbum[] {
    const result: PhotoAlbum[] = own.slice(0);
    for (let sharedIndex = 0; sharedIndex < shared.length; sharedIndex++) {
      const candidate: PhotoAlbum = shared[sharedIndex];
      const candidateKey: string = albumKeyOf(candidate);
      let duplicate: boolean = false;
      for (let ownIndex = 0; ownIndex < result.length; ownIndex++) {
        if (albumKeyOf(result[ownIndex]) === candidateKey) {
          duplicate = true;
          break;
        }
      }
      if (!duplicate) {
        result.push(candidate);
      }
    }
    return result;
  }

  /** 读取相册照片 */
  static async listPhotos(account: CloudAccount, album: PhotoAlbum): Promise<CloudFile[]> {
    const url: string = AlbumsService.albumUrl(account, album.name, album.sharedHome);
    const response: HttpTextResult = await HttpService.sendText(
      url, 'PROPFIND', HttpService.davHeaders(account, '1'), ALBUM_FILE_BODY);
    if (response.code !== 207 && response.code !== 200) {
      throw new Error(`Failed to load album photos (HTTP ${response.code})`);
    }
    const home: string = album.sharedHome ? SHARED_ALBUMS_HOME : ALBUMS_HOME;
    const basePath: string = `/remote.php/dav/photos/${account.userId}/${home}/${album.name}/`;
    const files: CloudFile[] = DavParser.parseFiles(response.text, basePath, '');
    const result: CloudFile[] = [];
    for (let index = 0; index < files.length; index++) {
      if (!files[index].isDir) {
        if (files[index].ownerDisplayName.length === 0 && files[index].ownerId.length > 0) {
          files[index].ownerDisplayName = files[index].ownerId;
        }
        // 相册成员（尤其是他人共享的协作相册）需走 Photos 预览接口
        files[index].photosPreview = true;
        result.push(files[index]);
      }
    }
    result.sort((a: CloudFile, b: CloudFile): number =>
      Formatters.compareNames(a.name, b.name));
    return result;
  }

  /** 下载相册中的照片（直接使用相册 DAV 地址），支持进度、断点与取消 */
  static async downloadAlbumPhotoTo(account: CloudAccount, albumName: string, fileName: string,
    target: rcp.DownloadToFile,
    onProgress: (totalSize: number, transferredSize: number) => void,
    rangeStart: number = 0, ifRangeEtag: string = '',
    control: DownloadControl | null = null, shared: boolean = false): Promise<number> {
    const url: string = AlbumsService.albumFileUrl(account, albumName, fileName, shared);
    const status: number = await HttpService.downloadTo(url, account, target, onProgress,
      rangeStart, ifRangeEtag, control);
    if (status < 200 || status >= 300) {
      throw new Error(`Failed to download photo (HTTP ${status})`);
    }
    if (rangeStart > 0 && status !== 206) {
      throw AppError.fromResource(UiErrorKind.Unknown, $r('app.string.error_download').id,
        status, 'no resume data', AppErrorCode.NoResumeData);
    }
    return status;
  }

  /** 新建相册 */
  static async createAlbum(account: CloudAccount, albumName: string): Promise<void> {
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.albumUrl(account, albumName), 'MKCOL',
      HttpService.davHeadersWithoutDepth(account));
    if (response.code !== 201 && response.code !== 200 && response.code !== 204) {
      throw new Error(`Failed to create album (HTTP ${response.code})`);
    }
  }

  /** 重命名相册 */
  static async renameAlbum(account: CloudAccount, oldName: string, newName: string): Promise<void> {
    const headers = HttpService.davHeadersWithoutDepth(account);
    headers['destination'] = AlbumsService.albumUrl(account, newName);
    headers['overwrite'] = 'F';
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.albumUrl(account, oldName), 'MOVE', headers);
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to rename album (HTTP ${response.code})`);
    }
  }

  /** 删除相册 */
  static async deleteAlbum(account: CloudAccount, albumName: string): Promise<void> {
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.albumUrl(account, albumName), 'DELETE',
      HttpService.davHeadersWithoutDepth(account));
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to delete album (HTTP ${response.code})`);
    }
  }

  /** 过滤文件夹名称中的非法字符 */
  static sanitizeSegment(raw: string, fallback: string): string {
    let value: string = raw.trim();
    value = value.replace(/[\/\\:*?"<>|]/g, '_');
    value = value.replace(/[\u0000-\u001F]/g, '_');
    value = value.replace(/\s+/g, ' ').trim();
    while (value.endsWith('.') || value.endsWith(' ')) {
      value = value.substring(0, value.length - 1);
    }
    return value.length > 0 ? value : fallback;
  }

  /** 保留原名，过滤非法字符，必要时按 MIME 补扩展名 */
  static normalizePhotoName(raw: string, fileId: string, mimeType: string): string {
    let value: string = raw.trim();
    const slash: number = Math.max(value.lastIndexOf('/'), value.lastIndexOf('\\'));
    if (slash >= 0) {
      value = value.substring(slash + 1);
    }
    value = value.replace(/[\/\\:*?"<>|]/g, '_');
    value = value.replace(/[\u0000-\u001F]/g, '_');
    value = value.replace(/\s+/g, ' ').trim();
    while (value.endsWith('.')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.length === 0) {
      value = `photo-${fileId.length > 0 ? fileId : Date.now()}`;
    }
    if (value.lastIndexOf('.') <= 0 && mimeType.length > 0) {
      const slashIndex: number = mimeType.indexOf('/');
      if (slashIndex > 0) {
        let ext: string = mimeType.substring(slashIndex + 1).toLowerCase();
        if (ext === 'jpeg') {
          ext = 'jpg';
        } else if (ext === 'quicktime') {
          ext = 'mov';
        } else if (ext.indexOf('+') >= 0) {
          ext = ext.substring(0, ext.indexOf('+'));
        }
        if (ext.length > 0) {
          value = `${value}.${ext}`;
        }
      }
    }
    const dot: number = value.lastIndexOf('.');
    const ext: string = dot > 0 ? value.substring(dot) : '';
    const main: string = dot > 0 ? value.substring(0, dot) : value;
    const maxMain: number = Math.max(1, 120 - ext.length);
    if (main.length > maxMain) {
      value = main.substring(0, maxMain) + ext;
    }
    return value;
  }

  /** 重名时在扩展名前追加序号 */
  static uniquePhotoName(desired: string, existing: string[]): string {
    if (existing.indexOf(desired) < 0) {
      return desired;
    }
    const dot: number = desired.lastIndexOf('.');
    const ext: string = dot > 0 ? desired.substring(dot) : '';
    const main: string = dot > 0 ? desired.substring(0, dot) : desired;
    for (let index = 1; index < 1000; index++) {
      const candidate: string = `${main} (${index})${ext}`;
      if (existing.indexOf(candidate) < 0) {
        return candidate;
      }
    }
    return `${main} (${Date.now()})${ext}`;
  }

  /** 将搜索/DAV 路径规范化为当前账号的文件相对路径 */
  private static normalizeSourcePath(raw: string, userId: string): string {
    let value: string = raw.trim().replace(/\\/g, '/');
    const marker: string = `/files/${userId}/`;
    const prefix: string = `files/${userId}/`;
    const markerIndex: number = value.indexOf(marker);
    if (markerIndex >= 0) {
      value = value.substring(markerIndex + marker.length);
    } else if (value.startsWith(prefix)) {
      value = value.substring(prefix.length);
    } else {
      const lower: string = value.toLowerCase();
      if (lower.startsWith('/files/') || lower.indexOf('/remote.php/') >= 0) {
        return '';
      }
      while (value.startsWith('/')) {
        value = value.substring(1);
      }
    }
    const parts: string[] = value.split('/');
    const result: string[] = [];
    for (let index = 0; index < parts.length; index++) {
      const part: string = parts[index];
      if (part.length === 0 || part === '.') {
        continue;
      }
      if (part === '..') {
        if (result.length === 0) {
          return '';
        }
        result.pop();
        continue;
      }
      result.push(part);
    }
    const normalized: string = result.join('/');
    return normalized.toLowerCase().indexOf('remote.php') >= 0 ? '' : normalized;
  }

  /** 逐级确保远端目录存在 */
  private static async ensureFolderPath(account: CloudAccount, folderPath: string): Promise<void> {
    const parts: string[] = folderPath.split('/');
    let current: string = '';
    for (let index = 0; index < parts.length; index++) {
      const part: string = parts[index];
      if (part.length === 0) {
        continue;
      }
      current = current.length > 0 ? `${current}/${part}` : part;
      await CloudService.ensureFolder(account, current);
    }
  }

  /** 读取目录下已有文件名 */
  private static async existingNames(account: CloudAccount, folderPath: string): Promise<string[]> {
    const files: CloudFile[] = await CloudService.listFolder(account, folderPath);
    const names: string[] = [];
    for (let index = 0; index < files.length; index++) {
      names.push(files[index].name);
    }
    return names;
  }

  /** 将文件复制到相册；返回 added=false 表示目标中已存在 */
  static async addPhoto(account: CloudAccount, albumName: string, sourcePath: string,
    fileName: string, mimeType: string = '', ownerName: string = '',
    ownerId: string = '', allowFallback: boolean = true,
    shared: boolean = false): Promise<AlbumAddOutcome> {
    const cleanSource: string = AlbumsService.normalizeSourcePath(sourcePath, account.userId);
    if (cleanSource.length === 0) {
      throw new Error('Cannot resolve shared photo path');
    }
    const cleanName: string = AlbumsService.normalizePhotoName(fileName, '', mimeType);
    const headers = HttpService.davHeadersWithoutDepth(account);
    headers['destination'] = AlbumsService.albumFileUrl(account, albumName, cleanName, shared);
    headers['overwrite'] = 'F';
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.sourceUrl(account, cleanSource), 'COPY', headers);
    // WebDAV: Overwrite:F 且目标已存在返回 412；409 表示父集合/路径冲突
    if (response.code === 412) {
      return { added: false, fallbackCopied: false };
    }
    if (response.code === 409) {
      throw new Error('Failed to add photos: album missing or path conflict (HTTP 409)');
    }
    if (response.code === 403 && allowFallback) {
      return await AlbumsService.uploadPhotoFallback(account, albumName, cleanSource,
        cleanName, mimeType, ownerName, ownerId, shared);
    }
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to add photos (HTTP ${response.code})`);
    }
    return { added: true, fallbackCopied: false };
  }

  /** 共享/只读文件无法 COPY 时：归档到 Photos 后加入相册 */
  private static async uploadPhotoFallback(account: CloudAccount, albumName: string,
    sourcePath: string, fileName: string, mimeType: string,
    ownerName: string, ownerId: string, shared: boolean = false): Promise<AlbumAddOutcome> {
    const albumFolder: string = AlbumsService.sanitizeSegment(albumName, ALBUM_UNTITLED);
    const ownerFolder: string = AlbumsService.sanitizeSegment(
      ownerName.length > 0 ? ownerName : ownerId, ALBUM_UNKNOWN_SHARER);
    const archiveDir: string = `Photos/${ALBUM_IMPORT_ROOT}/${albumFolder}/${ownerFolder}`;
    await AlbumsService.ensureFolderPath(account, archiveDir);
    const existing: string[] = await AlbumsService.existingNames(account, archiveDir);
    const archiveName: string = AlbumsService.uniquePhotoName(
      AlbumsService.normalizePhotoName(fileName, '', mimeType), existing);
    const bytes: ArrayBuffer | undefined = await CloudService.downloadBytes(account, sourcePath);
    if (bytes === undefined || bytes.byteLength === 0) {
      throw new Error('Failed to add photos: cannot read source file');
    }
    await CloudService.uploadFile(account, `${archiveDir}/${archiveName}`, bytes);
    const nested: AlbumAddOutcome = await AlbumsService.addPhoto(account, albumName,
      `${archiveDir}/${archiveName}`, fileName, mimeType, ownerName, ownerId, false, shared);
    return { added: nested.added, fallbackCopied: nested.added };
  }

  /** 从相册移除照片；只移除成员，不删除原文件 */
  static async removePhoto(account: CloudAccount, albumName: string, fileName: string,
    shared: boolean = false): Promise<void> {
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.albumFileUrl(account, albumName, fileName, shared), 'DELETE',
      HttpService.davHeadersWithoutDepth(account));
    if (response.code === 404) {
      return;
    }
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to remove photo from album (HTTP ${response.code})`);
    }
  }

  /** 设置相册照片收藏（相册 DAV 节点 PROPPATCH；服务端仅允许文件所有者） */
  static async setPhotoFavorite(account: CloudAccount, album: PhotoAlbum,
    photo: CloudFile, favorite: boolean): Promise<void> {
    const url: string = photo.hrefPath.length > 0
      ? AlbumsService.hrefUrl(account, photo.hrefPath)
      : AlbumsService.albumFileUrl(account, album.name, photo.name, album.sharedHome);
    const value: string = favorite ? '1' : '0';
    const body: string =
      '<?xml version="1.0" encoding="UTF-8"?>' +
      '<d:propertyupdate xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      `<d:set><d:prop><oc:favorite>${value}</oc:favorite></d:prop></d:set>` +
      '</d:propertyupdate>';
    const response: HttpTextResult = await HttpService.sendText(url, 'PROPPATCH',
      HttpService.davHeadersWithoutDepth(account), body);
    if (response.code !== 200 && response.code !== 204 && response.code !== 207) {
      throw new Error(`Failed to update photo favorite (HTTP ${response.code})`);
    }
    if (response.code === 207 && /HTTP\/[0-9.]+\s+(403|424)/.test(response.text)) {
      throw new Error('Failed to update photo favorite (permission denied)');
    }
  }

  /** 将 DAV href（可能含空格/Unicode）编码为完整 URL */
  private static hrefUrl(account: CloudAccount, hrefPath: string): string {
    const base: string = AlbumsService.serverBase(account.serverUrl);
    const clean: string = hrefPath.startsWith('/') ? hrefPath : `/${hrefPath}`;
    const encoded: string = clean.split('/')
      .map((part: string): string => encodeURIComponent(part))
      .join('/');
    return `${base}${encoded}`;
  }

  /** 解析相册 MULTISTATUS；sharedHome 表示来自 sharedalbums */
  private static parseAlbums(xml: string, account: CloudAccount,
    sharedHome: boolean = false): PhotoAlbum[] {
    const normalized: string = normalizeXml(xml);
    const responses: RegExpMatchArray | null = normalized.match(/<response[\s\S]*?<\/response>/g);
    if (responses === null) {
      return [];
    }
    const albums: PhotoAlbum[] = [];
    for (let index = 0; index < responses.length; index++) {
      const block: string = responses[index];
      const href: string = AlbumsService.tagValue(block, 'href');
      // albums/ 与 sharedalbums/ 集合自身也会出现在 Depth:1 响应中；
      // 用精确路径而非后缀判断，避免误伤名为 albums/sharedalbums 的相册
      if (href.length === 0 || isAlbumHomeHref(href)) {
        continue;
      }
      if (!AlbumsService.albumResponseSucceeded(block)) {
        hilog.warn(0x0001, 'Albums', 'skip album href=%{public}s', href);
        continue;
      }
      const album: PhotoAlbum = createEmptyPhotoAlbum();
      album.account = account.userId;
      album.href = href;
      album.name = AlbumsService.albumName(href);
      if (album.name.length === 0) {
        continue;
      }
      album.lastPhotoId = AlbumsService.tagValue(block, 'last-photo');
      album.itemCount = AlbumsService.numberOf(AlbumsService.tagValue(block, 'nbItems'));
      album.location = AlbumsService.tagValue(block, 'location');
      album.dateRange = AlbumsService.tagValue(block, 'dateRange');
      album.collaborators = AlbumsService.tagValue(block, 'collaborators');
      album.collaboratorList = AlbumsService.parseCollaborators(album.collaborators);
      album.albumId = AlbumsService.tagValue(block, 'album-id');
      if (album.albumId.length === 0) {
        album.albumId = AlbumsService.tagValue(block, 'fileid');
      }
      album.ownerId = AlbumsService.tagValue(block, 'owner-id');
      album.ownerDisplayName = AlbumsService.tagValue(block, 'owner-display-name');
      const selfId: string = account.userId.length > 0 ? account.userId : account.loginName;
      let selfIsCollaborator: boolean = false;
      for (let cIndex = 0; cIndex < album.collaboratorList.length; cIndex++) {
        if (album.collaboratorList[cIndex].principalId === selfId) {
          selfIsCollaborator = true;
          break;
        }
      }
      // owner-id 缺失时退化判断：协作者列表中不含当前账号，视为自己的相册
      album.isOwnedByMe = album.ownerId.length > 0
        ? album.ownerId === selfId : !selfIsCollaborator;
      album.isShared = album.collaboratorList.length > 0 ||
        (album.ownerId.length > 0 && !album.isOwnedByMe);
      album.canManageShares = album.isOwnedByMe;
      album.permissions = AlbumsService.tagValue(block, 'permissions');
      if (sharedHome) {
        // sharedalbums 只包含他人共享给我的相册；协作者属性只返回所有者
        album.sharedHome = true;
        album.isShared = true;
        album.isOwnedByMe = false;
        album.canManageShares = false;
        if (album.collaboratorList.length > 0) {
          const owner: AlbumCollaborator = album.collaboratorList[0];
          album.ownerId = owner.principalId;
          album.ownerDisplayName = owner.displayName;
        }
      }
      const range = AlbumsService.parseDateRange(album.dateRange);
      album.startDate = range.start;
      album.endDate = range.end;
      album.modifiedAt = AlbumsService.dateOf(AlbumsService.tagValue(block, 'getlastmodified'));
      album.createdAt = AlbumsService.dateOf(AlbumsService.tagValue(block, 'creationdate'));
      if (album.createdAt <= 0) {
        album.createdAt = AlbumsService.dateOf(AlbumsService.tagValue(block, 'creation_time'));
      }
      albums.push(album);
    }
    return albums;
  }

  /** 响应块中只要存在任一 2xx propstat 即视为有效节点 */
  private static albumResponseSucceeded(block: string): boolean {
    const statuses: RegExpMatchArray | null =
      block.match(/<status[^>]*>[\s\S]*?<\/status>/g);
    if (statuses === null) {
      return true;
    }
    for (let index = 0; index < statuses.length; index++) {
      if (/HTTP\/[0-9.]+\s+2\d\d/.test(statuses[index])) {
        return true;
      }
    }
    return false;
  }

  /** 解析 nc:collaborators（兼容 XML 与旧版 JSON 两种返回） */
  static parseCollaborators(raw: string): AlbumCollaborator[] {
    const text: string = raw.trim();
    if (text.length === 0) {
      return [];
    }
    if (text.startsWith('[')) {
      return AlbumsService.parseJsonCollaborators(text);
    }
    return AlbumsService.parseXmlCollaborators(text);
  }

  /** 解析 XML 形态的 nc:collaborators（Nextcloud 30+） */
  private static parseXmlCollaborators(text: string): AlbumCollaborator[] {
    const blocks: RegExpMatchArray | null =
      text.match(/<(?:[A-Za-z0-9_.-]+:)?collaborator[\s\S]*?<\/(?:[A-Za-z0-9_.-]+:)?collaborator>/g);
    if (blocks === null) {
      return [];
    }
    const result: AlbumCollaborator[] = [];
    for (let index = 0; index < blocks.length; index++) {
      const block: string = blocks[index];
      const principalId: string = AlbumsService.tagValue(block, 'id');
      if (principalId.length === 0) {
        continue;
      }
      const label: string = AlbumsService.tagValue(block, 'label');
      const typeValue: string = AlbumsService.tagValue(block, 'type');
      const type: string = typeValue === '1' ? 'group' : 'user';
      result.push({
        shareId: principalId,
        principalId: principalId,
        displayName: label.length > 0 ? label : principalId,
        type: type,
        permissions: 3,
        canEdit: true,
        isOwner: false
      });
    }
    return result;
  }

  /** 解析旧版 JSON 形态的 nc:collaborators */
  private static parseJsonCollaborators(text: string): AlbumCollaborator[] {
    let parsed: AlbumCollaboratorRaw[] | null = null;
    try {
      const value = JSON.parse(text) as AlbumCollaboratorRaw[];
      if (Array.isArray(value)) {
        parsed = value;
      }
    } catch (error) {
      return [];
    }
    if (parsed === null) {
      return [];
    }
    const result: AlbumCollaborator[] = [];
    for (let index = 0; index < parsed.length; index++) {
      const item: AlbumCollaboratorRaw = parsed[index];
      const principalId: string = item.user !== undefined ? item.user
        : (item.shareWith !== undefined ? item.shareWith
          : (item.principal !== undefined ? item.principal : ''));
      let shareId: string = '';
      if (item.id !== undefined) {
        shareId = `${item.id}`;
      } else if (item.shareId !== undefined) {
        shareId = `${item.shareId}`;
      } else {
        shareId = principalId;
      }
      const displayName: string = item.displayname !== undefined ? item.displayname
        : (item.displayName !== undefined ? item.displayName : principalId);
      let type: string = 'user';
      if (item.type !== undefined) {
        if (typeof item.type === 'number') {
          type = item.type === 1 ? 'group' : 'user';
        } else {
          type = item.type;
        }
      } else if (item.shareType !== undefined) {
        type = item.shareType === 1 ? 'group' : 'user';
      }
      const permissions: number = item.permissions !== undefined ? item.permissions : 1;
      result.push({
        shareId: shareId,
        principalId: principalId,
        displayName: displayName.length > 0 ? displayName : principalId,
        type: type,
        permissions: permissions,
        canEdit: (permissions & 3) === 3,
        isOwner: item.isOwner === true || item.owner === true
      });
    }
    return result;
  }

  /** 重新读取单个相册的 DAV 协作者（写回后刷新使用） */
  static async fetchAlbumCollaborators(account: CloudAccount,
    albumName: string, shared: boolean = false): Promise<AlbumCollaborator[]> {
    const response: HttpTextResult = await HttpService.sendText(
      AlbumsService.albumUrl(account, albumName, shared), 'PROPFIND',
      HttpService.davHeaders(account, '0'), ALBUM_BODY);
    if (response.code !== 207 && response.code !== 200) {
      throw new Error(`Failed to load album collaborators (HTTP ${response.code})`);
    }
    const normalized: string = normalizeXml(response.text);
    const responses: RegExpMatchArray | null = normalized.match(/<response[\s\S]*?<\/response>/g);
    if (responses === null || responses.length === 0) {
      return [];
    }
    const raw: string = AlbumsService.tagValue(responses[0], 'collaborators');
    return AlbumsService.parseCollaborators(raw);
  }

  /** 从 href 取相册名 */
  private static albumName(href: string): string {
    let value: string = href;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    const index: number = value.lastIndexOf('/');
    const name: string = index >= 0 ? value.substring(index + 1) : value;
    try {
      return decodeURIComponent(name);
    } catch (error) {
      return name;
    }
  }

  /** 读取标签文本（兼容带命名空间前缀的标签） */
  static tagValue(block: string, tag: string): string {
    const pattern = new RegExp(
      `<(?:[A-Za-z0-9_.-]+:)?${tag}[^>]*>([\\s\\S]*?)<\\/(?:[A-Za-z0-9_.-]+:)?${tag}>`);
    const result = block.match(pattern);
    if (result === null || result.length < 2) {
      return '';
    }
    return unescapeXml(result[1]).trim();
  }

  /** 解析 WebDAV 日期或 Unix 时间戳 */
  private static dateOf(value: string): number {
    const text: string = value.trim();
    if (text.length === 0) {
      return 0;
    }
    const numeric: number = Number(text);
    if (Number.isFinite(numeric)) {
      if (numeric <= 0) {
        return 0;
      }
      return numeric > 100000000000 ? numeric : numeric * 1000;
    }
    const parsed: number = Date.parse(text);
    return Number.isFinite(parsed) ? parsed : 0;
  }

  /** 数字转换 */
  private static numberOf(value: string): number {
    const parsed: number = Number(value);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
  }

  /** 解析 dateRange JSON */
  private static parseDateRange(value: string): AlbumDateRange {
    if (value.length === 0) {
      return { start: 0, end: 0 };
    }
    try {
      const parsed = JSON.parse(value) as AlbumDateRangeRaw;
      const start: number = AlbumsService.numberOrZero(parsed.start);
      const end: number = AlbumsService.numberOrZero(parsed.end);
      return { start: start, end: end };
    } catch (error) {
      return { start: 0, end: 0 };
    }
  }

  /** 可空数字转 number */
  private static numberOrZero(value: number | null | undefined): number {
    if (value === undefined || value === null || !Number.isFinite(value) || value <= 0) {
      return 0;
    }
    return value;
  }

  /** 服务器地址去尾斜杠 */
  private static serverBase(serverUrl: string): string {
    let value: string = serverUrl;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }
}
