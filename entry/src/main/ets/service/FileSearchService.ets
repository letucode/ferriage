/**
 * 文件搜索服务。
 * 通过 WebDAV SEARCH 按 fileId 查询文件元数据，用于动态预览定位真实路径。
 */

import { CloudAccount, CloudFile, createEmptyCloudFile } from '../model/Models';
import { normalizeXml, unescapeXml } from './DavParser';
import { HttpService, HttpTextHeaderResult } from './HttpService';

/** 按路径查询结果 */
export interface FileLookupResult {
  code: number;
  file: CloudFile | null;
  networkError: boolean;
}

/** 文件搜索服务 */
export class FileSearchService {
  /** 按 fileId 查询文件；未找到或服务端不支持时返回 null */
  static async findByFileId(account: CloudAccount, fileId: string): Promise<CloudFile | null> {
    if (fileId.length === 0) {
      return null;
    }
    try {
      const base: string = FileSearchService.serverBase(account.serverUrl);
      const url: string = `${base}/remote.php/dav/`;
      const body: string = FileSearchService.buildBody(account, fileId);
      const headers = HttpService.davHeadersWithoutDepth(account);
      headers['accept'] = 'text/xml, application/xml';
      const result: HttpTextHeaderResult = await HttpService.sendTextWithHeaders(
        url, 'SEARCH', headers, body);
      if (result.code !== 207 && result.code !== 200) {
        return null;
      }
      return FileSearchService.parse(result.text, account);
    } catch (error) {
      return null;
    }
  }

  /** 按相对路径查询文件（PROPFIND Depth 0）；未找到返回 null */
  static async findByPath(account: CloudAccount, relativePath: string): Promise<CloudFile | null> {
    const result: FileLookupResult = await FileSearchService.lookupByPath(account, relativePath);
    return result.file;
  }

  /** 按路径查询并保留 HTTP 状态，区分 404 与网络失败 */
  static async lookupByPath(account: CloudAccount, relativePath: string): Promise<FileLookupResult> {
    let path: string = relativePath;
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    if (path.length === 0) {
      return { code: 0, file: null, networkError: true };
    }
    try {
      const base: string = FileSearchService.serverBase(account.serverUrl);
      const encoded: string = path.split('/')
        .map((part: string): string => encodeURIComponent(part)).join('/');
      const url: string = `${base}/remote.php/dav/files/${encodeURIComponent(account.userId)}/${encoded}`;
      const body: string = '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" ' +
        'xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">' +
        '<d:prop><oc:fileid/><d:getcontenttype/>' +
        '<d:getcontentlength/><d:getetag/><d:getlastmodified/><d:resourcetype/>' +
        '<oc:owner-id/><oc:owner-display-name/><oc:permissions/><nc:has-preview/>' +
        '<nc:mount-type/><nc:is-encrypted/>' +
        '</d:prop></d:propfind>';
      const result: HttpTextHeaderResult = await HttpService.sendTextWithHeaders(
        url, 'PROPFIND', HttpService.davHeaders(account, '0'), body);
      if (result.code === 404) {
        return { code: result.code, file: null, networkError: false };
      }
      if (result.code !== 207 && result.code !== 200) {
        return { code: result.code, file: null, networkError: false };
      }
      return { code: result.code, file: FileSearchService.parse(result.text, account),
        networkError: false };
    } catch (error) {
      return { code: 0, file: null, networkError: true };
    }
  }

  /** 构造按 fileId 查询的 SEARCH 请求体 */
  private static buildBody(account: CloudAccount, fileId: string): string {
    return `<?xml version="1.0"?>
<d:searchrequest xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">
  <d:basicsearch>
    <d:select>
      <d:prop>
        <oc:fileid/>
        <d:getcontenttype/>
        <d:getcontentlength/>
        <d:getetag/>
        <d:getlastmodified/>
        <d:resourcetype/>
        <oc:owner-id/>
        <oc:owner-display-name/>
        <oc:permissions/>
        <nc:has-preview/>
        <nc:mount-type/>
        <nc:is-encrypted/>
      </d:prop>
    </d:select>
    <d:from>
      <d:scope>
        <d:href>/files/${account.userId}/</d:href>
        <d:depth>infinity</d:depth>
      </d:scope>
    </d:from>
    <d:where>
      <d:eq>
        <d:prop><oc:fileid/></d:prop>
        <d:literal>${fileId}</d:literal>
      </d:eq>
    </d:where>
    <d:limit><d:nresults>1</d:nresults></d:limit>
  </d:basicsearch>
</d:searchrequest>`;
  }

  /** 解析第一条结果 */
  private static parse(xml: string, account: CloudAccount): CloudFile | null {
    const normalized: string = normalizeXml(xml);
    const responses: RegExpMatchArray | null = normalized.match(/<response[\s\S]*?<\/response>/g);
    if (responses === null || responses.length === 0) {
      return null;
    }
    const block: string = responses[0];
    const href: string = FileSearchService.tagValue(block, 'href');
    if (href.length === 0) {
      return null;
    }
    let decoded: string = href;
    try {
      decoded = decodeURIComponent(href);
    } catch (error) {
      decoded = href;
    }
    const marker: string = `/files/${account.userId}/`;
    const markerIndex: number = decoded.indexOf(marker);
    let relative: string = markerIndex >= 0
      ? decoded.substring(markerIndex + marker.length)
      : decoded;
    while (relative.startsWith('/')) {
      relative = relative.substring(1);
    }
    if (relative.length === 0) {
      return null;
    }
    const file: CloudFile = createEmptyCloudFile();
    file.path = relative;
    file.hrefPath = relative;
    file.name = FileSearchService.nameOf(relative);
    file.fileId = FileSearchService.tagValue(block, 'fileid');
    file.mimeType = FileSearchService.tagValue(block, 'getcontenttype');
    const size: number = Number(FileSearchService.tagValue(block, 'getcontentlength'));
    file.size = Number.isFinite(size) ? size : 0;
    file.etag = FileSearchService.tagValue(block, 'getetag');
    file.modifiedAt = Date.parse(FileSearchService.tagValue(block, 'getlastmodified'));
    if (!Number.isFinite(file.modifiedAt)) {
      file.modifiedAt = 0;
    }
    file.isDir = block.indexOf('<d:collection') >= 0 || block.indexOf('<collection') >= 0;
    file.permissions = FileSearchService.tagValue(block, 'permissions');
    file.ownerId = FileSearchService.tagValue(block, 'owner-id');
    file.ownerDisplayName = FileSearchService.tagValue(block, 'owner-display-name');
    file.mountType = FileSearchService.tagValue(block, 'mount-type');
    const encrypted: string = FileSearchService.tagValue(block, 'is-encrypted');
    file.isEncrypted = encrypted === '1' ||
      FileSearchService.tagValue(block, 'e2e-encrypted') === '1';
    const preview: string = FileSearchService.tagValue(block, 'has-preview');
    file.hasPreview = preview === 'true' || preview === '1';
    return file;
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

  /** 取文件名 */
  private static nameOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index >= 0 ? path.substring(index + 1) : path;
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
