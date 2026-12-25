/**
 * 相册协作共享服务。
 * 优先使用相册 DAV 节点的 nc:collaborators（Nextcloud Photos 协作相册）；
 * 旧版 Photos REST 接口作为兼容后备，均不可用时降级为只读。
 * 写操作仅在用户主动触发时调用，失败不做静默修改。
 */

import { rcp } from '@kit.RemoteCommunicationKit';
import { CloudAccount } from '../model/Models';
import { AlbumCollaborator, PhotoAlbum } from '../model/PhotoAlbum';
import { ShareeItem } from '../model/Models';
import { HttpService, HttpTextResult } from './HttpService';
import { AlbumsService } from './AlbumsService';
import { albumKeyOf } from '../common/AlbumIdentity';

/** 共享写后端 */
export type AlbumShareBackend = 'photos-api' | 'dav' | 'none';

/** 协作者原始结构（字段跨版本兼容） */
interface AlbumShareRaw {
  id?: number | string;
  shareId?: number | string;
  user?: string;
  shareWith?: string;
  displayname?: string;
  displayName?: string;
  type?: number | string;
  shareType?: number;
  permissions?: number;
  isOwner?: boolean;
  owner?: boolean;
}

/** DAV 协作者写回 JSON 项（服务端以 JSON 字符串存入 nc:collaborators） */
interface AlbumCollaboratorWriteItem {
  id: string;
  label: string;
  type: number;
}

/** 共享列表响应 */
interface AlbumShareListEnvelope {
  ocs?: AlbumShareListOcs;
}

interface AlbumShareListOcs {
  data?: AlbumShareRaw[];
}

/** 相册列表响应（用于解析 albumId） */
interface PhotosAlbumRaw {
  album_id?: number | string;
  albumId?: number | string;
  id?: number | string;
  fileid?: number | string;
  name?: string;
  albumName?: string;
  filename?: string;
  basename?: string;
}

interface PhotosAlbumListEnvelope {
  ocs?: PhotosAlbumListOcs;
}

interface PhotosAlbumListOcs {
  data?: PhotosAlbumRaw[];
}

export class AlbumShareService {
  private static readonly probes: Map<string, AlbumShareBackend> = new Map<string, AlbumShareBackend>();
  /** 已探测到的相册共享集合地址（不含 shareId） */
  private static readonly collectionUrls: Map<string, string> = new Map<string, string>();
  private static readonly ROUTE_NAMES: string[] = ['share', 'shares', 'collaborators'];

  /** 服务端地址去尾斜杠 */
  private static serverBase(serverUrl: string): string {
    let value: string = serverUrl;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /** Photos 应用 API 根候选（index.php 与 OCS 两种部署形态） */
  private static apiBases(account: CloudAccount): string[] {
    const base: string = AlbumShareService.serverBase(account.serverUrl);
    return [
      `${base}/index.php/apps/photos/api/v1`,
      `${base}/ocs/v2.php/apps/photos/api/v1`
    ];
  }

  /** 能力缓存键 */
  private static keyOf(account: CloudAccount, album: PhotoAlbum): string {
    return `${account.serverUrl}|${account.userId}|${albumKeyOf(album)}`;
  }

  /** 清除能力缓存（相册列表刷新后可调用） */
  static clearProbeCache(): void {
    AlbumShareService.probes.clear();
    AlbumShareService.collectionUrls.clear();
  }

  /** 相册 DAV 地址（诊断与共享写回均以该地址为准） */
  private static albumDavUrl(account: CloudAccount, album: PhotoAlbum): string {
    const home: string = album.sharedHome ? 'sharedalbums' : 'albums';
    return `${AlbumShareService.serverBase(account.serverUrl)}/remote.php/dav/photos/` +
      `${encodeURIComponent(account.userId)}/${home}/${encodeURIComponent(album.name)}/`;
  }

  /** 响应头值转文本 */
  private static headerText(value: string | string[] | undefined): string {
    if (value === undefined) {
      return '';
    }
    if (typeof value === 'string') {
      return value;
    }
    return value.join(',');
  }

  /** 探测相册共享写能力（只读请求） */
  static async probe(account: CloudAccount, album: PhotoAlbum): Promise<AlbumShareBackend> {
    const key: string = AlbumShareService.keyOf(account, album);
    const cached: AlbumShareBackend | undefined = AlbumShareService.probes.get(key);
    if (cached !== undefined) {
      return cached;
    }
    let backend: AlbumShareBackend = 'none';
    if (await AlbumShareService.supportsDavCollaborators(account, album)) {
      backend = 'dav';
    } else {
      const collectionUrl: string = await AlbumShareService.resolveCollectionUrl(account, album);
      backend = collectionUrl.length > 0 ? 'photos-api' : 'none';
    }
    AlbumShareService.probes.set(key, backend);
    return backend;
  }

  /** 相册 DAV 节点是否支持 PROPPATCH（Nextcloud Photos 协作相册） */
  private static async supportsDavCollaborators(account: CloudAccount,
    album: PhotoAlbum): Promise<boolean> {
    const session: rcp.Session = rcp.createSession();
    try {
      const request: rcp.Request = new rcp.Request(
        AlbumShareService.albumDavUrl(account, album), 'OPTIONS',
        HttpService.davHeadersWithoutDepth(account));
      const response = await session.fetch(request);
      if (response.statusCode !== 200 && response.statusCode !== 204) {
        return false;
      }
      const allow: string | string[] | undefined = response.headers['allow'];
      const methods: string = AlbumShareService.headerText(allow).toUpperCase();
      return methods.indexOf('PROPPATCH') >= 0;
    } catch (error) {
      return false;
    } finally {
      session.close();
    }
  }

  /** 探测并缓存共享集合地址：兼容不同路由名与 API 根 */
  private static async resolveCollectionUrl(account: CloudAccount,
    album: PhotoAlbum): Promise<string> {
    const key: string = AlbumShareService.keyOf(account, album);
    const cached: string | undefined = AlbumShareService.collectionUrls.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const albumId: string = album.albumId.length > 0
      ? album.albumId : await AlbumShareService.resolveAlbumId(account, album);
    if (albumId.length === 0) {
      return '';
    }
    const bases: string[] = AlbumShareService.apiBases(account);
    for (let baseIndex = 0; baseIndex < bases.length; baseIndex++) {
      for (let routeIndex = 0; routeIndex < AlbumShareService.ROUTE_NAMES.length; routeIndex++) {
        const url: string = `${bases[baseIndex]}/albums/${encodeURIComponent(albumId)}/` +
          `${AlbumShareService.ROUTE_NAMES[routeIndex]}?format=json`;
        try {
          const response: HttpTextResult = await HttpService.sendText(
            url, 'GET', AlbumShareService.jsonHeaders(account));
          if (response.code === 200 || response.code === 201) {
            AlbumShareService.collectionUrls.set(key, url.substring(0, url.indexOf('?')));
            return url.substring(0, url.indexOf('?'));
          }
        } catch (error) {
          // 尝试下一个候选
        }
      }
    }
    return '';
  }

  /** 解析服务端相册 ID：优先 DAV albumId，其次 Photos 相册列表按名称匹配 */
  static async resolveAlbumId(account: CloudAccount, album: PhotoAlbum): Promise<string> {
    if (album.albumId.length > 0) {
      return album.albumId;
    }
    const bases: string[] = AlbumShareService.apiBases(account);
    for (let baseIndex = 0; baseIndex < bases.length; baseIndex++) {
      const url: string = `${bases[baseIndex]}/albums?format=json`;
      try {
        const response: HttpTextResult = await HttpService.sendText(
          url, 'GET', AlbumShareService.jsonHeaders(account));
        if (response.code !== 200) {
          continue;
        }
        const rawList: PhotosAlbumRaw[] = AlbumShareService.parseAlbumList(response.text);
        for (let index = 0; index < rawList.length; index++) {
          const item: PhotosAlbumRaw = rawList[index];
          let name: string = item.name !== undefined ? item.name
            : (item.albumName !== undefined ? item.albumName
              : (item.filename !== undefined ? item.filename
                : (item.basename !== undefined ? item.basename : '')));
          while (name.startsWith('/')) {
            name = name.substring(1);
          }
          while (name.endsWith('/')) {
            name = name.substring(0, name.length - 1);
          }
          if (name !== album.name) {
            continue;
          }
          if (item.album_id !== undefined) {
            return `${item.album_id}`;
          }
          if (item.albumId !== undefined) {
            return `${item.albumId}`;
          }
          if (item.id !== undefined) {
            return `${item.id}`;
          }
          if (item.fileid !== undefined) {
            return `${item.fileid}`;
          }
        }
      } catch (error) {
        // 尝试下一个 API 根
      }
    }
    return '';
  }

  /** 读取协作者：DAV 优先，旧版 Photos API 作为兼容后端 */
  static async listCollaborators(account: CloudAccount, album: PhotoAlbum): Promise<AlbumCollaborator[]> {
    const backend: AlbumShareBackend = await AlbumShareService.probe(account, album);
    if (backend === 'dav') {
      try {
        return await AlbumsService.fetchAlbumCollaborators(account, album.name, album.sharedHome);
      } catch (error) {
        return album.collaboratorList;
      }
    }
    if (backend === 'none') {
      return album.collaboratorList;
    }
    const collectionUrl: string = await AlbumShareService.resolveCollectionUrl(account, album);
    if (collectionUrl.length === 0) {
      return album.collaboratorList;
    }
    try {
      const response: HttpTextResult = await HttpService.sendText(
        `${collectionUrl}?format=json`, 'GET', AlbumShareService.jsonHeaders(account));
      if (response.code !== 200 && response.code !== 201) {
        return album.collaboratorList;
      }
      const raw: AlbumShareRaw[] = AlbumShareService.parseShareList(response.text);
      if (raw.length === 0) {
        return album.collaboratorList;
      }
      return AlbumShareService.mapCollaborators(raw);
    } catch (error) {
      return album.collaboratorList;
    }
  }

  /** 添加协作者 */
  static async addCollaborator(account: CloudAccount, album: PhotoAlbum,
    sharee: ShareeItem, canEdit: boolean): Promise<AlbumCollaborator> {
    const backend: AlbumShareBackend = await AlbumShareService.probe(account, album);
    if (backend === 'dav') {
      const list: AlbumCollaborator[] =
        await AlbumsService.fetchAlbumCollaborators(account, album.name, album.sharedHome);
      for (let index = 0; index < list.length; index++) {
        if (list[index].principalId === sharee.id) {
          return list[index];
        }
      }
      const added: AlbumCollaborator = AlbumShareService.collaboratorOf(sharee, true, 3);
      list.push(added);
      await AlbumShareService.writeDavCollaborators(account, album, list);
      return added;
    }
    if (backend === 'none') {
      throw new Error('Album sharing is not supported by this server');
    }
    const collectionUrl: string = await AlbumShareService.resolveCollectionUrl(account, album);
    if (collectionUrl.length === 0) {
      throw new Error('Album sharing is not supported by this server');
    }
    const shareType: number = sharee.shareType === 1 ? 1 : 0;
    const permissions: number = canEdit ? 3 : 1;
    const body: string = `shareWith=${encodeURIComponent(sharee.id)}` +
      `&shareType=${shareType}&permissions=${permissions}`;
    const headers = AlbumShareService.jsonHeaders(account);
    headers['content-type'] = 'application/x-www-form-urlencoded';
    const response: HttpTextResult = await HttpService.sendText(
      `${collectionUrl}?format=json`, 'POST', headers, body);
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to add album collaborator (HTTP ${response.code})`);
    }
    return AlbumShareService.collaboratorOf(sharee, canEdit, permissions);
  }

  /** 更新协作者权限 */
  static async updateCollaborator(account: CloudAccount, album: PhotoAlbum,
    collaborator: AlbumCollaborator, canEdit: boolean): Promise<void> {
    const backend: AlbumShareBackend = await AlbumShareService.probe(account, album);
    if (backend === 'dav') {
      throw new Error('Album collaborator permissions are not supported by this server');
    }
    if (backend === 'none') {
      throw new Error('Album sharing is not supported by this server');
    }
    const collectionUrl: string = await AlbumShareService.resolveCollectionUrl(account, album);
    if (collectionUrl.length === 0) {
      throw new Error('Album sharing is not supported by this server');
    }
    if (collaborator.shareId.length === 0) {
      throw new Error('Missing album share id');
    }
    const permissions: number = canEdit ? 3 : 1;
    const headers = AlbumShareService.jsonHeaders(account);
    headers['content-type'] = 'application/x-www-form-urlencoded';
    const response: HttpTextResult = await HttpService.sendText(
      `${collectionUrl}/${encodeURIComponent(collaborator.shareId)}?format=json`,
      'PUT', headers, `permissions=${permissions}`);
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to update album collaborator (HTTP ${response.code})`);
    }
  }

  /** 移除协作者 */
  static async removeCollaborator(account: CloudAccount, album: PhotoAlbum,
    collaborator: AlbumCollaborator): Promise<void> {
    const backend: AlbumShareBackend = await AlbumShareService.probe(account, album);
    if (backend === 'dav') {
      const current: AlbumCollaborator[] =
        await AlbumsService.fetchAlbumCollaborators(account, album.name, album.sharedHome);
      const remaining: AlbumCollaborator[] = [];
      for (let index = 0; index < current.length; index++) {
        if (current[index].principalId !== collaborator.principalId) {
          remaining.push(current[index]);
        }
      }
      if (remaining.length === current.length) {
        return;
      }
      await AlbumShareService.writeDavCollaborators(account, album, remaining);
      return;
    }
    if (backend === 'none') {
      throw new Error('Album sharing is not supported by this server');
    }
    const collectionUrl: string = await AlbumShareService.resolveCollectionUrl(account, album);
    if (collectionUrl.length === 0) {
      throw new Error('Album sharing is not supported by this server');
    }
    if (collaborator.shareId.length === 0) {
      throw new Error('Missing album share id');
    }
    const response: HttpTextResult = await HttpService.sendText(
      `${collectionUrl}/${encodeURIComponent(collaborator.shareId)}?format=json`,
      'DELETE', AlbumShareService.jsonHeaders(account));
    if (response.code === 404) {
      return;
    }
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to remove album collaborator (HTTP ${response.code})`);
    }
  }

  /** 通过 DAV PROPPATCH 整体写回协作者列表 */
  private static async writeDavCollaborators(account: CloudAccount, album: PhotoAlbum,
    list: AlbumCollaborator[]): Promise<void> {
    const items: AlbumCollaboratorWriteItem[] = [];
    for (let index = 0; index < list.length; index++) {
      const item: AlbumCollaborator = list[index];
      items.push({
        id: item.principalId,
        label: item.displayName,
        type: item.type === 'group' ? 1 : 0
      });
    }
    const json: string = JSON.stringify(items);
    const body: string = '<?xml version="1.0" encoding="UTF-8"?>' +
      '<d:propertyupdate xmlns:d="DAV:" xmlns:nc="http://nextcloud.org/ns">' +
      '<d:set><d:prop>' +
      `<nc:collaborators>${AlbumShareService.escapeXml(json)}</nc:collaborators>` +
      '</d:prop></d:set></d:propertyupdate>';
      const response: HttpTextResult = await HttpService.sendText(
        AlbumShareService.albumDavUrl(account, album), 'PROPPATCH',
        HttpService.davHeadersWithoutDepth(account), body);
    if (response.code !== 207 && response.code !== 200 && response.code !== 204) {
      throw new Error(`Failed to update album collaborators (HTTP ${response.code})`);
    }
    if (response.code === 207 && response.text.indexOf('424 Failed Dependency') >= 0) {
      throw new Error('Failed to update album collaborators (property rejected)');
    }
  }

  /** XML 文本转义 */
  private static escapeXml(value: string): string {
    return value.replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&apos;');
  }

  /** JSON/表单请求头 */
  private static jsonHeaders(account: CloudAccount): rcp.RequestHeaders {
    const headers = HttpService.ocsHeaders(account);
    headers['accept'] = 'application/json';
    return headers;
  }

  /** 解析共享列表（兼容裸数组与 OCS 包裹） */
  private static parseShareList(text: string): AlbumShareRaw[] {
    try {
      const bare = JSON.parse(text) as AlbumShareRaw[];
      if (Array.isArray(bare)) {
        return bare;
      }
    } catch (error) {
      // 继续尝试 OCS 包裹
    }
    try {
      const envelope = JSON.parse(text) as AlbumShareListEnvelope;
      if (envelope.ocs !== undefined && envelope.ocs.data !== undefined &&
        Array.isArray(envelope.ocs.data)) {
        return envelope.ocs.data;
      }
    } catch (error) {
      return [];
    }
    return [];
  }

  /** 解析相册列表（兼容裸数组与 OCS 包裹） */
  private static parseAlbumList(text: string): PhotosAlbumRaw[] {
    try {
      const bare = JSON.parse(text) as PhotosAlbumRaw[];
      if (Array.isArray(bare)) {
        return bare;
      }
    } catch (error) {
      // 继续尝试 OCS 包裹
    }
    try {
      const envelope = JSON.parse(text) as PhotosAlbumListEnvelope;
      if (envelope.ocs !== undefined && envelope.ocs.data !== undefined &&
        Array.isArray(envelope.ocs.data)) {
        return envelope.ocs.data;
      }
    } catch (error) {
      return [];
    }
    return [];
  }

  /** 映射服务端协作者 */
  private static mapCollaborators(raw: AlbumShareRaw[]): AlbumCollaborator[] {
    const result: AlbumCollaborator[] = [];
    for (let index = 0; index < raw.length; index++) {
      const item: AlbumShareRaw = raw[index];
      const principalId: string = item.user !== undefined ? item.user
        : (item.shareWith !== undefined ? item.shareWith : '');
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

  /** 由 sharee 构造协作者 */
  private static collaboratorOf(sharee: ShareeItem, canEdit: boolean,
    permissions: number): AlbumCollaborator {
    return {
      shareId: sharee.id,
      principalId: sharee.id,
      displayName: sharee.displayName.length > 0 ? sharee.displayName : sharee.id,
      type: sharee.shareType === 1 ? 'group' : 'user',
      permissions: permissions,
      canEdit: canEdit,
      isOwner: false
    };
  }
}
