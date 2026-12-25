/**
 * 动态服务。
 * 使用 Nextcloud Activity OCS API v2：支持 since 分页、filter=all|self、
 * X-Activity-* 响应头与 304 未修改；预览项按 fileId/缩略图信息解析。
 */

import { CloudAccount } from '../model/Models';
import {
  ActivityEntry,
  ActivityPreview,
  createEmptyActivity,
  createEmptyActivityPreview
} from '../model/Models';
import { HttpService, HttpTextHeaderResult } from './HttpService';

/** 原始预览项 */
interface ActivityPreviewRaw {
  fileId?: number | string;
  view?: string;
  mimeType?: string;
  source?: string;
  isMimeTypeIcon?: boolean;
}

/** 原始动态项 */
interface ActivityRaw {
  activity_id?: number;
  id?: number;
  app?: string;
  type?: string;
  user?: string;
  subject?: string;
  message?: string;
  icon?: string;
  link?: string;
  object_type?: string;
  object_id?: number | string;
  object_name?: string;
  timestamp?: number;
  datetime?: string;
  previews?: ActivityPreviewRaw[];
  subject_rich?: Object;
  message_rich?: Object;
}

/** 原始响应 */
interface ActivityRawEnvelope {
  ocs?: ActivityRawOcs;
}

interface ActivityRawOcs {
  data?: ActivityRaw[];
}

/** 动态分页结果 */
export interface ActivityPage {
  items: ActivityEntry[];
  firstKnown: number;
  lastGiven: number;
  notModified: boolean;
}

/** 动态服务 */
export class ActivityService {
  private static readonly PAGE_SIZE: number = 200;

  /** 拉取动态；since 为 0 表示最新一页；filter 走 OCS 路径段（all/self/by…）；byUser 指定他人 */
  static async fetch(account: CloudAccount, since: number, filter: string,
    byUser: string = '', limit: number = ActivityService.PAGE_SIZE): Promise<ActivityPage> {
    const safeLimit: number = Math.max(1, Math.min(ActivityService.PAGE_SIZE, limit));
    // 注意：OCS 路由为 /activity/{filter}，filter 必须作为路径段，query 中的 filter 会被忽略
    let segment: string = 'all';
    if (filter === 'self') {
      segment = 'self';
    } else if (filter === 'by') {
      segment = 'by';
    }
    let url: string = `${account.serverUrl}/ocs/v2.php/apps/activity/api/v2/activity/${segment}` +
      `?format=json&limit=${safeLimit}&previews=true`;
    if (filter === 'by' && byUser.length > 0) {
      url = url + `&by=${encodeURIComponent(byUser)}`;
    }
    if (since > 0) {
      url = url + `&since=${since}`;
    }
    const response: HttpTextHeaderResult = await HttpService.sendTextWithHeaders(
      url, 'GET', HttpService.ocsHeaders(account));
    const firstKnown: number = ActivityService.headerNumber(response.headers, 'x-activity-first-known');
    const lastGiven: number = ActivityService.headerNumber(response.headers, 'x-activity-last-given');
    if (response.code === 304) {
      return { items: [], firstKnown: firstKnown, lastGiven: lastGiven, notModified: true };
    }
    if (response.code === 404) {
      throw new Error('Activity app is not enabled on the server');
    }
    if (response.code !== 200) {
      throw new Error(`Failed to load activity (HTTP ${response.code})`);
    }
    let parsed: ActivityRawEnvelope = {};
    try {
      parsed = JSON.parse(response.text) as ActivityRawEnvelope;
    } catch (error) {
      throw new Error('Failed to parse activity data');
    }
    const data: ActivityRaw[] | undefined = parsed.ocs !== undefined ? parsed.ocs.data : undefined;
    const items: ActivityEntry[] = [];
    if (data !== undefined) {
      for (let index = 0; index < data.length; index++) {
        const entry: ActivityEntry = ActivityService.parseItem(data[index], index);
        if (entry.id.length > 0) {
          items.push(entry);
        }
      }
    }
    return { items: items, firstKnown: firstKnown, lastGiven: lastGiven, notModified: false };
  }
  /** 解析单条动态 */
  private static parseItem(raw: ActivityRaw, index: number): ActivityEntry {
    const entry: ActivityEntry = createEmptyActivity();
    entry.id = raw.activity_id !== undefined
      ? `${raw.activity_id}`
      : (raw.id !== undefined ? `${raw.id}` : `${index}`);
    entry.subject = raw.subject ?? '';
    entry.message = raw.message ?? '';
    entry.user = raw.user ?? '';
    entry.objectName = raw.object_name ?? '';
    entry.type = raw.type ?? '';
    entry.link = raw.link ?? '';
    entry.app = raw.app ?? '';
    entry.icon = raw.icon ?? '';
    entry.objectType = raw.object_type ?? '';
    entry.objectId = raw.object_id !== undefined ? `${raw.object_id}` : '';
    const stamp: number = raw.timestamp !== undefined && raw.timestamp > 0
      ? raw.timestamp * 1000
      : (raw.datetime !== undefined ? Date.parse(raw.datetime) : 0);
    entry.timeMs = Number.isFinite(stamp) ? stamp : 0;
    entry.previews = ActivityService.parsePreviews(raw.previews);
    entry.subjectRich = raw.subject_rich !== undefined ? JSON.stringify(raw.subject_rich) : '';
    entry.messageRich = raw.message_rich !== undefined ? JSON.stringify(raw.message_rich) : '';
    entry.rawJson = JSON.stringify(raw);
    return entry;
  }

  /** 解析预览列表 */
  private static parsePreviews(raw: ActivityPreviewRaw[] | undefined): ActivityPreview[] {
    const result: ActivityPreview[] = [];
    if (raw === undefined || raw.length === 0) {
      return result;
    }
    for (let index = 0; index < raw.length && result.length < 8; index++) {
      const preview: ActivityPreview = createEmptyActivityPreview();
      const item: ActivityPreviewRaw = raw[index];
      preview.fileId = item.fileId !== undefined ? `${item.fileId}` : '';
      preview.view = item.view ?? '';
      preview.mimeType = item.mimeType ?? '';
      preview.source = item.source ?? '';
      preview.isMimeTypeIcon = item.isMimeTypeIcon === true;
      if (preview.fileId.length > 0) {
        result.push(preview);
      }
    }
    return result;
  }

  /** 读取响应头数字 */
  private static headerNumber(headers: Record<string, string>, key: string): number {
    const value: string | undefined = headers[key];
    if (value === undefined || value.length === 0) {
      return 0;
    }
    const parsed: number = Number(value);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
  }
}
