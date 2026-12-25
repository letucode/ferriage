/**
 * WebDAV（207 Multi-Status）XML 解析工具。
 * 通过正则提取 <d:response> 块并解析出文件/目录条目，
 * 同时支持回收站条目的解析，避免引入第三方 XML 库。
 */

import { CloudFile, createEmptyCloudFile } from '../model/Models';

/** 安全解码 URL，解码失败时原样返回 */
function safeDecode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch (error) {
    return value;
  }
}

/** 反转义常见 XML 实体 */
export function unescapeXml(value: string): string {
  let text: string = value;
  text = text.replace(/&lt;/g, '<');
  text = text.replace(/&gt;/g, '>');
  text = text.replace(/&quot;/g, '"');
  text = text.replace(/&apos;/g, '\'');
  text = text.replace(/&#39;/g, '\'');
  text = text.replace(/&amp;/g, '&');
  return text;
}

/** 去掉 XML 标签的命名空间前缀（如 d:href -> href），便于统一匹配 */
export function normalizeXml(xml: string): string {
  return xml.replace(/<\/?[A-Za-z0-9_-]+:/g, (match: string): string => {
    return match.startsWith('</') ? '</' : '<';
  });
}

/** 读取指定标签内的文本内容并反转义 */
function tagValue(block: string, tag: string): string {
  const pattern = new RegExp(`<${tag}[^>]*>([\\s\\S]*?)</${tag}>`);
  const result = block.match(pattern);
  if (result === null || result.length < 2) {
    return '';
  }
  return unescapeXml(result[1]).trim();
}

/** 判断标签是否为自闭合形式（如 <collection/>） */
function hasSelfClosingTag(block: string, tag: string): boolean {
  const pattern = new RegExp(`<${tag}(?:\\s[^>]*)?/>`);
  return pattern.test(block);
}

/** 判断块中是否出现指定标签 */
function hasTag(block: string, tag: string): boolean {
  return block.indexOf(`<${tag}`) >= 0;
}

/** 解析 HTTP 时间字符串为毫秒时间戳，失败返回 0 */
function parseTimestamp(value: string): number {
  if (value.length === 0) {
    return 0;
  }
  const parsed: number = Date.parse(value);
  if (Number.isFinite(parsed)) {
    return parsed;
  }
  return 0;
}

/** 解析 nc:creation_time：支持 Unix 秒/毫秒与日期字符串 */
function parseCreationTimestamp(value: string): number {
  if (value.length === 0) {
    return 0;
  }
  const numeric: number = Number(value);
  if (Number.isFinite(numeric) && numeric > 0) {
    return numeric > 100000000000 ? numeric : numeric * 1000;
  }
  let normalized: string = value;
  if (normalized.indexOf('T') < 0 && normalized.indexOf(' ') > 0) {
    normalized = normalized.replace(' ', 'T');
  }
  const parsed: number = Date.parse(normalized);
  return Number.isFinite(parsed) ? parsed : 0;
}

/** 读取显示名，缺失时从 href 路径末尾推断 */
function readName(block: string, hrefPath: string): string {
  let name: string = tagValue(block, 'displayname');
  if (name.length > 0) {
    return name;
  }
  let trimmed: string = hrefPath;
  while (trimmed.endsWith('/')) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  const index: number = trimmed.lastIndexOf('/');
  name = index >= 0 ? trimmed.substring(index + 1) : trimmed;
  return safeDecode(name);
}

/**
 * 去掉 WebDAV 服务入口之前的前缀（如子目录部署的 /nextcloud）。
 * 服务器返回的 href 形如 /nextcloud/remote.php/dav/files/user/a.txt，
 * 而 basePath 只包含 /remote.php/...，需要先对齐到同一前缀再裁剪。
 */
function stripDavPrefix(value: string): string {
  if (value.startsWith('/remote.php/')) {
    return value;
  }
  const marker: number = value.indexOf('/remote.php/');
  return marker >= 0 ? value.substring(marker) : value;
}

/** 将绝对 href 转换为相对于当前 WebDAV 根路径的路径 */
function relativePath(hrefPath: string, basePath: string): string {
  let decoded: string = safeDecode(hrefPath);
  const base: string = stripDavPrefix(basePath);
  decoded = stripDavPrefix(decoded);
  if (base.length > 0 && decoded.indexOf(base) === 0) {
    decoded = decoded.substring(base.length);
  }
  while (decoded.startsWith('/')) {
    decoded = decoded.substring(1);
  }
  while (decoded.endsWith('/')) {
    decoded = decoded.substring(0, decoded.length - 1);
  }
  return decoded;
}

/** 目录列表解析结果：条目 + 当前目录自身权限 */
export interface DavListing {
  files: CloudFile[];
  /** 当前目录自身的 oc:permissions，空串表示未知 */
  permissions: string;
}

/** WebDAV XML 解析器 */
export class DavParser {
  /** 解析目录列表（PROPFIND 响应）为文件数组，过滤掉自身条目 */
  static parseFiles(xml: string, basePath: string, currentRelativePath: string): CloudFile[] {
    return DavParser.parseListing(xml, basePath, currentRelativePath).files;
  }

  /** 解析目录列表，同时返回当前目录自身的权限 */
  static parseListing(xml: string, basePath: string, currentRelativePath: string): DavListing {
    const normalized: string = normalizeXml(xml);
    const responses: RegExpMatchArray | null = normalized.match(/<response[\s\S]*?<\/response>/g);
    if (responses === null) {
      return { files: [], permissions: '' };
    }
    const files: CloudFile[] = [];
    // 先找到当前目录自身条目，读取其 permissions 作为挂载边界基准
    let basePermissions: string = '';
    let baseKnown: boolean = false;
    for (let index = 0; index < responses.length; index++) {
      const block: string = responses[index];
      const href: string = tagValue(block, 'href');
      if (href.length === 0) {
        continue;
      }
      const rel: string = relativePath(href, basePath);
      if (rel === currentRelativePath || (rel.length === 0 && currentRelativePath.length === 0)) {
        basePermissions = tagValue(block, 'permissions');
        baseKnown = true;
        break;
      }
    }
    for (let index = 0; index < responses.length; index++) {
      const block: string = responses[index];
      const href: string = tagValue(block, 'href');
      if (href.length === 0) {
        continue;
      }
      const rel: string = relativePath(href, basePath);
      // collection 标签表示目录
      const isDir: boolean = hasSelfClosingTag(block, 'collection') || hasTag(block, 'collection');
      if (rel.length === 0 && isDir) {
        continue;
      }
      if (rel.length === 0 && currentRelativePath.length === 0) {
        continue;
      }
      if (rel === currentRelativePath) {
        continue;
      }
      const file: CloudFile = createEmptyCloudFile();
      file.name = readName(block, rel);
      file.displayName = tagValue(block, 'file-name');
      file.originalPath = tagValue(block, 'photos-collection-file-original-filename');
      file.path = rel;
      file.hrefPath = safeDecode(href);
      file.isDir = isDir;
      // 优先使用 getcontentlength，部分服务器返回 oc:size
      const lengthValue: string = tagValue(block, 'getcontentlength');
      const sizeValue: string = tagValue(block, 'size');
      file.size = lengthValue.length > 0 ? Number(lengthValue) : (sizeValue.length > 0 ? Number(sizeValue) : 0);
      if (!Number.isFinite(file.size)) {
        file.size = 0;
      }
      const photoSize: string = tagValue(block, 'metadata-photos-size');
      const dimensions: RegExpMatchArray | null =
        photoSize.match(/<width>(\d+)<\/width>[\s\S]*?<height>(\d+)<\/height>/);
      if (dimensions !== null && dimensions.length >= 3) {
        file.pixelWidth = Number(dimensions[1]);
        file.pixelHeight = Number(dimensions[2]);
      }
      file.mimeType = tagValue(block, 'getcontenttype');
      file.modified = tagValue(block, 'getlastmodified');
      file.modifiedAt = parseTimestamp(file.modified);
      const originalDate: number =
        parseCreationTimestamp(tagValue(block, 'metadata-photos-original_date_time'));
      const creationTime: number = parseCreationTimestamp(tagValue(block, 'creation_time'));
      const davCreation: number = parseCreationTimestamp(tagValue(block, 'creationdate'));
      file.createdAt = originalDate > 0 ? originalDate
        : (creationTime > 0 ? creationTime : davCreation);
      file.etag = tagValue(block, 'getetag');
      file.fileId = tagValue(block, 'fileid');
      file.favorite = tagValue(block, 'favorite') === '1';
      const permissions: string = tagValue(block, 'permissions');
      file.permissions = permissions;
      const preview: string = tagValue(block, 'has-preview');
      file.hasPreview = preview === 'true' || preview === '1';
      // share-types 内含 share-type 子元素表示该目录/文件已被共享
      file.shared = /<share-type[>\s\/]/.test(block);
      // mount-type 非空表示来自外部挂载（如他人共享的文件夹）
      file.mountType = tagValue(block, 'mount-type');
      file.ownerId = tagValue(block, 'owner-id');
      file.ownerDisplayName = tagValue(block, 'owner-display-name');
      // E2EE 加密标记（目录与文件，兼容不同 Nextcloud 版本）
      file.isEncrypted =
        tagValue(block, 'is-encrypted') === '1' || tagValue(block, 'e2e-encrypted') === '1';
      // S/M 权限位从父目录继承；与当前目录不同表示挂载边界
      file.isShareMount = isDir && baseKnown &&
        permissions.indexOf('S') >= 0 && basePermissions.indexOf('S') < 0;
      file.isMounted = isDir && baseKnown &&
        permissions.indexOf('M') >= 0 && basePermissions.indexOf('M') < 0;
      const shareMatches: RegExpMatchArray | null = block.match(/<share-type>([^<]*)<\/share-type>/g);
      if (shareMatches !== null) {
        const types: string[] = [];
        for (let index = 0; index < shareMatches.length; index++) {
          const valueMatch = shareMatches[index].match(/<share-type>([^<]*)<\/share-type>/);
          if (valueMatch !== null && valueMatch.length > 1) {
            types.push(valueMatch[1].trim());
          }
        }
        file.shareTypes = types.join(',');
      }
      files.push(file);
    }
    return { files: files, permissions: basePermissions };
  }

  /** 返回解码后的绝对 href */
  static absoluteHrefPath(hrefPath: string): string {
    return safeDecode(hrefPath);
  }

  /** 解析回收站列表，原位置写入 permissions 字段，删除时间写入 modifiedAt */
  static parseTrash(xml: string, basePath: string): CloudFile[] {
    const normalized: string = normalizeXml(xml);
    const responses: RegExpMatchArray | null = normalized.match(/<response[\s\S]*?<\/response>/g);
    if (responses === null) {
      return [];
    }
    const files: CloudFile[] = [];
    for (let index = 0; index < responses.length; index++) {
      const block: string = responses[index];
      const href: string = tagValue(block, 'href');
      if (href.length === 0) {
        continue;
      }
      const decodedHref: string = safeDecode(href);
      const name: string = tagValue(block, 'trashbin-filename');
      if (name.length === 0 && decodedHref.endsWith('/')) {
        continue;
      }
      const file: CloudFile = createEmptyCloudFile();
      file.name = name.length > 0 ? name : readName(block, decodedHref);
      file.hrefPath = decodedHref.startsWith('/') ? decodedHref : `/${decodedHref}`;
      file.path = file.hrefPath;
      file.isDir = decodedHref.endsWith('/');
      const location: string = tagValue(block, 'trashbin-original-location');
      file.mimeType = '';
      // 复用 permissions 字段携带“原位置”信息
      file.permissions = location;
      const deletedAt: string = tagValue(block, 'trashbin-deletion-time');
      const stamp: number = Number(deletedAt);
      file.modifiedAt = Number.isFinite(stamp) && stamp > 0 ? stamp * 1000 : 0;
      files.push(file);
    }
    return files;
  }
}




