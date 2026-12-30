/**
 * 云端业务服务。
 * 封装 Nextcloud WebDAV 与 OCS 接口：目录浏览、收藏与最近文件、相册图片扫描、
 * 共享、动态、回收站，以及创建目录、移动、删除、收藏、下载与预览等操作。
 */

import {
  ActivityEntry,
  CapabilityInfo,
  CloudAccount,
  CloudFile,
  CloudUserInfo,
  ShareEntry,
  FileShare,
  LinkShare,
  ShareeItem,
  UploadSession,
  createDefaultCapabilities,
  createEmptyActivity,
  createEmptyShare
} from '../model/Models';
import { DavListing, DavParser } from './DavParser';
import { HttpService, HttpTextResult } from './HttpService';
import { DownloadControl } from './DownloadControl';
import { AppError, AppErrorCode, UiErrorKind } from '../common/AppError';
import { Strings } from '../common/Strings';
import { UploadControl, UploadCanceledError } from './UploadControl';
import { rcp } from '@kit.RemoteCommunicationKit';
import { fileIo } from '@kit.CoreFileKit';
import { util, taskpool } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { common } from '@kit.AbilityKit';
import { AccountStore } from './AccountStore';
import { TransferStore } from './TransferStore';
import { TransferPerf } from './TransferPerf';
import { hashFilePairTask, hashFileTask } from './FileHashTask';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackupVerifyError, BackupVerifyIssue, BackupVerifyLevel } from '../common/BackupVerify';
import { BackupVerificationCapability, VerifyCapabilityState } from './BackupVerificationCapability';

/** 目录列表 PROPFIND 请求体（含大小、类型、收藏、预览等属性） */
const PROPFIND_BODY: string =
  '<?xml version="1.0" encoding="UTF-8"?>' +
  '<d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">' +
  '<d:prop>' +
  '<d:getlastmodified/><d:getcontentlength/><d:getcontenttype/><d:resourcetype/>' +
  '<d:getetag/><oc:fileid/><oc:favorite/><oc:permissions/><oc:size/>' +
  '<nc:has-preview/><nc:creation_time/><oc:owner-id/><oc:owner-display-name/><nc:mount-type/><oc:share-types/>' +
  '<nc:is-encrypted/>' +
  '</d:prop></d:propfind>';

/** OCS 创建共享响应 */
interface ShareCreateRaw {
  id?: number | string;
  url?: string;
  path?: string;
  permissions?: number;
  label?: string;
  expiration?: string | null;
  note?: string;
  hide_download?: boolean;
  attributes?: string | Object | null;
}

interface ShareCreateBody {
  meta?: OcsMetaRaw;
  data?: ShareCreateRaw;
}

interface ShareCreateEnvelope {
  ocs?: ShareCreateBody;
}

/** OCS sharee 条目的 value 字段 */
interface ShareeValue {
  shareType?: number;
  shareWith?: string;
  displayname?: string;
  displayName?: string;
}

/** OCS sharee 条目 */
interface ShareeEntry {
  label: string;
  value?: ShareeValue;
}

/** OCS sharee 搜索结果数据 */
interface OcsShareesData {
  exact?: OcsShareesData;
  users?: ShareeEntry[];
  groups?: ShareeEntry[];
}

/** OCS sharee 搜索结果包装体 */
interface OcsShareesEnvelope {
  ocs?: OcsShareesBody;
}

interface OcsShareesBody {
  data?: OcsShareesData;
}

/** OCS 共享条目（原始字段） */
interface OcsShareRaw {
  id?: number | string;
  path?: string;
  share_type?: number;
  share_with?: string;
  share_with_displayname?: string;
  permissions?: number;
  token?: string;
  url?: string;
  label?: string;
  uid_owner?: string;
  can_edit?: boolean;
  can_delete?: boolean;
  expiration?: string | null;
  note?: string;
  hide_download?: boolean;
  attributes?: string | Object | null;
  item_type?: string;
  mimetype?: string;
  file_target?: string;
  stime?: number;
}

/** OCS 共享列表包装体 */
interface OcsSharesEnvelope {
  ocs?: OcsSharesBody;
}

interface OcsSharesBody {
  data?: OcsShareRaw[];
}
/** 收藏列表 REPORT 请求体 */
const FAVORITES_BODY: string =
  '<?xml version="1.0" encoding="UTF-8"?>' +
  '<oc:filter-files xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">' +
  '<d:prop>' +
  '<d:getlastmodified/><d:getcontentlength/><d:getcontenttype/><d:resourcetype/>' +
  '<d:getetag/><oc:fileid/><oc:favorite/><oc:permissions/><oc:size/><nc:has-preview/><nc:creation_time/><oc:share-types/>' +
  '<oc:owner-id/><oc:owner-display-name/><nc:mount-type/><nc:is-encrypted/>' +
  '</d:prop>' +
  '<oc:filter-rules><oc:favorite>1</oc:favorite></oc:filter-rules>' +
  '</oc:filter-files>';

/** 回收站 PROPFIND 请求体 */
const TRASH_BODY: string =
  '<?xml version="1.0" encoding="UTF-8"?>' +
  '<d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">' +
  '<d:prop>' +
  '<d:getlastmodified/><d:getcontentlength/><d:resourcetype/>' +
  '<nc:trashbin-filename/><nc:trashbin-original-location/><nc:trashbin-deletion-time/>' +
  '</d:prop></d:propfind>';

  /* ---------- OCS / WebDAV 响应原始结构（仅用于 JSON 解析） ---------- */
interface OcsMetaRaw {
  status?: string;
  statuscode?: number;
  message?: string;
}

/** 通用 OCS 包装体（仅解析 meta，用于统一错误处理） */
interface OcsMetaEnvelopeRaw {
  ocs?: OcsMetaEnvelopeBodyRaw;
}

interface OcsMetaEnvelopeBodyRaw {
  meta?: OcsMetaRaw;
}

interface QuotaRaw {
  free?: number;
  used?: number;
  total?: number;
  relative?: number;
}

interface UserDataRaw {
  id?: string;
  displayname?: string;
  email?: string;
  language?: string;
  locale?: string;
  quota?: QuotaRaw;
}

interface UserEnvelope {
  ocs?: UserOcsBody;
}

interface UserOcsBody {
  meta?: OcsMetaRaw;
  data?: UserDataRaw;
}

interface SharingToggleRaw {
  enabled?: boolean;
}

interface PresenceRaw {
  enabled?: boolean;
  api_enabled?: boolean;
  resharing?: boolean;
  public?: SharingToggleRaw;
  group_sharing?: boolean;
  sharebymail?: SharingToggleRaw;
}

interface RichDocumentsRaw {
  mimetypes?: string[];
  direct_editing?: boolean;
}

/** Activity 应用公布的能力：apiv2/apiv1 可为数组或对象 */
interface ActivityCapabilityRaw {
  apiv2?: string[] | Record<string, Object>;
  apiv1?: string[] | Record<string, Object>;
  rss_feed?: boolean;
}

interface CapabilitiesRaw {
  files_sharing?: PresenceRaw;
  activity?: ActivityCapabilityRaw;
  notifications?: PresenceRaw;
  assistant?: PresenceRaw;
  groupfolders?: PresenceRaw;
  richdocuments?: RichDocumentsRaw;
}

interface CapabilitiesDataRaw {
  capabilities?: CapabilitiesRaw;
}

interface CapabilitiesEnvelope {
  ocs?: CapabilitiesOcsBody;
}

interface CapabilitiesOcsBody {
  data?: CapabilitiesDataRaw;
}

/** 通用 capabilities 结构：用于容错扫描 richdocuments 下的地址字段 */
interface GenericCapabilitiesDataRaw {
  capabilities?: Record<string, Object>;
}

interface GenericCapabilitiesOcsBody {
  data?: GenericCapabilitiesDataRaw;
}

interface GenericCapabilitiesEnvelope {
  ocs?: GenericCapabilitiesOcsBody;
}

interface ShareItemRaw {
  id?: string | number;
  path?: string;
  item_type?: string;
  mimetype?: string;
  share_type?: number;
  share_with?: string;
  share_with_displayname?: string;
  permissions?: number;
  token?: string;
  url?: string;
  stime?: number;
  label?: string;
  expiration?: string | null;
  note?: string;
  hide_download?: boolean;
  attributes?: string | Object | null;
}

interface ShareEnvelope {
  ocs?: ShareOcsBody;
}

interface ShareOcsBody {
  data?: ShareItemRaw[];
}

interface ActivityItemRaw {
  activity_id?: number;
  id?: number;
  subject?: string;
  message?: string;
  user?: string;
  object_type?: string;
  object_id?: number | string;
  object_name?: string;
  type?: string;
  link?: string;
  timestamp?: number;
  datetime?: string;
  subject_rich?: Object;
  message_rich?: Object;
}

interface ActivityEnvelope {
  ocs?: ActivityOcsBody;
}

interface ActivityOcsBody {
  data?: ActivityItemRaw[];
}

function encodeRelativePath(path: string): string {
  return path.split('/')
    .filter((segment: string): boolean => segment.length > 0)
    .map((segment: string): string => encodeURIComponent(segment))
    .join('/');
}

function normalizeRelativePath(path: string): string {
  let value: string = path.trim();
  while (value.startsWith('/')) {
    value = value.substring(1);
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/** 动态对象路径归一化（复用目录路径规则：去首尾空白与斜杠） */
function normalizeActivityTargetPath(value: string): string {
  return normalizeRelativePath(value);
}

/** 原始动态项转 ActivityEntry */
function parseFileActivityItem(item: ActivityItemRaw, fallbackIndex: number): ActivityEntry {
  const entry: ActivityEntry = createEmptyActivity();
  entry.id = item.activity_id !== undefined
    ? `${item.activity_id}`
    : (item.id !== undefined ? `${item.id}` : `idx-${fallbackIndex}`);
  entry.subject = item.subject ?? '';
  entry.message = item.message ?? '';
  entry.user = item.user ?? '';
  entry.objectName = item.object_name ?? '';
  entry.type = item.type ?? '';
  entry.link = item.link ?? '';
  entry.objectType = item.object_type ?? '';
  entry.objectId = item.object_id !== undefined ? `${item.object_id}` : '';
  const stamp: number = item.timestamp !== undefined && item.timestamp > 0
    ? item.timestamp * 1000
    : (item.datetime !== undefined ? Date.parse(item.datetime) : 0);
  entry.timeMs = Number.isFinite(stamp) ? stamp : 0;
  entry.subjectRich = item.subject_rich !== undefined ? JSON.stringify(item.subject_rich) : '';
  entry.messageRich = item.message_rich !== undefined ? JSON.stringify(item.message_rich) : '';
  entry.rawJson = JSON.stringify(item);
  return entry;
}

/** 判断动态是否属于目标对象：对象 id 强匹配，或 object_name 路径匹配 */
function activityBelongsToTarget(entry: ActivityEntry, fileId: string, targetPath: string,
  includeChildren: boolean): boolean {
  if (fileId.length > 0 && entry.objectId.length > 0 && entry.objectId === fileId) {
    return true;
  }
  if (targetPath.length === 0) {
    return false;
  }
  const name: string = normalizeActivityTargetPath(entry.objectName);
  if (name.length === 0) {
    return false;
  }
  if (includeChildren) {
    return name === targetPath || name.startsWith(`${targetPath}/`);
  }
  return name === targetPath;
}

function errorTextOf(error: Object): string {
  if (error instanceof Error) {
    return error.message;
  }
  return 'Network request failed';
}

/** 已上传分块（编号与服务器上的长度） */
interface UploadedChunk {
  index: number;
  size: number;
}

/** 并行分块上传共享状态 */
interface UploadChunkState {
  next: number;
  doneBytes: number;
  totalBytes: number;
  failed: boolean;
  canceled: boolean;
  error: string;
}

/** 远端探测状态 */
export class BackupProbeState {
  static readonly FOUND: string = 'found';
  static readonly UNSUPPORTED: string = 'unsupported';
  static readonly ERROR: string = 'error';
}

/** 远端大小探测结果 */
class BackupSizeProbe {
  state: string = BackupProbeState.ERROR;
  size: number = -1;
}

/** 远端校验和探测结果 */
export class BackupChecksumProbe {
  state: string = BackupProbeState.ERROR;
  checksum: string = '';
}

/** 一次读取计算出的双哈希 */
export class FileHashPair {
  md5: string = '';
  sha1: string = '';
}

  /** 云端业务服务：目录浏览、收藏/最近、相册扫描、共享、动态、回收站与文件操作 */
export class CloudService {
  /** 分块上传块大小 */
  private static readonly CHUNK_SIZE: number = 8 * 1024 * 1024;
  /** 分块上传并发数 */
  private static readonly CHUNK_CONCURRENCY: number = 6;

  /** WebDAV 根路径：/remote.php/dav/files/{userId}/ */
  static davRootPath(account: CloudAccount): string {
    return `/remote.php/dav/files/${account.userId}/`;
  }

  /** WebDAV 根地址（带协议与主机） */
  static davRootUrl(account: CloudAccount): string {
    return `${account.serverUrl}/remote.php/dav/files/${encodeURIComponent(account.userId)}`;
  }

  /** 拼接 WebDAV 文件地址（自动编码路径） */
  static fileUrl(account: CloudAccount, relativePath: string): string {
    const root: string = CloudService.davRootUrl(account);
    const encoded: string = encodeRelativePath(relativePath);
    return encoded.length === 0 ? `${root}/` : `${root}/${encoded}`;
  }

  /** 服务端网页查看器地址（Nextcloud Viewer 路由，按 fileId） */
  static serverViewerUrl(account: CloudAccount, fileId: string): string {
    return `${account.serverUrl}/index.php/f/${encodeURIComponent(fileId)}`;
  }

  /** Files PDF Viewer 应用路由（优先用于 PDF 在线预览；fileId 可空） */
  static pdfViewerUrl(account: CloudAccount, relativePath: string, fileId: string): string {
    const clean: string = relativePath.replace(/^\/+/, '');
    let url: string = `${account.serverUrl}/index.php/apps/files/pdfviewer/?file=` +
      `${encodeURIComponent('/' + clean)}`;
    if (fileId.length > 0) {
      url = url + `&fileId=${encodeURIComponent(fileId)}`;
    }
    return url;
  }

  /** 网页查看器所需的 Basic 认证头（Authorization 值） */
  static viewerAuthHeader(account: CloudAccount): string {
    return HttpService.authHeader(account);
  }

  /** 将已解码路径转换为可访问的绝对 URL */
  static absoluteUrl(account: CloudAccount, decodedPath: string): string {
    let path: string = decodedPath;
    const webroot: string = CloudService.webrootOf(account.serverUrl);
    if (webroot.length > 0 &&
      (path === webroot || path.startsWith(`${webroot}/`))) {
      path = path.substring(webroot.length);
      if (!path.startsWith('/')) {
        path = `/${path}`;
      }
    }
    return `${account.serverUrl}${encodeURIComponent(path).replace(/%2F/g, '/')}`;
  }

  /** 服务器地址中的 Web 根路径（无子目录时为空串） */
  private static webrootOf(serverUrl: string): string {
    const lower: string = serverUrl.toLowerCase();
    let start: number = 0;
    if (lower.startsWith('https://')) {
      start = 8;
    } else if (lower.startsWith('http://')) {
      start = 7;
    }
    const rest: string = serverUrl.substring(start);
    const slash: number = rest.indexOf('/');
    if (slash < 0) {
      return '';
    }
    let webroot: string = rest.substring(slash);
    while (webroot.endsWith('/')) {
      webroot = webroot.substring(0, webroot.length - 1);
    }
    return webroot;
  }

  /**
   * 解析 OCS 响应的 meta.statuscode/message：失败时返回服务器可读文案（无则用 fallback），成功返回空串。
   * 解析失败或缺少 meta 时返回空串，交由调用方按 HTTP 状态处理，避免误判。
   */
  static ocsErrorMessage(text: string, fallback: string): string {
    let parsed: OcsMetaEnvelopeRaw | null = null;
    try {
      parsed = JSON.parse(text) as OcsMetaEnvelopeRaw;
    } catch (error) {
      return '';
    }
    if (parsed === null || parsed.ocs === undefined || parsed.ocs.meta === undefined) {
      return '';
    }
    const meta: OcsMetaRaw = parsed.ocs.meta;
    // OCS 成功码可能为 100（旧式）或 200（v2），错误码为 4xx/5xx；仅 >=300 视为失败
    const status: number = meta.statuscode !== undefined ? meta.statuscode : 200;
    if (status >= 300) {
      return meta.message !== undefined && meta.message.length > 0 ? meta.message : fallback;
    }
    return '';
  }

  /** 把 OCS 分享的 attributes 字段（字符串或对象）统一为 JSON 串，便于无损保留 */
  private static attributesOf(value: string | Object | null | undefined): string {
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'string') {
      return value;
    }
    return JSON.stringify(value);
  }

  /** 读取当前用户信息与配额 */
  static async loadUser(account: CloudAccount): Promise<CloudUserInfo | null> {
    const url: string = `${account.serverUrl}/ocs/v2.php/cloud/user?format=json`;
    const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
    if (response.code === 401) {
      throw AppError.fromResource(UiErrorKind.Unauthorized, $r('app.string.error_credentials').id,
        401, 'loadUser 401');
    }
    if (response.code !== 200) {
      throw AppError.fromResource(AppError.kindOfStatus(response.code), $r('app.string.error_load').id,
        response.code, `loadUser ${response.code}`);
    }
    const userMetaError: string = CloudService.ocsErrorMessage(response.text, 'Failed to load user');
    if (userMetaError.length > 0) {
      throw new AppError(UiErrorKind.Unknown, userMetaError, 0, response.code, 'loadUser meta failure');
    }
    const parsed = JSON.parse(response.text) as UserEnvelope;
    const data = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
    if (data === undefined) {
      return null;
    }
    const info: CloudUserInfo = {
      id: data.id ?? account.loginName,
      displayName: data.displayname ?? account.loginName,
      quotaUsed: data.quota !== undefined ? (data.quota.used ?? 0) : 0,
      quotaTotal: data.quota !== undefined ? (data.quota.total ?? 0) : 0,
      quotaFree: data.quota !== undefined ? (data.quota.free ?? 0) : 0,
      email: data.email !== undefined ? data.email : '',
      language: data.language !== undefined ? data.language : '',
      locale: data.locale !== undefined ? data.locale : '',
      rawJson: JSON.stringify(data)
    };
    return info;
  }

  /** 将能力里的 apiv2/apiv1（数组或对象）归一化为字符串列表 */
  private static stringListOf(value: string[] | Record<string, Object> | undefined): string[] {
    const result: string[] = [];
    if (value === undefined) {
      return result;
    }
    const source: string[] = Array.isArray(value) ? value : Object.keys(value);
    const seen: Set<string> = new Set<string>();
    for (let index = 0; index < source.length; index++) {
      const item: string = source[index];
      if (item.length === 0 || seen.has(item)) {
        continue;
      }
      seen.add(item);
      result.push(item);
    }
    return result;
  }

  /** 读取服务器能力集，用于判断共享/动态等功能是否可用；strict 为 true 时失败抛出 */
  static async loadCapabilities(account: CloudAccount, strict: boolean = false): Promise<CapabilityInfo> {
    const capabilities: CapabilityInfo = createDefaultCapabilities();
    try {
      const url: string = `${account.serverUrl}/ocs/v2.php/cloud/capabilities?format=json`;
      const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
      if (response.code !== 200) {
        if (strict) {
          throw new Error('Failed to load capabilities');
        }
        return capabilities;
      }
      const capsMetaError: string = CloudService.ocsErrorMessage(response.text, 'Failed to load capabilities');
      if (capsMetaError.length > 0) {
        if (strict) {
          throw new Error(capsMetaError);
        }
        return capabilities;
      }
      const parsed = JSON.parse(response.text) as CapabilitiesEnvelope;
      const data = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
      const caps = data !== undefined ? data.capabilities : undefined;
      if (caps === undefined) {
        if (strict) {
          throw new Error('Failed to load capabilities');
        }
        return capabilities;
      }
      capabilities.rawJson = JSON.stringify(caps);
      capabilities.sharingApi = caps.files_sharing !== undefined &&
        caps.files_sharing.api_enabled !== false;
      capabilities.resharing = caps.files_sharing === undefined ||
        caps.files_sharing.resharing !== false;
      capabilities.publicLinkSharing = caps.files_sharing === undefined ||
        caps.files_sharing.public === undefined ||
        caps.files_sharing.public.enabled !== false;
      capabilities.groupSharing = caps.files_sharing === undefined ||
        caps.files_sharing.group_sharing !== false;
      capabilities.emailSharing = caps.files_sharing === undefined ||
        caps.files_sharing.sharebymail === undefined ||
        caps.files_sharing.sharebymail.enabled !== false;
      capabilities.activityApi = caps.activity !== undefined;
      if (caps.activity !== undefined) {
        capabilities.activityApiV2Features = CloudService.stringListOf(caps.activity.apiv2);
        capabilities.activityApiV1Features = CloudService.stringListOf(caps.activity.apiv1);
        capabilities.activityRssFeed = caps.activity.rss_feed === true;
      }
      capabilities.notificationsApi = caps.notifications !== undefined;
      capabilities.assistant = caps.assistant !== undefined;
      capabilities.groupFolders = caps.groupfolders !== undefined;
      if (caps.richdocuments !== undefined) {
        capabilities.richDocuments = caps.richdocuments.direct_editing === true;
        capabilities.richDocumentsMimetypes =
          caps.richdocuments.mimetypes !== undefined ? caps.richdocuments.mimetypes : [];
        capabilities.richDocumentsServerUrl =
          CloudService.richDocumentsServerUrlOf(response.text, account.serverUrl);
        const richObject: Object = caps.richdocuments as Object;
        capabilities.richDocumentsWopiUrl = CloudService.findWopiUrl(richObject, 0);
        const richKeys: string[] = Object.keys(richObject as Record<string, Object>);
        const wopiUrl: string = capabilities.richDocumentsWopiUrl;
        hilog.info(0x0000, 'CloudCaps', 'richdocuments keys=%{public}s', richKeys.join(','));
        hilog.info(0x0000, 'CloudCaps',
          'wopi_url found=%{public}s scheme=%{public}s host=%{public}s',
          `${wopiUrl.length > 0}`, CloudService.schemeOf(wopiUrl),
          wopiUrl.length > 0 ? CloudService.hostOf(wopiUrl) : '');
      }
      return capabilities;
    } catch (error) {
      if (strict) {
        throw new Error('Failed to load capabilities');
      }
      return capabilities;
    }
  }

  /** 递归探测 richdocuments 配置中的 wopi_url（仅诊断，不参与判定） */
  private static findWopiUrl(value: Object, depth: number): string {
    if (depth > 4 || value === null) {
      return '';
    }
    const record: Record<string, Object> = value as Record<string, Object>;
    let keys: string[] = [];
    try {
      keys = Object.keys(record);
    } catch (error) {
      return '';
    }
    for (let index = 0; index < keys.length; index++) {
      const key: string = keys[index];
      const normalized: string = key.toLowerCase().replace(/_/g, '').replace(/-/g, '');
      if (normalized !== 'wopiurl') {
        continue;
      }
      const child: Object = record[key];
      if (typeof child !== 'string') {
        continue;
      }
      const candidate: string = child as string;
      if (CloudService.schemeOf(candidate).length > 0) {
        return candidate;
      }
    }
    for (let index = 0; index < keys.length; index++) {
      const child: Object = record[keys[index]];
      if (typeof child !== 'object' || child === null || Array.isArray(child)) {
        continue;
      }
      const found: string = CloudService.findWopiUrl(child, depth + 1);
      if (found.length > 0) {
        return found;
      }
    }
    return '';
  }

  /** 提取 URL 协议（仅诊断用） */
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

  /** 吞吐 MB/s（诊断用） */
  private static mbps(bytes: number, ms: number): string {
    if (bytes <= 0 || ms <= 0) {
      return '0';
    }
    const value: number = bytes / 1024 / 1024 / (ms / 1000);
    return `${Math.round(value * 10) / 10}`;
  }

  /** 从 richdocuments 能力字段中容错提取 Collabora/文档服务器地址 */
  private static richDocumentsServerUrlOf(text: string, serverUrl: string): string {
    try {
      const parsed = JSON.parse(text) as GenericCapabilitiesEnvelope;
      const data = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
      const caps: Record<string, Object> | undefined = data !== undefined ? data.capabilities : undefined;
      if (caps === undefined) {
        return '';
      }
      const rich: Object | undefined = caps['richdocuments'];
      if (rich === undefined || rich === null) {
        return '';
      }
      const record = rich as Record<string, Object>;
      const keys: string[] = Object.keys(record);
      const serverHost: string = CloudService.hostOf(serverUrl);
      for (let index = 0; index < keys.length; index++) {
        const value: Object = record[keys[index]];
        if (typeof value !== 'string') {
          continue;
        }
        const candidate: string = value as string;
        const lower: string = candidate.toLowerCase();
        if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
          continue;
        }
        const host: string = CloudService.hostOf(candidate);
        if (host.length > 0 && host !== serverHost) {
          return candidate;
        }
      }
    } catch (error) {
      return '';
    }
    return '';
  }

  /** 提取 URL 的 host（小写，含端口） */
  private static hostOf(url: string): string {
    const lower: string = url.toLowerCase();
    let start: number = 0;
    if (lower.startsWith('https://')) {
      start = 8;
    } else if (lower.startsWith('http://')) {
      start = 7;
    }
    const rest: string = lower.substring(start);
    const slash: number = rest.indexOf('/');
    return slash >= 0 ? rest.substring(0, slash) : rest;
  }

  /** 读取指定目录下的文件与子目录（PROPFIND Depth:1），并返回当前目录自身权限 */
  static async listFolderDetail(account: CloudAccount, relativePath: string): Promise<DavListing> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const response = await HttpService.sendText(url, 'PROPFIND',
      HttpService.davHeaders(account, '1'), PROPFIND_BODY);
    if (response.code === 401) {
      throw AppError.fromResource(UiErrorKind.Unauthorized, $r('app.string.error_unauthorized').id,
        401, 'listFolder 401');
    }
    if (response.code === 404) {
      throw AppError.fromResource(UiErrorKind.NotFound, $r('app.string.error_not_found').id,
        404, 'listFolder 404');
    }
    if (response.code !== 207 && response.code !== 200) {
      throw AppError.fromResource(AppError.kindOfStatus(response.code), $r('app.string.error_load').id,
        response.code, `listFolder ${response.code}`);
    }
    return DavParser.parseListing(response.text, CloudService.davRootPath(account),
      normalizeRelativePath(relativePath));
  }

  /** 读取指定目录下的文件与子目录（PROPFIND Depth:1） */
  static async listFolder(account: CloudAccount, relativePath: string): Promise<CloudFile[]> {
    const listing: DavListing = await CloudService.listFolderDetail(account, relativePath);
    return listing.files;
  }

  /** 读取收藏文件列表（REPORT oc:filter-files）；遇到瞬时错误重试一次 */
  static async listFavorites(account: CloudAccount): Promise<CloudFile[]> {
    const url: string = CloudService.fileUrl(account, '');
    let lastMessage: string = 'Failed to load favorites';
    for (let attempt = 0; attempt < 2; attempt++) {
      let response: HttpTextResult;
      try {
        const headers: rcp.RequestHeaders = attempt === 0
          ? HttpService.davHeadersWithoutDepth(account)
          : HttpService.davHeaders(account, '1');
        response = await HttpService.sendText(url, 'REPORT', headers, FAVORITES_BODY);
      } catch (error) {
        lastMessage = error instanceof Error ? error.message : 'Failed to load favorites';
        if (attempt === 0) {
          continue;
        }
        throw new Error(lastMessage);
      }
      if (response.code === 207 || response.code === 200) {
        const files: CloudFile[] = DavParser.parseFiles(response.text,
          CloudService.davRootPath(account), '');
        for (let index = 0; index < files.length; index++) {
          files[index].favorite = true;
        }
        return files;
      }
      if (response.code === 404) {
        return [];
      }
      lastMessage = `Failed to load favorites (HTTP ${response.code})`;
      const transient: boolean = response.code === 408 || response.code === 429 ||
        response.code === 500 || response.code === 502 || response.code === 503 ||
        response.code === 504;
      if (attempt === 0 && transient) {
        continue;
      }
      throw new Error(lastMessage);
    }
    throw new Error(lastMessage);
  }

  /** 读取回收站列表 */
  static async listTrash(account: CloudAccount): Promise<CloudFile[]> {
    const url: string = `${account.serverUrl}/remote.php/dav/trashbin/${encodeURIComponent(account.userId)}/trash`;
    const response = await HttpService.sendText(url, 'PROPFIND',
      HttpService.davHeaders(account, '1'), TRASH_BODY);
    if (response.code !== 207 && response.code !== 200) {
      throw new Error(`Failed to load trash (HTTP ${response.code})`);
    }
    return DavParser.parseTrash(response.text, url);
  }

  /** 读取共享列表：sharedWithMe 为 true 时读取与我共享的内容 */
  static async listShares(account: CloudAccount, sharedWithMe: boolean): Promise<ShareEntry[]> {
    const suffix: string = sharedWithMe ? '&shared_with_me=true' : '';
    const url: string =
      `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1/shares?format=json${suffix}`;
    const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
    if (response.code === 404) {
      throw new Error('File sharing app is not enabled on the server');
    }
    if (response.code !== 200) {
      throw new Error(`Failed to load shares (HTTP ${response.code})`);
    }
    const sharesMetaError: string = CloudService.ocsErrorMessage(response.text, 'Failed to load shares');
    if (sharesMetaError.length > 0) {
      throw new Error(sharesMetaError);
    }
    const parsed = JSON.parse(response.text) as ShareEnvelope;
    const data = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
    if (data === undefined) {
      return [];
    }
    const shares: ShareEntry[] = [];
    for (let index = 0; index < data.length; index++) {
      const item = data[index];
      const share: ShareEntry = createEmptyShare();
      share.id = item.id !== undefined ? `${item.id}` : '';
      share.path = item.path ?? '';
      share.itemType = item.item_type ?? '';
      share.mimeType = item.mimetype ?? '';
      share.shareType = item.share_type ?? -1;
      share.shareWith = item.share_with ?? '';
      share.shareWithDisplayName = item.share_with_displayname ?? share.shareWith;
      share.permissions = item.permissions ?? 0;
      share.token = item.token ?? '';
      share.url = item.url ?? '';
      share.timeMs = (item.stime ?? 0) * 1000;
      share.expiration = item.expiration !== undefined && item.expiration !== null ? item.expiration : '';
      share.note = item.note ?? '';
      share.hideDownload = item.hide_download === true;
      share.attributesJson = CloudService.attributesOf(item.attributes);
      share.rawJson = JSON.stringify(item);
      shares.push(share);
    }
    return shares;
  }

  /**
   * 动态查询 URL。
   * 规范端点：objectId 非空时用 `filter` 过滤类型并附加 object_type/object_id 做对象过滤；
   * objectId 为空时用 `all` 作为文件动态全量回退流。
   */
  private static fileActivityUrl(account: CloudAccount, limit: number, objectId: string): string {
    if (objectId.length > 0) {
      return `${account.serverUrl}/ocs/v2.php/apps/activity/api/v2/activity/filter` +
        `?format=json&limit=${limit}&object_type=files&object_id=${encodeURIComponent(objectId)}`;
    }
    return `${account.serverUrl}/ocs/v2.php/apps/activity/api/v2/activity/all` +
      `?format=json&limit=${limit}`;
  }

  /** 请求动态原始条目；非 200 或空载荷抛错 */
  private static async fetchActivityRaw(account: CloudAccount,
    url: string): Promise<ActivityItemRaw[]> {
    const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
    if (response.code !== 200) {
      throw AppError.fromResource(AppError.kindOfStatus(response.code), $r('app.string.error_load').id,
        response.code, `activity ${response.code}`, AppErrorCode.ActivityLoadFailed);
    }
    const parsed = JSON.parse(response.text) as ActivityEnvelope;
    const data = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
    if (data === undefined) {
      throw AppError.fromResource(UiErrorKind.Unknown, $r('app.string.error_load').id,
        0, 'activity empty payload', AppErrorCode.ActivityLoadFailed);
    }
    return data;
  }

  /**
   * 读取指定文件/文件夹的动态列表。
   * 部分服务器的 object_id 过滤不可靠，因此合并“对象过滤请求”和“文件动态流”，
   * 再按 object_id / object_name 路径做客户端过滤：
   * - 文件：仅对象 id 命中或路径精确匹配；
   * - 文件夹（includeChildren=true）：文件夹自身及其内部所有路径。
   */
  static async listFileActivity(account: CloudAccount, fileId: string,
    includeChildren: boolean = false, relativePath: string = ''): Promise<ActivityEntry[]> {
    const targetPath: string = normalizeActivityTargetPath(relativePath);
    if (fileId.length === 0 && targetPath.length === 0) {
      return [];
    }
    const urls: string[] = [];
    if (fileId.length > 0) {
      urls.push(CloudService.fileActivityUrl(account, 100, fileId));
    }
    if (targetPath.length > 0) {
      urls.push(CloudService.fileActivityUrl(account, 200, ''));
    }
    const merged: ActivityEntry[] = [];
    const seen: Set<string> = new Set<string>();
    let success: number = 0;
    let lastError: Error | null = null;
    for (let urlIndex = 0; urlIndex < urls.length; urlIndex++) {
      try {
        const data: ActivityItemRaw[] = await CloudService.fetchActivityRaw(account, urls[urlIndex]);
        success = success + 1;
        for (let index = 0; index < data.length; index++) {
          const entry: ActivityEntry = parseFileActivityItem(data[index], index);
          const key: string = `${entry.id}|${entry.timeMs}|${entry.objectId}|${entry.subject}`;
          if (seen.has(key)) {
            continue;
          }
          seen.add(key);
          if (activityBelongsToTarget(entry, fileId, targetPath, includeChildren)) {
            merged.push(entry);
          }
        }
      } catch (error) {
        lastError = error instanceof Error ? error : new Error('activity failed');
      }
    }
    if (success === 0 && lastError !== null) {
      if (lastError instanceof AppError && lastError.code === AppErrorCode.ActivityLoadFailed) {
        throw lastError;
      }
      throw AppError.fromResource(UiErrorKind.Unknown, $r('app.string.error_load').id,
        0, 'activity parse failed', AppErrorCode.ActivityLoadFailed);
    }
    merged.sort((left: ActivityEntry, right: ActivityEntry): number => right.timeMs - left.timeMs);
    return merged;
  }
  /** 统计文件夹内条目数量 */
  static async countFolderItems(account: CloudAccount, relativePath: string): Promise<number> {
    try {
      const items: CloudFile[] = await CloudService.listFolder(account, relativePath);
      return items.length;
    } catch (error) {
      return 0;
    }
  }
  /** 读取指定文件/文件夹的动态条数（与列表同口径） */
  static async countFileActivity(account: CloudAccount, fileId: string,
    includeChildren: boolean = false, relativePath: string = ''): Promise<number> {
    if (fileId.length === 0 && normalizeActivityTargetPath(relativePath).length === 0) {
      return 0;
    }
    try {
      const entries: ActivityEntry[] = await CloudService.listFileActivity(account, fileId,
        includeChildren, relativePath);
      return entries.length;
    } catch (error) {
      return 0;
    }
  }
  /** 创建文件夹（MKCOL） */
  static async createFolder(account: CloudAccount, relativePath: string): Promise<void> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const response = await HttpService.sendText(url, 'MKCOL', HttpService.davHeadersWithoutDepth(account));
    if (response.code === 405) {
      throw new Error('A folder with the same name already exists');
    }
    if (response.code !== 201 && response.code !== 200) {
      throw new Error(`Failed to create folder (HTTP ${response.code})`);
    }
  }

  /** 确保远端文件夹存在；已存在时直接返回 */
  static async ensureFolder(account: CloudAccount, relativePath: string): Promise<void> {
    const clean: string = normalizeRelativePath(relativePath);
    if (clean.length === 0) {
      return;
    }
    if (await CloudService.exists(account, clean)) {
      return;
    }
    try {
      await CloudService.createFolder(account, clean);
    } catch (error) {
      if (await CloudService.exists(account, clean)) {
        return;
      }
      throw error instanceof Error ? error : new Error('Failed to create folder');
    }
  }

  /** 判断远端路径是否存在（PROPFIND Depth 0）；非 404 的失败会抛出，避免误判为存在 */
  static async exists(account: CloudAccount, relativePath: string): Promise<boolean> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const body: string =
      '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>';
    try {
      const result = await HttpService.sendTextWithHeaders(url, 'PROPFIND',
        HttpService.davHeaders(account, '0'), body);
      if (result.code === 207 || result.code === 200) {
        return true;
      }
      if (result.code === 404) {
        return false;
      }
      throw AppError.fromResource(AppError.kindOfStatus(result.code), $r('app.string.error_check_target').id,
        result.code, `exists ${result.code}`, AppErrorCode.PathCheckFailed);
    } catch (error) {
      if (error instanceof AppError && error.code === AppErrorCode.PathCheckFailed) {
        throw error;
      }
      throw AppError.fromResource(UiErrorKind.Unknown, $r('app.string.error_check_target').id,
        0, 'exists check failed', AppErrorCode.PathCheckFailed);
    }
  }

  /** 删除文件或目录（DELETE） */
  static async removeItem(account: CloudAccount, file: CloudFile): Promise<void> {
    let url: string = '';
    if (file.hrefPath.indexOf('/trashbin/') >= 0) {
      url = CloudService.absoluteUrl(account, file.hrefPath);
    } else {
      url = CloudService.fileUrl(account, file.path);
    }
    const response = await HttpService.sendText(url, 'DELETE', HttpService.davHeadersWithoutDepth(account));
    if (response.code !== 204 && response.code !== 200) {
      throw new Error(`Failed to delete (HTTP ${response.code})`);
    }
  }

  /** 还原回收站条目，原位置同名时自动生成新名称 */
  static async restoreTrashItem(account: CloudAccount, file: CloudFile): Promise<string> {
    const original: string = normalizeRelativePath(file.permissions);
    if (original.length === 0) {
      throw new Error('Missing original location; cannot restore');
    }
    const firstCode: number = await CloudService.moveTrashTo(account, file.hrefPath, original);
    if (firstCode === 201 || firstCode === 204 || firstCode === 200) {
      return original;
    }
    if (firstCode !== 409 && firstCode !== 412) {
      throw new Error(`Failed to restore (HTTP ${firstCode})`);
    }

    const slash: number = original.lastIndexOf('/');
    const parent: string = slash >= 0 ? original.substring(0, slash) : '';
    const name: string = slash >= 0 ? original.substring(slash + 1) : original;
    for (let index = 1; index <= 50; index++) {
      const candidateName: string = CloudService.renamedEntry(name, file.isDir, index);
      const candidate: string = parent.length > 0 ? `${parent}/${candidateName}` : candidateName;
      if (await CloudService.exists(account, candidate)) {
        continue;
      }
      const code: number = await CloudService.moveTrashTo(account, file.hrefPath, candidate);
      if (code === 201 || code === 204 || code === 200) {
        return candidate;
      }
      if (code !== 409 && code !== 412) {
        throw new Error(`Failed to restore (HTTP ${code})`);
      }
    }
    throw new Error('Failed to restore: no available name');
  }

  /** 执行回收站 MOVE，目标已存在时不覆盖 */
  private static async moveTrashTo(account: CloudAccount, sourceHref: string,
    targetRelative: string): Promise<number> {
    const source: string = CloudService.absoluteUrl(account, sourceHref);
    const fullTarget: string = CloudService.davRootPath(account) + normalizeRelativePath(targetRelative);
    const destination: string =
      `${account.serverUrl}${encodeURIComponent(fullTarget).replace(/%2F/g, '/')}`;
    const headers = HttpService.moveHeaders(account, destination);
    headers['overwrite'] = 'F';
    const response = await HttpService.sendText(source, 'MOVE', headers);
    return response.code;
  }

  /** 生成“名称 (n)”候选名，保留文件扩展名 */
  private static renamedEntry(name: string, isDir: boolean, index: number): string {
    if (isDir) {
      return `${name} (${index})`;
    }
    const dot: number = name.lastIndexOf('.');
    if (dot <= 0 || dot === name.length - 1) {
      return `${name} (${index})`;
    }
    return `${name.substring(0, dot)} (${index})${name.substring(dot)}`;
  }

  /** 生成目标目录下第一个可用的“名称 (n)”路径 */
  static async uniqueTargetPath(account: CloudAccount, folder: string, name: string,
    isDir: boolean): Promise<string> {
    for (let index = 1; index <= 50; index++) {
      const candidateName: string = CloudService.renamedEntry(name, isDir, index);
      const candidate: string = folder.length > 0 ? `${folder}/${candidateName}` : candidateName;
      if (!(await CloudService.exists(account, candidate))) {
        return candidate;
      }
    }
    throw new Error('No available destination name');
  }

  /** 移动或重命名文件或目录（MOVE） */
  static async moveItem(account: CloudAccount, fromPath: string, toPath: string,
    overwrite: boolean = true): Promise<void> {
    const source: string = CloudService.fileUrl(account, fromPath);
    const targetRelative: string = CloudService.davRootPath(account) + normalizeRelativePath(toPath);
    const destination: string =
      `${account.serverUrl}${encodeURIComponent(targetRelative).replace(/%2F/g, '/')}`;
    const headers = HttpService.moveHeaders(account, destination);
    headers['overwrite'] = overwrite ? 'T' : 'F';
    const response = await HttpService.sendText(source, 'MOVE', headers);
    if (response.code !== 201 && response.code !== 204 && response.code !== 200) {
      throw new Error(`Failed to rename (HTTP ${response.code})`);
    }
  }

  /** 复制文件或目录（COPY） */
  static async copyItem(account: CloudAccount, fromPath: string, toPath: string,
    overwrite: boolean = true): Promise<void> {
    const source: string = CloudService.fileUrl(account, fromPath);
    const targetRelative: string = CloudService.davRootPath(account) + normalizeRelativePath(toPath);
    const destination: string =
      `${account.serverUrl}${encodeURIComponent(targetRelative).replace(/%2F/g, '/')}`;
    const headers = HttpService.moveHeaders(account, destination);
    headers['overwrite'] = overwrite ? 'T' : 'F';
    const response = await HttpService.sendText(source, 'COPY', headers);
    if (response.code !== 201 && response.code !== 204 && response.code !== 200) {
      throw new Error(`Failed to copy (HTTP ${response.code})`);
    }
  }

  /** 共享给内部用户或群组（shareType：0 用户 / 1 群组） */
  static async createInternalShare(account: CloudAccount, relativePath: string, shareWith: string,
    shareType: number = 0, permissions: number = 31, expireDate: string = ''): Promise<string> {
    const url: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1/shares?format=json`;
    let body: string = `path=${encodeURIComponent('/' + normalizeRelativePath(relativePath))}` +
      `&shareType=${shareType}&shareWith=${encodeURIComponent(shareWith)}&permissions=${permissions}`;
    if (expireDate.length > 0) {
      body = body + `&expireDate=${encodeURIComponent(expireDate)}`;
    }
    const headers = HttpService.ocsHeaders(account);
    headers['content-type'] = 'application/x-www-form-urlencoded';
    const response = await HttpService.sendText(url, 'POST', headers, body);
    if (response.code !== 200 && response.code !== 201) {
      throw new Error(`Failed to share (HTTP ${response.code})`);
    }
    let shareId: string = '';
    try {
      const parsed = JSON.parse(response.text) as ShareCreateEnvelope;
      if (parsed.ocs !== undefined && parsed.ocs.meta !== undefined &&
        parsed.ocs.meta.statuscode !== undefined && parsed.ocs.meta.statuscode >= 300) {
        throw new Error(parsed.ocs.meta.message !== undefined && parsed.ocs.meta.message.length > 0
          ? parsed.ocs.meta.message : 'Failed to share. Check the username or group name.');
      }
      if (parsed.ocs !== undefined && parsed.ocs.data !== undefined && parsed.ocs.data.id !== undefined) {
        shareId = `${parsed.ocs.data.id}`;
      }
    } catch (error) {
      if (error instanceof Error) {
        throw error;
      }
    }
    return shareId;
  }

  /** 搜索可共享的用户/群组（空关键词返回全部通讯录）；lookup=true 时包含联邦/远程共享对象 */
  static async searchSharees(account: CloudAccount, query: string, itemType: string,
    lookup: boolean = false): Promise<ShareeItem[]> {
    const base: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1`;
    const lookupParam: string = lookup ? '&lookup=true' : '';
    const url: string = `${base}/sharees?format=json&search=${encodeURIComponent(query.trim())}` +
      `&itemType=${encodeURIComponent(itemType)}&perPage=100${lookupParam}`;
    const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
    if (response.code !== 200) {
      throw new Error(`Failed to search share recipients (HTTP ${response.code})`);
    }
    const shareeMetaError: string =
      CloudService.ocsErrorMessage(response.text, 'Failed to search share recipients');
    if (shareeMetaError.length > 0) {
      throw new Error(shareeMetaError);
    }
    const result: ShareeItem[] = [];
    let parsed: OcsShareesEnvelope | null = null;
    try {
      parsed = JSON.parse(response.text) as OcsShareesEnvelope;
    } catch (parseError) {
      return result;
    }
    if (parsed === null || parsed.ocs === undefined || parsed.ocs.data === undefined) {
      return result;
    }
    const data: OcsShareesData = parsed.ocs.data;
    if (data.exact !== undefined) {
      CloudService.appendSharees(result, data.exact.users, 'user', 0);
      CloudService.appendSharees(result, data.exact.groups, 'group', 1);
    }
    CloudService.appendSharees(result, data.users, 'user', 0);
    CloudService.appendSharees(result, data.groups, 'group', 1);
    return result;
  }

  /** 将 OCS sharee 分组追加到结果列表（自动去重） */
  private static appendSharees(target: ShareeItem[], entries: ShareeEntry[] | undefined,
    kind: string, shareType: number): void {
    if (entries === undefined) {
      return;
    }
    for (let i = 0; i < entries.length; i++) {
      const entry: ShareeEntry = entries[i];
      const id: string = entry.value !== undefined && entry.value.shareWith !== undefined
        ? entry.value.shareWith : entry.label;
      let exists: boolean = false;
      for (let j = 0; j < target.length; j++) {
        if (target[j].shareType === shareType && target[j].id === id) {
          exists = true;
          break;
        }
      }
      if (exists) {
        continue;
      }
      let displayName: string = entry.label !== undefined ? entry.label : id;
      if (entry.value !== undefined) {
        if (entry.value.displayname !== undefined && entry.value.displayname.length > 0) {
          displayName = entry.value.displayname;
        } else if (entry.value.displayName !== undefined && entry.value.displayName.length > 0) {
          displayName = entry.value.displayName;
        }
      }
      target.push({
        id: id,
        displayName: displayName,
        shareType: shareType,
        kind: kind,
        rawJson: JSON.stringify(entry)
      });
    }
  }
  /** 获取文件已有的内部共享列表 */
  static async listFileShares(account: CloudAccount, relativePath: string): Promise<FileShare[]> {
    const base: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1`;
    const url: string = `${base}/shares?format=json&reshares=true` +
      `&path=${encodeURIComponent('/' + normalizeRelativePath(relativePath))}`;
    const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
    hilog.info(0x0000, 'Shares', 'code=%{public}d len=%{public}d url=%{public}s',
      response.code, response.text.length, url);
    const result: FileShare[] = [];
    if (response.code !== 200) {
      return result;
    }
    if (CloudService.ocsErrorMessage(response.text, 'share').length > 0) {
      return result;
    }
    let parsed: OcsSharesEnvelope | null = null;
    try {
      parsed = JSON.parse(response.text) as OcsSharesEnvelope;
    } catch (parseError) {
      return result;
    }
    if (parsed === null || parsed.ocs === undefined || parsed.ocs.data === undefined) {
      return result;
    }
    const items: OcsShareRaw[] = parsed.ocs.data;
    const expectedPath: string = '/' + normalizeRelativePath(relativePath);
    for (let i = 0; i < items.length; i++) {
      const item: OcsShareRaw = items[i];
      const shareType: number = item.share_type ?? -1;
      if (shareType !== 0 && shareType !== 1) {
        continue;
      }
      if (item.path !== undefined && item.path !== expectedPath) {
        continue;
      }
      const ownerId: string = item.uid_owner !== undefined ? item.uid_owner : '';
      const ownerKnown: boolean = ownerId.length > 0;
      const isOwner: boolean = ownerKnown && ownerId === account.userId;
      result.push({
        id: item.id !== undefined ? `${item.id}` : '',
        shareWith: item.share_with !== undefined ? item.share_with : '',
        displayName: item.share_with_displayname !== undefined
          ? item.share_with_displayname : (item.share_with ?? ''),
        shareType: shareType,
        permissions: item.permissions ?? 1,
        ownerId: ownerId,
        canEdit: item.can_edit !== undefined ? item.can_edit : (!ownerKnown || isOwner),
        canDelete: item.can_delete !== undefined ? item.can_delete : (!ownerKnown || isOwner),
        custom: ((item.permissions ?? 1) & 31) !== 1 && ((item.permissions ?? 1) & 31) !== 15,
        expiration: item.expiration !== undefined && item.expiration !== null ? item.expiration : '',
        note: item.note !== undefined ? item.note : '',
        hideDownload: item.hide_download === true,
        attributesJson: CloudService.attributesOf(item.attributes),
        rawJson: JSON.stringify(item)
      });
    }
    return result;
  }

  /** 构造“禁止下载”的 OCS 分享属性 JSON（分享属性新特性）；允许下载时返回空串 */
  static buildDownloadDisabledAttribute(allowDownload: boolean): string {
    if (allowDownload) {
      return '';
    }
    return '[{"scope":"permissions","key":"download","enabled":false}]';
  }

  /** 修改共享权限（PUT /shares/{id}）；clearExpire 为 true 时清除到期时间 */
  static async updateSharePermissions(account: CloudAccount, shareId: string, permissions: number,
    expireDate: string = '', clearExpire: boolean = false, attributesJson: string = ''): Promise<void> {
    const base: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1`;
    const headers = HttpService.ocsHeaders(account);
    headers['content-type'] = 'application/x-www-form-urlencoded';
    let body: string = `permissions=${permissions}`;
    if (expireDate.length > 0) {
      body = body + `&expireDate=${encodeURIComponent(expireDate)}`;
    } else if (clearExpire) {
      // 空值用于移除既有到期时间（需服务器支持该语义）
      body = body + '&expireDate=';
    }
    if (attributesJson.length > 0) {
      body = body + `&attributes=${encodeURIComponent(attributesJson)}`;
    }
    const response = await HttpService.sendText(`${base}/shares/${shareId}?format=json`, 'PUT', headers, body);
    if (response.code !== 200) {
      throw new Error(`Failed to update permissions (HTTP ${response.code})`);
    }
    const updateMetaError: string = CloudService.ocsErrorMessage(response.text, 'Failed to update permissions');
    if (updateMetaError.length > 0) {
      throw new Error(updateMetaError);
    }
  }

  /** 删除共享（DELETE /shares/{id}） */
  static async deleteShare(account: CloudAccount, shareId: string): Promise<void> {
    const base: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1`;
    const response = await HttpService.sendText(`${base}/shares/${shareId}?format=json`, 'DELETE',
      HttpService.ocsHeaders(account));
    if (response.code !== 200) {
      throw new Error(`Failed to delete share (HTTP ${response.code})`);
    }
    const deleteMetaError: string = CloudService.ocsErrorMessage(response.text, 'Failed to delete share');
    if (deleteMetaError.length > 0) {
      throw new Error(deleteMetaError);
    }
  }

  /** 创建公开共享链接（默认仅查看）；attributesJson 走分享属性新特性 */
  static async createShareLink(account: CloudAccount, relativePath: string,
    permissions: number = 1, label: string = '', attributesJson: string = ''): Promise<LinkShare> {
    const url: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1/shares?format=json`;
    // 上传权限由 permissions 的 CREATE 位(4)表达；不再发送 legacy publicUpload
    let body: string = `path=${encodeURIComponent('/' + normalizeRelativePath(relativePath))}` +
      `&shareType=3&permissions=${permissions}`;
    if (label.length > 0) {
      body = body + `&label=${encodeURIComponent(label)}`;
    }
    if (attributesJson.length > 0) {
      body = body + `&attributes=${encodeURIComponent(attributesJson)}`;
    }
    const headers = HttpService.ocsHeaders(account);
    headers['content-type'] = 'application/x-www-form-urlencoded';
    const response = await HttpService.sendText(url, 'POST', headers, body);
    if (response.code !== 200 && response.code !== 201) {
      throw new Error(`Failed to create share (HTTP ${response.code})`);
    }
    const parsed = JSON.parse(response.text) as ShareCreateEnvelope;
    const data: ShareCreateRaw | undefined = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
    const shareUrl: string = data !== undefined ? (data.url ?? '') : '';
    if (shareUrl.length === 0) {
      throw new Error('Server did not return a share link');
    }
    const shareId: string = data !== undefined && data.id !== undefined ? `${data.id}` : '';
    const sharePerm: number = data !== undefined && data.permissions !== undefined
      ? data.permissions : permissions;
    const shareLabel: string = data !== undefined && data.label !== undefined ? data.label : label;
    return {
      id: shareId,
      url: shareUrl,
      label: shareLabel,
      permissions: sharePerm,
      ownerId: account.userId,
      canEdit: true,
      canDelete: true,
      custom: (sharePerm & 15) !== 1 && (sharePerm & 15) !== 15,
      expiration: data !== undefined && data.expiration !== undefined && data.expiration !== null
        ? data.expiration : '',
      note: data !== undefined && data.note !== undefined ? data.note : '',
      hideDownload: data !== undefined && data.hide_download === true,
      attributesJson: data !== undefined ? CloudService.attributesOf(data.attributes) : '',
      rawJson: data !== undefined ? JSON.stringify(data) : ''
    };
  }

  /** 获取文件已有的公开共享链接列表 */
  static async listLinkShares(account: CloudAccount, relativePath: string): Promise<LinkShare[]> {
    const base: string = `${account.serverUrl}/ocs/v2.php/apps/files_sharing/api/v1`;
    const url: string = `${base}/shares?format=json&reshares=true` +
      `&path=${encodeURIComponent('/' + normalizeRelativePath(relativePath))}`;
    const response = await HttpService.sendText(url, 'GET', HttpService.ocsHeaders(account));
    const result: LinkShare[] = [];
    if (response.code !== 200) {
      return result;
    }
    if (CloudService.ocsErrorMessage(response.text, 'share').length > 0) {
      return result;
    }
    let parsed: OcsSharesEnvelope | null = null;
    try {
      parsed = JSON.parse(response.text) as OcsSharesEnvelope;
    } catch (parseError) {
      return result;
    }
    if (parsed === null || parsed.ocs === undefined || parsed.ocs.data === undefined) {
      return result;
    }
    const items: OcsShareRaw[] = parsed.ocs.data;
    const expectedPath: string = '/' + normalizeRelativePath(relativePath);
    for (let i = 0; i < items.length; i++) {
      const item: OcsShareRaw = items[i];
      if ((item.share_type ?? -1) !== 3) {
        continue;
      }
      if (item.path !== undefined && item.path !== expectedPath) {
        continue;
      }
      const token: string = item.token !== undefined ? item.token : '';
      const linkUrl: string = item.url !== undefined && item.url.length > 0 ? item.url
        : (token.length > 0 ? `${account.serverUrl}/s/${token}` : '');
      if (linkUrl.length === 0) {
        continue;
      }
      const perms: number = item.permissions ?? 1;
      const ownerId: string = item.uid_owner !== undefined ? item.uid_owner : '';
      const ownerKnown: boolean = ownerId.length > 0;
      const isOwner: boolean = ownerKnown && ownerId === account.userId;
      result.push({
        id: item.id !== undefined ? `${item.id}` : token,
        url: linkUrl,
        label: item.label !== undefined ? item.label : '',
        permissions: perms,
        ownerId: ownerId,
        canEdit: item.can_edit !== undefined ? item.can_edit : (!ownerKnown || isOwner),
        canDelete: item.can_delete !== undefined ? item.can_delete : (!ownerKnown || isOwner),
        custom: (perms & 15) !== 1 && (perms & 15) !== 15,
        expiration: item.expiration !== undefined && item.expiration !== null ? item.expiration : '',
        note: item.note !== undefined ? item.note : '',
        hideDownload: item.hide_download === true,
        attributesJson: CloudService.attributesOf(item.attributes),
        rawJson: JSON.stringify(item)
      });
    }
    return result;
  }
  /** 上传文件到指定相对路径（PUT，可选 If-Match、OC-Checksum 与 X-OC-Mtime） */
  static async uploadFile(account: CloudAccount, relativePath: string, bytes: ArrayBuffer,
    etag: string = '', checksum: string = '', control: UploadControl | null = null,
    token: number = 1, mtimeSec: number = 0): Promise<void> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const headers = HttpService.binaryHeaders(account);
    if (etag.length > 0) {
      headers['if-match'] = etag;
    }
    if (checksum.length > 0) {
      headers['oc-checksum'] = checksum;
    }
    if (mtimeSec > 0) {
      headers['x-oc-mtime'] = `${mtimeSec}`;
    }
    const code: number = control !== null
      ? await HttpService.sendBytesWithControl(url, 'PUT', headers, bytes, control, token)
      : await HttpService.sendBytes(url, 'PUT', headers, bytes);
    if (code !== 201 && code !== 204 && code !== 200) {
      if (code === 412) {
        throw new Error('File changed on the server; upload rejected (ETag mismatch)');
      }
      throw new Error(`Upload failed (HTTP ${code})`);
    }
  }

  /** 流式下载文件到指定目标（支持进度回调、Range 断点续传与取消），返回 HTTP 状态码 */
  static async downloadFileTo(account: CloudAccount, relativePath: string, target: rcp.DownloadToFile,
    onProgress: (totalSize: number, transferredSize: number) => void,
    rangeStart: number = 0, ifRangeEtag: string = '',
    control: DownloadControl | null = null): Promise<number> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const status: number = await HttpService.downloadTo(url, account, target, onProgress,
      rangeStart, ifRangeEtag, control);
    if (status < 200 || status >= 300) {
      throw new Error(`Download failed (HTTP ${status})`);
    }
    if (rangeStart > 0 && status !== 206) {
      throw new Error('Server did not return resume data');
    }
    return status;
  }

  /** 流式下载文件夹打包 ZIP 到指定目标（WebDAV 目录 + Accept: application/zip），支持进度回调与取消 */
  static async downloadFolderZipTo(account: CloudAccount, relativePath: string, target: rcp.DownloadToFile,
    onProgress: (totalSize: number, transferredSize: number) => void,
    rangeStart: number = 0, ifRangeEtag: string = '',
    control: DownloadControl | null = null): Promise<void> {
    // 官方客户端 API：GET remote.php/dav/files/{user}/{folder} + Accept: application/zip
    // 走 WebDAV（Basic 认证可用），而非网页路由 download.php（该路由对 Basic 认证会返回登录页）
    const url: string = CloudService.fileUrl(account, relativePath);
    const status: number = await HttpService.downloadTo(url, account, target, onProgress,
      rangeStart, ifRangeEtag, control, true, 'application/zip');
    if (status < 200 || status >= 300) {
      throw new Error(`Download failed (HTTP ${status})`);
    }
  }
  /** 设置或取消收藏（PROPPATCH oc:favorite） */
  static async setFavorite(account: CloudAccount, relativePath: string, favorite: boolean): Promise<void> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const value: string = favorite ? '1' : '0';
    const body: string =
      '<?xml version="1.0" encoding="UTF-8"?>' +
      '<d:propertyupdate xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      `<d:set><d:prop><oc:favorite>${value}</oc:favorite></d:prop></d:set>` +
      '</d:propertyupdate>';
    const response = await HttpService.sendText(url, 'PROPPATCH',
      HttpService.davHeadersWithoutDepth(account), body);
    if (response.code !== 207 && response.code !== 200) {
      throw new Error(`Failed to update favorite (HTTP ${response.code})`);
    }
  }

  /** 下载文件原始字节 */
  static async downloadBytes(account: CloudAccount, relativePath: string): Promise<ArrayBuffer | undefined> {
    const url: string = CloudService.fileUrl(account, relativePath);
    return HttpService.getBytes(url, account);
  }

  /** 分块上传目录地址（Chunked v2） */
  static uploadDirUrl(account: CloudAccount, uploadId: string): string {
    return `${account.serverUrl}/remote.php/dav/uploads/${encodeURIComponent(account.userId)}/${uploadId}`;
  }

  /** 创建分块上传目录（MKCOL + Destination） */
  static async createChunkUpload(account: CloudAccount, uploadId: string, destUrl: string): Promise<void> {
    const headers: rcp.RequestHeaders = HttpService.davHeadersWithoutDepth(account);
    headers['destination'] = destUrl;
    const response = await HttpService.sendText(CloudService.uploadDirUrl(account, uploadId), 'MKCOL', headers);
    if (response.code !== 201 && response.code !== 200 && response.code !== 405) {
      throw new Error(`Failed to create upload folder (HTTP ${response.code})`);
    }
  }

  /** 上传单个分块（Destination + OC-Total-Length），可复用会话与取消控制 */
  static async putChunk(account: CloudAccount, uploadId: string, index: number, bytes: ArrayBuffer,
    destUrl: string, totalSize: number, session: rcp.Session | null = null,
    control: UploadControl | null = null, token: number = 1): Promise<void> {
    const chunkName: string = index.toString().padStart(5, '0');
    const headers: rcp.RequestHeaders = HttpService.davHeadersWithoutDepth(account);
    headers['destination'] = destUrl;
    headers['oc-total-length'] = `${totalSize}`;
    const chunkUrl: string = `${CloudService.uploadDirUrl(account, uploadId)}/${chunkName}`;
    const code: number = control !== null
      ? (session !== null
        ? await HttpService.sendBytesOnSessionWithControl(session, chunkUrl, 'PUT', headers, bytes,
          control, token)
        : await HttpService.sendBytesWithControl(chunkUrl, 'PUT', headers, bytes, control, token))
      : (session !== null
        ? await HttpService.sendBytesOnSession(session, chunkUrl, 'PUT', headers, bytes)
        : await HttpService.sendBytes(chunkUrl, 'PUT', headers, bytes));
    if (code !== 201 && code !== 200 && code !== 204) {
      throw new Error(`Failed to upload chunk (HTTP ${code})`);
    }
  }

  /** 列出上传目录中已存在的分块及其长度（用于续传时校验残块）；404 表示上传目录已失效 */
  static async listUploadedChunks(account: CloudAccount, uploadId: string): Promise<UploadedChunk[] | null> {
    const body: string =
      '<?xml version="1.0" encoding="UTF-8"?>' +
      '<d:propfind xmlns:d="DAV:"><d:prop><d:getcontentlength/></d:prop></d:propfind>';
    const response = await HttpService.sendText(CloudService.uploadDirUrl(account, uploadId), 'PROPFIND',
      HttpService.davHeaders(account, '1'), body);
    if (response.code === 404) {
      return null;
    }
    const result: UploadedChunk[] = [];
    if (response.code !== 207 && response.code !== 200) {
      // 非 404 的失败也视为会话不可确认，交由上层重建会话，避免基于空分块重复上传
      return null;
    }
    const blockPattern = new RegExp('<(?:\\w+:)?response\\b[\\s\\S]*?<\\/(?:\\w+:)?response>', 'gi');
    let block: RegExpExecArray | null = blockPattern.exec(response.text);
    while (block !== null) {
      const nameMatch = new RegExp('uploads\\/[^<]*?\\/(\\d{1,8})\\s*<', 'i').exec(block[0]);
      if (nameMatch !== null) {
        const index: number = Number.parseInt(nameMatch[1], 10);
        if (!Number.isNaN(index)) {
          const sizeMatch = new RegExp('getcontentlength[^>]*>\\s*(\\d+)\\s*<', 'i').exec(block[0]);
          const chunkSize: number = sizeMatch !== null ? Number.parseInt(sizeMatch[1], 10) : -1;
          result.push({ index: index, size: Number.isNaN(chunkSize) ? -1 : chunkSize });
        }
      }
      block = blockPattern.exec(response.text);
    }
    return result;
  }

  /** 合并分块（MOVE .file 到目标），可携带整文件校验和（如 MD5:xxxx）与修改时间 */
  static async assembleChunks(account: CloudAccount, uploadId: string, destUrl: string,
    totalSize: number, checksum: string = '', mtimeSec: number = 0): Promise<void> {
    const headers: rcp.RequestHeaders = HttpService.davHeadersWithoutDepth(account);
    headers['destination'] = destUrl;
    headers['oc-total-length'] = `${totalSize}`;
    if (checksum.length > 0) {
      headers['oc-checksum'] = checksum;
    }
    if (mtimeSec > 0) {
      headers['x-oc-mtime'] = `${mtimeSec}`;
    }
    const response = await HttpService.sendText(
      `${CloudService.uploadDirUrl(account, uploadId)}/.file`, 'MOVE', headers);
    if (response.code !== 201 && response.code !== 204 && response.code !== 200) {
      throw new Error(`Failed to merge chunks (HTTP ${response.code})`);
    }
  }

  /** 中止分块上传并清理上传目录 */
  static async abortChunkUpload(account: CloudAccount, uploadId: string): Promise<void> {
    try {
      await HttpService.sendText(`${CloudService.uploadDirUrl(account, uploadId)}/`, 'DELETE',
        HttpService.davHeadersWithoutDepth(account));
    } catch (error) {
      return;
    }
  }

  /** 创建新的分块上传会话并持久化 */
  private static async createUploadSession(account: CloudAccount, context: common.UIAbilityContext,
    key: string, remotePath: string, size: number): Promise<UploadSession> {
    const uploadId: string = `${Date.now()}-${util.generateRandomUUID()}`;
    const mkcolStart: number = Date.now();
    await CloudService.createChunkUpload(account, uploadId, CloudService.fileUrl(account, remotePath));
    TransferPerf.log('chunk_mkcol',
      `path=${remotePath} ms=${Date.now() - mkcolStart}`);
    const created: UploadSession = {
      key: key,
      uploadId: uploadId,
      remotePath: remotePath,
      totalSize: size,
      uploadedChunks: [],
      updatedAt: Date.now()
    };
    const saveStart: number = Date.now();
    await TransferStore.saveUploadSession(context, created);
    TransferPerf.log('chunk_session_save',
      `path=${remotePath} ms=${Date.now() - saveStart}`);
    return created;
  }

  /** 分块上传本地文件（并行分块 + 整文件 MD5 + 续传残块校验 + 合并后校验） */
  static async chunkedUploadFile(account: CloudAccount, remotePath: string, localPath: string, totalSize: number,
    context: common.UIAbilityContext,
    onProgress: (uploadedBytes: number, totalBytes: number) => void,
    onStage: (text: string) => void = () => {},
    control: UploadControl | null = null,
    requireChecksum: boolean = false): Promise<BackupVerifyLevel> {
    const totalStart: number = Date.now();
    onStage(Strings.text($r('app.string.transfer_stage_preparing_upload').id));
    CloudService.throwIfCanceled(control);
    let size: number = totalSize;
    if (size <= 0) {
      size = CloudService.localSize(localPath);
    }
    const destUrl: string = CloudService.fileUrl(account, remotePath);
    const mtimeSec: number = CloudService.localMtimeSeconds(localPath);
    const key: string = TransferStore.uploadKey(AccountStore.accountId(account), remotePath, size,
      mtimeSec);
    const chunkSize: number = CloudService.CHUNK_SIZE;
    const sessionStart: number = Date.now();
    let session = await TransferStore.loadUploadSession(context, key);
    if (session === null) {
      session = await CloudService.createUploadSession(account, context, key, remotePath, size);
    }
    TransferPerf.log('chunk_session',
      `path=${remotePath} size=${size} ms=${Date.now() - sessionStart}`);
    CloudService.throwIfCanceled(control);
    let uploadId: string = session.uploadId;
    const totalChunks: number = Math.ceil(size / chunkSize);
    const listStart: number = Date.now();
    let serverChunks: UploadedChunk[] | null =
      await CloudService.listUploadedChunks(account, uploadId);
    CloudService.throwIfCanceled(control);
    if (serverChunks === null) {
      TransferPerf.log('chunk_session_stale',
        `path=${remotePath} uploadId=${uploadId}`);
      await TransferStore.removeUploadSession(context, key);
      session = await CloudService.createUploadSession(account, context, key, remotePath, size);
      uploadId = session.uploadId;
      serverChunks = await CloudService.listUploadedChunks(account, uploadId);
      if (serverChunks === null) {
        throw new Error('Failed to create upload folder (HTTP 404)');
      }
      TransferPerf.log('chunk_session_recreated',
        `path=${remotePath} uploadId=${uploadId}`);
    }
    TransferPerf.log('chunk_list',
      `path=${remotePath} chunks=${totalChunks} ms=${Date.now() - listStart}`);
    const existing: Map<number, number> = new Map<number, number>();
    for (let index = 0; index < serverChunks.length; index++) {
      existing.set(serverChunks[index].index, serverChunks[index].size);
    }
    let uploadedBytes: number = 0;
    for (let index = 1; index <= totalChunks; index++) {
      const expected: number = CloudService.chunkLength(index, totalChunks, chunkSize, size);
      const have: number | undefined = existing.get(index);
      if (have !== undefined && have === expected) {
        uploadedBytes += expected;
      }
    }
    if (uploadedBytes > size) {
      uploadedBytes = size;
    }
    const initialProgress: number = size > 0 && uploadedBytes >= size ? size - 1 : uploadedBytes;
    onProgress(initialProgress, size);
    onStage(Strings.text($r('app.string.transfer_stage_verifying_upload').id));
    const hashStart: number = Date.now();
    let hashFailed: boolean = false;
    let hashErrorText: string = '';
    let pairMd5: string = '';
    let pairSha1: string = '';
    const checksumPromise: Promise<string> = CloudService.hashPairOfFile(localPath)
      .then((pair: FileHashPair): string => {
        pairMd5 = pair.md5;
        pairSha1 = pair.sha1;
        TransferPerf.log('chunk_hash',
          `path=${remotePath} size=${size} ms=${Date.now() - hashStart} ` +
          `mbps=${CloudService.mbps(size, Date.now() - hashStart)}`);
        return `MD5:${pair.md5}`;
      })
      .catch((error: Error): string => {
        hashFailed = true;
        hashErrorText = error.message;
        return '';
      });
    const state: UploadChunkState = {
      next: 1,
      doneBytes: uploadedBytes,
      totalBytes: size,
      failed: false,
      canceled: false,
      error: ''
    };
    const workers: Promise<void>[] = [];
    const concurrency: number = Math.min(CloudService.CHUNK_CONCURRENCY, Math.max(1, totalChunks));
    const transferStart: number = Date.now();
    for (let worker = 0; worker < concurrency; worker++) {
      workers.push(CloudService.uploadChunkWorker(account, uploadId, destUrl, localPath, size,
        chunkSize, totalChunks, existing, state, onProgress, control, worker + 1));
    }
    await Promise.all(workers);
    TransferPerf.log('chunk_transfer',
      `path=${remotePath} scheme=${CloudService.schemeOf(account.serverUrl)} size=${size} ` +
      `chunks=${totalChunks} chunkSize=${chunkSize} concurrency=${concurrency} ` +
      `ms=${Date.now() - transferStart} mbps=${CloudService.mbps(size, Date.now() - transferStart)}`);
    if (state.canceled || (control !== null && control.isCanceled())) {
      throw new UploadCanceledError();
    }
    if (state.failed) {
      throw new Error(state.error.length > 0 ? state.error : 'Failed to upload chunk');
    }
    const checksum: string = await checksumPromise;
    CloudService.throwIfCanceled(control);
    if (hashFailed) {
      throw new Error(hashErrorText.length > 0 ? hashErrorText : 'Failed to compute file checksum');
    }
    onStage(Strings.text($r('app.string.transfer_stage_merging').id));
    const assembleStart: number = Date.now();
    try {
      await CloudService.assembleChunks(account, uploadId, destUrl, size, checksum, mtimeSec);
    } catch (mergeError) {
      const status: number = CloudService.errorStatusOf(mergeError);
      // 瞬时类（网络/超时/锁冲突/限流/5xx）保留会话以复用分块；
      // 其余 4xx 视为会话/内容问题（如服务端在 MOVE 校验 checksum 失败），清理后从头重传，避免复用坏分块持续失败
      const transient: boolean = status === 0 || status === 408 || status === 409 ||
        status === 423 || status === 429 || status >= 500;
      if (!transient) {
        await TransferStore.removeUploadSession(context, key);
        await CloudService.abortChunkUpload(account, uploadId);
      }
      throw mergeError instanceof Error ? mergeError : new Error('Failed to merge chunks');
    }
    TransferPerf.log('chunk_assemble',
      `path=${remotePath} size=${size} ms=${Date.now() - assembleStart}`);
    CloudService.throwIfCanceled(control);
    onStage(Strings.text($r('app.string.transfer_stage_verifying').id));
    const verifyStart: number = Date.now();
    // 大文件上传后强制复查服务端校验和，避免服务端忽略 OC-Checksum 时只剩大小校验
    let level: BackupVerifyLevel = BackupVerifyLevel.None;
    try {
      level = await CloudService.verifyUploaded(account, remotePath, size, pairMd5, pairSha1,
        null, true, (): boolean => control !== null && control.isCanceled(), requireChecksum);
    } catch (error) {
      if (BackupVerifyError.isMismatch(error)) {
        // 内容不一致：清理会话与临时分块，重试从头开始
        await TransferStore.removeUploadSession(context, key);
        await CloudService.abortChunkUpload(account, uploadId);
      }
      // 瞬时不可用/取消：保留会话，重试可复用分块
      throw error instanceof Error ? error : new Error('Upload verification failed');
    }
    TransferPerf.log('chunk_verify',
      `path=${remotePath} size=${size} level=${level} ms=${Date.now() - verifyStart}`);
    await TransferStore.removeUploadSession(context, key);
    onProgress(size, size);
    TransferPerf.log('chunk_total',
      `path=${remotePath} size=${size} ms=${Date.now() - totalStart}`);
    return level;
  }

  /** 取消标志检查：已取消时抛出 UploadCanceledError */
  private static throwIfCanceled(control: UploadControl | null): void {
    if (control !== null && control.isCanceled()) {
      throw new UploadCanceledError();
    }
  }

  /** 从异常文案中解析 HTTP 状态码；无法解析返回 0 */
  private static errorStatusOf(error: Object): number {
    if (!(error instanceof Error)) {
      return 0;
    }
    const match: RegExpExecArray | null =
      new RegExp('HTTP\\s*(\\d{3})', 'i').exec(error.message);
    if (match === null) {
      return 0;
    }
    const value: number = Number.parseInt(match[1], 10);
    return Number.isNaN(value) ? 0 : value;
  }

  /** 分块期望长度（index 从 1 开始） */
  private static chunkLength(index: number, totalChunks: number, chunkSize: number,
    totalSize: number): number {
    if (index < totalChunks) {
      return chunkSize;
    }
    const offset: number = (index - 1) * chunkSize;
    return Math.max(0, totalSize - offset);
  }

  /** 并行分块上传 worker（各自打开文件，按绝对偏移读取） */
  private static async uploadChunkWorker(account: CloudAccount, uploadId: string, destUrl: string,
    localPath: string, totalSize: number, chunkSize: number, totalChunks: number,
    existing: Map<number, number>, state: UploadChunkState,
    onProgress: (uploadedBytes: number, totalBytes: number) => void,
    control: UploadControl | null = null, token: number = 1): Promise<void> {
    let file: fileIo.File | null = null;
    let session: rcp.Session | null = null;
    try {
      file = await fileIo.open(localPath, fileIo.OpenMode.READ_ONLY);
      session = HttpService.createSession();
      while (!state.failed && !state.canceled) {
        if (control !== null && control.isCanceled()) {
          state.canceled = true;
          break;
        }
        const index: number = state.next;
        state.next = state.next + 1;
        if (index > totalChunks) {
          break;
        }
        const expected: number = CloudService.chunkLength(index, totalChunks, chunkSize, totalSize);
        if (expected <= 0) {
          continue;
        }
        const have: number | undefined = existing.get(index);
        if (have !== undefined && have === expected) {
          continue;
        }
        const offset: number = (index - 1) * chunkSize;
        let buffer: ArrayBuffer;
        try {
          buffer = await CloudService.readExact(file.fd, offset, expected);
        } catch (readError) {
          state.failed = true;
          state.error = readError instanceof Error ? readError.message : 'Failed to read chunk';
          break;
        }
        try {
          if (state.failed || state.canceled || (control !== null && control.isCanceled())) {
            break;
          }
          await CloudService.putChunk(account, uploadId, index, buffer, destUrl, totalSize, session,
            control, token);
        } catch (putError) {
          if (putError instanceof UploadCanceledError ||
            (control !== null && control.isCanceled())) {
            state.canceled = true;
            break;
          }
          state.failed = true;
          state.error = putError instanceof Error ? putError.message : 'Failed to upload chunk';
          TransferPerf.log('chunk_error',
            `uploadId=${uploadId} index=${index} error=${state.error}`);
          break;
        }
        state.doneBytes += expected;
        if (state.doneBytes > state.totalBytes) {
          state.doneBytes = state.totalBytes;
        }
        const progressValue: number = state.totalBytes > 0 && state.doneBytes >= state.totalBytes
          ? state.totalBytes - 1 : state.doneBytes;
        onProgress(progressValue, state.totalBytes);
      }
    } catch (error) {
      if (control !== null && control.isCanceled()) {
        state.canceled = true;
      } else {
        state.failed = true;
        state.error = error instanceof Error ? error.message : 'Failed to upload chunk';
        TransferPerf.log('chunk_error', `uploadId=${uploadId} error=${state.error}`);
      }
    } finally {
      try {
        if (file !== null) {
          await fileIo.close(file);
        }
      } finally {
        if (session !== null) {
          HttpService.closeSession(session);
        }
      }
    }
  }

  /** 从文件绝对偏移读取指定长度，循环补读直到读满 */
  private static async readExact(fd: number, offset: number, length: number): Promise<ArrayBuffer> {
    const buffer: ArrayBuffer = new ArrayBuffer(length);
    const target: Uint8Array = new Uint8Array(buffer);
    let total: number = 0;
    while (total < length) {
      const remaining: number = length - total;
      const temp: ArrayBuffer = total === 0 ? buffer : new ArrayBuffer(remaining);
      const got: number = await fileIo.read(fd, temp, { offset: offset + total, length: remaining });
      if (got <= 0) {
        break;
      }
      if (total > 0) {
        target.set(new Uint8Array(temp, 0, got), total);
      }
      total += got;
    }
    if (total !== length) {
      throw new Error(`Failed to read chunk ${total}/${length}`);
    }
    return buffer;
  }

  /** 流式计算本地文件 MD5（十六进制） */
  static async md5OfFile(path: string): Promise<string> {
    return await CloudService.hashOfFile(path, 'MD5');
  }

  /** 流式计算本地文件哈希（十六进制） */
  static async hashOfFile(path: string, algorithm: string): Promise<string> {
    const size: number = CloudService.localSize(path);
    if (size < 2 * 1024 * 1024) {
      return CloudService.hashOfFileOnThread(path, algorithm);
    }
    try {
      const result: Object = await taskpool.execute(hashFileTask, path, algorithm);
      return result as string;
    } catch (error) {
      TransferPerf.log('chunk_hash_fallback',
        `path=${path} reason=${error instanceof Error ? error.message : 'taskpool fail'}`);
      return CloudService.hashOfFileOnThread(path, algorithm);
    }
  }

  /** 一次读取同时计算 MD5 与 SHA1 */
  static async hashPairOfFile(path: string): Promise<FileHashPair> {
    const size: number = CloudService.localSize(path);
    if (size >= 2 * 1024 * 1024) {
      try {
        const result: Object = await taskpool.execute(hashFilePairTask, path, 'MD5', 'SHA1');
        const text: string = result as string;
        const sep: number = text.indexOf('|');
        if (sep > 0) {
          const pair: FileHashPair = new FileHashPair();
          pair.md5 = text.substring(0, sep);
          pair.sha1 = text.substring(sep + 1);
          return pair;
        }
      } catch (error) {
        TransferPerf.log('chunk_hash_fallback',
          `path=${path} reason=${error instanceof Error ? error.message : 'taskpool fail'}`);
      }
    }
    return await CloudService.hashPairOnThread(path);
  }

  /** 线程内一次读取计算 MD5+SHA1（小文件或 TaskPool 回退） */
  private static async hashPairOnThread(path: string): Promise<FileHashPair> {
    const md5 = cryptoFramework.createMd('MD5');
    const sha1 = cryptoFramework.createMd('SHA1');
    const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const step: number = 1024 * 1024;
      let offset: number = 0;
      while (offset < size) {
        const length: number = Math.min(step, size - offset);
        const chunk: ArrayBuffer = await CloudService.readExact(file.fd, offset, length);
        await md5.update({ data: new Uint8Array(chunk) });
        await sha1.update({ data: new Uint8Array(chunk) });
        offset += length;
      }
    } finally {
      fileIo.closeSync(file);
    }
    const digest5 = await md5.digest();
    const digest1 = await sha1.digest();
    const pair: FileHashPair = new FileHashPair();
    pair.md5 = CloudService.hexOfDigest(digest5);
    pair.sha1 = CloudService.hexOfDigest(digest1);
    return pair;
  }

  /** 摘要转十六进制 */
  private static hexOfDigest(digest: cryptoFramework.DataBlob): string {
    let hex: string = '';
    for (let index = 0; index < digest.data.length; index++) {
      hex = hex + digest.data[index].toString(16).padStart(2, '0');
    }
    return hex;
  }

  /** 线程内流式计算文件哈希（TaskPool 不可用或小文件回退） */
  private static async hashOfFileOnThread(path: string, algorithm: string): Promise<string> {
    const md = cryptoFramework.createMd(algorithm);
    const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const step: number = 1024 * 1024;
      let offset: number = 0;
      while (offset < size) {
        const length: number = Math.min(step, size - offset);
        const chunk: ArrayBuffer = await CloudService.readExact(file.fd, offset, length);
        await md.update({ data: new Uint8Array(chunk) });
        offset += length;
      }
    } finally {
      fileIo.closeSync(file);
    }
    const digest = await md.digest();
    let hex: string = '';
    for (let index = 0; index < digest.data.length; index++) {
      hex = hex + digest.data[index].toString(16).padStart(2, '0');
    }
    return hex;
  }

  /** 查询远端文件校验和（优先 MD5，其次 SHA1）；不可用时返回空串 */
  static async remoteChecksum(account: CloudAccount, relativePath: string): Promise<string> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const body: string =
      '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      '<d:prop><oc:checksums/></d:prop></d:propfind>';
    try {
      const response = await HttpService.sendText(url, 'PROPFIND',
        HttpService.davHeaders(account, '0'), body);
      if (response.code !== 207 && response.code !== 200) {
        return '';
      }
      return CloudService.parseChecksum(response.text);
    } catch (error) {
      return '';
    }
  }

  /**
   * 校验一个 "算法:十六进制哈希" token 是否合法（前缀匹配且哈希体为十六进制）。
   * 避免空哈希或非十六进制串被当作可用校验和而误判内容一致。
   */
  private static isValidChecksumToken(token: string, algorithm: string): boolean {
    const prefix: string = `${algorithm}:`;
    if (!token.toUpperCase().startsWith(prefix)) {
      return false;
    }
    const hash: string = token.substring(prefix.length).trim();
    const expectedLength: number = algorithm === 'MD5' ? 32 : (algorithm === 'SHA1' ? 40 : 0);
    if (expectedLength === 0 || hash.length !== expectedLength) {
      return false;
    }
    return /^[0-9a-fA-F]+$/.test(hash);
  }

  /**
   * 从 WebDAV 响应中解析出单个可用校验和（优先 MD5，其次 SHA1）。
   * 兼容两种服务端格式：多个 <oc:checksum> 元素，以及单个元素内空格分隔的多算法串
   * （如 "SHA1:xxx MD5:yyy"），避免把整串当作一个值导致比对必然失败。
   */
  private static parseChecksum(text: string): string {
    const pattern = /<(?:\w+:)?checksum[^>]*>\s*([^<]+?)\s*<\/(?:\w+:)?checksum>/gi;
    let md5: string = '';
    let sha1: string = '';
    let match: RegExpExecArray | null = pattern.exec(text);
    while (match !== null) {
      const tokens: string[] = match[1].trim().split(/\s+/);
      for (let index = 0; index < tokens.length; index++) {
        const token: string = tokens[index].trim();
        if (token.length === 0) {
          continue;
        }
        if (md5.length === 0 && CloudService.isValidChecksumToken(token, 'MD5')) {
          md5 = token;
        } else if (sha1.length === 0 && CloudService.isValidChecksumToken(token, 'SHA1')) {
          sha1 = token;
        }
      }
      match = pattern.exec(text);
    }
    return md5.length > 0 ? md5 : sha1;
  }

  /** 校验本地文件与远端校验和是否一致；空/未知算法视为无法确认（按不一致处理） */
  static async verifyFileChecksum(path: string, checksum: string): Promise<boolean> {
    const colon: number = checksum.indexOf(':');
    if (colon <= 0) {
      return false;
    }
    const algorithm: string = checksum.substring(0, colon).trim().toUpperCase();
    const expected: string = checksum.substring(colon + 1).trim().toLowerCase();
    if (expected.length === 0) {
      return false;
    }
    if (algorithm !== 'MD5' && algorithm !== 'SHA1') {
      return false;
    }
    const actual: string = await CloudService.hashOfFile(path, algorithm);
    return actual.toLowerCase() === expected;
  }

  /** 远端文件大小（PROPFIND Depth0）；失败返回 -1 */
  static async remoteSize(account: CloudAccount, relativePath: string): Promise<number> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const body: string =
      '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      '<d:prop><d:getcontentlength/><oc:size/></d:prop></d:propfind>';
    try {
      const response = await HttpService.sendText(url, 'PROPFIND',
        HttpService.davHeaders(account, '0'), body);
      if (response.code !== 207 && response.code !== 200) {
        return -1;
      }
      return CloudService.parseContentLength(response.text);
    } catch (error) {
      return -1;
    }
  }

  /** 解析响应中的文件大小：优先 getcontentlength，缺失时回退 oc:size；无法解析返回 -1 */
  private static parseContentLength(text: string): number {
    let match: RegExpExecArray | null =
      new RegExp('getcontentlength[^>]*>\\s*(\\d+)\\s*<', 'i').exec(text);
    if (match === null) {
      match = new RegExp('<(?:\\w+:)?size[^>]*>\\s*(\\d+)\\s*<', 'i').exec(text);
    }
    if (match === null) {
      return -1;
    }
    const value: number = Number.parseInt(match[1], 10);
    return Number.isNaN(value) ? -1 : value;
  }

  /** 按相对路径删除远端文件（不存在视为成功） */
  static async deleteByPath(account: CloudAccount, relativePath: string): Promise<void> {
    const url: string = CloudService.fileUrl(account, relativePath);
    const response = await HttpService.sendText(url, 'DELETE',
      HttpService.davHeadersWithoutDepth(account));
    if (response.code !== 204 && response.code !== 200 && response.code !== 404) {
      throw new Error(`Failed to delete (HTTP ${response.code})`);
    }
  }

  /** 本地文件大小；URI stat 失败时回退 fd stat，仍失败返回 0 */
  private static localSize(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (uriError) {
      // 部分媒体 URI 仅支持打开后按 fd 取大小
    }
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      return fileIo.statSync(file.fd).size;
    } catch (error) {
      return 0;
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 本地文件修改时间（Unix 秒，供 X-OC-Mtime）；失败返回 0 */
  static localMtimeSeconds(path: string): number {
    const raw: number = CloudService.localMtime(path);
    if (raw <= 0) {
      return 0;
    }
    // 兼容部分实现返回毫秒时间戳的情况
    return raw > 100000000000 ? Math.floor(raw / 1000) : Math.floor(raw);
  }

  /** 本地文件修改时间；URI stat 失败时回退 fd stat，仍失败返回 0 */
  private static localMtime(path: string): number {
    try {
      return fileIo.statSync(path).mtime;
    } catch (uriError) {
      // 部分媒体/文档 URI 仅支持打开后按 fd 取时间，继续回退
    }
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      return fileIo.statSync(file.fd).mtime;
    } catch (error) {
      return 0;
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 计算字节内容 MD5（十六进制字符串） */
  static async md5Hex(bytes: ArrayBuffer): Promise<string> {
    if (bytes.byteLength === 0) {
      return 'd41d8cd98f00b204e9800998ecf8427e';
    }
    return await CloudService.hashBytesHex(bytes, 'MD5');
  }

  /** 计算字节内容哈希（十六进制字符串） */
  static async hashBytesHex(bytes: ArrayBuffer, algorithm: string): Promise<string> {
    // eslint-disable-next-line @security/no-unsafe-hash -- Nextcloud 上传要求文件校验和
    const md = cryptoFramework.createMd(algorithm);
    const blob: cryptoFramework.DataBlob = { data: new Uint8Array(bytes) };
    await md.update(blob);
    const digest = await md.digest();
    let hex: string = '';
    for (let i = 0; i < digest.data.length; i++) {
      hex = hex + digest.data[i].toString(16).padStart(2, '0');
    }
    return hex;
  }

  /** 探测远端大小：区分“支持但未返回”“暂不可用” */
  private static async probeRemoteSize(account: CloudAccount,
    relativePath: string): Promise<BackupSizeProbe> {
    const probe: BackupSizeProbe = new BackupSizeProbe();
    const url: string = CloudService.fileUrl(account, relativePath);
    const body: string =
      '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      '<d:prop><d:getcontentlength/><oc:size/></d:prop></d:propfind>';
    try {
      const response = await HttpService.sendText(url, 'PROPFIND',
        HttpService.davHeaders(account, '0'), body);
      if (response.code !== 207 && response.code !== 200) {
        probe.state = BackupProbeState.ERROR;
        return probe;
      }
      const value: number = CloudService.parseContentLength(response.text);
      if (value < 0) {
        probe.state = BackupProbeState.UNSUPPORTED;
        return probe;
      }
      probe.state = BackupProbeState.FOUND;
      probe.size = value;
    } catch (error) {
      probe.state = BackupProbeState.ERROR;
    }
    return probe;
  }

  /** 探测远端校验和：区分“服务端不支持”“暂不可用” */
  static async probeRemoteChecksum(account: CloudAccount,
    relativePath: string): Promise<BackupChecksumProbe> {
    const probe: BackupChecksumProbe = new BackupChecksumProbe();
    const url: string = CloudService.fileUrl(account, relativePath);
    const body: string =
      '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      '<d:prop><oc:checksums/></d:prop></d:propfind>';
    try {
      const response = await HttpService.sendText(url, 'PROPFIND',
        HttpService.davHeaders(account, '0'), body);
      if (response.code !== 207 && response.code !== 200) {
        probe.state = BackupProbeState.ERROR;
        return probe;
      }
      const parsed: string = CloudService.parseChecksum(response.text);
      if (parsed.length > 0) {
        probe.state = BackupProbeState.FOUND;
        probe.checksum = parsed;
      } else {
        probe.state = BackupProbeState.UNSUPPORTED;
      }
    } catch (error) {
      probe.state = BackupProbeState.ERROR;
    }
    return probe;
  }

  /** 受控重试的校验和探测：瞬时 ERROR 时最多再试 2 次，避免一次抖动导致误判“无法确认” */
  static async probeChecksumReliable(account: CloudAccount,
    relativePath: string): Promise<BackupChecksumProbe> {
    let probe: BackupChecksumProbe =
      await CloudService.probeRemoteChecksum(account, relativePath);
    let retries: number = 0;
    while (probe.state === BackupProbeState.ERROR && retries < 2) {
      await CloudService.sleep(retries === 0 ? 300 : 800);
      probe = await CloudService.probeRemoteChecksum(account, relativePath);
      retries = retries + 1;
    }
    return probe;
  }

  /**
   * 上传后校验：远端大小（最多 2 次探测）+ 可选服务端校验和复查。
   * expectedSha1Hex 由上传前一次读取计算（无则不回读大文件）；
   * 返回实际达到的校验等级；服务端已知不支持时降级，不永久失败。
   */
  static async verifyUploaded(account: CloudAccount, remotePath: string,
    expectedSize: number, expectedMd5Hex: string, expectedSha1Hex: string,
    localBytes: ArrayBuffer | null, forceChecksum: boolean,
    isCancelled: () => boolean, requireChecksum: boolean = false): Promise<BackupVerifyLevel> {
    const serverUrl: string = account.serverUrl;
    CloudService.ensureNotCancelled(isCancelled);
    let sizeProbe: BackupSizeProbe = new BackupSizeProbe();
    for (let attempt = 0; attempt < 2; attempt++) {
      sizeProbe = await CloudService.probeRemoteSize(account, remotePath);
      CloudService.ensureNotCancelled(isCancelled);
      if (sizeProbe.state !== BackupProbeState.ERROR) {
        break;
      }
      if (attempt === 0) {
        await CloudService.sleep(300);
        CloudService.ensureNotCancelled(isCancelled);
      }
    }
    if (sizeProbe.state === BackupProbeState.FOUND) {
      BackupVerificationCapability.noteSize(serverUrl, true);
      if (sizeProbe.size !== expectedSize) {
        throw new BackupVerifyError(BackupVerifyIssue.SizeMismatch,
          `Size mismatch after upload (${sizeProbe.size}/${expectedSize})`);
      }
      if (!forceChecksum) {
        return BackupVerifyLevel.Size;
      }
    } else if (sizeProbe.state === BackupProbeState.UNSUPPORTED) {
      BackupVerificationCapability.noteSize(serverUrl, false);
    }

    // 服务端已知不支持 checksum（目录级短时）：大小可用则降级为 Size；大小也不支持则为 None
    // 常规上传（requireChecksum=false）尊重该负缓存，避免逐文件无效探测；
    // “必须校验”场景（requireChecksum=true，如需要 checksum 的重新校验）才绕过负缓存实际探测该文件
    const checksumCapability: number =
      BackupVerificationCapability.checksumState(serverUrl, remotePath);
    if (checksumCapability === VerifyCapabilityState.NO && !requireChecksum) {
      if (sizeProbe.state === BackupProbeState.FOUND) {
        return BackupVerifyLevel.Size;
      }
      if (sizeProbe.state === BackupProbeState.UNSUPPORTED) {
        hilog.warn(0x0000, 'CloudService', 'verify downgraded: server lacks size and checksum');
        return BackupVerifyLevel.None;
      }
      throw new BackupVerifyError(BackupVerifyIssue.SizeUnavailable,
        'Upload verification failed: remote size unavailable');
    }

    // checksum 探测同样重试，避免一次抖动就静默降级
    let checksumProbe: BackupChecksumProbe = new BackupChecksumProbe();
    for (let attempt = 0; attempt < 3; attempt++) {
      checksumProbe = await CloudService.probeRemoteChecksum(account, remotePath);
      CloudService.ensureNotCancelled(isCancelled);
      if (checksumProbe.state !== BackupProbeState.ERROR) {
        break;
      }
      if (attempt < 2) {
        await CloudService.sleep(attempt === 0 ? 300 : 800);
        CloudService.ensureNotCancelled(isCancelled);
      }
    }
    if (checksumProbe.state === BackupProbeState.UNSUPPORTED) {
      BackupVerificationCapability.noteChecksumMiss(serverUrl, remotePath);
      if (sizeProbe.state === BackupProbeState.FOUND) {
        return BackupVerifyLevel.Size;
      }
      if (sizeProbe.state === BackupProbeState.UNSUPPORTED) {
        return BackupVerifyLevel.None;
      }
      throw new BackupVerifyError(BackupVerifyIssue.SizeUnavailable,
        'Upload verification failed: remote size and checksum unavailable');
    }
    if (checksumProbe.state === BackupProbeState.ERROR) {
      if (sizeProbe.state === BackupProbeState.FOUND) {
        if (requireChecksum) {
          // 必须校验但探测瞬时失败：抛可重试的“不可用”，保留强校验要求，下轮重试；
          // 不能退回 Size，否则会被上游误当作“持久不支持校验和”而永久降级。
          throw new BackupVerifyError(BackupVerifyIssue.SizeUnavailable,
            'Upload verification failed: checksum probe unavailable');
        }
        // 常规上传：大小已确认，退回大小校验（不计入强校验失败）
        return BackupVerifyLevel.Size;
      }
      throw new BackupVerifyError(BackupVerifyIssue.SizeUnavailable,
        'Upload verification failed: remote size and checksum unavailable');
    }

    // checksum 可用：比较内容
    BackupVerificationCapability.noteChecksumFound(serverUrl, checksumProbe.checksum, remotePath);
    const checksum: string = checksumProbe.checksum;
    const colon: number = checksum.indexOf(':');
    const algorithm: string = colon > 0 ? checksum.substring(0, colon).trim().toUpperCase() : '';
    const expectedRemote: string =
      colon > 0 ? checksum.substring(colon + 1).trim().toLowerCase() : '';
    if (expectedRemote.length === 0) {
      if (sizeProbe.state === BackupProbeState.FOUND) {
        return BackupVerifyLevel.Size;
      }
      throw new BackupVerifyError(BackupVerifyIssue.SizeUnavailable,
        'Upload verification failed: empty checksum');
    }
    let actual: string = '';
    if (algorithm === 'MD5') {
      actual = expectedMd5Hex.toLowerCase();
    } else if (algorithm === 'SHA1') {
      if (expectedSha1Hex.length > 0) {
        actual = expectedSha1Hex.toLowerCase();
      } else if (localBytes !== null) {
        CloudService.ensureNotCancelled(isCancelled);
        actual = await CloudService.hashBytesHex(localBytes, 'SHA1');
        CloudService.ensureNotCancelled(isCancelled);
      } else if (sizeProbe.state === BackupProbeState.FOUND) {
        // 不为大文件在上传后回读：大小已确认则降级
        return BackupVerifyLevel.Size;
      } else {
        throw new BackupVerifyError(BackupVerifyIssue.ChecksumUnsupported,
          'Upload verification failed: checksum algorithm unavailable');
      }
    } else {
      if (sizeProbe.state === BackupProbeState.FOUND) {
        return BackupVerifyLevel.Size;
      }
      throw new BackupVerifyError(BackupVerifyIssue.ChecksumUnsupported,
        'Upload verification failed: unsupported checksum algorithm');
    }
    if (actual.length === 0) {
      if (sizeProbe.state === BackupProbeState.FOUND) {
        return BackupVerifyLevel.Size;
      }
      throw new BackupVerifyError(BackupVerifyIssue.SizeUnavailable,
        'Upload verification failed: local checksum unavailable');
    }
    if (actual.toLowerCase() !== expectedRemote) {
      throw new BackupVerifyError(BackupVerifyIssue.ChecksumMismatch,
        `Uploaded checksum mismatch (${algorithm})`);
    }
    return BackupVerifyLevel.Checksum;
  }

  /** 取消检查：校验阶段尽快响应“停止备份” */
  private static ensureNotCancelled(isCancelled: () => boolean): void {
    if (isCancelled()) {
      throw new UploadCanceledError();
    }
  }


  /** 延时（用于上传后探测重试） */
  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => {
        resolve();
      }, ms);
    });
  }
}



