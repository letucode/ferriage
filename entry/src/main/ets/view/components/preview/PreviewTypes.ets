/**
 * 统一预览数据模型。
 * 所有预览入口（文件、媒体、相册、动态）都适配为 PreviewItem，
 * 共享同一个 PreviewViewer 渲染。
 */

import { CloudFile, createEmptyCloudFile } from '../../../model/Models';
import { PhotoAlbum } from '../../../model/PhotoAlbum';
import { FileKind, fileKindOf } from '../../../common/Theme';

/** 单个预览项 */
export interface PreviewItem {
  /** LazyForEach 稳定 key */
  id: string;
  /** 统一文件模型 */
  file: CloudFile;
  /** 文件类型 */
  kind: FileKind;
  /** 本地沙箱路径；空串表示使用服务端预览图 */
  localPath: string;
  /** 视频流地址或本地 URI；空串表示取 localPath */
  videoUrl: string;
  /** 在线文档地址（仅文件页使用） */
  serverUrl: string;
  /** 相册上下文（相册照片下载等操作使用） */
  album?: PhotoAlbum;
  /** 加载服务端网页查看器（如 PDF）时携带的 Authorization 头；空串表示不需认证头 */
  authHeader?: string;
  /** 主查看器加载失败时回退的备用 URL（如通用 Viewer） */
  fallbackUrl?: string;
  /** WebDAV 回环代理 token（关闭时释放） */
  proxyToken?: string;
  /** 是否跳过权限补查（相册照片路径相对相册目录，不能按账号根路径查询） */
  skipPermissionLookup: boolean;
}

/** 底部操作项 */
export interface PreviewActionSpec {
  key: string;
  label: string;
  icon: Resource;
  danger: boolean;
}

/** 详情面板信息行 */
export interface PreviewInfoRow {
  label: string;
  value: string;
}

/** 由 CloudFile 创建预览项 */
export function makePreviewItem(file: CloudFile, kind: FileKind, localPath: string,
  videoUrl: string, serverUrl: string, skipPermissionLookup: boolean = false): PreviewItem {
  let id: string = file.fileId.length > 0 ? file.fileId : file.path;
  if (id.length === 0) {
    id = `${file.name}|${kind}`;
  }
  return {
    id: id,
    file: file,
    kind: kind,
    localPath: localPath,
    videoUrl: videoUrl,
    serverUrl: serverUrl,
    skipPermissionLookup: skipPermissionLookup
  };
}

/** 由 CloudFile 自动推断类型并创建预览项 */
export function makePreviewItemOf(file: CloudFile, localPath: string = '',
  videoUrl: string = '', serverUrl: string = '',
  skipPermissionLookup: boolean = false): PreviewItem {
  return makePreviewItem(file, fileKindOf(file.name, file.isDir, file.mimeType),
    localPath, videoUrl, serverUrl, skipPermissionLookup);
}

/** 空预览项，供组件默认值使用 */
export function createEmptyPreviewItem(): PreviewItem {
  return makePreviewItem(createEmptyCloudFile(), FileKind.Generic, '', '', '');
}

/** 预览分页数据源 */
export class PreviewItemSource implements IDataSource {
  private items: PreviewItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): PreviewItem {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const position: number = this.listeners.indexOf(listener);
    if (position >= 0) {
      this.listeners.splice(position, 1);
    }
  }

  setItems(items: PreviewItem[]): void {
    this.items = items;
    for (let index = 0; index < this.listeners.length; index++) {
      this.listeners[index].onDataReloaded();
    }
  }

  /** 增量追加到末尾并通知新增索引（分页加载用） */
  appendItems(more: PreviewItem[]): void {
    if (more.length === 0) {
      return;
    }
    const start: number = this.items.length;
    for (let index = 0; index < more.length; index++) {
      this.items.push(more[index]);
    }
    for (let listener = 0; listener < this.listeners.length; listener++) {
      const target: DataChangeListener = this.listeners[listener];
      for (let index = 0; index < more.length; index++) {
        target.onDataAdd(start + index);
      }
    }
  }
}
