/**
 * Nextcloud 统一搜索服务。
 * 通过 OCS Search v2 调用 Files provider，返回文件条目与分页游标。
 */

import { CloudAccount } from '../model/Models';
import { CloudService } from './CloudService';
import { HttpService, HttpTextResult } from './HttpService';
import { Strings } from '../common/Strings';

/** 搜索提供商 */
export interface UnifiedProvider {
  id: string;
  name: string;
}

/** 搜索结果条目 */
export interface UnifiedEntry {
  id: string;
  title: string;
  subline: string;
  resourceUrl: string;
  filePath: string;
  fileId: string;
  mimeType: string;
  /** 条目图标 URL（服务器 icon） */
  iconUrl: string;
  /** 缩略图 URL（服务器 thumbnailUrl） */
  thumbnailUrl: string;
  /** 服务器原始条目 JSON，保留全部字段供后续功能使用 */
  rawJson: string;
}

/** 单次搜索响应 */
export interface UnifiedResult {
  id: string;
  name: string;
  entries: UnifiedEntry[];
  cursor: string;
}

interface UnifiedProviderRaw {
  id?: string;
  name?: string;
}

interface UnifiedEntryRaw {
  id?: string;
  title?: string;
  subline?: string;
  resourceUrl?: string;
  filePath?: string;
  icon?: string;
  thumbnailUrl?: string;
  attributes?: Record<string, Object>;
}

interface UnifiedDataRaw {
  id?: string;
  name?: string;
  entries?: UnifiedEntryRaw[];
  cursor?: string | number;
}

interface UnifiedEnvelope {
  ocs?: UnifiedEnvelopeBody;
}

interface UnifiedEnvelopeBody {
  data?: UnifiedDataRaw;
  meta?: UnifiedMetaRaw;
}

interface UnifiedMetaRaw {
  statuscode?: number;
}

interface UnifiedProvidersEnvelope {
  ocs?: UnifiedProvidersBody;
}

interface UnifiedProvidersBody {
  data?: UnifiedProviderRaw[];
}

/** 统一搜索服务 */
export class UnifiedSearchService {
  /** Files provider 标识 */
  static readonly FILES_PROVIDER: string = 'files';

  /** 读取可用搜索提供商（失败返回空数组） */
  static async providers(account: CloudAccount): Promise<UnifiedProvider[]> {
    try {
      const url: string =
        `${account.serverUrl}/ocs/v2.php/search/providers?format=json`;
      const response: HttpTextResult = await HttpService.sendText(url, 'GET',
        HttpService.ocsHeaders(account));
      if (response.code < 200 || response.code >= 300) {
        return [];
      }
      if (CloudService.ocsErrorMessage(response.text, 'providers').length > 0) {
        return [];
      }
      const parsed: UnifiedProvidersEnvelope =
        JSON.parse(response.text) as UnifiedProvidersEnvelope;
      const data: UnifiedProviderRaw[] | undefined =
        parsed.ocs !== undefined ? parsed.ocs.data : undefined;
      if (data === undefined) {
        return [];
      }
      const result: UnifiedProvider[] = [];
      for (let index = 0; index < data.length; index++) {
        const item: UnifiedProviderRaw = data[index];
        const id: string = item.id !== undefined ? item.id : '';
        if (id.length === 0) {
          continue;
        }
        result.push({ id: id, name: item.name !== undefined ? item.name : id });
      }
      return result;
    } catch (error) {
      return [];
    }
  }

  /** 搜索 Files provider；失败返回 null */
  static async searchFiles(account: CloudAccount, term: string, limit: number = 30,
    cursor: string = ''): Promise<UnifiedResult | null> {
    if (term.trim().length === 0) {
      return null;
    }
    try {
      let url: string =
        `${account.serverUrl}/ocs/v2.php/search/providers/files/search?format=json` +
        `&term=${encodeURIComponent(term)}&limit=${limit}`;
      if (cursor.length > 0) {
        url = url + `&cursor=${encodeURIComponent(cursor)}`;
      }
      const response: HttpTextResult = await HttpService.sendText(url, 'GET',
        HttpService.ocsHeaders(account));
      if (response.code < 200 || response.code >= 300) {
        return null;
      }
      if (CloudService.ocsErrorMessage(response.text, 'search').length > 0) {
        return null;
      }
      const parsed: UnifiedEnvelope = JSON.parse(response.text) as UnifiedEnvelope;
      const data: UnifiedDataRaw | undefined =
        parsed.ocs !== undefined ? parsed.ocs.data : undefined;
      if (data === undefined) {
        return null;
      }
      const entries: UnifiedEntry[] = [];
      const rawEntries: UnifiedEntryRaw[] = data.entries !== undefined ? data.entries : [];
      for (let index = 0; index < rawEntries.length; index++) {
        const entry: UnifiedEntry = UnifiedSearchService.convert(rawEntries[index]);
        if (entry.id.length > 0) {
          entries.push(entry);
        }
      }
      let nextCursor: string = '';
      if (data.cursor !== undefined) {
        if (typeof data.cursor === 'string') {
          nextCursor = data.cursor;
        } else if (typeof data.cursor === 'number') {
          nextCursor = String(data.cursor);
        }
      }
      return {
        id: data.id !== undefined ? data.id : UnifiedSearchService.FILES_PROVIDER,
        name: data.name !== undefined
          ? data.name : Strings.text($r('app.string.value_file').id),
        entries: entries,
        cursor: nextCursor
      };
    } catch (error) {
      return null;
    }
  }

  /** 原始条目转为严格模型 */
  private static convert(raw: UnifiedEntryRaw): UnifiedEntry {
    const fileId: string = UnifiedSearchService.attr(raw, 'fileId');
    let filePath: string = raw.filePath !== undefined ? raw.filePath : '';
    if (filePath.length === 0) {
      filePath = UnifiedSearchService.attr(raw, 'path');
    }
    while (filePath.startsWith('/')) {
      filePath = filePath.substring(1);
    }
    const mime: string = UnifiedSearchService.attr(raw, 'mime');
    let id: string = raw.id !== undefined ? raw.id : '';
    if (id.length === 0) {
      id = fileId.length > 0 ? fileId : raw.resourceUrl ?? filePath;
    }
    return {
      id: id,
      title: raw.title !== undefined ? raw.title : '',
      subline: raw.subline !== undefined ? raw.subline : '',
      resourceUrl: raw.resourceUrl !== undefined ? raw.resourceUrl : '',
      filePath: filePath,
      fileId: fileId.length > 0 ? fileId : UnifiedSearchService.fileIdFromUrl(
        raw.resourceUrl !== undefined ? raw.resourceUrl : ''),
      mimeType: mime,
      iconUrl: raw.icon !== undefined ? raw.icon : '',
      thumbnailUrl: raw.thumbnailUrl !== undefined ? raw.thumbnailUrl : '',
      rawJson: JSON.stringify(raw)
    };
  }

  /** 从 attributes 读取字符串值 */
  private static attr(raw: UnifiedEntryRaw, key: string): string {
    const attrs: Record<string, Object> | undefined = raw.attributes;
    if (attrs === undefined) {
      return '';
    }
    const value: Object | undefined = attrs[key];
    if (typeof value === 'string') {
      return value;
    }
    if (typeof value === 'number') {
      return String(value);
    }
    return '';
  }

  /** 从 /index.php/f/123 提取 fileId */
  private static fileIdFromUrl(url: string): string {
    const marker: string = '/f/';
    const index: number = url.indexOf(marker);
    if (index < 0) {
      return '';
    }
    let id: string = url.substring(index + marker.length);
    const query: number = id.indexOf('?');
    if (query >= 0) {
      id = id.substring(0, query);
    }
    const slash: number = id.indexOf('/');
    if (slash >= 0) {
      id = id.substring(0, slash);
    }
    return id;
  }
}
