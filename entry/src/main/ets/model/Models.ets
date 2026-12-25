/**
 * 数据模型定义。
 * 集中放置账号、文件、用户信息、能力集、动态、共享、相册等结构，
 * 以及创建默认空对象的工厂函数，避免各页面重复初始化字面量。
 */

/** 账号信息：登录态、服务器地址、应用专用密码及配额信息 */
export interface CloudAccount {
  loggedIn: boolean;
  serverUrl: string;
  loginName: string;
  appPassword: string;
  userId: string;
  displayName: string;
  quotaUsed: number;
  quotaTotal: number;
  quotaFree: number;
  /** 媒体扫描根目录（空串表示整个账号根目录） */
  mediaPath: string;
  /** 媒体范围选中的文件夹（空数组表示整个账号根目录） */
  mediaPaths: string[];
  /** 媒体范围是否仅显示本账号拥有的文件 */
  mediaOwnerOnly: boolean;
  /** 媒体网格列数（0 表示按设备默认） */
  mediaColumns: number;
  /** 媒体布局：ratio 原始比例 / square 方格 */
  mediaLayout: string;
  /** 媒体排序字段：shot / name / size */
  mediaSort: string;
  /** 媒体是否升序 */
  mediaAscending: boolean;
  /** 收藏页布局：list / grid */
  favoriteLayout: string;
  /** 收藏页排序字段：name / date / size */
  favoriteSort: string;
  /** 收藏页是否升序 */
  favoriteAscending: boolean;
  /** 收藏页文件夹是否置顶 */
  favoriteDirectoryOnTop: boolean;
  /** 收藏页是否显示隐藏文件 */
  favoriteHiddenFiles: boolean;
  /** 文件页根范围：all / personal */
  fileScope: string;
  /** 文件页目录范围（空数组表示根目录） */
  filePathRoots: string[];
  /** 收藏页目录范围（空数组表示根目录） */
  favoritePathRoots: string[];
  /** 收藏页粗粒度 owner 范围：all / personal */
  favoriteOwnerScope: string;
  /** 共享页范围：false=我共享的，true=与我共享 */
  sharesWithMe: boolean;
  /** 当前账号启用的页签索引（逗号分隔） */
  visibleTabs: string;
  /** 文件页布局：list / grid / photo */
  fileLayout: string;
  /** 文件页排序字段：name / date / size */
  fileSort: string;
  /** 文件页是否升序 */
  fileAscending: boolean;
  /** 文件页文件夹是否置顶 */
  fileDirectoryOnTop: boolean;
  /** 文件页是否收藏置顶 */
  fileFavoriteOnTop: boolean;
  /** 文件页是否显示隐藏文件 */
  fileHiddenFiles: boolean;
  /** 文件网格列数（0 表示按设备默认） */
  fileColumns: number;
  /** 相册页布局：list / grid */
  albumLayout: string;
  /** 相册页排序字段：name / created / date */
  albumSort: string;
  /** 相册页是否升序 */
  albumAscending: boolean;
  /** 相册内照片排序字段：date / name */
  albumPhotoSort: string;
  /** 相册内照片是否升序 */
  albumPhotoAscending: boolean;
  /** 相册内照片视图：waterfall / grid */
  albumPhotoLayout: string;
  /** 凭据缺失或服务端拒绝授权，需要重新登录 */
  needsReauth: boolean;
}

/** 创建空账号对象，供未登录态或占位使用 */
export function createEmptyAccount(): CloudAccount {
  return {
    loggedIn: false,
    serverUrl: '',
    loginName: '',
    appPassword: '',
    userId: '',
    displayName: '',
    quotaUsed: 0,
    quotaTotal: 0,
    quotaFree: 0,
    mediaPath: '',
    mediaPaths: [],
    mediaOwnerOnly: false,
    mediaColumns: 0,
    mediaLayout: 'ratio',
    mediaSort: 'shot',
    mediaAscending: false,
    favoriteLayout: 'list',
    favoriteSort: 'name',
    favoriteAscending: true,
    favoriteDirectoryOnTop: true,
    favoriteHiddenFiles: false,
    fileScope: 'all',
    filePathRoots: [],
    favoritePathRoots: [],
    favoriteOwnerScope: 'all',
    sharesWithMe: false,
    visibleTabs: '0,1,2',
    fileLayout: 'list',
    fileSort: 'name',
    fileAscending: true,
    fileDirectoryOnTop: true,
    fileFavoriteOnTop: true,
    fileHiddenFiles: false,
    fileColumns: 0,
    albumLayout: 'grid',
    albumSort: 'name',
    albumAscending: true,
    albumPhotoSort: 'date',
    albumPhotoAscending: false,
    albumPhotoLayout: 'waterfall',
    needsReauth: false
  };
}

/** 账号头像使用的用户 ID（缺失时回退登录名） */
export function accountUserId(account: CloudAccount): string {
  return account.userId.length > 0 ? account.userId : account.loginName;
}

/** 云端文件/目录条目：路径、大小、MIME、修改时间、收藏与权限等 */
export interface CloudFile {
  name: string;
  /** 相册照片原始文件名（nc:file-name，不含 fileId 前缀）；普通文件为空 */
  displayName: string;
  /** 相册照片底层文件相对路径（仅文件所有者可见）；普通文件为空 */
  originalPath: string;
  path: string;
  hrefPath: string;
  isDir: boolean;
  size: number;
  mimeType: string;
  modified: string;
  modifiedAt: number;
  createdAt: number;
  etag: string;
  fileId: string;
  favorite: boolean;
  permissions: string;
  hasPreview: boolean;
  /** 是否已被共享（共享给他人或被他人共享） */
  shared: boolean;
  /** 挂载类型（如 shared 表示他人共享挂载），空串表示个人文件 */
  mountType: string;
  /** 所有者 ID */
  ownerId: string;
  /** 所有者显示名 */
  ownerDisplayName: string;
  /** 共享类型列表（逗号分隔，0 用户 / 1 群组 / 3 公开链接等） */
  shareTypes: string;
  /** 是否为端到端加密目录 */
  isEncrypted: boolean;
  /** 是否为“他人共享给我”的挂载根目录 */
  isShareMount: boolean;
  /** 是否为外部存储挂载根目录 */
  isMounted: boolean;
  /** 是否使用 Photos 应用预览接口（相册成员，含他人共享的协作相册） */
  photosPreview: boolean;
  /** 图片原始宽度（0 表示未知） */
  pixelWidth: number;
  /** 图片原始高度（0 表示未知） */
  pixelHeight: number;
}

/** 创建空文件对象，作为组件默认值使用 */
export function createEmptyCloudFile(): CloudFile {
  return {
    name: '',
    displayName: '',
    originalPath: '',
    path: '',
    hrefPath: '',
    isDir: false,
    size: 0,
    mimeType: '',
    modified: '',
    modifiedAt: 0,
    createdAt: 0,
    etag: '',
    fileId: '',
    favorite: false,
    permissions: '',
    hasPreview: false,
    shared: false,
    mountType: '',
    ownerId: '',
    ownerDisplayName: '',
    shareTypes: '',
    isEncrypted: false,
    isShareMount: false,
    isMounted: false,
    photosPreview: false,
    pixelWidth: 0,
    pixelHeight: 0
  };
}

/** 当前登录用户的基础信息与配额 */
export interface CloudUserInfo {
  id: string;
  displayName: string;
  quotaUsed: number;
  quotaTotal: number;
  quotaFree: number;
  /** 用户邮箱（服务器 /cloud/user 返回，可能为空） */
  email?: string;
  /** 用户语言（如 zh-CN） */
  language?: string;
  /** 用户 locale */
  locale?: string;
  /** 服务器原始用户数据 JSON，保留全部字段供后续功能使用 */
  rawJson?: string;
}

/** 服务器能力集：用于决定共享、动态、通知等入口是否可用 */
export interface CapabilityInfo {
  sharingApi: boolean;
  /** 是否允许二次共享（共享给我的内容再共享） */
  resharing: boolean;
  /** 是否允许公开链接共享 */
  publicLinkSharing: boolean;
  /** 是否允许群组共享 */
  groupSharing: boolean;
  /** 是否允许邮件共享 */
  emailSharing: boolean;
  activityApi: boolean;
  /** Activity 应用公布、服务器支持的 v2 API 能力项（如 filters、filters-api、previews、rich-strings） */
  activityApiV2Features: string[];
  /** Activity 应用公布的 v1 API 能力项（若存在） */
  activityApiV1Features: string[];
  /** Activity RSS 是否开启 */
  activityRssFeed: boolean;
  notificationsApi: boolean;
  assistant: boolean;
  groupFolders: boolean;
  /** 是否启用 Nextcloud Office / Richdocuments */
  richDocuments: boolean;
  /** Richdocuments 支持的 MIME 列表 */
  richDocumentsMimetypes: string[];
  /** Richdocuments 暴露的 Collabora/文档服务器地址（可能为空） */
  richDocumentsServerUrl: string;
  /** richdocuments 的 wopi_url（仅诊断用，可能为空） */
  richDocumentsWopiUrl: string;
  /** 服务器能力集原始 JSON，保留全部能力树供后续功能使用 */
  rawJson?: string;
}

/** 默认能力集：共享与动态默认开启，其余按需探测 */
export function createDefaultCapabilities(): CapabilityInfo {
  return {
    sharingApi: true,
    resharing: true,
    publicLinkSharing: true,
    groupSharing: true,
    emailSharing: true,
    activityApi: true,
    activityApiV2Features: [],
    activityApiV1Features: [],
    activityRssFeed: false,
    notificationsApi: false,
    assistant: false,
    groupFolders: false,
    richDocuments: false,
    richDocumentsMimetypes: [],
    richDocumentsServerUrl: '',
    richDocumentsWopiUrl: '',
    rawJson: ''
  };
}

/** 动态预览项（文件缩略图/图标） */
export interface ActivityPreview {
  fileId: string;
  view: string;
  mimeType: string;
  source: string;
  isMimeTypeIcon: boolean;
}

/** 创建空动态预览 */
export function createEmptyActivityPreview(): ActivityPreview {
  return {
    fileId: '',
    view: '',
    mimeType: '',
    source: '',
    isMimeTypeIcon: false
  };
}

/** 动态条目：标题、内容、操作者、对象名、类型与时间 */
export interface ActivityEntry {
  id: string;
  subject: string;
  message: string;
  user: string;
  objectName: string;
  type: string;
  link: string;
  timeMs: number;
  app: string;
  icon: string;
  objectType: string;
  objectId: string;
  previews: ActivityPreview[];
  /** 服务器返回的富文本 subject（原始 JSON 串） */
  subjectRich?: string;
  /** 服务器返回的富文本 message（原始 JSON 串） */
  messageRich?: string;
  /** 服务器原始动态 JSON，保留全部字段供后续富文本渲染使用 */
  rawJson?: string;
}

/** 创建空动态对象 */
export function createEmptyActivity(): ActivityEntry {
  return {
    id: '',
    subject: '',
    message: '',
    user: '',
    objectName: '',
    type: '',
    link: '',
    timeMs: 0,
    app: '',
    icon: '',
    objectType: '',
    objectId: '',
    previews: [],
    subjectRich: '',
    messageRich: '',
    rawJson: ''
  };
}

/** 共享条目：路径、共享类型、接收者、权限、令牌与链接 */
export interface ShareEntry {
  id: string;
  path: string;
  itemType: string;
  mimeType: string;
  shareType: number;
  shareWith: string;
  shareWithDisplayName: string;
  permissions: number;
  token: string;
  url: string;
  timeMs: number;
  /** 到期时间（服务器 expiration，YYYY-MM-DD，空表示无） */
  expiration?: string;
  /** 分享备注 */
  note?: string;
  /** 是否隐藏下载 */
  hideDownload?: boolean;
  /** 分享属性原始 JSON（OCS attributes） */
  attributesJson?: string;
  /** 服务器原始分享 JSON，保留全部字段供后续功能使用 */
  rawJson?: string;
}

/** 创建空共享对象 */
export function createEmptyShare(): ShareEntry {
  return {
    id: '',
    path: '',
    itemType: '',
    mimeType: '',
    shareType: -1,
    shareWith: '',
    shareWithDisplayName: '',
    permissions: 0,
    token: '',
    url: '',
    timeMs: 0,
    expiration: '',
    note: '',
    hideDownload: false,
    attributesJson: '',
    rawJson: ''
  };
}

/** 相册分组：以文件夹路径分组后的标题、封面与数量 */
export interface AlbumGroup {
  id: string;
  title: string;
  path: string;
  cover: CloudFile;
  count: number;
}

/** 设置页路由参数：账号列表、当前账号与账号操作回调 */
export interface SettingsRouteParam {
  /** 当前账号（未登录时为空账号） */
  account: CloudAccount;
  /** 已保存的全部账号 */
  accounts: CloudAccount[];
  /** 切换账号（传账号 id） */
  onSwitchAccount: (id: string) => void;
  /** 打开登录页添加账号 */
  onAddAccount: () => void;
  /** 退出当前账号（保留账号列表） */
  onLogout: () => void;
  /** 移除账号（连同凭据） */
  onRemoveAccount: (id: string) => void;
  /** 跳转到主界面指定文件入口 */
  onNavigate: (mode: string, tab: number) => void;
}

/** 关于页路由名 */
export const ROUTE_ABOUT: string = 'About';
/** 登录页路由名 */
export const ROUTE_LOGIN: string = 'Login';
/** 应用锁设置页路由名 */
export const ROUTE_APP_LOCK: string = 'AppLock';
/** 已退出账号页路由名 */
export const ROUTE_ACCOUNTS: string = 'MoreAccounts';
/** 账号详情页路由名 */
export const ROUTE_ACCOUNT_DETAIL: string = 'AccountDetail';
/** 账号缓存管理页路由名 */
export const ROUTE_ACCOUNT_CACHE: string = 'AccountCache';
/** 回收站页路由名 */
export const ROUTE_TRASH: string = 'Trash';
/** 导航栏设置页路由名 */
export const ROUTE_NAVIGATION: string = 'NavigationTabs';
/** 主题模式页路由名 */
export const ROUTE_THEME: string = 'ThemeMode';
/** 屏幕常亮页路由名 */
export const ROUTE_KEEP_SCREEN: string = 'KeepScreen';
export const ROUTE_LANGUAGE: string = 'Language';
/** 诊断页路由名 */
export const ROUTE_DIAGNOSTICS: string = 'Diagnostics';
/** 媒体能力诊断页路由名 */
export const ROUTE_MEDIA_CAPABILITIES: string = 'MediaCapabilities';
/** 开源许可与第三方组件页路由名 */
export const ROUTE_LICENSES: string = 'Licenses';
/** 媒体库备份页路由名 */
export const ROUTE_PHOTO_BACKUP: string = 'PhotoBackup';
/** 联系人备份页路由名 */
export const ROUTE_CONTACT_BACKUP: string = 'ContactBackup';
/** 文件备份页路由名 */
export const ROUTE_FILE_BACKUP: string = 'FileBackup';
/** 应用内隐私政策阅读页路由名 */
export const ROUTE_PRIVACY_POLICY: string = 'PrivacyPolicy';
/** 应用内用户协议阅读页路由名 */
export const ROUTE_USER_AGREEMENT: string = 'UserAgreement';








/** 分块上传会话（断点续传） */
export interface UploadSession {
  key: string;
  uploadId: string;
  remotePath: string;
  totalSize: number;
  uploadedChunks: number[];
  updatedAt: number;
}

/** 下载断点记录（Range 续传） */
export interface DownloadCheckpoint {
  key: string;
  etag: string;
  bytesWritten: number;
  cachePath: string;
  updatedAt: number;
}
/** 共享对象（用户/群组） */
export interface ShareeItem {
  id: string;
  displayName: string;
  shareType: number;
  kind: string;
  /** 服务器原始 sharee 条目 JSON，保留全部字段供后续功能使用 */
  rawJson?: string;
}
/** 文件已有共享（内部用户/群组） */
export interface FileShare {
  id: string;
  shareWith: string;
  displayName: string;
  shareType: number;
  permissions: number;
  /** 共享创建者（OCS uid_owner，空串表示未知） */
  ownerId: string;
  /** 当前用户是否可修改该共享 */
  canEdit: boolean;
  /** 当前用户是否可删除该共享 */
  canDelete: boolean;
  /** 是否为自定义权限模式（界面显示“自定义”） */
  custom: boolean;
  /** 到期时间（服务器 expiration，YYYY-MM-DD，空表示无） */
  expiration?: string;
  /** 分享备注 */
  note?: string;
  /** 是否隐藏下载 */
  hideDownload?: boolean;
  /** 分享属性原始 JSON（OCS attributes） */
  attributesJson?: string;
  /** 服务器原始分享 JSON，保留全部字段供后续功能使用 */
  rawJson?: string;
}

/** 公开共享链接 */
export interface LinkShare {
  id: string;
  url: string;
  /** 链接名称（显示用，空则显示 URL） */
  label: string;
  permissions: number;
  /** 共享创建者（OCS uid_owner，空串表示未知） */
  ownerId: string;
  /** 当前用户是否可修改该链接 */
  canEdit: boolean;
  /** 当前用户是否可删除该链接 */
  canDelete: boolean;
  /** 是否为自定义权限模式（界面显示“自定义”） */
  custom: boolean;
  /** 到期时间（服务器 expiration，YYYY-MM-DD，空表示无） */
  expiration?: string;
  /** 分享备注 */
  note?: string;
  /** 是否隐藏下载 */
  hideDownload?: boolean;
  /** 分享属性原始 JSON（OCS attributes） */
  attributesJson?: string;
  /** 服务器原始分享 JSON，保留全部字段供后续功能使用 */
  rawJson?: string;
}
