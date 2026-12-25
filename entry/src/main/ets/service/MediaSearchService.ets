/**
 * 媒体搜索服务。
 * 使用 Nextcloud WebDAV SEARCH（d:basicsearch）按日期区间查找图片/视频；
 * 服务器不支持分页头时，按最旧日期继续向前翻页，保证时间线连续。
 */

import { CloudAccount } from '../model/Models';
import { MediaItem, createEmptyMediaItem, mediaDate } from '../model/MediaItem';
import { HttpService, HttpTextHeaderResult } from './HttpService';
import { normalizeXml, unescapeXml } from './DavParser';
import { AppError } from '../common/AppError';

/** 媒体日期查询字段：文件修改时间 */
export const MEDIA_DATE_FIELD_MODIFIED: string = 'getlastmodified';
/** 媒体日期查询字段：原图拍摄时间 */
export const MEDIA_DATE_FIELD_ORIGINAL: string = 'nc:metadata-photos-original_date_time';

/** 搜索结果 */
export interface MediaSearchResult {
  items: MediaItem[];
  /** 是否还有更早的数据 */
  hasMore: boolean;
  /** 下一页 token（空表示服务端未启用分页） */
  nextToken: string;
  /** 下一页 offset */
  nextOffset: number;
  /** 服务端是否启用了 token/offset 分页 */
  serverPaginated: boolean;
}

/** 单页搜索结果 */
export interface MediaPageResult {
  items: MediaItem[];
  nextToken: string;
  nextOffset: number;
  hasMore: boolean;
  serverPaginated: boolean;
  oldestMs: number;
}

/** 媒体搜索服务 */
export class MediaSearchService {
  private static readonly PAGE_SIZE: number = 300;
  private static readonly MAX_LIMIT: number = 1200;
  private static readonly MAX_PAGES: number = 12;
  private static readonly HEADER_PAGINATE: string = 'x-nc-paginate';
  private static readonly HEADER_TOKEN: string = 'x-nc-paginate-token';
  private static readonly HEADER_OFFSET: string = 'x-nc-paginate-offset';
  /** 已探测「原图日期属性不可用于 SEARCH」的服务器 */
  private static originalDateUnsupported: Set<string> = new Set<string>();

  /** 默认分页大小 */
  static pageSize(): number {
    return MediaSearchService.PAGE_SIZE;
  }

  /** 是否明确是服务端拒绝原图日期属性（而非网络/临时错误） */
  private static isOriginalDateRejected(error: Object): boolean {
    if (error instanceof AppError) {
      return false;
    }
    const message: string = error instanceof Error ? error.message : '';
    return message.indexOf('HTTP 400') >= 0 || message.indexOf('HTTP 422') >= 0 ||
      message.indexOf('HTTP 501') >= 0;
  }

  /** 搜索媒体；lastDate 为 0 表示一直向更早翻页 */
  static async search(account: CloudAccount, mediaPath: string, firstDate: number,
    lastDate: number, paginate: boolean = true, ownerId: string = '',
    ownerIds: string[] = [], dateField: string = MEDIA_DATE_FIELD_MODIFIED): Promise<MediaSearchResult> {
    const items: MediaItem[] = [];
    const seen: Set<string> = new Set();
    let upper: number = firstDate > 0 ? firstDate : Date.now() + 86400000;
    let lower: number = lastDate;
    let hasMore: boolean = false;
    let pages: number = 0;
    let limit: number = MediaSearchService.PAGE_SIZE;
    let token: string = '';
    let offset: number = 0;
    let nextToken: string = '';
    let nextOffset: number = 0;
    let serverPaginated: boolean = false;
    let lastToken: string = '';
    let activeDateField: string = dateField;
    if (activeDateField === MEDIA_DATE_FIELD_ORIGINAL &&
      MediaSearchService.originalDateUnsupported.has(account.serverUrl)) {
      activeDateField = MEDIA_DATE_FIELD_MODIFIED;
    }
    while (pages < MediaSearchService.MAX_PAGES) {
      pages = pages + 1;
      let page: MediaPageResult | null = null;
      try {
        page = await MediaSearchService.fetchPage(
          account, mediaPath, upper, lower, limit, token, offset, ownerId, ownerIds, activeDateField);
      } catch (error) {
        if (activeDateField === MEDIA_DATE_FIELD_ORIGINAL &&
          MediaSearchService.isOriginalDateRejected(error)) {
          // 原图日期属性明确不支持用于 SEARCH：回退到修改时间并记忆该服务器
          MediaSearchService.originalDateUnsupported.add(account.serverUrl);
          activeDateField = MEDIA_DATE_FIELD_MODIFIED;
          token = '';
          offset = 0;
          continue;
        }
        throw error instanceof Error ? error : new Error('Media search failed');
      }
      if (page === null) {
        continue;
      }
      serverPaginated = page.serverPaginated;
      nextToken = page.nextToken;
      nextOffset = page.nextOffset;
      let added: number = 0;
      for (let index = 0; index < page.items.length; index++) {
        const item: MediaItem = page.items[index];
        if (!seen.has(item.fileId)) {
          seen.add(item.fileId);
          items.push(item);
          added = added + 1;
        }
      }
      if (!page.hasMore) {
        hasMore = false;
        break;
      }
      hasMore = true;
      if (!paginate) {
        break;
      }
      if (page.serverPaginated) {
        if (page.nextToken.length === 0) {
          serverPaginated = false;
          token = '';
          offset = 0;
          nextToken = '';
          nextOffset = 0;
        } else if (page.nextToken === lastToken && added === 0) {
          break;
        } else {
          lastToken = page.nextToken;
          token = page.nextToken;
          offset = page.nextOffset;
          continue;
        }
      }
      token = '';
      offset = 0;
      if (added === 0) {
        if (limit < MediaSearchService.MAX_LIMIT) {
          limit = Math.min(limit * 2, MediaSearchService.MAX_LIMIT);
          continue;
        }
        break;
      }
      let oldest: number = Number.MAX_SAFE_INTEGER;
      for (let index = 0; index < page.items.length; index++) {
        const itemDate: number = MediaSearchService.itemDate(page.items[index], activeDateField);
        if (itemDate > 0 && itemDate < oldest) {
          oldest = itemDate;
        }
      }
      if (oldest === Number.MAX_SAFE_INTEGER || oldest <= lower) {
        break;
      }
      const nextLower: number = Math.max(0, oldest - 1000);
      if (nextLower >= upper) {
        break;
      }
      upper = oldest;
      lower = nextLower;
      limit = MediaSearchService.PAGE_SIZE;
    }
    items.sort((a: MediaItem, b: MediaItem): number => b.modifiedAt - a.modifiedAt);
    return {
      items: items,
      hasMore: hasMore,
      nextToken: serverPaginated ? nextToken : '',
      nextOffset: serverPaginated ? nextOffset : 0,
      serverPaginated: serverPaginated
    };
  }

  /** 拉取比 afterDate 更新的媒体（顶部增量/下拉刷新） */
  static async searchNewer(account: CloudAccount, mediaPath: string,
    afterDate: number, ownerId: string = '', ownerIds: string[] = []): Promise<MediaItem[]> {
    const result: MediaSearchResult = await MediaSearchService.search(
      account, mediaPath, Date.now() + 86400000, Math.max(0, afterDate), true, ownerId, ownerIds);
    return result.items;
  }

  /** 校验若干媒体是否仍存在，返回已失效的 fileId */
  static async missingIds(account: CloudAccount, items: MediaItem[]): Promise<string[]> {
    const missing: string[] = [];
    for (let index = 0; index < items.length; index++) {
      try {
        const exists: boolean = await MediaSearchService.exists(account, items[index].path);
        if (!exists) {
          missing.push(items[index].fileId);
        }
      } catch (error) {
        continue;
      }
    }
    return missing;
  }

  /** 检查媒体是否仍存在；只有明确的 404 才返回 false */
  static async exists(account: CloudAccount, path: string): Promise<boolean> {
    const base: string = MediaSearchService.serverBase(account.serverUrl);
    const encoded: string = path.split('/').map((part: string): string => encodeURIComponent(part)).join('/');
    const url: string = `${base}/remote.php/dav/files/${encodeURIComponent(account.userId)}/${encoded}`;
    const body: string = '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>';
    const result: HttpTextHeaderResult = await HttpService.sendTextWithHeaders(
      url, 'PROPFIND', HttpService.davHeaders(account, '0'), body);
    if (result.code === 404) {
      return false;
    }
    return true;
  }

  /** 单页搜索；优先使用服务端 token/offset 分页 */
  static async fetchPage(account: CloudAccount, mediaPath: string, firstDate: number,
    lastDate: number, limit: number = MediaSearchService.PAGE_SIZE,
    token: string = '', offset: number = 0, ownerId: string = '',
    ownerIds: string[] = [], dateField: string = MEDIA_DATE_FIELD_MODIFIED): Promise<MediaPageResult> {
    const base: string = MediaSearchService.serverBase(account.serverUrl);
    const url: string = `${base}/remote.php/dav/`;
    const scope: string = MediaSearchService.scopeHref(account, mediaPath);
    const body: string = MediaSearchService.buildBody(scope,
      MediaSearchService.formatDateLiteral(firstDate, dateField),
      MediaSearchService.formatDateLiteral(lastDate, dateField),
      limit, ownerId, ownerIds, dateField);
    const headers = HttpService.davHeadersWithoutDepth(account);
    headers['accept'] = 'text/xml, application/xml';
    headers[MediaSearchService.HEADER_PAGINATE] = 'true';
    if (token.length > 0) {
      headers[MediaSearchService.HEADER_TOKEN] = token;
    }
    if (offset > 0) {
      headers[MediaSearchService.HEADER_OFFSET] = `${offset}`;
    }
    const result: HttpTextHeaderResult = await HttpService.sendTextWithHeaders(url, 'SEARCH', headers, body);
    if (result.code !== 207 && result.code !== 200) {
      throw new Error(`Media search failed (HTTP ${result.code})`);
    }
    const items: MediaItem[] = MediaSearchService.parse(result.text, account);
    const paginateHeader: string = result.headers[MediaSearchService.HEADER_PAGINATE] ?? '';
    const nextToken: string = result.headers[MediaSearchService.HEADER_TOKEN] ?? '';
    let hasMore: boolean = items.length >= limit;
    if (paginateHeader === 'true') {
      hasMore = true;
    } else if (paginateHeader === 'false') {
      hasMore = false;
    }
    const serverPaginated: boolean = paginateHeader === 'true' && (nextToken.length > 0 || offset > 0);
    let oldestMs: number = 0;
    for (let index = 0; index < items.length; index++) {
      const itemDate: number = MediaSearchService.itemDate(items[index], dateField);
      if (itemDate > 0 && (oldestMs === 0 || itemDate < oldestMs)) {
        oldestMs = itemDate;
      }
    }
    return {
      items: items,
      nextToken: serverPaginated ? nextToken : '',
      nextOffset: serverPaginated ? offset + items.length : 0,
      hasMore: hasMore,
      serverPaginated: serverPaginated,
      oldestMs: oldestMs
    };
  }

  /** 可见范围校验：只取一页，不继续翻页 */
  static async searchRange(account: CloudAccount, mediaPath: string, newestMs: number,
    oldestMs: number, limit: number = 1000, ownerId: string = '',
    ownerIds: string[] = [], dateField: string = MEDIA_DATE_FIELD_MODIFIED): Promise<MediaPageResult> {
    return MediaSearchService.fetchPage(account, mediaPath, newestMs, oldestMs, limit, '',
      0, ownerId, ownerIds, dateField);
  }

  /** 按文件名搜索当前媒体范围 */
  static async searchByName(account: CloudAccount, mediaPath: string, term: string,
    limit: number = 100): Promise<MediaItem[]> {
    const keyword: string = term.trim();
    if (keyword.length === 0) {
      return [];
    }
    const base: string = MediaSearchService.serverBase(account.serverUrl);
    const url: string = `${base}/remote.php/dav/`;
    const scope: string = MediaSearchService.scopeHref(account, mediaPath);
    const body: string = MediaSearchService.buildNameBody(scope,
      MediaSearchService.escapeXml(keyword), limit);
    const headers = HttpService.davHeadersWithoutDepth(account);
    headers['accept'] = 'text/xml, application/xml';
    const result: HttpTextHeaderResult = await HttpService.sendTextWithHeaders(
      url, 'SEARCH', headers, body);
    if (result.code !== 207 && result.code !== 200) {
      throw new Error(`Media search failed (HTTP ${result.code})`);
    }
    return MediaSearchService.parse(result.text, account);
  }

  /** 构造按文件名搜索的请求体 */
  private static buildNameBody(scope: string, keyword: string, limit: number): string {
    return `<?xml version="1.0"?>
<d:searchrequest xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">
  <d:basicsearch>
    <d:select>
      <d:prop>
        <oc:id/>
        <oc:fileid/>
        <oc:favorite/>
        <oc:owner-id/>
        <oc:owner-display-name/>
        <oc:permissions/>
        <nc:mount-type/>
        <nc:is-encrypted/>
        <d:getetag/>
        <d:getlastmodified/>
        <nc:upload_time/>
        <nc:creation_time/>
        <oc:size/>
        <nc:has-preview/>
        <nc:metadata-photos-size/>
        <nc:metadata-files-live-photo/>
        <nc:metadata-photos-original_date_time/>
        <d:getcontenttype/>
      </d:prop>
    </d:select>
    <d:from>
      <d:scope>
        <d:href>${scope}</d:href>
        <d:depth>infinity</d:depth>
      </d:scope>
    </d:from>
    <d:where>
      <d:and>
        <d:or>
          <d:like><d:prop><d:getcontenttype/></d:prop><d:literal>image/%</d:literal></d:like>
          <d:like><d:prop><d:getcontenttype/></d:prop><d:literal>video/%</d:literal></d:like>
        </d:or>
        <d:like><d:prop><d:displayname/></d:prop><d:literal>%${keyword}%</d:literal></d:like>
      </d:and>
    </d:where>
    <d:orderby>
      <d:order><d:prop><d:getlastmodified/></d:prop><d:descending/></d:order>
    </d:orderby>
    <d:limit><d:nresults>${limit}</d:nresults></d:limit>
  </d:basicsearch>
</d:searchrequest>`;
  }

  /** XML 文本转义 */
  private static escapeXml(value: string): string {
    return value.replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&apos;');
  }

  /** 构造所有者过滤条件 */
  private static buildOwnerClause(ownerId: string, ownerIds: string[]): string {
    const ids: string[] = ownerIds.length > 0 ? ownerIds
      : (ownerId.length > 0 ? [ownerId] : []);
    if (ids.length === 0) {
      return '';
    }
    if (ids.length === 1) {
      return `<d:eq><d:prop><oc:owner-id/></d:prop>` +
        `<d:literal>${MediaSearchService.escapeXml(ids[0])}</d:literal></d:eq>`;
    }
    let clauses: string = '';
    for (let index = 0; index < ids.length; index++) {
      clauses += `<d:eq><d:prop><oc:owner-id/></d:prop>` +
        `<d:literal>${MediaSearchService.escapeXml(ids[index])}</d:literal></d:eq>`;
    }
    return `<d:or>${clauses}</d:or>`;
  }

  /** 构造 basicsearch 请求体 */
  private static buildBody(scope: string, firstDate: string, lastDate: string, limit: number,
    ownerId: string = '', ownerIds: string[] = [],
    dateField: string = MEDIA_DATE_FIELD_MODIFIED): string {
    const ownerClause: string = MediaSearchService.buildOwnerClause(ownerId, ownerIds);
    return `<?xml version="1.0"?>
<d:searchrequest xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">
  <d:basicsearch>
    <d:select>
      <d:prop>
        <oc:id/>
        <oc:fileid/>
        <oc:favorite/>
        <oc:owner-id/>
        <oc:owner-display-name/>
        <oc:permissions/>
        <nc:mount-type/>
        <nc:is-encrypted/>
        <d:getetag/>
        <d:getlastmodified/>
        <nc:upload_time/>
        <nc:creation_time/>
        <oc:size/>
        <nc:has-preview/>
        <nc:metadata-photos-size/>
        <nc:metadata-files-live-photo/>
        <nc:metadata-photos-original_date_time/>
        <d:getcontenttype/>
      </d:prop>
    </d:select>
    <d:from>
      <d:scope>
        <d:href>${scope}</d:href>
        <d:depth>infinity</d:depth>
      </d:scope>
    </d:from>
    <d:where>
      <d:and>
        <d:or>
          <d:like><d:prop><d:getcontenttype/></d:prop><d:literal>image/%</d:literal></d:like>
          <d:like><d:prop><d:getcontenttype/></d:prop><d:literal>video/%</d:literal></d:like>
        </d:or>
        <d:and>
          <d:lte><d:prop><${MediaSearchService.datePropTag(dateField)}/></d:prop><d:literal>${firstDate}</d:literal></d:lte>
          <d:gte><d:prop><${MediaSearchService.datePropTag(dateField)}/></d:prop><d:literal>${lastDate}</d:literal></d:gte>
        </d:and>
        ${ownerClause}
      </d:and>
    </d:where>
    <d:orderby>
      <d:order><d:prop><d:getlastmodified/></d:prop><d:descending/></d:order>
      <d:order><d:prop><d:displayname/></d:prop><d:descending/></d:order>
    </d:orderby>
    <d:limit><d:nresults>${limit}</d:nresults></d:limit>
  </d:basicsearch>
</d:searchrequest>`;
  }

  /** 解析 MULTISTATUS */
  private static parse(xml: string, account: CloudAccount): MediaItem[] {
    const normalized: string = normalizeXml(xml);
    const responses: RegExpMatchArray | null = normalized.match(/<response[\s\S]*?<\/response>/g);
    if (responses === null) {
      return [];
    }
    const items: MediaItem[] = [];
    for (let index = 0; index < responses.length; index++) {
      const block: string = responses[index];
      const href: string = MediaSearchService.tagValue(block, 'href');
      if (href.length === 0 || href.endsWith('/')) {
        continue;
      }
      let decoded: string = href;
      try {
        decoded = decodeURIComponent(href);
      } catch (error) {
        decoded = href;
      }
      const relative: string = MediaSearchService.relativeToRoot(decoded, account);
      if (relative.length === 0) {
        continue;
      }
      const mime: string = MediaSearchService.tagValue(block, 'getcontenttype');
      const livePhoto: string = MediaSearchService.tagValue(block, 'metadata-files-live-photo');
      const item: MediaItem = createEmptyMediaItem();
      item.fileId = MediaSearchService.tagValue(block, 'fileid');
      item.favorite = MediaSearchService.tagValue(block, 'favorite') === '1';
      item.ownerId = MediaSearchService.tagValue(block, 'owner-id');
      item.ownerDisplayName = MediaSearchService.tagValue(block, 'owner-display-name');
      item.path = relative;
      item.name = MediaSearchService.nameOf(relative);
      item.mimeType = mime;
      item.size = MediaSearchService.numberOf(MediaSearchService.tagValue(block, 'size'));
      item.etag = MediaSearchService.tagValue(block, 'getetag');
      item.permissions = MediaSearchService.tagValue(block, 'permissions');
      item.mountType = MediaSearchService.tagValue(block, 'mount-type');
      item.isEncrypted = MediaSearchService.tagValue(block, 'is-encrypted') === '1' ||
        MediaSearchService.tagValue(block, 'e2e-encrypted') === '1';
      item.modifiedAt = MediaSearchService.dateOf(block);
      const originalDate: number = MediaSearchService.originalDateOf(block);
      item.createdAt = originalDate > 0 ? originalDate : MediaSearchService.creationDateOf(block);
      const preview: string = MediaSearchService.tagValue(block, 'has-preview');
      item.hasPreview = preview === 'true' || preview === '1';
      item.isVideo = mime.toLowerCase().startsWith('video/');
      item.isLivePhoto = livePhoto.length > 0;
      const photoSize: string = MediaSearchService.tagValue(block, 'metadata-photos-size');
      const dims: RegExpMatchArray | null =
        photoSize.match(/<width>(\d+)<\/width>[\s\S]*?<height>(\d+)<\/height>/);
      if (dims !== null && dims.length >= 3) {
        item.width = Number(dims[1]);
        item.height = Number(dims[2]);
      }
      if (item.fileId.length === 0 || item.path.length === 0) {
        continue;
      }
      MediaSearchService.appendUnique(items, item);
    }
    return items;
  }

  /** 去重追加 */
  private static appendUnique(items: MediaItem[], item: MediaItem): void {
    for (let index = 0; index < items.length; index++) {
      if (items[index].fileId === item.fileId) {
        return;
      }
    }
    items.push(item);
  }

  /** 读取标签文本 */
  private static tagValue(block: string, tag: string): string {
    const pattern = new RegExp(`<${tag}[^>]*>([\\s\\S]*?)</${tag}>`);
    const result = block.match(pattern);
    if (result === null || result.length < 2) {
      return '';
    }
    return unescapeXml(result[1]).trim();
  }

  /** 读取文件时间，优先 getlastmodified，回退 upload_time */
  private static dateOf(block: string): number {
    const value: string = MediaSearchService.tagValue(block, 'getlastmodified');
    const parsed: number = Date.parse(value);
    if (Number.isFinite(parsed) && parsed > 0) {
      return parsed;
    }
    const upload: number = MediaSearchService.numberOf(MediaSearchService.tagValue(block, 'upload_time'));
    return upload > 0 ? upload * 1000 : 0;
  }

  /** 读取 Photos 原始拍摄时间，兼容秒/毫秒时间戳与 ISO 字符串 */
  private static originalDateOf(block: string): number {
    const raw: string = MediaSearchService.tagValue(block, 'metadata-photos-original_date_time');
    if (raw.length === 0) {
      return 0;
    }
    const numeric: number = Number(raw);
    if (Number.isFinite(numeric) && numeric > 0) {
      if (numeric > 1000000000000) {
        return numeric;
      }
      if (numeric > 1000000000) {
        return numeric * 1000;
      }
    }
    const normalized: string = raw.indexOf('T') >= 0 ? raw : raw.replace(' ', 'T');
    const parsed: number = Date.parse(normalized);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
  }

  /** 读取文件创建时间，兼容秒/毫秒时间戳与 ISO 字符串 */
  private static creationDateOf(block: string): number {
    const raw: string = MediaSearchService.tagValue(block, 'creation_time');
    if (raw.length === 0) {
      return 0;
    }
    const numeric: number = Number(raw);
    if (Number.isFinite(numeric) && numeric > 0) {
      return numeric > 1000000000000 ? numeric : numeric * 1000;
    }
    const normalized: string = raw.indexOf('T') >= 0 ? raw : raw.replace(' ', 'T');
    const parsed: number = Date.parse(normalized);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
  }

  /** 数字转换 */
  private static numberOf(value: string): number {
    const parsed: number = Number(value);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
  }

  /** 将服务器 href 归一化为相对用户文件根目录的路径 */
  private static relativeToRoot(href: string, account: CloudAccount): string {
    let value: string = href;
    const marker: string = `/files/${account.userId}/`;
    const markerIndex: number = value.indexOf(marker);
    if (markerIndex >= 0) {
      value = value.substring(markerIndex + marker.length);
    } else {
      while (value.startsWith('/')) {
        value = value.substring(1);
      }
    }
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    return value;
  }

  /** 从相对路径取文件名 */
  private static nameOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index >= 0 ? path.substring(index + 1) : path;
  }

  /** 规范化媒体路径，保证以 / 开头和结尾 */
  private static normalizedPath(mediaPath: string): string {
    let path: string = mediaPath.trim();
    if (path.length === 0 || path === '/') {
      return '/';
    }
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return `/${path}/`;
  }

  /** SEARCH scope 的 href */
  private static scopeHref(account: CloudAccount, mediaPath: string): string {
    return `/files/${account.userId}${MediaSearchService.normalizedPath(mediaPath)}`;
  }

  /** 服务器地址去掉末尾斜杠 */
  private static serverBase(serverUrl: string): string {
    let value: string = serverUrl;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /** 日期比较节点使用的属性名 */
  private static datePropTag(dateField: string): string {
    if (dateField === MEDIA_DATE_FIELD_ORIGINAL) {
      return 'nc:metadata-photos-original_date_time';
    }
    return 'd:getlastmodified';
  }

  /** 日期查询字面量：原图时间为秒级时间戳，修改时间为 WebDAV 日期 */
  private static formatDateLiteral(ms: number, dateField: string): string {
    if (dateField === MEDIA_DATE_FIELD_ORIGINAL) {
      return `${Math.floor((ms > 0 ? ms : 0) / 1000)}`;
    }
    return MediaSearchService.formatDavDate(ms);
  }

  /** 分页基准日期：原图时间优先，缺失回退修改时间 */
  private static itemDate(item: MediaItem, dateField: string): number {
    return dateField === MEDIA_DATE_FIELD_ORIGINAL ? mediaDate(item) : item.modifiedAt;
  }

  /** WebDAV 日期格式（UTC +00:00，避免部分服务器不接受 Z/毫秒） */
  private static formatDavDate(ms: number): string {
    const date = new Date(ms > 0 ? ms : 0);
    const year: number = date.getUTCFullYear();
    const month: number = date.getUTCMonth() + 1;
    const day: number = date.getUTCDate();
    const hour: number = date.getUTCHours();
    const minute: number = date.getUTCMinutes();
    const second: number = date.getUTCSeconds();
    return `${MediaSearchService.pad(year, 4)}-${MediaSearchService.pad(month, 2)}-` +
      `${MediaSearchService.pad(day, 2)}T${MediaSearchService.pad(hour, 2)}:` +
      `${MediaSearchService.pad(minute, 2)}:${MediaSearchService.pad(second, 2)}+00:00`;
  }

  /** 左侧补零 */
  private static pad(value: number, length: number): string {
    let text: string = `${value}`;
    while (text.length < length) {
      text = `0${text}`;
    }
    return text;
  }
}
