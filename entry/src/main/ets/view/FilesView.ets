import { UiFeedback } from '../common/UiFeedback';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { filePreview } from '@kit.PreviewKit';
import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';
import {
  AppTheme,
  AppType,
  FileKind,
  fileAccent,
  fileBadge,
  fileKindOf,
  formatBytes,
  formatDateTime,
  initialsOf
} from '../common/Theme';
import { UiTokens, scrollBarState, setHandCursor } from '../common/UiLayout';
import { isActivateKey } from '../common/Interaction';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { OwnerFilter } from '../common/OwnerFilter';
import { BackCoordinator } from '../common/BackCoordinator';
import { folderVisualOf, FolderVisualState } from '../common/FileIcons';
import { canCreateAny, canCreateFile, canCreateFolder } from '../common/FilePermissions';import { ActionAvailability, allAvailability, availabilityOfFile } from '../common/ActionAvailability';
import {
  ActivityEntry,
  CapabilityInfo,
  CloudAccount,
  CloudFile,
  FileShare,
  LinkShare,
  ShareeItem,
  createEmptyAccount,
  createEmptyCloudFile
} from '../model/Models';
import { MediaFilter } from '../model/MediaFilter';
import { MediaScope } from '../model/MediaScope';
import { effectiveMediaDate } from '../model/MediaItem';
import { CloudService } from '../service/CloudService';
import { MediaStreamServer } from '../service/MediaStreamServer';
import { PdfPreviewDiagnostics } from '../service/PdfPreviewDiagnostics';
import { DavListing } from '../service/DavParser';
import { FavoriteBatchResult, FavoriteService } from '../service/FavoriteService';
import { AccountStore } from '../service/AccountStore';
import { AccountHealthService } from '../service/AccountHealthService';
import { CapabilityStore } from '../service/CapabilityStore';
import { PermissionDiagnostics } from '../service/PermissionDiagnostics';
import { MetadataRepository } from '../service/MetadataRepository';
import { DirectCreator, DirectEditingOpenResult, DirectEditingService } from '../service/DirectEditingService';
import { FileSearchService } from '../service/FileSearchService';
import { UnifiedSearchService, UnifiedEntry, UnifiedResult } from '../service/UnifiedSearchService';
import { DownloadControl } from '../service/DownloadControl';
import { UploadControl } from '../service/UploadControl';
import { ParallelDownloader } from '../service/ParallelDownloader';
import { TransferPerf } from '../service/TransferPerf';
import {
  DownloadCallbacks,
  DownloadItem,
  DownloadResult,
  DownloadService,
  DownloadStatus
} from '../service/DownloadService';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LengthMetrics } from '@kit.ArkUI';
import { rcp } from '@kit.RemoteCommunicationKit';
import {
  CloudFileRow,
  DetailInfoRow,
  EmptyState,
  ErrorState,
  FileDetailSheet,
  LoadingState,
  TextPromptDialog
} from './components/CommonViews';
import {
  SelectModeButton,
  SelectionHeader,
  SelectionMenu,
  SelectionMenuItemSpec
} from './components/SelectionViews';
import { ItemActionKey, buildItemAction, orderItemActions } from './components/ItemActionCatalog';
import { compactMenuWidthOf, compactMenuMaxWidth } from './components/CompactMenuMetrics';
import { CompactMenuHeader, BrowseMenuRow, browseIconOf } from './components/CompactMenu';
import { ActivityMetaRow } from './components/ActivityMetaRow';
import { FileGridCell } from './components/FileGridCell';
import { AppIconButton } from './components/AppIconButton';
import { FolderPickerSheet } from './components/FolderPickerSheet';
import { MediaBrowseSheet } from './components/MediaBrowseFilters';
import { ShareSheet } from './components/share/ShareSheet';
import { SearchTitleBar } from './components/SearchTitleBar';
import { TabHeader, tabHeaderActionsWidth } from './components/TabHeader';
import { PreviewLauncher, PreviewRequest } from './components/preview/PreviewLauncher';
import { PreviewHintStore } from '../service/PreviewHintStore';
import { ErrorMapper } from '../common/ErrorMapper';
import { AppError, UiErrorKind } from '../common/AppError';
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
import {
  PreviewItem,
  makePreviewItem,
  makePreviewItemOf
} from './components/preview/PreviewTypes';

/** 路径菜单项 */
interface PathCrumb {
  label: string;
  depth: number;
}

/** 超过该大小的文件使用分块上传（5MB 为 Nextcloud Chunked v2 最小分块） */
const UPLOAD_CHUNK_THRESHOLD: number = 5 * 1024 * 1024;

/** 同时上传的文件数量上限 */
const UPLOAD_CONCURRENCY: number = 3;

/** 文件夹上传扫描的深度与条目上限（防止极深目录或符号链接环导致卡死） */
const MAX_UPLOAD_DEPTH: number = 64;
const MAX_UPLOAD_ENTRIES: number = 50000;

/** 文件页排序字段 */
const FILE_SORT_NAME: string = 'name';
const FILE_SORT_DATE: string = 'date';
const FILE_SORT_CREATED: string = 'created';
const FILE_SORT_SIZE: string = 'size';

/** PreviewKit 诊断日志 */
const PREVIEW_KIT_TAG: string = 'PreviewKit';
const PREVIEW_KIT_DOMAIN: number = 0x0000;

/** 右下角悬浮新建按钮尺寸与留白 */
const FAB_SIZE: number = 48;
const FAB_MARGIN: number = 16;
/** 列表底部为悬浮按钮预留的额外留白，保证末尾条目可滚出按钮遮挡 */
const FAB_CLEARANCE: number = FAB_SIZE + FAB_MARGIN + 8;

/** 上传计划中的单个文件 */
interface UploadPlanFile {
  localPath: string;
  /** 路径不可用时的 URI 回退（可能为空） */
  localUri: string;
  remotePath: string;
  name: string;
  size: number;
}

/** 上传计划：待创建的远端目录 + 待上传文件清单 */
interface UploadPlan {
  dirs: string[];
  files: UploadPlanFile[];
  totalBytes: number;
}

/** 文件夹扫描诊断 */
interface UploadScanDiag {
  entries: number;
  failed: number;
  usedPath: boolean;
  firstError: string;
  /** 触发条目上限 */
  limitReached: boolean;
  /** 扫描过程中被取消 */
  canceled: boolean;
}

/** 并发上传时的共享进度状态 */
interface UploadState {
  next: number;
  done: number;
  failed: number;
  /** 每个文件当前已上传字节（按 plan.files 索引），用于整体字节进度 */
  uploadedBytes: number[];
}

@Component
/** 文件浏览视图（复用多种浏览模式） */
export struct FilesView {
  @Prop @Watch('onAccountSwitched') account: CloudAccount = createEmptyAccount();
  @Prop @Watch('onModeChanged') mode: string = 'files';
  @Prop wide: boolean = false;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onModalChange: (open: boolean) => void = () => {};
  /** 最近/回收站等二级模式返回文件根目录 */
  onExitMode: () => void = () => {};
  /** BackCoordinator 注册 key，区分文件/收藏两个实例，避免互相注销覆盖 */
  backKey: string = 'files';
  /* ---------- 页面状态：模式、数据、加载态与对话框 ---------- */
  @State activeMode: string = 'files';
  @State items: CloudFile[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State folderPath: string = '';
  /** 当前文件夹自身 oc:permissions（空串表示未知，默认允许上传/新建） */
  @State currentFolderPermissions: string = '';
  /** 服务器共享能力（默认可用，能力返回后刷新菜单） */
  @State sharingEnabled: boolean = true;
  /** 是否允许二次共享 */
  @State reshareEnabled: boolean = true;
  /** 收藏页内部浏览路径（空串表示收藏根） */
  @State favoritesPath: string = '';
  @State favoriteLayout: string = 'list';
  @State favoriteSort: string = FILE_SORT_NAME;
  @State favoriteAscending: boolean = true;
  @State favoriteDirectoryOnTop: boolean = true;
  @State favoriteHiddenFiles: boolean = false;
  @State favoriteMenuVisible: boolean = false;
  /** 文件页布局与排序偏好 */
  @State fileLayout: string = 'list';
  @State fileSort: string = FILE_SORT_NAME;
  @State fileAscending: boolean = true;
  @State fileDirectoryOnTop: boolean = true;
  @State fileFavoriteOnTop: boolean = false;
  /** true 表示显示隐藏文件（名称以 "." 开头） */
  @State fileHiddenFiles: boolean = false;
  @State fileColumns: number = 0;
  @State fileMenuVisible: boolean = false;
  @State plusMenuVisible: boolean = false;
  /** 右下角悬浮新建按钮是否可见（滚动时隐藏） */
  @State fabVisible: boolean = true;
  /** 滚动停止兜底定时器 */
  private fabHideTimer: number = -1;
  @State filePathRoots: string[] = [];
  @State fileOwnerIds: string[] = [];
  @State fileOwnerNames: string[] = [];
  @State fileDateStartMs: number = 0;
  @State fileDateEndMs: number = 0;
  @State fileTypeModes: string[] = [];
  @State @Watch('onFilesSheetChanged') fileFilterSheetVisible: boolean = false;
  @State fileFilterSheetKind: string = 'owner';
  /** 聚合后的单一 Sheet 可见性与内容类型（每页仅一个 bindSheet） */
  @State filesSheetVisible: boolean = false;
  @State filesSheetKind: string = '';
  /** 筛选面板目标：files / favorites，两页共用同一 Sheet */
  @State filterSheetTarget: string = 'files';
  /** 收藏页浏览筛选（会话态，不持久化） */
  @State favoriteOwnerIds: string[] = [];
  @State favoriteOwnerNames: string[] = [];
  @State favoriteOwnerScope: string = 'all';
  @State favoritePathRoots: string[] = [];
  @State favoriteDateStartMs: number = 0;
  @State favoriteDateEndMs: number = 0;
  @State favoriteTypeModes: string[] = [];
  /** 所属用户面板候选：当前文件夹内条目所有者（打开面板时计算） */
  @State ownerCandidateUsers: ShareeItem[] = [];
  /** 候选缓存键（模式/路径/加载代） */
  private ownerCandidatesKey: string = '';
  /** 已应用的日期预设（用于跨午夜刷新） */
  @State fileDatePreset: string = 'any';
  @State favoriteDatePreset: string = 'any';
  @State creators: DirectCreator[] = [];
  @State creatorsLoading: boolean = false;
  /** 多选状态 */
  @State selecting: boolean = false;
  @State selectedPaths: string[] = [];
  /** Shift 范围选择的锚点路径 */
  private lastAnchorPath: string = '';
  /** 键盘方向键焦点索引 */
  @State keyboardIndex: number = -1;
  /** 内部拖拽：当前被拖拽文件路径 */
  private draggingSourcePath: string = '';
  /** 路径菜单 */
  @State pathMenuVisible: boolean = false;
  @State batchMoveVisible: boolean = false;
  @State batchTransferAction: string = 'move';
  @State query: string = '';
  /** 是否处于搜索标题栏模式 */
  @State searchActive: boolean = false;
  /** 是否已点击“搜索”胶囊展示结果 */
  @State searchSubmitted: boolean = false;
  /** 已提交的搜索关键词，用于过滤与服务器搜索 */
  @State appliedQuery: string = '';
  /** 服务器统一搜索结果 */
  @State searchResults: CloudFile[] = [];
  @State searchLoading: boolean = false;
  @State searchError: string = '';
  @State searchCursor: string = '';
  @State searchHasMore: boolean = false;
  private searchTimer: number = -1;
  private searchSeq: number = 0;
  /** 账号切换/加载代际：用于丢弃过期的在途加载结果，避免跨账号覆盖 */
  private loadGen: number = 0;
  /** 账号切换纪元：批量操作在切换后中止，避免按新账号继续执行 */
  private switchEpoch: number = 0;
  /** 上次账号 id：用于识别同账号的资料/偏好刷新，避免误重置 */
  private lastAccountId: string = '';
  @State showNewFolder: boolean = false;
  @State showRename: boolean = false;
  @State renameValue: string = '';
  /** 当前重命名目标（来自操作菜单或详情面板） */
  @State renameFile: CloudFile | null = null;
  /** 文本输入弹窗（新建文件夹/重命名）动态内容 */
  private promptKind: string = 'folder';
  private promptTitle: ResourceStr = '';
  private promptPlaceholder: ResourceStr = '';
  private promptConfirm: ResourceStr = $r('app.string.common_confirm');
  private promptInitial: string = '';
  private promptIcon: Resource | null = null;
  /** 系统原生文本输入弹窗控制器 */
  private promptController: CustomDialogController = new CustomDialogController({
    builder: this.promptDialogBuilder,
    alignment: DialogAlignment.Center,
    autoCancel: true,
    customStyle: true,
    cancel: (): void => {
      this.closePromptDialog();
    }
  });
  @State @Watch('onDetailSelectionChanged') selectedFile: CloudFile | null = null;
  /** 文件详情系统 Sheet 可见性（跟随 selectedFile） */
  @State @Watch('onFilesSheetChanged') detailSheetVisible: boolean = false;
  @State refreshing: boolean = false;
  @State busy: boolean = false;
  /** 文件操作菜单状态 */
  @State actionFile: CloudFile | null = null;
  /** 共享方式选择弹层 */
  @State @Watch('onFilesSheetChanged') showShareChoice: boolean = false;
  /** 当前共享面板的项目 */
  @State shareFiles: CloudFile[] = [];
  /** 文件夹动态弹层 */
  @State @Watch('onFilesSheetChanged') showActivity: boolean = false;
  @State activityLoading: boolean = false;
  @State folderActivities: ActivityEntry[] = [];
  @State activityFile: CloudFile | null = null;
  @State activityError: string = '';
  private activityRequestSeq: number = 0;
  /** 文件夹动态条数（-1 表示加载中） */
  @State activityCount: number = -1;
  /** 内部共享数量（-1 表示加载中） */
  @State detailInnerShareCount: number = -1;
  /** 外部链接数量（-1 表示加载中） */
  @State detailLinkCount: number = -1;
  /** 内置预览层 */
  @State showPreview: boolean = false;
  @StorageLink('previewOpen') previewOpen: boolean = false;
  @State previewPath: string = '';
  @State previewTitle: string = '';
  @State previewMime: string = '';
  @State previewKind: FileKind = FileKind.Generic;
  /** 服务端在线文档地址（非空时预览层展示 Web） */
  @State previewServerUrl: string = '';
  /** 服务端在线文档对应的文件（降级时复用） */
  private serverDocFile: CloudFile | null = null;
  /** 预览文件是否已就绪 */
  @State previewReady: boolean = false;
  /** 当前预览的文件 */
  @State previewFile: CloudFile | null = null;
  /** 共享预览容器数据 */
  @State previewItems: PreviewItem[] = [];
  @State previewStartIndex: number = 0;
  /** 当前预览文件是否已收藏 */
  @State previewFavorite: boolean = false;
  /** 同目录图片浏览：当前索引与数量 */
  @State previewImageIndex: number = -1;
  @State previewImageCount: number = 0;
  private previewImageList: CloudFile[] = [];
  /** 下载进度（0-100，-1 表示当前无下载任务） */
  @State downloadPercent: number = -1;
  /** 下载文件名（进度提示用） */
  @State downloadLabel: string = '';
  /** 进度是否不可测量（true 时显示不确定动画而非百分比进度条） */
  @State downloadIndeterminate: boolean = false;
  /** 当前是否允许取消下载 */
  @State downloadCanCancel: boolean = false;
  private downloadControl: DownloadControl | null = null;
  private uploadControl: UploadControl | null = null;
  private previewDownloadControl: DownloadControl | null = null;
  /** 移动/复制目标目录选择弹窗 */
  @State showPathDialog: boolean = false;
  @State pathAction: string = 'move';
  @State showTransferConflict: boolean = false;
  private transferConflictToPath: string = '';
  private transferConflictFolder: string = '';
  /** 根目录浏览范围：all 全部文件 / personal 个人文件（按账号保存） */
  @StorageProp('filesScope') @Watch('onFilesScopeChanged') filesScope: string = 'all';
  /** 文件页父级图标状态栈，索引与文件夹深度对齐 */
  @State fileFolderStates: FolderVisualState[] = [FolderVisualState.Normal];
  /** 收藏页父级图标状态栈，索引与文件夹深度对齐 */
  @State favoriteFolderStates: FolderVisualState[] = [FolderVisualState.Normal];
  /** 正在更新收藏状态的路径 */
  @State favoritePendingPaths: string[] = [];
  /** 窗口高度（用于动态弹层定位） */
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageProp('windowHeight') windowHeight: number = 800;
  @StorageProp('contentWidth') contentWidth: number = 0;
  /** 正在从账号同步范围，避免 filesScope watch 清空刚恢复的目录范围 */
  private syncingAccountScope: boolean = false;

  aboutToAppear(): void {
    BackCoordinator.register(this.backKey, (): boolean => this.handleBack());
    this.fabVisible = true;
    this.lastAccountId = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    this.activeMode = this.mode;
    this.initFavoritePrefs();
    this.initFilePrefs();
    this.applyAccountPreferences();
    this.load();
    this.loadSharingPolicy();
    setTimeout((): void => {
      try {
        this.getUIContext().getFocusController().requestFocus('files-root');
      } catch (error) {
        // 页面尚未挂载时忽略
      }
    }, 0);
  }

  /** 恢复当前账号的文件/收藏范围偏好 */
  private applyAccountPreferences(): void {
    this.syncingAccountScope = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    // 目录范围功能已移除：不再恢复旧的路径根，并持久化清空，避免无法清除的过滤
    this.filePathRoots = [];
    this.favoritePathRoots = [];
    this.folderPath = '';
    this.favoritesPath = '';
    this.currentFolderPermissions = '';
    if (context !== undefined && context !== null &&
      (this.account.filePathRoots.length > 0 || this.account.favoritePathRoots.length > 0)) {
      AccountStore.saveFilePathRoots(context, this.account, []);
      AccountStore.saveFavoritePathRoots(context, this.account, []);
    }
    // 旧“仅我的/目录范围”语义移除：所属用户范围统一为全部
    this.filesScope = 'all';
    AppStorage.setOrCreate<string>('filesScope', 'all');
    if (context !== undefined && context !== null && this.account.fileScope === 'personal') {
      AccountStore.saveFileScope(context, this.account, 'all');
    }
    this.favoriteOwnerScope = 'all';
    if (context !== undefined && context !== null && this.account.favoriteOwnerScope === 'personal') {
      AccountStore.saveFavoriteOwnerScope(context, this.account, 'all');
    }
    this.fileFolderStates = [FolderVisualState.Normal];
    this.favoriteFolderStates = [FolderVisualState.Normal];
    this.syncingAccountScope = false;
  }

  /** 读取服务器共享能力并刷新菜单可用性 */
  private async loadSharingPolicy(force: boolean = false): Promise<void> {
    if (!this.account.loggedIn) {
      return;
    }
    const key: string = AccountStore.accountId(this.account);
    try {
      const info: CapabilityInfo = await CapabilityStore.get(this.account, force);
      if (key !== AccountStore.accountId(this.account)) {
        return;
      }
      this.sharingEnabled = info.sharingApi;
      this.reshareEnabled = info.resharing;
    } catch (error) {
      // 能力探测失败时保持默认可用
    }
  }

  aboutToDisappear(): void {
    BackCoordinator.unregister(this.backKey);
    if (this.previewDownloadControl !== null) {
      this.previewDownloadControl.cancel();
      this.previewDownloadControl = null;
    }
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (this.fabHideTimer !== -1) {
      clearTimeout(this.fabHideTimer);
      this.fabHideTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
  }


  /** 账号切换后重置浏览状态并重新加载 */
  onAccountSwitched(): void {
    const id: string = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      // 同账号的资料/偏好刷新：不重置视图、不重载
      return;
    }
    this.lastAccountId = id;
    this.loadSharingPolicy();
    this.loadGen = this.loadGen + 1;
    this.switchEpoch = this.switchEpoch + 1;
    if (this.downloadControl !== null) {
      this.downloadControl.cancel();
      this.downloadControl = null;
    }
    if (this.uploadControl !== null) {
      this.uploadControl.cancel();
      this.uploadControl = null;
    }
    if (this.previewDownloadControl !== null) {
      this.previewDownloadControl.cancel();
      this.previewDownloadControl = null;
    }
    this.downloadPercent = -1;
    this.downloadLabel = '';
    this.downloadIndeterminate = false;
    this.downloadCanCancel = false;
    this.busy = false;
    this.items = [];
    this.folderPath = '';
    this.favoritesPath = '';
    this.currentFolderPermissions = '';
    this.fileOwnerIds = [];
    this.fileOwnerNames = [];
    this.fileDateStartMs = 0;
    this.fileDateEndMs = 0;
    this.fileTypeModes = [];
    this.fileDatePreset = 'any';
    this.fileFilterSheetVisible = false;
    this.filterSheetTarget = 'files';
    this.favoriteOwnerIds = [];
    this.favoriteOwnerNames = [];
    this.favoriteDateStartMs = 0;
    this.favoriteDateEndMs = 0;
    this.favoriteTypeModes = [];
    this.favoriteDatePreset = 'any';
    this.favoritePendingPaths = [];
    this.initFavoritePrefs();
    this.initFilePrefs();
    this.applyAccountPreferences();
    this.query = '';
    this.selectedFile = null;
    this.selecting = false;
    this.selectedPaths = [];
    this.batchMoveVisible = false;
    // 关闭切号前遗留的操作弹窗并清空捕获的文件引用，避免以新账号执行旧账号操作
    this.promptController.close();
    this.showNewFolder = false;
    this.showRename = false;
    this.renameFile = null;
    this.showShareChoice = false;
    this.showActivity = false;
    this.activityLoading = false;
    this.showPathDialog = false;
    this.showTransferConflict = false;
    this.actionFile = null;
    this.fileMenuVisible = false;
    this.favoriteMenuVisible = false;
    this.pathMenuVisible = false;
    this.plusMenuVisible = false;
    this.showPreview = false;
    this.previewReady = false;
    this.previewFile = null;
    this.syncModal();
    this.clearSearch();
    DirectEditingService.reset();
    this.load();
  }

  /** 文件范围变化后重新加载当前路径；目录范围与搜索保持不变 */
  onFilesScopeChanged(): void {
    const accountScope: string = this.account.fileScope === 'personal' ? 'personal' : 'all';
    if (this.syncingAccountScope || this.filesScope === accountScope) {
      return;
    }
    if (this.activeMode === 'files') {
      this.load();
    }
  }

  /** 切换文件页所属用户并即时刷新（多选并集） */
  private toggleFileOwner(item: ShareeItem): void {
    const ids: string[] = [];
    const names: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.fileOwnerIds.length; index++) {
      const id: string = this.fileOwnerIds[index];
      if (id === item.id) {
        found = true;
      } else {
        ids.push(id);
        names.push(this.fileOwnerNames.length > index ? this.fileOwnerNames[index] : '');
      }
    }
    if (!found) {
      ids.push(item.id);
      names.push(item.displayName);
    }
    this.applyFileOwnerSelection(ids, names);
  }

  /** 应用文件页所属用户选择（空=全部），原地刷新 */
  private applyFileOwnerSelection(ids: string[], names: string[]): void {
    this.fileOwnerIds = ids;
    this.fileOwnerNames = names;
    if (ids.length === 0 && this.filesScope !== 'all') {
      this.filesScope = 'all';
      AppStorage.setOrCreate<string>('filesScope', 'all');
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined) {
        AccountStore.saveFileScope(context, this.account, 'all');
      }
    }
    this.selectedFile = null;
    this.selectedPaths = [];
    this.selecting = false;
    this.items = this.items.slice(0);
    this.pruneSelection();
    this.logBrowseFilters('ownerLive');
  }

  /** 复制字符串数组 */
  private copyStrings(source: string[]): string[] {
    const result: string[] = [];
    for (let index = 0; index < source.length; index++) {
      result.push(source[index]);
    }
    return result;
  }

  /** 按目录/加载代缓存候选，避免同目录反复打开时重复 O(n) 扫描 */
  private refreshOwnerCandidates(): void {
    const key: string = `${this.activeMode}|${this.folderPath}|${this.favoritesPath}|${this.loadGen}`;
    if (this.ownerCandidatesKey !== key) {
      this.ownerCandidateUsers = this.buildOwnerCandidates();
      this.ownerCandidatesKey = key;
    }
  }

  /** 收集当前文件夹内条目所有者（含当前账号），供所属用户面板展示 */
  private buildOwnerCandidates(): ShareeItem[] {
    const result: ShareeItem[] = [];
    const seen: Set<string> = new Set<string>();
    const currentId: string = OwnerFilter.userId(this.account);
    const currentName: string = OwnerFilter.userName(this.account);
    if (currentId.length > 0) {
      seen.add(currentId);
      result.push({ id: currentId, displayName: currentName, shareType: 0, kind: 'user' });
    }
    for (let index = 0; index < this.items.length; index++) {
      const item: CloudFile = this.items[index];
      const id: string = item.ownerId.length > 0 ? item.ownerId : item.ownerDisplayName;
      if (id.length === 0 || seen.has(id)) {
        continue;
      }
      const name: string = item.ownerDisplayName.length > 0 ? item.ownerDisplayName : item.ownerId;
      seen.add(id);
      result.push({ id: id, displayName: name.length > 0 ? name : id, shareType: 0, kind: 'user' });
    }
    return result;
  }

  /** 打开所有者筛选面板（搜索 + 即时并集） */
  private openFileOwnerFilter(): void {
    this.fileMenuVisible = false;
    this.filterSheetTarget = 'files';
    this.refreshOwnerCandidates();
    this.fileFilterSheetKind = 'owner';
    this.fileFilterSheetVisible = true;
    this.syncModal();
  }

  /** 打开文件页修改日期筛选面板 */
  private openFileDateFilter(): void {
    this.fileMenuVisible = false;
    this.filterSheetTarget = 'files';
    this.fileFilterSheetKind = 'date';
    this.fileFilterSheetVisible = true;
    this.syncModal();
  }

  /** 打开文件/收藏类型筛选面板（多选即时生效，无需草稿） */
  private openFileTypeFilter(target: string): void {
    if (target === 'favorites') {
      this.favoriteMenuVisible = false;
    } else {
      this.fileMenuVisible = false;
    }
    this.filterSheetTarget = target;
    this.fileFilterSheetKind = 'type';
    this.fileFilterSheetVisible = true;
    this.syncModal();
  }

  /** 类型勾选变化后即时刷新（仅作用于当前目录已加载条目） */
  private onFileTypeToggled(): void {
    this.pruneSelection();
    this.logBrowseFilters('toggleType');
  }

  /** 应用文件修改日期范围（不关闭面板，支持即时刷新） */
  private applyFileDateFilter(startMs: number, endMs: number): void {
    this.fileDateStartMs = startMs;
    this.fileDateEndMs = endMs;
    this.items = this.items.slice(0);
    this.pruneSelection();
    this.syncModal();
    this.logBrowseFilters('applyDate');
  }

  /** 当前页是否启用了任一浏览筛选（所属用户/修改日期/项目类型） */
  private hasActiveBrowseFilter(): boolean {
    if (this.activeMode === 'favorites') {
      return this.hasFavoriteOwnerFilter() || this.hasFavoriteDateFilter() ||
        this.hasFileTypeFilter(this.favoriteTypeModes);
    }
    if (this.activeMode === 'files') {
      return this.hasFileOwnerFilter() || this.hasFileDateFilter() ||
        this.hasFileTypeFilter(this.fileTypeModes);
    }
    return false;
  }

  /** 当前空列表是否由筛选造成（非搜索、非回收站/最近） */
  private filteredEmptyState(): boolean {
    if (this.activeMode !== 'files' && this.activeMode !== 'favorites') {
      return false;
    }
    if (this.searchSubmitted && this.appliedQuery.length > 0) {
      return false;
    }
    return this.hasActiveBrowseFilter();
  }

  /** 清除当前页的全部浏览筛选并原地刷新 */
  private clearBrowseFilters(): void {
    if (this.activeMode === 'favorites') {
      this.favoriteOwnerIds = [];
      this.favoriteOwnerNames = [];
      this.favoriteOwnerScope = 'all';
      this.favoriteDateStartMs = 0;
      this.favoriteDateEndMs = 0;
      this.favoriteTypeModes = [];
      this.favoriteDatePreset = 'any';
    } else {
      this.fileOwnerIds = [];
      this.fileOwnerNames = [];
      this.fileDateStartMs = 0;
      this.fileDateEndMs = 0;
      this.fileTypeModes = [];
      this.fileDatePreset = 'any';
    }
    this.selectedFile = null;
    this.selectedPaths = [];
    this.selecting = false;
    this.items = this.items.slice(0);
    this.pruneSelection();
    this.logBrowseFilters('clearFilters');
  }

  /** 诊断：记录浏览约束筛选状态、各维度命中数、候选与副标题 */
  private logBrowseFilters(reason: string): void {
    let dirs: number = 0;
    let files: number = 0;
    let ownerIn: number = 0;
    let typeIn: number = 0;
    let dateIn: number = 0;
    let pathIn: number = 0;
    const total: number = this.items.length;
    const limit: number = Math.min(total, 500);
    for (let index = 0; index < limit; index++) {
      const item: CloudFile = this.items[index];
      if (item.isDir) {
        dirs = dirs + 1;
      } else {
        files = files + 1;
        if (this.matchesFileOwner(item)) {
          ownerIn = ownerIn + 1;
        }
        if (this.matchesFileType(item, this.fileTypeModes)) {
          typeIn = typeIn + 1;
        }
        if (this.matchesDate(item, this.fileDateStartMs, this.fileDateEndMs)) {
          dateIn = dateIn + 1;
        }
      }
      if (this.filePathRoots.length === 0 || MediaScope.allows(this.filePathRoots, item.path)) {
        pathIn = pathIn + 1;
      }
    }
    hilog.info(0x0000, 'BrowseFilter',
      `[${reason}] path='${this.folderPath}' scope=${this.filesScope} owner=${this.fileOwnerMode()}#${this.fileOwnerIds.length} roots='${this.filePathRoots.join(',')}' date=[${this.fileDateStartMs},${this.fileDateEndMs}] type=${this.fileTypeModes.join('/')} items=${total}(dirs=${dirs},files=${files}) hit{owner=${ownerIn},type=${typeIn},date=${dateIn},path=${pathIn}} labels{owner='${this.fileOwnerLabel()}' path='${this.filePathLabel()}' date='${this.fileDateLabel()}' type='${this.fileTypeLabel(this.fileTypeModes)}'}`);
  }

  /** 弹层关闭后把焦点还给页面，保证键盘操作不中断 */
  private restoreRootFocus(): void {
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('files-root');
      } catch (error) {
        // 页面已卸载时忽略
      }
    }, 0);
  }

  /** 关闭文件筛选面板 */
  private closeFileFilterSheet(): void {
    this.fileFilterSheetVisible = false;
    this.syncModal();
    this.restoreRootFocus();
  }

  /** 打开收藏页所有者筛选面板（搜索 + 即时并集） */
  private openFavoriteOwnerFilter(): void {
    this.favoriteMenuVisible = false;
    this.filterSheetTarget = 'favorites';
    this.refreshOwnerCandidates();
    this.fileFilterSheetKind = 'owner';
    this.fileFilterSheetVisible = true;
    this.syncModal();
  }

  /** 打开收藏页修改日期面板 */
  private openFavoriteDateFilter(): void {
    this.favoriteMenuVisible = false;
    this.filterSheetTarget = 'favorites';
    this.fileFilterSheetKind = 'date';
    this.fileFilterSheetVisible = true;
    this.syncModal();
  }

  /** 切换收藏页所属用户并即时刷新（多选并集） */
  private toggleFavoriteOwner(item: ShareeItem): void {
    const ids: string[] = [];
    const names: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.favoriteOwnerIds.length; index++) {
      const id: string = this.favoriteOwnerIds[index];
      if (id === item.id) {
        found = true;
      } else {
        ids.push(id);
        names.push(this.favoriteOwnerNames.length > index ? this.favoriteOwnerNames[index] : '');
      }
    }
    if (!found) {
      ids.push(item.id);
      names.push(item.displayName);
    }
    this.applyFavoriteOwnerSelection(ids, names);
  }

  /** 应用收藏页所属用户选择（空=全部），原地刷新 */
  private applyFavoriteOwnerSelection(ids: string[], names: string[]): void {
    this.favoriteOwnerIds = ids;
    this.favoriteOwnerNames = names;
    if (ids.length === 0) {
      this.favoriteOwnerScope = 'all';
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined) {
        AccountStore.saveFavoriteOwnerScope(context, this.account, 'all');
      }
    }
    this.selectedFile = null;
    this.selectedPaths = [];
    this.selecting = false;
    this.items = this.items.slice(0);
    this.pruneSelection();
    this.logBrowseFilters('ownerLiveFav');
  }

  /** 应用收藏页修改日期范围并原地刷新（不关闭面板，支持即时刷新） */
  private applyFavoriteDateFilter(startMs: number, endMs: number): void {
    this.favoriteDateStartMs = startMs;
    this.favoriteDateEndMs = endMs;
    this.selectedFile = null;
    this.selectedPaths = [];
    this.selecting = false;
    this.items = this.items.slice(0);
    this.pruneSelection();
    this.syncModal();
    this.logBrowseFilters('applyFavoriteDate');
  }

  /** 应用收藏浏览筛选后回到单目录根或多目录虚拟根 */
  private resetFavoriteBrowseNavigation(): void {
    this.favoritesPath = this.favoritePathRoots.length === 1 ? this.favoritePathRoots[0] : '';
    this.favoriteFolderStates = [FolderVisualState.Normal];
    this.selectedFile = null;
    this.selectedPaths = [];
    this.selecting = false;
  }

  onModeChanged(): void {
    this.activeMode = this.mode;
    this.folderPath = '';
    this.favoritesPath = '';
    this.currentFolderPermissions = '';
    this.fileOwnerIds = [];
    this.fileOwnerNames = [];
    this.fileDateStartMs = 0;
    this.fileDateEndMs = 0;
    this.fileTypeModes = [];
    this.fileDatePreset = 'any';
    this.fileFilterSheetVisible = false;
    this.filterSheetTarget = 'files';
    this.favoriteOwnerIds = [];
    this.favoriteOwnerNames = [];
    this.favoriteDateStartMs = 0;
    this.favoriteDateEndMs = 0;
    this.favoriteTypeModes = [];
    this.favoriteDatePreset = 'any';
    this.favoritePendingPaths = [];
    this.initFavoritePrefs();
    this.initFilePrefs();
    this.applyAccountPreferences();
    this.query = '';
    this.selectedFile = null;
    this.selecting = false;
    this.selectedPaths = [];
    this.batchMoveVisible = false;
    this.clearSearch();
    this.syncModal();
    this.load();
  }

  /** 初始化收藏页偏好 */
  private initFavoritePrefs(): void {
    this.favoriteLayout = this.account.favoriteLayout.length > 0 ? this.account.favoriteLayout : 'list';
    const savedSort: string = this.account.favoriteSort;
    if (savedSort === FILE_SORT_NAME || savedSort === FILE_SORT_SIZE ||
      savedSort === FILE_SORT_DATE) {
      this.favoriteSort = savedSort;
      this.favoriteAscending = this.account.favoriteAscending;
    } else {
      this.favoriteSort = FILE_SORT_NAME;
      this.favoriteAscending = true;
    }
    this.favoriteDirectoryOnTop = this.account.favoriteDirectoryOnTop;
    this.favoriteHiddenFiles = this.account.favoriteHiddenFiles;
  }

  /** 初始化文件页布局与排序偏好 */
  private initFilePrefs(): void {
    this.fileLayout = this.account.fileLayout === 'grid' ? 'grid' : 'list';
    const savedSort: string = this.account.fileSort;
    if (savedSort === FILE_SORT_NAME || savedSort === FILE_SORT_SIZE ||
      savedSort === FILE_SORT_DATE) {
      this.fileSort = savedSort;
      this.fileAscending = this.account.fileAscending;
    } else {
      this.fileSort = FILE_SORT_NAME;
      this.fileAscending = true;
    }
    this.fileDirectoryOnTop = this.account.fileDirectoryOnTop;
    this.fileFavoriteOnTop = this.account.fileFavoriteOnTop;
    this.fileHiddenFiles = this.account.fileHiddenFiles;
    this.fileColumns = this.account.fileColumns;
  }

  /** 加载当前目录/模式的数据：本地优先，再网络同步 */
  private async load(): Promise<void> {
    const gen: number = this.loadGen + 1;
    this.loadGen = gen;
    if (!this.refreshing) {
      this.loading = true;
    }
    this.errorText = '';
    if (this.activeMode === 'files' && this.isVirtualScopeRoot()) {
      const rootItems: CloudFile[] = await this.loadScopeRootItems();
      if (gen !== this.loadGen) {
        return;
      }
      this.items = rootItems;
      this.loading = false;
      this.refreshing = false;
      this.pruneSelection();
      return;
    }
    if (this.activeMode === 'favorites' && this.isFavoriteVirtualScopeRoot()) {
      const favRootItems: CloudFile[] = await this.loadFavoriteScopeRootItems();
      if (gen !== this.loadGen) {
        return;
      }
      this.items = favRootItems;
      this.loading = false;
      this.refreshing = false;
      this.pruneSelection();
      return;
    }
    const accountKey: string = AccountStore.accountId(this.account);
    let localCount: number = 0;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined && context !== null &&
        (this.activeMode === 'files' || this.activeMode === 'favorites')) {
        try {
          await MetadataRepository.open(context);
          let local: CloudFile[] = [];
          if (this.activeMode === 'favorites') {
            local = this.favoritesPath.length === 0
              ? await MetadataRepository.loadFavorites(accountKey)
              : await MetadataRepository.loadDirectory(accountKey, this.favoritesPath);
          } else {
            local = await MetadataRepository.loadDirectory(accountKey, this.folderPath);
          }
          localCount = local.length;
          if (local.length > 0) {
            if (gen !== this.loadGen) {
              return;
            }
            this.items = local;
            this.loading = false;
          }
        } catch (cacheError) {
          localCount = 0;
        }
      }
      let list: CloudFile[] = [];
      let folderPermissions: string = this.currentFolderPermissions;
      if (this.activeMode === 'favorites') {
        list = this.favoritesPath.length === 0
          ? await CloudService.listFavorites(this.account)
          : await CloudService.listFolder(this.account, this.favoritesPath);
      } else if (this.activeMode === 'trash') {
        list = await CloudService.listTrash(this.account);
      } else {
        const listing: DavListing = await CloudService.listFolderDetail(this.account, this.folderPath);
        list = listing.files;
        folderPermissions = listing.permissions;
      }
      if (gen !== this.loadGen) {
        return;
      }
      if (this.activeMode === 'files') {
        this.currentFolderPermissions = folderPermissions;
      }
      const syncList: CloudFile[] = list;
      if (context !== undefined && context !== null &&
        (this.activeMode === 'files' || this.activeMode === 'favorites')) {
        try {
          if (this.activeMode === 'favorites' && this.favoritesPath.length === 0) {
            await MetadataRepository.syncFavorites(accountKey, syncList);
          } else {
            const syncPath: string = this.activeMode === 'favorites' ? this.favoritesPath : this.folderPath;
            await MetadataRepository.syncDirectory(accountKey, syncPath, syncList, true);
          }
        } catch (cacheWriteError) {
          // 本地缓存失败不影响当前网络结果
        }
      }
      if (gen !== this.loadGen) {
        return;
      }
      this.items = list;
    } catch (error) {
      if (gen !== this.loadGen) {
        return;
      }
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) {
        AccountHealthService.report(host, this.account, error);
      }
      const rawMessage: string = error instanceof Error ? error.message : '';
      const message: string = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
      if (this.activeMode === 'favorites' && localCount > 0) {
        // 静默保留本地缓存，下拉刷新可重试
        this.errorText = '';
      } else if (this.activeMode === 'favorites' && this.favoritesPath.length === 0 &&
        localCount === 0 && rawMessage.includes('HTTP 500')) {
        this.items = [];
        this.errorText = '';
      } else if (localCount === 0) {
        this.items = [];
        this.errorText = message;
      }
    } finally {
      if (gen === this.loadGen) {
        this.loading = false;
        this.refreshing = false;
        this.pruneSelection();
        if (this.hasFileOwnerFilter() || this.filePathRoots.length > 0 ||
          this.hasFileDateFilter() || this.hasFileTypeFilter(this.fileTypeModes)) {
          this.logBrowseFilters('loadDone');
        }
      }
    }
  }

  /** 加载多目录虚拟根的目录项 */
  private async loadScopeRootItems(): Promise<CloudFile[]> {
    const result: CloudFile[] = [];
    for (let index = 0; index < this.filePathRoots.length; index++) {
      const root: string = this.filePathRoots[index];
      let found: CloudFile | null = null;
      try {
        const list: CloudFile[] = await CloudService.listFolder(this.account, this.parentPathOf(root));
        for (let itemIndex = 0; itemIndex < list.length; itemIndex++) {
          if (list[itemIndex].path === root) {
            found = list[itemIndex];
            break;
          }
        }
      } catch (error) {
        found = null;
      }
      if (found !== null) {
        result.push(found);
        continue;
      }
      const synthetic: CloudFile = createEmptyCloudFile();
      synthetic.name = MediaScope.displayName(root);
      synthetic.path = root;
      synthetic.hrefPath = root;
      synthetic.isDir = true;
      synthetic.mimeType = 'httpd/unix-directory';
      synthetic.ownerId = OwnerFilter.userId(this.account);
      synthetic.ownerDisplayName = OwnerFilter.userName(this.account);
      result.push(synthetic);
    }
    return result;
  }

  /** 加载收藏多目录虚拟根的目录项 */
  private async loadFavoriteScopeRootItems(): Promise<CloudFile[]> {
    const result: CloudFile[] = [];
    for (let index = 0; index < this.favoritePathRoots.length; index++) {
      const root: string = this.favoritePathRoots[index];
      let found: CloudFile | null = null;
      try {
        const list: CloudFile[] = await CloudService.listFolder(this.account, this.parentPathOf(root));
        for (let itemIndex = 0; itemIndex < list.length; itemIndex++) {
          if (list[itemIndex].path === root) {
            found = list[itemIndex];
            break;
          }
        }
      } catch (error) {
        found = null;
      }
      if (found !== null) {
        result.push(found);
        continue;
      }
      const synthetic: CloudFile = createEmptyCloudFile();
      synthetic.name = MediaScope.displayName(root);
      synthetic.path = root;
      synthetic.hrefPath = root;
      synthetic.isDir = true;
      synthetic.mimeType = 'httpd/unix-directory';
      synthetic.ownerId = OwnerFilter.userId(this.account);
      synthetic.ownerDisplayName = OwnerFilter.userName(this.account);
      result.push(synthetic);
    }
    return result;
  }

  /** 按搜索关键字过滤并排序当前列表 */
  private visibleItems(): CloudFile[] {
    const keyword: string = this.appliedQuery.trim().toLowerCase();
    if (this.activeMode === 'files' && this.isVirtualScopeRoot()) {
      let roots: CloudFile[] = this.items.slice(0);
      if (keyword.length > 0) {
        roots = roots.filter((item: CloudFile): boolean => item.name.toLowerCase().includes(keyword));
      }
      roots.sort((a: CloudFile, b: CloudFile): number => Formatters.compareNames(a.name, b.name));
      return roots;
    }
    if (this.activeMode === 'favorites' && this.isFavoriteVirtualScopeRoot()) {
      let roots: CloudFile[] = this.items.slice(0);
      if (keyword.length > 0) {
        roots = roots.filter((item: CloudFile): boolean => item.name.toLowerCase().includes(keyword));
      }
      roots.sort((a: CloudFile, b: CloudFile): number => Formatters.compareNames(a.name, b.name));
      return roots;
    }
    let filtered: CloudFile[] = this.items;
    if (this.activeMode === 'files' && !this.fileHiddenFiles) {
      // Nextcloud/WebDAV 无统一 hidden 属性；按 Nextcloud 客户端约定，
      // 名称以 "." 开头的文件/文件夹视为隐藏文件。
      filtered = filtered.filter((item: CloudFile): boolean => !item.name.startsWith('.'));
    }
    if (this.activeMode === 'files' && this.hasFileOwnerFilter()) {
      filtered = filtered.filter((item: CloudFile): boolean => this.matchesFileOwner(item));
    }
    if (this.activeMode === 'files' && this.filePathRoots.length > 0) {
      filtered = filtered.filter((item: CloudFile): boolean =>
        MediaScope.allows(this.filePathRoots, item.path));
    }
    if (this.activeMode === 'files' && this.hasFileDateFilter()) {
      filtered = filtered.filter((item: CloudFile): boolean => this.matchesFileDate(item));
    }
    if (this.activeMode === 'files' && this.hasFileTypeFilter(this.fileTypeModes)) {
      filtered = filtered.filter((item: CloudFile): boolean =>
        this.matchesFileType(item, this.fileTypeModes));
    }
    if (this.activeMode === 'favorites') {
      // 收藏根仅展示收藏项；进入收藏文件夹后展示全部内容
      if (this.favoritesPath.length === 0) {
        filtered = filtered.filter((item: CloudFile): boolean => item.favorite);
      }
      if (!this.favoriteHiddenFiles) {
        filtered = filtered.filter((item: CloudFile): boolean => !item.name.startsWith('.'));
      }
      if (this.hasFavoriteOwnerFilter()) {
        filtered = filtered.filter((item: CloudFile): boolean => this.matchesFavoriteOwner(item));
      }
      if (this.favoritePathRoots.length > 0) {
        filtered = filtered.filter((item: CloudFile): boolean => this.matchesFavoritePath(item));
      }
      if (this.hasFavoriteDateFilter()) {
        filtered = filtered.filter((item: CloudFile): boolean => this.matchesFavoriteDate(item));
      }
      if (this.hasFileTypeFilter(this.favoriteTypeModes)) {
        filtered = filtered.filter((item: CloudFile): boolean =>
          this.matchesFileType(item, this.favoriteTypeModes));
      }
    }
    if (keyword.length > 0) {
      filtered = filtered.filter((item: CloudFile): boolean => item.name.toLowerCase().includes(keyword));
    }
    const sorted: CloudFile[] = filtered.slice(0);
    if (this.activeMode === 'files') {
      sorted.sort((a: CloudFile, b: CloudFile): number => this.compareFiles(a, b));
      return sorted;
    }
    if (this.activeMode !== 'favorites') {
      sorted.sort((a: CloudFile, b: CloudFile): number => {
        if (a.isDir !== b.isDir) {
          return a.isDir ? -1 : 1;
        }
        return Formatters.compareNames(a.name, b.name);
      });
      return sorted;
    }
    sorted.sort((a: CloudFile, b: CloudFile): number => {
      if (this.favoriteDirectoryOnTop && a.isDir !== b.isDir) {
        return a.isDir ? -1 : 1;
      }
      let compared: number = this.compareFileByField(a, b, this.favoriteSort);
      if (compared === 0) {
        compared = Formatters.compareNames(a.name, b.name);
      }
      if (compared === 0) {
        compared = Formatters.compareRaw(a.hrefPath, b.hrefPath);
      }
      return this.favoriteAscending ? compared : -compared;
    });
    return sorted;
  }

  /** 是否启用了所属用户筛选 */
  private hasFileOwnerFilter(): boolean {
    return this.fileOwnerMode() !== 'all';
  }

  /** 通用所有者匹配：all 不限，mine 仅本账号，user 仅所选用户 */
  private matchesOwner(file: CloudFile, ids: string[], names: string[],
    mode: string): boolean {
    return OwnerFilter.matches(this.account, file.ownerId, file.ownerDisplayName,
      mode, ids, names);
  }

  /** 文件是否命中当前所属用户筛选 */
  private matchesFileOwner(file: CloudFile): boolean {
    return this.matchesOwner(file, this.fileOwnerIds, this.fileOwnerNames, this.fileOwnerMode());
  }

  /** 是否启用了文件修改日期筛选 */
  private hasFileDateFilter(): boolean {
    return this.fileDateStartMs > 0 || this.fileDateEndMs > 0;
  }

  /** 通用修改日期匹配 */
  private matchesDate(file: CloudFile, startMs: number, endMs: number): boolean {
    if (startMs > 0 && file.modifiedAt < startMs) {
      return false;
    }
    if (endMs > 0 && file.modifiedAt > endMs) {
      return false;
    }
    return true;
  }

  /** 文件是否命中修改日期范围（文件夹同样受日期筛选） */
  private matchesFileDate(file: CloudFile): boolean {
    return this.matchesDate(file, this.fileDateStartMs, this.fileDateEndMs);
  }

  /** 单一类型文案 */
  private singleTypeLabel(mode: string): string {
    if (mode === 'documents') {
      return Strings.text($r('app.string.file_type_documents').id);
    }
    if (mode === 'sheets') {
      return Strings.text($r('app.string.file_type_sheets').id);
    }
    if (mode === 'slides') {
      return Strings.text($r('app.string.file_type_slides').id);
    }
    if (mode === 'pdf') {
      return Strings.text($r('app.string.file_type_pdf').id);
    }
    if (mode === 'folders') {
      return Strings.text($r('app.string.file_type_folders').id);
    }
    if (mode === 'text') {
      return Strings.text($r('app.string.file_type_text').id);
    }
    if (mode === 'code') {
      return Strings.text($r('app.string.file_type_code').id);
    }
    if (mode === 'audio') {
      return Strings.text($r('app.string.file_type_audio').id);
    }
    if (mode === 'images') {
      return Strings.text($r('app.string.file_type_images').id);
    }
    if (mode === 'videos') {
      return Strings.text($r('app.string.file_type_videos').id);
    }
    if (mode === 'archives') {
      return Strings.text($r('app.string.file_type_archives').id);
    }
    if (mode === 'other') {
      return Strings.text($r('app.string.file_type_other').id);
    }
    return Strings.text($r('app.string.file_type_all').id);
  }

  /** 文件类型筛选文案（空集合显示不限；2 类顿号连接；3 类及以上显示“已选 N 类”） */
  private fileTypeLabel(modes: string[]): string {
    if (modes.length === 0) {
      return Strings.text($r('app.string.file_type_all').id);
    }
    if (modes.length === 1) {
      return this.singleTypeLabel(modes[0]);
    }
    if (modes.length === 2) {
      return `${this.singleTypeLabel(modes[0])}、${this.singleTypeLabel(modes[1])}`;
    }
    return Strings.text($r('app.string.file_type_selected_count').id, [modes.length]);
  }

  /** 是否启用了文件类型筛选 */
  private hasFileTypeFilter(modes: string[]): boolean {
    return modes.length > 0;
  }

  /** 文件是否命中文件类型筛选（多选并集）；空集合表示不筛选 */
  private matchesFileType(file: CloudFile, modes: string[]): boolean {
    if (modes.length === 0) {
      return true;
    }
    if (file.isDir) {
      return modes.indexOf('folders') >= 0;
    }
    const kind: FileKind = fileKindOf(file.name, false, file.mimeType);
    for (let index = 0; index < modes.length; index++) {
      const mode: string = modes[index];
      if (mode === 'documents' && kind === FileKind.Word) {
        return true;
      }
      if (mode === 'sheets' && kind === FileKind.Sheet) {
        return true;
      }
      if (mode === 'slides' && kind === FileKind.Slides) {
        return true;
      }
      if (mode === 'pdf' && kind === FileKind.Pdf) {
        return true;
      }
      if (mode === 'text' && kind === FileKind.Text) {
        return true;
      }
      if (mode === 'code' && kind === FileKind.Code) {
        return true;
      }
      if (mode === 'audio' && kind === FileKind.Audio) {
        return true;
      }
      if (mode === 'images' && kind === FileKind.Image) {
        return true;
      }
      if (mode === 'videos' && kind === FileKind.Video) {
        return true;
      }
      if (mode === 'archives' && kind === FileKind.Archive) {
        return true;
      }
      if (mode === 'other' && this.isOtherFileKind(kind)) {
        return true;
      }
    }
    return false;
  }

  /** 未被其它类型选项覆盖的文件种类 */
  private isOtherFileKind(kind: FileKind): boolean {
    return kind !== FileKind.Word && kind !== FileKind.Sheet && kind !== FileKind.Slides &&
      kind !== FileKind.Pdf && kind !== FileKind.Text && kind !== FileKind.Code &&
      kind !== FileKind.Audio && kind !== FileKind.Image && kind !== FileKind.Video &&
      kind !== FileKind.Archive && kind !== FileKind.Folder;
  }

  /** 收藏页是否启用所属用户筛选 */
  private hasFavoriteOwnerFilter(): boolean {
    return this.favoriteOwnerMode() !== 'all';
  }

  /** 收藏项是否命中所属用户筛选 */
  private matchesFavoriteOwner(file: CloudFile): boolean {
    return this.matchesOwner(file, this.favoriteOwnerIds, this.favoriteOwnerNames,
      this.favoriteOwnerMode());
  }

  /** 收藏页是否启用修改日期筛选 */
  private hasFavoriteDateFilter(): boolean {
    return this.favoriteDateStartMs > 0 || this.favoriteDateEndMs > 0;
  }

  /** 收藏项是否命中修改日期范围（文件夹同样受日期筛选） */
  private matchesFavoriteDate(file: CloudFile): boolean {
    return this.matchesDate(file, this.favoriteDateStartMs, this.favoriteDateEndMs);
  }

  /** 收藏项是否位于所选目录范围内 */
  private matchesFavoritePath(file: CloudFile): boolean {
    return MediaScope.allows(this.favoritePathRoots, file.path);
  }

  /** 当前文件日期范围文案（完整日期，未设置显示不限） */
  private fileDateLabel(): string {
    return MediaFilter.menuDateLabel(this.fileDateStartMs, this.fileDateEndMs);
  }

  /** 当前所属用户筛选文案 */
  private fileOwnerLabel(): string {
    return MediaFilter.ownerModesLabel(this.fileOwnerIds, this.fileOwnerNames,
      OwnerFilter.userId(this.account), OwnerFilter.userName(this.account));
  }

  /** 当前所属用户筛选模式 */
  private fileOwnerMode(): string {
    if (this.fileOwnerIds.length > 0) {
      return 'user';
    }
    return 'all';
  }

  /** 收藏页所属用户文案 */
  private favoriteOwnerLabel(): string {
    return MediaFilter.ownerModesLabel(this.favoriteOwnerIds, this.favoriteOwnerNames,
      OwnerFilter.userId(this.account), OwnerFilter.userName(this.account));
  }

  /** 收藏页所属用户模式（all/user） */
  private favoriteOwnerMode(): string {
    if (this.favoriteOwnerIds.length > 0) {
      return 'user';
    }
    return 'all';
  }

  /** 收藏页目录范围文案 */
  private favoritePathLabel(): string {
    if (this.favoritePathRoots.length === 0) {
      return Strings.text($r('app.string.label_root').id);
    }
    if (this.favoritePathRoots.length === 1) {
      const name: string = MediaScope.displayName(this.favoritePathRoots[0]);
      return name.length > 0 ? name : Strings.text($r('app.string.label_root').id);
    }
    return Strings.plural($r('app.plural.folder_count').id,
      this.favoritePathRoots.length, [this.favoritePathRoots.length]);
  }

  /** 收藏页修改日期文案（完整日期，未设置显示不限） */
  private favoriteDateLabel(): string {
    return MediaFilter.menuDateLabel(this.favoriteDateStartMs, this.favoriteDateEndMs);
  }

  /** 收藏页是否启用多目录范围 */
  private isMultiFavoriteDirectoryScope(): boolean {
    return this.favoritePathRoots.length > 1;
  }

  /** 收藏页是否处于多目录虚拟根 */
  private isFavoriteVirtualScopeRoot(): boolean {
    return this.isMultiFavoriteDirectoryScope() && this.favoritesPath.length === 0;
  }

  /** 收藏当前目录所属的目录范围根 */
  private activeFavoriteScopeRoot(): string {
    let result: string = '';
    for (let index = 0; index < this.favoritePathRoots.length; index++) {
      const root: string = this.favoritePathRoots[index];
      if (this.favoritesPath.length > 0 && MediaScope.contains(root, this.favoritesPath) &&
        root.length > result.length) {
        result = root;
      }
    }
    return result;
  }

  /** 收藏路径根标签 */
  private favoriteRootLabel(): string {
    if (this.favoritePathRoots.length === 0) {
      return Strings.text($r('app.string.label_favorites').id);
    }
    if (this.favoritePathRoots.length === 1) {
      const name: string = MediaScope.displayName(this.favoritePathRoots[0]);
      return name.length > 0 ? name : Strings.text($r('app.string.label_root').id);
    }
    const active: string = this.activeFavoriteScopeRoot();
    if (active.length > 0) {
      const name: string = MediaScope.displayName(active);
      return name.length > 0 ? name : Strings.text($r('app.string.label_directory_scope').id);
    }
    return Strings.text($r('app.string.label_directory_scope').id);
  }

  /** 文件根目录标题 */
  private fileRootLabel(): string {
    if (this.fileOwnerIds.length > 0) {
      return this.fileOwnerLabel();
    }
    return this.filesScope === 'personal'
      ? Strings.text($r('app.string.label_my_files').id) : Strings.text($r('app.string.label_all_files').id);
  }

  /** 当前目录范围文案 */
  private filePathLabel(): string {
    if (this.filePathRoots.length === 0) {
      return Strings.text($r('app.string.label_root').id);
    }
    if (this.filePathRoots.length === 1) {
      const name: string = MediaScope.displayName(this.filePathRoots[0]);
      return name.length > 0 ? name : Strings.text($r('app.string.label_root').id);
    }
    return Strings.plural($r('app.plural.folder_count').id,
      this.filePathRoots.length, [this.filePathRoots.length]);
  }

  /** 是否启用多目录范围 */
  private isMultiDirectoryScope(): boolean {
    return this.filePathRoots.length > 1;
  }

  /** 当前是否处于多目录虚拟根 */
  private isVirtualScopeRoot(): boolean {
    return this.isMultiDirectoryScope() && this.folderPath.length === 0;
  }

  /** 当前目录所属的目录范围根 */
  private activeScopeRoot(): string {
    let result: string = '';
    for (let index = 0; index < this.filePathRoots.length; index++) {
      const root: string = this.filePathRoots[index];
      if (this.folderPath.length > 0 && MediaScope.contains(root, this.folderPath) &&
        root.length > result.length) {
        result = root;
      }
    }
    return result;
  }

  /** 按指定排序字段比较两个文件，不处理升降序 */
  private compareFileByField(a: CloudFile, b: CloudFile, sort: string): number {
    if (sort === FILE_SORT_DATE) {
      return a.modifiedAt - b.modifiedAt;
    }
    if (sort === FILE_SORT_CREATED) {
      const left: number = effectiveMediaDate(a.createdAt, a.modifiedAt);
      const right: number = effectiveMediaDate(b.createdAt, b.modifiedAt);
      return left - right;
    }
    if (sort === FILE_SORT_SIZE) {
      return a.size - b.size;
    }
    return Formatters.compareNames(a.name, b.name);
  }

  /** 按当前文件排序字段比较两个文件 */
  private compareFileField(a: CloudFile, b: CloudFile): number {
    return this.compareFileByField(a, b, this.fileSort);
  }

  /** 文件页排序：文件夹/收藏置顶 + 文件名称/修改日期/文件大小 */
  private compareFiles(a: CloudFile, b: CloudFile): number {
    if (this.fileFavoriteOnTop && a.favorite !== b.favorite) {
      return a.favorite ? -1 : 1;
    }
    if (this.fileDirectoryOnTop && a.isDir !== b.isDir) {
      return a.isDir ? -1 : 1;
    }
    let compared: number = this.compareFileField(a, b);
    if (compared === 0) {
      compared = Formatters.compareNames(a.name, b.name);
    }
    if (compared === 0) {
      compared = Formatters.compareRaw(a.hrefPath, b.hrefPath);
    }
    return this.fileAscending ? compared : -compared;
  }

  /** 实际可用布局宽度 */
  private layoutWidth(): number {
    return this.contentWidth > 0 ? this.contentWidth : this.windowWidth;
  }

  /** 当前宽度允许的最大网格列数 */
  private maxFileColumns(): number {
    const available: number = Math.max(240, this.layoutWidth() - 16);
    const fit: number = Math.floor(available / 118);
    const limit: number = this.wide ? 8 : 6;
    return Math.max(3, Math.min(limit, fit));
  }

  /** 网格列数（账号偏好优先，否则按可用宽度） */
  private fileGridColumns(): number {
    const fallback: number = this.maxFileColumns();
    if (this.fileColumns <= 0) {
      return fallback;
    }
    return Math.min(this.fileColumns, this.maxFileColumns());
  }

  /** 生成 Grid 列模板 */
  private columnsTemplateOf(count: number): string {
    const parts: string[] = [];
    for (let i = 0; i < count; i++) {
      parts.push('1fr');
    }
    return parts.join(' ');
  }

  /** 切换文件页布局并保存 */
  private setFileLayout(layout: string): void {
    this.fileLayout = layout;
    this.saveFilePrefs();
  }

  /** 切换文件页排序字段并保存 */
  private setFileSort(sort: string): void {
    if (sort !== FILE_SORT_NAME && sort !== FILE_SORT_DATE &&
      sort !== FILE_SORT_CREATED && sort !== FILE_SORT_SIZE) {
      return;
    }
    if (this.fileSort === sort) {
      this.fileAscending = !this.fileAscending;
    } else {
      this.fileSort = sort;
      this.fileAscending = true;
    }
    this.saveFilePrefs();
  }

  /** 保存文件页偏好 */
  private saveFilePrefs(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    AccountStore.saveFilesPreferences(context, this.account, this.fileLayout, this.fileSort,
      this.fileAscending, this.fileDirectoryOnTop, this.fileFavoriteOnTop, this.fileHiddenFiles,
      this.fileColumns);
  }

  /** 调整网格列数（捏合手势） */
  private changeColumns(delta: number): void {
    const current: number = this.fileGridColumns();
    const max: number = this.maxFileColumns();
    let next: number = current + delta;
    if (next < 2) {
      next = 2;
    }
    if (next > max) {
      next = max;
    }
    if (next === current) {
      return;
    }
    this.fileColumns = next;
    this.saveFilePrefs();
  }

  /* ---------- 创建与上传菜单 ---------- */

  /** 切换右下角悬浮按钮可见性（滚动时隐藏，停止后恢复） */
  private setFabVisible(visible: boolean): void {
    if (this.fabHideTimer !== -1) {
      clearTimeout(this.fabHideTimer);
      this.fabHideTimer = -1;
    }
    if (!visible) {
      this.fabVisible = false;
      this.fabHideTimer = setTimeout(() => {
        this.fabHideTimer = -1;
        this.fabVisible = true;
      }, 600);
      return;
    }
    this.fabVisible = true;
  }

  /** 当前文件夹是否允许上传/新建文件（权限未知时默认允许） */
  private currentFolderCanCreateFile(): boolean {
    return canCreateFile(this.currentFolderPermissions);
  }

  /** 当前文件夹是否允许新建文件夹（权限未知时默认允许） */
  private currentFolderCanCreateFolder(): boolean {
    return canCreateFolder(this.currentFolderPermissions);
  }

  /** 当前文件夹是否允许任意创建操作（权限未知时默认允许） */
  private currentFolderCanCreate(): boolean {
    return canCreateAny(this.currentFolderPermissions);
  }

  /** 悬浮按钮不透明度：隐藏 0、禁用 0.5（正常蓝色的一半）、可用 1 */
  private footerFabOpacity(): number {
    if (!this.fabVisible) {
      return 0;
    }
    return this.currentFolderCanCreate() ? 1 : 0.5;
  }

  /** 打开加号菜单并加载创建器 */
  private openPlusMenu(): void {
    if (!this.currentFolderCanCreate()) {
      this.toast(Strings.text($r('app.string.folder_no_write_permission').id));
      return;
    }
    this.plusMenuVisible = true;
    if (this.creators.length === 0 && !this.creatorsLoading) {
      this.loadCreators();
    }
  }

  /** 加载 Direct Editing 创建器 */
  private async loadCreators(): Promise<void> {
    this.creatorsLoading = true;
    try {
      this.creators = await DirectEditingService.listCreators(this.account);
    } catch (error) {
      this.creators = [];
    } finally {
      this.creatorsLoading = false;
    }
  }

  /** 扩展名规范化（去点、小写） */
  private normalizeExt(ext: string): string {
    let value: string = ext.toLowerCase().trim();
    while (value.startsWith('.')) {
      value = value.substring(1);
    }
    return value;
  }

  /** 按扩展名查找创建器 */
  private creatorForExtensions(extensions: string[]): DirectCreator | null {
    for (let i = 0; i < this.creators.length; i++) {
      const ext: string = this.normalizeExt(this.creators[i].ext);
      if (extensions.indexOf(ext) >= 0) {
        return this.creators[i];
      }
    }
    return null;
  }

  /** 按编辑器查找创建器 */
  private creatorForEditor(editor: string): DirectCreator | null {
    for (let i = 0; i < this.creators.length; i++) {
      if (this.creators[i].editor.toLowerCase() === editor) {
        return this.creators[i];
      }
    }
    return null;
  }

  /** 文本创建器 */
  private textCreator(): DirectCreator | null {
    const byExt: DirectCreator | null =
      this.creatorForExtensions(['md', 'markdown', 'txt']);
    if (byExt !== null) {
      return byExt;
    }
    return this.creatorForEditor('text');
  }

  /** 文档创建器 */
  private wordCreator(): DirectCreator | null {
    return this.creatorForExtensions(['doc', 'docx', 'odt']);
  }

  /** 表格创建器 */
  private sheetCreator(): DirectCreator | null {
    return this.creatorForExtensions(['xls', 'xlsx', 'ods', 'csv']);
  }

  /** 演示创建器 */
  private slidesCreator(): DirectCreator | null {
    return this.creatorForExtensions(['ppt', 'pptx', 'odp']);
  }

  /** 白板创建器 */
  private whiteboardCreator(): DirectCreator | null {
    const byEditor: DirectCreator | null = this.creatorForEditor('whiteboard');
    if (byEditor !== null) {
      return byEditor;
    }
    return this.creatorForExtensions(['whiteboard']);
  }

  /** 其余未归类的创建器 */
  private otherCreators(): DirectCreator[] {
    const used: string[] = ['md', 'markdown', 'txt', 'doc', 'docx', 'odt',
      'xls', 'xlsx', 'ods', 'csv', 'ppt', 'pptx', 'odp', 'whiteboard'];
    const result: DirectCreator[] = [];
    for (let i = 0; i < this.creators.length; i++) {
      const creator: DirectCreator = this.creators[i];
      const ext: string = this.normalizeExt(creator.ext);
      if (used.indexOf(ext) >= 0 || creator.editor.toLowerCase() === 'text' ||
        creator.editor.toLowerCase() === 'whiteboard') {
        continue;
      }
      result.push(creator);
    }
    return result;
  }

  /** 生成不重复的文件名 */
  private async uniqueName(base: string, ext: string, acc: CloudAccount,
    parent: string): Promise<string> {
    const suffix: string = ext.length > 0 ? `.${ext}` : '';
    for (let index = 0; index < 50; index++) {
      const name: string = index === 0 ? `${base}${suffix}` : `${base} (${index})${suffix}`;
      const path: string = parent.length > 0 ? `${parent}/${name}` : name;
      let exists: boolean = false;
      try {
        exists = await CloudService.exists(acc, path);
      } catch (error) {
        throw new Error(Strings.text($r('app.string.error_dup_check').id));
      }
      if (!exists) {
        return name;
      }
    }
    return `${base}-${Date.now()}${suffix}`;
  }

  /** 使用创建器创建文档并打开 */
  private async createDocument(creator: DirectCreator): Promise<void> {
    const acc: CloudAccount = this.account;
    const parent: string = this.folderPath;
    const epoch: number = this.switchEpoch;
    try {
      const ext: string = this.normalizeExt(creator.ext);
      const name: string = await this.uniqueName(Strings.text($r('app.string.file_untitled').id), ext,
        acc, parent);
      await DirectEditingService.createFile(acc, parent, name, creator.editor, creator.id);
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(Strings.text($r('app.string.toast_created').id, [name]));
      await this.load();
      const path: string = parent.length > 0 ? `${parent}/${name}` : name;
      const created: CloudFile | null = this.findItemByPath(path);
      if (created !== null) {
        this.openItem(created);
      }
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_create').id);
      }
    }
  }

  /** 新建文本文件：优先 Direct Editing，否则上传空文本 */
  private async createTextFile(): Promise<void> {
    const creator: DirectCreator | null = this.textCreator();
    if (creator !== null) {
      await this.createDocument(creator);
      return;
    }
    const acc: CloudAccount = this.account;
    const parent: string = this.folderPath;
    const epoch: number = this.switchEpoch;
    try {
      const name: string = await this.uniqueName(Strings.text($r('app.string.file_untitled').id), 'txt',
        acc, parent);
      await CloudService.uploadFile(acc,
        parent.length > 0 ? `${parent}/${name}` : name,
        new ArrayBuffer(0));
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(Strings.text($r('app.string.toast_created').id, [name]));
      await this.load();
      const created: CloudFile | null = this.findItemByPath(
        parent.length > 0 ? `${parent}/${name}` : name);
      if (created !== null) {
        this.openItem(created);
      }
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_create').id);
      }
    }
  }

  /** 新建 Office 文档（文档/表格/演示/白板） */
  private async createOffice(kind: string): Promise<void> {
    let creator: DirectCreator | null = null;
    if (kind === 'word') {
      creator = this.wordCreator();
    } else if (kind === 'sheet') {
      creator = this.sheetCreator();
    } else if (kind === 'slides') {
      creator = this.slidesCreator();
    } else if (kind === 'whiteboard') {
      creator = this.whiteboardCreator();
    }
    if (creator === null) {
      this.toast(Strings.text($r('app.string.toast_capability_type').id));
      return;
    }
    await this.createDocument(creator);
  }

  /** 按精确扩展名创建 Office 文档（DOCX/XLSX/PPTX） */
  private async createOfficeExact(extension: string): Promise<void> {
    const creator: DirectCreator | null = this.creatorForExtensions([extension]);
    if (creator === null) {
      this.toast(Strings.text($r('app.string.toast_capability_ext').id, [extension.toUpperCase()]));
      return;
    }
    await this.createDocument(creator);
  }

  /** 创建文件夹简介 Readme.md */
  private async createFolderInfo(): Promise<void> {
    const creator: DirectCreator | null = this.textCreator();
    if (creator === null) {
      this.toast(Strings.text($r('app.string.toast_capability_text').id));
      return;
    }
    const acc: CloudAccount = this.account;
    const parent: string = this.folderPath;
    const epoch: number = this.switchEpoch;
    const path: string = parent.length > 0 ? `${parent}/Readme.md` : 'Readme.md';
    try {
      const exists: boolean = await CloudService.exists(acc, path);
      if (epoch !== this.switchEpoch) {
        return;
      }
      if (exists) {
        this.toast(Strings.text($r('app.string.toast_folder_summary_exists').id));
        return;
      }
      await DirectEditingService.createFile(acc, parent, 'Readme.md',
        creator.editor, creator.id);
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(Strings.text($r('app.string.toast_folder_summary_created').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_create').id);
      }
    }
  }

  /** 在当前列表中按路径查找文件 */
  private findItemByPath(path: string): CloudFile | null {
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].path === path) {
        return this.items[i];
      }
    }
    return null;
  }

  /** 是否处于服务器搜索模式（文件页且已提交关键词至少 2 个字符） */
  private searchMode(): boolean {
    return this.activeMode === 'files' && this.searchSubmitted && this.appliedQuery.trim().length >= 2;
  }

  /** 条目是否命中当前浏览筛选（owner/目录/日期/类型） */
  private passesBrowseFilters(file: CloudFile): boolean {
    if (this.activeMode === 'favorites') {
      if (this.favoritesPath.length === 0 && !file.favorite) {
        return false;
      }
      if (!this.favoriteHiddenFiles && file.name.startsWith('.')) {
        return false;
      }
      if (this.hasFavoriteOwnerFilter() && !this.matchesFavoriteOwner(file)) {
        return false;
      }
      if (this.favoritePathRoots.length > 0 && !this.matchesFavoritePath(file)) {
        return false;
      }
      if (this.hasFavoriteDateFilter() && !this.matchesFavoriteDate(file)) {
        return false;
      }
      return !this.hasFileTypeFilter(this.favoriteTypeModes) ||
        this.matchesFileType(file, this.favoriteTypeModes);
    }
    if (!this.fileHiddenFiles && file.name.startsWith('.')) {
      return false;
    }
    if (this.hasFileOwnerFilter() && !this.matchesFileOwner(file)) {
      return false;
    }
    if (this.filePathRoots.length > 0 && !MediaScope.allows(this.filePathRoots, file.path)) {
      return false;
    }
    if (this.hasFileDateFilter() && !this.matchesFileDate(file)) {
      return false;
    }
    return !this.hasFileTypeFilter(this.fileTypeModes) ||
      this.matchesFileType(file, this.fileTypeModes);
  }

  /** 当前目录内的本地匹配结果（叠加浏览筛选） */
  private localSearchItems(): CloudFile[] {
    const keyword: string = this.appliedQuery.trim().toLowerCase();
    if (keyword.length === 0) {
      return [];
    }
    const result: CloudFile[] = [];
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].name.toLowerCase().includes(keyword) &&
        this.passesBrowseFilters(this.items[i])) {
        result.push(this.items[i]);
      }
    }
    return result;
  }

  /** 服务器搜索结果（叠加浏览筛选） */
  private visibleSearchResults(): CloudFile[] {
    const result: CloudFile[] = [];
    for (let i = 0; i < this.searchResults.length; i++) {
      if (this.passesBrowseFilters(this.searchResults[i])) {
        result.push(this.searchResults[i]);
      }
    }
    return result;
  }

  /** 进入搜索态：退出多选、关闭菜单并清空旧搜索 */
  private beginSearch(): void {
    this.selecting = false;
    this.selectedPaths = [];
    this.fileMenuVisible = false;
    this.favoriteMenuVisible = false;
    this.plusMenuVisible = false;
    this.clearSearch();
    this.searchActive = true;
  }

  /** 取消搜索并恢复页面 */
  private cancelSearch(): void {
    this.clearSearch();
  }

  /** 输入变化：只更新输入，等待点击搜索胶囊 */
  private onSearchInputChanged(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
    const term: string = this.query.trim();
    this.appliedQuery = term;
    this.searchSubmitted = term.length > 0;
    this.searchResults = [];
    this.searchCursor = '';
    this.searchHasMore = false;
    this.searchLoading = false;
    this.searchError = '';
    if (this.activeMode === 'files' && term.length >= 2) {
      this.searchTimer = setTimeout(() => {
        this.searchTimer = -1;
        this.runSearch(true);
      }, 300);
    }
  }

  /** 键盘搜索：应用关键词并立即搜索 */
  private submitSearch(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const term: string = this.query.trim();
    if (term.length === 0) {
      return;
    }
    this.searchSeq = this.searchSeq + 1;
    this.appliedQuery = term;
    this.searchSubmitted = true;
    this.searchResults = [];
    this.searchCursor = '';
    this.searchHasMore = false;
    this.searchError = '';
    if (this.activeMode === 'files' && term.length >= 2) {
      this.runSearch(true);
    } else {
      this.searchLoading = false;
    }
  }

  /** 执行服务器搜索（reset 为 true 时从第一页开始） */
  private async runSearch(reset: boolean): Promise<void> {
    const term: string = this.appliedQuery.trim();
    if (term.length < 2) {
      return;
    }
    const seq: number = this.searchSeq + 1;
    this.searchSeq = seq;
    this.searchLoading = true;
    this.searchError = '';
    try {
      const cursor: string = reset ? '' : this.searchCursor;
      const result: UnifiedResult | null =
        await UnifiedSearchService.searchFiles(this.account, term, 30, cursor);
      if (seq !== this.searchSeq) {
        return;
      }
      if (result === null) {
        this.searchError = Strings.text($r('app.string.error_search_unavailable').id);
        if (reset) {
          this.searchResults = [];
        }
        return;
      }
      const resolved: CloudFile[] = await this.resolveEntries(result.entries, seq);
      if (seq !== this.searchSeq) {
        return;
      }
      this.searchResults = reset ? resolved : this.searchResults.concat(resolved);
      this.searchCursor = result.cursor;
      this.searchHasMore = result.cursor.length > 0 && result.entries.length > 0;
    } catch (error) {
      if (seq === this.searchSeq) {
        this.searchError = ErrorMapper.toUserText(error, $r('app.string.error_search').id);
      }
    } finally {
      if (seq === this.searchSeq) {
        this.searchLoading = false;
      }
    }
  }

  /** 把搜索条目解析为 CloudFile（优先 fileId，其次路径） */
  private async resolveEntries(entries: UnifiedEntry[], seq: number): Promise<CloudFile[]> {
    const result: CloudFile[] = [];
    for (let i = 0; i < entries.length; i++) {
      if (seq !== this.searchSeq) {
        return result;
      }
      const entry: UnifiedEntry = entries[i];
      if (this.isDuplicatePath(result, entry.filePath)) {
        continue;
      }
      let file: CloudFile | null = null;
      if (entry.fileId.length > 0) {
        file = await FileSearchService.findByFileId(this.account, entry.fileId);
      }
      if (file === null && entry.filePath.length > 0) {
        file = await FileSearchService.findByPath(this.account, entry.filePath);
      }
      if (file === null) {
        continue;
      }
      if (file.name.length === 0) {
        file.name = entry.title;
      }
      if (file.mimeType.length === 0) {
        file.mimeType = entry.mimeType;
      }
      if (this.isDuplicatePath(result, file.path)) {
        continue;
      }
      result.push(file);
    }
    return result;
  }

  /** 结果中是否已存在同一路径 */
  private isDuplicatePath(list: CloudFile[], path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    for (let i = 0; i < list.length; i++) {
      if (list[i].path === path) {
        return true;
      }
    }
    return false;
  }

  /** 加载更多搜索结果 */
  private loadMoreSearch(): void {
    if (this.searchLoading || this.searchCursor.length === 0) {
      return;
    }
    this.runSearch(false);
  }

  /** 清空搜索状态 */
  private clearSearch(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
    this.query = '';
    this.appliedQuery = '';
    this.searchActive = false;
    this.searchSubmitted = false;
    this.searchResults = [];
    this.searchCursor = '';
    this.searchHasMore = false;
    this.searchLoading = false;
    this.searchError = '';
  }

  /** 打开搜索结果：文件夹进入目录并退出搜索，文件打开预览 */
  private openSearchItem(file: CloudFile): void {
    if (file.isDir) {
      const target: string = file.path;
      const next: FolderVisualState = folderVisualOf(file, FolderVisualState.Normal);
      this.fileFolderStates = this.stateStackForPath(target, next);
      this.clearSearch();
      this.folderPath = target;
      this.currentFolderPermissions = file.permissions;
      this.load();
      return;
    }
    this.openItem(file);
  }


  private folderSegments(): string[] {
    return this.folderPath.split('/').filter((segment: string): boolean => segment.length > 0);
  }

  /** 相对当前目录范围根的文件路径片段 */
  private relativeFolderSegments(): string[] {
    const base: string = this.activeScopeRoot();
    if (base.length === 0) {
      return this.folderSegments();
    }
    const root: string[] = base.split('/')
      .filter((segment: string): boolean => segment.length > 0);
    return this.folderSegments().slice(root.length);
  }

  /** 当前视图应继承的父级图标状态 */
  private currentFolderVisualState(): FolderVisualState {
    if (this.searchActive || this.searchSubmitted) {
      return FolderVisualState.Normal;
    }
    if (this.activeMode === 'favorites') {
      return this.lastFolderState(this.favoriteFolderStates);
    }
    if (this.activeMode === 'files') {
      return this.lastFolderState(this.fileFolderStates);
    }
    return FolderVisualState.Normal;
  }

  private lastFolderState(states: FolderVisualState[]): FolderVisualState {
    return states.length === 0 ? FolderVisualState.Normal : states[states.length - 1];
  }

  /** 为任意深度的目标路径生成状态栈（祖先未知时用 Normal 占位） */
  private stateStackForPath(path: string, leaf: FolderVisualState): FolderVisualState[] {
    const segments: string[] = path.split('/').filter((segment: string): boolean => segment.length > 0);
    const result: FolderVisualState[] = [];
    for (let index = 0; index < segments.length; index++) {
      result.push(FolderVisualState.Normal);
    }
    result.push(leaf);
    return result;
  }

  /** 截断到指定深度，并补足缺失的祖先状态 */
  private truncateFolderStates(states: FolderVisualState[], depth: number): FolderVisualState[] {
    const result: FolderVisualState[] = states.slice(0, depth + 1);
    while (result.length < depth + 1) {
      result.push(FolderVisualState.Normal);
    }
    return result;
  }

  /** 收藏页当前完整路径片段 */
  private favoriteSegments(): string[] {
    return this.favoritesPath.split('/').filter((segment: string): boolean => segment.length > 0);
  }

  /** 收藏页相对当前目录范围根的路径片段 */
  private relativeFavoriteSegments(): string[] {
    const base: string = this.activeFavoriteScopeRoot();
    if (base.length === 0) {
      return this.favoriteSegments();
    }
    const root: string[] = base.split('/')
      .filter((segment: string): boolean => segment.length > 0);
    return this.favoriteSegments().slice(root.length);
  }

  /** 当前路径根标签 */
  private crumbRootLabel(): string {
    if (this.activeMode === 'favorites') {
      if (this.isFavoriteVirtualScopeRoot()) {
        return Strings.text($r('app.string.label_directory_scope').id);
      }
      return this.favoriteRootLabel();
    }
    if (this.activeMode === 'files') {
      if (this.isVirtualScopeRoot()) {
        return Strings.text($r('app.string.label_directory_scope').id);
      }
      const active: string = this.activeScopeRoot();
      if (active.length > 0) {
        const name: string = MediaScope.displayName(active);
        return name.length > 0 ? name : Strings.text($r('app.string.label_directory_scope').id);
      }
    }
    return this.fileRootLabel();
  }

  /** 当前路径片段 */
  private crumbSegments(): string[] {
    if (this.activeMode === 'favorites') {
      return this.relativeFavoriteSegments();
    }
    return this.relativeFolderSegments();
  }

  /** 当前目录标签（副标题使用） */
  private currentDirectoryLabel(): string {
    if (this.activeMode === 'favorites') {
      if (this.isFavoriteVirtualScopeRoot()) {
        return Strings.text($r('app.string.label_directory_scope').id);
      }
      const segments: string[] = this.relativeFavoriteSegments();
      if (segments.length > 0) {
        return segments[segments.length - 1];
      }
      if (this.favoritePathRoots.length === 1) {
        const name: string = MediaScope.displayName(this.favoritePathRoots[0]);
        return name.length > 0 ? name : Strings.text($r('app.string.label_root').id);
      }
      if (this.favoritesPath.length > 0) {
        const full: string[] = this.favoriteSegments();
        return full.length > 0 ? full[full.length - 1] : Strings.text($r('app.string.label_root').id);
      }
      return Strings.text($r('app.string.label_root').id);
    }
    if (this.activeMode === 'files') {
      if (this.isVirtualScopeRoot()) {
        return Strings.text($r('app.string.label_directory_scope').id);
      }
      const segments: string[] = this.relativeFolderSegments();
      if (segments.length > 0) {
        return segments[segments.length - 1];
      }
      if (this.filePathRoots.length === 1) {
        const name: string = MediaScope.displayName(this.filePathRoots[0]);
        return name.length > 0 ? name : Strings.text($r('app.string.label_root').id);
      }
      if (this.folderPath.length > 0) {
        const full: string[] = this.folderSegments();
        return full.length > 0 ? full[full.length - 1] : Strings.text($r('app.string.label_root').id);
      }
      return Strings.text($r('app.string.label_root').id);
    }
    if (this.activeMode === 'trash') {
      return Strings.text($r('app.string.label_trash').id);
    }
    return Strings.text($r('app.string.label_root').id);
  }

  /** 当前是否可返回上一级 */
  private canGoBack(): boolean {
    if (this.activeMode === 'favorites') {
      if (this.isFavoriteVirtualScopeRoot()) {
        return false;
      }
      if (this.isMultiFavoriteDirectoryScope() && this.favoritesPath.length > 0) {
        return true;
      }
      return this.relativeFavoriteSegments().length > 0;
    }
    if (this.activeMode === 'files') {
      if (this.isVirtualScopeRoot()) {
        return false;
      }
      if (this.isMultiDirectoryScope()) {
        return this.folderPath.length > 0;
      }
      return this.relativeFolderSegments().length > 0;
    }
    return false;
  }

  /** 返回上一级；多目录时从范围根回到虚拟根 */
  private goBackOneLevel(): void {
    if (this.activeMode === 'favorites') {
      if (this.isMultiFavoriteDirectoryScope() &&
        this.favoritesPath === this.activeFavoriteScopeRoot()) {
        this.favoritesPath = '';
        this.favoriteFolderStates = [FolderVisualState.Normal];
        this.selectedFile = null;
        this.clearSearch();
        this.load();
        return;
      }
      if (this.canGoBack()) {
        const depth: number = this.relativeFavoriteSegments().length;
        this.jumpFavoriteDepth(depth > 0 ? depth - 1 : 0);
      }
      return;
    }
    if (this.activeMode === 'files' && this.isMultiDirectoryScope()) {
      const active: string = this.activeScopeRoot();
      if (active.length > 0 && this.folderPath === active) {
        this.folderPath = '';
        this.currentFolderPermissions = '';
        this.fileFolderStates = [FolderVisualState.Normal];
        this.selectedFile = null;
        this.clearSearch();
        this.load();
        return;
      }
    }
    if (this.canGoBack()) {
      const depth: number = this.crumbSegments().length;
      this.jumpCrumb(depth > 0 ? depth - 1 : 0);
    }
  }

  /** 是否显示可点击的路径菜单 */
  private canOpenPathMenu(): boolean {
    return this.canGoBack() && !this.selecting;
  }

  /** 路径菜单项：根目录到当前父级 */
  private parentCrumbs(): PathCrumb[] {
    const result: PathCrumb[] = [];
    if (!this.canOpenPathMenu()) {
      return result;
    }
    result.push({ label: this.crumbRootLabel(), depth: 0 });
    const segments: string[] = this.crumbSegments();
    for (let index = 0; index < segments.length - 1; index++) {
      result.push({ label: segments[index], depth: index + 1 });
    }
    return result;
  }

  /** Header 副标题：项目数量 */
  private headerSubtitle(): string {
    if (this.selecting) {
      return Strings.text($r('app.string.header_selected_count').id, [this.selectedPaths.length]);
    }
    if (this.activeMode === 'files' || this.activeMode === 'favorites') {
      return this.subtitleText();
    }
    if (this.activeMode === 'trash') {
      return this.subtitleText();
    }
    return `${this.subtitleText()} · ${this.currentDirectoryLabel()}`;
  }

  /** 计算标题文字：根目录固定 TAB 名称，子目录显示当前目录名 */
  private titleText(): string {
    if (this.activeMode === 'favorites') {
      return this.canGoBack() ? this.currentDirectoryLabel() : Strings.text($r('app.string.label_favorites').id);
    }
    if (this.activeMode === 'files') {
      return this.canGoBack() ? this.currentDirectoryLabel() : Strings.text($r('app.string.label_files').id);
    }
    if (this.activeMode === 'trash') {
      return Strings.text($r('app.string.label_trash').id);
    }
    return this.fileRootLabel();
  }

  /** 计算副标题（项目数量、加载状态等） */
  private subtitleText(): string {
    if (this.loading) {
      return Strings.text($r('app.string.header_syncing').id);
    }
    if (this.activeMode === 'trash') {
      return Strings.plural($r('app.plural.header_deleted_count').id,
        this.items.length, [this.items.length]);
    }
    return Strings.plural($r('app.plural.header_item_count').id,
      this.visibleItems().length, [this.visibleItems().length]);
  }

  /** 拼接当前目录下的完整路径 */
  private joinPath(name: string): string {
    return this.folderPath.length === 0 ? name : `${this.folderPath}/${name}`;
  }

  /** 同步模态状态给父组件（控制底部 Tab 显隐） */
  private syncModal(): void {
    this.onModalChange(this.selectedFile !== null || this.showNewFolder || this.showRename ||
      this.showPathDialog || this.showActivity ||
      this.showShareChoice || this.showPreview || this.selecting ||
      this.batchMoveVisible ||
      this.fileFilterSheetVisible);
  }

  /** 系统返回：按弹层 → 搜索 → 多选 → 目录层级依次回退 */
  private handleBack(): boolean {
    if (this.showTransferConflict) {
      this.cancelTransferConflict();
      return true;
    }
    if (this.showShareChoice) {
      this.closeShareChoice();
      return true;
    }
    if (this.showPathDialog) {
      this.closeMovePicker();
      return true;
    }
    if (this.fileFilterSheetVisible) {
      this.closeFileFilterSheet();
      return true;
    }
    if (this.batchMoveVisible) {
      this.batchMoveVisible = false;
      this.syncModal();
      return true;
    }
    if (this.selectedFile !== null) {
      this.selectedFile = null;
      this.syncModal();
      return true;
    }
    if (this.showActivity) {
      this.closeActivity();
      return true;
    }
    if (this.showNewFolder || this.showRename) {
      this.closePromptDialog();
      return true;
    }
    if (this.searchActive) {
      this.clearSearch();
      return true;
    }
    if (this.selecting) {
      this.selectedPaths = [];
      this.selecting = false;
      this.syncModal();
      return true;
    }
    if (this.activeMode === 'files' && this.canGoBack()) {
      this.goBackOneLevel();
      return true;
    }
    if (this.activeMode === 'favorites' && this.canGoBack()) {
      this.goBackOneLevel();
      return true;
    }
    return false;
  }

  /* ---------- 文件操作菜单（收藏 / 详情 / 共享 / 移动 / 复制 / 删除） ---------- */

  @Builder
  /** 文本输入弹窗内容（供 CustomDialogController 引用） */
  promptDialogBuilder() {
    TextPromptDialog({
      dialogTitle: this.promptTitle,
      placeholder: this.promptPlaceholder,
      confirmLabel: this.promptConfirm,
      initialValue: this.promptInitial,
      titleIcon: this.promptIcon,
      onCancel: (): void => {
        this.closePromptDialog();
      },
      onConfirm: (value: string): void => {
        this.confirmPromptDialog(value);
      }
    })
  }

  /** selectedFile 变化时同步详情 Sheet 可见性 */
  private onDetailSelectionChanged(): void {
    const open: boolean = this.selectedFile !== null;
    if (this.detailSheetVisible !== open) {
      this.detailSheetVisible = open;
    }
  }

  /** 聚合各意图布尔量到单一 Sheet 可见性/类型（互斥，按优先级取首个为真） */
  private onFilesSheetChanged(): void {
    let kind: string = '';
    if (this.fileFilterSheetVisible) {
      kind = 'filter';
    } else if (this.detailSheetVisible) {
      kind = 'detail';
    } else if (this.showActivity) {
      kind = 'activity';
    } else if (this.showShareChoice) {
      kind = 'share';
    }
    if (kind.length > 0) {
      if (this.filesSheetKind !== kind) {
        this.filesSheetKind = kind;
      }
      if (!this.filesSheetVisible) {
        this.filesSheetVisible = true;
      }
    } else if (this.filesSheetVisible) {
      this.filesSheetVisible = false;
    }
  }

  @Builder
  /** 文件详情 Sheet 内容 */
  FileDetailSheetBuilder() {
    if (this.selectedFile !== null) {
      FileDetailSheet({
        title: this.selectedTitle(),
        meta: this.selectedMeta(),
        badge: this.selectedBadge(),
        badgeColor: this.selectedBadgeColor(),
        isDir: this.selectedIsDir(),
        detailRows: this.folderDetailRows(),
        isFavorite: this.selectedIsFavorite(),
        canFavorite: this.activeMode !== 'trash' && !this.selectedIsDir(),
        canRename: this.activeMode === 'files' && this.selectedCanRename(),
        canDownload: this.activeMode !== 'trash' && this.selectedCanDownload(),
        canDelete: this.selectedCanDelete(),
        bottomInset: this.bottomInset,
        bottomOffset: this.bottomInset + 20,
        onClose: () => {
          this.selectedFile = null;
          this.syncModal();
        },
        onDownload: () => {
          this.downloadSelected();
        },
        onFavorite: () => {
          this.toggleFavorite();
        },
        onRename: () => {
          if (this.selectedFile !== null) {
            this.openRenamePrompt(this.selectedFile);
          }
        },
        onDelete: () => {
          this.confirmDelete();
        }
      })
    }
  }

  @Builder
  /** 共享系统 Sheet 内容 */
  ShareChoiceSheet() {
    ShareSheet({
      account: this.account,
      files: this.shareFiles,
      embedded: true,
      onClose: () => {
        this.closeShareChoice();
      },
      onChanged: () => {
        this.load();
      }
    })
  }

  /** 打开详情（文件夹会加载动态与共享信息） */
  private openDetail(file: CloudFile): void {
    this.closeActions();
    this.selectedFile = file;
    this.activityCount = -1;
    this.detailInnerShareCount = -1;
    this.detailLinkCount = -1;
    this.syncModal();
    if (file.isDir) {
      this.loadFolderActivity(file);
    }
    this.loadDetailShares(file);
  }

  /** 打开共享方式选择 */
  private openShareChoice(file: CloudFile): void {
    this.loadSharingPolicy();
    this.shareFiles = [file];
    this.showShareChoice = true;
    this.syncModal();
  }

  /** 关闭共享方式选择 */
  private closeShareChoice(): void {
    this.showShareChoice = false;
    this.shareFiles = [];
    this.syncModal();
  }

  private async openFolderActivity(file: CloudFile): Promise<void> {
    this.activityRequestSeq = this.activityRequestSeq + 1;
    const seq: number = this.activityRequestSeq;
    this.activityFile = file;
    this.folderActivities = [];
    this.activityError = '';
    this.activityLoading = true;
    this.showActivity = true;
    this.syncModal();
    try {
      const list: ActivityEntry[] = await CloudService.listFileActivity(this.account, file.fileId,
        file.isDir, file.path);
      if (seq !== this.activityRequestSeq || !this.showActivity) {
        return;
      }
      this.folderActivities = list;
    } catch (error) {
      if (seq !== this.activityRequestSeq || !this.showActivity) {
        return;
      }
      this.activityError = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
    } finally {
      if (seq === this.activityRequestSeq) {
        this.activityLoading = false;
      }
    }
  }

  /** 关闭文件夹动态弹层 */
  private closeActivity(): void {
    this.activityRequestSeq = this.activityRequestSeq + 1;
    this.showActivity = false;
    this.activityFile = null;
    this.folderActivities = [];
    this.activityError = '';
    this.activityLoading = false;
    this.syncModal();
    this.restoreRootFocus();
  }

  /** 动态弹窗头部条数文案 */
  private activityCountText(): string {
    if (this.activityLoading) {
      return Strings.text($r('app.string.activity_loading_short').id);
    }
    if (this.activityError.length > 0) {
      return '—';
    }
    return Strings.plural($r('app.plural.activity_item_count').id,
      this.folderActivities.length, [this.folderActivities.length]);
  }


  /** 关闭内置预览并清理缓存 */
  private closePreview(): void {
    if (this.previewDownloadControl !== null) {
      this.previewDownloadControl.cancel();
      this.previewDownloadControl = null;
    }
    this.showPreview = false;
    this.previewOpen = false;
    this.previewPath = '';
    this.previewTitle = '';
    this.previewMime = '';
    this.previewKind = FileKind.Generic;
    this.previewServerUrl = '';
    this.serverDocFile = null;
    this.previewFile = null;
    this.previewFavorite = false;
    this.previewImageIndex = -1;
    this.previewImageCount = 0;
    this.previewImageList = [];
    this.previewReady = false;
    this.previewItems = [];
    this.previewStartIndex = 0;
    this.syncModal();
  }

  /** 提交到根级全局预览宿主（单文件） */
  private openGlobalPreview(file: CloudFile): void {
    const request: PreviewRequest = new PreviewRequest();
    request.account = this.account;
    request.items = this.previewItems;
    request.startIndex = this.previewStartIndex;
    request.onClose = (): void => {
      this.closePreview();
    };
    request.onIndexChange = (index: number): void => {
      this.onPreviewIndexChange(index);
    };
    request.onServerFailed = (item: PreviewItem): void => {
      this.onServerDocFailed(item);
    };
    this.showPreview = true;
    this.previewOpen = true;
    this.syncModal();
    PreviewLauncher.open(request);
  }

  /** 同目录媒体（图片/视频/音频）预览项，保持当前可见排序 */
  private mediaPreviewItemsAround(file: CloudFile): PreviewItem[] {
    const parent: string = this.parentPathOf(file.path);
    const all: CloudFile[] = this.visibleItems();
    const items: PreviewItem[] = [];
    for (let index = 0; index < all.length; index++) {
      const item: CloudFile = all[index];
      if (item.isDir || this.parentPathOf(item.path) !== parent) {
        continue;
      }
      const kind: FileKind = fileKindOf(item.name, item.isDir, item.mimeType);
      if (kind !== FileKind.Image && kind !== FileKind.Video && kind !== FileKind.Audio) {
        continue;
      }
      items.push(makePreviewItemOf(item, '', '', ''));
    }
    return items;
  }

  /** 查找文件在预览项中的索引 */
  private indexOfPreviewFile(items: PreviewItem[], file: CloudFile): number {
    for (let index = 0; index < items.length; index++) {
      const candidate: CloudFile = items[index].file;
      if (candidate.hrefPath === file.hrefPath || candidate.path === file.path) {
        return index;
      }
    }
    return 0;
  }

  /** 打开同目录媒体预览（图片/视频/音频混排，可左右滑动） */
  private openMediaPreviewAround(file: CloudFile): void {
    let items: PreviewItem[] = this.mediaPreviewItemsAround(file);
    const kind: FileKind = fileKindOf(file.name, file.isDir, file.mimeType);
    if (items.length === 0) {
      items = [makePreviewItem(file, kind, '', '', '')];
    }
    const startIndex: number = this.indexOfPreviewFile(items, file);
    this.previewImageList = [];
    this.previewImageCount = items.length;
    this.previewImageIndex = startIndex;
    this.previewServerUrl = '';
    this.previewPath = '';
    this.previewTitle = file.name;
    this.previewMime = file.mimeType;
    this.previewKind = kind;
    this.previewFile = file;
    this.previewFavorite = file.favorite;
    this.previewReady = true;
    this.previewItems = items;
    this.previewStartIndex = startIndex;
    this.openGlobalPreview(file);
    this.maybeShowFavoritesScopeHint();
  }

  /** 收藏根目录首次提示滑动范围 */
  private maybeShowFavoritesScopeHint(): void {
    if (this.activeMode !== 'favorites' || this.favoritesPath.length > 0) {
      return;
    }
    const folders: Set<string> = new Set();
    for (let i = 0; i < this.previewImageList.length; i++) {
      folders.add(this.parentPathOf(this.previewImageList[i].path));
    }
    if (folders.size < 2) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    PreviewHintStore.shouldShowFavoritesScope(context).then((show: boolean) => {
      if (!show) {
        return;
      }
      this.toast(Strings.text($r('app.string.toast_slide_same_folder').id));
      PreviewHintStore.markFavoritesScopeShown(context);
    }).catch(() => {
      return;
    });
  }

  /** 预览关闭后同步状态 */
  private onPreviewCoverDisappear(): void {
    if (this.showPreview) {
      this.closePreview();
    } else {
      this.syncModal();
    }
  }

  /** 预览分页变化 */
  private onPreviewIndexChange(index: number): void {
    this.previewImageIndex = index;
    if (index < 0 || index >= this.previewItems.length) {
      return;
    }
    const file: CloudFile = this.previewItems[index].file;
    this.previewFile = file;
    this.previewTitle = file.name;
    this.previewMime = file.mimeType;
    this.previewKind = fileKindOf(file.name, file.isDir, file.mimeType);
    this.previewFavorite = file.favorite;
  }

  /** 预览层：详情（关闭预览后打开详情面板） */
  private onPreviewDetail(): void {
    const file: CloudFile | null = this.previewFile;
    if (file === null) {
      return;
    }
    this.closePreview();
    this.openDetail(file);
  }

  /** 预览层：收藏/取消收藏（保持预览打开） */
  private async onPreviewFavorite(): Promise<void> {
    const file: CloudFile | null = this.previewFile;
    if (file === null) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await FavoriteService.setFavorite(acc, file.path, !file.favorite);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.updateFavorite(AccountStore.accountId(acc), file.path, !file.favorite);
      } catch (cacheError) {
        // 缓存更新失败由下一次同步纠正
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      file.favorite = !file.favorite;
      this.previewFavorite = file.favorite;
      this.toast(Strings.text($r('app.string.toast_favorite_added').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_favorite').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 加载内部共享与外部链接数量 */
  private async loadDetailShares(file: CloudFile): Promise<void> {
    try {
      const innerShares: FileShare[] = await CloudService.listFileShares(this.account, file.path);
      this.detailInnerShareCount = innerShares.length;
    } catch (error) {
      this.detailInnerShareCount = 0;
    }
    try {
      const links: LinkShare[] = await CloudService.listLinkShares(this.account, file.path);
      this.detailLinkCount = links.length;
    } catch (error) {
      this.detailLinkCount = 0;
    }
  }

  /** 加载文件夹动态条数 */
  private async loadFolderActivity(file: CloudFile): Promise<void> {
    try {
      const count: number = await CloudService.countFileActivity(this.account, file.fileId,
        file.isDir, file.path);
      this.activityCount = count;
    } catch (error) {
      this.activityCount = 0;
    }
  }

  /** 当前详情目标是否为文件夹 */
  private selectedIsDir(): boolean {
    return this.selectedFile !== null && this.selectedFile.isDir;
  }

  /** 文件夹详情信息行：所有者、大小、个数、动态、共享情况 */
  private folderDetailRows(): DetailInfoRow[] {
    const rows: DetailInfoRow[] = [];
    const file: CloudFile | null = this.selectedFile;
    if (file === null) {
      return rows;
    }
    if (!file.isDir) {
      rows.push({ label: $r('app.string.label_type'), value: Strings.text($r('app.string.value_file').id) });
      return rows;
    }
    rows.push({ label: $r('app.string.label_owner'), value: this.ownerText(file) });
    rows.push({ label: $r('app.string.label_type'), value: Strings.text($r('app.string.value_folder').id) });
    rows.push({ label: $r('app.string.label_location'), value: '/' + file.path });
    rows.push({ label: $r('app.string.label_size'), value: file.size > 0 ? formatBytes(file.size) : '—' });
    rows.push({ label: $r('app.string.label_activity'), value: this.activityCount < 0
      ? Strings.text($r('app.string.value_loading').id)
      : Strings.plural($r('app.plural.activity_item_count').id, this.activityCount, [this.activityCount]) });
    rows.push({ label: $r('app.string.label_share'), value: this.detailShareText(file) });
    return rows;
  }

  /** 共享情况文字（内部共享 + 外部链接） */
  private detailShareText(file: CloudFile): string {
    if (this.detailInnerShareCount < 0 || this.detailLinkCount < 0) {
      return Strings.text($r('app.string.value_loading').id);
    }
    if (this.detailInnerShareCount === 0 && this.detailLinkCount === 0) {
      return Strings.text($r('app.string.value_not_shared').id);
    }
    const inner: string = this.detailInnerShareCount > 0
      ? Strings.text($r('app.string.share_inner').id, [this.detailInnerShareCount]) : '';
    const outer: string = this.detailLinkCount > 0
      ? Strings.text($r('app.string.share_outer').id, [this.detailLinkCount]) : '';
    if (inner.length > 0 && outer.length > 0) {
      return `${inner} · ${outer}`;
    }
    return inner.length > 0 ? inner : outer;
  }

  /** 所有者文字 */
  private ownerText(file: CloudFile): string {
    if (file.ownerDisplayName.length > 0) {
      return file.ownerDisplayName;
    }
    return file.ownerId.length > 0 ? file.ownerId : Strings.text($r('app.string.value_unknown').id);
  }

  /** 共享情况文字 */
  private shareText(file: CloudFile): string {
    if (file.shareTypes.length === 0) {
      return Strings.text($r('app.string.value_not_shared').id);
    }
    const parts: string[] = [];
    const types: string[] = file.shareTypes.split(',');
    for (let index = 0; index < types.length; index++) {
      const type: string = types[index].trim();
      if (type === '0') {
        parts.push(Strings.text($r('app.string.share_users').id));
      } else if (type === '1') {
        parts.push(Strings.text($r('app.string.share_groups').id));
      } else if (type === '3') {
        parts.push(Strings.text($r('app.string.share_public_link').id));
      } else if (type === '4') {
        parts.push(Strings.text($r('app.string.share_email').id));
      } else if (type === '6') {
        parts.push(Strings.text($r('app.string.share_federated').id));
      } else if (type === '10') {
        parts.push(Strings.text($r('app.string.share_rooms').id));
      }
    }
    return parts.length > 0 ? Formatters.list(parts) : Strings.text($r('app.string.value_shared').id);
  }
  /** 关闭操作菜单：清空当前操作目标 */
  private closeActions(): void {
    this.actionFile = null;
    this.syncModal();
  }

  /** 生成某文件的二点菜单项（统一动作目录） */
  private actionEntriesFor(file: CloudFile): SelectionMenuItemSpec[] {
    const entries: SelectionMenuItemSpec[] = [];
    if (this.activeMode === 'trash') {
      entries.push(buildItemAction(ItemActionKey.RESTORE,
        Strings.text($r('app.string.action_restore').id)));
      entries.push(buildItemAction(ItemActionKey.DELETE,
        Strings.text($r('app.string.common_delete').id), true, true));
      return orderItemActions(entries);
    }
    const availability: ActionAvailability = availabilityOfFile(file, this.account,
      this.sharingEnabled, this.reshareEnabled);
    entries.push(buildItemAction(ItemActionKey.FAVORITE,
      file.favorite
        ? Strings.text($r('app.string.action_unfavorite').id)
        : Strings.text($r('app.string.action_add_favorite').id),
      availability.favorite, false, file.favorite));
    entries.push(buildItemAction(ItemActionKey.ACTIVITY,
      Strings.text($r('app.string.activity_title').id), availability.activity));
    entries.push(buildItemAction(ItemActionKey.SHARE,
      Strings.text($r('app.string.action_share').id), availability.share));
    entries.push(buildItemAction(ItemActionKey.RENAME,
      Strings.text($r('app.string.action_rename').id), availability.rename));
    entries.push(buildItemAction(ItemActionKey.DOWNLOAD,
      Strings.text($r('app.string.action_download').id), availability.download));
    entries.push(buildItemAction(ItemActionKey.MOVE,
      Strings.text($r('app.string.action_move').id), availability.move));
    entries.push(buildItemAction(ItemActionKey.COPY,
      Strings.text($r('app.string.action_copy').id), availability.copy));
    entries.push(buildItemAction(ItemActionKey.DELETE,
      Strings.text($r('app.string.common_delete').id), availability.delete, true));
    return orderItemActions(entries);
  }

  /** 二点菜单动作分发：设置当前目标后复用既有处理 */
  private onItemMenuAction(file: CloudFile, key: string): void {
    PermissionDiagnostics.record('files', file.path, file.permissions, file.ownerId,
      file.mountType, file.isDir, this.sharingEnabled, this.reshareEnabled);
    this.actionFile = file;
    this.handleAction(key);
  }

  /** 分发菜单动作 */
  private handleAction(key: string): void {
    const file: CloudFile | null = this.actionFile;
    if (file === null) {
      return;
    }
    if (key === 'restore') {
      this.closeActions();
      setTimeout(() => {
        this.restoreItem(file);
      }, 120);
      return;
    }
    if (key === 'favorite') {
      this.toggleFavoriteItem(file);
    } else if (key === 'detail') {
      this.openDetail(file);
    } else if (key === 'activity') {
      this.closeActions();
      this.openFolderActivity(file);
    } else if (key === 'rename') {
      this.openRenamePrompt(file);
    } else if (key === 'share') {
      this.closeActions();
      this.openShareChoice(file);
    } else if (key === 'download') {
      this.closeActions();
      this.downloadItems([file.isDir ? DownloadService.folderZipItem(file) : DownloadService.fileItem(file)]);
    } else if (key === 'move') {
      this.openMovePicker('move');
    } else if (key === 'copy') {
      this.openMovePicker('copy');
    } else if (key === 'delete') {
      this.closeActions();
      setTimeout(() => {
        this.confirmRemove(file);
      }, 120);
    }
  }

  /** 还原回收站条目 */
  private async restoreItem(file: CloudFile): Promise<void> {
    if (this.busy) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      const restoredPath: string = await CloudService.restoreTrashItem(acc, file);
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(restoredPath.length > 0
      ? Strings.text($r('app.string.toast_restored_to').id, [restoredPath]) : Strings.text($r('app.string.toast_restored').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_restore').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 打开移动/复制目标目录选择器 */
  private openMovePicker(action: string): void {
    this.pathAction = action;
    this.showPathDialog = true;
    this.syncModal();
  }

  /** 目标目录确认：校验后进入同名冲突流程 */
  private onMoveTargetSelected(target: string): void {
    const file: CloudFile | null = this.actionFile;
    if (file === null) {
      this.closeMovePicker();
      return;
    }
    if (target === this.parentPathOf(file.path)) {
      this.toast(Strings.text($r('app.string.transfer_hint_same').id));
      return;
    }
    if (file.isDir && (target === file.path || target.startsWith(file.path + '/'))) {
      this.toast(Strings.text($r('app.string.transfer_hint_child').id));
      return;
    }
    const toPath: string = target.length > 0 ? `${target}/${file.name}` : file.name;
    if (toPath === file.path) {
      this.toast(Strings.text($r('app.string.toast_target_same').id));
      return;
    }
    this.showPathDialog = false;
    this.syncModal();
    this.checkTransferConflict(file, target, toPath);
  }

  /** 检查同名冲突并显示处理选项 */
  private async checkTransferConflict(file: CloudFile, target: string, toPath: string): Promise<void> {
    let exists: boolean = false;
    try {
      exists = await CloudService.exists(this.account, toPath);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_check_target').id);
      this.syncModal();
      return;
    }
    if (!exists) {
      await this.executeTransfer(toPath, false);
      return;
    }
    this.transferConflictToPath = toPath;
    this.transferConflictFolder = target;
    this.showTransferConflict = true;
    this.syncModal();
    this.showTransferConflictDialog();
  }

  /** 系统原生同名冲突处理框 */
  private showTransferConflictDialog(): void {
    const buttons: AlertDialogButtonOptions[] = [];
    buttons.push({
      value: $r('app.string.action_auto_rename'),
      fontColor: AppTheme.accent,
      action: (): void => {
        this.chooseTransferAutoRename();
      }
    });
    const file: CloudFile | null = this.actionFile;
    if (file === null || !file.isDir) {
      buttons.push({
        value: $r('app.string.action_overwrite'),
        fontColor: AppTheme.danger,
        action: (): void => {
          this.chooseTransferOverwrite();
        }
      });
    }
    buttons.push({
      value: $r('app.string.action_cancel_action'),
      fontColor: AppTheme.textSecondary,
      action: (): void => {
        this.cancelTransferConflict();
      }
    });
    this.getUIContext().showAlertDialog({
      title: $r('app.string.dialog_conflict_title'),
      message: $r('app.string.dialog_conflict_message'),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      buttons: buttons,
      cancel: (): void => {
        this.cancelTransferConflict();
      }
    });
  }

  /** 自动重命名后移动/复制 */
  private async transferWithUniqueName(target: string, file: CloudFile): Promise<void> {
    try {
      const unique: string = await CloudService.uniqueTargetPath(this.account, target, file.name, file.isDir);
      await this.executeTransfer(unique, false);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_target_name').id);
    }
  }

  /** 冲突弹窗：自动重命名 */
  private chooseTransferAutoRename(): void {
    const file: CloudFile | null = this.actionFile;
    const folder: string = this.transferConflictFolder;
    this.showTransferConflict = false;
    this.transferConflictToPath = '';
    this.transferConflictFolder = '';
    this.syncModal();
    if (file !== null) {
      this.transferWithUniqueName(folder, file);
    }
  }

  /** 冲突弹窗：覆盖文件（目录不允许覆盖） */
  private chooseTransferOverwrite(): void {
    if (this.actionFile !== null && this.actionFile.isDir) {
      this.toast(Strings.text($r('app.string.toast_folder_no_overwrite').id));
      return;
    }
    const toPath: string = this.transferConflictToPath;
    this.showTransferConflict = false;
    this.transferConflictToPath = '';
    this.transferConflictFolder = '';
    this.syncModal();
    this.executeTransfer(toPath, true);
  }

  /** 冲突弹窗：取消操作 */
  private cancelTransferConflict(): void {
    this.showTransferConflict = false;
    this.transferConflictToPath = '';
    this.transferConflictFolder = '';
    this.syncModal();
  }

  /** 计算父目录路径 */
  private parentPathOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index >= 0 ? path.substring(0, index) : '';
  }

  /* ---------- 多选与批量操作 ---------- */

  /** 判断路径是否已选中 */
  private isSelected(path: string): boolean {
    return this.selectedPaths.indexOf(path) >= 0;
  }

  /** 进入空选择模式（标题栏多选按钮） */
  private enterSelectionMode(): void {
    if (this.activeMode !== 'files' && this.activeMode !== 'favorites') {
      return;
    }
    this.selecting = true;
    this.selectedPaths = [];
    this.selectedFile = null;
    this.syncModal();
  }

  /** 进入选择模式并选中指定项 */
  private enterSelection(file: CloudFile): void {
    if (this.activeMode !== 'files' && this.activeMode !== 'favorites') {
      return;
    }
    this.selecting = true;
    this.selectedPaths = [file.path];
    this.lastAnchorPath = file.path;
    this.syncModal();
  }

  /** 退出选择模式 */
  private exitSelection(): void {
    this.selecting = false;
    this.selectedPaths = [];
    this.batchMoveVisible = false;
    this.syncModal();
  }

  /** 切换单项选择 */
  private toggleSelection(file: CloudFile): void {
    const paths: string[] = this.selectedPaths.slice(0);
    const index: number = paths.indexOf(file.path);
    if (index >= 0) {
      paths.splice(index, 1);
    } else {
      paths.push(file.path);
    }
    this.selectedPaths = paths;
    if (paths.length === 0) {
      this.selecting = false;
    }
    this.syncModal();
  }

  /** 点击文件行：选择态切换选择，否则打开 */
  private onFileTap(file: CloudFile): void {
    if (this.activeMode === 'trash') {
      return;
    }
    if (this.selecting) {
      this.toggleSelection(file);
      this.lastAnchorPath = file.path;
      return;
    }
    this.openItem(file);
  }

  /** Ctrl/Shift 点击：切换或范围多选（PC 键鼠） */
  private onFileModifierTap(file: CloudFile, ctrl: boolean, shift: boolean): boolean {
    if (this.activeMode !== 'files' && this.activeMode !== 'favorites') {
      return false;
    }
    if (shift) {
      this.selectRangeTo(file);
      return true;
    }
    if (ctrl) {
      if (!this.selecting) {
        this.selecting = true;
        this.selectedPaths = [];
      }
      this.toggleSelection(file);
      this.lastAnchorPath = file.path;
      this.syncModal();
      return true;
    }
    return false;
  }

  /** 记录被拖拽文件 */
  private beginDragItem(file: CloudFile): void {
    if (this.activeMode === 'trash') {
      return;
    }
    this.draggingSourcePath = file.path;
  }

  /** 拖拽释放到文件夹：移动到该文件夹 */
  private dropIntoFolder(folder: CloudFile): void {
    if (this.activeMode === 'trash') {
      return;
    }
    const from: string = this.draggingSourcePath;
    this.draggingSourcePath = '';
    if (from.length === 0 || !folder.isDir) {
      return;
    }
    if (from === folder.path || folder.path.indexOf(from + '/') === 0) {
      return;
    }
    const source: CloudFile | null = this.findByPath(from);
    if (source !== null &&
      !availabilityOfFile(source, this.account, this.sharingEnabled, this.reshareEnabled).move) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    const canDrop: boolean = source === null
      ? canCreateAny(folder.permissions)
      : (source.isDir ? canCreateFolder(folder.permissions) : canCreateFile(folder.permissions));
    if (!canDrop) {
      this.toast(Strings.text($r('app.string.folder_no_write_permission').id));
      return;
    }
    const name: string = from.substring(from.lastIndexOf('/') + 1);
    this.moveItemToFolder(from, folder.path + '/' + name);
  }

  /** 执行移动并刷新当前目录；目标同名时自动编号，绝不覆盖 */
  private async moveItemToFolder(from: string, to: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const slash: number = to.lastIndexOf('/');
      const folder: string = slash >= 0 ? to.substring(0, slash) : '';
      const name: string = slash >= 0 ? to.substring(slash + 1) : to;
      const fromName: string = from.substring(from.lastIndexOf('/') + 1);
      const sourceIsDir: boolean = this.isDirPath(from);
      const fromParent: string = from.lastIndexOf('/') > 0
        ? from.substring(0, from.lastIndexOf('/')) : '';
      if (folder === fromParent) {
        this.toast(Strings.text($r('app.string.toast_already_in_dir').id));
        return;
      }
      const destination: string = await CloudService.uniqueTargetPath(this.account, folder,
        fromName.length > 0 ? fromName : name, sourceIsDir);
      await CloudService.moveItem(this.account, from, destination, false);
      this.toast(destination === to ? Strings.text($r('app.string.toast_moved').id) : Strings.text($r('app.string.toast_moved_renamed').id));
      await this.load();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_move').id);
    } finally {
      this.busy = false;
    }
  }

  /** 当前列表中该路径是否为目录 */
  private isDirPath(path: string): boolean {
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].path === path) {
        return this.items[index].isDir;
      }
    }
    return false;
  }

  /** 从上次锚点到当前项做范围选择 */
  private selectRangeTo(file: CloudFile): void {
    const visible: CloudFile[] = this.visibleItems();
    let anchor: string = this.lastAnchorPath;
    if (anchor.length === 0) {
      anchor = file.path;
    }
    let anchorIndex: number = -1;
    let targetIndex: number = -1;
    for (let i = 0; i < visible.length; i++) {
      if (visible[i].path === anchor) {
        anchorIndex = i;
      }
      if (visible[i].path === file.path) {
        targetIndex = i;
      }
    }
    if (anchorIndex < 0 || targetIndex < 0) {
      this.lastAnchorPath = file.path;
      return;
    }
    const lo: number = Math.min(anchorIndex, targetIndex);
    const hi: number = Math.max(anchorIndex, targetIndex);
    const next: string[] = [];
    for (let i = lo; i <= hi; i++) {
      next.push(visible[i].path);
    }
    this.selectedPaths = next;
    this.selecting = next.length > 0;
    this.syncModal();
  }

  /** 长按文件行：进入选择或切换 */
  private onFileLongPress(file: CloudFile): void {
    if (this.activeMode !== 'files' && this.activeMode !== 'favorites') {
      return;
    }
    if (!this.selecting) {
      this.enterSelection(file);
    } else {
      this.toggleSelection(file);
    }
  }

  /** 已选文件列表 */
  private selectedFiles(): CloudFile[] {
    const result: CloudFile[] = [];
    for (let i = 0; i < this.items.length; i++) {
      if (this.isSelected(this.items[i].path)) {
        result.push(this.items[i]);
      }
    }
    return result;
  }

  /** 当前可见且可选择的项目数 */
  private allSelectablePaths(): string[] {
    const result: string[] = [];
    const visible: CloudFile[] = this.visibleItems();
    for (let i = 0; i < visible.length; i++) {
      result.push(visible[i].path);
    }
    return result;
  }

  /** 全选/取消全选 */
  private toggleSelectAll(): void {
    if (this.busy) {
      return;
    }
    if (this.selectedPaths.length === this.allSelectablePaths().length &&
      this.selectedPaths.length > 0) {
      this.selectedPaths = [];
      this.selecting = false;
    } else {
      this.selectedPaths = this.allSelectablePaths();
      this.selecting = true;
    }
    this.syncModal();
  }

  /** 当前是否已全选 */
  private allSelected(): boolean {
    const total: number = this.allSelectablePaths().length;
    return total > 0 && this.selectedPaths.length === total;
  }

  /** 清理当前可见列表中已不存在的选择，并退出空选择态 */
  private pruneSelection(): void {
    // 详情面板指向的文件已不在当前可见列表（被删除/筛选隐藏）时关闭详情
    if (this.selectedFile !== null && !this.searchActive && !this.searchSubmitted) {
      let found: boolean = false;
      const visible: CloudFile[] = this.visibleItems();
      for (let index = 0; index < visible.length; index++) {
        if (visible[index].path === this.selectedFile.path) {
          found = true;
          break;
        }
      }
      if (!found) {
        this.selectedFile = null;
        this.syncModal();
      }
    }
    if (!this.selecting) {
      return;
    }
    const available: string[] = this.allSelectablePaths();
    const next: string[] = [];
    for (let index = 0; index < this.selectedPaths.length; index++) {
      if (available.indexOf(this.selectedPaths[index]) >= 0) {
        next.push(this.selectedPaths[index]);
      }
    }
    if (next.length !== this.selectedPaths.length) {
      this.selectedPaths = next;
    }
    if (next.length === 0) {
      this.selecting = false;
        this.batchMoveVisible = false;
      this.syncModal();
    }
  }

  /** 选择态四点菜单项：统一顺序 收藏 → 下载 → 移动 → 复制 → 删除 */
  private selectionMenuItems(): SelectionMenuItemSpec[] {
    const files: CloudFile[] = this.selectedFiles();
    const list: ActionAvailability[] = [];
    let allFavorite: boolean = files.length > 0;
    for (let index = 0; index < files.length; index++) {
      const file: CloudFile = files[index];
      if (!file.favorite) {
        allFavorite = false;
      }
      list.push(availabilityOfFile(file, this.account, this.sharingEnabled, this.reshareEnabled));
    }
    const availability: ActionAvailability = allAvailability(list);
    const enabled: boolean = files.length > 0 && !this.busy;
    return [
      {
        key: 'favorite',
        label: (this.activeMode === 'favorites' || allFavorite)
          ? Strings.text($r('app.string.action_unfavorite').id) : Strings.text($r('app.string.action_add_favorite').id),
        icon: $r('sys.symbol.star'),
        danger: false,
        enabled: enabled
      },
      {
        key: 'download',
        label: Strings.text($r('app.string.action_download').id),
        icon: $r('sys.symbol.arrow_down_to_line'),
        danger: false,
        enabled: enabled && availability.download
      },
      {
        key: 'move',
        label: Strings.text($r('app.string.action_move').id),
        icon: $r('app.media.ic_move'),
        imageIcon: true,
        danger: false,
        enabled: enabled && availability.move
      },
      {
        key: 'copy',
        label: Strings.text($r('app.string.action_copy').id),
        icon: $r('app.media.ic_copy'),
        imageIcon: true,
        danger: false,
        enabled: enabled && availability.copy
      },
      {
        key: 'delete',
        label: Strings.text($r('app.string.common_delete').id),
        icon: $r('sys.symbol.trash'),
        danger: true,
        enabled: enabled && availability.delete
      }
    ];
  }

  /** 当前选择是否全部可删除 */
  private selectionCanDelete(): boolean {
    if (this.activeMode === 'trash') {
      return true;
    }
    const files: CloudFile[] = this.selectedFiles();
    const list: ActionAvailability[] = [];
    for (let index = 0; index < files.length; index++) {
      list.push(availabilityOfFile(files[index], this.account, this.sharingEnabled, this.reshareEnabled));
    }
    return allAvailability(list).delete;
  }

  /** 批量移动/复制是否包含文件 */
  private batchNeedsFileCreate(): boolean {
    const files: CloudFile[] = this.selectedFiles();
    for (let index = 0; index < files.length; index++) {
      if (!files[index].isDir) {
        return true;
      }
    }
    return false;
  }

  /** 批量移动/复制是否包含文件夹 */
  private batchNeedsFolderCreate(): boolean {
    const files: CloudFile[] = this.selectedFiles();
    for (let index = 0; index < files.length; index++) {
      if (files[index].isDir) {
        return true;
      }
    }
    return false;
  }

  /** 处理选择态菜单 */
  private onSelectionAction(key: string): void {
    if (this.busy) {
      return;
    }
    if (key === 'download') {
      this.downloadSelection();
    } else if (key === 'move') {
      this.openBatchTransfer('move');
    } else if (key === 'copy') {
      this.openBatchTransfer('copy');
    } else if (key === 'favorite') {
      this.setSelectionFavorite();
    } else if (key === 'delete') {
      this.confirmBatchDelete();
    }
  }

  /** 批量下载选中项目；文件夹打包 ZIP */
  private async downloadSelection(): Promise<void> {
    const files: CloudFile[] = this.selectedFiles();
    if (files.length === 0) {
      return;
    }
    const items: DownloadItem[] = [];
    for (let index = 0; index < files.length; index++) {
      items.push(files[index].isDir
        ? DownloadService.folderZipItem(files[index])
        : DownloadService.fileItem(files[index]));
    }
    await this.downloadItems(items);
  }

  /** 批量设置收藏状态 */
  private async setSelectionFavorite(): Promise<void> {
    const files: CloudFile[] = this.selectedFiles();
    if (files.length === 0) {
      return;
    }
    let allFavorite: boolean = true;
    for (let index = 0; index < files.length; index++) {
      if (!files[index].favorite) {
        allFavorite = false;
        break;
      }
    }
    const next: boolean = !allFavorite;
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    const accountKey: string = AccountStore.accountId(acc);
    this.busy = true;
    try {
      const paths: string[] = [];
      for (let index = 0; index < files.length; index++) {
        paths.push(files[index].path);
      }
      const result: FavoriteBatchResult = await FavoriteService.setFavorites(acc, paths, next);
      for (let index = 0; index < files.length; index++) {
        if (result.succeeded.indexOf(files[index].path) >= 0) {
          files[index].favorite = next;
          try {
            await MetadataRepository.updateFavorite(accountKey, files[index].path, next);
          } catch (cacheError) {
            // 缓存更新失败由下一次同步纠正
          }
        }
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      if (result.failed > 0) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.favorite_batch_partial').id,
          [result.done, result.failed]);
      } else {
        UiFeedback.toast(this.getUIContext(),
          next ? $r('app.string.toast_favorite_added').id : $r('app.string.toast_favorite_removed').id);
      }
      this.exitSelection();
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_favorite').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 打开批量移动/复制目录选择 */
  private openBatchTransfer(action: string): void {
    if (this.selectedPaths.length === 0) {
      return;
    }
    this.batchTransferAction = action;
    this.batchMoveVisible = true;
    this.syncModal();
  }

  /** 执行批量移动或复制 */
  private async performBatchTransfer(target: string): Promise<void> {
    const files: CloudFile[] = this.selectedFiles();
    this.batchMoveVisible = false;
    if (files.length === 0) {
      this.syncModal();
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const moving: boolean = this.batchTransferAction === 'move';
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    this.busy = true;
    this.downloadPercent = 0;
    let done: number = 0;
    let failed: number = 0;
    for (let i = 0; i < files.length; i++) {
      if (epoch !== this.switchEpoch) {
        break;
      }
      const file: CloudFile = files[i];
      this.downloadLabel = `${i + 1}/${files.length} · ${file.name}`;
      this.downloadPercent = Math.floor(i * 100 / files.length);
      if (moving && file.isDir && (target === file.path || target.startsWith(file.path + '/'))) {
        failed = failed + 1;
        continue;
      }
      try {
        const directDest: string = target.length > 0 ? `${target}/${file.name}` : file.name;
        if (moving && directDest === file.path) {
          continue;
        }
        const dest: string = await CloudService.uniqueTargetPath(acc, target, file.name, file.isDir);
        if (moving) {
          await CloudService.moveItem(acc, file.path, dest);
          try {
            await MetadataRepository.movePathTree(AccountStore.accountId(acc), file.path, dest);
          } catch (cacheError) {
            // 由下一次目录同步纠正
          }
        } else {
          await CloudService.copyItem(acc, file.path, dest);
        }
        done = done + 1;
      } catch (error) {
        failed = failed + 1;
      }
    }
    if (epoch !== this.switchEpoch) {
      this.busy = false;
      this.downloadPercent = -1;
      this.downloadLabel = '';
      return;
    }
    this.downloadPercent = 100;
    this.busy = false;
    this.downloadPercent = -1;
    this.downloadLabel = '';
    const doneResId: number = moving
      ? $r('app.plural.transfer_moved_done').id : $r('app.plural.transfer_copied_done').id;
    const partialResId: number = moving
      ? $r('app.string.transfer_moved_partial').id : $r('app.string.transfer_copied_partial').id;
    this.toast(failed === 0
      ? Strings.plural(doneResId, done, [done])
      : Strings.text(partialResId, [done, failed]));
    this.exitSelection();
    await this.load();
  }

  /** 批量删除确认 */
  private confirmBatchDelete(): void {
    if (this.selectedPaths.length === 0) {
      return;
    }
    const count: number = this.selectedPaths.length;
    UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_delete_batch_title'),
      message: Strings.plural($r('app.plural.dialog_delete_batch_message').id, count, [count]),
      confirmText: $r('app.string.common_delete'),
      danger: true
    }, (): void => {
      this.deleteBatch();
    });
  }

  /** 执行批量删除 */
  private async deleteBatch(): Promise<void> {
    const files: CloudFile[] = this.selectedFiles();
    if (files.length === 0) {
      return;
    }
    this.busy = true;
    this.downloadPercent = 0;
    let done: number = 0;
    let failed: number = 0;
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    for (let i = 0; i < files.length; i++) {
      if (epoch !== this.switchEpoch) {
        break;
      }
      this.downloadLabel = `${i + 1}/${files.length} · ${files[i].name}`;
      this.downloadPercent = Math.floor(i * 100 / files.length);
      try {
        await CloudService.removeItem(acc, files[i]);
        try {
          await MetadataRepository.deletePathTree(AccountStore.accountId(acc), files[i].path);
        } catch (cacheError) {
          // 由下一次目录同步纠正
        }
        done = done + 1;
      } catch (error) {
        failed = failed + 1;
      }
    }
    if (epoch !== this.switchEpoch) {
      this.busy = false;
      this.downloadPercent = -1;
      this.downloadLabel = '';
      return;
    }
    this.downloadPercent = 100;
    this.busy = false;
    this.downloadPercent = -1;
    this.downloadLabel = '';
    this.toast(failed === 0
      ? Strings.plural($r('app.plural.toast_deleted_count').id, done, [done]) : Strings.text($r('app.string.toast_delete_partial').id, [done, failed]));
    this.exitSelection();
    await this.load();
  }


  /* ---------- 上传（文件 / 文件夹） ---------- */

  /** 从 URI 推断文件名 */
  private fileNameOfUri(uri: string): string {
    let value: string = uri;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    let name: string = value.substring(value.lastIndexOf('/') + 1);
    try {
      name = decodeURIComponent(name);
    } catch (decodeError) {
      return value.substring(value.lastIndexOf('/') + 1);
    }
    return name;
  }

  /** 读取 URI 指向文件的全部字节（循环读满，防止短读导致上传损坏） */
  private readBytesOfUri(uri: string): ArrayBuffer {
    const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      if (size > 0) {
        const buffer = new ArrayBuffer(size);
        const target = new Uint8Array(buffer);
        let total = 0;
        while (total < size) {
          const remaining = size - total;
          const temp = new ArrayBuffer(remaining);
          const got = fileIo.readSync(file.fd, temp, { offset: total, length: remaining });
          if (got <= 0) {
            break;
          }
          target.set(new Uint8Array(temp, 0, got), total);
          total += got;
        }
        if (total !== size) {
          throw new Error(`Incomplete read ${total}/${size}`);
        }
        return buffer;
      }
      // 大小未知：按块读到 EOF
      const step = 256 * 1024;
      const parts: Uint8Array[] = [];
      let total = 0;
      while (true) {
        const temp = new ArrayBuffer(step);
        const got = fileIo.readSync(file.fd, temp, { offset: total, length: step });
        if (got <= 0) {
          break;
        }
        parts.push(new Uint8Array(temp, 0, got));
        total += got;
        if (got < step) {
          break;
        }
      }
      const out = new Uint8Array(total);
      let cursor = 0;
      for (let index = 0; index < parts.length; index++) {
        out.set(parts[index], cursor);
        cursor += parts[index].length;
      }
      return out.buffer;
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 使用系统选择器选择文件或文件夹并直接上传 */
  /** 选择本地文件（多选）上传 */
  private async pickAndUploadFiles(targetDir: string): Promise<void> {
    if (!this.currentFolderCanCreateFile()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    await this.pickAndUpload(targetDir, picker.DocumentSelectMode.FILE, 10);
  }

  /** 选择本地文件夹（单选）上传 */
  private async pickAndUploadFolder(targetDir: string): Promise<void> {
    if (!this.currentFolderCanCreateFile() || !this.currentFolderCanCreateFolder()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    await this.pickAndUpload(targetDir, picker.DocumentSelectMode.FOLDER, 1, true);
  }

  /** 打开系统选择器并上传选中项；forceDirectory 用于 FOLDER 模式明确按目录处理 */
  private async pickAndUpload(targetDir: string, mode: picker.DocumentSelectMode,
    maxSelectNumber: number, forceDirectory: boolean = false): Promise<void> {
    const pickerStart: number = Date.now();
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const options = new picker.DocumentSelectOptions();
      options.selectMode = mode;
      options.maxSelectNumber = maxSelectNumber;
      const uris: string[] = await new picker.DocumentViewPicker(context).select(options);
      TransferPerf.log('upload_picker',
        `kind=${mode} items=${uris.length} ms=${Date.now() - pickerStart}`);
      if (uris.length === 0) {
        return;
      }
      await this.runUploadTo(targetDir, uris, forceDirectory);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_select_files').id);
    }
  }

  /** 判断选中项是否为文件夹：先试 URI，失败再按 FileUri.path 回退 */
  private isDirectoryUri(uri: string): boolean {
    try {
      return fileIo.statSync(uri).isDirectory();
    } catch (uriError) {
      // 继续尝试路径
    }
    try {
      const path: string = new fileUri.FileUri(uri).path;
      if (path.length > 0) {
        return fileIo.statSync(path).isDirectory();
      }
    } catch (pathError) {
      // 无法判断
    }
    return false;
  }

  /** 从拖拽数据提取文件 URI（PC 从资源管理器拖入） */
  private dropUris(data: unifiedDataChannel.UnifiedData): string[] {
    const uris: string[] = [];
    const records: unifiedDataChannel.UnifiedRecord[] = data.getRecords();
    for (let i = 0; i < records.length; i++) {
      const record = records[i];
      if (record instanceof unifiedDataChannel.File) {
        const uri: string = record.uri;
        if (uri.length > 0) {
          uris.push(uri);
        }
      }
    }
    return uris;
  }

  /** 扫描并上传指定 URI 列表；forceDirectory 表示按文件夹处理 */
  private async runUploadTo(dirPath: string, uris: string[], forceDirectory: boolean = false): Promise<void> {
    if (uris.length === 0) {
      return;
    }
    if (!this.currentFolderCanCreateFile()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    let hasDirectory: boolean = forceDirectory;
    if (!hasDirectory) {
      for (let index = 0; index < uris.length; index++) {
        if (this.isDirectoryUri(uris[index])) {
          hasDirectory = true;
          break;
        }
      }
    }
    if (hasDirectory && !this.currentFolderCanCreateFolder()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const control: UploadControl = new UploadControl();
    this.uploadControl = control;
    this.busy = true;
    this.downloadCanCancel = false;
    this.downloadIndeterminate = true;
    this.downloadPercent = -1;
    this.downloadLabel = Strings.text($r('app.string.label_scanning').id);
    const scanStart: number = Date.now();
    try {
      const plan: UploadPlan = { dirs: [], files: [], totalBytes: 0 };
      let scanFailed: boolean = false;
      let scanEntries: number = 0;
      let scanChildFailed: number = 0;
      let scanUsedPath: boolean = false;
      let scanFirstError: string = '';
      let scanLimitReached: boolean = false;
      let scanCanceled: boolean = false;
      // 扫描阶段也允许取消（cancelDownload 会取消 uploadControl）
      this.downloadCanCancel = true;
      for (let index = 0; index < uris.length; index++) {
        const name: string = this.fileNameOfUri(uris[index]);
        const remoteRoot: string = dirPath.length > 0 ? dirPath + '/' + name : name;
        if (forceDirectory || this.isDirectoryUri(uris[index])) {
          try {
            const diag: UploadScanDiag = await this.scanUploadDirectory(uris[index], '', remoteRoot,
              plan, 0, control);
            scanEntries = scanEntries + diag.entries;
            scanChildFailed = scanChildFailed + diag.failed;
            scanUsedPath = scanUsedPath || diag.usedPath;
            scanLimitReached = scanLimitReached || diag.limitReached;
            scanCanceled = scanCanceled || diag.canceled;
            if (scanFirstError.length === 0 && diag.firstError.length > 0) {
              scanFirstError = diag.firstError;
            }
          } catch (scanError) {
            scanFailed = true;
            if (scanFirstError.length === 0) {
              scanFirstError = scanError instanceof Error ? scanError.message : 'list failed';
            }
          }
        } else {
          let size: number = 0;
          try {
            size = fileIo.statSync(uris[index]).size;
          } catch (statError) {
            size = 0;
          }
          plan.files.push({
            localPath: uris[index],
            localUri: uris[index],
            remotePath: remoteRoot,
            name: name,
            size: size
          });
          plan.totalBytes = plan.totalBytes + size;
        }
        if (scanCanceled || scanLimitReached) {
          break;
        }
      }
      TransferPerf.log('upload_scan',
        `files=${plan.files.length} dirs=${plan.dirs.length} bytes=${plan.totalBytes} ` +
        `entries=${scanEntries} failed=${scanChildFailed} usedPath=${scanUsedPath ? 1 : 0} ` +
        `canceled=${scanCanceled ? 1 : 0} limit=${scanLimitReached ? 1 : 0} ` +
        `ms=${Date.now() - scanStart}`);
      if (scanCanceled) {
        this.toast(Strings.text($r('app.string.toast_upload_cancelled').id));
        return;
      }
      if (scanLimitReached) {
        this.toast(Strings.text($r('app.string.upload_scan_limit').id));
        return;
      }
      if (plan.files.length === 0 && plan.dirs.length > 0 && scanChildFailed > 0) {
        // 列到了目录却一个文件都没收集到：记录诊断日志并提示，避免继续创建空目录
        let detail: string = `scan e=${scanEntries} f=${scanChildFailed} p=${scanUsedPath ? 1 : 0}`;
        if (scanFirstError.length > 0) {
          detail = detail + ' err=' + scanFirstError.substring(0, 120);
        }
        TransferPerf.log('upload_scan_debug', detail);
        this.toast(Strings.text($r('app.string.backup_scan_failed').id));
        return;
      }
      if (plan.files.length === 0 && plan.dirs.length === 0) {
        this.toast(Strings.text(scanFailed
          ? $r('app.string.backup_scan_failed').id
          : $r('app.string.toast_empty_selection').id));
        return;
      }
      this.downloadLabel = Strings.text($r('app.string.label_creating_dirs').id);
      const uploadStart: number = Date.now();
      let result: string = await this.runUploadPlan(plan, context, control);
      if (scanChildFailed > 0) {
        result = result + ' ' + Strings.text($r('app.string.upload_scan_skipped').id, [scanChildFailed]);
      }
      TransferPerf.log('upload_total',
        `files=${plan.files.length} bytes=${plan.totalBytes} ms=${Date.now() - uploadStart}`);
      this.toast(result);
      const reloadStart: number = Date.now();
      await this.load();
      TransferPerf.log('upload_reload', `ms=${Date.now() - reloadStart}`);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_upload').id);
    } finally {
      if (this.uploadControl === control) {
        this.uploadControl = null;
        this.busy = false;
        this.downloadPercent = -1;
        this.downloadLabel = '';
        this.downloadIndeterminate = false;
        this.downloadCanCancel = false;
      }
    }
  }

  /** 拼接本地路径 */
  private joinLocalPath(parent: string, name: string): string {
    return parent.endsWith('/') ? `${parent}${name}` : `${parent}/${name}`;
  }

  /** 拼接 URI 段（不依赖运行时可能缺失的 URI.addSegment） */
  private appendUriSegment(uri: string, name: string): string {
    const base: string = uri.endsWith('/') ? uri.substring(0, uri.length - 1) : uri;
    return `${base}/${encodeURIComponent(name)}`;
  }

  /** 递归扫描本地目录，收集远端目录与文件清单（路径优先，URI 回退，带深度/条目/取消保护） */
  private async scanUploadDirectory(dirUri: string, dirPath: string, remoteDir: string,
    plan: UploadPlan, depth: number, control: UploadControl): Promise<UploadScanDiag> {
    const diag: UploadScanDiag = {
      entries: 0,
      failed: 0,
      usedPath: false,
      firstError: '',
      limitReached: false,
      canceled: false
    };
    if (control.isCanceled()) {
      diag.canceled = true;
      return diag;
    }
    if (depth > MAX_UPLOAD_DEPTH) {
      diag.failed = diag.failed + 1;
      diag.firstError = 'depth limit exceeded';
      return diag;
    }
    let currentPath: string = dirPath;
    if (currentPath.length === 0) {
      try {
        currentPath = new fileUri.FileUri(dirUri).path;
      } catch (pathError) {
        currentPath = '';
      }
    }
    let names: string[] = [];
    let usePath: boolean = false;
    if (currentPath.length > 0) {
      try {
        names = await fileIo.listFile(currentPath);
        usePath = true;
      } catch (pathListError) {
        usePath = false;
      }
    }
    if (!usePath) {
      if (dirUri.length === 0) {
        throw new Error('folder uri missing');
      }
      // 无法按路径列举时，回退直接对选择器授权 URI 列举；失败向上抛出
      names = await fileIo.listFile(dirUri);
    }
    diag.entries = names.length;
    diag.usedPath = usePath;
    // 列举成功后再登记目录，避免不可读目录被创建为空目录
    plan.dirs.push(remoteDir);
    for (let index = 0; index < names.length; index++) {
      if (control.isCanceled()) {
        diag.canceled = true;
        return diag;
      }
      if (plan.files.length + plan.dirs.length >= MAX_UPLOAD_ENTRIES) {
        diag.limitReached = true;
        return diag;
      }
      const name: string = names[index];
      const childPath: string = usePath ? this.joinLocalPath(currentPath, name) : '';
      const childUri: string = this.appendUriSegment(dirUri, name);
      const locator: string = usePath ? childPath : childUri;
      let stat: fileIo.Stat;
      try {
        stat = await fileIo.stat(locator);
      } catch (statError) {
        diag.failed = diag.failed + 1;
        if (diag.firstError.length === 0) {
          const reason: string = statError instanceof Error ? statError.message : 'stat failed';
          diag.firstError = `stat ${name}: ${reason}`;
        }
        continue;
      }
      if (stat.isDirectory()) {
        try {
          const child: UploadScanDiag = await this.scanUploadDirectory(childUri, childPath,
            remoteDir + '/' + name, plan, depth + 1, control);
          diag.entries = diag.entries + child.entries;
          diag.failed = diag.failed + child.failed;
          diag.limitReached = diag.limitReached || child.limitReached;
          diag.canceled = diag.canceled || child.canceled;
          if (diag.firstError.length === 0 && child.firstError.length > 0) {
            diag.firstError = child.firstError;
          }
          if (diag.canceled || diag.limitReached) {
            return diag;
          }
        } catch (childError) {
          // 子目录不可读：跳过，不创建空子目录
          diag.failed = diag.failed + 1;
          if (diag.firstError.length === 0) {
            const reason: string = childError instanceof Error ? childError.message : 'list failed';
            diag.firstError = `${name}: ${reason}`;
          }
        }
      } else {
        plan.files.push({
          localPath: locator,
          localUri: childUri,
          remotePath: remoteDir + '/' + name,
          name: name,
          size: stat.size
        });
        plan.totalBytes = plan.totalBytes + stat.size;
      }
    }
    return diag;
  }

  /** 执行上传计划：先按层级创建目录，再并发上传文件（最多 3 个并发） */
  private async runUploadPlan(plan: UploadPlan, context: common.UIAbilityContext,
    control: UploadControl): Promise<string> {
    this.dedupeRemotePaths(plan);
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    const renamed: number = await this.resolveUploadConflicts(plan, acc);
    if (epoch !== this.switchEpoch) {
      return Strings.text($r('app.string.upload_cancelled_account').id);
    }
    if (control.isCanceled()) {
      return Strings.text($r('app.string.toast_upload_cancelled').id);
    }
    const dirsStart: number = Date.now();
    let dirFailures: number = 0;
    for (let i = 0; i < plan.dirs.length; i++) {
      if (epoch !== this.switchEpoch) {
        return Strings.text($r('app.string.upload_cancelled_account').id);
      }
      if (control.isCanceled()) {
        return Strings.text($r('app.string.toast_upload_cancelled').id);
      }
      const ok: boolean = await this.ensureRemoteFolder(acc, plan.dirs[i]);
      if (!ok) {
        dirFailures = dirFailures + 1;
      }
    }
    if (plan.dirs.length > 0) {
      TransferPerf.log('upload_dirs',
        `dirs=${plan.dirs.length} failed=${dirFailures} ms=${Date.now() - dirsStart}`);
    }
    const total: number = plan.files.length;
    if (total === 0) {
      this.downloadIndeterminate = false;
      this.downloadPercent = 100;
      return Strings.text($r('app.string.upload_only_folders').id);
    }
    const uploadedBytes: number[] = [];
    for (let index = 0; index < total; index++) {
      uploadedBytes.push(0);
    }
    const state: UploadState = { next: 0, done: 0, failed: 0, uploadedBytes: uploadedBytes };
    this.downloadIndeterminate = false;
    this.downloadPercent = 0;
    this.downloadCanCancel = true;
    this.downloadLabel = total === 1
      ? plan.files[0].name
      : Strings.text($r('app.string.label_uploaded_progress').id, [0, total]);
    const workers: Promise<void>[] = [];
    const workerCount: number = Math.min(UPLOAD_CONCURRENCY, total);
    const transferStart: number = Date.now();
    for (let w = 0; w < workerCount; w++) {
      workers.push(this.uploadWorker(plan, acc, context, state, epoch, control));
    }
    await Promise.all(workers);
    TransferPerf.log('upload_transfer',
      `files=${total} done=${state.done} failed=${state.failed} ms=${Date.now() - transferStart}`);
    if (epoch !== this.switchEpoch) {
      return Strings.text($r('app.string.upload_cancelled_account').id);
    }
    if (control.isCanceled()) {
      this.downloadCanCancel = false;
      return Strings.text($r('app.string.toast_upload_cancelled').id);
    }
    this.downloadPercent = 100;
    const renamedSuffix: string = renamed > 0
      ? ' ' + Strings.plural($r('app.plural.upload_renamed').id, renamed, [renamed]) : '';
    if (state.failed === 0) {
      const base: string = plan.dirs.length > 0
        ? Strings.plural($r('app.plural.upload_done_files').id, state.done, [state.done])
        : Strings.plural($r('app.plural.uploaded_files').id, state.done, [state.done]);
      return base + renamedSuffix;
    }
    return Strings.text($r('app.string.upload_finished').id, [state.done, state.failed]) + renamedSuffix;
  }

  /**
   * 上传前检查远端同名文件：存在则自动编号，避免静默覆盖。
   * 目录列表失败时回退逐文件 exists；仍失败则中止上传（宁可不传也不覆盖）。
   */
  private async resolveUploadConflicts(plan: UploadPlan, acc: CloudAccount): Promise<number> {
    if (plan.files.length === 0) {
      return 0;
    }
    const used: Set<string> = new Set<string>();
    for (let index = 0; index < plan.files.length; index++) {
      used.add(plan.files[index].remotePath);
    }
    const remoteNames: Map<string, Set<string>> = new Map<string, Set<string>>();
    const failedDirs: Set<string> = new Set<string>();
    let renamed: number = 0;
    for (let index = 0; index < plan.files.length; index++) {
      const file: UploadPlanFile = plan.files[index];
      const dir: string = this.parentPathOf(file.remotePath);
      const dirKey: string = dir;
      let names: Set<string> | undefined = remoteNames.get(dirKey);
      if (names === undefined) {
        if (failedDirs.has(dirKey)) {
          names = undefined;
        } else {
          const fetched: Set<string> = new Set<string>();
          try {
            const list: CloudFile[] = await CloudService.listFolder(acc, dir);
            for (let i = 0; i < list.length; i++) {
              fetched.add(list[i].name);
            }
            remoteNames.set(dirKey, fetched);
            names = fetched;
          } catch (listError) {
            // 目标目录不存在：视为无冲突，避免逐文件 exists
            if (listError instanceof AppError && listError.kind === UiErrorKind.NotFound) {
              remoteNames.set(dirKey, fetched);
              names = fetched;
            } else {
              failedDirs.add(dirKey);
              names = undefined;
            }
          }
        }
      }
      let exists: boolean = names !== undefined && names.has(file.name);
      if (names === undefined) {
        try {
          exists = await CloudService.exists(acc, file.remotePath);
        } catch (checkError) {
          throw new Error('Remote duplicate check failed; upload cancelled to avoid overwrite');
        }
      }
      if (!exists) {
        continue;
      }
      let next: string = this.uniqueRemotePath(file.remotePath, used, names === undefined ? null : names);
      if (names === undefined) {
        // 目标目录不可列取：对候选名再做存在性校验，避免覆盖远端已有文件
        let guard: number = 0;
        while (await CloudService.exists(acc, next)) {
          used.add(next);
          next = this.uniqueRemotePath(file.remotePath, used, null);
          guard = guard + 1;
          if (guard > 10000) {
            throw new Error('Could not find a free remote name; upload cancelled to avoid overwrite');
          }
        }
      }
      used.delete(file.remotePath);
      used.add(next);
      file.remotePath = next;
      file.name = next.substring(next.lastIndexOf('/') + 1);
      renamed = renamed + 1;
    }
    return renamed;
  }

  /** 批次内同名文件自动改名去重，避免并发写同一目标导致损坏 */
  private dedupeRemotePaths(plan: UploadPlan): void {
    const used: Set<string> = new Set<string>();
    for (let index = 0; index < plan.files.length; index++) {
      const file: UploadPlanFile = plan.files[index];
      let path: string = file.remotePath;
      if (used.has(path)) {
        path = this.uniqueRemotePath(path, used);
        file.remotePath = path;
        file.name = path.substring(path.lastIndexOf('/') + 1);
      }
      used.add(path);
    }
  }

  /** 生成不冲突的远端路径：name (1).ext；taken 为远端已有名字集合 */
  private uniqueRemotePath(path: string, used: Set<string>, taken: Set<string> | null = null): string {
    const slash: number = path.lastIndexOf('/');
    const dir: string = slash >= 0 ? path.substring(0, slash) : '';
    const name: string = slash >= 0 ? path.substring(slash + 1) : path;
    const dot: number = name.lastIndexOf('.');
    const base: string = dot > 0 ? name.substring(0, dot) : name;
    const ext: string = dot > 0 ? name.substring(dot) : '';
    let counter: number = 1;
    while (counter <= 100000) {
      const candidate: string = dir.length > 0
        ? `${dir}/${base} (${counter})${ext}` : `${base} (${counter})${ext}`;
      const inBatch: boolean = used.has(candidate);
      const remoteTaken: boolean = taken !== null && taken.has(candidate);
      if (!inBatch && !remoteTaken) {
        return candidate;
      }
      counter = counter + 1;
    }
    // 极端情况下退回时间戳后缀，保证终止
    const fallback: string = `${base} (${Date.now()})${ext}`;
    return dir.length > 0 ? `${dir}/${fallback}` : fallback;
  }

  /** 汇总整体上传进度：按已上传字节；无总字节时退回按文件数。保证单调不回退。 */
  private publishUploadProgress(plan: UploadPlan, state: UploadState, single: boolean): void {
    const total: number = plan.files.length;
    let sum: number = 0;
    for (let i = 0; i < state.uploadedBytes.length; i++) {
      sum += state.uploadedBytes[i];
    }
    const finished: number = state.done + state.failed;
    if (plan.totalBytes > 0) {
      this.downloadPercent = Math.min(99, Math.floor(sum * 100 / plan.totalBytes));
    } else if (total > 0) {
      this.downloadPercent = Math.min(99, Math.floor(finished * 100 / total));
    }
    this.downloadIndeterminate = false;
    if (!single) {
      this.downloadLabel = Strings.text($r('app.string.label_uploaded_progress').id, [finished, total]);
    }
  }

  /** 并发上传工作线程：循环领取下一个文件直到全部完成 */
  private async uploadWorker(plan: UploadPlan, acc: CloudAccount,
    context: common.UIAbilityContext, state: UploadState, epoch: number,
    control: UploadControl): Promise<void> {
    const total: number = plan.files.length;
    const single: boolean = total === 1;
    while (state.next < total) {
      if (epoch !== this.switchEpoch || control.isCanceled()) {
        break;
      }
      const index: number = state.next;
      state.next = state.next + 1;
      const file: UploadPlanFile = plan.files[index];
      const token: number = 1000 + index;
      state.uploadedBytes[index] = 0;
      try {
        await this.uploadFileEnsuringParent(acc, file, context, single, control, token,
          (uploaded: number): void => {
            state.uploadedBytes[index] = uploaded;
            this.publishUploadProgress(plan, state, single);
          });
        state.done = state.done + 1;
      } catch (uploadError) {
        if (control.isCanceled()) {
          break;
        }
        state.failed = state.failed + 1;
      }
      state.uploadedBytes[index] = file.size > 0 ? file.size : 0;
      this.publishUploadProgress(plan, state, single);
    }
  }

  /** 上传单个文件：大于阈值走分块续传，小文件直传并带 If-Match 与校验和 */
  private async uploadSingleItem(acc: CloudAccount, localPath: string, localUri: string,
    remotePath: string, context: common.UIAbilityContext, single: boolean, control: UploadControl,
    token: number, onBytes: (uploadedBytes: number) => void): Promise<void> {
    const statStart: number = Date.now();
    // 路径优先；路径不可用时回退选择器 URI
    let source: string = localPath;
    let stat: fileIo.Stat;
    try {
      stat = fileIo.statSync(source);
    } catch (pathStatError) {
      if (localUri.length === 0 || localUri === localPath) {
        throw new Error('Local file unavailable');
      }
      source = localUri;
      stat = fileIo.statSync(source);
    }
    const size: number = stat.size;
    if (size >= 1024 * 1024) {
      TransferPerf.log('upload_stat',
        `path=${remotePath} size=${size} ms=${Date.now() - statStart}`);
    }
    const fileName: string = this.fileNameOfUri(source);
    if (single) {
      this.downloadLabel = fileName;
      this.downloadIndeterminate = false;
    }
    if (size > UPLOAD_CHUNK_THRESHOLD) {
      await CloudService.chunkedUploadFile(acc, remotePath, source, size, context,
        (uploadedBytes: number, totalBytes: number) => {
          onBytes(uploadedBytes);
        },
        (text: string): void => {
          if (single) {
            this.downloadLabel = text;
          }
        },
        control);
      return;
    }
    const readStart: number = Date.now();
    const bytes: ArrayBuffer = this.readBytesOfUri(source);
    if (size >= 1024 * 1024) {
      TransferPerf.log('upload_read',
        `path=${remotePath} size=${size} ms=${Date.now() - readStart}`);
    }
    const hashStart: number = Date.now();
    const md5: string = await CloudService.md5Hex(bytes);
    if (size >= 1024 * 1024) {
      TransferPerf.log('upload_md5',
        `path=${remotePath} size=${size} ms=${Date.now() - hashStart}`);
    }
    if (control.isCanceled()) {
      throw new Error('Upload cancelled');
    }
    const etag: string = this.existingEtag(remotePath);
    const putStart: number = Date.now();
    await CloudService.uploadFile(acc, remotePath, bytes, etag, `MD5:${md5}`, control, token);
    onBytes(size);
    if (size >= 1024 * 1024) {
      TransferPerf.log('upload_put',
        `path=${remotePath} size=${size} ms=${Date.now() - putStart}`);
    }
  }

  /** 当前目录中同名文件的 etag（仅用于覆盖当前目录内的同名文件） */
  private existingEtag(remotePath: string): string {
    if (this.parentPathOf(remotePath) !== this.folderPath) {
      return '';
    }
    for (let i = 0; i < this.items.length; i++) {
      if (!this.items[i].isDir && this.items[i].path === remotePath) {
        return this.items[i].etag;
      }
    }
    return '';
  }

  /** 创建远程目录；已存在视为成功，真实失败返回 false */
  private async ensureRemoteFolder(acc: CloudAccount, remotePath: string): Promise<boolean> {
    try {
      await CloudService.createFolder(acc, remotePath);
      return true;
    } catch (error) {
      try {
        if (await CloudService.exists(acc, remotePath)) {
          return true;
        }
      } catch (checkError) {
        // 继续按失败处理
      }
      return false;
    }
  }

  /** 上传单个文件；若远端父目录缺失则自动补建后重试一次 */
  private async uploadFileEnsuringParent(acc: CloudAccount, file: UploadPlanFile,
    context: common.UIAbilityContext, single: boolean, control: UploadControl,
    token: number, onBytes: (uploadedBytes: number) => void): Promise<void> {
    try {
      await this.uploadSingleItem(acc, file.localPath, file.localUri, file.remotePath, context,
        single, control, token, onBytes);
    } catch (error) {
      if (control.isCanceled()) {
        throw new Error('Upload cancelled');
      }
      const message: string = error instanceof Error ? error.message : '';
      if (message.indexOf('409') < 0 && message.indexOf('404') < 0) {
        throw new Error(message.length > 0 ? message : 'Upload failed');
      }
      const parent: string = this.parentPathOf(file.remotePath);
      if (parent.length > 0) {
        await this.ensureRemoteFolder(acc, parent);
      }
      await this.uploadSingleItem(acc, file.localPath, file.localUri, file.remotePath, context,
        single, control, token, onBytes);
    }
  }

  /** 将文件描述符包装为流式写入器，供预览缓存下载使用 */
  private createFileWriter(file: fileIo.File): rcp.WriteFile {
    const writer: rcp.WriteFile = {
      write: (buffer: ArrayBuffer): Promise<void | number> => {
        const written: number = fileIo.writeSync(file.fd, buffer);
        return Promise.resolve(written);
      }
    };
    return writer;
  }

  /** 更新非下载保存任务的进度（上传、预览缓存） */
  private handleDownloadProgress(baseBytes: number, totalSize: number, transferredSize: number): void {
    const total: number = baseBytes + totalSize;
    const done: number = baseBytes + transferredSize;
    if (total > 0) {
      const percent: number = Math.min(100, Math.floor(done * 100 / total));
      if (percent !== this.downloadPercent) {
        this.downloadPercent = percent;
      }
    }
  }

  /** 统一下载入口：先选位置，再流式下载 */
  private async downloadItems(items: DownloadItem[]): Promise<void> {
    if (items.length === 0 || this.busy) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const control: DownloadControl = new DownloadControl();
    this.downloadControl = control;
    this.busy = true;
    this.downloadPercent = -1;
    this.downloadIndeterminate = false;
    this.downloadCanCancel = false;
    this.downloadLabel = Strings.text($r('app.string.label_choose_save').id);
    const callbacks: DownloadCallbacks = new DownloadCallbacks();
    callbacks.onStage = (text: string): void => {
      if (this.downloadControl === control) {
        this.downloadLabel = text;
        this.downloadCanCancel = true;
      }
    };
    callbacks.onProgress = (percent: number): void => {
      if (this.downloadControl === control) {
        this.downloadPercent = percent;
        this.downloadCanCancel = true;
      }
    };
    callbacks.onIndeterminate = (flag: boolean): void => {
      if (this.downloadControl === control) {
        this.downloadIndeterminate = flag;
        this.downloadCanCancel = true;
      }
    };
    try {
      const result: DownloadResult = await DownloadService.download(context, this.account, items, control, callbacks);
      if (this.downloadControl !== control) {
        return;
      }
      if (result.status === DownloadStatus.Saved) {
        this.toast(items.length > 1
        ? Strings.plural($r('app.plural.toast_saved_count').id, result.savedCount, [result.savedCount]) : Strings.text($r('app.string.toast_saved_local').id));
      } else if (result.status === DownloadStatus.Canceled) {
        this.toast(result.savedCount > 0
        ? Strings.plural($r('app.plural.toast_cancelled_saved').id, result.savedCount, [result.savedCount]) : Strings.text($r('app.string.toast_download_cancelled').id));
      } else {
        this.toast(result.message.length > 0
        ? result.message : Strings.text($r('app.string.error_download').id));
      }
    } finally {
      if (this.downloadControl === control) {
        this.downloadControl = null;
        this.busy = false;
        this.downloadPercent = -1;
        this.downloadLabel = '';
        this.downloadIndeterminate = false;
        this.downloadCanCancel = false;
      }
    }
  }

  /** 取消当前下载或上传 */
  private cancelDownload(): void {
    if (this.downloadControl === null && this.uploadControl === null) {
      return;
    }
    this.downloadCanCancel = false;
    this.downloadLabel = Strings.text($r('app.string.label_cancelling').id);
    if (this.downloadControl !== null) {
      this.downloadControl.cancel();
    }
    if (this.uploadControl !== null) {
      this.uploadControl.cancel();
    }
  }

  /** 是否正在更新指定路径的收藏状态 */
  private isFavoritePending(path: string): boolean {
    return this.favoritePendingPaths.indexOf(path) >= 0;
  }

  /** 更新待处理收藏路径 */
  private setFavoritePending(path: string, pending: boolean): void {
    const exists: boolean = this.isFavoritePending(path);
    if (pending && !exists) {
      this.favoritePendingPaths = this.favoritePendingPaths.concat([path]);
    } else if (!pending && exists) {
      this.favoritePendingPaths = this.favoritePendingPaths.filter((item: string): boolean => item !== path);
    }
  }

  /** 本地乐观更新收藏状态 */
  private applyFavorite(path: string, favorite: boolean): void {
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].path === path) {
        this.items[index].favorite = favorite;
      }
    }
    for (let index = 0; index < this.searchResults.length; index++) {
      if (this.searchResults[index].path === path) {
        this.searchResults[index].favorite = favorite;
      }
    }
    if (this.selectedFile !== null && this.selectedFile.path === path) {
      this.selectedFile.favorite = favorite;
    }
    if (this.previewFile !== null && this.previewFile.path === path) {
      this.previewFile.favorite = favorite;
      this.previewFavorite = favorite;
    }
    if (this.actionFile !== null && this.actionFile.path === path) {
      this.actionFile.favorite = favorite;
    }
    this.items = this.items.slice();
    this.searchResults = this.searchResults.slice();
  }

  /** 收藏/取消收藏（操作菜单） */
  private async toggleFavoriteItem(file: CloudFile): Promise<void> {
    this.closeActions();
    if (this.isFavoritePending(file.path)) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    const next: boolean = !file.favorite;
    this.applyFavorite(file.path, next);
    this.setFavoritePending(file.path, true);
    try {
      await FavoriteService.setFavorite(acc, file.path, next);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.updateFavorite(AccountStore.accountId(acc), file.path, next);
      } catch (cacheError) {
        // 缓存更新失败不影响收藏结果
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(next ? Strings.text($r('app.string.toast_favorite_added').id) : Strings.text($r('app.string.toast_favorite_removed').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        this.applyFavorite(file.path, !next);
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_favorite').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.setFavoritePending(file.path, false);
      }
    }
  }
  /** 执行移动或复制 */
  private async executeTransfer(toPath: string, overwrite: boolean): Promise<void> {
    const file: CloudFile | null = this.actionFile;
    if (file === null) {
      this.syncModal();
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      if (this.pathAction === 'move') {
        await CloudService.moveItem(acc, file.path, toPath, overwrite);
        // 元数据按捕获账号写入，避免切号后写到新账号
        try {
          await MetadataRepository.movePathTree(AccountStore.accountId(acc), file.path, toPath);
        } catch (cacheError) {
          // 由下一次目录同步纠正
        }
        if (epoch === this.switchEpoch) {
          this.toast(Strings.text($r('app.string.toast_moved').id));
        }
      } else {
        await CloudService.copyItem(acc, file.path, toPath, overwrite);
        if (epoch === this.switchEpoch) {
          this.toast(Strings.text($r('app.string.toast_copied').id));
        }
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.showPathDialog = false;
      this.actionFile = null;
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
        this.syncModal();
      }
    }
  }

  /** 删除确认 */
  private confirmRemove(file: CloudFile): void {
    const permanent: boolean = this.activeMode === 'trash';
    UiFeedback.confirm(this.getUIContext(), {
      title: permanent ? $r('app.string.dialog_permanent_delete_title')
        : $r('app.string.dialog_delete_file_title'),
      message: permanent
        ? $r('app.string.dialog_permanent_delete_message', file.name)
        : (file.isDir ? $r('app.string.dialog_delete_folder_message', file.name)
          : $r('app.string.dialog_delete_file_message', file.name)),
      confirmText: $r('app.string.common_delete'),
      danger: true
    }, (): void => {
      this.removeFile(file);
    });
  }

  /** 执行删除 */
  private async removeFile(file: CloudFile): Promise<void> {
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await CloudService.removeItem(acc, file);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.deletePathTree(AccountStore.accountId(acc), file.path);
      } catch (cacheError) {
        // 由下一次目录同步纠正
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(Strings.text($r('app.string.toast_deleted').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_delete').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }
  /** 点击条目：目录进入下一级，文件打开详情 */
  private openItem(file: CloudFile): void {
    if (file.isDir && this.activeMode === 'favorites') {
      const parent: FolderVisualState = this.lastFolderState(this.favoriteFolderStates);
      this.favoriteFolderStates = this.favoriteFolderStates.concat([folderVisualOf(file, parent)]);
      this.favoritesPath = file.path;
      this.clearSearch();
      this.selectedFile = null;
      this.load();
      return;
    }
    if (file.isDir && this.activeMode !== 'trash') {
      const fromFiles: boolean = this.activeMode === 'files';
      const parent: FolderVisualState = fromFiles
        ? this.lastFolderState(this.fileFolderStates)
        : FolderVisualState.Normal;
      const next: FolderVisualState = folderVisualOf(file, parent);
      this.fileFolderStates = fromFiles
        ? this.fileFolderStates.concat([next])
        : this.stateStackForPath(file.path, next);
      this.activeMode = 'files';
      this.folderPath = file.path;
      this.currentFolderPermissions = file.permissions;
      this.clearSearch();
      this.selectedFile = null;
      this.load();
      return;
    }
    if (!file.isDir && this.activeMode !== 'trash') {
      this.openFileSmart(file);
      return;
    }
    this.selectedFile = file;
    this.syncModal();
  }


  /** 预览缓存键：路径 + etag 的稳定哈希 */
  private previewCacheKey(file: CloudFile): string {
    const text: string = file.path + '|' + file.etag;
    let hash: number = 0;
    for (let i = 0; i < text.length; i++) {
      hash = (hash * 31 + text.charCodeAt(i)) % 2147483647;
    }
    return hash.toString(16);
  }

  /** 清理除当前缓存外的其它预览缓存文件 */
  private cleanupPreviewCache(context: common.UIAbilityContext, keepPath: string): void {
    try {
      const names: string[] = fileIo.listFileSync(context.cacheDir);
      for (let i = 0; i < names.length; i++) {
        if (!names[i].startsWith('pv_')) {
          continue;
        }
        const full: string = `${context.cacheDir}/${names[i]}`;
        if (full === keepPath) {
          continue;
        }
        try {
          fileIo.unlinkSync(full);
        } catch (removeError) {
          continue;
        }
      }
    } catch (listError) {
      return;
    }
  }
  /** 打开文件：有系统预览能力则预览，否则下载到本地 */
  /** 准备预览/系统预览所需文件：优先复用缓存，否则下载 */
  private async ensurePreviewFile(file: CloudFile, context: common.UIAbilityContext,
    cachePath: string): Promise<boolean> {
    try {
      if (fileIo.accessSync(cachePath) && fileIo.statSync(cachePath).size === file.size) {
        return true;
      }
    } catch (cacheError) {
      return this.downloadPreviewFile(file, context, cachePath);
    }
    return this.downloadPreviewFile(file, context, cachePath);
  }

  /** 下载文件到预览缓存 */
  private async downloadPreviewFile(file: CloudFile, context: common.UIAbilityContext,
    cachePath: string): Promise<boolean> {
    const saveName: string = this.safeFileName(file.name);
    hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
      'download begin name=%{public}s expected=%{public}d path=%{public}s',
      file.name, file.size, cachePath);
    this.busy = true;
    this.downloadPercent = 0;
    this.downloadLabel = saveName;
    const control: DownloadControl = new DownloadControl();
    this.previewDownloadControl = control;
    try {
      if (file.size >= ParallelDownloader.MIN_PARALLEL_BYTES) {
        try {
          const url: string = CloudService.fileUrl(this.account, file.path);
          hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
            'download parallel begin name=%{public}s bytes=%{public}d', file.name, file.size);
          await ParallelDownloader.download(this.account, url, file.size, cachePath,
            (percent: number): void => {
              this.handleDownloadProgress(0, file.size,
                Math.round(file.size * percent / 100));
            }, control);
          hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
            'download parallel ok name=%{public}s', file.name);
          return true;
        } catch (parallelError) {
          if (control.isCanceled()) {
            return false;
          }
          const reason: string = parallelError instanceof Error
            ? parallelError.message : 'Parallel download failed';
          hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
            'download parallel fallback name=%{public}s reason=%{public}s', file.name, reason);
        }
      }
      const cacheFile = fileIo.openSync(cachePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        const destination: rcp.DownloadToFile = { kind: 'file', file: this.createFileWriter(cacheFile) };
        await CloudService.downloadFileTo(this.account, file.path, destination,
          (totalSize: number, transferredSize: number) => {
            this.handleDownloadProgress(0, totalSize, transferredSize);
          });
      } finally {
        fileIo.closeSync(cacheFile);
      }
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG, 'download ok name=%{public}s', file.name);
      return true;
    } catch (error) {
      const message: string = ErrorMapper.rawText(error);
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
        'download failed name=%{public}s error=%{public}s', file.name, message);
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_download').id);
      return false;
    } finally {
      if (this.previewDownloadControl === control) {
        this.previewDownloadControl = null;
      }
      this.busy = false;
      this.downloadPercent = -1;
      this.downloadLabel = '';
    }
  }

  /** 预览缓存路径：保留原扩展名，便于系统预览识别类型 */
  private previewCachePath(file: CloudFile, context: common.UIAbilityContext): string {
    const cacheKey: string = this.previewCacheKey(file);
    const dot: number = file.name.lastIndexOf('.');
    const ext: string = dot >= 0 ? file.name.substring(dot + 1).toLowerCase() : '';
    let safeExt: string = '';
    for (let index = 0; index < ext.length && index < 8; index++) {
      const ch: string = ext.charAt(index);
      if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) {
        safeExt = safeExt + ch;
      } else {
        safeExt = '';
        break;
      }
    }
    if (safeExt.length === 0) {
      safeExt = 'bin';
    }
    return `${context.cacheDir}/pv_${cacheKey}.${safeExt}`;
  }

  /** 是否优先尝试服务端在线预览（Office/PDF/OFD/文本/Markdown） */
  private isDocumentKind(kind: FileKind): boolean {
    return kind === FileKind.Pdf || kind === FileKind.Word || kind === FileKind.Sheet ||
      kind === FileKind.Slides || kind === FileKind.Ofd || kind === FileKind.Text;
  }

  /** PreviewKit 所需的 MIME（按扩展名补全） */
  private previewKitMime(file: CloudFile, kind: FileKind): string {
    const dot: number = file.name.lastIndexOf('.');
    const ext: string = dot >= 0 ? file.name.substring(dot + 1).toLowerCase() : '';
    if (kind === FileKind.Pdf) {
      return 'application/pdf';
    }
    if (kind === FileKind.Ofd) {
      return 'general.ofd';
    }
    if (kind === FileKind.Text) {
      return 'text/plain';
    }
    if (kind === FileKind.Word) {
      if (ext === 'doc') {
        return 'application/msword';
      }
      if (ext === 'docx') {
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      }
    }
    if (kind === FileKind.Sheet) {
      if (ext === 'xls') {
        return 'application/vnd.ms-excel';
      }
      if (ext === 'xlsx') {
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      }
      if (ext === 'csv') {
        return 'text/csv';
      }
    }
    if (kind === FileKind.Slides) {
      if (ext === 'ppt') {
        return 'application/vnd.ms-powerpoint';
      }
      if (ext === 'pptx') {
        return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      }
    }
    return file.mimeType;
  }

  /** 文档预览：服务端在线文档 → PreviewKit → 不支持提示 */
  private async openDocumentSmart(file: CloudFile, kind: FileKind): Promise<void> {
    this.serverDocFile = null;
    this.busy = true;
    this.downloadPercent = -1;
    if (kind === FileKind.Pdf) {
      await this.openPdfSmart(file);
      this.busy = false;
      return;
    }
    let serverUrl: string = '';
    let protocolMismatch: boolean = false;
    let formatUnsupported: boolean = false;
    let serverUnavailable: boolean = false;
    try {
      const open: DirectEditingOpenResult = await DirectEditingService.openUrlSafe(this.account, file);
      serverUrl = open.url;
      protocolMismatch = open.protocolMismatch;
      formatUnsupported = open.formatUnsupported;
      serverUnavailable = open.serverUnavailable;
    } catch (error) {
      serverUrl = '';
    } finally {
      this.busy = false;
    }
    if (serverUrl.length > 0) {
      this.serverDocFile = file;
      this.previewServerUrl = serverUrl;
      this.previewPath = '';
      this.previewTitle = file.name;
      this.previewMime = file.mimeType;
      this.previewKind = kind;
      this.previewFile = file;
      this.previewFavorite = file.favorite;
      this.previewReady = false;
      this.previewItems = [makePreviewItem(file, kind, '', '', serverUrl)];
      this.previewStartIndex = 0;
      this.openGlobalPreview(file);
      return;
    }
    if (serverUnavailable) {
      this.toast(Strings.text($r('app.string.toast_preview_server_unavailable').id));
    } else if (protocolMismatch) {
      this.toast(Strings.text($r('app.string.toast_preview_protocol').id));
    } else if (formatUnsupported) {
      this.toast(Strings.text($r('app.string.toast_preview_format').id));
    } else {
      // 无任何在线编辑能力：提示未启用在线编辑，随后本地预览
      this.toast(Strings.text($r('app.string.preview_no_online_editor').id));
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const ok: boolean = await this.tryPreviewKit(file, kind, context);
    if (!ok) {
      this.toast(Strings.text($r('app.string.toast_preview_unsupported').id));
    }
  }

  /**
   * PDF 在线预览：编辑器优先 → WebDAV 回环 + WebView 内置 PDF → PreviewKit。
   */
  private async openPdfSmart(file: CloudFile): Promise<void> {
    PdfPreviewDiagnostics.clear();
    const scheme: string = this.account.serverUrl.toLowerCase().startsWith('https://') ? 'https' : 'http';
    PdfPreviewDiagnostics.log('open', `name=${file.name} path=${file.path} scheme=${scheme}`);
    // 1) 先注册 WebDAV 回环（在线兜底；本地快速，真正请求在 WebView 读取时发生）
    let loopbackUrl: string = '';
    let proxyToken: string = '';
    try {
      const src = await MediaStreamServer.shared().registerProxy(this.account, file,
        CloudService.fileUrl(this.account, file.path), 'application/pdf');
      loopbackUrl = src.url;
      proxyToken = src.token;
      PdfPreviewDiagnostics.log('loopback', `ok=${loopbackUrl.length > 0} token=${proxyToken.length > 0}`);
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'loopback failed';
      PdfPreviewDiagnostics.warn('loopback', `error=${message}`);
    }
    // 2) 在线编辑器优先（若编辑器声明支持 application/pdf）
    let editorUrl: string = '';
    try {
      const open: DirectEditingOpenResult = await DirectEditingService.openUrlSafe(this.account, file);
      editorUrl = open.url;
      PdfPreviewDiagnostics.log('try-editor',
        `url=${editorUrl.length > 0} formatUnsupported=${open.formatUnsupported} unavailable=${open.serverUnavailable}`);
    } catch (error) {
      editorUrl = '';
      const message: string = error instanceof Error ? error.message : 'editor failed';
      PdfPreviewDiagnostics.warn('try-editor', `error=${message}`);
    }
    const primaryUrl: string = editorUrl.length > 0 ? editorUrl : loopbackUrl;
    const fallbackUrl: string = editorUrl.length > 0 ? loopbackUrl : '';
    if (primaryUrl.length === 0) {
      PdfPreviewDiagnostics.warn('chain', 'no editor and no loopback -> PreviewKit');
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok: boolean = await this.tryPreviewKit(file, FileKind.Pdf, context);
      if (!ok) {
        this.toast(Strings.text($r('app.string.toast_preview_unsupported').id));
      }
      return;
    }
    PdfPreviewDiagnostics.log('chain',
      `primary=${editorUrl.length > 0 ? 'editor' : 'loopback'} fallback=${fallbackUrl.length > 0 ? 'loopback' : 'none'}`);
    const item: PreviewItem = makePreviewItem(file, FileKind.Pdf, '', '', primaryUrl);
    item.fallbackUrl = fallbackUrl;
    item.proxyToken = proxyToken;
    // 编辑器用 token、回环用本机地址，均不需要 Basic 认证头
    this.serverDocFile = file;
    this.previewServerUrl = primaryUrl;
    this.previewPath = '';
    this.previewTitle = file.name;
    this.previewMime = file.mimeType;
    this.previewKind = FileKind.Pdf;
    this.previewFile = file;
    this.previewFavorite = file.favorite;
    this.previewReady = false;
    this.previewItems = [item];
    this.previewStartIndex = 0;
    this.openGlobalPreview(file);
  }

  /** 服务端在线文档加载失败：关闭 Web 并继续 PreviewKit，失败则提示不支持 */
  private async onServerDocFailed(item: PreviewItem): Promise<void> {
    const file: CloudFile | null = this.serverDocFile;
    if (file === null || item.file.path !== file.path) {
      return;
    }
    this.toast(Strings.text($r('app.string.toast_preview_failed_local').id));
    PdfPreviewDiagnostics.warn('previewkit', 'server viewer failed, fallback to PreviewKit');
    this.closePreview();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const kind: FileKind = fileKindOf(file.name, file.isDir, file.mimeType);
    const ok: boolean = await this.tryPreviewKit(file, kind, context);
    PdfPreviewDiagnostics.log('previewkit', `result=${ok ? 'ok' : 'fail'}`);
    if (!ok) {
      this.toast(Strings.text($r('app.string.toast_preview_unsupported').id));
    }
  }

  /** PreviewKit 预览；不可用或打开失败返回 false */
  private async tryPreviewKit(file: CloudFile, kind: FileKind,
    context: common.UIAbilityContext): Promise<boolean> {
    if (this.showPreview) {
      this.closePreview();
    }
    const cachePath: string = this.previewCachePath(file, context);
    this.cleanupPreviewCache(context, cachePath);
    const downloaded: boolean = await this.ensurePreviewFile(file, context, cachePath);
    hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
      'ensure file name=%{public}s ok=%{public}s path=%{public}s',
      file.name, `${downloaded}`, cachePath);
    if (!downloaded) {
      return false;
    }
    const mime: string = this.previewKitMime(file, kind);
    try {
      const uri: string = fileUri.getUriFromPath(cachePath);
      let can: boolean = false;
      let previewApiMissing: boolean = false;
      try {
        can = await filePreview.canPreview(context, uri);
      } catch (canError) {
        const canErr = canError as BusinessError;
        previewApiMissing = canErr.message.indexOf('undefined') >= 0;
        hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
          'canPreview error code=%{public}d message=%{public}s', canErr.code, canErr.message);
      }
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
        'canPreview uri=%{public}s result=%{public}s', uri, `${can}`);
      if (previewApiMissing) {
        hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
          'filePreview undefined name=%{public}s', file.name);
        return false;
      }
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
        'openPreview begin name=%{public}s mime=%{public}s uri=%{public}s', file.name, mime, uri);
      await filePreview.openPreview(context, {
        title: file.name,
        uri: uri,
        mimeType: mime
      });
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG, 'openPreview ok name=%{public}s', file.name);
      setTimeout(() => {
        this.checkPreviewDisplayed(context);
      }, 500);
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
        'openPreview failed name=%{public}s code=%{public}d message=%{public}s',
        file.name, err.code, err.message);
      return false;
    }
  }

  /** 检查 PreviewKit 窗口是否真的显示（诊断用） */
  private async checkPreviewDisplayed(context: common.UIAbilityContext): Promise<void> {
    try {
      const shown: boolean = await filePreview.hasDisplayed(context);
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG, 'hasDisplayed=%{public}s', `${shown}`);
    } catch (error) {
      const err = error as BusinessError;
      hilog.info(PREVIEW_KIT_DOMAIN, PREVIEW_KIT_TAG,
        'hasDisplayed error code=%{public}d message=%{public}s', err.code, err.message);
    }
  }

  private async openFileSmart(file: CloudFile): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const kind: FileKind = fileKindOf(file.name, file.isDir, file.mimeType);
    if (this.isDocumentKind(kind)) {
      await this.openDocumentSmart(file, kind);
      return;
    }
    if (kind === FileKind.Image || kind === FileKind.Video || kind === FileKind.Audio) {
      this.openMediaPreviewAround(file);
      return;
    }
    const cachePath: string = this.previewCachePath(file, context);
    if (kind === FileKind.Code) {
      this.cleanupPreviewCache(context, cachePath);
      this.previewServerUrl = '';
      this.previewPath = cachePath;
      this.previewTitle = file.name;
      this.previewMime = file.mimeType;
      this.previewKind = kind;
      this.previewFile = file;
      this.previewFavorite = file.favorite;
      this.previewReady = false;
      const ok: boolean = await this.ensurePreviewFile(file, context, cachePath);
      if (!ok) {
        return;
      }
      this.previewReady = true;
      this.previewItems = [makePreviewItem(file, kind, cachePath, '', '')];
      this.previewStartIndex = 0;
      this.openGlobalPreview(file);
      return;
    }
    const ok: boolean = await this.tryPreviewKit(file, kind, context);
    if (!ok) {
      this.toast(Strings.text($r('app.string.toast_preview_unsupported').id));
    }
  }

  /** 跳转到面包屑指定层级 */
  private jumpToDepth(depth: number): void {
    const base: string = this.activeScopeRoot();
    const root: string[] = base.length > 0 ? base.split('/')
      .filter((segment: string): boolean => segment.length > 0) : [];
    const segments: string[] = this.relativeFolderSegments().slice(0, depth);
    this.folderPath = root.concat(segments).join('/');
    this.fileFolderStates = this.truncateFolderStates(this.fileFolderStates, root.length + depth);
    this.selectedFile = null;
    this.clearSearch();
    this.load();
  }

  /** 收藏面包屑跳转：当前目录范围根 + 相对层级 */
  private jumpFavoriteDepth(depth: number): void {
    const base: string = this.activeFavoriteScopeRoot();
    const root: string[] = base.length > 0 ? base.split('/')
      .filter((segment: string): boolean => segment.length > 0) : [];
    const segments: string[] = this.relativeFavoriteSegments().slice(0, depth);
    this.favoritesPath = root.concat(segments).join('/');
    this.favoriteFolderStates = this.truncateFolderStates(this.favoriteFolderStates, root.length + depth);
    this.selectedFile = null;
    this.clearSearch();
    this.load();
  }

  /** 路径层级跳转（收藏/文件共用） */
  private jumpCrumb(depth: number): void {
    this.pathMenuVisible = false;
    if (this.activeMode === 'favorites') {
      this.jumpFavoriteDepth(depth);
    } else {
      this.jumpToDepth(depth);
    }
  }

  /** 计算列表底部占位：文件模式为悬浮新建按钮预留额外留白 */
  private listBottomOffset(): number {
    if (this.activeMode === 'files' && !this.searchMode()) {
      return this.bottomInset + FAB_CLEARANCE;
    }
    return this.bottomInset;
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 打开新建文件夹弹窗 */
  private openNewFolderPrompt(): void {
    this.promptKind = 'folder';
    this.promptTitle = $r('app.string.action_new_folder');
    this.promptPlaceholder = $r('app.string.placeholder_folder_name');
    this.promptConfirm = $r('app.string.action_create');
    this.promptInitial = '';
    this.promptIcon = null;
    this.showNewFolder = true;
    this.syncModal();
    this.promptController.open();
  }

  /** 打开重命名弹窗 */
  private openRenamePrompt(file: CloudFile): void {
    this.renameFile = file;
    this.renameValue = file.name;
    this.promptKind = 'rename';
    this.promptTitle = $r('app.string.action_rename');
    this.promptPlaceholder = $r('app.string.placeholder_new_name');
    this.promptConfirm = $r('app.string.common_save');
    this.promptInitial = file.name;
    this.promptIcon = $r('app.media.ic_edit');
    this.showRename = true;
    this.syncModal();
    this.promptController.open();
  }

  /** 关闭文本输入弹窗并清理状态 */
  private closePromptDialog(): void {
    this.promptController.close();
    this.showNewFolder = false;
    this.showRename = false;
    this.syncModal();
    this.restoreRootFocus();
  }

  /** 确认文本输入弹窗 */
  private confirmPromptDialog(value: string): void {
    const kind: string = this.promptKind;
    this.promptController.close();
    if (kind === 'rename') {
      this.renameSelected(value);
    } else {
      this.createFolder(value);
    }
    this.restoreRootFocus();
  }

  /** 新建文件夹 */
  private async createFolder(name: string): Promise<void> {
    this.showNewFolder = false;
    this.syncModal();
    const clean: string = name.trim();
    if (clean.length === 0) {
      this.toast(Strings.text($r('app.string.toast_enter_folder_name').id));
      return;
    }
    const acc: CloudAccount = this.account;
    const parent: string = this.folderPath;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await CloudService.createFolder(acc, parent.length > 0 ? `${parent}/${clean}` : clean);
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(Strings.text($r('app.string.toast_folder_created').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_create').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 重命名选中项 */
  private async renameSelected(value: string): Promise<void> {
    this.showRename = false;
    this.syncModal();
    const target: CloudFile | null = this.renameFile !== null ? this.renameFile : this.selectedFile;
    const file: CloudFile | null = target;
    if (file === null) {
      return;
    }
    const clean: string = value.trim();
    if (clean.length === 0 || clean === file.name) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      const parent: string = this.parentPathOf(file.path);
      const targetPath: string = parent.length > 0 ? `${parent}/${clean}` : clean;
      const exists: boolean = await CloudService.exists(acc, targetPath);
      if (exists) {
        if (epoch === this.switchEpoch) {
          this.toast(Strings.text($r('app.string.toast_name_exists').id));
        }
        return;
      }
      await CloudService.moveItem(acc, file.path, targetPath, false);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.movePathTree(AccountStore.accountId(acc), file.path, targetPath);
      } catch (cacheError) {
        // 由下一次目录同步纠正
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.selectedFile = null;
      this.renameFile = null;
      this.syncModal();
      this.toast(Strings.text($r('app.string.toast_renamed').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_rename').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 切换收藏状态 */
  private async toggleFavorite(): Promise<void> {
    const file: CloudFile | null = this.selectedFile;
    if (file === null || this.isFavoritePending(file.path)) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    const next: boolean = !file.favorite;
    this.applyFavorite(file.path, next);
    this.setFavoritePending(file.path, true);
    this.selectedFile = null;
    this.syncModal();
    try {
      await FavoriteService.setFavorite(acc, file.path, next);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.updateFavorite(AccountStore.accountId(acc), file.path, next);
      } catch (cacheError) {
        // 缓存更新失败不影响收藏结果
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.toast(next ? Strings.text($r('app.string.toast_favorite_added').id) : Strings.text($r('app.string.toast_favorite_removed').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        this.applyFavorite(file.path, !next);
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_favorite').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.setFavoritePending(file.path, false);
      }
    }
  }

  /** 二次确认后删除 */
  private confirmDelete(): void {
    const file: CloudFile | null = this.selectedFile;
    if (file === null) {
      return;
    }
    const permanent: boolean = this.activeMode === 'trash';
    UiFeedback.confirm(this.getUIContext(), {
      title: permanent ? $r('app.string.dialog_permanent_delete_title')
        : $r('app.string.dialog_delete_file_title'),
      message: permanent ? $r('app.string.dialog_permanent_delete_message', file.name)
        : $r('app.string.dialog_delete_file_message', file.name),
      confirmText: $r('app.string.common_delete'),
      danger: true
    }, (): void => {
      this.deleteSelected();
    });
  }

  /** 执行删除 */
  private async deleteSelected(): Promise<void> {
    const file: CloudFile | null = this.selectedFile;
    if (file === null) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await CloudService.removeItem(acc, file);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.deletePathTree(AccountStore.accountId(acc), file.path);
      } catch (cacheError) {
        // 由下一次目录同步纠正
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.selectedFile = null;
      this.syncModal();
      this.toast(Strings.text($r('app.string.toast_deleted').id));
      await this.load();
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_delete').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 清洗文件名，避免非法字符 */
  private safeFileName(name: string): string {
    return name.split('/').join('_');
  }

  /** 下载选中文件到用户选择的位置 */
  private async downloadSelected(): Promise<void> {
    const file: CloudFile | null = this.selectedFile;
    if (file === null) {
      return;
    }
    await this.downloadItems([
      file.isDir ? DownloadService.folderZipItem(file) : DownloadService.fileItem(file)
    ]);
  }

  /** 详情面板的文件类型徽标 */
  private selectedBadge(): string {
    if (this.selectedFile === null) {
      return 'FILE';
    }
    return fileBadge(this.selectedFile.name, this.selectedFile.isDir, this.selectedFile.mimeType);
  }

  /** 详情面板的徽标颜色 */
  private selectedBadgeColor(): ResourceColor {
    if (this.selectedFile === null) {
      return AppTheme.textSecondary;
    }
    return fileAccent(this.selectedFile.name, this.selectedFile.isDir, this.selectedFile.mimeType);
  }

  /** 详情面板标题 */
  private selectedTitle(): string {
    return this.selectedFile === null ? '' : this.selectedFile.name;
  }

  /** 详情项动作可用性 */
  private selectedAvailability(): ActionAvailability {
    if (this.activeMode === 'trash') {
      return {
        favorite: false, activity: false, share: false, rename: false, download: false,
        move: false, copy: false, delete: true, remove: false, restore: true
      };
    }
    const file: CloudFile | null = this.selectedFile;
    if (file === null) {
      return {
        favorite: false, activity: false, share: false, rename: false, download: false,
        move: false, copy: false, delete: false, remove: false, restore: false
      };
    }
    return availabilityOfFile(file, this.account, this.sharingEnabled, this.reshareEnabled);
  }

  /** 详情项是否可重命名 */
  private selectedCanRename(): boolean {
    return this.selectedAvailability().rename;
  }

  /** 详情项是否可下载 */
  private selectedCanDownload(): boolean {
    return this.selectedAvailability().download;
  }

  /** 详情项是否可删除 */
  private selectedCanDelete(): boolean {
    return this.selectedAvailability().delete;
  }

  /** 详情面板的元信息（大小、修改时间等） */
  private selectedMeta(): string {
    const file: CloudFile | null = this.selectedFile;
    if (file === null) {
      return '';
    }
    if (this.activeMode === 'trash') {
      return file.permissions.length > 0
      ? Strings.text($r('app.string.label_original_location').id, [file.permissions])
      : Strings.text($r('app.string.value_deleted_project').id);
    }
    if (file.isDir) {
      return '';
    }
    return `${formatBytes(file.size)} · ${formatDateTime(file.modifiedAt)}`;
  }

  /** 详情面板的收藏状态 */
  private selectedIsFavorite(): boolean {
    return this.selectedFile !== null && this.selectedFile.favorite;
  }

  /** 收藏排序项文案 */
  private favoriteSortMenuLabel(label: string, key: string): string {
    if (this.favoriteSort !== key) {
      return label;
    }
    return `${label} ${this.favoriteAscending ? '↑' : '↓'}`;
  }

  /** 收藏菜单宽度 */
  private favoriteMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.menu_browse').id),
      `${Strings.text($r('app.string.filter_owner').id)}  ${this.favoriteOwnerLabel()}`,
      `${Strings.text($r('app.string.filter_modified').id)}  ${this.favoriteDateLabel()}`,
      `${Strings.text($r('app.string.filter_file_type').id)}  ${this.fileTypeLabel(this.favoriteTypeModes)}`,
      Strings.text($r('app.string.menu_view').id),
      Strings.text($r('app.string.view_list').id),
      Strings.text($r('app.string.view_grid').id),
      Strings.text($r('app.string.menu_sort').id),
      this.favoriteSortMenuLabel(Strings.text($r('app.string.sort_name').id), FILE_SORT_NAME),
      this.favoriteSortMenuLabel(Strings.text($r('app.string.sort_size').id), FILE_SORT_SIZE),
      this.favoriteSortMenuLabel(Strings.text($r('app.string.sort_date').id), FILE_SORT_DATE),
      Strings.text($r('app.string.menu_other').id),
      Strings.text($r('app.string.option_folders_first').id),
      Strings.text($r('app.string.option_show_hidden').id)
    ], 140, compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  /** 收藏页更多菜单 */
  FavoritesMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_browse').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.filter_owner').id), browseIconOf('owner'), false, AppTheme.accent, () => {
          this.openFavoriteOwnerFilter();
        }, this.favoriteOwnerLabel())
        this.CompactMenuItem(Strings.text($r('app.string.filter_modified').id), browseIconOf('date'), false, AppTheme.accent, () => {
          this.openFavoriteDateFilter();
        }, this.favoriteDateLabel())
        this.CompactMenuItem(Strings.text($r('app.string.filter_file_type').id), browseIconOf('fileType'), false,
          AppTheme.accent, () => {
            this.openFileTypeFilter('favorites');
          }, this.fileTypeLabel(this.favoriteTypeModes))
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_view').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.view_list').id), $r('sys.symbol.list_bullet'),
          this.favoriteLayout === 'list', AppTheme.textSecondary, () => {
            this.favoriteMenuVisible = false;
            this.setFavoriteLayout('list');
          })
        this.CompactMenuItem(Strings.text($r('app.string.view_grid').id), $r('sys.symbol.square_grid_2x2'),
          this.favoriteLayout === 'grid', AppTheme.textSecondary, () => {
            this.favoriteMenuVisible = false;
            this.setFavoriteLayout('grid');
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_sort').id)) } }) {
        this.CompactMenuItem(this.favoriteSortMenuLabel(Strings.text($r('app.string.sort_name').id), FILE_SORT_NAME),
          $r('sys.symbol.textformat'), this.favoriteSort === FILE_SORT_NAME,
          AppTheme.textSecondary, () => {
            this.favoriteMenuVisible = false;
            this.setFavoriteSort(FILE_SORT_NAME);
          })
        this.CompactMenuItem(this.favoriteSortMenuLabel(Strings.text($r('app.string.sort_size').id), FILE_SORT_SIZE),
          $r('sys.symbol.ruler'),
          this.favoriteSort === FILE_SORT_SIZE, AppTheme.textSecondary, () => {
            this.favoriteMenuVisible = false;
            this.setFavoriteSort(FILE_SORT_SIZE);
          })
        this.CompactMenuItem(this.favoriteSortMenuLabel(Strings.text($r('app.string.sort_date').id), FILE_SORT_DATE),
          $r('sys.symbol.calendar'), this.favoriteSort === FILE_SORT_DATE,
          AppTheme.textSecondary, () => {
            this.favoriteMenuVisible = false;
            this.setFavoriteSort(FILE_SORT_DATE);
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_other').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.option_folders_first').id), $r('sys.symbol.arrow_up_to_line'),
          this.favoriteDirectoryOnTop, AppTheme.accent, () => {
            this.favoriteMenuVisible = false;
            this.favoriteDirectoryOnTop = !this.favoriteDirectoryOnTop;
            this.saveFavoritePrefs();
          })
        this.CompactMenuItem(Strings.text($r('app.string.option_show_hidden').id),
          this.favoriteHiddenFiles ? $r('sys.symbol.eye') : $r('sys.symbol.eye_slash'),
          this.favoriteHiddenFiles, AppTheme.textSecondary, () => {
            this.favoriteMenuVisible = false;
            this.favoriteHiddenFiles = !this.favoriteHiddenFiles;
            this.saveFavoritePrefs();
          })
      }
    }
    .width(this.favoriteMenuWidth())
    .radius(18)
    .font({
      size: 13,
      family: 'HarmonyOS Sans',
      weight: FontWeight.Regular
    })
    .menuItemDivider({ strokeWidth: LengthMetrics.vp(0) })
    .menuItemGroupDivider({ strokeWidth: LengthMetrics.vp(0) })
  }

  /** 切换收藏布局并保存 */
  private setFavoriteLayout(layout: string): void {
    this.favoriteLayout = layout;
    this.saveFavoritePrefs();
  }

  /** 切换收藏排序并保存 */
  private setFavoriteSort(sort: string): void {
    if (sort !== FILE_SORT_NAME && sort !== FILE_SORT_SIZE &&
      sort !== FILE_SORT_DATE) {
      return;
    }
    if (this.favoriteSort === sort) {
      this.favoriteAscending = !this.favoriteAscending;
    } else {
      this.favoriteSort = sort;
      this.favoriteAscending = true;
    }
    this.saveFavoritePrefs();
  }

  /** 保存收藏偏好 */
  private saveFavoritePrefs(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    AccountStore.saveFavoritePreferences(context, this.account, this.favoriteLayout,
      this.favoriteSort, this.favoriteAscending, this.favoriteDirectoryOnTop,
      this.favoriteHiddenFiles);
  }

  @Builder
  /** 紧凑分组标题 */
  CompactMenuGroupHeader(label: string) {
    CompactMenuHeader({ label: label })
  }

  @Builder
  /** 紧凑菜单行内容 */
  CompactMenuItemContent(label: string, icon: Resource, checked: boolean, color: ResourceColor,
    trailing: string = '') {
    BrowseMenuRow({
      label: label,
      icon: icon,
      checked: checked,
      color: color,
      danger: false,
      trailing: trailing,
      imageIcon: false
    })
  }

  @Builder
  /** 紧凑菜单项：固定 34vp 行高，选中态使用右侧对勾 */
  CompactMenuItem(label: string, icon: Resource, checked: boolean,
    color: ResourceColor, action: () => void, trailing: string = '') {
    MenuItem(() => {
      this.CompactMenuItemContent(label, icon, checked, color, trailing)
    })
      .onClick(action)
  }

  /** 当前排序项附带升降序箭头 */
  private sortMenuLabel(label: string, key: string): string {
    if (this.fileSort !== key) {
      return label;
    }
    return `${label} ${this.fileAscending ? '↑' : '↓'}`;
  }

  /** 文件菜单宽度 */
  private fileMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.menu_browse').id),
      `${Strings.text($r('app.string.filter_owner').id)}  ${this.fileOwnerLabel()}`,
      `${Strings.text($r('app.string.filter_modified').id)}  ${this.fileDateLabel()}`,
      `${Strings.text($r('app.string.filter_file_type').id)}  ${this.fileTypeLabel(this.fileTypeModes)}`,
      Strings.text($r('app.string.menu_view').id),
      Strings.text($r('app.string.view_list').id),
      Strings.text($r('app.string.view_grid').id),
      Strings.text($r('app.string.menu_sort').id),
      this.sortMenuLabel(Strings.text($r('app.string.sort_name').id), FILE_SORT_NAME),
      this.sortMenuLabel(Strings.text($r('app.string.sort_size').id), FILE_SORT_SIZE),
      this.sortMenuLabel(Strings.text($r('app.string.sort_date').id), FILE_SORT_DATE),
      Strings.text($r('app.string.menu_other').id),
      Strings.text($r('app.string.option_folders_first').id),
      Strings.text($r('app.string.option_favorites_first').id),
      Strings.text($r('app.string.option_show_hidden').id)
    ], 140, compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  FileFilterSheet() {
    if (this.filterSheetTarget === 'favorites') {
      this.FavoriteFilterSheet()
    } else {
      MediaBrowseSheet({
        kind: this.fileFilterSheetKind,
        account: this.account,
        fetchFromServer: false,
        folderOwners: this.ownerCandidateUsers,
        dateTitle: Strings.text($r('app.string.filter_modified').id),
        typeVariant: 'file',
        folderPaths: this.filePathRoots,
        dateStartMs: this.fileDateStartMs,
        dateEndMs: this.fileDateEndMs,
        datePreset: this.fileDatePreset,
        ownerIds: this.fileOwnerIds,
        ownerNames: this.fileOwnerNames,
        mediaTypeModes: $fileTypeModes,
        onOwnerToggle: (item: ShareeItem): void => {
          this.toggleFileOwner(item);
        },
        onOwnerClose: (): void => {
          this.closeFileFilterSheet();
        },
        onOwnerClear: (): void => {
          this.applyFileOwnerSelection([], []);
        },
        onFolderSelect: (paths: string[], scope: string): void => {
        },
        onFolderCancel: (): void => {
          this.closeFileFilterSheet();
        },
        onDateApply: (startMs: number, endMs: number): void => {
          this.applyFileDateFilter(startMs, endMs);
        },
        onDateCancel: (): void => {
          this.closeFileFilterSheet();
        },
        onDatePreset: (preset: string): void => {
          this.fileDatePreset = preset;
        },
        onTypeToggle: (): void => {
          this.onFileTypeToggled();
        },
        onTypeCancel: (): void => {
          this.closeFileFilterSheet();
        }
      })
    }
  }

  @Builder
  /** 收藏页筛选面板（复用文件页组件） */
  FavoriteFilterSheet() {
    MediaBrowseSheet({
      kind: this.fileFilterSheetKind,
      account: this.account,
      fetchFromServer: false,
      folderOwners: this.ownerCandidateUsers,
      dateTitle: Strings.text($r('app.string.filter_modified').id),
      typeVariant: 'file',
      folderPaths: this.favoritePathRoots,
      dateStartMs: this.favoriteDateStartMs,
      dateEndMs: this.favoriteDateEndMs,
      datePreset: this.favoriteDatePreset,
      ownerIds: this.favoriteOwnerIds,
      ownerNames: this.favoriteOwnerNames,
      mediaTypeModes: $favoriteTypeModes,
      onOwnerToggle: (item: ShareeItem): void => {
        this.toggleFavoriteOwner(item);
      },
      onOwnerClose: (): void => {
        this.closeFileFilterSheet();
      },
      onOwnerClear: (): void => {
        this.applyFavoriteOwnerSelection([], []);
      },
      onFolderSelect: (paths: string[], scope: string): void => {
      },
      onFolderCancel: (): void => {
        this.closeFileFilterSheet();
      },
      onDateApply: (startMs: number, endMs: number): void => {
        this.applyFavoriteDateFilter(startMs, endMs);
      },
      onDateCancel: (): void => {
        this.closeFileFilterSheet();
      },
      onDatePreset: (preset: string): void => {
        this.favoriteDatePreset = preset;
      },
      onTypeToggle: (): void => {
        this.onFileTypeToggled();
      },
      onTypeCancel: (): void => {
        this.closeFileFilterSheet();
      }
    })
  }

  @Builder
  /** 文件页浏览、视图、排序与其他菜单 */
  FileMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_browse').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.filter_owner').id), browseIconOf('owner'), false, AppTheme.accent, () => {
          this.openFileOwnerFilter();
        }, this.fileOwnerLabel())
        this.CompactMenuItem(Strings.text($r('app.string.filter_modified').id), browseIconOf('date'), false, AppTheme.accent, () => {
          this.openFileDateFilter();
        }, this.fileDateLabel())
        this.CompactMenuItem(Strings.text($r('app.string.filter_file_type').id), browseIconOf('fileType'), false,
          AppTheme.accent, () => {
            this.openFileTypeFilter('files');
          }, this.fileTypeLabel(this.fileTypeModes))
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_view').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.view_list').id), $r('sys.symbol.list_bullet'),
          this.fileLayout === 'list', AppTheme.textSecondary, () => {
            this.fileMenuVisible = false;
            this.setFileLayout('list');
          })
        this.CompactMenuItem(Strings.text($r('app.string.view_grid').id), $r('sys.symbol.square_grid_2x2'),
          this.fileLayout === 'grid', AppTheme.textSecondary, () => {
            this.fileMenuVisible = false;
            this.setFileLayout('grid');
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_sort').id)) } }) {
        this.CompactMenuItem(this.sortMenuLabel(Strings.text($r('app.string.sort_name').id), FILE_SORT_NAME), $r('sys.symbol.textformat'),
          this.fileSort === FILE_SORT_NAME, AppTheme.textSecondary, () => {
            this.fileMenuVisible = false;
            this.setFileSort(FILE_SORT_NAME);
          })
        this.CompactMenuItem(this.sortMenuLabel(Strings.text($r('app.string.sort_size').id), FILE_SORT_SIZE),
          $r('sys.symbol.ruler'),
          this.fileSort === FILE_SORT_SIZE, AppTheme.textSecondary, () => {
            this.fileMenuVisible = false;
            this.setFileSort(FILE_SORT_SIZE);
          })
        this.CompactMenuItem(this.sortMenuLabel(Strings.text($r('app.string.sort_date').id), FILE_SORT_DATE), $r('sys.symbol.calendar'),
          this.fileSort === FILE_SORT_DATE, AppTheme.textSecondary, () => {
            this.fileMenuVisible = false;
            this.setFileSort(FILE_SORT_DATE);
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_other').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.option_folders_first').id), $r('sys.symbol.arrow_up_to_line'),
          this.fileDirectoryOnTop, AppTheme.accent, () => {
            this.fileMenuVisible = false;
            this.fileDirectoryOnTop = !this.fileDirectoryOnTop;
            this.saveFilePrefs();
          })
        this.CompactMenuItem(Strings.text($r('app.string.option_favorites_first').id), $r('sys.symbol.star'),
          this.fileFavoriteOnTop, AppTheme.warning, () => {
            this.fileMenuVisible = false;
            this.fileFavoriteOnTop = !this.fileFavoriteOnTop;
            this.saveFilePrefs();
          })
        this.CompactMenuItem(Strings.text($r('app.string.option_show_hidden').id),
          this.fileHiddenFiles ? $r('sys.symbol.eye') : $r('sys.symbol.eye_slash'),
          this.fileHiddenFiles, AppTheme.textSecondary, () => {
            this.fileMenuVisible = false;
            this.fileHiddenFiles = !this.fileHiddenFiles;
            this.saveFilePrefs();
          })
      }
    }
    .width(this.fileMenuWidth())
    .radius(18)
    .font({
      size: 13,
      family: 'HarmonyOS Sans',
      weight: FontWeight.Regular
    })
    .menuItemDivider({ strokeWidth: LengthMetrics.vp(0) })
    .menuItemGroupDivider({ strokeWidth: LengthMetrics.vp(0) })
  }

  @Builder
  /** 加号菜单行内容 */
  PlusMenuRowContent(label: string, icon: Resource, enabled: boolean) {
    Row({ space: 10 }) {
      Image(icon)
        .width(16)
        .height(16)
      Text(label)
        .fontSize(AppType.sub)
        .fontColor(AppTheme.textPrimary)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(38)
    .padding({ left: 8, right: 8 })
    .opacity(enabled ? 1 : 0.4)
  }

  @Builder
  /** 加号菜单行 */
  PlusMenuRow(label: string, icon: Resource, action: () => void, enabled: boolean = true) {
    MenuItem(() => {
      this.PlusMenuRowContent(label, icon, enabled)
    })
      .enabled(enabled)
      .onClick(action)
  }

  /** 加号菜单宽度 */
  private plusMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.action_upload_local').id),
      Strings.text($r('app.string.action_upload_folder').id),
      Strings.text($r('app.string.action_new_folder').id),
      Strings.text($r('app.string.action_new_text').id),
      Strings.text($r('app.string.action_new_docx').id),
      Strings.text($r('app.string.action_new_xlsx').id),
      Strings.text($r('app.string.action_new_pptx').id)
    ], 140, compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  /** 加号菜单：上传与新建 */
  PlusMenu() {
    Menu() {
      this.PlusMenuRow(Strings.text($r('app.string.action_upload_local').id), $r('app.media.ic_upload'), () => {
        this.plusMenuVisible = false;
        this.pickAndUploadFiles(this.folderPath);
      }, this.currentFolderCanCreateFile())
      this.PlusMenuRow(Strings.text($r('app.string.action_upload_folder').id), $r('app.media.ic_ft_folder'), () => {
        this.plusMenuVisible = false;
        this.pickAndUploadFolder(this.folderPath);
      }, this.currentFolderCanCreateFile() && this.currentFolderCanCreateFolder())
      this.PlusMenuRow(Strings.text($r('app.string.action_new_folder').id), $r('app.media.ic_ft_folder'), () => {
        this.plusMenuVisible = false;
        this.openNewFolderPrompt();
      }, this.currentFolderCanCreateFolder())
      this.PlusMenuRow(Strings.text($r('app.string.action_new_text').id), $r('app.media.ic_ft_text'), () => {
        this.plusMenuVisible = false;
        this.createTextFile();
      }, this.currentFolderCanCreateFile())
      this.PlusMenuRow(Strings.text($r('app.string.action_new_docx').id), $r('app.media.ic_ft_x_office_document'), () => {
        this.plusMenuVisible = false;
        this.createOfficeExact('docx');
      }, this.currentFolderCanCreateFile())
      this.PlusMenuRow(Strings.text($r('app.string.action_new_xlsx').id), $r('app.media.ic_ft_x_office_spreadsheet'), () => {
        this.plusMenuVisible = false;
        this.createOfficeExact('xlsx');
      }, this.currentFolderCanCreateFile())
      this.PlusMenuRow(Strings.text($r('app.string.action_new_pptx').id), $r('app.media.ic_ft_x_office_presentation'), () => {
        this.plusMenuVisible = false;
        this.createOfficeExact('pptx');
      }, this.currentFolderCanCreateFile())
    }
    .width(this.plusMenuWidth())
    .radius(18)
    .font({
      size: 13,
      family: 'HarmonyOS Sans',
      weight: FontWeight.Regular
    })
    .menuItemDivider({ strokeWidth: LengthMetrics.vp(0) })
  }

  @Builder
  /** 仅数量副标题 */
  PlainSubtitle() {
    Text(this.headerSubtitle())
      .fontSize(AppType.caption)
      .fontColor(AppTheme.textSecondary)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  /** 数量 + 可点击上级路径 */
  PathSubtitle() {
    Row({ space: 4 }) {
      Text(this.headerSubtitle())
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .accessibilityText($r('app.string.a11y_parent_folder'))
    .onClick(() => {
      this.pathMenuVisible = true;
    })
    .bindMenu(this.pathMenuVisible, this.PathMenu, {
      placement: Placement.BottomLeft,
      enableArrow: false,
      onDisappear: () => {
        this.pathMenuVisible = false;
      }
    })
  }

  @Builder
  /** 上级路径菜单 */
  PathMenu() {
    Menu() {
      MenuItemGroup({ header: Strings.text($r('app.string.menu_path').id) }) {
        ForEach(this.parentCrumbs(), (crumb: PathCrumb) => {
          MenuItem({
            content: crumb.label,
            startIcon: crumb.depth === 0 ? $r('app.media.ic_cloud') : $r('app.media.ic_folder')
          })
            .onClick(() => {
              this.jumpCrumb(crumb.depth);
            })
        }, (crumb: PathCrumb) => `${crumb.depth}-${crumb.label}`)
      }
    }
    .width(240)
  }

  @Builder
  /** 顶部操作：搜索 + 更多/新建 */
  HeaderActions() {
    AppIconButton({
      icon: $r('sys.symbol.magnifyingglass'),
      label: $r('app.string.a11y_search'),
      buttonSize: 40,
      iconSize: AppType.titleMd,
      onTap: (): void => {
        this.beginSearch();
      }
    })
    if (this.activeMode === 'files' || this.activeMode === 'favorites') {
      SelectModeButton({
        onSelect: (): void => this.enterSelectionMode()
      })
    }
    if (this.activeMode === 'favorites') {
      Stack() {
        SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
          .fontSize(AppType.titleMd)
          .fontColor([AppTheme.textPrimary])
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(AppTheme.surfaceAlt)
    .useEffect(true)
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .accessibilityText($r('app.string.common_more_actions'))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.favoriteMenuVisible = true;
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.favoriteMenuVisible = true;
    })
      .bindMenu(this.favoriteMenuVisible, this.FavoritesMenu, {
        placement: Placement.BottomRight,
        enableArrow: false,
        onDisappear: () => {
          this.favoriteMenuVisible = false;
        }
      })
    }
    if (this.activeMode === 'files') {
      Stack() {
        SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
          .fontSize(AppType.titleMd)
          .fontColor([AppTheme.textPrimary])
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(AppTheme.surfaceAlt)
    .useEffect(true)
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .accessibilityText($r('app.string.common_more_actions'))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.fileMenuVisible = true;
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.fileMenuVisible = true;
    })
      .bindMenu(this.fileMenuVisible, this.FileMenu, {
        placement: Placement.BottomRight,
        enableArrow: false,
        onDisappear: () => {
          this.fileMenuVisible = false;
        }
      })
    }
  }

  @Builder
  /** 右下角悬浮新建按钮：不可创建时为正常蓝色 50% 透明度，滚动时淡出缩小，停止后淡入恢复 */
  FooterFab() {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r('sys.symbol.plus'))
        .fontSize(22)
        .fontColor([Color.White])
    }
    .width(FAB_SIZE)
    .height(FAB_SIZE)
    .borderRadius(FAB_SIZE / 2)
    .backgroundColor(AppTheme.accent)
    .shadow({ radius: 14, color: 'rgba(0, 118, 181, 0.32)', offsetX: 0, offsetY: 6 })
    .opacity(this.footerFabOpacity())
    .scale({ x: this.fabVisible ? 1 : 0.8, y: this.fabVisible ? 1 : 0.8 })
    .animation({ duration: 180, curve: Curve.EaseOut })
    .hoverEffect(this.currentFolderCanCreate() ? HoverEffect.Highlight : HoverEffect.None)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: Color.White })
      }
    })
    .accessibilityText(this.currentFolderCanCreate()
      ? $r('app.string.a11y_new') : $r('app.string.folder_no_write_permission'))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && this.currentFolderCanCreate());
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.openPlusMenu();
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.openPlusMenu();
    })
    .bindMenu(this.plusMenuVisible, this.PlusMenu, {
      placement: Placement.TopRight,
      enableArrow: false,
      onDisappear: () => {
        this.plusMenuVisible = false;
      }
    })
  }

  @Builder
  /** 悬浮标题栏（返回、标题、路径菜单、搜索与新建入口） */
  HeaderBar() {
    if (this.selecting) {
      SelectionHeader({
        topInset: this.topInset,
        title: this.titleText(),
        subtitle: this.headerSubtitle(),
        items: this.selectionMenuItems(),
        allSelected: this.allSelected(),
        selectAllEnabled: this.allSelectablePaths().length > 0 && !this.busy,
        onExit: (): void => this.exitSelection(),
        onSelectAll: (): void => this.toggleSelectAll(),
        onAction: (key: string): void => this.onSelectionAction(key)
      })
    } else {
      Stack({ alignContent: Alignment.TopEnd }) {
        TabHeader({
          title: this.titleText(),
          subtitle: this.headerSubtitle(),
          topInset: this.topInset,
          showBack: this.canGoBack() || this.activeMode === 'trash',
          onBack: (): void => {
            if (this.canGoBack()) {
              this.goBackOneLevel();
            } else {
              this.onExitMode();
            }
          },
          titleClickable: this.canOpenPathMenu(),
          trailingWidth: tabHeaderActionsWidth(this.activeMode === 'files' ? 3
            : (this.activeMode === 'favorites' ? 3 : 1)),
          onTitleTap: (): void => {
            this.pathMenuVisible = true;
          }
        })
        Row({ space: 8 }) {
          this.HeaderActions()
        }
        .padding({ right: 16, top: this.topInset + 8 })
      }
      .width('100%')
    }
  }

  @Builder
  /** 收藏网格 */
  FavoritesGrid() {
    Grid() {
      ForEach(this.visibleItems(), (item: CloudFile, index: number) => {
        GridItem() {
          FileGridCell({
            file: item,
            account: this.account,
            itemId: 'files-item-' + index,
            inheritedFolderState: this.lastFolderState(this.favoriteFolderStates),
            favoritePending: this.isFavoritePending(item.path),
            selecting: this.selecting,
            selected: this.isSelected(item.path),
            onTap: (file: CloudFile) => this.onFileTap(file),
            onModifierTap: (file: CloudFile, ctrl: boolean, shift: boolean): boolean => this.onFileModifierTap(file, ctrl, shift),
            onDragBegin: (file: CloudFile) => this.beginDragItem(file),
            onDropOnFolder: (folder: CloudFile) => this.dropIntoFolder(folder),
            menuItems: this.actionEntriesFor(item),
            onMenuAction: (key: string): void => this.onItemMenuAction(item, key),
            onLongPress: (file: CloudFile) => this.onFileLongPress(file)
          })
        }
      }, (item: CloudFile): string => `${item.hrefPath}|${item.etag}|${item.favorite}`)
    }
    .columnsTemplate(this.columnsTemplateOf(this.fileGridColumns()))
    .columnsGap(8)
    .rowsGap(8)
    .width('100%')
    .height('100%')
    .padding({ top: 6, bottom: 6 })
    .scrollBar(scrollBarState(this.windowWidth))
    .edgeEffect(EdgeEffect.Spring)
    .cachedCount(6)
  }

  @Builder
  /** 文件页网格 */
  FilesGrid() {
    Grid() {
      ForEach(this.visibleItems(), (item: CloudFile, index: number) => {
        GridItem() {
          FileGridCell({
            file: item,
            account: this.account,
            itemId: 'files-item-' + index,
            inheritedFolderState: this.currentFolderVisualState(),
            favoritePending: this.isFavoritePending(item.path),
            selecting: this.selecting,
            selected: this.isSelected(item.path),
            onTap: (file: CloudFile) => this.onFileTap(file),
            onModifierTap: (file: CloudFile, ctrl: boolean, shift: boolean): boolean => this.onFileModifierTap(file, ctrl, shift),
            onDragBegin: (file: CloudFile) => this.beginDragItem(file),
            onDropOnFolder: (folder: CloudFile) => this.dropIntoFolder(folder),
            menuItems: this.actionEntriesFor(item),
            onMenuAction: (key: string): void => this.onItemMenuAction(item, key),
            onLongPress: (file: CloudFile) => this.onFileLongPress(file)
          })
        }
      }, (item: CloudFile): string => `${item.path}|${item.etag}|${item.favorite}`)
    }
    .columnsTemplate(this.columnsTemplateOf(this.fileGridColumns()))
    .columnsGap(8)
    .rowsGap(8)
    .width('100%')
    .height('100%')
    .padding({ top: 6, bottom: 6 })
    .contentEndOffset(this.listBottomOffset())
    .scrollBar(scrollBarState(this.windowWidth))
    .edgeEffect(EdgeEffect.Spring)
    .cachedCount(6)
    .onDidScroll(() => {
      this.setFabVisible(false);
    })
    .onScrollStop(() => {
      this.setFabVisible(true);
    })
    .parallelGesture(PinchGesture({ fingers: 2 })
      .onActionEnd((event: GestureEvent) => {
        if (event.scale > 1.08) {
          this.changeColumns(1);
        } else if (event.scale < 0.92) {
          this.changeColumns(-1);
        }
      }))
  }

  @Builder
  /** 文件列表区域（下拉刷新 + 首项搜索框） */
  ListPanel() {
    Column() {
      Refresh({ refreshing: this.refreshing }) {
        if (this.activeMode === 'favorites' && this.favoriteLayout === 'grid') {
          this.FavoritesGrid()
        } else if (this.activeMode === 'files' && this.fileLayout === 'grid') {
          this.FilesGrid()
        } else {
          List({ space: 2 }) {
            ForEach(this.visibleItems(), (item: CloudFile, index: number) => {
              ListItem() {
                CloudFileRow({
                  file: item,
                  account: this.account,
                  itemId: 'files-item-' + index,
                  inheritedFolderState: this.currentFolderVisualState(),
                  favoritePending: this.isFavoritePending(item.path),
                  selecting: this.selecting,
                  selected: this.isSelected(item.path),
                  onTap: (file: CloudFile) => this.onFileTap(file),
            onModifierTap: (file: CloudFile, ctrl: boolean, shift: boolean): boolean => this.onFileModifierTap(file, ctrl, shift),
            onDragBegin: (file: CloudFile) => this.beginDragItem(file),
            onDropOnFolder: (folder: CloudFile) => this.dropIntoFolder(folder),
                  menuItems: this.actionEntriesFor(item),
                  onMenuAction: (key: string): void => this.onItemMenuAction(item, key),
                  onLongPress: (file: CloudFile) => this.onFileLongPress(file)
                })
              }
            }, (item: CloudFile) => `${item.hrefPath}|${item.etag}|${item.favorite}`)
          }
          .width('100%')
          .height('100%')
          .padding({ top: 6, bottom: 6 })
          .contentEndOffset(this.listBottomOffset())
          .scrollBar(scrollBarState(this.windowWidth))
          .edgeEffect(EdgeEffect.Spring)
          .cachedCount(6)
          .onDidScroll(() => {
            this.setFabVisible(false);
          })
          .onScrollStop(() => {
            this.setFabVisible(true);
          })
        }
      }
      .onRefreshing(() => {
        this.refreshing = true;
        this.load();
      })
      .layoutWeight(1)
    }
    .layoutWeight(1)
    .width('100%')
    .padding({
      left: 16,
      right: 16,
      top: 6,
      bottom: 0
    })
  }

  @Builder
  /** 统一搜索结果面板 */
  SearchPanel() {
    Column() {
      List({ space: 2 }) {
        if (this.searchLoading && this.visibleSearchResults().length === 0) {
          ListItem() {
            Row({ space: 8 }) {
              LoadingProgress()
                .width(16)
                .height(16)
                .color(AppTheme.accent)
              Text($r('app.string.search_searching_server'))
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.textSecondary)
            }
            .width('100%')
            .padding({ left: 12, top: 10, bottom: 6 })
          }
        }
          if (this.localSearchItems().length > 0) {
            ListItem() {
              Text($r('app.string.search_this_folder'))
                .fontSize(AppType.caption)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
                .padding({ left: 12, top: 8, bottom: 4 })
            }
            ForEach(this.localSearchItems(), (item: CloudFile, index: number) => {
              ListItem() {
                CloudFileRow({
                  file: item,
                  account: this.account,
                  itemId: 'search-local-' + index,
                  favoritePending: this.isFavoritePending(item.path),
                  onTap: (file: CloudFile) => this.openSearchItem(file),
                  menuItems: this.actionEntriesFor(item),
                  onMenuAction: (key: string): void => this.onItemMenuAction(item, key)
                })
              }
            }, (item: CloudFile): string => `local|${item.path}|${item.etag}`)
          }
          if (this.visibleSearchResults().length > 0) {
            ListItem() {
              Text($r('app.string.search_server_files'))
                .fontSize(AppType.caption)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
                .padding({ left: 12, top: 10, bottom: 4 })
            }
            ForEach(this.visibleSearchResults(), (item: CloudFile, index: number) => {
              ListItem() {
                CloudFileRow({
                  file: item,
                  account: this.account,
                  itemId: 'search-server-' + index,
                  favoritePending: this.isFavoritePending(item.path),
                  onTap: (file: CloudFile) => this.openSearchItem(file),
                  menuItems: this.actionEntriesFor(item),
                  onMenuAction: (key: string): void => this.onItemMenuAction(item, key)
                })
              }
            }, (item: CloudFile): string => `server|${item.path}|${item.etag}`)
          }
          if (this.searchError.length > 0) {
            ListItem() {
              Text(this.searchError)
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.danger)
                .width('100%')
                .padding({ left: 12, top: 12, bottom: 12 })
            }
          }
          if (this.searchHasMore) {
            ListItem() {
              Button(this.searchLoading ? $r('app.string.loading_generic') : $r('app.string.action_load_more'))
                .width('100%')
                .height(42)
                .fontSize(AppType.sub)
                .fontColor(AppTheme.accent)
                .backgroundColor(AppTheme.accentSoft)
                .borderRadius(14)
                .enabled(!this.searchLoading)
                .onClick(() => this.loadMoreSearch())
            }
          }
          if (!this.searchLoading && this.localSearchItems().length === 0 &&
            this.visibleSearchResults().length === 0 && this.searchError.length === 0) {
            ListItem() {
              Column({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.magnifyingglass'))
                  .fontSize(28)
                  .fontColor([AppTheme.textTertiary])
                Text($r('app.string.search_no_files'))
                  .fontSize(AppType.sub)
                  .fontColor(AppTheme.textSecondary)
                Text($r('app.string.search_try_other'))
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.textTertiary)
              }
              .width('100%')
              .padding({ top: 40, bottom: 40 })
            }
          }
        }
        .width('100%')
        .height('100%')
        .padding({ top: 6, bottom: 6 })
        .contentEndOffset(this.listBottomOffset())
        .scrollBar(scrollBarState(this.windowWidth))
        .edgeEffect(EdgeEffect.Spring)
        .cachedCount(6)
    }
    .layoutWeight(1)
    .width('100%')
    .padding({
      left: 16,
      right: 16,
      top: 6,
      bottom: 0
    })
  }

  @Builder
  /** 文件夹动态底部面板 */
  FolderActivitySheet() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
          Stack() {
            Image($r('app.media.ic_activity'))
              .width(18)
              .height(18)
              .fillColor(AppTheme.accent)
          }
          .width(36)
          .height(36)
          .borderRadius(12)
          .backgroundColor(AppTheme.accentFaint)

          Column({ space: 2 }) {
            Text($r('app.string.activity_title'))
              .fontSize(AppType.headline)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textPrimary)
            if (this.activityFile !== null) {
              Text($r('app.string.label_source_item', this.activityFile.name))
                .fontSize(AppType.caption)
                .fontColor(AppTheme.textTertiary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Text(this.activityCountText())
            .fontSize(AppType.caption)
            .fontColor(this.activityError.length > 0 ? AppTheme.danger : AppTheme.textSecondary)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor(AppTheme.inputBackground)

          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_close'),
            buttonSize: 32,
            iconSize: AppType.bodySm,
            buttonBackground: AppTheme.inputBackground,
            onTap: (): void => {
              this.closeActivity();
            }
          })
        }
        .width('100%')

        if (this.activityLoading) {
          Column({ space: 10 }) {
            LoadingProgress()
              .width(26)
              .height(26)
              .color(AppTheme.accent)
            Text($r('app.string.activity_loading'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.activityError.length > 0) {
          Column({ space: 10 }) {
            Image($r('app.media.ic_activity'))
              .width(30)
              .height(30)
              .fillColor(AppTheme.danger)
            Text(this.activityError)
              .fontSize(AppType.captionLg)
              .lineHeight(18)
              .fontColor(AppTheme.textSecondary)
              .textAlign(TextAlign.Center)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Button($r('app.string.common_retry'))
              .height(34)
              .fontSize(AppType.captionLg)
              .fontColor(Color.White)
              .backgroundColor(AppTheme.accent)
              .borderRadius(12)
              .padding({ left: 18, right: 18 })
              .onClick(() => {
                if (this.activityFile !== null) {
                  this.openFolderActivity(this.activityFile);
                }
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.folderActivities.length === 0) {
          Column({ space: 8 }) {
            Image($r('app.media.ic_activity'))
              .width(34)
              .height(34)
              .fillColor(AppTheme.textTertiary)
            Text($r('app.string.activity_empty'))
              .fontSize(AppType.bodySm)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textSecondary)
            Text(this.activityFile !== null && this.activityFile.isDir
              ? $r('app.string.activity_folder_none')
              : $r('app.string.activity_file_none'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: 8 }) {
            ForEach(this.folderActivities, (entry: ActivityEntry) => {
              ListItem() {
                Column() {
                  ActivityMetaRow({ account: this.account, entry: entry })
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .borderRadius(16)
                .backgroundColor(AppTheme.surfaceCard)
              }
            }, (entry: ActivityEntry) => entry.id)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(scrollBarState(this.windowWidth))
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 24 })
      .backgroundColor(AppTheme.pageBackground)
  }

  /** 关闭移动/复制目标目录选择弹窗 */
  private closeMovePicker(): void {
    this.showPathDialog = false;
    this.showTransferConflict = false;
    this.transferConflictToPath = '';
    this.transferConflictFolder = '';
    this.actionFile = null;
    this.syncModal();
    this.restoreRootFocus();
  }
  /** 忙碌浮层卡片宽度：仅加载时紧凑方卡，有文案/进度时加宽 */
  private busyCardWidth(): number {
    const hasDetail: boolean = this.downloadLabel.length > 0 || this.downloadPercent >= 0 ||
      this.downloadIndeterminate || this.downloadCanCancel;
    if (!hasDetail) {
      return 112;
    }
    return Math.min(260, Math.max(200, this.windowWidth - 96));
  }
  @Builder
  /** 全局忙碌遮罩（下载/上传等操作显示进度） */
  BusyOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 14 }) {
        if (this.downloadLabel.length > 0) {
          Row() {
            Text(this.downloadLabel)
              .layoutWeight(1)
              .fontSize(AppType.bodySm)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textPrimary)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (!this.downloadIndeterminate && this.downloadPercent >= 0) {
              Text(this.downloadPercent + '%')
                .fontSize(AppType.sub)
                .fontWeight(FontWeight.Bold)
                .fontColor(AppTheme.accent)
                .margin({ left: 10 })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        } else if (this.downloadPercent >= 0 && !this.downloadIndeterminate) {
          Text(this.downloadPercent + '%')
            .fontSize(AppType.sub)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.accent)
            .alignSelf(ItemAlign.Center)
        }
        if (!this.downloadIndeterminate && this.downloadPercent >= 0) {
          Progress({ value: this.downloadPercent, total: 100, type: ProgressType.Linear })
            .width('100%')
            .height(6)
            .color(AppTheme.accent)
            .backgroundColor(AppTheme.accentSoft)
            .borderRadius(3)
            .style({ strokeWidth: 6, enableSmoothEffect: true })
        } else {
          LoadingProgress()
            .width(this.downloadIndeterminate ? 26 : 30)
            .height(this.downloadIndeterminate ? 26 : 30)
            .color(AppTheme.accent)
            .alignSelf(ItemAlign.Center)
        }
        if (this.downloadCanCancel) {
          Button($r('app.string.common_cancel'))
            .width('100%')
            .height(36)
            .fontSize(AppType.bodySm)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.accent)
            .backgroundColor(AppTheme.accentFaint)
            .borderRadius(18)
            .onClick(() => this.cancelDownload())
        }
      }
      .width(this.busyCardWidth())
      .padding({ left: 20, right: 20, top: 20, bottom: 18 })
      .borderRadius(AppTheme.radiusLarge)
      .backgroundColor(AppTheme.sheet)
      .border({ width: 1, color: AppTheme.strokeSoft })
      .shadow(AppTheme.shadow)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.overlay)
  }

  /* ---------- 键盘快捷键（PC 键鼠） ---------- */

  /** 当前是否网格布局（用于方向键步长） */
  private keyboardGridLayout(): boolean {
    if (this.activeMode === 'files') {
      return this.fileLayout === 'grid';
    }
    if (this.activeMode === 'favorites') {
      return this.favoriteLayout === 'grid';
    }
    return false;
  }

  /** 全选当前可见项 */
  private selectAllShortcut(): void {
    if (this.activeMode !== 'files' && this.activeMode !== 'favorites') {
      return;
    }
    if (this.searchMode()) {
      return;
    }
    const paths: string[] = this.allSelectablePaths();
    if (paths.length === 0) {
      return;
    }
    this.selecting = true;
    this.selectedPaths = paths;
    this.syncModal();
  }

  /** F2 重命名：优先唯一选中项，其次详情项 / 键盘焦点项 */
  private keyboardRename(): void {
    if (this.activeMode === 'trash') {
      return;
    }
    let target: CloudFile | null = null;
    if (this.selecting && this.selectedPaths.length === 1) {
      target = this.findByPath(this.selectedPaths[0]);
    }
    if (target === null && this.selectedFile !== null) {
      target = this.selectedFile;
    }
    if (target === null) {
      const list: CloudFile[] = this.visibleItems();
      if (this.keyboardIndex >= 0 && this.keyboardIndex < list.length) {
        target = list[this.keyboardIndex];
      }
    }
    if (target === null) {
      return;
    }
    if (!availabilityOfFile(target, this.account, this.sharingEnabled, this.reshareEnabled).rename) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    this.renameFile = target;
    this.renameValue = target.name;
    this.openRenamePrompt(target);
  }

  /** 按路径查找当前项 */
  private findByPath(path: string): CloudFile | null {
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].path === path) {
        return this.items[index];
      }
    }
    return null;
  }

  /** 方向键移动键盘焦点 */
  private moveKeyboardFocus(step: number): void {
    if (this.searchMode()) {
      return;
    }
    const list: CloudFile[] = this.visibleItems();
    if (list.length === 0) {
      return;
    }
    let index: number = this.keyboardIndex;
    if (index < 0 || index >= list.length) {
      index = 0;
    } else {
      index = index + step;
    }
    if (index < 0) {
      index = 0;
    }
    if (index > list.length - 1) {
      index = list.length - 1;
    }
    this.keyboardIndex = index;
    try {
      this.getUIContext().getFocusController().requestFocus('files-item-' + index);
    } catch (error) {
      // 目标尚未布局时忽略
    }
  }

  /** 页面级键盘事件：PC 快捷键 */
  private handleKeyEvent(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const ctrl: boolean = event.getModifierKeyState !== undefined
      ? event.getModifierKeyState(['Ctrl']) : false;
    if (this.searchActive) {
      if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
        this.cancelSearch();
        return true;
      }
      return false;
    }
    if (ctrl && event.keyCode === KeyCode.KEYCODE_F) {
      this.beginSearch();
      return true;
    }
    if (ctrl && event.keyCode === KeyCode.KEYCODE_A) {
      this.selectAllShortcut();
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      if (this.selecting) {
        this.exitSelection();
        return true;
      }
      if (this.selectedFile !== null) {
        this.selectedFile = null;
        this.syncModal();
        return true;
      }
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_DEL) {
      if (this.activeMode === 'trash') {
        if (this.selecting && this.selectedPaths.length > 0) {
          this.confirmBatchDelete();
          return true;
        }
        if (this.selectedFile !== null) {
          this.confirmDelete();
          return true;
        }
        return false;
      }
      if (this.selecting && this.selectedPaths.length > 0) {
        if (!this.selectionCanDelete()) {
          this.toast(Strings.text($r('app.string.permission_action_denied').id));
          return true;
        }
        this.confirmBatchDelete();
        return true;
      }
      if (this.selectedFile !== null) {
        const target: CloudFile = this.selectedFile;
        if (!availabilityOfFile(target, this.account, this.sharingEnabled, this.reshareEnabled).delete) {
          this.toast(Strings.text($r('app.string.permission_action_denied').id));
          return true;
        }
        this.confirmDelete();
        return true;
      }
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_F2) {
      this.keyboardRename();
      return true;
    }
    const grid: boolean = this.keyboardGridLayout();
    const rowStep: number = grid ? this.fileGridColumns() : 1;
    if (event.keyCode === KeyCode.KEYCODE_DPAD_UP) {
      this.moveKeyboardFocus(-rowStep);
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
      this.moveKeyboardFocus(rowStep);
      return true;
    }
    if (grid && event.keyCode === KeyCode.KEYCODE_DPAD_LEFT) {
      this.moveKeyboardFocus(-1);
      return true;
    }
    if (grid && event.keyCode === KeyCode.KEYCODE_DPAD_RIGHT) {
      this.moveKeyboardFocus(1);
      return true;
    }
    return false;
  }

  @Builder
  /** 单一 Sheet 内容分发 */
  FilesSheet() {
    if (this.filesSheetKind === 'filter') {
      this.FileFilterSheet()
    } else if (this.filesSheetKind === 'detail') {
      this.FileDetailSheetBuilder()
    } else if (this.filesSheetKind === 'activity') {
      this.FolderActivitySheet()
    } else if (this.filesSheetKind === 'share') {
      this.ShareChoiceSheet()
    }
  }

  build() {
  /** 页面根布局：全屏内容 + 悬浮标题栏 + 各类弹层 */
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (this.searchActive) {
          SearchTitleBar({
            query: $query,
            inputId: 'files_search_input',
            placeholder: Strings.text($r('app.string.search_files_placeholder').id),
            onCancel: (): void => {
              this.cancelSearch();
            },
            onSubmit: (): void => {
              this.submitSearch();
            },
            onQueryChanged: (): void => {
              this.onSearchInputChanged();
            }
          })
        } else {
          this.HeaderBar()
        }
        Column() {
        if (this.searchActive && !this.searchSubmitted) {
          Blank()
            .width('100%')
            .height('100%')
        } else if (this.searchMode()) {
          this.SearchPanel()
        } else if (this.loading) {
          Column() {
            LoadingState({ message: $r('app.string.loading_cloud_dir') })
          }
          .width('100%')
          .height('100%')
          .padding({ top: 6 })
        } else if (this.errorText.length > 0) {
          Column() {
            ErrorState({
              message: this.errorText,
              onRetry: () => {
                this.load();
              }
            })
          }
          .width('100%')
          .height('100%')
          .padding({ top: 6 })
        } else if (this.visibleItems().length === 0) {
          Column() {
            EmptyState({
              title: this.searchSubmitted && this.appliedQuery.length > 0
                ? $r('app.string.empty_search_files')
                : (this.filteredEmptyState() ? $r('app.string.empty_filter_title')
                  : (this.activeMode === 'trash' ? $r('app.string.empty_trash')
                    : (this.activeMode === 'favorites' ? $r('app.string.empty_favorites') : $r('app.string.empty_files')))),
              subtitle: this.searchSubmitted && this.appliedQuery.length > 0
                ? $r('app.string.empty_search_hint')
                : (this.filteredEmptyState() ? $r('app.string.empty_filter_hint')
                  : (this.activeMode === 'favorites'
                    ? $r('app.string.empty_favorites_hint')
                    : (this.activeMode === 'trash'
                      ? $r('app.string.empty_trash_hint')
                      : $r('app.string.empty_files_hint')))),
              icon: this.activeMode === 'trash'
                ? $r('app.media.ic_trash')
                : (this.activeMode === 'favorites' ? $r('app.media.ic_star') : $r('app.media.ic_folder')),
              useSymbol: this.searchSubmitted && this.appliedQuery.length > 0,
              actionText: this.hasActiveBrowseFilter()
                ? $r('app.string.action_clear_filters')
                : '',
              onAction: () => {
                if (this.hasActiveBrowseFilter()) {
                  this.clearBrowseFilters();
                }
              }
            })
          }
          .width('100%')
          .height('100%')
          .padding({ top: 6 })
        } else {
          this.ListPanel()
        }
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')

      if (this.activeMode === 'files' && !this.searchActive && !this.selecting && !this.busy) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          this.FooterFab()
        }
        .width('100%')
        .height('100%')
        .padding({ right: FAB_MARGIN, bottom: this.bottomInset + FAB_MARGIN })
        .hitTestBehavior(HitTestMode.Transparent)
        .zIndex(2)
      }

      if (this.busy) {
        this.BusyOverlay()
      }

      if (this.showPathDialog) {
        FolderPickerSheet({
          account: this.account,
          title: this.pathAction === 'move'
            ? $r('app.string.action_move_to') : $r('app.string.action_copy_to'),
          initialPath: this.actionFile !== null ? this.parentPathOf(this.actionFile.path) : '',
          needsFileCreate: this.actionFile !== null && !this.actionFile.isDir,
          needsFolderCreate: this.actionFile !== null && this.actionFile.isDir,
          onSelect: (path: string): void => {
            this.onMoveTargetSelected(path);
          },
          onCancel: (): void => {
            this.closeMovePicker();
          }
        })
      }
      if (this.batchMoveVisible) {
        FolderPickerSheet({
          account: this.account,
          title: this.batchTransferAction === 'move'
          ? $r('app.string.dialog_move_selected_title') : $r('app.string.dialog_copy_selected_title'),
          initialPath: '',
          needsFileCreate: this.batchNeedsFileCreate(),
          needsFolderCreate: this.batchNeedsFolderCreate(),
          onSelect: (path: string) => {
            this.performBatchTransfer(path);
          },
          onCancel: () => {
            this.batchMoveVisible = false;
            this.syncModal();
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .id('files-root')
    .focusable(true)
    .onKeyEvent((event: KeyEvent) => this.handleKeyEvent(event))
    .allowDrop([uniformTypeDescriptor.UniformDataType.FILE])
    .onDrop((event: DragEvent) => {
      if (this.activeMode !== 'files' || this.searchActive || this.selecting || this.busy) {
        return;
      }
      const uris: string[] = this.dropUris(event.getData());
      if (uris.length === 0) {
        return;
      }
      if (!this.currentFolderCanCreateFile()) {
        this.toast(Strings.text($r('app.string.permission_action_denied').id));
        return;
      }
      this.runUploadTo(this.folderPath, uris);
    })
    .bindSheet($$this.filesSheetVisible, this.FilesSheet, {
      preferType: SheetType.BOTTOM,
      detents: this.filesSheetKind === 'filter' && this.fileFilterSheetKind === 'owner'
        ? [SheetSize.MEDIUM, SheetSize.LARGE] : [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.pageBackground,
      onDisappear: () => {
        this.filesSheetVisible = false;
        this.filesSheetKind = '';
        this.fileFilterSheetVisible = false;
        this.fileFilterSheetKind = '';
        this.detailSheetVisible = false;
        this.selectedFile = null;
        this.showActivity = false;
        this.showShareChoice = false;
        this.syncModal();
        this.restoreRootFocus();
      }
    })
  }
}













































