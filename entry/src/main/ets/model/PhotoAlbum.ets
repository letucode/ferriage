/**
 * Nextcloud Photos 服务端相册模型。
 * 相册名来自 DAV href，lastPhotoId 可直接用于封面预览。
 */

/** 相册日期区间原始 JSON */
export interface AlbumDateRangeRaw {
  start?: number | null;
  end?: number | null;
}

/** 相册协作者 */
export interface AlbumCollaborator {
  shareId: string;
  principalId: string;
  displayName: string;
  /** user / group */
  type: string;
  permissions: number;
  canEdit: boolean;
  isOwner: boolean;
}

/** 服务端相册 */
export interface PhotoAlbum {
  account: string;
  href: string;
  name: string;
  lastPhotoId: string;
  itemCount: number;
  location: string;
  dateRange: string;
  startDate: number;
  endDate: number;
  collaborators: string;
  /** 结构化协作者（collaborators 原文保留用于诊断） */
  collaboratorList: AlbumCollaborator[];
  /** 服务端相册 ID（共享 API 使用；可能为空） */
  albumId: string;
  /** 相册所有者 */
  ownerId: string;
  ownerDisplayName: string;
  /** 是否共享/协作相册 */
  isShared: boolean;
  /** 是否来自 sharedalbums（他人把我加入协作者的相册） */
  sharedHome: boolean;
  /** 当前账号是否为相册所有者 */
  isOwnedByMe: boolean;
  /** 当前账号是否可管理共享 */
  canManageShares: boolean;
  /** DAV 权限字母（空串表示未知） */
  permissions: string;
  /** 相册修改时间（毫秒） */
  modifiedAt: number;
  /** 相册创建时间（毫秒，0 表示服务器未提供） */
  createdAt: number;
}

/** 创建空相册 */
export function createEmptyPhotoAlbum(): PhotoAlbum {
  return {
    account: '',
    href: '',
    name: '',
    lastPhotoId: '',
    itemCount: 0,
    location: '',
    dateRange: '',
    startDate: 0,
    endDate: 0,
    collaborators: '',
    collaboratorList: [],
    albumId: '',
    ownerId: '',
    ownerDisplayName: '',
    isShared: false,
    sharedHome: false,
    isOwnedByMe: false,
    canManageShares: false,
    permissions: '',
    modifiedAt: 0,
    createdAt: 0
  };
}
