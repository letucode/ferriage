import { UiFeedback } from '../common/UiFeedback';
import { ErrorMapper } from '../common/ErrorMapper';
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { AppTheme, AppType } from '../common/Theme';
import { BackCoordinator } from '../common/BackCoordinator';
import { setHandCursor, scrollBarState } from '../common/UiLayout';
import { DoubleClickTracker, isActivateKey, isCtrlPressed } from '../common/Interaction';
import { ActionAvailability, allAvailability, availabilityOfMedia } from '../common/ActionAvailability';
import { ActivityEntry, CapabilityInfo, CloudAccount, CloudFile, ShareeItem, createEmptyAccount } from '../model/Models';
import { MediaItem, createEmptyMediaItem, mediaDate, mediaToCloudFile } from '../model/MediaItem';
import { MediaScope } from '../model/MediaScope';
import { AccountStore } from '../service/AccountStore';
import { AccountHealthService } from '../service/AccountHealthService';
import { CapabilityStore } from '../service/CapabilityStore';
import { PermissionDiagnostics } from '../service/PermissionDiagnostics';
import { OwnerFilter } from '../common/OwnerFilter';
import { MetadataRepository } from '../service/MetadataRepository';
import { CloudService } from '../service/CloudService';
import { DownloadControl } from '../service/DownloadControl';
import {
  DownloadCallbacks,
  DownloadItem,
  DownloadResult,
  DownloadService,
  DownloadStatus
} from '../service/DownloadService';
import { FavoriteBatchResult, FavoriteService } from '../service/FavoriteService';
import { MediaFilter } from '../model/MediaFilter';
import {
  MEDIA_DATE_FIELD_MODIFIED,
  MEDIA_DATE_FIELD_ORIGINAL,
  MediaPageResult,
  MediaSearchService,
  MediaSearchResult
} from '../service/MediaSearchService';
import {
  MediaLayoutCell,
  MediaSectionSource,
  layoutMediaSection
} from '../service/MediaDataSource';
import { PreviewService } from '../service/PreviewService';
import { AlbumAddOutcome, AlbumsService } from '../service/AlbumsService';
import { CloudThumb } from './components/CloudThumb';
import { FolderPickerSheet } from './components/FolderPickerSheet';
import { AlbumPickerSheet } from './components/AlbumPickerSheet';
import { MediaBrowseSheet } from './components/MediaBrowseFilters';
import { ShareSheet } from './components/share/ShareSheet';
import { PreviewLauncher, PreviewRequest } from './components/preview/PreviewLauncher';
import {
  PreviewItem,
  makePreviewItemOf
} from './components/preview/PreviewTypes';
import { EmptyState, ErrorState, LoadingState, TextPromptDialog } from './components/CommonViews';
import { AppIconButton } from './components/AppIconButton';
import { ActivityMetaRow } from './components/ActivityMetaRow';
import { MoreGlyphBadge } from './components/MoreGlyphBadge';
import { ItemActionKey, buildItemAction, orderItemActions } from './components/ItemActionCatalog';
import { compactMenuWidthOf, compactMenuMaxWidth } from './components/CompactMenuMetrics';
import { CompactMenuHeader, BrowseMenuRow, browseIconOf } from './components/CompactMenu';
import { VideoPlayBadge } from './components/VideoPlayBadge';
import {
  SelectModeButton,
  SelectionCheck,
  SelectionHeader,
  SelectionMenu,
  SelectionMenuItemSpec,
  SelectionOverlay
} from './components/SelectionViews';
import { SearchTitleBar } from './components/SearchTitleBar';
import { TabHeader, tabHeaderActionsWidth } from './components/TabHeader';

const MEDIA_SORT_SHOT: string = 'shot';
const MEDIA_SORT_NAME: string = 'name';
const MEDIA_SORT_SIZE: string = 'size';

/** 媒体滚动锚点 */
interface MediaScrollAnchor {
  fileId: string;
  index: number;
  atTop: boolean;
}

/** 媒体网格视图 */
@Component
export struct MediaView {
  @Prop @Watch('onAccountSwitched') account: CloudAccount = createEmptyAccount();
  @Prop wide: boolean = false;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @StorageProp('windowWidth') @Watch('onWindowWidthChanged') windowWidth: number = 360;
  /** 当前获得键盘焦点的媒体项 id（PC 焦点态） */
  @State focusedCellId: string = '';
  @StorageProp('contentWidth') contentWidth: number = 0;
  onModalChange: (open: boolean) => void = () => {};
  /* ---------- 媒体数据、筛选与加载态 ---------- */
  @State items: MediaItem[] = [];
  @State displayItems: MediaItem[] = [];
  @State loading: boolean = true;
  @State searching: boolean = false;
  @State errorText: string = '';
  /** 媒体类型多选：images / videos；空数组或两项全选表示不限 */
  @State mediaTypeModes: string[] = [];
  @State dateStartMs: number = 0;
  @State dateEndMs: number = 0;
  @State mediaDatePreset: string = 'any';
  @State dateFilterLoading: boolean = false;
  @State mediaOwnerOnly: boolean = false;
  @State mediaOwnerIds: string[] = [];
  @State mediaOwnerNames: string[] = [];
  @State mediaSort: string = MEDIA_SORT_SHOT;
  @State mediaAscending: boolean = false;
  @State mediaPath: string = '';
  @State mediaPaths: string[] = [];
  @State hasMore: boolean = true;
  @State columns: number = 0;
  @State square: boolean = false;
  @State visibleDateText: string = '';
  @State showMainMenu: boolean = false;
  @State mediaMenuVisible: boolean = false;
  @State mediaMenuItem: MediaItem | null = null;
  /** 服务器共享能力（默认可用，能力返回后刷新菜单） */
  @State sharingEnabled: boolean = true;
  /** 是否允许二次共享 */
  @State reshareEnabled: boolean = true;
  @State itemShareFiles: CloudFile[] = [];
  @State showItemRename: boolean = false;
  @State itemRenameValue: string = '';
  @State itemRenameTarget: MediaItem | null = null;
  /** 系统原生重命名弹窗控制器 */
  private renameController: CustomDialogController = new CustomDialogController({
    builder: this.renameDialogBuilder,
    alignment: DialogAlignment.Center,
    autoCancel: true,
    customStyle: true,
    cancel: (): void => {
      this.closeItemRename();
    }
  });
  @State showItemActivity: boolean = false;
  @State itemActivityTarget: MediaItem | null = null;
  @State itemActivityEntries: ActivityEntry[] = [];
  @State itemActivityLoading: boolean = false;
  @State itemActivityError: string = '';
  private itemActivitySeq: number = 0;
  @State query: string = '';
  @State searchActive: boolean = false;
  @State searchSubmitted: boolean = false;
  @State appliedQuery: string = '';
  @State serverResults: MediaItem[] = [];
  @State searchLoading: boolean = false;
  private searchTimer: number = -1;
  private searchSeq: number = 0;
  /** 所属用户即时切换后的防抖重载计时器 */
  private ownerReloadTimer: number = -1;
  /** 鼠标双击判定 */
  private mediaClick: DoubleClickTracker = new DoubleClickTracker();
  @State folderPickerTitle: string = Strings.text($r('app.string.filter_folder_scope').id);
  @State folderPickerMode: string = 'scope';
  @State moveTargetVisible: boolean = false;
  @State sheetVisible: boolean = false;
  @State sheetKind: string = '';
  @State selecting: boolean = false;
  @State selectedIds: string[] = [];
  @State refreshing: boolean = false;
  @State workingText: string = '';
  @State downloadPercent: number = -1;
  @State downloadCanCancel: boolean = false;
  private downloadControl: DownloadControl | null = null;
  /* ---------- 图片预览 ---------- */
  @State showPreview: boolean = false;
  @State previewIndex: number = -1;
  @State previewStartIndex: number = 0;
  @State previewItems: PreviewItem[] = [];
  /* ---------- 视频预览 ---------- */
  @State showVideo: boolean = false;
  @State videoTitle: string = '';
  @State videoPath: string = '';
  @State videoLoading: boolean = false;
  @State videoUrl: string = '';
  @State videoStreaming: boolean = false;
  @StorageProp('languageRevision') @Watch('onLanguageRevisionChanged') languageRevision: number = 0;
  private cacheDir: string = '';
  private listScroller: Scroller = new Scroller();
  private cellSource: MediaSectionSource = new MediaSectionSource();
  private monthStartIndexes: number[] = [];
  private currentMonthIndex: number = 0;
  private visibleFirst: number = 0;
  private visibleLast: number = 0;
  private lastDateFirst: number = -1;
  private lastDateLast: number = -1;
  private videoController: VideoController = new VideoController();
  private currentVideo: MediaItem | null = null;
  private previewRequest: PreviewRequest | null = null;
  private loadingOlder: boolean = false;
  private olderToken: string = '';
  private olderOffset: number = 0;
  private olderServerPaginated: boolean = false;
  private olderQueryUpper: number = 0;
  private pendingAnchor: MediaScrollAnchor | null = null;
  private backfillTimer: number = -1;
  private backfillRunning: boolean = false;
  private dimensionTimer: number = -1;
  private dimensionBusy: boolean = false;
  private prefetchBusy: boolean = false;
  private generation: number = 0;
  /** 账号切换纪元：批量操作在切换后中止，避免按新账号继续执行 */
  private switchEpoch: number = 0;
  /** 上次账号 id：用于识别同账号的资料/偏好刷新，避免误重置 */
  private lastAccountId: string = '';
  private verifyTimer: number = -1;
  private lastVerifyKey: string = '';
  private ownerServerUnsupported: boolean = false;
  private dateServerUnsupported: boolean = false;
  private ownerFillAttempts: number = 0;

  /** 账号当前媒体范围路径 */
  private accountMediaPaths(): string[] {
    const normalized: string[] = MediaScope.normalize(this.account.mediaPaths);
    if (normalized.length === 0 && this.account.mediaPath.trim().length > 0) {
      return MediaScope.normalize([this.account.mediaPath]);
    }
    return normalized;
  }

  /** 网络查询范围：所选路径的公共祖先 */
  private networkPath(): string {
    return MediaScope.commonAncestor(this.mediaPaths);
  }

  aboutToAppear(): void {
    BackCoordinator.register('media', (): boolean => this.handleBack());
    this.lastAccountId = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    this.mediaPaths = this.accountMediaPaths();
    this.mediaPath = this.mediaPaths.length === 1 ? this.mediaPaths[0] : '';
    this.mediaOwnerOnly = this.account.mediaOwnerOnly;
    this.initMediaPrefs();
    this.loadSharingPolicy();
    this.generation = this.generation + 1;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      this.cacheDir = context.cacheDir;
      this.loadLocal(context);
    } else {
      this.loading = false;
      this.errorText = Strings.text($r('app.string.error_permission').id);
    }
    setTimeout((): void => {
      try {
        this.getUIContext().getFocusController().requestFocus('media-root');
      } catch (error) {
        // 页面尚未挂载时忽略
      }
    }, 0);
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

  /** PC 键盘：Ctrl+F 搜索、Esc 退出、Ctrl+A 全选、Delete 删除 */
  private handleMediaKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const ctrl: boolean = isCtrlPressed(event);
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
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      if (this.selecting) {
        this.exitSelecting();
        return true;
      }
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_F2) {
      this.keyboardRename();
      return true;
    }
    const step: number = Math.max(1, this.columnsCount());
    if (event.keyCode === KeyCode.KEYCODE_DPAD_UP) {
      this.moveKeyboardFocus(-step);
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
      this.moveKeyboardFocus(step);
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_DPAD_LEFT) {
      this.moveKeyboardFocus(-1);
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_DPAD_RIGHT) {
      this.moveKeyboardFocus(1);
      return true;
    }
    if (this.selecting) {
      if (ctrl && event.keyCode === KeyCode.KEYCODE_A) {
        if (!this.allSelected()) {
          this.toggleSelectAll();
        }
        return true;
      }
      if (event.keyCode === KeyCode.KEYCODE_DEL) {
        if (!this.selectedMediaCanDelete()) {
          this.toast(Strings.text($r('app.string.permission_action_denied').id));
          return true;
        }
        this.confirmDeleteSelected();
        return true;
      }
    }
    return false;
  }

  /** 方向键移动媒体网格焦点 */
  private moveKeyboardFocus(step: number): void {
    const list: MediaItem[] = this.displayItems;
    if (list.length === 0) {
      return;
    }
    let index: number = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].fileId === this.focusedCellId) {
        index = i;
        break;
      }
    }
    index = index < 0 ? 0 : index + step;
    if (index < 0) {
      index = 0;
    }
    if (index > list.length - 1) {
      index = list.length - 1;
    }
    const target: MediaItem = list[index];
    this.focusedCellId = target.fileId;
    try {
      this.getUIContext().getFocusController().requestFocus('media-item-' + target.fileId);
    } catch (error) {
      // 目标尚未布局时忽略
    }
  }

  /** F2 重命名：优先唯一选中项，其次键盘焦点项 */
  private keyboardRename(): void {
    let target: MediaItem | null = null;
    if (this.selecting && this.selectedIds.length === 1) {
      const id: string = this.selectedIds[0];
      for (let i = 0; i < this.displayItems.length; i++) {
        if (this.displayItems[i].fileId === id) {
          target = this.displayItems[i];
          break;
        }
      }
    }
    if (target === null) {
      for (let i = 0; i < this.displayItems.length; i++) {
        if (this.displayItems[i].fileId === this.focusedCellId) {
          target = this.displayItems[i];
          break;
        }
      }
    }
    if (target !== null) {
      if (!availabilityOfMedia(target, this.account, this.sharingEnabled, this.reshareEnabled).rename) {
        this.toast(Strings.text($r('app.string.permission_action_denied').id));
        return;
      }
      this.openItemRename(target);
    }
  }

  /** 选中项是否全部可删除 */
  private selectedMediaCanDelete(): boolean {
    const selected: MediaItem[] = this.selectedMedia();
    const list: ActionAvailability[] = [];
    for (let index = 0; index < selected.length; index++) {
      list.push(availabilityOfMedia(selected[index], this.account, this.sharingEnabled, this.reshareEnabled));
    }
    return allAvailability(list).delete;
  }

  aboutToDisappear(): void {
    BackCoordinator.unregister('media');
    this.generation = this.generation + 1;
    // 旧请求已随 generation 失效；复位重入标志，避免下次进入时 load 被吞掉
    this.searching = false;
    this.loading = false;
    this.loadingOlder = false;
    this.refreshing = false;
    if (this.verifyTimer !== -1) {
      clearTimeout(this.verifyTimer);
      this.verifyTimer = -1;
    }
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (this.backfillTimer !== -1) {
      clearTimeout(this.backfillTimer);
      this.backfillTimer = -1;
    }
    if (this.dimensionTimer !== -1) {
      clearTimeout(this.dimensionTimer);
      this.dimensionTimer = -1;
    }
    if (this.ownerReloadTimer !== -1) {
      clearTimeout(this.ownerReloadTimer);
      this.ownerReloadTimer = -1;
    }
    PreviewService.cancelAll();
    PreviewService.trimMemory();
  }


  /** 账号切换后重置并重新加载 */
  onAccountSwitched(): void {
    const id: string = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      // 同账号的资料/偏好刷新：不重置视图、不重载
      return;
    }
    this.lastAccountId = id;
    this.loadSharingPolicy();
    this.switchEpoch = this.switchEpoch + 1;
    if (this.downloadControl !== null) {
      this.downloadControl.cancel();
      this.downloadControl = null;
    }
    this.downloadPercent = -1;
    this.downloadCanCancel = false;
    this.workingText = '';
    this.generation = this.generation + 1;
    this.mediaPaths = this.accountMediaPaths();
    this.mediaPath = this.mediaPaths.length === 1 ? this.mediaPaths[0] : '';
    this.olderToken = '';
    this.olderOffset = 0;
    this.olderServerPaginated = false;
    this.olderQueryUpper = 0;
    this.dateStartMs = 0;
    this.dateEndMs = 0;
    this.mediaDatePreset = 'any';
    this.dateFilterLoading = false;
    this.dateServerUnsupported = false;
    this.ownerFillAttempts = 0;
    this.mediaOwnerOnly = this.account.mediaOwnerOnly;
    this.mediaOwnerIds = [];
    this.mediaOwnerNames = [];
    this.mediaTypeModes = [];
    if (this.ownerReloadTimer !== -1) {
      clearTimeout(this.ownerReloadTimer);
      this.ownerReloadTimer = -1;
    }
    this.initMediaPrefs();
    this.visibleDateText = '';
    this.currentMonthIndex = 0;
    this.sheetVisible = false;
    this.sheetKind = '';
    this.items = [];
    this.displayItems = [];
    this.monthStartIndexes = [];
    this.cellSource.setCells([]);
    this.selectedIds = [];
    this.selecting = false;
    this.showPreview = false;
    this.previewIndex = -1;
    this.previewItems = [];
    this.showVideo = false;
    this.resetSearch();
    this.errorText = '';
    this.hasMore = true;
    this.lastVerifyKey = '';
    // 旧账号在途请求可能在切号后返回；先复位重入标志，避免新账号的 load 被直接吞掉
    this.searching = false;
    this.loading = false;
    this.loadingOlder = false;
    this.refreshing = false;
    // 关闭切号前遗留的操作弹窗并清空捕获的媒体引用，避免以新账号执行旧账号操作
    this.renameController.close();
    this.showItemRename = false;
    this.itemRenameTarget = null;
    this.itemRenameValue = '';
    this.mediaMenuVisible = false;
    this.mediaMenuItem = null;
    this.itemShareFiles = [];
    this.itemActivityTarget = null;
    this.itemActivityEntries = [];
    this.itemActivityLoading = false;
    this.itemActivityError = '';
    this.load();
  }

  /** 首屏：先读共享元数据，再网络同步 */
  private async loadLocal(context: common.UIAbilityContext): Promise<void> {
    const gen: number = this.generation;
    const accountKey: string = AccountStore.accountId(this.account);
    try {
      await MetadataRepository.open(context);
      const local: MediaItem[] = await MetadataRepository.loadMedia(
        accountKey, this.mediaPaths, 500, this.mediaOwnerOnly, OwnerFilter.userId(this.account));
      if (gen !== this.generation || AccountStore.accountId(this.account) !== accountKey) {
        return;
      }
      const state = await MetadataRepository.loadMediaState(accountKey, this.networkPath());
      if (gen !== this.generation || AccountStore.accountId(this.account) !== accountKey) {
        return;
      }
      if (state !== null) {
        this.hasMore = state.serverHasMore;
        if (state.serverCursorMs > 0) {
          this.olderQueryUpper = state.serverCursorMs;
        }
      }
      if (local.length > 0) {
        this.items = local;
        this.applyFilter();
        this.loading = false;
      }
    } catch (error) {
      if (gen === this.generation) {
        this.loading = false;
      }
    }
    await this.load();
    this.scheduleBackfill();
    this.scheduleDimensionEnrichment();
  }

  /** 网络加载最新一页 */
  private async load(force: boolean = false): Promise<void> {
    if (this.searching) {
      return;
    }
    if (force) {
      PreviewService.resetFailures(this.account);
    }
    const gen: number = this.generation;
    if (this.items.length === 0) {
      this.loading = true;
    }
    this.errorText = '';
    this.searching = true;
    const queryUpper: number = Date.now() + 86400000;
    try {
      const result: MediaSearchResult = await this.searchMedia(
        this.networkPath(), queryUpper, 0, false);
      if (gen !== this.generation) {
        return;
      }
      this.olderToken = result.nextToken;
      this.olderOffset = result.nextOffset;
      this.olderServerPaginated = result.serverPaginated;
      this.olderQueryUpper = queryUpper;
      this.pendingAnchor = this.captureAnchor();
      this.mergeItems(result.items);
      this.hasMore = result.hasMore;
      await this.commitMediaPage(result.items, 'head', queryUpper, result.hasMore);
      await this.verifyLatest(result.items);
      this.enrichDimensions(result.items);
      await this.persist();
      this.scheduleBackfill();
    } catch (error) {
      if (gen !== this.generation) {
        return;
      }
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) {
        AccountHealthService.report(host, this.account, error);
      }
      if (this.items.length === 0) {
        this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
      }
    } finally {
      if (gen === this.generation) {
        this.loading = false;
        this.searching = false;
      }
    }
  }

  /** 顶部/下拉刷新：只拉取比当前最新更晚的媒体 */
  private async refreshLatest(): Promise<void> {
    if (this.refreshing) {
      return;
    }
    if (this.items.length === 0) {
      await this.load(true);
      return;
    }
    const gen: number = this.generation;
    this.refreshing = true;
    PreviewService.resetFailures();
    try {
      const newest: number = this.newestModified(this.items);
      const fresh: MediaItem[] = await this.searchNewerMedia(this.networkPath(), newest);
      if (gen !== this.generation) {
        return;
      }
      let added: number = 0;
      if (fresh.length > 0) {
        this.pendingAnchor = this.captureAnchor();
        added = this.mergeItems(fresh);
        await this.commitMediaPage(fresh, 'head', Date.now() + 86400000, this.hasMore);
        await this.verifyLatest(fresh);
        this.enrichDimensions(fresh);
        await this.persist();
      }
      if (added > 0) {
        this.toast(Strings.plural($r('app.plural.media_toast_found').id, added, [added]));
      } else {
        this.toast(Strings.text($r('app.string.media_toast_latest').id));
      }
    } catch (error) {
      this.toast(Strings.text($r('app.string.media_toast_refresh_failed').id));
    } finally {
      if (gen === this.generation) {
        this.refreshing = false;
      }
    }
  }

  /** 日期筛选下加载更早一页：保持在当前日期范围内 */
  private async loadOlderDateFiltered(): Promise<void> {
    if (!this.hasMore || this.loadingOlder || this.searching || this.displayItems.length === 0) {
      return;
    }
    const oldest: number = this.oldestModified(this.displayItems);
    if (oldest <= 0 || (this.dateStartMs > 0 && oldest <= this.dateStartMs)) {
      this.hasMore = false;
      return;
    }
    this.loadingOlder = true;
    const gen: number = this.generation;
    const before: number = this.items.length;
    try {
      let combined: MediaItem[] = [];
      let more: boolean = false;
      if (!this.dateServerUnsupported) {
        const original: MediaSearchResult = await this.searchMedia(
          this.networkPath(), oldest, this.dateStartMs, false, MEDIA_DATE_FIELD_ORIGINAL);
        if (gen !== this.generation) {
          return;
        }
        combined = combined.concat(original.items);
        more = original.hasMore;
      }
      const modified: MediaSearchResult = await this.searchMedia(
        this.networkPath(), oldest, this.dateStartMs, false, MEDIA_DATE_FIELD_MODIFIED);
      if (gen !== this.generation) {
        return;
      }
      combined = combined.concat(modified.items);
      more = more || modified.hasMore;
      if (combined.length > 0) {
        this.pendingAnchor = this.captureAnchor();
        this.mergeItems(combined);
        this.enrichDimensions(combined);
        await this.commitMediaPage(combined, 'older', oldest, more);
        await this.persist();
      }
      this.hasMore = more && this.items.length > before;
      this.olderToken = '';
      this.olderOffset = 0;
      this.olderServerPaginated = false;
    } catch (error) {
      // 保留 hasMore，允许用户再次触底重试
    } finally {
      if (gen === this.generation) {
        this.loadingOlder = false;
      }
    }
  }

  /** 加载更早一页 */
  private async loadOlder(): Promise<void> {
    if (this.hasDateFilter() && !this.dateServerUnsupported) {
      await this.loadOlderDateFiltered();
      return;
    }
    if (!this.hasMore || this.loadingOlder || this.searching || this.items.length === 0) {
      return;
    }
    const oldest: number = this.oldestModified(this.items);
    if (oldest <= 0) {
      this.hasMore = false;
      return;
    }
    this.loadingOlder = true;
    const gen: number = this.generation;
    const before: number = this.items.length;
    try {
      if (this.olderServerPaginated && this.olderToken.length > 0) {
        const page = await this.fetchMediaPage(
          this.networkPath(), this.olderQueryUpper, 0,
          MediaSearchService.pageSize(), this.olderToken, this.olderOffset);
        if (gen !== this.generation) {
          return;
        }
        this.pendingAnchor = this.captureAnchor();
        if (page.items.length > 0) {
          this.mergeItems(page.items);
          this.hasMore = page.hasMore;
          this.olderToken = page.nextToken;
          this.olderOffset = page.nextOffset;
          this.olderServerPaginated = page.serverPaginated;
          await this.commitMediaPage(page.items, 'older', page.oldestMs, page.hasMore);
          this.enrichDimensions(page.items);
          await this.persist();
          if (this.items.length > before || !page.hasMore) {
            return;
          }
        } else {
          this.hasMore = page.hasMore;
        }
        this.olderServerPaginated = false;
        this.olderToken = '';
        this.olderOffset = 0;
      }
      const result: MediaSearchResult = await this.searchMedia(
        this.networkPath(), oldest, 0, false);
      if (gen !== this.generation) {
        return;
      }
      if (result.items.length === 0) {
        this.hasMore = false;
      } else {
        this.pendingAnchor = this.captureAnchor();
        this.mergeItems(result.items);
        this.hasMore = result.hasMore;
        this.olderToken = result.nextToken;
        this.olderOffset = result.nextOffset;
        this.olderServerPaginated = result.serverPaginated;
        this.olderQueryUpper = oldest;
        this.enrichDimensions(result.items);
        await this.commitMediaPage(result.items, 'older', oldest, result.hasMore);
        await this.persist();
      }
      if (this.items.length === before && this.hasMore) {
        const retry: MediaSearchResult = await this.searchMedia(
          this.networkPath(), Math.max(1, oldest - 1000), 0, false);
        if (gen !== this.generation) {
          return;
        }
        this.pendingAnchor = this.captureAnchor();
        this.mergeItems(retry.items);
        this.hasMore = retry.hasMore && this.items.length > before;
        this.olderToken = retry.nextToken;
        this.olderOffset = retry.nextOffset;
        this.olderServerPaginated = retry.serverPaginated;
        if (this.items.length > before) {
          this.enrichDimensions(retry.items);
          await this.commitMediaPage(retry.items, 'older', oldest, this.hasMore);
          await this.persist();
        }
      }
    } catch (error) {
      // 保留 hasMore，允许用户再次触底重试
    } finally {
      if (gen === this.generation) {
        this.loadingOlder = false;
      }
    }
  }

  /** 合并媒体并按时间降序，返回实际新增数量 */
  private mergeItems(incoming: MediaItem[]): number {
    const added: number = this.mergeIntoItems(incoming);
    this.applyFilter();
    return added;
  }

  /** 只合并媒体，不触发重建，返回实际新增数量 */
  private mergeIntoItems(incoming: MediaItem[]): number {
    let added: number = 0;
    const indexById = new Map<string, number>();
    for (let index = 0; index < this.items.length; index++) {
      indexById.set(this.items[index].fileId, index);
    }
    for (let index = 0; index < incoming.length; index++) {
      const item: MediaItem = incoming[index];
      if (!MediaScope.allows(this.mediaPaths, item.path)) {
        continue;
      }
      const existing: number | undefined = indexById.get(item.fileId);
      if (existing !== undefined) {
        const current: MediaItem = this.items[existing];
        if (item.width <= 0 && current.width > 0) {
          item.width = current.width;
          item.height = current.height;
        }
        if (item.permissions.length === 0) {
          item.permissions = current.permissions;
        }
        if (item.mountType.length === 0) {
          item.mountType = current.mountType;
        }
        if (item.ownerId.length === 0) {
          item.ownerId = current.ownerId;
        }
        if (item.ownerDisplayName.length === 0) {
          item.ownerDisplayName = current.ownerDisplayName;
        }
        item.isEncrypted = item.isEncrypted || current.isEncrypted;
        this.items[existing] = item;
      } else {
        indexById.set(item.fileId, this.items.length);
        this.items.push(item);
        added = added + 1;
      }
    }
    this.items.sort((a: MediaItem, b: MediaItem): number => this.compareMedia(a, b));
    return added;
  }

  /** 最新范围完整返回时，对本地多出的条目逐个检查 404 后再删除 */
  private async verifyLatest(fresh: MediaItem[]): Promise<void> {
    if (fresh.length === 0 || fresh.length >= 300) {
      return;
    }
    const newest: number = fresh[0].modifiedAt;
    const oldest: number = fresh[fresh.length - 1].modifiedAt;
    const freshIds: string[] = [];
    for (let index = 0; index < fresh.length; index++) {
      freshIds.push(fresh[index].fileId);
    }
    const candidates: MediaItem[] = [];
    for (let index = 0; index < this.items.length; index++) {
      const item: MediaItem = this.items[index];
      if (item.modifiedAt < oldest || item.modifiedAt > newest ||
        freshIds.indexOf(item.fileId) >= 0) {
        continue;
      }
      candidates.push(item);
      if (candidates.length >= 20) {
        break;
      }
    }
    if (candidates.length === 0) {
      return;
    }
    const gen: number = this.generation;
    const removed: string[] = await MediaSearchService.missingIds(this.account, candidates);
    if (gen !== this.generation || removed.length === 0) {
      return;
    }
    const next: MediaItem[] = [];
    for (let index = 0; index < this.items.length; index++) {
      if (removed.indexOf(this.items[index].fileId) < 0) {
        next.push(this.items[index]);
      }
    }
    const anchor: MediaScrollAnchor | null = this.captureAnchor();
    this.items = next;
    this.pendingAnchor = anchor;
    this.applyFilter();
  }

  /** 对当前可见范围做删除校验（滚动停止后触发） */
  private scheduleVisibleVerify(first: number, last: number): void {
    const key: string = `${first}-${last}`;
    if (key === this.lastVerifyKey) {
      return;
    }
    this.lastVerifyKey = key;
    if (this.verifyTimer !== -1) {
      clearTimeout(this.verifyTimer);
    }
    this.verifyTimer = setTimeout(() => {
      this.verifyTimer = -1;
      this.verifyRange(first, last);
    }, 900);
  }

  /** 用一次范围搜索校验可见区域，替代逐项 PROPFIND */
  private async verifyRange(first: number, last: number): Promise<void> {
    if (this.loadingOlder || this.searching) {
      return;
    }
    const visible: MediaItem[] = this.collectVisibleItems(first, last, 1000);
    if (visible.length === 0) {
      return;
    }
    let newest: number = 0;
    let oldest: number = 0;
    for (let index = 0; index < visible.length; index++) {
      const value: number = visible[index].modifiedAt;
      if (value <= 0) {
        continue;
      }
      if (newest === 0 || value > newest) {
        newest = value;
      }
      if (oldest === 0 || value < oldest) {
        oldest = value;
      }
    }
    if (newest === 0 || oldest === 0) {
      return;
    }
    const gen: number = this.generation;
    try {
      const page = await this.searchRangeMedia(this.networkPath(), newest, oldest, 1000);
      if (gen !== this.generation) {
        return;
      }
      const complete: boolean = page.items.length < 1000 && !page.hasMore;
      const freshIds: string[] = [];
      for (let index = 0; index < page.items.length; index++) {
        freshIds.push(page.items[index].fileId);
      }
      const anchor: MediaScrollAnchor | null = this.captureAnchor();
      this.mergeIntoItems(page.items);
      await this.commitMediaPage(page.items, 'verify', 0, false);
      let removed: string[] = [];
      if (complete) {
        const candidates: MediaItem[] = [];
        for (let index = 0; index < visible.length; index++) {
          if (freshIds.indexOf(visible[index].fileId) < 0) {
            candidates.push(visible[index]);
            if (candidates.length >= 20) {
              break;
            }
          }
        }
        if (candidates.length > 0) {
          removed = await MediaSearchService.missingIds(this.account, candidates);
        }
      }
      if (gen !== this.generation) {
        return;
      }
      if (removed.length > 0) {
        const next: MediaItem[] = [];
        for (let index = 0; index < this.items.length; index++) {
          if (removed.indexOf(this.items[index].fileId) < 0) {
            next.push(this.items[index]);
          }
        }
        this.items = next;
      }
      this.pendingAnchor = anchor;
      this.applyFilter();
      if (removed.length > 0) {
        await this.persist();
      }
    } catch (error) {
      // 校验失败时保留原列表
    }
  }

  /** 收集扁平索引区间内的媒体 */
  private collectVisibleItems(first: number, last: number, limit: number): MediaItem[] {
    const result: MediaItem[] = [];
    const start: number = Math.max(0, first);
    const end: number = Math.min(this.displayItems.length - 1, last);
    for (let index = start; index <= end; index++) {
      if (result.length >= limit) {
        return result;
      }
      result.push(this.displayItems[index]);
    }
    return result;
  }

  /** 预取可见范围前后少量缩略图到磁盘，仅在滚动停止后调用 */
  private async prefetchAround(first: number, last: number): Promise<void> {
    if (this.prefetchBusy || this.cacheDir.length === 0 || this.displayItems.length === 0) {
      return;
    }
    const from: number = Math.max(0, first - 6);
    let to: number = Math.min(this.displayItems.length - 1, last + 6);
    if (to - from + 1 > 20) {
      to = Math.min(this.displayItems.length - 1, from + 19);
    }
    if (to < from) {
      return;
    }
    this.prefetchBusy = true;
    const size: number = this.gridPreviewSize();
    try {
      for (let index = from; index <= to; index++) {
        await PreviewService.prefetch(this.account, mediaToCloudFile(this.displayItems[index]), size, this.cacheDir);
      }
    } catch (error) {
      // 预取失败不影响浏览
    } finally {
      this.prefetchBusy = false;
    }
  }

  /** 网格缩略图档位 */
  private gridPreviewSize(): number {
    const width: number = this.mediaContentWidth() / (this.columnsCount() > 0 ? this.columnsCount() : 1);
    if (width <= 96) {
      return 256;
    }
    if (width <= 192) {
      return 512;
    }
    return 1024;
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 瀑布模式后台补全尺寸 */
  private scheduleDimensionEnrichment(): void {
    if (this.square || this.dimensionBusy || this.dimensionTimer !== -1) {
      return;
    }
    this.dimensionTimer = setTimeout(() => {
      this.dimensionTimer = -1;
      this.enrichNextDimensions();
    }, 800);
  }

  /** 取一批缺少宽高的媒体补全 */
  private async enrichNextDimensions(): Promise<void> {
    if (this.square || this.dimensionBusy) {
      return;
    }
    const batch: MediaItem[] = [];
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].width <= 0 || this.items[index].height <= 0) {
        batch.push(this.items[index]);
        if (batch.length >= 20) {
          break;
        }
      }
    }
    if (batch.length === 0) {
      return;
    }
    await this.enrichDimensions(batch);
    this.scheduleDimensionEnrichment();
  }

  /** 为一批媒体补充宽高，逐步把方格占位替换为原始比例 */
  private async enrichDimensions(items: MediaItem[]): Promise<void> {
    if (this.dimensionBusy || this.cacheDir.length === 0) {
      return;
    }
    const accountKey: string = AccountStore.accountId(this.account);
    this.dimensionBusy = true;
    let changed: boolean = false;
    const changedItems: MediaItem[] = [];
    const limit: number = Math.min(20, items.length);
    try {
      for (let index = 0; index < limit; index++) {
        const item: MediaItem = items[index];
        if (item.width > 0 && item.height > 0) {
          continue;
        }
        const dim = await PreviewService.dimensions(this.account, mediaToCloudFile(item), 512, this.cacheDir);
        if (AccountStore.accountId(this.account) !== accountKey || dim === undefined) {
          continue;
        }
        const current: MediaItem | null = this.findItem(item.fileId);
        if (current !== null) {
          current.width = dim.width;
          current.height = dim.height;
          changedItems.push(current);
          changed = true;
        }
      }
    } catch (error) {
      changed = false;
    } finally {
      this.dimensionBusy = false;
    }
    if (changed && AccountStore.accountId(this.account) === accountKey) {
      await this.commitMediaPage(changedItems, 'verify', 0, false);
      this.pendingAnchor = this.captureAnchor();
      this.applyFilter();
      await this.persist();
    }
    if (!this.square) {
      this.scheduleDimensionEnrichment();
    }
  }

  /** 元数据由 Repository 在页提交时写入，这里保留调用兼容 */
  private async persist(): Promise<void> {
    return;
  }

  /** 最大修改时间，用于服务端翻页/缓存游标 */
  private newestModified(items: MediaItem[]): number {
    let newest: number = 0;
    for (let index = 0; index < items.length; index++) {
      if (items[index].modifiedAt > newest) {
        newest = items[index].modifiedAt;
      }
    }
    return newest;
  }

  /** 最小修改时间，用于服务端翻页游标 */
  private oldestModified(items: MediaItem[]): number {
    let oldest: number = 0;
    for (let index = 0; index < items.length; index++) {
      const value: number = items[index].modifiedAt;
      if (value > 0 && (oldest === 0 || value < oldest)) {
        oldest = value;
      }
    }
    return oldest;
  }

  /** 媒体页最近修改时间 */
  private latestOf(items: MediaItem[]): number {
    return this.newestModified(items);
  }

  /** 提交媒体页到共享元数据 */
  private async commitMediaPage(items: MediaItem[], kind: string, cursorMs: number,
    hasMore: boolean): Promise<void> {
    if (items.length === 0) {
      return;
    }
    const accountKey: string = AccountStore.accountId(this.account);
    const mediaPath: string = this.networkPath();
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context === undefined || context === null) {
        return;
      }
      await MetadataRepository.open(context);
      await MetadataRepository.commitMediaPage(accountKey, mediaPath,
        items, kind, cursorMs, hasMore, this.latestOf(items), Date.now());
    } catch (error) {
      // 缓存写入失败不阻塞浏览
    }
  }

  /** 空闲后调度一次后台 backfill */
  private scheduleBackfill(): void {
    if (this.backfillTimer !== -1) {
      return;
    }
    this.backfillTimer = setTimeout(() => {
      this.backfillTimer = -1;
      this.backfillTick();
    }, 3000);
  }

  /** 分批补全更早媒体，只写 RDB，不改当前 UI */
  private async backfillTick(): Promise<void> {
    if (this.backfillRunning || this.selecting || this.searchActive ||
      this.hasDateFilter() ||
      this.loadingOlder || this.refreshing || this.searching) {
      this.scheduleBackfill();
      return;
    }
    this.backfillRunning = true;
    const gen: number = this.generation;
    const accountKey: string = AccountStore.accountId(this.account);
    const mediaPath: string = this.networkPath();
    let hasMore: boolean = false;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context === undefined || context === null) {
        return;
      }
      await MetadataRepository.open(context);
      const state = await MetadataRepository.loadMediaState(accountKey, mediaPath);
      if (gen !== this.generation || AccountStore.accountId(this.account) !== accountKey) {
        return;
      }
      let upper: number = state !== null && state.backfillCursorMs > 0
        ? state.backfillCursorMs : (state !== null ? state.latestMs : 0);
      if (upper <= 0) {
        return;
      }
      for (let pageIndex = 0; pageIndex < 3; pageIndex++) {
        const page = await this.fetchMediaPage(
          mediaPath, upper, 0, MediaSearchService.pageSize(), '', 0);
        if (gen !== this.generation || AccountStore.accountId(this.account) !== accountKey) {
          return;
        }
        if (page.items.length === 0) {
          break;
        }
        await MetadataRepository.commitMediaPage(accountKey, mediaPath, page.items,
          'backfill', page.oldestMs, page.hasMore, page.oldestMs, Date.now());
        if (gen !== this.generation || AccountStore.accountId(this.account) !== accountKey) {
          return;
        }
        hasMore = page.hasMore;
        if (page.oldestMs <= 0 || page.oldestMs >= upper || !page.hasMore) {
          break;
        }
        upper = page.oldestMs;
      }
    } catch (error) {
      // 保留 cursor，下次继续
    } finally {
      this.backfillRunning = false;
      if (hasMore) {
        this.scheduleBackfill();
      }
    }
  }

  /** 按筛选条件与搜索关键词重建月份分组 */
  private applyFilter(): void {
    const anchor: MediaScrollAnchor | null = this.pendingAnchor;
    this.pendingAnchor = null;
    const filtered: MediaItem[] = [];
    const keyword: string = this.appliedQuery.trim().toLowerCase();
    for (let index = 0; index < this.items.length; index++) {
      const item: MediaItem = this.items[index];
      if (!this.matchesFilter(item)) {
        continue;
      }
      if (keyword.length > 0 && !this.matchesQuery(item, keyword)) {
        continue;
      }
      filtered.push(item);
    }
    if (keyword.length > 0) {
      for (let index = 0; index < this.serverResults.length; index++) {
        const item: MediaItem = this.serverResults[index];
        if (!this.matchesFilter(item)) {
          continue;
        }
        if (!this.matchesQuery(item, keyword)) {
          continue;
        }
        this.appendUniqueResult(filtered, item);
      }
    }
    filtered.sort((a: MediaItem, b: MediaItem): number => this.compareMedia(a, b));
    this.displayItems = filtered;
    this.rebuildGrid();
    if (anchor !== null) {
      this.restoreAnchor(anchor);
    } else if (filtered.length > 0) {
      this.updateVisibleDateRange(0, 0);
    }
    const valid: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      const id: string = this.selectedIds[index];
      for (let itemIndex = 0; itemIndex < filtered.length; itemIndex++) {
        if (filtered[itemIndex].fileId === id) {
          valid.push(id);
          break;
        }
      }
    }
    this.selectedIds = valid;
    if (this.selecting && valid.length === 0) {
      this.exitSelecting();
    }
  }

  /** 重建扁平瀑布流与月份索引 */
  private rebuildGrid(): void {
    const layout = layoutMediaSection(this.displayItems, this.mediaContentWidth(), this.columnsCount(), 6, this.square);
    this.cellSource.setCells(layout.cells);
    this.buildMonthIndex();
    this.lastVerifyKey = '';
    this.lastDateFirst = -1;
    this.lastDateLast = -1;
    if (this.displayItems.length === 0) {
      this.visibleDateText = '';
    }
  }

  /** 捕获当前首个可见媒体作为滚动锚点 */
  private captureAnchor(): MediaScrollAnchor | null {
    if (this.displayItems.length === 0) {
      return null;
    }
    const index: number = Math.max(0, Math.min(this.visibleFirst, this.displayItems.length - 1));
    return {
      fileId: this.displayItems[index].fileId,
      index: index,
      atTop: this.visibleFirst <= 0
    };
  }

  /** 回到顶部的锚点 */
  private topAnchor(): MediaScrollAnchor {
    return { fileId: '', index: 0, atTop: true };
  }

  /** 布局完成后恢复滚动位置 */
  private restoreAnchor(anchor: MediaScrollAnchor): void {
    setTimeout(() => {
      if (this.displayItems.length === 0) {
        return;
      }
      if (anchor.atTop) {
        this.listScroller.scrollToIndex(0, false, ScrollAlign.START);
        this.updateVisibleDateRange(0, 0);
        return;
      }
      let target: number = -1;
      for (let index = 0; index < this.displayItems.length; index++) {
        if (this.displayItems[index].fileId === anchor.fileId) {
          target = index;
          break;
        }
      }
      if (target < 0) {
        target = Math.max(0, Math.min(anchor.index, this.displayItems.length - 1));
      }
      this.listScroller.scrollToIndex(target, false, ScrollAlign.START);
    }, 0);
  }

  /** 窗口宽度变化后重算瀑布流 */
  private onWindowWidthChanged(): void {
    const anchor: MediaScrollAnchor | null = this.captureAnchor();
    this.rebuildGrid();
    if (anchor !== null) {
      this.restoreAnchor(anchor);
    }
  }

  /** 构建月份标签与每月第一条媒体的扁平索引 */
  private buildMonthIndex(): void {
    this.monthStartIndexes = [];
    if (this.mediaSort !== MEDIA_SORT_SHOT) {
      return;
    }
    const seenKeys: Set<string> = new Set<string>();
    for (let index = 0; index < this.displayItems.length; index++) {
      const date: Date = new Date(mediaDate(this.displayItems[index]) > 0 ? mediaDate(this.displayItems[index]) : 0);
      const key: string = `${date.getFullYear()}-${date.getMonth() + 1}`;
      if (!seenKeys.has(key)) {
        seenKeys.add(key);
        this.monthStartIndexes.push(index);
      }
    }
  }

  /** 日期完整文案 */
  private fullDateText(ms: number): string {
    return Formatters.date(ms);
  }

  /** 是否启用了日期范围筛选 */
  private hasDateFilter(): boolean {
    return MediaFilter.hasDate(this.dateStartMs, this.dateEndMs);
  }

  /** 日期范围长文案 */
  private rangeLongLabel(startMs: number, endMs: number): string {
    if (startMs > 0 && endMs > 0) {
      return Strings.text($r('app.string.date_range').id, [this.fullDateText(startMs), this.fullDateText(endMs)]);
    }
    if (startMs > 0) {
      return Strings.text($r('app.string.date_since').id, [this.fullDateText(startMs)]);
    }
    if (endMs > 0) {
      return Strings.text($r('app.string.date_until').id, [this.fullDateText(endMs)]);
    }
    return Strings.text($r('app.string.date_all').id);
  }

  /** 日期筛选当前值（完整日期，未设置显示不限） */
  private dateFilterLabel(): string {
    return MediaFilter.menuDateLabel(this.dateStartMs, this.dateEndMs);
  }

  /** 日期筛选完整文案 */
  private dateFilterLongLabel(): string {
    return MediaFilter.rangeLong(this.dateStartMs, this.dateEndMs);
  }

  /** 日期键，用于判断同一天 */
  private dateKeyOf(ms: number): string {
    const date: Date = new Date(ms > 0 ? ms : 0);
    return `${date.getFullYear()}-${date.getMonth() + 1}-${date.getDate()}`;
  }

  /** 语言切换后按当前可见范围重算日期副标题 */
  private onLanguageRevisionChanged(): void {
    const first: number = this.lastDateFirst;
    const last: number = this.lastDateLast;
    if (first < 0 || last < 0) {
      return;
    }
    // 清除早退缓存，强制按当前语言重新计算
    this.lastDateFirst = -1;
    this.lastDateLast = -1;
    this.updateVisibleDateRange(first, last);
  }

  /** 按当前可见首尾媒体更新副标题日期范围 */
  private updateVisibleDateRange(first: number, last: number): void {
    if (this.displayItems.length === 0) {
      this.visibleDateText = '';
      this.currentMonthIndex = 0;
      this.lastDateFirst = -1;
      this.lastDateLast = -1;
      return;
    }
    const start: number = Math.max(0, Math.min(first, this.displayItems.length - 1));
    const end: number = Math.max(start, Math.min(last, this.displayItems.length - 1));
    if (start === this.lastDateFirst && end === this.lastDateLast) {
      return;
    }
    this.lastDateFirst = start;
    this.lastDateLast = end;
    const firstMs: number = mediaDate(this.displayItems[start]);
    const lastMs: number = mediaDate(this.displayItems[end]);
    if (this.dateKeyOf(firstMs) === this.dateKeyOf(lastMs)) {
      this.visibleDateText = this.fullDateText(firstMs);
    } else {
      const firstDate: Date = new Date(firstMs > 0 ? firstMs : 0);
      const lastDate: Date = new Date(lastMs > 0 ? lastMs : 0);
      if (firstDate.getFullYear() === lastDate.getFullYear()) {
        this.visibleDateText = Strings.text($r('app.string.date_range').id,
          [Formatters.date(firstMs), Formatters.monthDay(lastMs)]);
      } else {
        this.visibleDateText = Strings.text($r('app.string.date_range').id,
          [Formatters.date(firstMs), Formatters.date(lastMs)]);
      }
    }
    let monthIndex: number = 0;
    for (let index = 0; index < this.monthStartIndexes.length; index++) {
      if (this.monthStartIndexes[index] <= start) {
        monthIndex = index;
      } else {
        break;
      }
    }
    this.currentMonthIndex = monthIndex;
  }

  /** 当前类型与月份是否包含该媒体 */
  private matchesFilter(item: MediaItem): boolean {
    if (!MediaFilter.matchesTypeModes(item, this.mediaTypeModes)) {
      return false;
    }
    return MediaFilter.matches(item, true, true, this.mediaPaths,
      this.dateStartMs, this.dateEndMs, OwnerFilter.userId(this.account), this.mediaOwnerOnly,
      this.mediaOwnerIds, this.mediaOwnerNames, OwnerFilter.userName(this.account));
  }

  /** 名称/路径是否匹配搜索关键词 */
  private matchesQuery(item: MediaItem, keyword: string): boolean {
    return item.name.toLowerCase().includes(keyword) ||
      item.path.toLowerCase().includes(keyword);
  }

  /** 按 fileId 追加不重复的媒体 */
  private appendUniqueResult(target: MediaItem[], item: MediaItem): void {
    for (let index = 0; index < target.length; index++) {
      if (target[index].fileId === item.fileId) {
        return;
      }
    }
    target.push(item);
  }

  /** 进入搜索态 */
  private beginSearch(): void {
    this.selecting = false;
    this.selectedIds = [];
    this.showMainMenu = false;
    this.resetSearch();
    this.searchActive = true;
  }

  /** 取消搜索 */
  private cancelSearch(): void {
    this.resetSearch();
  }

  /** 输入变化：立即本地过滤，服务器搜索延迟触发 */
  private onSearchInputChanged(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
    const term: string = this.query.trim();
    this.appliedQuery = term;
    this.searchSubmitted = term.length > 0;
    this.serverResults = [];
    this.searchLoading = false;
    this.pendingAnchor = this.topAnchor();
    this.applyFilter();
    if (term.length >= 2 && !this.selecting) {
      this.searchTimer = setTimeout(() => {
        this.searchTimer = -1;
        this.runServerSearch(term);
      }, 300);
    }
  }

  /** 键盘搜索：应用关键词并立即触发服务器补全 */
  private submitSearch(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const term: string = this.query.trim();
    if (term.length === 0) {
      return;
    }
    this.appliedQuery = term;
    this.searchSubmitted = true;
    this.serverResults = [];
    this.pendingAnchor = this.topAnchor();
    this.applyFilter();
    if (term.length >= 2 && !this.selecting) {
      this.runServerSearch(term);
    }
  }

  /** 兼容旧调用的本地过滤入口 */
  private onQueryChanged(value: string): void {
    this.query = value;
    this.onSearchInputChanged();
  }

  /** 服务器文件名补全 */
  private async runServerSearch(term: string): Promise<void> {
    const seq: number = this.searchSeq + 1;
    this.searchSeq = seq;
    this.searchLoading = true;
    try {
      const results: MediaItem[] =
        await MediaSearchService.searchByName(this.account, this.networkPath(), term, 100);
      if (seq !== this.searchSeq) {
        return;
      }
      this.serverResults = results;
      this.applyFilter();
    } catch (error) {
      if (seq === this.searchSeq) {
        this.serverResults = [];
        this.applyFilter();
        this.toast(Strings.text($r('app.string.media_toast_search_degraded').id));
      }
    } finally {
      if (seq === this.searchSeq) {
        this.searchLoading = false;
      }
    }
  }

  /** 清理搜索状态 */
  private resetSearch(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
    this.query = '';
    this.appliedQuery = '';
    this.searchActive = false;
    this.searchSubmitted = false;
    this.serverResults = [];
    this.searchLoading = false;
    this.pendingAnchor = this.topAnchor();
    this.applyFilter();
  }

  /** 关闭搜索栏 */
  private closeSearch(): void {
    this.resetSearch();
  }

  /** 图片预览列表 */
  private previewImages(): MediaItem[] {
    const result: MediaItem[] = [];
    for (let index = 0; index < this.displayItems.length; index++) {
      if (!this.displayItems[index].isVideo) {
        result.push(this.displayItems[index]);
      }
    }
    return result;
  }

  /** 当前预览图片 */
  private previewItem(): MediaItem {
    const list: MediaItem[] = this.previewImages();
    if (this.previewIndex >= 0 && this.previewIndex < list.length) {
      return list[this.previewIndex];
    }
    return createEmptyMediaItem();
  }

  /** 初始化账号级列数与布局 */
  private initMediaPrefs(): void {
    this.columns = this.account.mediaColumns > 0 ? this.account.mediaColumns : (this.wide ? 5 : 3);
    this.square = this.account.mediaLayout === 'square';
    const savedSort: string = this.account.mediaSort;
    if (savedSort === MEDIA_SORT_NAME || savedSort === MEDIA_SORT_SIZE ||
      savedSort === MEDIA_SORT_SHOT) {
      this.mediaSort = savedSort;
      this.mediaAscending = this.account.mediaAscending;
    } else {
      this.mediaSort = MEDIA_SORT_SHOT;
      this.mediaAscending = false;
    }
  }

  /** 网格宽度 */
  private mediaContentWidth(): number {
    const base: number = this.contentWidth > 0 ? this.contentWidth : this.windowWidth;
    return Math.max(240, base - 32);
  }

  /** 当前列数，按实际内容宽度收敛 */
  private columnsCount(): number {
    const preferred: number = this.columns > 0 ? this.columns : (this.wide ? 5 : 3);
    return Math.max(2, Math.min(preferred, this.maxColumns()));
  }

  /** 最大列数（按内容宽度约束最小格子宽度） */
  private maxColumns(): number {
    const fit: number = Math.floor(this.mediaContentWidth() / 96);
    const limit: number = this.wide ? 8 : 6;
    return Math.max(2, Math.min(limit, fit));
  }

  /** 调整列数并持久化 */
  private changeColumns(value: number): void {
    const next: number = Math.max(2, Math.min(this.maxColumns(), value));
    if (next === this.columnsCount()) {
      return;
    }
    this.columns = next;
    const anchor: MediaScrollAnchor | null = this.captureAnchor();
    this.rebuildGrid();
    if (anchor !== null) {
      this.restoreAnchor(anchor);
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      AccountStore.saveMediaColumns(context, this.account, next);
    }
  }

  /** 切换方格/原始比例并持久化 */
  private setSquare(value: boolean): void {
    if (this.square === value) {
      return;
    }
    this.square = value;
    const anchor: MediaScrollAnchor | null = this.captureAnchor();
    this.rebuildGrid();
    if (anchor !== null) {
      this.restoreAnchor(anchor);
    }
    if (!value) {
      this.scheduleDimensionEnrichment();
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      AccountStore.saveMediaLayout(context, this.account, value ? 'square' : 'ratio');
    }
  }

  /** 顶部副标题：当前可见日期范围或搜索结果 */
  private subtitleText(): string {
    if (this.selecting) {
      return Strings.text($r('app.string.header_selected_count').id, [this.selectedIds.length]);
    }
    if (this.searchSubmitted && this.appliedQuery.trim().length > 0) {
      if (this.searchLoading) {
        return Strings.text($r('app.string.media_searching_for').id, [this.appliedQuery.trim()]);
      }
      return Strings.text($r('app.string.media_found_count').id, [this.displayItems.length]);
    }
    if (this.hasDateFilter()) {
      return this.dateFilterLongLabel();
    }
    if (this.visibleDateText.length > 0) {
      return this.visibleDateText;
    }
    return this.searching ? Strings.text($r('app.string.empty_search_media_title').id) : Strings.text($r('app.string.empty_media').id);
  }

  /** 当前媒体范围标签：不限 / 单个目录名 / 已选N个目录 */
  private mediaScopeLabel(): string {
    const normalized: string[] = MediaScope.normalize(this.mediaPaths);
    if (normalized.length === 0) {
      return Strings.text($r('app.string.common_unlimited').id);
    }
    if (normalized.length === 1) {
      return MediaScope.displayName(normalized[0]);
    }
    return Strings.plural($r('app.plural.folder_selected_n').id,
      normalized.length, [normalized.length]);
  }

  /** 当前媒体类型标签 */
  private mediaTypeLabel(): string {
    return MediaFilter.typeModesLabel(this.mediaTypeModes);
  }

  /** 当前所属用户模式：all / mine / user */
  private mediaOwnerMode(): string {
    if (this.mediaOwnerIds.length > 0) {
      return 'user';
    }
    return this.mediaOwnerOnly ? 'mine' : 'all';
  }

  /** 所属用户文案：未启用显示不限 */
  private mediaOwnerLabel(): string {
    if (this.mediaOwnerIds.length === 0 && this.mediaOwnerOnly) {
      const name: string = OwnerFilter.userName(this.account);
      return name.length > 0 ? name : OwnerFilter.userId(this.account);
    }
    return MediaFilter.ownerModesLabel(this.mediaOwnerIds, this.mediaOwnerNames,
      OwnerFilter.userId(this.account), OwnerFilter.userName(this.account));
  }

  /** 是否启用了服务端 owner 过滤 */
  private ownerFilterActive(): boolean {
    return this.mediaOwnerOnly || this.mediaOwnerIds.length > 0;
  }

  /** 服务端单用户 owner 条件 */
  private ownerQueryId(): string {
    return this.mediaOwnerOnly ? OwnerFilter.userId(this.account) : '';
  }

  /** 服务端多用户 owner 条件 */
  private ownerQueryIds(): string[] {
    return this.mediaOwnerOnly ? [] : this.mediaOwnerIds;
  }

  /** 搜索媒体；服务端拒绝 owner/原图日期条件时回退为本地过滤 */
  private async searchMedia(path: string, upper: number, lower: number,
    paginate: boolean, dateField: string = MEDIA_DATE_FIELD_MODIFIED): Promise<MediaSearchResult> {
    const ownerId: string = this.ownerServerUnsupported ? '' : this.ownerQueryId();
    const ownerIds: string[] = this.ownerServerUnsupported ? [] : this.ownerQueryIds();
    try {
      return await MediaSearchService.search(this.account, path, upper, lower, paginate,
        ownerId, ownerIds, dateField);
    } catch (error) {
      if (!this.ownerServerUnsupported && this.ownerFilterActive()) {
        this.ownerServerUnsupported = true;
        return await this.searchMedia(path, upper, lower, paginate, dateField);
      }
      if (dateField === MEDIA_DATE_FIELD_ORIGINAL) {
        this.dateServerUnsupported = true;
        return await this.searchMedia(path, this.fullQueryUpper(), 0, paginate,
          MEDIA_DATE_FIELD_MODIFIED);
      }
      throw error instanceof Error ? error : new Error('Media search failed');
    }
  }

  /** 拉取单页媒体；服务端拒绝 owner/原图日期条件时回退 */
  private async fetchMediaPage(path: string, upper: number, lower: number, limit: number,
    token: string, offset: number,
    dateField: string = MEDIA_DATE_FIELD_MODIFIED): Promise<MediaPageResult> {
    const ownerId: string = this.ownerServerUnsupported ? '' : this.ownerQueryId();
    const ownerIds: string[] = this.ownerServerUnsupported ? [] : this.ownerQueryIds();
    try {
      return await MediaSearchService.fetchPage(this.account, path, upper, lower, limit,
        token, offset, ownerId, ownerIds, dateField);
    } catch (error) {
      if (!this.ownerServerUnsupported && this.ownerFilterActive()) {
        this.ownerServerUnsupported = true;
        return await this.fetchMediaPage(path, upper, lower, limit, token, offset, dateField);
      }
      if (dateField === MEDIA_DATE_FIELD_ORIGINAL) {
        this.dateServerUnsupported = true;
        return await this.fetchMediaPage(path, this.fullQueryUpper(), 0, limit, '', 0,
          MEDIA_DATE_FIELD_MODIFIED);
      }
      throw error instanceof Error ? error : new Error('Media search failed');
    }
  }

  /** 无日期预筛时的查询上界 */
  private fullQueryUpper(): number {
    return Date.now() + 86400000;
  }

  /** 拉取更新媒体；服务端拒绝 owner 条件时回退 */
  private async searchNewerMedia(path: string, afterDate: number): Promise<MediaItem[]> {
    const ownerId: string = this.ownerServerUnsupported ? '' : this.ownerQueryId();
    const ownerIds: string[] = this.ownerServerUnsupported ? [] : this.ownerQueryIds();
    try {
      return await MediaSearchService.searchNewer(this.account, path, afterDate, ownerId, ownerIds);
    } catch (error) {
      if (this.ownerServerUnsupported || !this.ownerFilterActive()) {
        throw error instanceof Error ? error : new Error('Media search failed');
      }
      this.ownerServerUnsupported = true;
      return await MediaSearchService.searchNewer(this.account, path, afterDate, '', []);
    }
  }

  /** 拉取日期范围媒体；服务端拒绝 owner 条件时回退 */
  private async searchRangeMedia(path: string, newest: number, oldest: number,
    limit: number): Promise<MediaPageResult> {
    const ownerId: string = this.ownerServerUnsupported ? '' : this.ownerQueryId();
    const ownerIds: string[] = this.ownerServerUnsupported ? [] : this.ownerQueryIds();
    try {
      return await MediaSearchService.searchRange(this.account, path, newest, oldest, limit,
        ownerId, ownerIds);
    } catch (error) {
      if (this.ownerServerUnsupported || !this.ownerFilterActive()) {
        throw error instanceof Error ? error : new Error('Media search failed');
      }
      this.ownerServerUnsupported = true;
      return await MediaSearchService.searchRange(this.account, path, newest, oldest, limit,
        '', []);
    }
  }

  /** 排序项文案 */
  private mediaSortMenuLabel(label: string, key: string): string {
    if (this.mediaSort !== key) {
      return label;
    }
    return `${label} ${this.mediaAscending ? '↑' : '↓'}`;
  }

  /** 比较两个媒体 */
  private compareMedia(a: MediaItem, b: MediaItem): number {
    let compared: number = 0;
    if (this.mediaSort === MEDIA_SORT_NAME) {
      compared = Formatters.compareNames(a.name, b.name);
    } else if (this.mediaSort === MEDIA_SORT_SIZE) {
      compared = a.size - b.size;
    } else {
      compared = mediaDate(a) - mediaDate(b);
    }
    if (compared === 0) {
      compared = Formatters.compareNames(a.name, b.name);
    }
    if (compared === 0) {
      compared = Formatters.compareRaw(a.path, b.path);
    }
    return this.mediaAscending ? compared : -compared;
  }

  /** 切换媒体排序并保存 */
  private setMediaSort(sort: string): void {
    if (sort !== MEDIA_SORT_SHOT && sort !== MEDIA_SORT_NAME &&
      sort !== MEDIA_SORT_SIZE) {
      return;
    }
    if (this.mediaSort === sort) {
      this.mediaAscending = !this.mediaAscending;
    } else {
      this.mediaSort = sort;
      this.mediaAscending = sort !== MEDIA_SORT_SHOT;
    }
    this.pendingAnchor = this.captureAnchor();
    this.applyFilter();
    this.saveMediaSort();
  }

  /** 保存媒体排序偏好 */
  private saveMediaSort(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    AccountStore.saveMediaSort(context, this.account, this.mediaSort, this.mediaAscending);
  }

  /** 打开所属用户筛选（服务器候选 + 即时多选并集） */
  private openOwnerPicker(): void {
    this.showMainMenu = false;
    // 账号偏好为“仅自己”时，预置当前用户以便列表显示勾选
    if (this.mediaOwnerOnly && this.mediaOwnerIds.length === 0) {
      const currentId: string = OwnerFilter.userId(this.account);
      if (currentId.length > 0) {
        this.mediaOwnerIds = [currentId];
        this.mediaOwnerNames = [OwnerFilter.userName(this.account)];
      }
    }
    this.sheetKind = 'owner';
    this.sheetVisible = true;
    this.onModalChange(true);
  }

  /** 即时切换所属用户：更新选择并防抖重载 */
  private toggleMediaOwner(item: ShareeItem): void {
    const ids: string[] = [];
    const names: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.mediaOwnerIds.length; index++) {
      const id: string = this.mediaOwnerIds[index];
      if (id === item.id) {
        found = true;
      } else {
        ids.push(id);
        names.push(this.mediaOwnerNames.length > index ? this.mediaOwnerNames[index] : '');
      }
    }
    if (!found) {
      ids.push(item.id);
      names.push(item.displayName);
    }
    this.mediaOwnerIds = ids;
    this.mediaOwnerNames = names;
    this.mediaOwnerOnly = false;
    this.ownerServerUnsupported = false;
    this.selectedIds = [];
    this.selecting = false;
    this.applyFilter();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      AccountStore.saveMediaOwnerOnly(context, this.account, false);
    }
    if (this.ownerReloadTimer !== -1) {
      clearTimeout(this.ownerReloadTimer);
    }
    this.ownerReloadTimer = setTimeout(() => {
      this.ownerReloadTimer = -1;
      this.reloadMediaAfterFilterChange();
    }, 300);
  }

  /** 清空所属用户筛选（不限）并重新加载 */
  private clearMediaOwnerFilter(): void {
    if (!this.ownerFilterActive()) {
      return;
    }
    if (this.ownerReloadTimer !== -1) {
      clearTimeout(this.ownerReloadTimer);
      this.ownerReloadTimer = -1;
    }
    this.mediaOwnerOnly = false;
    this.mediaOwnerIds = [];
    this.mediaOwnerNames = [];
    this.ownerServerUnsupported = false;
    this.selectedIds = [];
    this.selecting = false;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      AccountStore.saveMediaOwnerOnly(context, this.account, false);
    }
    this.applyFilter();
    this.reloadMediaAfterFilterChange();
  }

  /** 筛选变更后清空分页并重新加载；保留搜索关键词与目录范围 */
  private async reloadMediaAfterFilterChange(): Promise<void> {
    this.generation = this.generation + 1;
    this.lastVerifyKey = '';
    this.pendingAnchor = null;
    this.olderToken = '';
    this.olderOffset = 0;
    this.olderServerPaginated = false;
    this.olderQueryUpper = 0;
    this.ownerFillAttempts = 0;
    this.items = [];
    this.displayItems = [];
    this.monthStartIndexes = [];
    this.cellSource.setCells([]);
    this.visibleDateText = '';
    this.currentMonthIndex = 0;
    this.hasMore = true;
    this.prepareSearchForReload();
    if (this.hasDateFilter()) {
      this.loading = false;
      await this.applyDateFilter(this.dateStartMs, this.dateEndMs);
      await this.fillForOwnerFilter();
      return;
    }
    this.loading = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      await this.loadLocal(context);
    } else {
      await this.load();
    }
    await this.fillForOwnerFilter();
  }

  /** 筛选重载时保留搜索词与已取回结果，只取消进行中的搜索请求 */
  private prepareSearchForReload(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
    this.searchLoading = false;
  }

  /** owner 回退本地过滤时，自动补页避免首屏空白 */
  private async fillForOwnerFilter(): Promise<void> {
    if (this.displayItems.length > 0 ||
      (this.hasDateFilter() && !this.dateServerUnsupported) ||
      (!this.ownerFilterActive() && !this.dateServerUnsupported && !this.hasTypeFilter())) {
      return;
    }
    while (this.ownerFillAttempts < 8 && this.hasMore &&
      this.displayItems.length === 0 && !this.loading && !this.loadingOlder) {
      this.ownerFillAttempts = this.ownerFillAttempts + 1;
      await this.loadOlder();
    }
  }

  /** 打开拍摄日期弹窗 */
  private openDatePicker(): void {
    this.sheetKind = 'date';
    this.sheetVisible = true;
    this.onModalChange(true);
  }

  /** 打开媒体类型弹窗 */
  private openTypePicker(): void {
    this.sheetKind = 'type';
    this.sheetVisible = true;
    this.onModalChange(true);
  }

  /** 媒体类型变化：本地即时过滤（服务端始终返回图片+视频） */
  private onMediaTypeToggled(): void {
    this.selectedIds = [];
    this.selecting = false;
    this.applyFilter();
    // 类型筛选使当前列表为空且仍有更早数据时，自动补载避免误报“没有图片/视频”
    if (this.displayItems.length === 0 && this.hasMore && this.hasTypeFilter() &&
      !this.hasDateFilter()) {
      this.fillForOwnerFilter();
    }
  }

  /** 关闭媒体类型弹窗 */
  private closeTypeSheet(): void {
    this.sheetVisible = false;
    this.onModalChange(false);
  }

  /** 应用日期筛选并按范围补拉（拍摄日期优先，缺失回退修改日期） */
  private async applyDateFilter(startMs: number, endMs: number): Promise<void> {
    this.dateStartMs = startMs;
    this.dateEndMs = endMs;
    this.olderToken = '';
    this.olderOffset = 0;
    this.olderServerPaginated = false;
    this.olderQueryUpper = 0;
    this.pendingAnchor = this.topAnchor();
    this.applyFilter();
    if (!this.hasDateFilter()) {
      this.dateServerUnsupported = false;
      this.dateFilterLoading = false;
      return;
    }
    const gen: number = this.generation;
    const upper: number = endMs > 0 ? endMs : this.fullQueryUpper();
    const lower: number = startMs > 0 ? startMs : 0;
    this.dateFilterLoading = true;
    try {
      let originalHasMore: boolean = false;
      // 1) 拍摄日期区间（含原始日期的图片/视频）
      if (!this.dateServerUnsupported) {
        const original: MediaSearchResult = await this.searchMedia(
          this.networkPath(), upper, lower, true, MEDIA_DATE_FIELD_ORIGINAL);
        if (gen !== this.generation) {
          return;
        }
        originalHasMore = original.hasMore;
        if (original.items.length > 0) {
          this.mergeIntoItems(original.items);
          await this.commitMediaPage(original.items, 'verify', 0, false);
        }
      }
      // 2) 修改日期区间（覆盖缺少拍摄日期的图片/视频，本地再按有效日期过滤）
      const modified: MediaSearchResult = await this.searchMedia(
        this.networkPath(), upper, lower, true, MEDIA_DATE_FIELD_MODIFIED);
      if (gen !== this.generation) {
        return;
      }
      this.hasMore = originalHasMore || modified.hasMore;
      if (modified.items.length > 0) {
        this.mergeIntoItems(modified.items);
        await this.commitMediaPage(modified.items, 'verify', 0, false);
      }
      this.applyFilter();
      this.enrichDimensions(this.displayItems.slice(0, 20));
      this.scheduleDimensionEnrichment();
    } catch (error) {
      if (gen === this.generation) {
        this.toast(Strings.text($r('app.string.error_load').id));
      }
    } finally {
      if (gen === this.generation) {
        this.dateFilterLoading = false;
      }
    }
    await this.fillForOwnerFilter();
    if (this.displayItems.length === 0) {
      this.toast(Strings.text($r('app.string.empty_media_date').id));
    }
  }

  /** 跳转到指定月份第一条媒体 */
  private scrollToMonth(index: number): void {
    if (index < 0 || index >= this.monthStartIndexes.length) {
      return;
    }
    this.listScroller.scrollToIndex(this.monthStartIndexes[index], true, ScrollAlign.START);
  }

  /** 打开媒体文件夹选择器 */
  private openFolderPicker(): void {
    this.folderPickerMode = 'scope';
    this.folderPickerTitle = Strings.text($r('app.string.label_directory_scope').id);
    this.sheetKind = 'folder';
    this.sheetVisible = true;
    this.onModalChange(true);
  }

  /** 打开移动目标选择器 */
  private openMovePicker(): void {
    if (this.selectedIds.length === 0) {
      return;
    }
    this.folderPickerMode = 'move';
    this.folderPickerTitle = Strings.text($r('app.string.action_move_to').id);
    this.moveTargetVisible = true;
    this.onModalChange(true);
  }

  /** 打开复制目标选择器 */
  private openCopyPicker(): void {
    if (this.selectedIds.length === 0) {
      return;
    }
    this.folderPickerMode = 'copy';
    this.folderPickerTitle = Strings.text($r('app.string.action_copy_to').id);
    this.moveTargetVisible = true;
    this.onModalChange(true);
  }

  /** 关闭移动/复制目标选择器 */
  private closeMoveTarget(): void {
    this.moveTargetVisible = false;
    this.onModalChange(this.selecting);
    this.restoreRootFocus();
  }

  /** 关闭弹层 */
  private closeFolderPicker(): void {
    this.sheetVisible = false;
    this.itemShareFiles = [];
    this.onModalChange(this.selecting);
  }

  /** 弹层关闭后把焦点还给页面，保证键盘操作不中断 */
  private restoreRootFocus(): void {
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('media-root');
      } catch (error) {
        // 页面已卸载时忽略
      }
    }, 0);
  }

  /** Sheet 关闭后的统一状态恢复 */
  private onSheetDisappear(): void {
    this.sheetVisible = false;
    this.sheetKind = '';
    this.itemShareFiles = [];
    this.onModalChange(this.selecting);
    this.restoreRootFocus();
  }

  /** 打开媒体 */
  private openItem(item: MediaItem): void {
    if (this.selecting) {
      this.toggleSelect(item);
      return;
    }
    if (item.isVideo) {
      this.openVideo(item);
      return;
    }
    this.previewItems = this.buildMediaPreviewItems();
    this.previewIndex = this.mediaIndexOf(item);
    this.previewStartIndex = this.previewIndex;
    this.showPreview = true;
    this.openGlobalPreview((): void => {
      this.closePreview();
    });
    this.onModalChange(true);
  }

  /** 标题栏进入空选择模式 */
  private enterSelectingMode(): void {
    if (this.displayItems.length === 0) {
      return;
    }
    this.selecting = true;
    this.selectedIds = [];
    this.showMainMenu = false;
    this.onModalChange(true);
  }

  /** 长按进入选择模式 */
  private enterSelect(item: MediaItem): void {
    if (!this.selecting) {
      this.selecting = true;
    }
    this.toggleSelect(item);
    this.onModalChange(true);
  }

  /** Ctrl/Shift 点击：切换多选（PC 键鼠） */
  private onMediaModifierTap(item: MediaItem, ctrl: boolean, shift: boolean): boolean {
    if (!ctrl && !shift) {
      return false;
    }
    if (!this.selecting) {
      this.enterSelect(item);
    } else {
      this.toggleSelect(item);
      this.onModalChange(this.selecting);
    }
    return true;
  }

  /** 右键：记录菜单目标，由 bindContextMenu 弹出上下文菜单 */
  private handleMediaMouse(event: MouseEvent, item: MediaItem): void {
    if (event.button === MouseButton.Right && event.action === MouseAction.Press) {
      this.mediaMenuItem = item;
    }
  }

  /** 切换选择 */
  private toggleSelect(item: MediaItem): void {
    const position: number = this.selectedIds.indexOf(item.fileId);
    const next: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      if (index !== position) {
        next.push(this.selectedIds[index]);
      }
    }
    if (position < 0) {
      next.push(item.fileId);
    }
    this.selectedIds = next;
    if (next.length === 0) {
      this.exitSelecting();
    }
  }

  /** 全选/取消全选 */
  private toggleSelectAll(): void {
    if (this.workingText.length > 0) {
      return;
    }
    const visible: MediaItem[] = this.displayItems;
    if (this.selectedIds.length > 0 && this.selectedIds.length === visible.length) {
      this.exitSelecting();
      return;
    }
    const ids: string[] = [];
    for (let index = 0; index < visible.length; index++) {
      ids.push(visible[index].fileId);
    }
    this.selectedIds = ids;
  }

  /** 当前是否已全选 */
  private allSelected(): boolean {
    return this.displayItems.length > 0 && this.selectedIds.length === this.displayItems.length;
  }

  /** 退出选择模式 */
  private exitSelecting(): void {
    this.selecting = false;
    this.selectedIds = [];
    this.onModalChange(false);
  }

  /** 系统返回：视频/图片预览 → 面板 → 多选 → 搜索 */
  private handleBack(): boolean {
    if (this.showItemActivity) {
      this.closeItemActivity();
      return true;
    }
    if (this.showItemRename) {
      this.closeItemRename();
      return true;
    }
    if (this.showVideo) {
      this.closeVideo();
      return true;
    }
    if (this.showPreview) {
      this.closePreview();
      return true;
    }
    if (this.moveTargetVisible) {
      this.closeMoveTarget();
      return true;
    }
    if (this.sheetVisible) {
      this.sheetVisible = false;
      return true;
    }
    if (this.selecting) {
      this.exitSelecting();
      return true;
    }
    if (this.searchActive) {
      this.closeSearch();
      return true;
    }
    return false;
  }

  /** 删除选中媒体 */
  private confirmDeleteSelected(): void {
    if (this.selectedIds.length === 0) {
      return;
    }
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_delete_media_title'),
      message: Strings.plural($r('app.plural.dialog_delete_media_message').id,
        this.selectedIds.length, [this.selectedIds.length]),
      confirmText: $r('app.string.common_delete'),
      danger: true
    }, (): void => {
      this.deleteSelected();
    });
  }

  /** 逐个删除选中媒体 */
  private async deleteSelected(): Promise<void> {
    const ids: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      ids.push(this.selectedIds[index]);
    }
    let failed: number = 0;
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    for (let index = 0; index < ids.length; index++) {
      if (epoch !== this.switchEpoch) {
        break;
      }
      const item: MediaItem | null = this.findItem(ids[index]);
      if (item === null) {
        continue;
      }
      try {
        await CloudService.removeItem(acc, mediaToCloudFile(item));
        try {
          await MetadataRepository.deletePathTree(AccountStore.accountId(acc), item.path);
        } catch (cacheError) {
          // 由下一次同步纠正
        }
        this.removeItem(item.fileId);
      } catch (error) {
        failed = failed + 1;
      }
    }
    if (epoch !== this.switchEpoch) {
      return;
    }
    this.exitSelecting();
    await this.persist();
    this.applyFilter();
    if (failed > 0) {
      UiFeedback.toast(this.getUIContext(), $r('app.string.toast_media_deleted_partial').id,
        [Math.max(0, ids.length - failed), failed]);
    } else {
      UiFeedback.toast(this.getUIContext(), $r('app.string.toast_media_deleted').id, [ids.length]);
    }
  }

  /** 当前媒体菜单是否属于该条目 */
  private isMediaMenuOpen(item: MediaItem): boolean {
    return this.mediaMenuVisible && this.mediaMenuItem !== null &&
      this.mediaMenuItem.fileId === item.fileId;
  }

  /** 单个媒体的二点菜单项（统一动作目录） */
  private mediaItemMenuItems(item: MediaItem): SelectionMenuItemSpec[] {
    const availability: ActionAvailability = availabilityOfMedia(item, this.account,
      this.sharingEnabled, this.reshareEnabled);
    const entries: SelectionMenuItemSpec[] = [];
    entries.push(buildItemAction(ItemActionKey.FAVORITE,
      item.favorite
        ? Strings.text($r('app.string.action_unfavorite').id)
        : Strings.text($r('app.string.action_add_favorite').id),
      availability.favorite, false, item.favorite));
    entries.push(buildItemAction(ItemActionKey.ACTIVITY,
      Strings.text($r('app.string.activity_title').id), availability.activity));
    entries.push(buildItemAction(ItemActionKey.SHARE,
      Strings.text($r('app.string.action_share').id), availability.share));
    entries.push(buildItemAction(ItemActionKey.RENAME,
      Strings.text($r('app.string.action_rename').id), availability.rename));
    entries.push(buildItemAction(ItemActionKey.DOWNLOAD,
      Strings.text($r('app.string.action_download').id), availability.download));
    entries.push(buildItemAction(ItemActionKey.DELETE,
      Strings.text($r('app.string.common_delete').id), availability.delete, true));
    return orderItemActions(entries);
  }

  /** 处理单个媒体菜单 */
  private onMediaItemAction(key: string): void {
    const item: MediaItem | null = this.mediaMenuItem;
    this.mediaMenuVisible = false;
    if (item === null) {
      return;
    }
    PermissionDiagnostics.record('media', item.path, item.permissions, item.ownerId,
      item.mountType, false, this.sharingEnabled, this.reshareEnabled);
    if (key === 'favorite') {
      this.toggleItemFavorite(item);
    } else if (key === 'activity') {
      this.openItemActivity(item);
    } else if (key === 'share') {
      this.openItemShare(item);
    } else if (key === 'rename') {
      this.openItemRename(item);
    } else if (key === 'download') {
      this.downloadItem(item);
    } else if (key === 'delete') {
      this.confirmDeleteItem(item);
    }
  }

  /** 切换单个媒体收藏 */
  private async toggleItemFavorite(item: MediaItem): Promise<void> {
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    const next: boolean = !item.favorite;
    try {
      await FavoriteService.setFavorite(acc, item.path, next);
      item.favorite = next;
      await this.updateMetadataFavorite(acc, item.path, next);
      if (epoch !== this.switchEpoch) {
        return;
      }
      await this.persist();
      this.toast(next ? Strings.text($r('app.string.toast_favorite_added').id) : Strings.text($r('app.string.toast_favorite_removed').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      }
    }
  }

  /** 单文件共享 */
  private openItemShare(item: MediaItem): void {
    this.loadSharingPolicy();
    this.itemShareFiles = [mediaToCloudFile(item)];
    this.sheetKind = 'share';
    this.sheetVisible = true;
    this.onModalChange(true);
  }

  @Builder
  /** 重命名弹窗内容（供 CustomDialogController 引用） */
  renameDialogBuilder() {
    TextPromptDialog({
      dialogTitle: $r('app.string.media_rename_title'),
      placeholder: $r('app.string.placeholder_new_name'),
      confirmLabel: $r('app.string.action_rename'),
      initialValue: this.itemRenameValue,
      titleIcon: $r('app.media.ic_edit'),
      onCancel: (): void => {
        this.closeItemRename();
      },
      onConfirm: (value: string): void => {
        this.confirmItemRename(value);
      }
    })
  }

  /** 打开单文件重命名 */
  private openItemRename(item: MediaItem): void {
    this.itemRenameTarget = item;
    this.itemRenameValue = item.name;
    this.showItemRename = true;
    this.onModalChange(true);
    this.renameController.open();
  }

  /** 关闭单文件重命名 */
  private closeItemRename(): void {
    this.renameController.close();
    this.showItemRename = false;
    this.itemRenameTarget = null;
    this.onModalChange(this.selecting);
    this.restoreRootFocus();
  }

  /** 确认单文件重命名 */
  private confirmItemRename(value: string): void {
    this.renameController.close();
    this.renameMediaItem(value);
    this.restoreRootFocus();
  }

  /** 提交单文件重命名 */
  private async renameMediaItem(value: string): Promise<void> {
    const item: MediaItem | null = this.itemRenameTarget;
    this.showItemRename = false;
    this.itemRenameTarget = null;
    if (item === null) {
      this.onModalChange(this.selecting);
      return;
    }
    const clean: string = value.trim();
    if (clean.length === 0 || clean === item.name) {
      this.onModalChange(this.selecting);
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.workingText = Strings.text($r('app.string.media_working_renaming').id);
    try {
      const parent: string = this.parentPathOf(item.path);
      const targetPath: string = parent.length > 0 ? `${parent}/${clean}` : clean;
      const exists: boolean = await CloudService.exists(acc, targetPath);
      if (exists) {
        if (epoch === this.switchEpoch) {
          this.toast(Strings.text($r('app.string.media_toast_name_exists').id));
        }
        return;
      }
      await CloudService.moveItem(acc, item.path, targetPath, false);
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.movePathTree(AccountStore.accountId(acc), item.path, targetPath);
      } catch (cacheError) {
        // 由下一次同步纠正
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.renameMediaLocal(item, clean, targetPath);
      await this.persist();
      this.applyFilter();
      this.toast(Strings.text($r('app.string.toast_renamed').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_rename').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.workingText = '';
        this.onModalChange(this.selecting);
      }
    }
  }

  /** 同步本地媒体路径 */
  private renameMediaLocal(item: MediaItem, name: string, path: string): void {
    const oldPath: string = item.path;
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].fileId === item.fileId || this.items[index].path === oldPath) {
        this.items[index].name = name;
        this.items[index].path = path;
      }
    }
    for (let index = 0; index < this.serverResults.length; index++) {
      if (this.serverResults[index].fileId === item.fileId ||
        this.serverResults[index].path === oldPath) {
        this.serverResults[index].name = name;
        this.serverResults[index].path = path;
      }
    }
    item.name = name;
    item.path = path;
  }

  /** 下载单个媒体 */
  private downloadItem(item: MediaItem): void {
    const downloads: DownloadItem[] = [DownloadService.fileItem(mediaToCloudFile(item))];
    this.runDownload(downloads);
  }

  /** 确认删除单个媒体 */
  private confirmDeleteItem(item: MediaItem): void {
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_delete_media_title'),
      message: $r('app.string.dialog_delete_media_item_message', item.name),
      confirmText: $r('app.string.common_delete'),
      danger: true
    }, (): void => {
      this.deleteItem(item);
    });
  }

  /** 删除单个媒体 */
  private async deleteItem(item: MediaItem): Promise<void> {
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.workingText = Strings.text($r('app.string.media_working_deleting').id);
    try {
      await CloudService.removeItem(acc, mediaToCloudFile(item));
      // 元数据按捕获账号写入，避免切号后写到新账号
      try {
        await MetadataRepository.deletePathTree(AccountStore.accountId(acc), item.path);
      } catch (cacheError) {
        // 由下一次同步纠正
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.removeItem(item.fileId);
      await this.persist();
      this.applyFilter();
      this.toast(Strings.text($r('app.string.toast_deleted').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_delete').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.workingText = '';
      }
    }
  }

  /** 打开单文件动态 */
  private openItemActivity(item: MediaItem): void {
    this.itemActivityTarget = item;
    this.itemActivityEntries = [];
    this.itemActivityError = '';
    this.itemActivityLoading = true;
    this.showItemActivity = true;
    this.onModalChange(true);
    this.loadItemActivity(item);
  }

  /** 加载单文件动态 */
  private async loadItemActivity(item: MediaItem): Promise<void> {
    this.itemActivitySeq = this.itemActivitySeq + 1;
    const seq: number = this.itemActivitySeq;
    this.itemActivityLoading = true;
    this.itemActivityError = '';
    try {
      const entries: ActivityEntry[] = await CloudService.listFileActivity(this.account, item.fileId,
        false, item.path);
      if (seq !== this.itemActivitySeq || !this.showItemActivity) {
        return;
      }
      this.itemActivityEntries = entries;
    } catch (error) {
      if (seq !== this.itemActivitySeq || !this.showItemActivity) {
        return;
      }
      this.itemActivityEntries = [];
      this.itemActivityError = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
    } finally {
      if (seq === this.itemActivitySeq) {
        this.itemActivityLoading = false;
      }
    }
  }

  /** 关闭单文件动态 */
  private closeItemActivity(): void {
    this.showItemActivity = false;
    this.itemActivityTarget = null;
    this.itemActivityEntries = [];
    this.itemActivityError = '';
    this.itemActivityLoading = false;
    this.itemActivitySeq = this.itemActivitySeq + 1;
    this.onModalChange(this.selecting);
    this.restoreRootFocus();
  }

  /** 查找媒体 */
  private findItem(fileId: string): MediaItem | null {
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].fileId === fileId) {
        return this.items[index];
      }
    }
    for (let index = 0; index < this.serverResults.length; index++) {
      if (this.serverResults[index].fileId === fileId) {
        return this.serverResults[index];
      }
    }
    return null;
  }

  /** 从列表移除 */
  private removeItem(fileId: string): void {
    const next: MediaItem[] = [];
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].fileId !== fileId) {
        next.push(this.items[index]);
      }
    }
    this.items = next;
    const remaining: MediaItem[] = [];
    for (let index = 0; index < this.serverResults.length; index++) {
      if (this.serverResults[index].fileId !== fileId) {
        remaining.push(this.serverResults[index]);
      }
    }
    this.serverResults = remaining;
  }

  /** 关闭图片预览 */
  private closePreview(): void {
    this.showPreview = false;
    this.previewIndex = -1;
    this.previewItems = [];
    this.previewRequest = null;
    this.onModalChange(this.selecting);
  }

  /** 预览分页变化 */
  private onPreviewIndexChange(index: number): void {
    this.previewIndex = index;
  }

  /** 同步收藏到共享元数据（按调用方捕获的账号写入，避免切号后写到新账号） */
  private async updateMetadataFavorite(acc: CloudAccount, path: string, favorite: boolean): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context === undefined || context === null) {
        return;
      }
      await MetadataRepository.open(context);
      await MetadataRepository.updateFavorite(AccountStore.accountId(acc), path, favorite);
    } catch (error) {
      // 缓存更新失败由下一次同步纠正
    }
  }

  /** 打开视频预览 */
  private async openVideo(item: MediaItem): Promise<void> {
    this.videoTitle = item.name;
    this.currentVideo = item;
    this.videoPath = '';
    this.videoUrl = '';
    this.videoStreaming = false;
    this.openVideoViewer(item, '', '');
  }

  /** 打开统一视频预览 */
  private openVideoViewer(item: MediaItem, localPath: string, url: string): void {
    this.previewItems = this.buildMediaPreviewItems();
    this.previewIndex = this.mediaIndexOf(item);
    this.previewStartIndex = this.previewIndex;
    this.showVideo = true;
    this.openGlobalPreview((): void => {
      this.closeVideo();
    });
    this.onModalChange(true);
  }

  /** 回退：下载到缓存后播放 */
  private async downloadVideoToCache(item: MediaItem): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      this.videoLoading = false;
      return;
    }
    const path: string = `${context.cacheDir}/media_${this.safeName(item.fileId)}.${this.extensionOf(item.name)}`;
    try {
      if (!fileIo.accessSync(path) || fileIo.statSync(path).size <= 0) {
        const body: ArrayBuffer | undefined = await CloudService.downloadBytes(this.account, item.path);
        if (body === undefined) {
          throw new Error('Video download failed');
        }
        const file = fileIo.openSync(path,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        try {
          fileIo.writeSync(file.fd, body);
        } finally {
          fileIo.closeSync(file);
        }
      }
      this.videoPath = path;
    } catch (error) {
      this.videoPath = '';
      this.toast(Strings.text($r('app.string.media_toast_video_failed').id));
    } finally {
      this.videoLoading = false;
    }
  }

  /** 流式播放失败时回退缓存下载 */
  private handleVideoError(): void {
    if (this.currentVideo === null || this.videoPath.length > 0) {
      return;
    }
    this.videoStreaming = false;
    this.videoUrl = '';
    this.videoLoading = true;
    this.downloadVideoToCache(this.currentVideo);
  }

  /** 关闭视频 */
  private closeVideo(): void {
    this.showVideo = false;
    this.videoPath = '';
    this.videoUrl = '';
    this.videoStreaming = false;
    this.videoLoading = false;
    this.videoTitle = '';
    this.currentVideo = null;
    this.previewItems = [];
    this.previewRequest = null;
    this.onModalChange(this.selecting);
  }

  /** 提交到根级全局预览宿主 */
  private openGlobalPreview(onClose: () => void): void {
    const request: PreviewRequest = new PreviewRequest();
    request.account = this.account;
    request.items = this.previewItems;
    request.startIndex = this.previewStartIndex;
    request.onClose = onClose;
    request.onIndexChange = (index: number): void => {
      this.onPreviewIndexChange(index);
    };
    request.onNeedMore = (index: number): void => {
      this.onPreviewNeedMore(index);
    };
    this.previewRequest = request;
    PreviewLauncher.open(request);
  }

  /** 预览滑动到末尾附近：加载更早一页并同步到预览列表 */
  private async onPreviewNeedMore(index: number): Promise<void> {
    const request: PreviewRequest | null = this.previewRequest;
    if (request === null || !(this.showPreview || this.showVideo)) {
      return;
    }
    if (!this.hasMore || this.loadingOlder) {
      return;
    }
    await this.loadOlder();
    if (this.previewRequest !== request) {
      return;
    }
    const list: PreviewItem[] = this.buildMediaPreviewItems();
    this.previewItems = list;
    PreviewLauncher.updateItems(request, list);
  }

  /** 由当前展示媒体构建预览项（图片/视频混排，保序） */
  private buildMediaPreviewItems(): PreviewItem[] {
    const list: PreviewItem[] = [];
    for (let index = 0; index < this.displayItems.length; index++) {
      list.push(makePreviewItemOf(mediaToCloudFile(this.displayItems[index]), '', '', ''));
    }
    return list;
  }

  /** 媒体在展示列表中的索引 */
  private mediaIndexOf(item: MediaItem): number {
    for (let index = 0; index < this.displayItems.length; index++) {
      if (this.displayItems[index].fileId === item.fileId) {
        return index;
      }
    }
    return 0;
  }

  /** 安全文件名 */
  private safeName(value: string): string {
    let result: string = '';
    for (let index = 0; index < value.length && index < 32; index++) {
      const ch: string = value.charAt(index);
      if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) {
        result = result + ch;
      }
    }
    return result.length > 0 ? result : 'video';
  }

  /** 父目录路径 */
  private parentPathOf(path: string): string {
    const slash: number = path.lastIndexOf('/');
    return slash > 0 ? path.substring(0, slash) : '';
  }

  /** 扩展名 */
  private extensionOf(name: string): string {
    const dot: number = name.lastIndexOf('.');
    if (dot < 0 || dot === name.length - 1) {
      return 'mp4';
    }
    let ext: string = '';
    for (let index = dot + 1; index < name.length && ext.length < 8; index++) {
      const ch: string = name.charAt(index).toLowerCase();
      if ((ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) {
        ext = ext + ch;
      } else {
        break;
      }
    }
    return ext.length > 0 ? ext : 'mp4';
  }

  /** 视频播放源：优先流式地址，其次本地缓存 */
  private videoSrc(): string {
    if (this.videoStreaming && this.videoUrl.length > 0) {
      return this.videoUrl;
    }
    if (this.videoPath.length > 0) {
      return fileUri.getUriFromPath(this.videoPath);
    }
    return '';
  }

  @Builder
  /** 紧凑分组标题 */
  CompactMenuGroupHeader(label: string) {
    CompactMenuHeader({ label: label })
  }

  @Builder
  /** 紧凑菜单行内容 */
  CompactMenuItemContent(label: string, icon: Resource, checked: boolean, color: ResourceColor,
    trailing: string = '', imageIcon: boolean = false) {
    BrowseMenuRow({
      label: label,
      icon: icon,
      checked: checked,
      color: color,
      danger: false,
      trailing: trailing,
      imageIcon: imageIcon
    })
  }

  @Builder
  /** 紧凑菜单项 */
  CompactMenuItem(label: string, icon: Resource, checked: boolean,
    color: ResourceColor, action: () => void, trailing: string = '',
    imageIcon: boolean = false) {
    MenuItem(() => {
      this.CompactMenuItemContent(label, icon, checked, color, trailing, imageIcon)
    })
      .onClick(action)
  }

  /** 媒体菜单宽度 */
  private mediaMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.menu_browse').id),
      `${Strings.text($r('app.string.filter_owner').id)}  ${this.mediaOwnerLabel()}`,
      `${Strings.text($r('app.string.filter_folder_scope').id)}  ${this.mediaScopeLabel()}`,
      `${Strings.text($r('app.string.media_filter_date').id)}  ${this.dateFilterLabel()}`,
      `${Strings.text($r('app.string.media_filter_type').id)}  ${this.mediaTypeLabel()}`,
      Strings.text($r('app.string.menu_view').id),
      Strings.text($r('app.string.view_waterfall').id),
      Strings.text($r('app.string.view_grid').id),
      Strings.text($r('app.string.menu_sort').id),
      this.mediaSortMenuLabel(Strings.text($r('app.string.sort_media_name').id), MEDIA_SORT_NAME),
      this.mediaSortMenuLabel(Strings.text($r('app.string.sort_media_size').id), MEDIA_SORT_SIZE),
      this.mediaSortMenuLabel(Strings.text($r('app.string.media_filter_date').id), MEDIA_SORT_SHOT)
    ], 140, compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  /** 媒体主菜单：浏览、视图、排序 */
  MediaMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_browse').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.filter_owner').id), browseIconOf('owner'), false, AppTheme.accent, () => {
          this.openOwnerPicker();
        }, this.mediaOwnerLabel())
        this.CompactMenuItem(Strings.text($r('app.string.filter_folder_scope').id), browseIconOf('folder'), false, AppTheme.accent, () => {
          this.showMainMenu = false;
          this.openFolderPicker();
        }, this.mediaScopeLabel())
        this.CompactMenuItem(Strings.text($r('app.string.media_filter_date').id), browseIconOf('date'), false, AppTheme.accent, () => {
          this.showMainMenu = false;
          this.openDatePicker();
        }, this.dateFilterLabel())
        this.CompactMenuItem(Strings.text($r('app.string.media_filter_type').id), browseIconOf('mediaType'), false, AppTheme.accent, () => {
          this.showMainMenu = false;
          this.openTypePicker();
        }, this.mediaTypeLabel())
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_view').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.view_waterfall').id), $r('app.media.ic_gallery_collage'),
          !this.square, AppTheme.textSecondary, () => {
            this.showMainMenu = false;
            this.setSquare(false);
          }, '', true)
        this.CompactMenuItem(Strings.text($r('app.string.view_grid').id), $r('sys.symbol.square_grid_2x2'),
          this.square, AppTheme.textSecondary, () => {
            this.showMainMenu = false;
            this.setSquare(true);
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_sort').id)) } }) {
        this.CompactMenuItem(this.mediaSortMenuLabel(Strings.text($r('app.string.sort_media_name').id), MEDIA_SORT_NAME),
          $r('sys.symbol.textformat'), this.mediaSort === MEDIA_SORT_NAME,
          AppTheme.textSecondary, () => {
            this.showMainMenu = false;
            this.setMediaSort(MEDIA_SORT_NAME);
          })
        this.CompactMenuItem(this.mediaSortMenuLabel(Strings.text($r('app.string.sort_media_size').id), MEDIA_SORT_SIZE),
          $r('sys.symbol.ruler'),
          this.mediaSort === MEDIA_SORT_SIZE, AppTheme.textSecondary, () => {
            this.showMainMenu = false;
            this.setMediaSort(MEDIA_SORT_SIZE);
          })
        this.CompactMenuItem(this.mediaSortMenuLabel(Strings.text($r('app.string.media_filter_date').id), MEDIA_SORT_SHOT),
          $r('sys.symbol.calendar'), this.mediaSort === MEDIA_SORT_SHOT,
          AppTheme.textSecondary, () => {
            this.showMainMenu = false;
            this.setMediaSort(MEDIA_SORT_SHOT);
          })
      }
    }
    .width(this.mediaMenuWidth())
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
  /** 顶部操作：搜索 + 四点菜单 */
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

    SelectModeButton({
      onSelect: (): void => this.enterSelectingMode()
    })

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
        this.showMainMenu = true;
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.showMainMenu = true;
    })
    .bindMenu(this.showMainMenu, this.MediaMenu, {
      placement: Placement.BottomRight,
      enableArrow: false,
      onDisappear: () => {
        this.showMainMenu = false;
      }
    })
  }

  @Builder
  /** 顶部标题与筛选 */
  HeaderBar() {
    if (this.selecting) {
      SelectionHeader({
        topInset: this.topInset,
        title: Strings.text($r('app.string.media_label').id),
        subtitle: this.subtitleText(),
        items: this.selectionMenuItems(),
        allSelected: this.allSelected(),
        selectAllEnabled: this.displayItems.length > 0 && this.workingText.length === 0,
        onExit: (): void => this.exitSelecting(),
        onSelectAll: (): void => this.toggleSelectAll(),
        onAction: (key: string): void => this.onSelectionAction(key)
      })
    } else {
      Stack({ alignContent: Alignment.TopEnd }) {
        TabHeader({
          title: Strings.text($r('app.string.media_label').id),
          subtitle: this.subtitleText(),
          topInset: this.topInset,
          trailingWidth: tabHeaderActionsWidth(3)
        })
        Row({ space: 8 }) {
          this.HeaderActions()
        }
        .padding({ right: 16, top: this.topInset + 8 })
      }
      .width('100%')
    }
  }

  /** 顶部统计 */
  private summaryText(): string {
    let images: number = 0;
    let videos: number = 0;
    const list: MediaItem[] = this.displayItems;
    for (let index = 0; index < list.length; index++) {
      if (list[index].isVideo) {
        videos = videos + 1;
      } else {
        images = images + 1;
      }
    }
    const hasImages: boolean = this.mediaTypeModes.indexOf('images') >= 0;
    const hasVideos: boolean = this.mediaTypeModes.indexOf('videos') >= 0;
    if (hasImages && !hasVideos) {
      return Strings.text($r('app.string.media_loaded_images').id, [images]);
    }
    if (hasVideos && !hasImages) {
      return Strings.text($r('app.string.media_loaded_videos').id, [videos]);
    }
    return Strings.text($r('app.string.media_loaded_both').id, [images, videos]);
  }

  /** 空状态标题 */
  private emptyTitle(): ResourceStr {
    if (this.hasDateFilter()) {
      return $r('app.string.empty_media_date');
    }
    if (this.mediaTypeModes.indexOf('images') >= 0 && this.mediaTypeModes.indexOf('videos') < 0) {
      return $r('app.string.empty_media_images');
    }
    if (this.mediaTypeModes.indexOf('videos') >= 0 && this.mediaTypeModes.indexOf('images') < 0) {
      return $r('app.string.empty_media_videos');
    }
    if (this.hasOwnerFilter() || this.hasScopeFilter()) {
      return $r('app.string.empty_filter_title');
    }
    return $r('app.string.empty_media');
  }

  /** 是否启用了所属用户筛选 */
  private hasOwnerFilter(): boolean {
    return this.mediaOwnerOnly || this.mediaOwnerIds.length > 0;
  }

  /** 是否启用了目录范围筛选 */
  private hasScopeFilter(): boolean {
    return MediaScope.normalize(this.mediaPaths).length > 0;
  }

  /** 是否启用了任一浏览筛选 */
  private hasAnyBrowseFilter(): boolean {
    return this.hasOwnerFilter() || this.hasScopeFilter() ||
      this.hasDateFilter() || this.hasTypeFilter();
  }

  /** 是否启用了图片/视频类型筛选（仅选一项时为真） */
  private hasTypeFilter(): boolean {
    const images: boolean = this.mediaTypeModes.indexOf('images') >= 0;
    const videos: boolean = this.mediaTypeModes.indexOf('videos') >= 0;
    return images !== videos;
  }

  /** 空状态动作文案 */
  private emptyActionText(): ResourceStr {
    if (this.hasAnyBrowseFilter()) {
      return $r('app.string.action_clear_filter');
    }
    return '';
  }

  /** 空状态动作：一次清空全部浏览筛选 */
  private onEmptyAction(): void {
    if (this.hasAnyBrowseFilter()) {
      this.clearAllBrowseFilters();
    }
  }

  /** 清空所属用户/目录范围/日期/类型并只重载一次 */
  private async clearAllBrowseFilters(): Promise<void> {
    if (this.ownerReloadTimer !== -1) {
      clearTimeout(this.ownerReloadTimer);
      this.ownerReloadTimer = -1;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.mediaOwnerOnly = false;
    this.mediaOwnerIds = [];
    this.mediaOwnerNames = [];
    this.ownerServerUnsupported = false;
    this.dateServerUnsupported = false;
    this.mediaPaths = [];
    this.mediaPath = '';
    this.mediaTypeModes = [];
    this.dateStartMs = 0;
    this.dateEndMs = 0;
    this.mediaDatePreset = 'any';
    this.selectedIds = [];
    this.selecting = false;
    if (context !== undefined && context !== null) {
      try {
        await AccountStore.saveMediaOwnerOnly(context, this.account, false);
      } catch (error) {
        // 偏好写入失败不影响本次清空
      }
      try {
        await AccountStore.saveMediaPaths(context, this.account, []);
      } catch (error) {
        // 偏好写入失败不影响本次清空
      }
    }
    this.reloadMediaAfterFilterChange();
  }

  /** 空状态说明 */
  private emptySubtitle(): ResourceStr {
    if (this.hasDateFilter()) {
      return `${this.dateFilterLongLabel()} · ${this.mediaScopeLabel()}`;
    }
    if (this.hasTypeFilter()) {
      return `${this.mediaTypeLabel()} · ${this.mediaScopeLabel()}`;
    }
    if (this.hasOwnerFilter() || this.hasScopeFilter()) {
      return `${this.mediaOwnerLabel()} · ${this.mediaScopeLabel()}`;
    }
    return $r('app.string.empty_media_hint');
  }

  /** 修改媒体目录范围：只改路径，保留所有者与拍摄日期筛选 */
  private async applyMediaScope(paths: string[]): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const normalized: string[] = MediaScope.normalize(paths);
    this.generation = this.generation + 1;
    this.lastVerifyKey = '';
    this.pendingAnchor = null;
    this.olderToken = '';
    this.olderOffset = 0;
    this.olderServerPaginated = false;
    this.olderQueryUpper = 0;
    await AccountStore.saveMediaPaths(context, this.account, normalized);
    this.mediaPaths = normalized;
    this.mediaPath = normalized.length === 1 ? normalized[0] : '';
    this.items = [];
    this.displayItems = [];
    this.monthStartIndexes = [];
    this.cellSource.setCells([]);
    this.visibleDateText = '';
    this.currentMonthIndex = 0;
    this.hasMore = true;
    this.sheetVisible = false;
    this.onModalChange(false);
    this.prepareSearchForReload();
    if (this.hasDateFilter()) {
      await this.applyDateFilter(this.dateStartMs, this.dateEndMs);
      return;
    }
    await this.reloadMediaAfterFilterChange();
  }

  /** 批量移动到目标目录 */
  private async moveSelected(targetPath: string): Promise<void> {
    this.sheetVisible = false;
    const ids: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      ids.push(this.selectedIds[index]);
    }
    if (ids.length === 0) {
      this.onModalChange(false);
      return;
    }
    this.workingText = Strings.text($r('app.string.media_working_moving').id, [0, ids.length]);
    let done: number = 0;
    let failed: number = 0;
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    for (let index = 0; index < ids.length; index++) {
      if (epoch !== this.switchEpoch) {
        break;
      }
      const item: MediaItem | null = this.findItem(ids[index]);
      if (item === null) {
        continue;
      }
      try {
        if (this.parentPathOf(item.path) === targetPath) {
          continue;
        }
        const destination: string = await CloudService.uniqueTargetPath(acc, targetPath,
          item.name, false);
        await CloudService.moveItem(acc, item.path, destination, false);
        try {
          await MetadataRepository.movePathTree(AccountStore.accountId(acc), item.path, destination);
        } catch (cacheError) {
          // 由下一次同步纠正
        }
        this.removeItem(item.fileId);
        done = done + 1;
      } catch (error) {
        failed = failed + 1;
      }
      this.workingText = Strings.text($r('app.string.media_working_moving').id, [index + 1, ids.length]);
    }
    if (epoch !== this.switchEpoch) {
      return;
    }
    this.workingText = '';
    this.exitSelecting();
    await this.persist();
    this.applyFilter();
    if (failed > 0) {
      this.toast(Strings.text($r('app.string.media_moved_partial').id, [done, failed]));
    } else {
      this.toast(Strings.plural($r('app.plural.media_moved_done').id, done, [done]));
    }
  }

  /** 批量复制到目标目录 */
  private async copySelected(targetPath: string): Promise<void> {
    this.sheetVisible = false;
    const ids: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      ids.push(this.selectedIds[index]);
    }
    if (ids.length === 0) {
      this.onModalChange(false);
      return;
    }
    this.workingText = Strings.text($r('app.string.media_working_copying').id, [0, ids.length]);
    let done: number = 0;
    let failed: number = 0;
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    for (let index = 0; index < ids.length; index++) {
      if (epoch !== this.switchEpoch) {
        break;
      }
      const item: MediaItem | null = this.findItem(ids[index]);
      if (item === null) {
        continue;
      }
      try {
        const destination: string = await CloudService.uniqueTargetPath(acc, targetPath,
          item.name, false);
        await CloudService.copyItem(acc, item.path, destination);
        done = done + 1;
      } catch (error) {
        failed = failed + 1;
      }
      this.workingText = Strings.text($r('app.string.media_working_copying').id, [index + 1, ids.length]);
    }
    if (epoch !== this.switchEpoch) {
      return;
    }
    this.workingText = '';
    this.exitSelecting();
    if (failed > 0) {
      this.toast(Strings.text($r('app.string.media_copied_partial').id, [done, failed]));
    } else {
      this.toast(Strings.plural($r('app.plural.media_copied_done').id, done, [done]));
    }
  }

  /** 拼接相对路径 */
  private joinPath(parent: string, name: string): string {
    let base: string = parent;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.length === 0) {
      return name;
    }
    return `${base}/${name}`;
  }

  /** 打开相册选择面板 */
  private openAlbumPicker(): void {
    if (this.selectedIds.length === 0) {
      return;
    }
    this.sheetKind = 'album';
    this.sheetVisible = true;
    this.onModalChange(true);
  }

  /** 批量加入相册 */
  private async addToAlbum(albumName: string, shared: boolean): Promise<void> {
    this.sheetVisible = false;
    const ids: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      ids.push(this.selectedIds[index]);
    }
    if (ids.length === 0) {
      this.toast(Strings.text($r('app.string.media_album_created').id));
      this.onModalChange(false);
      this.exitSelecting();
      return;
    }
    let added: number = 0;
    let existed: number = 0;
    let failed: number = 0;
    this.workingText = Strings.text($r('app.string.media_working_adding').id, [0, ids.length]);
    for (let index = 0; index < ids.length; index++) {
      const item: MediaItem | null = this.findItem(ids[index]);
      if (item === null) {
        failed = failed + 1;
      } else {
        try {
          const outcome: AlbumAddOutcome = await AlbumsService.addPhoto(this.account, albumName,
            item.path, item.name, '', '', '', true, shared);
          if (outcome.added) {
            added = added + 1;
          } else {
            existed = existed + 1;
          }
        } catch (error) {
          failed = failed + 1;
        }
      }
      this.workingText = Strings.text($r('app.string.media_working_adding').id, [index + 1, ids.length]);
    }
    this.workingText = '';
    this.exitSelecting();
    const parts: string[] = [];
    if (added > 0) {
      parts.push(Strings.text($r('app.string.media_added_new').id, [added]));
    }
    if (existed > 0) {
      parts.push(Strings.text($r('app.string.media_added_exists').id, [existed]));
    }
    if (failed > 0) {
      parts.push(Strings.text($r('app.string.backup_failed_count').id, [failed]));
    }
    this.toast(parts.length > 0
      ? Strings.text($r('app.string.media_added_to_album').id, [albumName, Formatters.list(parts)])
      : Strings.text($r('app.string.media_added_to_album_simple').id, [albumName]));
  }

  /** 选中媒体转换为 CloudFile 列表 */
  private selectedCloudFiles(): CloudFile[] {
    const result: CloudFile[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      const item: MediaItem | null = this.findItem(this.selectedIds[index]);
      if (item !== null) {
        result.push(mediaToCloudFile(item));
      }
    }
    return result;
  }

  /** 列模板 */
  private columnsTemplate(): string {
    let template: string = '1fr';
    for (let index = 1; index < this.columnsCount(); index++) {
      template = `${template} 1fr`;
    }
    return template;
  }

  /** 缩略图尺寸档位 */
  private previewSize(): number {
    const width: number = this.mediaContentWidth() / (this.columnsCount() > 0 ? this.columnsCount() : 1);
    if (width <= 96) {
      return 256;
    }
    if (width <= 192) {
      return 512;
    }
    return 512;
  }

  /** 是否被选中 */
  private isSelected(item: MediaItem): boolean {
    return this.selectedIds.indexOf(item.fileId) >= 0;
  }

  @Builder
  /** 单个媒体格子 */
  MediaCell(cell: MediaLayoutCell) {
    Stack({ alignContent: Alignment.Center }) {
      CloudThumb({
        account: this.account,
        file: mediaToCloudFile(cell.item),
        previewSize: this.previewSize(),
        thumbRadius: 10,
        fit: this.square ? ImageFit.Cover : ImageFit.Contain
      })
      if (cell.item.isVideo) {
        VideoPlayBadge()
      }
      if (cell.item.isLivePhoto) {
        Text($r('app.string.media_live_badge'))
          .fontSize(AppType.microXs)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .padding({ left: 6, right: 6, top: 3, bottom: 3 })
          .borderRadius(8)
          .backgroundColor('rgba(0, 0, 0, 0.46)')
          .position({ x: 8, y: 8 })
      }
      if (this.selecting && this.isSelected(cell.item)) {
        SelectionOverlay({ radius: 10 })
      }
      if (this.selecting) {
        SelectionCheck({
          selected: this.isSelected(cell.item)
        })
          .position({ right: 8, top: 8 })
      } else {
        Stack({ alignContent: Alignment.Center }) {
          MoreGlyphBadge({ scrim: true })
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .position({ right: 4, top: 4 })
        .border({ width: 2, color: Color.Transparent })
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
            this.mediaMenuItem = cell.item;
            this.mediaMenuVisible = true;
            return true;
          }
          return false;
        })
        .onClick(() => {
          this.mediaMenuItem = cell.item;
          this.mediaMenuVisible = true;
        })
        .bindMenu(this.isMediaMenuOpen(cell.item), this.MediaItemMenuBuilder, {
          placement: Placement.BottomRight,
          enableArrow: false,
          onDisappear: () => {
            this.mediaMenuVisible = false;
          }
        })
      }
    }
    .width('100%')
    .height(cell.cellHeight)
    .borderRadius(10)
    .clip(true)
    .backgroundColor(AppTheme.inputBackground)
    .id('media-item-' + cell.item.fileId)
    .border({ width: 2, color: this.focusedCellId === cell.item.fileId ? AppTheme.accent : Color.Transparent })
    .focusable(true)
    .onFocus(() => {
      this.focusedCellId = cell.item.fileId;
    })
    .onBlur(() => {
      if (this.focusedCellId === cell.item.fileId) {
        this.focusedCellId = '';
      }
    })
    .onClick((event: ClickEvent) => {
      const ctrl: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Ctrl']) : false;
      const shift: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Shift']) : false;
      if ((ctrl || shift) && this.onMediaModifierTap(cell.item, ctrl, shift)) {
        return;
      }
      if (this.selecting) {
        this.openItem(cell.item);
        return;
      }
      if (event.source === SourceType.Mouse && !this.mediaClick.isDouble(cell.item.fileId)) {
        return;
      }
      this.openItem(cell.item);
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onMouse((event: MouseEvent) => this.handleMediaMouse(event, cell.item))
    .bindContextMenu(this.MediaItemMenuBuilder, ResponseType.RightClick, {
      placement: Placement.BottomRight,
      enableArrow: false
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.openItem(cell.item);
        return true;
      }
      return false;
    })
    .gesture(LongPressGesture({ repeat: false, duration: 350 }).onAction(() => this.enterSelect(cell.item)))
  }

  @Builder
  /** 列表底部统计 */
  FooterBar() {
    Column({ space: 6 }) {
      if (this.loadingOlder) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(AppTheme.accent)
          Text($r('app.string.loading_earlier_media'))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
        }
      } else {
        Text(this.summaryText())
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textSecondary)
      }
    }
    .width('100%')
    .height(72)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  /** 单个媒体二点菜单 */
  MediaItemMenuBuilder() {
    SelectionMenu({
      items: this.currentMediaMenuItems(),
      onAction: (key: string): void => {
        this.onMediaItemAction(key);
      }
    })
  }

  private currentMediaMenuItems(): SelectionMenuItemSpec[] {
    const item: MediaItem | null = this.mediaMenuItem;
    return item !== null ? this.mediaItemMenuItems(item) : [];
  }

  /** 选择态菜单项：统一顺序 收藏 → 下载 → 删除 */
  private selectionMenuItems(): SelectionMenuItemSpec[] {
    const count: number = this.selectedIds.length;
    const enabled: boolean = count > 0 && this.workingText.length === 0;
    const selected: MediaItem[] = this.selectedMedia();
    const list: ActionAvailability[] = [];
    let allFavorite: boolean = selected.length > 0;
    for (let index = 0; index < selected.length; index++) {
      const item: MediaItem = selected[index];
      if (!item.favorite) {
        allFavorite = false;
      }
      list.push(availabilityOfMedia(item, this.account, this.sharingEnabled, this.reshareEnabled));
    }
    const availability: ActionAvailability = allAvailability(list);
    return [
      {
        key: 'favorite',
        label: allFavorite ? Strings.text($r('app.string.action_unfavorite').id) : Strings.text($r('app.string.action_add_favorite').id),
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
        key: 'delete',
        label: Strings.text($r('app.string.common_delete').id),
        icon: $r('sys.symbol.trash'),
        danger: true,
        enabled: enabled && availability.delete
      }
    ];
  }

  /** 处理选择态菜单 */
  private onSelectionAction(key: string): void {
    if (this.workingText.length > 0) {
      return;
    }
    if (key === 'download') {
      this.downloadSelection();
    } else if (key === 'move') {
      this.openMovePicker();
    } else if (key === 'copy') {
      this.openCopyPicker();
    } else if (key === 'favorite') {
      this.setSelectionFavorite();
    } else if (key === 'delete') {
      this.confirmDeleteSelected();
    }
  }

  private favoriteOf(id: string): boolean {
    for (let index = 0; index < this.displayItems.length; index++) {
      if (this.displayItems[index].fileId === id) {
        return this.displayItems[index].favorite;
      }
    }
    return false;
  }

  private selectedMedia(): MediaItem[] {
    const items: MediaItem[] = [];
    for (let index = 0; index < this.displayItems.length; index++) {
      const item: MediaItem = this.displayItems[index];
      if (this.selectedIds.indexOf(item.fileId) >= 0) {
        items.push(item);
      }
    }
    return items;
  }

  /** 批量下载选中媒体 */
  private async downloadSelection(): Promise<void> {
    const items: MediaItem[] = this.selectedMedia();
    if (items.length === 0 || this.downloadControl !== null) {
      return;
    }
    const downloads: DownloadItem[] = [];
    for (let index = 0; index < items.length; index++) {
      downloads.push(DownloadService.fileItem(mediaToCloudFile(items[index])));
    }
    this.runDownload(downloads);
  }

  /** 执行下载任务 */
  private async runDownload(downloads: DownloadItem[]): Promise<void> {
    if (downloads.length === 0 || this.downloadControl !== null) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const control: DownloadControl = new DownloadControl();
    this.downloadControl = control;
    this.workingText = Strings.text($r('app.string.label_choose_save').id);
    this.downloadPercent = 0;
    this.downloadCanCancel = false;
    const callbacks: DownloadCallbacks = new DownloadCallbacks();
    callbacks.onStage = (text: string): void => {
      if (this.downloadControl === control) {
        this.workingText = text;
        this.downloadCanCancel = true;
      }
    };
    callbacks.onProgress = (percent: number): void => {
      if (this.downloadControl === control) {
        this.downloadPercent = percent;
        this.downloadCanCancel = true;
      }
    };
    try {
      const result: DownloadResult = await DownloadService.download(context, this.account,
        downloads, control, callbacks);
      if (this.downloadControl !== control) {
        return;
      }
      if (result.status === DownloadStatus.Saved) {
        this.toast(Strings.plural($r('app.plural.media_downloaded').id, result.savedCount, [result.savedCount]));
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
        this.workingText = '';
        this.downloadPercent = -1;
        this.downloadCanCancel = false;
      }
    }
  }

  /** 取消当前下载 */
  private cancelDownload(): void {
    if (this.downloadControl === null) {
      return;
    }
    this.downloadCanCancel = false;
    this.workingText = Strings.text($r('app.string.label_cancelling').id);
    this.downloadControl.cancel();
  }

  /** 批量设置收藏状态 */
  private async setSelectionFavorite(): Promise<void> {
    const items: MediaItem[] = this.selectedMedia();
    if (items.length === 0) {
      return;
    }
    let allFavorite: boolean = true;
    for (let index = 0; index < items.length; index++) {
      if (!items[index].favorite) {
        allFavorite = false;
        break;
      }
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    const next: boolean = !allFavorite;
    this.workingText = Strings.plural($r('app.plural.media_updating_items').id, items.length, [items.length]);
    try {
      const paths: string[] = [];
      for (let index = 0; index < items.length; index++) {
        paths.push(items[index].path);
      }
      const result: FavoriteBatchResult = await FavoriteService.setFavorites(acc, paths, next);
      for (let index = 0; index < items.length; index++) {
        if (result.succeeded.indexOf(items[index].path) >= 0) {
          items[index].favorite = next;
          this.updateMetadataFavorite(acc, items[index].path, next);
        }
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      await this.persist();
      if (result.failed > 0) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.favorite_batch_partial').id,
        [result.done, result.failed]);
      } else {
        this.toast(next ? Strings.text($r('app.string.toast_favorite_added').id) : Strings.text($r('app.string.toast_favorite_removed').id));
      }
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_generic').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.workingText = '';
      }
    }
  }


  @Builder
  /** 文件夹/相册/共享原生半模态内容 */
  MediaSheet() {
    if (this.sheetKind === 'folder' || this.sheetKind === 'date' ||
      this.sheetKind === 'type' || this.sheetKind === 'owner') {
      MediaBrowseSheet({
        kind: this.sheetKind,
        account: this.account,
        folderPaths: this.mediaPaths,
        dateStartMs: this.dateStartMs,
        dateEndMs: this.dateEndMs,
        datePreset: this.mediaDatePreset,
        ownerIds: this.mediaOwnerIds,
        ownerNames: this.mediaOwnerNames,
        mediaTypeModes: $mediaTypeModes,
        onOwnerToggle: (item: ShareeItem): void => {
          this.toggleMediaOwner(item);
        },
        onOwnerClose: (): void => {
          this.sheetVisible = false;
          this.onModalChange(false);
        },
        onOwnerClear: (): void => {
          this.clearMediaOwnerFilter();
        },
        onFolderSelect: (paths: string[], scope: string): void => {
          this.applyMediaScope(paths);
        },
        onFolderCancel: (): void => {
          this.closeFolderPicker();
        },
        onDateApply: (startMs: number, endMs: number): void => {
          this.applyDateFilter(startMs, endMs);
        },
        onDateCancel: (): void => {
          this.sheetVisible = false;
          this.onModalChange(false);
        },
        onDatePreset: (preset: string): void => {
          this.mediaDatePreset = preset;
        },
        onTypeToggle: (): void => {
          this.onMediaTypeToggled();
        },
        onTypeCancel: (): void => {
          this.closeTypeSheet();
        }
      })
    } else if (this.sheetKind === 'album') {
      AlbumPickerSheet({
        account: this.account,
        selectedCount: this.selectedIds.length,
        embedded: true,
        onPick: (albumName: string, shared: boolean) => {
          this.addToAlbum(albumName, shared);
        },
        onCancel: () => {
          this.closeFolderPicker();
        }
      })
    } else if (this.sheetKind === 'share') {
      ShareSheet({
        account: this.account,
        files: this.itemShareFiles.length > 0 ? this.itemShareFiles : this.selectedCloudFiles(),
        embedded: true,
        onClose: () => {
          this.closeFolderPicker();
        },
        onChanged: () => {}
      })
    }
  }

  @Builder
  /** 单文件动态底部面板 */
  MediaActivitySheet() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.clock'))
              .fontSize(AppType.titleMd)
              .fontColor([AppTheme.accent])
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
            if (this.itemActivityTarget !== null) {
              Text($r('app.string.label_source_item', this.itemActivityTarget.name))
                .fontSize(AppType.caption)
                .fontColor(AppTheme.textTertiary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Text(this.itemActivityLoading ? $r('app.string.value_loading')
            : (this.itemActivityError.length > 0 ? $r('app.string.error_load')
        : Strings.plural($r('app.plural.activity_item_count').id,
          this.itemActivityEntries.length, [this.itemActivityEntries.length])))
            .fontSize(AppType.caption)
            .fontColor(this.itemActivityError.length > 0 ? AppTheme.danger : AppTheme.textSecondary)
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
              this.closeItemActivity();
            }
          })
        }
        .width('100%')

        if (this.itemActivityLoading) {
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
        } else if (this.itemActivityError.length > 0) {
          Column({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.clock'))
              .fontSize(30)
              .fontColor([AppTheme.danger])
            Text(this.itemActivityError)
              .fontSize(AppType.captionLg)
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
                const target: MediaItem | null = this.itemActivityTarget;
                if (target !== null) {
                  this.loadItemActivity(target);
                }
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.itemActivityEntries.length === 0) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.clock'))
              .fontSize(34)
              .fontColor([AppTheme.textTertiary])
            Text($r('app.string.activity_empty'))
              .fontSize(AppType.bodySm)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textSecondary)
            Text($r('app.string.media_activity_none'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: 8 }) {
            ForEach(this.itemActivityEntries, (entry: ActivityEntry) => {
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

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (this.searchActive) {
          SearchTitleBar({
            query: $query,
            inputId: 'media_search_input',
            placeholder: Strings.text($r('app.string.search_media_placeholder').id),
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

        if (this.searchActive && !this.searchSubmitted) {
          Blank()
            .width('100%')
            .layoutWeight(1)
        } else if (this.loading && this.items.length === 0) {
          Column() {
            LoadingState({ message: $r('app.string.loading_media') })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0 && this.items.length === 0) {
          Column() {
            ErrorState({
              message: this.errorText,
              onRetry: () => {
                this.load(true);
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.dateFilterLoading && this.displayItems.length === 0) {
          Column() {
            LoadingState({ message: $r('app.string.loading_date_range') })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.displayItems.length === 0) {
          Column() {
            EmptyState({
              title: this.searching ? $r('app.string.empty_search_media_title') : this.emptyTitle(),
              subtitle: this.searching ? $r('app.string.empty_search_media_hint') : this.emptySubtitle(),
              icon: $r('app.media.ic_photo'),
              useSymbol: this.searching,
              actionText: this.searching && !this.hasAnyBrowseFilter() ? '' : this.emptyActionText(),
              onAction: () => {
                this.onEmptyAction();
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Refresh({ refreshing: this.refreshing }) {
            WaterFlow({
              scroller: this.listScroller,
              footer: this.FooterBar,
              layoutMode: WaterFlowLayoutMode.SLIDING_WINDOW
            }) {
              LazyForEach(this.cellSource, (cell: MediaLayoutCell) => {
                FlowItem() {
                  this.MediaCell(cell)
                }
                .width('100%')
                .height(cell.cellHeight)
              }, (cell: MediaLayoutCell): string =>
                `${cell.item.fileId}-${this.square ? 's' : 'r'}-${Math.round(cell.cellHeight)}`)
            }
            .columnsTemplate(this.columnsTemplate())
            .columnsGap(6)
            .rowsGap(6)
            .width('100%')
            .height('100%')
            .padding({ left: 16, right: 16, top: 6 })
            .contentEndOffset(this.bottomInset + 8)
            .scrollBar(scrollBarState(this.windowWidth))
            .edgeEffect(EdgeEffect.Spring)
            .cachedCount(4)
            .onScrollIndex((first: number, last: number) => {
              PreviewService.setScrolling(true);
              this.visibleFirst = first;
              this.visibleLast = last;
              this.updateVisibleDateRange(first, last);
            })
            .onScrollStop(() => {
              PreviewService.setScrolling(false);
              this.scheduleVisibleVerify(this.visibleFirst, this.visibleLast);
              this.prefetchAround(this.visibleFirst, this.visibleLast);
            })
            .parallelGesture(PinchGesture({ fingers: 2 }).onActionEnd((event: GestureEvent) => {
              if (event.scale > 1.15) {
                this.changeColumns(this.columnsCount() - 1);
              } else if (event.scale < 0.85) {
                this.changeColumns(this.columnsCount() + 1);
              }
            }))
            .onReachEnd(() => {
              this.loadOlder();
            })
          }
          .layoutWeight(1)
          .width('100%')
          .onRefreshing(() => {
            this.refreshLatest();
          })
        }
      }
      .width('100%')
      .height('100%')
      .bindSheet($$this.sheetVisible, this.MediaSheet, {
      preferType: SheetType.BOTTOM,
      detents: this.sheetKind === 'owner'
        ? [SheetSize.MEDIUM, SheetSize.LARGE] : [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.pageBackground,
        onDisappear: () => this.onSheetDisappear()
      })

      if (this.moveTargetVisible) {
        FolderPickerSheet({
          account: this.account,
          title: this.folderPickerTitle,
          initialPath: '',
          needsFileCreate: true,
          onSelect: (path: string): void => {
            const mode: string = this.folderPickerMode;
            this.moveTargetVisible = false;
            this.onModalChange(this.selecting);
            if (mode === 'move') {
              this.moveSelected(path);
            } else if (mode === 'copy') {
              this.copySelected(path);
            }
          },
          onCancel: (): void => {
            this.closeMoveTarget();
          }
        })
      }

      if (this.workingText.length > 0) {
        Stack({ alignContent: Alignment.Center }) {
          Column({ space: 10 }) {
            if (this.downloadPercent >= 0) {
              Progress({ value: this.downloadPercent, total: 100, type: ProgressType.Linear })
                .width(120)
                .height(4)
                .color(Color.White)
            } else {
              LoadingProgress()
                .width(34)
                .height(34)
                .color(Color.White)
            }
            Text(this.workingText)
              .fontSize(AppType.captionLg)
              .fontColor(Color.White)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width(140)
              .textAlign(TextAlign.Center)
            if (this.downloadCanCancel) {
              Button($r('app.string.common_cancel'))
                .height(28)
                .fontSize(AppType.caption)
                .fontColor(Color.White)
                .backgroundColor('rgba(255, 255, 255, 0.18)')
                .borderRadius(14)
                .padding({ left: 14, right: 14 })
                .onClick(() => this.cancelDownload())
            }
          }
          .width(160)
          .height(140)
          .justifyContent(FlexAlign.Center)
          .borderRadius(20)
          .backgroundColor('rgba(8, 20, 36, 0.82)')
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(this.downloadCanCancel ? HitTestMode.Default : HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBackground)
    .id('media-root')
    .focusable(true)
    .onKeyEvent((event: KeyEvent) => this.handleMediaKey(event))
    .bindSheet($$this.showItemActivity, this.MediaActivitySheet, {
      preferType: SheetType.BOTTOM,
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.pageBackground,
      onDisappear: () => {
        this.showItemActivity = false;
        this.onModalChange(this.selecting);
        this.restoreRootFocus();
      }
    })
  }
}

