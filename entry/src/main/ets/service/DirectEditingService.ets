/**
 * Nextcloud 在线文档（Direct Editing）服务。
 * 对齐 nextcloud/ios 的流程：
 * 1. 读取 richdocuments 能力与 directEditing 编辑器列表；
 * 2. 按 MIME 与固定优先级选择编辑器；
 * 3. 申请带 token 的在线文档 URL；
 * 4. direct editing 不可用时回退 richdocuments legacy 接口。
 * 服务器不支持时返回空串，由调用方降级到 PreviewKit / 下载。
 */

import { CapabilityInfo, CloudAccount, CloudFile, createDefaultCapabilities } from '../model/Models';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AccountIdentity } from '../common/AccountIdentity';
import { CloudService } from './CloudService';
import { HttpService } from './HttpService';

/** directEditing 编辑器（扁平化后） */
interface DirectEditor {
  id: string;
  mimetypes: string[];
  optionalMimetypes: string[];
  /** 服务器原始编辑器 JSON，保留全部字段（如 name、secure） */
  rawJson: string;
}

/** directEditing 响应中的原始编辑器结构 */
interface DirectEditorRaw {
  id?: string;
  name?: string;
  mimetypes?: string[];
  optionalMimetypes?: string[];
  secure?: boolean;
}

/** directEditing 创建器原始结构 */
interface DirectCreatorRaw {
  id?: string;
  editor?: string;
  name?: string;
  ext?: string;
  extension?: string;
  mimetype?: string;
  templates?: DirectTemplateRaw[];
}

/** 创建模板原始结构 */
interface DirectTemplateRaw {
  id?: string;
  name?: string;
}

export interface DirectCreator {
  id: string;
  editor: string;
  name: string;
  ext: string;
  mimetype: string;
  templateId: string;
  /** 该创建器可用模板（服务器原始 JSON） */
  templatesJson: string;
  /** 服务器原始创建器 JSON */
  rawJson: string;
}

interface DirectEditingDataRaw {
  url?: string;
  editors?: Record<string, DirectEditorRaw>;
  creators?: Record<string, DirectCreatorRaw | DirectCreatorRaw[]>;
}

interface DirectEditingOcsBody {
  data?: DirectEditingDataRaw;
  meta?: DirectEditingMetaRaw;
}

interface DirectEditingMetaRaw {
  statuscode?: number;
}

interface DirectEditingEnvelope {
  ocs?: DirectEditingOcsBody;
}

/** 编辑器优先级（对齐 nextcloud/ios；保持现序） */
const EDITOR_ORDER: string[] = ['text', 'eurooffice', 'collabora', 'onlyoffice', 'whiteboard'];

const DOMAIN: number = 0x0000;
const TAG: string = 'DirectEditing';

/** 在线文档地址申请结果 */
export interface DirectEditingOpenResult {
  /** 可用的在线文档地址；为空表示不可用 */
  url: string;
  /** 已拿到地址但与 Nextcloud 服务器协议不一致，应直接回退本机预览 */
  protocolMismatch: boolean;
  /** 服务器有在线文档能力，但不支持该文件格式 */
  formatUnsupported: boolean;
  /** wopi_url 存在但 Collabora 可达性探测失败 */
  serverUnavailable: boolean;
  /** best-effort 的 Collabora 源：scheme://host[:port]，未知为空 */
  collaboraOrigin: string;
  /** 协议判定依据：wopi-url / capability / editor-url / relative / unknown */
  protocolSource: string;
}

/** 在线文档服务 */
export class DirectEditingService {
  /** 能力缓存：server|user -> capabilities */
  private static capabilities: Map<string, CapabilityInfo> = new Map();
  /** 编辑器列表缓存：server|user -> editors */
  private static editors: Map<string, DirectEditor[]> = new Map();
  /** 创建器缓存：server|user -> creators */
  private static creators: Map<string, DirectCreator[]> = new Map();
  /** 创建器已加载标记 */
  private static creatorsLoaded: Set<string> = new Set();
  /** 能力/编辑器/创建器缓存时间：server|user -> 加载时间 */
  private static loadedAt: Map<string, number> = new Map<string, number>();
  /** 能力缓存有效期 */
  private static readonly CACHE_TTL_MS: number = 5 * 60 * 1000;

  /** 清理缓存（切换账号或重新登录时调用） */
  static reset(): void {
    DirectEditingService.capabilities.clear();
    DirectEditingService.editors.clear();
    DirectEditingService.creators.clear();
    DirectEditingService.creatorsLoaded.clear();
    DirectEditingService.loadedAt.clear();
  }

  /** 缓存是否仍在有效期内 */
  private static isFresh(key: string): boolean {
    const loaded: number | undefined = DirectEditingService.loadedAt.get(key);
    if (loaded === undefined) {
      return false;
    }
    return Date.now() - loaded <= DirectEditingService.CACHE_TTL_MS;
  }

  /** 返回 Direct Editing 支持的创建器（文本/文档/表格/演示等） */
  static async listCreators(account: CloudAccount): Promise<DirectCreator[]> {
    const key: string = AccountIdentity.accountId(account);
    if (DirectEditingService.creatorsLoaded.has(key) && DirectEditingService.isFresh(key)) {
      return DirectEditingService.creators.get(key) ?? [];
    }
    await DirectEditingService.loadEditors(account);
    return DirectEditingService.creators.get(key) ?? [];
  }

  /** 创建在线文档，返回服务端编辑地址（失败时抛错） */
  static async createFile(account: CloudAccount, folderPath: string, fileName: string,
    editorId: string, creatorId: string, templateId: string = ''): Promise<string> {
    const relative: string = folderPath.length > 0 ? `${folderPath}/${fileName}` : fileName;
    const url: string =
      `${account.serverUrl}/ocs/v2.php/apps/files/api/v1/directEditing/create?format=json`;
    const headers = HttpService.ocsHeaders(account);
    headers['content-type'] = 'application/x-www-form-urlencoded';
    let body: string = `path=/${encodeURIComponent(relative)}` +
      `&editorId=${encodeURIComponent(editorId)}` +
      `&creatorId=${encodeURIComponent(creatorId)}`;
    if (templateId.length > 0) {
      body = body + `&templateId=${encodeURIComponent(templateId)}`;
    }
    const response = await HttpService.sendText(url, 'POST', headers, body);
    if (response.code < 200 || response.code >= 300) {
      throw new Error(`Failed to create document (HTTP ${response.code})`);
    }
    const createMetaError: string = CloudService.ocsErrorMessage(response.text, 'Failed to create document');
    if (createMetaError.length > 0) {
      throw new Error(createMetaError);
    }
    const parsed: DirectEditingEnvelope = JSON.parse(response.text) as DirectEditingEnvelope;
    const data: DirectEditingDataRaw | undefined =
      parsed.ocs !== undefined ? parsed.ocs.data : undefined;
    const result: string = data !== undefined && data.url !== undefined ? data.url : '';
    if (result.length === 0) {
      throw new Error('Failed to create document: server did not return an edit URL');
    }
    return result;
  }

  /** 为文件申请服务端在线文档地址；不支持或失败返回空串 */
  static async openUrl(account: CloudAccount, file: CloudFile): Promise<string> {
    const result: DirectEditingOpenResult = await DirectEditingService.openUrlSafe(account, file);
    return result.url;
  }

  /**
   * 为文件申请在线文档地址：编辑器优先（text/onlyoffice/eurooffice/collabora…）。
   * 不再依赖 richdocuments 的 wopi_url；richdocuments legacy 仅作兜底。
   */
  static async openUrlSafe(account: CloudAccount, file: CloudFile): Promise<DirectEditingOpenResult> {
    const result: DirectEditingOpenResult = {
      url: '', protocolMismatch: false, formatUnsupported: false,
      serverUnavailable: false, collaboraOrigin: '', protocolSource: 'unknown'
    };
    if (file.path.length === 0 && file.fileId.length === 0) {
      return result;
    }
    const capabilities: CapabilityInfo = await DirectEditingService.loadCapabilities(account);
    const mime: string = DirectEditingService.mimeOf(file);
    const editors: DirectEditor[] = await DirectEditingService.loadEditors(account);
    const editor: DirectEditor | null = DirectEditingService.pickEditor(editors, mime);
    const legacySupported: boolean = capabilities.richDocuments &&
      DirectEditingService.matches(capabilities.richDocumentsMimetypes, mime);
    const hasOnlineCapability: boolean = editors.length > 0 || capabilities.richDocuments;
    hilog.info(DOMAIN, TAG, 'open mime=%{public}s editors=%{public}d editor=%{public}s legacy=%{public}s',
      mime, editors.length, editor !== null ? editor.id : 'none', `${legacySupported}`);
    // 1) 编辑器优先（官方 DirectEditing，无需 wopi_url）
    if (editor !== null) {
      const editorUrl: string = await DirectEditingService.openWithEditor(account, file, editor.id);
      if (editorUrl.length > 0) {
        result.url = DirectEditingService.resolveUrl(account, editorUrl);
        return result;
      }
    }
    // 2) richdocuments legacy 兜底
    if (legacySupported) {
      const legacyUrl: string = await DirectEditingService.openLegacyRichdocuments(account, file);
      if (legacyUrl.length > 0) {
        result.url = DirectEditingService.resolveUrl(account, legacyUrl);
        return result;
      }
    }
    // 3) 失败分类
    if (!hasOnlineCapability) {
      // 完全无在线能力：正常降级（调用方预览本地/提示未启用）
      return result;
    }
    if (editor === null && !legacySupported) {
      result.formatUnsupported = true;
      return result;
    }
    // 有匹配编辑器/legacy 但未取到 URL：视为文档服务器不可用
    result.serverUnavailable = true;
    return result;
  }

  /** 预热在线文档能力/编辑器/创建器缓存，减少首次打开前的串行等待（失败忽略） */
  static async warm(account: CloudAccount): Promise<void> {
    try {
      await DirectEditingService.loadCapabilities(account);
      await DirectEditingService.loadEditors(account);
    } catch (error) {
      // 预热失败不影响后续正常流程
    }
  }

  /** 把相对/协议相对地址补全为绝对地址 */
  private static resolveUrl(account: CloudAccount, url: string): string {
    const scheme: string = DirectEditingService.schemeOf(url);
    if (scheme.length > 0) {
      return url;
    }
    if (url.startsWith('//')) {
      const serverScheme: string = DirectEditingService.schemeOf(account.serverUrl);
      return `${serverScheme.length > 0 ? serverScheme : 'https'}:${url}`;
    }
    if (url.startsWith('/')) {
      return `${account.serverUrl}${url}`;
    }
    return url;
  }

  /** 提取 URL 协议；相对路径/协议相对地址返回空串（视为同协议） */
  private static schemeOf(url: string): string {
    const lower: string = url.toLowerCase();
    if (lower.startsWith('https://')) {
      return 'https';
    }
    if (lower.startsWith('http://')) {
      return 'http';
    }
    return '';
  }

  /** 读取并缓存服务器能力 */
  private static async loadCapabilities(account: CloudAccount): Promise<CapabilityInfo> {
    const key: string = AccountIdentity.accountId(account);
    const cached: CapabilityInfo | undefined = DirectEditingService.capabilities.get(key);
    if (cached !== undefined && DirectEditingService.isFresh(key)) {
      return cached;
    }
    let info: CapabilityInfo = createDefaultCapabilities();
    try {
      info = await CloudService.loadCapabilities(account);
    } catch (error) {
      info = createDefaultCapabilities();
    }
    DirectEditingService.capabilities.set(key, info);
    DirectEditingService.loadedAt.set(key, Date.now());
    return info;
  }

  /** 读取并缓存 directEditing 编辑器列表 */
  private static async loadEditors(account: CloudAccount): Promise<DirectEditor[]> {
    const key: string = AccountIdentity.accountId(account);
    const cached: DirectEditor[] | undefined = DirectEditingService.editors.get(key);
    if (cached !== undefined && DirectEditingService.isFresh(key)) {
      return cached;
    }
    let list: DirectEditor[] = [];
    let succeeded: boolean = false;
    try {
      const url: string =
        `${account.serverUrl}/ocs/v2.php/apps/files/api/v1/directEditing?format=json`;
      const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
      if (response.code >= 200 && response.code < 300 &&
        CloudService.ocsErrorMessage(response.text, 'editors').length === 0) {
        const parsed: DirectEditingEnvelope = JSON.parse(response.text) as DirectEditingEnvelope;
        const data: DirectEditingDataRaw | undefined =
          parsed.ocs !== undefined ? parsed.ocs.data : undefined;
        const rawEditors: Record<string, DirectEditorRaw> | undefined =
          data !== undefined ? data.editors : undefined;
        if (rawEditors !== undefined) {
          const keys: string[] = Object.keys(rawEditors);
          for (let index = 0; index < keys.length; index++) {
            const raw: DirectEditorRaw = rawEditors[keys[index]];
            const id: string = raw.id !== undefined ? raw.id : keys[index];
            if (id.length === 0) {
              continue;
            }
            list.push({
              id: id,
              mimetypes: raw.mimetypes !== undefined ? raw.mimetypes : [],
              optionalMimetypes: raw.optionalMimetypes !== undefined ? raw.optionalMimetypes : [],
              rawJson: JSON.stringify(raw)
            });
          }
        }
        const created: DirectCreator[] = [];
        const rawCreators: Record<string, DirectCreatorRaw | DirectCreatorRaw[]> | undefined =
          data !== undefined ? data.creators : undefined;
        if (rawCreators !== undefined) {
          const creatorKeys: string[] = Object.keys(rawCreators);
          for (let index = 0; index < creatorKeys.length; index++) {
            const creatorKey: string = creatorKeys[index];
            const value: DirectCreatorRaw | DirectCreatorRaw[] = rawCreators[creatorKey];
            let items: DirectCreatorRaw[] = [];
            if (Array.isArray(value)) {
              items = value;
            } else {
              items = [value];
            }
            for (let itemIndex = 0; itemIndex < items.length; itemIndex++) {
              const item: DirectCreatorRaw = items[itemIndex];
              const creatorId: string = item.id !== undefined ? item.id : creatorKey;
              if (creatorId.length === 0) {
                continue;
              }
              let ext: string = '';
              if (item.extension !== undefined) {
                ext = item.extension;
              } else if (item.ext !== undefined) {
                ext = item.ext;
              }
              created.push({
                id: creatorId,
                editor: item.editor !== undefined ? item.editor : creatorKey,
                name: item.name !== undefined ? item.name : creatorId,
                ext: ext,
                mimetype: item.mimetype !== undefined ? item.mimetype : '',
                templateId: '',
                templatesJson: item.templates !== undefined ? JSON.stringify(item.templates) : '',
                rawJson: JSON.stringify(item)
              });
            }
          }
        }
        DirectEditingService.creators.set(key, created);
        DirectEditingService.creatorsLoaded.add(key);
        succeeded = true;
      }
    } catch (error) {
      list = [];
    }
    if (succeeded) {
      DirectEditingService.editors.set(key, list);
      DirectEditingService.loadedAt.set(key, Date.now());
    } else {
      // 请求失败时不要缓存空结果，下次进入时重试
      DirectEditingService.editors.delete(key);
      DirectEditingService.creators.delete(key);
      DirectEditingService.creatorsLoaded.delete(key);
      DirectEditingService.loadedAt.delete(key);
    }
    return list;
  }

  /** 按优先级与 MIME 选择编辑器 */
  private static pickEditor(editors: DirectEditor[], mime: string): DirectEditor | null {
    const ordered: DirectEditor[] = [];
    for (let order = 0; order < EDITOR_ORDER.length; order++) {
      const wanted: string = EDITOR_ORDER[order];
      for (let index = 0; index < editors.length; index++) {
        if (DirectEditingService.editorIdMatches(editors[index].id, wanted)) {
          ordered.push(editors[index]);
          break;
        }
      }
    }
    for (let index = 0; index < editors.length; index++) {
      let exists: boolean = false;
      for (let order = 0; order < ordered.length; order++) {
        if (ordered[order].id === editors[index].id) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        ordered.push(editors[index]);
      }
    }
    for (let index = 0; index < ordered.length; index++) {
      if (DirectEditingService.editorSupports(ordered[index], mime)) {
        return ordered[index];
      }
    }
    return null;
  }

  /**
   * 编辑器 id 是否匹配期望类别。
   * 兼容 onlyoffice / onlyoffice-editor、eurooffice / eurooffice-* 等别名，保持精确、避免误配。
   */
  private static editorIdMatches(id: string, wanted: string): boolean {
    const normalized: string = id.toLowerCase().replace(/\s+/g, '');
    if (normalized === wanted) {
      return true;
    }
    return normalized.startsWith(`${wanted}-`) || normalized.startsWith(`${wanted}_`) ||
      normalized.startsWith(`${wanted}.`);
  }

  /** 编辑器是否支持指定 MIME */
  private static editorSupports(editor: DirectEditor, mime: string): boolean {
    if (DirectEditingService.matches(editor.mimetypes, mime)) {
      return true;
    }
    if (DirectEditingService.matches(editor.optionalMimetypes, mime)) {
      return true;
    }
    // Markdown MIME 兼容（对齐 nextcloud/ios 的 text/x-markdown 硬编码）
    if (mime === 'text/x-markdown' && DirectEditingService.matches(editor.mimetypes, 'text/markdown')) {
      return true;
    }
    return false;
  }

  /** MIME 列表是否包含目标 MIME */
  private static matches(mimetypes: string[], mime: string): boolean {
    if (mime.length === 0) {
      return false;
    }
    for (let index = 0; index < mimetypes.length; index++) {
      const item: string = DirectEditingService.normalizeMime(mimetypes[index]);
      if (item === mime || item === '*') {
        return true;
      }
    }
    return false;
  }

  /** 申请 directEditing 在线文档地址 */
  private static async openWithEditor(account: CloudAccount, file: CloudFile,
    editorId: string): Promise<string> {
    try {
      const relativePath: string = file.path.startsWith('/') ? file.path.substring(1) : file.path;
      const url: string =
        `${account.serverUrl}/ocs/v2.php/apps/files/api/v1/directEditing/open?format=json`;
      const headers = HttpService.ocsHeaders(account);
      headers['content-type'] = 'application/x-www-form-urlencoded';
      let body: string = `path=${encodeURIComponent('/' + relativePath)}` +
        `&editorId=${encodeURIComponent(editorId)}`;
      if (file.fileId.length > 0) {
        body = body + `&fileId=${encodeURIComponent(file.fileId)}`;
      }
      const response = await HttpService.sendText(url, 'POST', headers, body);
      if (response.code < 200 || response.code >= 300) {
        return '';
      }
      if (CloudService.ocsErrorMessage(response.text, 'open').length > 0) {
        return '';
      }
      const parsed: DirectEditingEnvelope = JSON.parse(response.text) as DirectEditingEnvelope;
      const data: DirectEditingDataRaw | undefined =
        parsed.ocs !== undefined ? parsed.ocs.data : undefined;
      return data !== undefined && data.url !== undefined ? data.url : '';
    } catch (error) {
      return '';
    }
  }

  /** richdocuments legacy 在线文档地址 */
  private static async openLegacyRichdocuments(account: CloudAccount, file: CloudFile): Promise<string> {
    if (file.fileId.length === 0) {
      return '';
    }
    try {
      const url: string =
        `${account.serverUrl}/ocs/v2.php/apps/richdocuments/api/v1/document?format=json`;
      const headers = HttpService.ocsHeaders(account);
      headers['content-type'] = 'application/x-www-form-urlencoded';
      const body: string = `fileId=${encodeURIComponent(file.fileId)}`;
      const response = await HttpService.sendText(url, 'POST', headers, body);
      if (response.code < 200 || response.code >= 300) {
        return '';
      }
      const parsed: DirectEditingEnvelope = JSON.parse(response.text) as DirectEditingEnvelope;
      const meta: DirectEditingMetaRaw | undefined =
        parsed.ocs !== undefined ? parsed.ocs.meta : undefined;
      if (meta !== undefined && meta.statuscode !== undefined && meta.statuscode >= 300) {
        return '';
      }
      const data: DirectEditingDataRaw | undefined =
        parsed.ocs !== undefined ? parsed.ocs.data : undefined;
      return data !== undefined && data.url !== undefined ? data.url : '';
    } catch (error) {
      return '';
    }
  }

  /** 推断/规范化文件 MIME */
  private static mimeOf(file: CloudFile): string {
    let mime: string = DirectEditingService.normalizeMime(file.mimeType);
    if (mime.length === 0 || mime === 'application/octet-stream' || mime === 'application/zip') {
      const inferred: string = DirectEditingService.inferMime(file.name);
      if (inferred.length > 0) {
        mime = inferred;
      }
    }
    return mime;
  }

  /** MIME 规范化：小写、去掉参数 */
  private static normalizeMime(value: string): string {
    const parts: string[] = value.toLowerCase().split(';');
    return parts[0].trim();
  }

  /** 按扩展名推断 MIME */
  private static inferMime(fileName: string): string {
    const dot: number = fileName.lastIndexOf('.');
    if (dot < 0) {
      return '';
    }
    const ext: string = fileName.substring(dot + 1).toLowerCase();
    if (ext === 'pdf') {
      return 'application/pdf';
    }
    if (ext === 'doc') {
      return 'application/msword';
    }
    if (ext === 'docx') {
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    }
    if (ext === 'xls') {
      return 'application/vnd.ms-excel';
    }
    if (ext === 'xlsx') {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    if (ext === 'ppt') {
      return 'application/vnd.ms-powerpoint';
    }
    if (ext === 'pptx') {
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    }
    if (ext === 'csv') {
      return 'text/csv';
    }
    if (ext === 'odt') {
      return 'application/vnd.oasis.opendocument.text';
    }
    if (ext === 'ods') {
      return 'application/vnd.oasis.opendocument.spreadsheet';
    }
    if (ext === 'odp') {
      return 'application/vnd.oasis.opendocument.presentation';
    }
    if (ext === 'ofd') {
      return 'general.ofd';
    }
    if (ext === 'md' || ext === 'markdown') {
      return 'text/markdown';
    }
    if (ext === 'txt' || ext === 'log' || ext === 'ini' || ext === 'conf') {
      return 'text/plain';
    }
    return '';
  }
}
