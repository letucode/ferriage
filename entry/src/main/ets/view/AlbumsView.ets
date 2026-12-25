import { UiFeedback } from '../common/UiFeedback';
import { ErrorMapper } from '../common/ErrorMapper';
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
/**
 * Nextcloud Photos 相册视图。
 * 使用服务端 DAV 相册，而非本地文件夹分组；支持新建、重命名、删除、添加/移除照片。
 */

import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppTheme, AppType } from '../common/Theme';
import { BackCoordinator } from '../common/BackCoordinator';
import { setHandCursor, scrollBarState } from '../common/UiLayout';
import { DoubleClickTracker, isActivateKey, isCtrlPressed } from '../common/Interaction';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { CloudAccount, CloudFile, ShareeItem, createEmptyAccount, createEmptyCloudFile } from '../model/Models';
import { MediaItem, effectiveMediaDate } from '../model/MediaItem';
import { MediaFilter } from '../model/MediaFilter';
import { PhotoAlbum, createEmptyPhotoAlbum } from '../model/PhotoAlbum';
import { AccountStore } from '../service/AccountStore';
import { OwnerFilter } from '../common/OwnerFilter';
import { AccountHealthService } from '../service/AccountHealthService';
import { AlbumAddOutcome, AlbumListLoadResult, AlbumsService } from '../service/AlbumsService';
import { AlbumsStore } from '../service/AlbumsStore';
import { FileSearchService } from '../service/FileSearchService';
import { DownloadControl } from '../service/DownloadControl';
import {
  DownloadCallbacks,
  DownloadItem,
  DownloadResult,
  DownloadService,
  DownloadStatus
} from '../service/DownloadService';
import { PreviewService } from '../service/PreviewService';
import { CloudThumb } from './components/CloudThumb';
import { AlbumPhotoPicker } from './components/AlbumPhotoPicker';
import { AlbumPhotoSource } from './components/AlbumPhotoSource';
import { AlbumPickerSheet } from './components/AlbumPickerSheet';
import { AlbumCollaboratorsSheet } from './components/AlbumCollaboratorsSheet';
import { MediaBrowseSheet } from './components/MediaBrowseFilters';
import { ShareSheet } from './components/share/ShareSheet';
import { EmptyState, ErrorState, LoadingState, TextPromptDialog } from './components/CommonViews';
import { ItemActionKey, buildItemAction, orderItemActions } from './components/ItemActionCatalog';
import { compactMenuWidthOf, compactMenuMaxWidth } from './components/CompactMenuMetrics';
import { CompactMenuHeader, BrowseMenuRow, browseIconOf } from './components/CompactMenu';
import { VideoPlayBadge } from './components/VideoPlayBadge';
import { MoreGlyphBadge } from './components/MoreGlyphBadge';
import { ActionAvailability, allAvailability, availabilityOfAlbum, availabilityOfPhoto } from '../common/ActionAvailability';
import { canCreateFile } from '../common/FilePermissions';
import { albumSharedWithMe, canFavoriteAlbumPhoto } from '../common/AlbumRoles';
import { albumKeyOf, albumSortDateOf } from '../common/AlbumIdentity';
import { PermissionDiagnostics } from '../service/PermissionDiagnostics';
import { SearchTitleBar } from './components/SearchTitleBar';
import { TabHeader, tabHeaderActionsWidth } from './components/TabHeader';
import {
  SelectModeButton,
  SelectionCheck,
  SelectionHeader,
  SelectionMenu,
  SelectionMenuItemSpec,
  SelectionOverlay
} from './components/SelectionViews';
import { PreviewLauncher, PreviewRequest } from './components/preview/PreviewLauncher';
import { AppIconButton } from './components/AppIconButton';
import {
  PreviewItem,
  makePreviewItemOf
} from './components/preview/PreviewTypes';

/** 相册排序字段 */
const ALBUM_SORT_NAME: string = 'name';
const ALBUM_SORT_DATE: string = 'date';

/** 相册内照片排序字段 */
const PHOTO_SORT_DATE: string = 'date';
const PHOTO_SORT_NAME: string = 'name';

/** 相册内照片视图 */
const PHOTO_LAYOUT_WATERFALL: string = 'waterfall';
const PHOTO_LAYOUT_GRID: string = 'grid';

/** 右下角悬浮新建/添加按钮尺寸与留白 */
const ALBUM_FAB_SIZE: number = 48;
const ALBUM_FAB_MARGIN: number = 16;
/** 列表底部为悬浮按钮预留的额外留白 */
const ALBUM_FAB_CLEARANCE: number = ALBUM_FAB_SIZE + ALBUM_FAB_MARGIN + 8;

/** 相册视图 */
@Component
export struct AlbumsView {
  @Prop @Watch('onAccountSwitched') account: CloudAccount = createEmptyAccount();
  @Prop wide: boolean = false;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onModalChange: (open: boolean) => void = () => {};
  @State albums: PhotoAlbum[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State errorText: string = '';
  @State currentAlbum: PhotoAlbum | null = null;
  @State photos: CloudFile[] = [];
  @State albumLoading: boolean = false;
  @State albumError: string = '';
  @State showNewAlbum: boolean = false;
  @State newAlbumName: string = '';
  @State showRename: boolean = false;
  @State renameValue: string = '';
  /** 文本输入弹窗（新建/重命名相册）动态内容 */
  private promptKind: string = 'create';
  private promptTitle: ResourceStr = '';
  private promptPlaceholder: ResourceStr = '';
  private promptConfirm: ResourceStr = $r('app.string.common_confirm');
  private promptInitial: string = '';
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
  @State showDeleteAlbum: boolean = false;
  @State albumRenameTarget: PhotoAlbum | null = null;
  @State albumDeleteTarget: PhotoAlbum | null = null;
  @State albumMenuVisible: boolean = false;
  @State albumMenuItem: PhotoAlbum | null = null;
  /** 键盘焦点：当前聚焦的相册/照片（方向键导航用） */
  @State focusedAlbumKey: string = '';
  @State focusedPhotoId: string = '';
  @State photoMenuVisible: boolean = false;
  @State photoMenuItem: CloudFile | null = null;
  @State showAlbumMenu: boolean = false;
  @State showTopMenu: boolean = false;
  /** 右下角悬浮按钮是否可见（滚动时隐藏） */
  @State fabVisible: boolean = true;
  /** 滚动停止兜底定时器 */
  private fabHideTimer: number = -1;
  @State albumLayout: string = 'grid';
  @State albumSort: string = ALBUM_SORT_NAME;
  @State albumAscending: boolean = true;
  @State photoSort: string = PHOTO_SORT_DATE;
  @State photoAscending: boolean = false;
  @State photoLayout: string = PHOTO_LAYOUT_WATERFALL;
  @State photoOwnerIds: string[] = [];
  @State photoOwnerNames: string[] = [];
  @State photoOwnerMine: boolean = false;
  @State photoOwnersReady: boolean = false;
  @State photoTypeImages: boolean = true;
  @State photoTypeVideos: boolean = true;
  @State photoDateStartMs: number = 0;
  @State photoDateEndMs: number = 0;
  /** 媒体类型（[]=不限；['images']/['videos']=对应类型），供共享 MediaBrowseSheet 绑定 */
  @State photoTypeModes: string[] = [];
  /** 拍摄日期预设（与媒体页一致） */
  @State photoDatePreset: string = 'any';
  @State @Watch('onAlbumsSheetChanged') albumFilterSheetVisible: boolean = false;
  @State albumFilterSheetKind: string = '';
  @State @Watch('onAlbumsSheetChanged') showShareSheet: boolean = false;
  @State shareFiles: CloudFile[] = [];
  @State @Watch('onAlbumsSheetChanged') showAlbumCollaborators: boolean = false;
  @State collaborationTarget: PhotoAlbum | null = null;
  @State @Watch('onAlbumsSheetChanged') showAlbumTargetPicker: boolean = false;
  @State albumTargetMode: string = '';
  /** 聚合后的单一 Sheet 可见性与内容类型（每页仅一个 bindSheet） */
  @State albumsSheetVisible: boolean = false;
  @State albumsSheetKind: string = '';
  @State query: string = '';
  @State searchActive: boolean = false;
  @State searchSubmitted: boolean = false;
  @State appliedQuery: string = '';
  @State @Watch('onAlbumsSheetChanged') showPicker: boolean = false;
  @State busy: boolean = false;
  @State previewPhoto: CloudFile | null = null;
  @State previewVisible: boolean = false;
  @State previewItems: PreviewItem[] = [];
  @State previewStartIndex: number = 0;
  @State selecting: boolean = false;
  @State selectionMode: string = 'photos';
  @State selectedPhotoIds: string[] = [];
  @State selectedAlbumKeys: string[] = [];
  /** 鼠标双击判定（相册 / 照片） */
  private albumClick: DoubleClickTracker = new DoubleClickTracker();
  private photoClick: DoubleClickTracker = new DoubleClickTracker();
  @State workingText: string = '';
  @State downloadPercent: number = -1;
  @State downloadCanCancel: boolean = false;
  private downloadControl: DownloadControl | null = null;
  /** 账号切换/加载代际：丢弃过期加载结果，避免跨账号覆盖 */
  private loadGen: number = 0;
  /** 相册照片加载代际：丢弃过期结果，避免 A→B 快速切换时串图 */
  private photoGen: number = 0;
  /** 账号切换纪元：批量操作在切换后中止 */
  private switchEpoch: number = 0;
  /** 上次账号 id：用于识别同账号的资料/偏好刷新，避免误重置 */
  private lastAccountId: string = '';
  @StorageProp('windowHeight') windowHeight: number = 800;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageProp('contentWidth') contentWidth: number = 0;
  private cacheDir: string = '';
  private photoSource: AlbumPhotoSource = new AlbumPhotoSource();
  private photoRatios: Map<string, number> = new Map();
  private ratioLoading: boolean = false;

  aboutToAppear(): void {
    BackCoordinator.register('albums', (): boolean => this.handleBack());
    this.fabVisible = true;
    this.lastAccountId = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      this.cacheDir = context.cacheDir;
    }
    this.initAlbumPrefs();
    this.loadAlbums();
    setTimeout((): void => {
      try {
        this.getUIContext().getFocusController().requestFocus('albums-root');
      } catch (error) {
        // 页面尚未挂载时忽略
      }
    }, 0);
  }

  /** PC 键盘：Ctrl+F 搜索、Esc 退出、Ctrl+A 全选、Delete 删除 */
  private handleAlbumsKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const ctrl: boolean = isCtrlPressed(event);
    if (this.searchActive) {
      if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
        this.clearSearch();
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
        this.exitSelection();
        return true;
      }
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_F2) {
      this.keyboardRename();
      return true;
    }
    const step: number = this.currentAlbum === null
      ? (this.albumLayout === 'list' ? 1 : Math.max(1, this.albumColumnCount()))
      : Math.max(1, this.photoColumnCount());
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
        if (!this.selectionCanDelete()) {
          this.toast(Strings.text($r('app.string.permission_action_denied').id));
          return true;
        }
        if (this.selectionMode === 'albums') {
          this.confirmDeleteSelectedAlbums();
        } else {
          this.confirmRemoveSelectedPhotos();
        }
        return true;
      }
    }
    return false;
  }

  /** 方向键移动相册/照片网格焦点 */
  private moveKeyboardFocus(step: number): void {
    if (this.currentAlbum === null) {
      const albums: PhotoAlbum[] = this.visibleAlbums();
      if (albums.length === 0) {
        return;
      }
      let index: number = -1;
      for (let i = 0; i < albums.length; i++) {
        if (albums[i].href === this.focusedAlbumKey) {
          index = i;
          break;
        }
      }
      index = index < 0 ? 0 : index + step;
      index = Math.max(0, Math.min(albums.length - 1, index));
      const target: PhotoAlbum = albums[index];
      this.focusedAlbumKey = target.href;
      try {
        this.getUIContext().getFocusController().requestFocus('album-item-' + target.href);
      } catch (error) {
        // 目标尚未布局时忽略
      }
      return;
    }
    const photos: CloudFile[] = this.sortedVisiblePhotos();
    if (photos.length === 0) {
      return;
    }
    let index: number = -1;
    for (let i = 0; i < photos.length; i++) {
      if (photos[i].fileId === this.focusedPhotoId) {
        index = i;
        break;
      }
    }
    index = index < 0 ? 0 : index + step;
    index = Math.max(0, Math.min(photos.length - 1, index));
    const target: CloudFile = photos[index];
    this.focusedPhotoId = target.fileId;
    try {
      this.getUIContext().getFocusController().requestFocus('album-photo-' + target.fileId);
    } catch (error) {
      // 目标尚未布局时忽略
    }
  }

  /** 弹层关闭后把焦点还给页面，保证键盘操作不中断 */
  private restoreRootFocus(): void {
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('albums-root');
      } catch (error) {
        // 页面已卸载时忽略
      }
    }, 0);
  }

  /** F2 重命名：相册列表下重命名焦点相册 */
  private keyboardRename(): void {
    if (this.currentAlbum !== null) {
      return;
    }
    const albums: PhotoAlbum[] = this.visibleAlbums();
    for (let i = 0; i < albums.length; i++) {
      if (albums[i].href === this.focusedAlbumKey) {
        if (!availabilityOfAlbum(albums[i]).rename) {
          this.toast(Strings.text($r('app.string.permission_action_denied').id));
          return;
        }
        this.openAlbumRename(albums[i]);
        return;
      }
    }
  }

  /** 当前选择是否允许删除/移出 */
  private selectionCanDelete(): boolean {
    if (this.selectionMode === 'albums') {
      const albums: PhotoAlbum[] = this.selectedAlbums();
      const list: ActionAvailability[] = [];
      for (let index = 0; index < albums.length; index++) {
        list.push(availabilityOfAlbum(albums[index]));
      }
      return allAvailability(list).delete;
    }
    const photos: CloudFile[] = this.selectedPhotos();
    const album: PhotoAlbum | null = this.currentAlbum;
    const list: ActionAvailability[] = [];
    for (let index = 0; index < photos.length; index++) {
      list.push(availabilityOfPhoto(photos[index], album));
    }
    return allAvailability(list).remove;
  }

  aboutToDisappear(): void {
    BackCoordinator.unregister('albums');
    if (this.fabHideTimer !== -1) {
      clearTimeout(this.fabHideTimer);
      this.fabHideTimer = -1;
    }
  }


  /** 账号切换后重置 */
  onAccountSwitched(): void {
    const id: string = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      // 同账号的资料/偏好刷新：不重置视图、不重载
      return;
    }
    this.lastAccountId = id;
    this.loadGen = this.loadGen + 1;
    this.photoGen = this.photoGen + 1;
    this.switchEpoch = this.switchEpoch + 1;
    if (this.downloadControl !== null) {
      this.downloadControl.cancel();
      this.downloadControl = null;
    }
    this.downloadPercent = -1;
    this.downloadCanCancel = false;
    this.busy = false;
    this.workingText = '';
    this.albums = [];
    this.currentAlbum = null;
    this.photoRatios.clear();
    this.applyPhotos([]);
    this.errorText = '';
    this.albumError = '';
    this.showPicker = false;
    this.showShareSheet = false;
    this.shareFiles = [];
    this.showAlbumTargetPicker = false;
    this.albumTargetMode = '';
    // 关闭切号前遗留的操作弹窗并清空捕获的相册引用，避免以新账号执行旧账号操作
    this.promptController.close();
    this.showNewAlbum = false;
    this.showRename = false;
    this.renameValue = '';
    this.albumRenameTarget = null;
    this.albumDeleteTarget = null;
    this.showDeleteAlbum = false;
    this.showAlbumMenu = false;
    this.showTopMenu = false;
    this.photoOwnerIds = [];
    this.photoOwnerNames = [];
    this.photoOwnerMine = false;
    this.photoTypeImages = true;
    this.photoTypeVideos = true;
    this.photoTypeModes = [];
    this.photoDateStartMs = 0;
    this.photoDateEndMs = 0;
    this.photoDatePreset = 'any';
    this.albumFilterSheetVisible = false;
    this.albumFilterSheetKind = '';
    this.previewPhoto = null;
    // 选择态、协作者面板、预览与菜单均可能捕获旧账号相册/照片，切号时必须整体复位
    this.selecting = false;
    this.selectionMode = 'albums';
    this.selectedAlbumKeys = [];
    this.selectedPhotoIds = [];
    this.showAlbumCollaborators = false;
    this.collaborationTarget = null;
    this.albumsSheetVisible = false;
    this.albumsSheetKind = '';
    this.previewVisible = false;
    this.previewItems = [];
    this.previewStartIndex = 0;
    this.albumMenuItem = null;
    this.photoMenuItem = null;
    this.albumMenuVisible = false;
    this.photoMenuVisible = false;
    this.focusedAlbumKey = '';
    this.focusedPhotoId = '';
    if (this.fabHideTimer !== -1) {
      clearTimeout(this.fabHideTimer);
      this.fabHideTimer = -1;
    }
    this.fabVisible = true;
    this.clearSearch();
    this.initAlbumPrefs();
    this.loadAlbums();
  }

  /** 进入搜索态 */
  private beginSearch(): void {
    this.showTopMenu = false;
    if (this.selecting) {
      this.exitSelection();
    }
    this.clearSearch();
    this.searchActive = true;
  }

  /** 清空搜索状态 */
  private clearSearch(): void {
    this.query = '';
    this.appliedQuery = '';
    this.searchActive = false;
    this.searchSubmitted = false;
    if (this.currentAlbum !== null) {
      this.photoSource.setItems(this.sortedVisiblePhotos());
    }
  }

  /** 输入变化：立即过滤相册/相册内照片 */
  private onSearchInputChanged(): void {
    const term: string = this.query.trim();
    this.appliedQuery = term;
    this.searchSubmitted = term.length > 0;
    if (this.currentAlbum !== null) {
      this.photoSource.setItems(this.sortedVisiblePhotos());
    }
  }

  /** 键盘搜索 */
  private submitSearch(): void {
    this.onSearchInputChanged();
  }

  /** 按相册名称过滤 */
  private filteredAlbums(): PhotoAlbum[] {
    const keyword: string = this.appliedQuery.trim().toLowerCase();
    if (keyword.length === 0) {
      return this.albums;
    }
    return this.albums.filter((album: PhotoAlbum): boolean =>
      album.name.toLowerCase().includes(keyword));
  }

  /** 初始化相册页布局与排序偏好 */
  private initAlbumPrefs(): void {
    this.albumLayout = this.account.albumLayout === 'list' ? 'list' : 'grid';
    const sort: string = this.account.albumSort;
    this.albumSort = sort === ALBUM_SORT_DATE ? sort : ALBUM_SORT_NAME;
    this.albumAscending = this.account.albumAscending;
    this.photoSort = this.account.albumPhotoSort === PHOTO_SORT_NAME
      ? PHOTO_SORT_NAME
      : PHOTO_SORT_DATE;
    this.photoAscending = this.account.albumPhotoAscending;
    this.photoLayout = this.account.albumPhotoLayout === PHOTO_LAYOUT_GRID
      ? PHOTO_LAYOUT_GRID
      : PHOTO_LAYOUT_WATERFALL;
  }

  /** 保存相册页偏好 */
  private saveAlbumPrefs(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    AccountStore.saveAlbumPreferences(context, this.account, this.albumLayout,
      this.albumSort, this.albumAscending, this.photoSort, this.photoAscending,
      this.photoLayout);
  }

  /** 切换相册布局模式 */
  private setAlbumLayout(layout: string): void {
    if (layout === this.albumLayout) {
      return;
    }
    this.albumLayout = layout;
    this.saveAlbumPrefs();
  }

  /** 切换相册排序字段并保存 */
  private setAlbumSort(sort: string): void {
    if (sort !== ALBUM_SORT_NAME && sort !== ALBUM_SORT_DATE) {
      return;
    }
    if (this.albumSort === sort) {
      this.albumAscending = !this.albumAscending;
    } else {
      this.albumSort = sort;
      this.albumAscending = sort === ALBUM_SORT_NAME;
    }
    this.saveAlbumPrefs();
  }

  /** 切换相册内照片排序字段并保存 */
  private setPhotoSort(sort: string): void {
    if (sort !== PHOTO_SORT_DATE && sort !== PHOTO_SORT_NAME) {
      return;
    }
    if (this.photoSort === sort) {
      this.photoAscending = !this.photoAscending;
    } else {
      this.photoSort = sort;
      this.photoAscending = sort === PHOTO_SORT_NAME;
    }
    this.saveAlbumPrefs();
    this.applyPhotos(this.photos);
  }

  /** 切换相册内照片视图并保存 */
  private setPhotoLayout(layout: string): void {
    if (layout !== PHOTO_LAYOUT_WATERFALL && layout !== PHOTO_LAYOUT_GRID) {
      return;
    }
    if (this.photoLayout === layout) {
      return;
    }
    this.photoLayout = layout;
    this.saveAlbumPrefs();
    this.applyPhotos(this.photos);
    if (layout === PHOTO_LAYOUT_WATERFALL) {
      this.enrichPhotoRatios();
    }
  }

  /** 照片排序菜单项文案 */
  private photoSortMenuLabel(label: string, key: string): string {
    if (this.photoSort !== key) {
      return label;
    }
    return `${label} ${this.photoAscending ? '↑' : '↓'}`;
  }

  /** 排序菜单项文案（当前项带升降序箭头） */
  private albumSortMenuLabel(label: string, key: string): string {
    if (this.albumSort !== key) {
      return label;
    }
    return `${label} ${this.albumAscending ? '↑' : '↓'}`;
  }

  /** 过滤并按当前偏好排序相册 */
  private visibleAlbums(): PhotoAlbum[] {
    const list: PhotoAlbum[] = this.filteredAlbums().slice(0);
    list.sort((a: PhotoAlbum, b: PhotoAlbum): number => {
      let compared: number = 0;
      if (this.albumSort === ALBUM_SORT_DATE) {
        compared = albumSortDateOf(a) - albumSortDateOf(b);
      } else {
        compared = Formatters.compareNames(a.name, b.name);
      }
      if (compared === 0) {
        compared = Formatters.compareNames(a.name, b.name);
      }
      if (compared === 0) {
        compared = Formatters.compareRaw(a.href, b.href);
      }
      return this.albumAscending ? compared : -compared;
    });
    return list;
  }

  /** 按当前偏好排序相册内照片 */
  private sortedPhotos(): CloudFile[] {
    const list: CloudFile[] = this.photos.slice(0);
    list.sort((a: CloudFile, b: CloudFile): number => {
      let compared: number = 0;
      if (this.photoSort === PHOTO_SORT_NAME) {
        compared = Formatters.compareNames(a.name, b.name);
      } else {
        compared = a.modifiedAt - b.modifiedAt;
      }
      if (compared === 0) {
        compared = Formatters.compareNames(a.name, b.name);
      }
      if (compared === 0) {
        compared = Formatters.compareRaw(a.path, b.path);
      }
      return this.photoAscending ? compared : -compared;
    });
    return list;
  }

  /** 复制字符串数组 */
  private copyStrings(source: string[]): string[] {
    const result: string[] = [];
    for (let index = 0; index < source.length; index++) {
      result.push(source[index]);
    }
    return result;
  }

  /** 照片是否属于指定用户筛选 */
  private matchesPhotoOwner(photo: CloudFile): boolean {
    return OwnerFilter.matches(this.account, photo.ownerId, photo.ownerDisplayName,
      this.photoOwnerMode(), this.photoOwnerIds, this.photoOwnerNames);
  }

  /** 是否视频（MIME 优先，扩展名兜底） */
  private photoIsVideo(photo: CloudFile): boolean {
    const mime: string = photo.mimeType.toLowerCase();
    if (mime.startsWith('video/')) {
      return true;
    }
    if (mime.startsWith('image/')) {
      return false;
    }
    const name: string = photo.name.toLowerCase();
    return name.endsWith('.mp4') || name.endsWith('.mov') || name.endsWith('.m4v') ||
      name.endsWith('.mkv') || name.endsWith('.webm') || name.endsWith('.avi') ||
      name.endsWith('.3gp');
  }

  /** 是否图片（MIME 优先，扩展名兜底） */
  private photoIsImage(photo: CloudFile): boolean {
    const mime: string = photo.mimeType.toLowerCase();
    if (mime.startsWith('image/')) {
      return true;
    }
    if (mime.startsWith('video/')) {
      return false;
    }
    return !this.photoIsVideo(photo);
  }

  /** 照片是否满足当前媒体类型 */
  private photoMatchesType(photo: CloudFile): boolean {
    if (this.photoTypeImages && this.photoIsImage(photo)) {
      return true;
    }
    return this.photoTypeVideos && this.photoIsVideo(photo);
  }

  /**
   * 照片日期：优先原图拍摄时间（createdAt），
   * 缺失或为服务器哨兵值时回退修改时间。
   */
  private photoDateOf(photo: CloudFile): number {
    return effectiveMediaDate(photo.createdAt, photo.modifiedAt);
  }

  /** 是否启用照片日期筛选 */
  private hasPhotoDateFilter(): boolean {
    return this.photoDateStartMs > 0 || this.photoDateEndMs > 0;
  }

  /** 是否启用了任一相册照片筛选 */
  private hasActivePhotoFilter(): boolean {
    return this.photoOwnerMine || this.photoOwnerIds.length > 0 || this.hasPhotoDateFilter() ||
      this.photoTypeImages !== this.photoTypeVideos;
  }

  /** 照片日期范围文案（完整日期，未设置显示不限） */
  private photoDateLabel(): string {
    return MediaFilter.menuDateLabel(this.photoDateStartMs, this.photoDateEndMs);
  }

  /** 照片是否命中日期范围 */
  private photoMatchesDate(photo: CloudFile): boolean {
    const value: number = this.photoDateOf(photo);
    if (this.photoDateStartMs > 0 && value < this.photoDateStartMs) {
      return false;
    }
    if (this.photoDateEndMs > 0 && value > this.photoDateEndMs) {
      return false;
    }
    return true;
  }

  /** 当前可见照片（所有者 + 媒体类型 + 日期） */
  private visiblePhotos(): CloudFile[] {
    const keyword: string = this.searchSubmitted ? this.appliedQuery.trim().toLowerCase() : '';
    const result: CloudFile[] = [];
    for (let index = 0; index < this.photos.length; index++) {
      const photo: CloudFile = this.photos[index];
      if (keyword.length > 0 && !photo.name.toLowerCase().includes(keyword)) {
        continue;
      }
      if (this.matchesPhotoOwner(photo) && this.photoMatchesType(photo) &&
        (!this.hasPhotoDateFilter() || this.photoMatchesDate(photo))) {
        result.push(photo);
      }
    }
    return result;
  }

  /** 按当前偏好排序可见照片 */
  private sortedVisiblePhotos(): CloudFile[] {
    const list: CloudFile[] = this.visiblePhotos();
    list.sort((a: CloudFile, b: CloudFile): number => {
      let compared: number = 0;
      if (this.photoSort === PHOTO_SORT_NAME) {
        compared = Formatters.compareNames(a.name, b.name);
      } else {
        compared = this.photoDateOf(a) - this.photoDateOf(b);
      }
      if (compared === 0) {
        compared = Formatters.compareNames(a.name, b.name);
      }
      if (compared === 0) {
        compared = Formatters.compareRaw(a.path, b.path);
      }
      return this.photoAscending ? compared : -compared;
    });
    return list;
  }

  /** 当前照片所属用户模式 */
  private photoOwnerMode(): string {
    if (this.photoOwnerMine) {
      return 'mine';
    }
    return this.photoOwnerIds.length > 0 ? 'user' : 'all';
  }

  /** 照片所属用户文案 */
  private photoOwnerLabel(): string {
    if (this.photoOwnerMine) {
      return Strings.text($r('app.string.owner_mine').id);
    }
    return MediaFilter.ownerModesLabel(this.photoOwnerIds, this.photoOwnerNames,
      OwnerFilter.userId(this.account), OwnerFilter.userName(this.account));
  }

  /** 当前媒体类型文案 */
  private photoTypeLabel(): string {
    return MediaFilter.typeModesLabel(this.photoTypeModesFromFlags());
  }

  /** 打开所属用户筛选（复用媒体页共享面板） */
  private openPhotoOwnerPicker(): void {
    this.showAlbumMenu = false;
    if (this.photoOwnerMine && this.photoOwnerIds.length === 0) {
      const selfId: string = OwnerFilter.userId(this.account);
      if (selfId.length > 0) {
        this.photoOwnerIds = [selfId];
        this.photoOwnerNames = [OwnerFilter.userName(this.account)];
      }
    }
    this.photoOwnerMine = false;
    this.albumFilterSheetKind = 'owner';
    this.albumFilterSheetVisible = true;
    this.onModalChange(true);
  }

  /** 打开媒体类型筛选（复用媒体页共享面板） */
  private openPhotoTypePicker(): void {
    this.showAlbumMenu = false;
    this.photoTypeModes = this.photoTypeModesFromFlags();
    this.albumFilterSheetKind = 'type';
    this.albumFilterSheetVisible = true;
    this.onModalChange(true);
  }

  /** 打开拍摄日期筛选（复用媒体页共享面板） */
  private openPhotoDatePicker(): void {
    this.showAlbumMenu = false;
    this.albumFilterSheetKind = 'date';
    this.albumFilterSheetVisible = true;
    this.onModalChange(true);
  }

  /** 由图片/视频开关推导媒体类型数组（[]=不限） */
  private photoTypeModesFromFlags(): string[] {
    if (this.photoTypeImages && this.photoTypeVideos) {
      return [];
    }
    return this.photoTypeImages ? ['images'] : ['videos'];
  }

  /** 所属用户面板：切换选中用户（即时生效，面板保持打开） */
  private togglePhotoOwner(item: ShareeItem): void {
    const ids: string[] = this.copyStrings(this.photoOwnerIds);
    const names: string[] = this.copyStrings(this.photoOwnerNames);
    const index: number = ids.indexOf(item.id);
    if (index >= 0) {
      ids.splice(index, 1);
      if (index < names.length) {
        names.splice(index, 1);
      }
    } else {
      ids.push(item.id);
      names.push(item.displayName);
    }
    this.photoOwnerIds = ids;
    this.photoOwnerNames = names;
    this.photoOwnerMine = false;
    this.applyPhotos(this.photos);
  }

  /** 媒体类型面板：由数组同步图片/视频开关后即时刷新 */
  private onPhotoTypeToggled(): void {
    const images: boolean = this.photoTypeModes.length === 0 ||
      this.photoTypeModes.indexOf('images') >= 0;
    const videos: boolean = this.photoTypeModes.length === 0 ||
      this.photoTypeModes.indexOf('videos') >= 0;
    if (this.photoTypeImages === images && this.photoTypeVideos === videos) {
      return;
    }
    this.photoTypeImages = images;
    this.photoTypeVideos = videos;
    if (this.selecting) {
      this.exitSelection();
    }
    this.applyPhotos(this.photos);
  }

  /** 应用拍摄日期筛选（面板保持打开，与其它页一致） */
  private applyPhotoDateFilter(startMs: number, endMs: number): void {
    this.photoDateStartMs = startMs;
    this.photoDateEndMs = endMs;
    this.applyPhotos(this.photos);
  }

  /** 清除相册内照片筛选 */
  private clearPhotoFilters(): void {
    this.photoOwnerIds = [];
    this.photoOwnerNames = [];
    this.photoOwnerMine = false;
    this.photoTypeImages = true;
    this.photoTypeVideos = true;
    this.photoTypeModes = [];
    this.photoDateStartMs = 0;
    this.photoDateEndMs = 0;
    this.photoDatePreset = 'any';
    if (this.selecting) {
      this.exitSelection();
    }
    this.applyPhotos(this.photos);
  }

  /** 关闭筛选面板 */
  private closeAlbumFilterSheet(): void {
    this.albumFilterSheetVisible = false;
    this.onModalChange(this.selecting);
  }

  /** 更新照片状态与懒加载数据源 */
  private applyPhotos(list: CloudFile[]): void {
    this.photos = list;
    this.photoOwnersReady = this.listHasOwners(list);
    this.photoSource.setItems(this.sortedVisiblePhotos());
    if (this.photoLayout === PHOTO_LAYOUT_WATERFALL && list.length > 0) {
      this.enrichPhotoRatios();
    }
  }

  /** 照片列表是否带真实所有者 ID（displayName 可能被服务层兜底填充，不能作为依据） */
  private listHasOwners(list: CloudFile[]): boolean {
    for (let index = 0; index < list.length; index++) {
      if (list[index].ownerId.length > 0) {
        return true;
      }
    }
    return false;
  }

  /** 实际可用布局宽度 */
  private layoutWidth(): number {
    return this.contentWidth > 0 ? this.contentWidth : this.windowWidth;
  }

  /** 相册照片视图列数 */
  private photoColumnCount(): number {
    const width: number = this.layoutWidth();
    const fit: number = Math.floor(width / 150);
    const limit: number = this.wide ? 6 : 4;
    return Math.max(3, Math.min(limit, fit));
  }

  /** 单列缩略图宽度 */
  private photoCellWidth(): number {
    const columns: number = this.photoColumnCount();
    const content: number = Math.max(1, this.layoutWidth() - 24);
    return Math.max(1, (content - 5 * (columns - 1)) / columns);
  }

  /** 照片比例缓存 key */
  private photoRatioKey(photo: CloudFile): string {
    return photo.fileId.length > 0 ? photo.fileId : photo.path;
  }

  /** 照片宽高比 */
  private photoRatioOf(photo: CloudFile): number {
    if (photo.pixelWidth > 0 && photo.pixelHeight > 0) {
      let ratio: number = photo.pixelHeight / photo.pixelWidth;
      if (!Number.isFinite(ratio) || ratio <= 0.2) {
        ratio = 1;
      }
      if (ratio > 2.4) {
        ratio = 2.4;
      }
      if (ratio < 0.45) {
        ratio = 0.45;
      }
      return ratio;
    }
    let ratio: number = this.photoRatios.get(this.photoRatioKey(photo)) ?? 1;
    if (!Number.isFinite(ratio) || ratio <= 0.2) {
      ratio = 1;
    }
    if (ratio > 2.4) {
      ratio = 2.4;
    }
    if (ratio < 0.45) {
      ratio = 0.45;
    }
    return ratio;
  }

  /** 瀑布单元高度 */
  private photoCellHeight(photo: CloudFile): number {
    if (this.photoLayout === PHOTO_LAYOUT_GRID) {
      return this.photoCellWidth();
    }
    return this.photoCellWidth() * this.photoRatioOf(photo);
  }

  /** 分批补全瀑布所需缩略图宽高 */
  private async enrichPhotoRatios(): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (this.photoLayout !== PHOTO_LAYOUT_WATERFALL || this.ratioLoading ||
      album === null || this.cacheDir.length === 0) {
      return;
    }
    this.ratioLoading = true;
    const albumKey: string = this.albumKey(album);
    const list: CloudFile[] = this.sortedPhotos();
    let processed: number = 0;
    try {
      for (let index = 0; index < list.length; index++) {
        if (this.currentAlbum === null || this.albumKey(this.currentAlbum) !== albumKey) {
          return;
        }
        if (list[index].pixelWidth > 0 && list[index].pixelHeight > 0) {
          continue;
        }
        const key: string = this.photoRatioKey(list[index]);
        if (this.photoRatios.has(key)) {
          continue;
        }
        const dim = await PreviewService.dimensions(this.account, list[index], 512, this.cacheDir);
        if (this.currentAlbum === null || this.albumKey(this.currentAlbum) !== albumKey) {
          return;
        }
        if (dim !== undefined && dim.width > 0 && dim.height > 0) {
          this.photoRatios.set(key, dim.height / dim.width);
          processed = processed + 1;
          if (processed % 6 === 0) {
            this.photoSource.setItems(this.sortedVisiblePhotos());
          }
        }
      }
    } finally {
      if (this.currentAlbum !== null && this.albumKey(this.currentAlbum) === albumKey) {
        this.photoSource.setItems(this.sortedVisiblePhotos());
      }
      this.ratioLoading = false;
    }
  }

  /** 当前相册照片与视频数量文案 */
  private photoSummaryText(): string {
    let images: number = 0;
    let videos: number = 0;
    const list: CloudFile[] = this.visiblePhotos();
    for (let index = 0; index < list.length; index++) {
      if (this.photoIsVideo(list[index])) {
        videos = videos + 1;
      } else {
        images = images + 1;
      }
    }
    const photoText: string = Strings.plural($r('app.plural.album_photo_count').id, images, [images]);
    const videoText: string = Strings.plural($r('app.plural.album_video_count').id, videos, [videos]);
    return `${photoText} · ${videoText}`;
  }

  /**
   * sharedalbums 瞬时失败时保留上一份协作相册，避免列表与缓存被本人相册覆盖。
   * 仅在服务端成功返回协作集合（含空集合）后才丢弃旧条目。
   */
  private retainSharedAlbums(previous: PhotoAlbum[], fresh: PhotoAlbum[],
    account: CloudAccount): PhotoAlbum[] {
    const result: PhotoAlbum[] = fresh.slice(0);
    const keys: Set<string> = new Set<string>();
    for (let index = 0; index < result.length; index++) {
      keys.add(albumKeyOf(result[index]));
    }
    for (let index = 0; index < previous.length; index++) {
      const album: PhotoAlbum = previous[index];
      if (!album.sharedHome || album.account !== account.userId) {
        continue;
      }
      const key: string = albumKeyOf(album);
      if (!keys.has(key)) {
        keys.add(key);
        result.push(album);
      }
    }
    result.sort((a: PhotoAlbum, b: PhotoAlbum): number =>
      Formatters.compareNames(a.name, b.name));
    return result;
  }

  /** 加载相册列表：缓存优先，再服务端刷新 */
  private async loadAlbums(force: boolean = false): Promise<void> {
    const gen: number = this.loadGen + 1;
    this.loadGen = gen;
    const acc: CloudAccount = this.account;
    if (!this.refreshing) {
      this.loading = true;
    }
    this.errorText = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null && !force) {
      const cached: PhotoAlbum[] = await AlbumsStore.loadAlbums(context, acc);
      if (gen !== this.loadGen) {
        return;
      }
      if (cached.length > 0) {
        this.albums = cached;
        this.loading = false;
      }
    }
    try {
      const detailed: AlbumListLoadResult = await AlbumsService.listAlbumsDetailed(acc);
      if (gen !== this.loadGen) {
        return;
      }
      let result: PhotoAlbum[] = detailed.albums;
      if (!detailed.sharedLoaded) {
        const merged: PhotoAlbum[] = this.retainSharedAlbums(this.albums, result, acc);
        if (merged.length > result.length) {
          hilog.warn(0x0001, 'AlbumsView',
            `sharedalbums load failed, kept ${merged.length - result.length} cached shared albums`);
        }
        result = merged;
      }
      this.albums = result;
      if (this.currentAlbum !== null) {
        const currentKey: string = this.albumKey(this.currentAlbum);
        for (let index = 0; index < result.length; index++) {
          if (this.albumKey(result[index]) === currentKey) {
            this.currentAlbum = result[index];
            break;
          }
        }
      }
      if (context !== undefined && context !== null) {
        await AlbumsStore.saveAlbums(context, acc, result);
      }
    } catch (error) {
      if (gen !== this.loadGen) {
        return;
      }
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) {
        AccountHealthService.report(host, acc, error);
      }
      if (this.albums.length === 0) {
        this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
      }
    } finally {
      if (gen === this.loadGen) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  /** 打开相册 */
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

  private async openAlbum(album: PhotoAlbum): Promise<void> {
    this.fabVisible = true;
    this.clearSearch();
    this.currentAlbum = album;
    this.photoRatios.clear();
    this.photoOwnerIds = [];
    this.photoOwnerNames = [];
    this.photoOwnerMine = false;
    this.photoTypeImages = true;
    this.photoTypeVideos = true;
    this.photoTypeModes = [];
    this.photoDateStartMs = 0;
    this.photoDateEndMs = 0;
    this.photoDatePreset = 'any';
    this.albumFilterSheetVisible = false;
    this.applyPhotos([]);
    this.albumError = '';
    this.showPicker = false;
    this.previewPhoto = null;
    this.onModalChange(false);
    await this.loadPhotos(album);
  }

  /** 关闭相册 */
  private closeAlbum(): void {
    this.fabVisible = true;
    this.clearSearch();
    this.photoGen = this.photoGen + 1;
    this.currentAlbum = null;
    this.photoRatios.clear();
    this.albumFilterSheetVisible = false;
    this.applyPhotos([]);
    this.albumError = '';
    this.showPicker = false;
    this.showShareSheet = false;
    this.shareFiles = [];
    this.showAlbumTargetPicker = false;
    this.albumTargetMode = '';
    this.previewPhoto = null;
    this.onModalChange(false);
  }

  /** 系统返回：预览 → 选择器/对话框 → 搜索 → 相册详情 */
  private handleBack(): boolean {
    if (this.albumFilterSheetVisible) {
      this.closeAlbumFilterSheet();
      return true;
    }
    if (this.showShareSheet) {
      this.closeShareSheet();
      return true;
    }
    if (this.showAlbumTargetPicker) {
      this.closeAlbumTargetPicker();
      return true;
    }
    if (this.previewPhoto !== null) {
      this.closePreview();
      return true;
    }
    if (this.showPicker) {
      this.showPicker = false;
      return true;
    }
    if (this.showNewAlbum || this.showRename) {
      this.closePromptDialog();
      return true;
    }
    if (this.showDeleteAlbum) {
      this.showDeleteAlbum = false;
      return true;
    }
    if (this.selecting) {
      this.exitSelection();
      return true;
    }
    if (this.searchActive) {
      this.clearSearch();
      return true;
    }
    if (this.currentAlbum !== null) {
      this.closeAlbum();
      return true;
    }
    return false;
  }

  /** 相册稳定身份（选择、缓存、下载任务共用） */
  private albumKey(album: PhotoAlbum): string {
    return albumKeyOf(album);
  }

  /** 相册照片缓存 key：按相册稳定身份隔离同名相册 */
  private albumCacheName(album: PhotoAlbum): string {
    return this.albumKey(album);
  }

  /** 加载相册照片 */
  private async loadPhotos(album: PhotoAlbum): Promise<void> {
    const gen: number = this.photoGen + 1;
    this.photoGen = gen;
    this.albumLoading = true;
    this.albumError = '';
    const cacheName: string = this.albumCacheName(album);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      const cached: CloudFile[] = await AlbumsStore.loadPhotos(context, this.account, cacheName);
      if (gen !== this.photoGen || (this.currentAlbum !== null &&
        this.albumKey(this.currentAlbum) !== this.albumKey(album))) {
        return;
      }
      if (cached.length > 0) {
        this.applyPhotos(cached);
        this.albumLoading = false;
      }
    }
    try {
      const result: CloudFile[] = await AlbumsService.listPhotos(this.account, album);
      if (gen !== this.photoGen || (this.currentAlbum !== null &&
        this.albumKey(this.currentAlbum) !== this.albumKey(album))) {
        return;
      }
      hilog.info(0x0001, 'AlbumsView', `photos ${album.name} => ${result.length}`);
      this.applyPhotos(result);
      if (context !== undefined && context !== null) {
        await AlbumsStore.savePhotos(context, this.account, cacheName, result);
      }
    } catch (error) {
      if (gen !== this.photoGen) {
        return;
      }
      hilog.warn(0x0001, 'AlbumsView', `photos failed ${album.name}: ${error}`);
      if (this.photos.length === 0) {
        this.albumError = ErrorMapper.toUserText(error, $r('app.string.error_load_albums').id);
      }
    } finally {
      if (gen === this.photoGen) {
        this.albumLoading = false;
      }
    }
  }

  /** 生成等宽列模板 */
  private columnsTemplateOf(count: number): string {
    const parts: string[] = [];
    for (let index = 0; index < count; index++) {
      parts.push('1fr');
    }
    return parts.join(' ');
  }

  /** 相册列表列数（与文件 Tab 网格列数算法一致） */
  private albumColumnCount(): number {
    const available: number = Math.max(240, this.layoutWidth() - 16);
    const fit: number = Math.floor(available / 118);
    const limit: number = this.wide ? 8 : 6;
    return Math.max(3, Math.min(limit, fit));
  }

  /** 相册列表列模板 */
  private albumColumns(): string {
    return this.columnsTemplateOf(this.albumColumnCount());
  }

  /** 照片网格列数 */
  private photoColumns(): string {
    return this.columnsTemplateOf(this.photoColumnCount());
  }

  /** 当前相册的封面回退文件 */
  private coverFallbackFile(): CloudFile {
    const list: CloudFile[] = this.sortedPhotos();
    for (let index = 0; index < list.length; index++) {
      if (list[index].hasPreview) {
        return list[index];
      }
    }
    return list.length > 0 ? list[0] : createEmptyCloudFile();
  }

  /** 相册封面文件 */
  private coverFile(album: PhotoAlbum): CloudFile {
    if (this.currentAlbum !== null && this.albumKey(this.currentAlbum) === this.albumKey(album) &&
      this.photos.length > 0) {
      for (let index = 0; index < this.photos.length; index++) {
        if (this.photos[index].fileId === album.lastPhotoId) {
          return this.photos[index];
        }
      }
      return this.coverFallbackFile();
    }
    if (album.lastPhotoId.length > 0 && album.lastPhotoId !== '-1') {
      const cover: CloudFile = createEmptyCloudFile();
      cover.fileId = album.lastPhotoId;
      cover.name = 'cover';
      cover.path = '__album_cover__';
      cover.mimeType = 'image/jpeg';
      cover.hasPreview = true;
      cover.photosPreview = album.sharedHome;
      return cover;
    }
    return createEmptyCloudFile();
  }

  /** 是否有封面 */
  private hasCover(album: PhotoAlbum): boolean {
    if (this.currentAlbum !== null && this.albumKey(this.currentAlbum) === this.albumKey(album) &&
      this.photos.length > 0) {
      return true;
    }
    return album.lastPhotoId.length > 0 && album.lastPhotoId !== '-1';
  }

  /** 月份文本 */
  private monthText(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    const date = new Date(ms * 1000);
    return Formatters.month(date.getFullYear(), date.getMonth());
  }

  /** 相册副标题 */
  private albumSubtitle(album: PhotoAlbum): string {
    const start: string = this.monthText(album.startDate);
    const end: string = this.monthText(album.endDate);
    let dateText: string = '';
    if (start.length > 0 && end.length > 0 && start !== end) {
      dateText = `${start} – ${end}`;
    } else if (end.length > 0) {
      dateText = end;
    } else if (start.length > 0) {
      dateText = start;
    }
    const count: string = Strings.plural($r('app.plural.album_items_count').id,
      album.itemCount, [album.itemCount]);
    const base: string = dateText.length > 0 ? `${dateText} · ${count}` : count;
    if (albumSharedWithMe(album)) {
      const owner: string = album.ownerDisplayName.length > 0
        ? album.ownerDisplayName : album.ownerId;
      const role: string = Strings.text($r('app.string.album_shared_with_me').id);
      // 角色与所有者放在最前，避免窄列/单行省略时丢失关键信息
      return owner.length > 0 ? `${role} · ${owner} · ${base}` : `${role} · ${base}`;
    }
    return album.isShared
      ? `${base} · ${Strings.text($r('app.string.album_shared_badge').id)}`
      : base;
  }

  /** 校验相册名 */
  private albumNameError(value: string): string {
    const name: string = value.trim();
    if (name.length === 0) {
      return Strings.text($r('app.string.album_name_empty').id);
    }
    if (name.length < 3) {
      return Strings.text($r('app.string.album_name_short').id);
    }
    if (name.length > 30) {
      return Strings.text($r('app.string.album_name_long').id);
    }
    if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
      return Strings.text($r('app.string.album_name_chars').id);
    }
    return '';
  }

  /** 新建相册 */
  private async createAlbum(value: string): Promise<void> {
    this.showNewAlbum = false;
    const error: string = this.albumNameError(value);
    if (error.length > 0) {
      this.toast(error);
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await AlbumsService.createAlbum(acc, value.trim());
      if (epoch !== this.switchEpoch) {
        return;
      }
      await this.loadAlbums(true);
      this.toast(Strings.text($r('app.string.media_album_created').id));
    } catch (errorValue) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), errorValue, $r('app.string.error_album_create').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 重命名相册 */
  private async renameAlbum(value: string): Promise<void> {
    this.showRename = false;
    const target: PhotoAlbum | null = this.albumRenameTarget;
    this.albumRenameTarget = null;
    const album: PhotoAlbum | null = target !== null ? target : this.currentAlbum;
    if (album === null) {
      return;
    }
    const error: string = this.albumNameError(value);
    if (error.length > 0) {
      this.toast(error);
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await AlbumsService.renameAlbum(acc, album.name, value.trim());
      if (epoch !== this.switchEpoch) {
        return;
      }
      const renamed: PhotoAlbum = createEmptyPhotoAlbum();
      renamed.account = album.account;
      renamed.href = album.href.substring(0, album.href.lastIndexOf('/') + 1) + value.trim() + '/';
      renamed.name = value.trim();
      renamed.lastPhotoId = album.lastPhotoId;
      renamed.itemCount = album.itemCount;
      renamed.location = album.location;
      renamed.dateRange = album.dateRange;
      renamed.startDate = album.startDate;
      renamed.endDate = album.endDate;
      renamed.collaborators = album.collaborators;
      renamed.collaboratorList = album.collaboratorList;
      renamed.albumId = album.albumId;
      renamed.ownerId = album.ownerId;
      renamed.ownerDisplayName = album.ownerDisplayName;
      renamed.isShared = album.isShared;
      renamed.sharedHome = album.sharedHome;
      renamed.isOwnedByMe = album.isOwnedByMe;
      renamed.canManageShares = album.canManageShares;
      renamed.permissions = album.permissions;
      const inDetail: boolean = this.currentAlbum !== null &&
        this.albumKey(this.currentAlbum) === this.albumKey(album);
      if (inDetail) {
        this.currentAlbum = renamed;
      }
      await this.loadAlbums(true);
      if (inDetail) {
        await this.loadPhotos(renamed);
      }
      this.toast(Strings.text($r('app.string.album_renamed').id));
    } catch (errorValue) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), errorValue, $r('app.string.error_rename').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  @Builder
  /** 文本输入弹窗内容（供 CustomDialogController 引用） */
  promptDialogBuilder() {
    TextPromptDialog({
      dialogTitle: this.promptTitle,
      placeholder: this.promptPlaceholder,
      confirmLabel: this.promptConfirm,
      initialValue: this.promptInitial,
      onCancel: (): void => {
        this.closePromptDialog();
      },
      onConfirm: (value: string): void => {
        this.confirmPromptDialog(value);
      }
    })
  }

  /** 打开新建相册弹窗 */
  private openNewAlbumPrompt(): void {
    this.newAlbumName = '';
    this.promptKind = 'create';
    this.promptTitle = $r('app.string.album_create');
    this.promptPlaceholder = $r('app.string.album_name_placeholder');
    this.promptConfirm = $r('app.string.action_create');
    this.promptInitial = '';
    this.showNewAlbum = true;
    this.promptController.open();
  }

  /** 打开相册重命名 */
  private openAlbumRename(album: PhotoAlbum): void {
    this.albumRenameTarget = album;
    this.renameValue = album.name;
    this.promptKind = 'rename';
    this.promptTitle = $r('app.string.album_rename_title');
    this.promptPlaceholder = $r('app.string.placeholder_new_name');
    this.promptConfirm = $r('app.string.common_save');
    this.promptInitial = album.name;
    this.showRename = true;
    this.promptController.open();
  }

  /** 关闭文本输入弹窗 */
  private closePromptDialog(): void {
    this.promptController.close();
    this.showNewAlbum = false;
    this.showRename = false;
    this.restoreRootFocus();
  }

  /** 确认文本输入弹窗 */
  private confirmPromptDialog(value: string): void {
    const kind: string = this.promptKind;
    this.promptController.close();
    if (kind === 'rename') {
      this.renameAlbum(value);
    } else {
      this.createAlbum(value);
    }
    this.restoreRootFocus();
  }

  /** 删除相册 */
  private confirmDeleteAlbum(): void {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
    this.confirmDeleteAlbumTarget(album);
  }

  /** 确认删除指定相册 */
  private confirmDeleteAlbumTarget(album: PhotoAlbum): void {
    this.albumDeleteTarget = album;
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_delete_album_title'),
      message: $r('app.string.dialog_delete_album_message', album.name),
      confirmText: $r('app.string.common_delete'),
      danger: true,
      onCancel: (): void => {
        this.albumDeleteTarget = null;
      }
    }, (): void => {
      this.deleteAlbum();
    });
  }

  /** 执行删除相册 */
  private async deleteAlbum(): Promise<void> {
    const target: PhotoAlbum | null = this.albumDeleteTarget;
    this.albumDeleteTarget = null;
    const album: PhotoAlbum | null = target !== null ? target : this.currentAlbum;
    if (album === null) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await AlbumsService.deleteAlbum(acc, album.name);
      if (epoch !== this.switchEpoch) {
        return;
      }
      if (this.currentAlbum !== null &&
        this.albumKey(this.currentAlbum) === this.albumKey(album)) {
        this.closeAlbum();
      }
      await this.loadAlbums(true);
      this.toast(Strings.text($r('app.string.album_deleted').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_album_delete').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 下载单个相册 */
  private downloadAlbumItem(album: PhotoAlbum): void {
    this.downloadItems([DownloadService.albumArchiveItem(album)]);
  }

  /** 可左右滑动的相册媒体列表 */
  private previewImages(): CloudFile[] {
    return this.sortedVisiblePhotos().filter((item: CloudFile): boolean =>
      !this.photoIsVideo(item));
  }

  /** 当前相册媒体（图片+视频混排）的预览项 */
  private buildAlbumPreviewItems(): PreviewItem[] {
    const album: PhotoAlbum | null = this.currentAlbum;
    const list: CloudFile[] = this.sortedVisiblePhotos();
    const items: PreviewItem[] = [];
    for (let index = 0; index < list.length; index++) {
      const photo: CloudFile = list[index];
      let item: PreviewItem;
      if (this.photoIsVideo(photo)) {
        const url: string = album !== null
          ? AlbumsService.albumPhotoUrl(this.account, album.name, photo.name, album.sharedHome) : '';
        item = makePreviewItemOf(photo, '', url, '', true);
      } else {
        item = makePreviewItemOf(photo, '', '', '', true);
      }
      if (album !== null) {
        item.album = album;
      }
      items.push(item);
    }
    return items;
  }

  /** 照片在预览项中的索引 */
  private albumPreviewIndexOf(items: PreviewItem[], photo: CloudFile): number {
    for (let index = 0; index < items.length; index++) {
      const candidate: CloudFile = items[index].file;
      if (candidate.hrefPath === photo.hrefPath || candidate.path === photo.path) {
        return index;
      }
    }
    return 0;
  }

  /** 打开相册内视频（混排序列，可左右滑） */
  private async openAlbumVideo(photo: CloudFile): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
    const items: PreviewItem[] = this.buildAlbumPreviewItems();
    this.previewItems = items;
    this.previewStartIndex = this.albumPreviewIndexOf(items, photo);
    this.previewPhoto = photo;
    this.previewVisible = true;
    this.openGlobalPreview();
    this.onModalChange(true);
  }

  /** 打开照片查看器（混排序列，可左右滑） */
  private async openPhoto(photo: CloudFile): Promise<void> {
    if (photo.mimeType.startsWith('video/')) {
      await this.openAlbumVideo(photo);
      return;
    }
    const items: PreviewItem[] = this.buildAlbumPreviewItems();
    this.previewItems = items;
    this.previewStartIndex = this.albumPreviewIndexOf(items, photo);
    this.previewPhoto = photo;
    this.previewVisible = true;
    this.openGlobalPreview();
    this.onModalChange(true);
  }

  /** 关闭查看器 */
  private closePreview(): void {
    this.previewPhoto = null;
    this.previewVisible = false;
    this.previewItems = [];
    this.previewStartIndex = 0;
    this.onModalChange(false);
  }

  /** 提交到根级全局预览宿主（单文件） */
  private openGlobalPreview(): void {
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
    PreviewLauncher.open(request);
  }

  /** 预览关闭后同步状态 */
  private onPreviewCoverDisappear(): void {
    if (this.previewVisible) {
      this.closePreview();
    } else {
      this.onModalChange(false);
    }
  }

  /** 预览分页变化 */
  private onPreviewIndexChange(index: number): void {
    if (index < 0 || index >= this.previewItems.length) {
      return;
    }
    this.previewPhoto = this.previewItems[index].file;
  }

  /** 从相册移除照片 */
  private confirmRemovePhoto(photo: CloudFile): void {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_remove_photo_title'),
      message: $r('app.string.dialog_remove_photo_message', album.name),
      confirmText: $r('app.string.common_remove'),
      danger: false
    }, (): void => {
      this.removePhoto(photo);
    });
  }

  /** 执行移除照片 */
  private async removePhoto(photo: CloudFile): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    try {
      await AlbumsService.removePhoto(acc, album.name, photo.name, album.sharedHome);
      if (epoch !== this.switchEpoch) {
        return;
      }
      const next: CloudFile[] = [];
      for (let index = 0; index < this.photos.length; index++) {
        if (this.photos[index].fileId !== photo.fileId) {
          next.push(this.photos[index]);
        }
      }
      this.applyPhotos(next);
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined && context !== null) {
        // 本地缓存按捕获账号写入，避免切号后写到新账号
        await AlbumsStore.savePhotos(context, acc, this.albumCacheName(album), this.photos);
      }
      await this.loadAlbums(true);
      this.toast(Strings.text($r('app.string.album_removed').id));
    } catch (error) {
      if (epoch === this.switchEpoch) {
        UiFeedback.error(this.getUIContext(), error, $r('app.string.error_album_remove').id);
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 添加照片完成 */
  private async addPhotos(items: MediaItem[]): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      this.showPicker = false;
      return;
    }
    this.showPicker = false;
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    let success: number = 0;
    let existed: number = 0;
    let failed: number = 0;
    let copied: number = 0;
    const existingNames: string[] = [];
    for (let index = 0; index < this.photos.length; index++) {
      existingNames.push(this.photos[index].name);
    }
    try {
      for (let index = 0; index < items.length; index++) {
        try {
          let sourcePath: string = items[index].path;
          const resolved: CloudFile | null =
            await FileSearchService.findByFileId(acc, items[index].fileId);
          if (resolved !== null && resolved.path.length > 0) {
            sourcePath = resolved.path;
          }
          const cleanName: string = AlbumsService.normalizePhotoName(
            items[index].name, items[index].fileId, items[index].mimeType);
          const albumFileName: string = AlbumsService.uniquePhotoName(cleanName, existingNames);
          existingNames.push(albumFileName);
          const outcome: AlbumAddOutcome = await AlbumsService.addPhoto(acc, album.name,
            sourcePath, albumFileName, items[index].mimeType,
            items[index].ownerDisplayName, items[index].ownerId, true, album.sharedHome);
          if (outcome.added) {
            success = success + 1;
            if (outcome.fallbackCopied) {
              copied = copied + 1;
            }
          } else {
            existed = existed + 1;
          }
        } catch (error) {
          failed = failed + 1;
          const message: string = error instanceof Error ? error.message : 'unknown';
          hilog.error(0x0001, 'Albums',
            'add photo failed path=%{public}s owner=%{public}s error=%{public}s',
            items[index].path, items[index].ownerId, message);
        }
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      await this.loadPhotos(album);
      await this.loadAlbums(true);
      const parts: string[] = [];
      if (success > 0) {
        parts.push(Strings.text($r('app.string.album_added_n').id, [success]));
      }
      if (existed > 0) {
        parts.push(Strings.text($r('app.string.album_existed_n').id, [existed]));
      }
      if (failed > 0) {
        parts.push(Strings.text($r('app.string.album_failed_n').id, [failed]));
      }
      if (copied > 0) {
        parts.push(Strings.text($r('app.string.album_add_fallback_copied').id, [copied]));
      }
      this.toast(parts.length > 0 ? Formatters.list(parts) : Strings.text($r('app.string.album_nothing_to_add').id));
    } finally {
      if (epoch === this.switchEpoch) {
        this.busy = false;
      }
    }
  }

  /** 标题栏进入空选择模式 */
  private enterSelectionMode(): void {
    this.selecting = true;
    this.selectionMode = this.currentAlbum !== null ? 'photos' : 'albums';
    this.selectedPhotoIds = [];
    this.selectedAlbumKeys = [];
    this.showTopMenu = false;
    this.showAlbumMenu = false;
    this.onModalChange(true);
  }

  /** 进入相册照片选择态 */
  private enterPhotoSelection(photo: CloudFile): void {
    this.selecting = true;
    this.selectionMode = 'photos';
    this.selectedPhotoIds = [];
    this.selectedAlbumKeys = [];
    this.togglePhoto(photo);
    this.onModalChange(true);
  }

  /** 进入相册卡片选择态 */
  private enterAlbumSelection(album: PhotoAlbum): void {
    this.selecting = true;
    this.selectionMode = 'albums';
    this.selectedPhotoIds = [];
    this.selectedAlbumKeys = [];
    this.toggleAlbum(album);
    this.onModalChange(true);
  }

  /** 右键：记录菜单目标，由 bindContextMenu 弹出上下文菜单 */
  private handleAlbumMouse(event: MouseEvent, album: PhotoAlbum): void {
    if (event.button === MouseButton.Right && event.action === MouseAction.Press) {
      this.albumMenuItem = album;
    }
  }

  /** 右键：记录菜单目标，由 bindContextMenu 弹出上下文菜单 */
  private handlePhotoMouse(event: MouseEvent, photo: CloudFile): void {
    if (event.button === MouseButton.Right && event.action === MouseAction.Press) {
      this.photoMenuItem = photo;
    }
  }

  private exitSelection(): void {
    this.selecting = false;
    this.selectionMode = 'albums';
    this.selectedPhotoIds = [];
    this.selectedAlbumKeys = [];
    this.onModalChange(false);
  }

  private togglePhoto(photo: CloudFile): void {
    const next: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.selectedPhotoIds.length; index++) {
      if (this.selectedPhotoIds[index] === photo.fileId) {
        found = true;
      } else {
        next.push(this.selectedPhotoIds[index]);
      }
    }
    if (!found) {
      next.push(photo.fileId);
    }
    this.selectedPhotoIds = next;
    if (next.length === 0) {
      this.exitSelection();
    }
  }

  private toggleAlbum(album: PhotoAlbum): void {
    const key: string = this.albumKey(album);
    const next: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.selectedAlbumKeys.length; index++) {
      if (this.selectedAlbumKeys[index] === key) {
        found = true;
      } else {
        next.push(this.selectedAlbumKeys[index]);
      }
    }
    if (!found) {
      next.push(key);
    }
    this.selectedAlbumKeys = next;
    if (next.length === 0) {
      this.exitSelection();
    }
  }

  private selectedPhotos(): CloudFile[] {
    const result: CloudFile[] = [];
    for (let index = 0; index < this.photos.length; index++) {
      if (this.selectedPhotoIds.indexOf(this.photos[index].fileId) >= 0) {
        result.push(this.photos[index]);
      }
    }
    return result;
  }

  private selectedAlbums(): PhotoAlbum[] {
    const result: PhotoAlbum[] = [];
    for (let index = 0; index < this.albums.length; index++) {
      if (this.selectedAlbumKeys.indexOf(albumKeyOf(this.albums[index])) >= 0) {
        result.push(this.albums[index]);
      }
    }
    return result;
  }

  /** 打开照片共享面板 */
  private openShareSheet(): void {
    const files: CloudFile[] = this.selectedPhotos();
    if (files.length === 0) {
      return;
    }
    this.shareFiles = files;
    this.showShareSheet = true;
    this.onModalChange(true);
  }

  /** 关闭照片共享面板 */
  private closeShareSheet(): void {
    this.showShareSheet = false;
    this.onModalChange(this.selecting);
  }

  /** 打开相册协作者面板 */
  private openAlbumCollaborators(album: PhotoAlbum): void {
    this.collaborationTarget = album;
    this.showAlbumCollaborators = true;
    this.onModalChange(true);
  }

  /** 关闭相册协作者面板 */
  private closeAlbumCollaborators(): void {
    this.showAlbumCollaborators = false;
    this.onModalChange(this.selecting);
  }

  /** 协作者变更后刷新相册 */
  private async onCollaboratorsChanged(): Promise<void> {
    await this.loadAlbums(true);
    if (this.currentAlbum !== null) {
      await this.loadPhotos(this.currentAlbum);
    }
  }

  /** 打开目标相册选择器 */
  private openAlbumTargetPicker(mode: string): void {
    if (this.selectedPhotoIds.length === 0) {
      return;
    }
    this.albumTargetMode = mode;
    this.showAlbumTargetPicker = true;
    this.onModalChange(true);
  }

  /** 关闭目标相册选择器 */
  private closeAlbumTargetPicker(): void {
    this.showAlbumTargetPicker = false;
    this.onModalChange(this.selecting);
  }

  /** 聚合各意图布尔量到单一 Sheet 可见性/类型（互斥，按优先级取首个为真） */
  private onAlbumsSheetChanged(): void {
    let kind: string = '';
    if (this.albumFilterSheetVisible) {
      kind = 'filter';
    } else if (this.showPicker) {
      kind = 'picker';
    } else if (this.showAlbumTargetPicker) {
      kind = 'target';
    } else if (this.showShareSheet) {
      kind = 'share';
    } else if (this.showAlbumCollaborators) {
      kind = 'collaborators';
    }
    if (kind.length > 0) {
      if (this.albumsSheetKind !== kind) {
        this.albumsSheetKind = kind;
      }
      if (!this.albumsSheetVisible) {
        this.albumsSheetVisible = true;
      }
    } else if (this.albumsSheetVisible) {
      this.albumsSheetVisible = false;
    }
  }

  /** 将选中照片添加或移动到目标相册 */
  private async transferSelectedToAlbum(targetName: string, targetShared: boolean): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    const photos: CloudFile[] = this.selectedPhotos();
    if (album === null || photos.length === 0) {
      this.closeAlbumTargetPicker();
      return;
    }
    const move: boolean = this.albumTargetMode === 'move';
    this.showAlbumTargetPicker = false;
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    this.busy = true;
    let added: number = 0;
    let existed: number = 0;
    let addFailed: number = 0;
    let removed: number = 0;
    let removeFailed: number = 0;
    try {
      this.workingText = move
        ? Strings.text($r('app.string.media_working_moving').id, [0, photos.length])
        : Strings.text($r('app.string.media_working_adding').id, [0, photos.length]);
      for (let index = 0; index < photos.length; index++) {
        if (epoch !== this.switchEpoch) {
          break;
        }
        let targetReady: boolean = false;
        try {
          const outcome: AlbumAddOutcome = await AlbumsService.addPhoto(acc, targetName,
            photos[index].path, photos[index].name, '', '', '', true, targetShared);
          if (outcome.added) {
            added = added + 1;
          } else {
            existed = existed + 1;
          }
          targetReady = true;
        } catch (error) {
          addFailed = addFailed + 1;
        }
        if (move && targetReady) {
          try {
            await AlbumsService.removePhoto(acc, album.name, photos[index].name, album.sharedHome);
            removed = removed + 1;
          } catch (error) {
            removeFailed = removeFailed + 1;
          }
        }
        this.workingText = move
        ? Strings.text($r('app.string.media_working_moving').id, [index + 1, photos.length])
        : Strings.text($r('app.string.media_working_adding').id, [index + 1, photos.length]);
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      await this.loadPhotos(album);
      await this.loadAlbums(true);
      this.exitSelection();
      this.onModalChange(this.selecting);
      this.toast(this.transferSummary(move, added, existed, addFailed, removed, removeFailed));
    } finally {
      if (epoch === this.switchEpoch) {
        this.workingText = '';
        this.busy = false;
      }
    }
  }

  /** 相册转移结果文案 */
  private transferSummary(move: boolean, added: number, existed: number,
    addFailed: number, removed: number, removeFailed: number): string {
    const parts: string[] = [];
    if (move) {
      parts.push(Strings.text($r('app.string.album_moved_n').id, [removed]));
      if (removeFailed > 0) {
        parts.push(Strings.text($r('app.string.album_remove_failed_n').id, [removeFailed]));
      }
    } else {
      if (added > 0) {
        parts.push(Strings.text($r('app.string.album_added_n').id, [added]));
      }
    }
    if (existed > 0) {
      parts.push(Strings.text($r('app.string.album_existed_n').id, [existed]));
    }
    if (addFailed > 0) {
      parts.push(Strings.text($r('app.string.album_add_failed_n').id, [addFailed]));
    }
    return parts.length > 0 ? Formatters.list(parts) : Strings.text($r('app.string.album_no_change').id);
  }

  private toggleSelectAll(): void {
    if (this.workingText.length > 0) {
      return;
    }
    if (this.selectionMode === 'albums') {
      const albums: PhotoAlbum[] = this.filteredAlbums();
      let allInFilter: boolean = albums.length > 0;
      for (let index = 0; index < albums.length; index++) {
        if (this.selectedAlbumKeys.indexOf(albumKeyOf(albums[index])) < 0) {
          allInFilter = false;
          break;
        }
      }
      if (allInFilter) {
        this.selectedAlbumKeys = [];
        this.exitSelection();
        return;
      }
      const keys: string[] = [];
      for (let index = 0; index < albums.length; index++) {
        keys.push(albumKeyOf(albums[index]));
      }
      this.selectedAlbumKeys = keys;
      return;
    }
    const list: CloudFile[] = this.visiblePhotos();
    let allInFilter: boolean = list.length > 0;
    for (let index = 0; index < list.length; index++) {
      if (this.selectedPhotoIds.indexOf(list[index].fileId) < 0) {
        allInFilter = false;
        break;
      }
    }
    if (allInFilter) {
      this.selectedPhotoIds = [];
      this.exitSelection();
      return;
    }
    const ids: string[] = [];
    for (let index = 0; index < list.length; index++) {
      ids.push(list[index].fileId);
    }
    this.selectedPhotoIds = ids;
  }

  /** 当前是否已全选 */
  private allSelected(): boolean {
    if (this.selectionMode === 'albums') {
      const albums: PhotoAlbum[] = this.filteredAlbums();
      if (albums.length === 0) {
        return false;
      }
      for (let index = 0; index < albums.length; index++) {
        if (this.selectedAlbumKeys.indexOf(albumKeyOf(albums[index])) < 0) {
          return false;
        }
      }
      return true;
    }
    const photos: CloudFile[] = this.visiblePhotos();
    if (photos.length === 0) {
      return false;
    }
    for (let index = 0; index < photos.length; index++) {
      if (this.selectedPhotoIds.indexOf(photos[index].fileId) < 0) {
        return false;
      }
    }
    return true;
  }

  private selectionMenuItems(): SelectionMenuItemSpec[] {
    const isAlbums: boolean = this.selectionMode === 'albums';
    const count: number = isAlbums ? this.selectedAlbumKeys.length : this.selectedPhotoIds.length;
    const enabled: boolean = count > 0 && this.workingText.length === 0;
    if (isAlbums) {
      const albums: PhotoAlbum[] = this.selectedAlbums();
      const list: ActionAvailability[] = [];
      for (let index = 0; index < albums.length; index++) {
        list.push(availabilityOfAlbum(albums[index]));
      }
      const availability: ActionAvailability = allAvailability(list);
      return [
        {
          key: 'download-album',
          label: Strings.text($r('app.string.action_download').id),
          icon: $r('sys.symbol.arrow_down_to_line'),
          danger: false,
          enabled: enabled && availability.download
        },
        {
          key: 'delete-album',
          label: Strings.text($r('app.string.common_delete').id),
          icon: $r('sys.symbol.trash'),
          danger: true,
          enabled: enabled && availability.delete
        }
      ];
    }
    const photos: CloudFile[] = this.selectedPhotos();
    const album: PhotoAlbum | null = this.currentAlbum;
    const list: ActionAvailability[] = [];
    let allFavorite: boolean = photos.length > 0;
    let favoriteAllowed: boolean = true;
    for (let index = 0; index < photos.length; index++) {
      const photo: CloudFile = photos[index];
      if (!photo.favorite) {
        allFavorite = false;
      }
      if (!canFavoriteAlbumPhoto(photo, album, this.account)) {
        favoriteAllowed = false;
      }
      list.push(availabilityOfPhoto(photo, album));
    }
    const availability: ActionAvailability = allAvailability(list);
    return [
      {
        key: 'favorite',
        label: allFavorite
          ? Strings.text($r('app.string.action_unfavorite').id)
          : Strings.text($r('app.string.action_add_favorite').id),
        icon: $r('sys.symbol.star'),
        danger: false,
        enabled: enabled && favoriteAllowed
      },
      {
        key: 'download',
        label: Strings.text($r('app.string.action_download').id),
        icon: $r('sys.symbol.arrow_down_to_line'),
        danger: false,
        enabled: enabled && availability.download
      },
      {
        key: 'remove',
        label: Strings.text($r('app.string.album_remove_from').id),
        icon: $r('sys.symbol.minus_circle'),
        danger: false,
        enabled: enabled && availability.remove
      }
    ];
  }

  private onSelectionAction(key: string): void {
    if (this.workingText.length > 0) {
      return;
    }
    if (key === 'download') {
      this.downloadSelectedPhotos();
    } else if (key === 'favorite') {
      this.toggleSelectedPhotosFavorite();
    } else if (key === 'download-album') {
      this.downloadSelectedAlbums();
    } else if (key === 'remove') {
      this.confirmRemoveSelectedPhotos();
    } else if (key === 'delete-album') {
      this.confirmDeleteSelectedAlbums();
    }
  }

  private isAlbumMenuOpen(album: PhotoAlbum): boolean {
    return this.albumMenuVisible && this.albumMenuItem !== null &&
      albumKeyOf(this.albumMenuItem) === albumKeyOf(album);
  }

  private isPhotoMenuOpen(photo: CloudFile): boolean {
    return this.photoMenuVisible && this.photoMenuItem !== null &&
      this.photoMenuItem.fileId === photo.fileId;
  }

  private albumItemMenuItems(): SelectionMenuItemSpec[] {
    const album: PhotoAlbum | null = this.albumMenuItem;
    const availability: ActionAvailability = album !== null
      ? availabilityOfAlbum(album)
      : availabilityOfAlbum(createEmptyPhotoAlbum());
    const entries: SelectionMenuItemSpec[] = [];
    if (availability.share) {
      entries.push(buildItemAction(ItemActionKey.SHARE,
        Strings.text($r('app.string.album_share_action').id), true));
    }
    if (availability.rename) {
      entries.push(buildItemAction(ItemActionKey.RENAME,
        Strings.text($r('app.string.action_rename').id), true));
    }
    if (availability.download) {
      entries.push(buildItemAction(ItemActionKey.DOWNLOAD,
        Strings.text($r('app.string.action_download').id), true));
    }
    if (availability.delete) {
      entries.push(buildItemAction(ItemActionKey.DELETE,
        Strings.text($r('app.string.common_delete').id), true, true));
    }
    return orderItemActions(entries);
  }

  private photoItemMenuItems(): SelectionMenuItemSpec[] {
    const photo: CloudFile | null = this.photoMenuItem;
    const album: PhotoAlbum | null = this.currentAlbum;
    const availability: ActionAvailability = photo !== null
      ? availabilityOfPhoto(photo, album)
      : availabilityOfPhoto(createEmptyCloudFile(), album);
    const entries: SelectionMenuItemSpec[] = [];
    entries.push(buildItemAction(ItemActionKey.DOWNLOAD,
      Strings.text($r('app.string.action_download').id), availability.download));
    entries.push(buildItemAction(ItemActionKey.REMOVE,
      Strings.text($r('app.string.album_remove_from').id), availability.remove));
    return orderItemActions(entries);
  }

  private onAlbumItemAction(key: string): void {
    const album: PhotoAlbum | null = this.albumMenuItem;
    this.albumMenuVisible = false;
    if (album === null) {
      return;
    }
    PermissionDiagnostics.record('album', album.name, album.permissions, '', '', true, false, false);
    if (key === 'rename') {
      this.openAlbumRename(album);
    } else if (key === 'share') {
      this.openAlbumCollaborators(album);
    } else if (key === 'download') {
      this.downloadAlbumItem(album);
    } else if (key === 'delete') {
      this.confirmDeleteAlbumTarget(album);
    }
  }

  private onPhotoItemAction(key: string): void {
    const photo: CloudFile | null = this.photoMenuItem;
    this.photoMenuVisible = false;
    if (photo === null) {
      return;
    }
    PermissionDiagnostics.record('album-photo', photo.path, photo.permissions, photo.ownerId,
      photo.mountType, false, false, false);
    if (key === 'download') {
      this.downloadPhotoItem(photo);
    } else if (key === 'remove') {
      this.confirmRemovePhoto(photo);
    }
  }

  private downloadPhotoItem(photo: CloudFile): void {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
    this.downloadItems([DownloadService.albumPhotoItem(album, photo)]);
  }

  @Builder
  /** 相册二点菜单 */
  AlbumItemMenuBuilder() {
    SelectionMenu({
      items: this.albumItemMenuItems(),
      onAction: (key: string): void => {
        this.onAlbumItemAction(key);
      }
    })
  }

  @Builder
  /** 相册照片二点菜单 */
  PhotoItemMenuBuilder() {
    SelectionMenu({
      items: this.photoItemMenuItems(),
      onAction: (key: string): void => {
        this.onPhotoItemAction(key);
      }
    })
  }

  private async downloadSelectedPhotos(): Promise<void> {
    const photos: CloudFile[] = this.selectedPhotos();
    const album: PhotoAlbum | null = this.currentAlbum;
    if (photos.length === 0 || album === null) {
      return;
    }
    const items: DownloadItem[] = [];
    for (let index = 0; index < photos.length; index++) {
      items.push(DownloadService.albumPhotoItem(album, photos[index]));
    }
    await this.downloadItems(items);
  }

  private async downloadSelectedAlbums(): Promise<void> {
    const albums: PhotoAlbum[] = this.selectedAlbums();
    if (albums.length === 0) {
      return;
    }
    const items: DownloadItem[] = [];
    for (let index = 0; index < albums.length; index++) {
      items.push(DownloadService.albumArchiveItem(albums[index]));
    }
    await this.downloadItems(items);
  }

  /** 统一下载入口 */
  private async downloadItems(items: DownloadItem[]): Promise<void> {
    if (items.length === 0 || this.downloadControl !== null) {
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
      const result: DownloadResult = await DownloadService.download(context, this.account, items, control, callbacks);
      if (this.downloadControl !== control) {
        return;
      }
      if (result.status === DownloadStatus.Saved) {
        this.toast(items.length > 1
        ? Strings.plural($r('app.plural.media_downloaded').id, result.savedCount, [result.savedCount]) : Strings.text($r('app.string.toast_saved_local').id));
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

  private confirmRemoveSelectedPhotos(): void {
    const count: number = this.selectedPhotoIds.length;
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_remove_photos_title'),
      message: Strings.plural($r('app.plural.dialog_remove_photos_message').id, count, [count]),
      confirmText: $r('app.string.common_remove'),
      danger: false
    }, (): void => {
      this.removeSelectedPhotos();
    });
  }

  private async removeSelectedPhotos(): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
    const photos: CloudFile[] = this.selectedPhotos();
    this.workingText = Strings.text($r('app.string.album_working_remove').id, [0, photos.length]);
    let success: number = 0;
    let failed: number = 0;
    const removedIds: string[] = [];
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    try {
      for (let index = 0; index < photos.length; index++) {
        if (epoch !== this.switchEpoch) {
          return;
        }
        try {
          await AlbumsService.removePhoto(acc, album.name, photos[index].name, album.sharedHome);
          success = success + 1;
          removedIds.push(photos[index].fileId);
        } catch (error) {
          failed = failed + 1;
        }
        this.workingText = Strings.text($r('app.string.album_working_remove').id, [index + 1, photos.length]);
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      const next: CloudFile[] = [];
      for (let index = 0; index < this.photos.length; index++) {
        if (removedIds.indexOf(this.photos[index].fileId) < 0) {
          next.push(this.photos[index]);
        }
      }
      this.applyPhotos(next);
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined && context !== null) {
        await AlbumsStore.savePhotos(context, acc, this.albumCacheName(album), this.photos);
      }
      this.exitSelection();
      await this.loadAlbums(true);
      this.toast(failed > 0
        ? Strings.text($r('app.string.album_removed_partial').id, [success, failed])
        : Strings.text($r('app.string.album_removed_done').id, [success]));
    } finally {
      this.workingText = '';
    }
  }

  /** 批量切换选中照片的收藏状态（相册节点 PROPPATCH，仅文件所有者可收藏） */
  private async toggleSelectedPhotosFavorite(): Promise<void> {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return;
    }
    const photos: CloudFile[] = this.selectedPhotos();
    if (photos.length === 0) {
      return;
    }
    for (let index = 0; index < photos.length; index++) {
      if (!canFavoriteAlbumPhoto(photos[index], album, this.account)) {
        this.toast(Strings.text($r('app.string.permission_action_denied').id));
        return;
      }
    }
    let allFavorite: boolean = true;
    for (let index = 0; index < photos.length; index++) {
      if (!photos[index].favorite) {
        allFavorite = false;
        break;
      }
    }
    const acc: CloudAccount = this.account;
    const epoch: number = this.switchEpoch;
    const next: boolean = !allFavorite;
    this.workingText = Strings.plural($r('app.plural.media_updating_items').id, photos.length, [photos.length]);
    let success: number = 0;
    let failed: number = 0;
    let lastError: Error | null = null;
    try {
      for (let index = 0; index < photos.length; index++) {
        if (epoch !== this.switchEpoch) {
          return;
        }
        try {
          await AlbumsService.setPhotoFavorite(acc, album, photos[index], next);
          photos[index].favorite = next;
          success = success + 1;
        } catch (error) {
          failed = failed + 1;
          lastError = error instanceof Error ? error : new Error('favorite failed');
        }
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.applyPhotos(this.photos.slice(0));
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined && context !== null) {
        await AlbumsStore.savePhotos(context, acc, this.albumCacheName(album), this.photos);
      }
      if (failed > 0) {
        if (success === 0 && lastError !== null) {
          UiFeedback.error(this.getUIContext(), lastError, $r('app.string.error_generic').id);
        } else {
          UiFeedback.toast(this.getUIContext(), $r('app.string.favorite_batch_partial').id,
            [success, failed]);
        }
      } else {
        this.toast(next
          ? Strings.text($r('app.string.toast_favorite_added').id)
          : Strings.text($r('app.string.toast_favorite_removed').id));
      }
    } finally {
      if (epoch === this.switchEpoch) {
        this.workingText = '';
      }
    }
  }

  private confirmDeleteSelectedAlbums(): void {
    const count: number = this.selectedAlbumKeys.length;
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_delete_albums_title'),
      message: Strings.plural($r('app.plural.dialog_delete_albums_message').id, count, [count]),
      confirmText: $r('app.string.common_delete'),
      danger: true
    }, (): void => {
      this.deleteSelectedAlbums();
    });
  }

  private async deleteSelectedAlbums(): Promise<void> {
    const albums: PhotoAlbum[] = this.selectedAlbums();
    this.workingText = Strings.text($r('app.string.album_working_delete').id, [0, albums.length]);
    let success: number = 0;
    let failed: number = 0;
    const epoch: number = this.switchEpoch;
    const acc: CloudAccount = this.account;
    try {
      for (let index = 0; index < albums.length; index++) {
        if (epoch !== this.switchEpoch) {
          return;
        }
        if (albums[index].sharedHome) {
          failed = failed + 1;
          this.workingText = Strings.text($r('app.string.album_working_delete').id, [index + 1, albums.length]);
          continue;
        }
        try {
          await AlbumsService.deleteAlbum(acc, albums[index].name);
          success = success + 1;
        } catch (error) {
          failed = failed + 1;
        }
        this.workingText = Strings.text($r('app.string.album_working_delete').id, [index + 1, albums.length]);
      }
      if (epoch !== this.switchEpoch) {
        return;
      }
      this.exitSelection();
      await this.loadAlbums(true);
      if (failed > 0) {
        UiFeedback.toast(this.getUIContext(), $r('app.string.toast_albums_deleted_partial').id, [success, failed]);
      } else {
        UiFeedback.toast(this.getUIContext(), $r('app.string.toast_albums_deleted').id, [success]);
      }
    } finally {
      this.workingText = '';
    }
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  @Builder
  /** 紧凑分组标题 */
  CompactMenuGroupHeader(label: string) {
    CompactMenuHeader({ label: label })
  }

  @Builder
  /** 紧凑菜单行内容 */
  CompactMenuItemContent(label: string, icon: Resource, checked: boolean,
    color: ResourceColor, danger: boolean, trailing: string = '',
    imageIcon: boolean = false) {
    BrowseMenuRow({
      label: label,
      icon: icon,
      checked: checked,
      color: color,
      danger: danger,
      trailing: trailing,
      imageIcon: imageIcon
    })
  }

  @Builder
  /** 紧凑菜单项 */
  CompactMenuItem(label: string, icon: Resource, checked: boolean,
    color: ResourceColor, danger: boolean, action: () => void, trailing: string = '',
    imageIcon: boolean = false) {
    MenuItem(() => {
      this.CompactMenuItemContent(label, icon, checked, color, danger, trailing, imageIcon)
    })
      .onClick(action)
  }

  /** 相册顶层菜单宽度 */
  private albumTopMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.menu_view').id),
      Strings.text($r('app.string.view_list').id),
      Strings.text($r('app.string.view_grid').id),
      Strings.text($r('app.string.menu_sort').id),
      this.albumSortMenuLabel(Strings.text($r('app.string.album_sort_name').id), ALBUM_SORT_NAME),
      this.albumSortMenuLabel(Strings.text($r('app.string.sort_date').id), ALBUM_SORT_DATE)
    ], 140, compactMenuMaxWidth(this.windowWidth), 95);
  }

  @Builder
  /** 相册顶层四点菜单 */
  AlbumTopMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_view').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.view_list').id), $r('sys.symbol.list_bullet'),
          this.albumLayout === 'list', AppTheme.textSecondary, false, () => {
            this.showTopMenu = false;
            this.setAlbumLayout('list');
          })
        this.CompactMenuItem(Strings.text($r('app.string.view_grid').id), $r('sys.symbol.square_grid_2x2'),
          this.albumLayout === 'grid', AppTheme.textSecondary, false, () => {
            this.showTopMenu = false;
            this.setAlbumLayout('grid');
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_sort').id)) } }) {
        this.CompactMenuItem(this.albumSortMenuLabel(Strings.text($r('app.string.album_sort_name').id), ALBUM_SORT_NAME),
          $r('sys.symbol.textformat'), this.albumSort === ALBUM_SORT_NAME,
          AppTheme.textSecondary, false, () => {
            this.showTopMenu = false;
            this.setAlbumSort(ALBUM_SORT_NAME);
          })
        this.CompactMenuItem(this.albumSortMenuLabel(Strings.text($r('app.string.sort_date').id), ALBUM_SORT_DATE),
          $r('sys.symbol.calendar'), this.albumSort === ALBUM_SORT_DATE,
          AppTheme.textSecondary, false, () => {
            this.showTopMenu = false;
            this.setAlbumSort(ALBUM_SORT_DATE);
          })
      }
    }
    .width(this.albumTopMenuWidth())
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
  /** 右下角悬浮：新建相册 */
  AlbumListFab() {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r('sys.symbol.plus'))
        .fontSize(22)
        .fontColor([Color.White])
    }
    .width(ALBUM_FAB_SIZE)
    .height(ALBUM_FAB_SIZE)
    .borderRadius(ALBUM_FAB_SIZE / 2)
    .backgroundColor(AppTheme.accent)
    .shadow({ radius: 14, color: 'rgba(0, 118, 181, 0.32)', offsetX: 0, offsetY: 6 })
    .opacity(this.fabVisible ? 1 : 0)
    .scale({ x: this.fabVisible ? 1 : 0.8, y: this.fabVisible ? 1 : 0.8 })
    .animation({ duration: 180, curve: Curve.EaseOut })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: Color.White })
      }
    })
    .accessibilityText($r('app.string.album_create'))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.openNewAlbumPrompt();
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.openNewAlbumPrompt();
    })
  }

  @Builder
  /** 右下角悬浮：向相册添加照片 */
  AlbumDetailFab() {
    Stack({ alignContent: Alignment.Center }) {
      SymbolGlyph($r('sys.symbol.plus'))
        .fontSize(22)
        .fontColor([Color.White])
    }
    .width(ALBUM_FAB_SIZE)
    .height(ALBUM_FAB_SIZE)
    .borderRadius(ALBUM_FAB_SIZE / 2)
    .backgroundColor(AppTheme.accent)
    .shadow({ radius: 14, color: 'rgba(0, 118, 181, 0.32)', offsetX: 0, offsetY: 6 })
    .opacity(this.fabVisible ? (this.currentAlbumCanAddPhotos() ? 1 : 0.5) : 0)
    .scale({ x: this.fabVisible ? 1 : 0.8, y: this.fabVisible ? 1 : 0.8 })
    .animation({ duration: 180, curve: Curve.EaseOut })
    .hoverEffect(this.currentAlbumCanAddPhotos() ? HoverEffect.Highlight : HoverEffect.None)
    .focusable(this.currentAlbumCanAddPhotos())
    .stateStyles({
      focused: {
        .border({ width: 2, color: Color.White })
      }
    })
    .accessibilityText(this.currentAlbumCanAddPhotos()
      ? $r('app.string.album_add_photos') : $r('app.string.permission_action_denied'))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && this.currentAlbumCanAddPhotos());
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        if (!this.currentAlbumCanAddPhotos()) {
          this.toast(Strings.text($r('app.string.permission_action_denied').id));
          return true;
        }
        this.showPicker = true;
        return true;
      }
      return false;
    })
    .onClick(() => {
      if (!this.currentAlbumCanAddPhotos()) {
        this.toast(Strings.text($r('app.string.permission_action_denied').id));
        return;
      }
      this.showPicker = true;
    })
  }

  /** 当前相册是否允许添加照片（C 权限；未知默认允许） */
  private currentAlbumCanAddPhotos(): boolean {
    const album: PhotoAlbum | null = this.currentAlbum;
    return album !== null && canCreateFile(album.permissions);
  }

  @Builder
  /** 顶部操作：搜索 + 四点菜单 + 新建 */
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
      onSelect: (): void => this.enterSelectionMode()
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
        this.showTopMenu = true;
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.showTopMenu = true;
    })
    .bindMenu(this.showTopMenu, this.AlbumTopMenu, {
      placement: Placement.BottomRight,
      enableArrow: false,
      onDisappear: () => {
        this.showTopMenu = false;
      }
    })
  }

  @Builder
  /** 顶部栏 */
  HeaderBar() {
    if (this.selecting) {
      SelectionHeader({
        topInset: this.topInset,
        title: Strings.text($r('app.string.album_label').id),
        subtitle: Strings.text($r('app.string.header_selected_count').id, [this.selectedAlbumKeys.length]),
        items: this.selectionMenuItems(),
        allSelected: this.allSelected(),
        selectAllEnabled: this.filteredAlbums().length > 0 && this.workingText.length === 0,
        onExit: (): void => this.exitSelection(),
        onSelectAll: (): void => this.toggleSelectAll(),
        onAction: (key: string): void => this.onSelectionAction(key)
      })
    } else {
      Stack({ alignContent: Alignment.TopEnd }) {
        TabHeader({
          title: Strings.text($r('app.string.album_label').id),
          subtitle: Strings.plural($r('app.plural.album_count').id, this.albums.length, [this.albums.length]),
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

  @Builder
  /** 相册共享徽标：他人共享给我=人物，我共享出去=分享 */
  AlbumShareBadge(album: PhotoAlbum, large: boolean) {
    if (album.isShared) {
      Image(album.isOwnedByMe
        ? $r('app.media.ic_badge_shared_by_me') : $r('app.media.ic_badge_shared_with_me'))
        .width(large ? 16 : 12)
        .height(large ? 16 : 12)
        .position({ left: large ? 8 : 25, top: large ? 8 : 25 })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityText(albumSharedWithMe(album)
          ? $r('app.string.album_shared_with_me') : $r('app.string.album_shared_badge'))
    }
  }

  @Builder
  /** 相册卡片 */
  AlbumCard(album: PhotoAlbum) {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.hasCover(album)) {
        CloudThumb({
          account: this.account,
          file: this.coverFile(album),
          previewSize: 640,
          thumbRadius: 16
        })
      } else {
        Column() {
          Image($r('app.media.ic_album'))
            .width(54)
            .height(54)
            .fillColor(AppTheme.accent)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0, 130, 201, 0.08)')
      }

      Column()
        .width('100%')
        .height(86)
        .linearGradient({
          angle: 180,
          colors: [['rgba(6, 14, 26, 0)', 0.0], ['rgba(6, 14, 26, 0.75)', 1.0]]
        })

      Column({ space: 3 }) {
        Text(album.name)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.albumSubtitle(album))
          .fontSize(AppType.micro)
          .fontColor('rgba(255, 255, 255, 0.75)')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: 14, right: 14, bottom: 12 })
      .alignItems(HorizontalAlign.Start)

      this.AlbumShareBadge(album, true)

      if (this.selecting && this.selectedAlbumKeys.indexOf(this.albumKey(album)) >= 0) {
        SelectionOverlay({ radius: 16 })
      }
      if (this.selecting) {
        SelectionCheck({
          selected: this.selectedAlbumKeys.indexOf(this.albumKey(album)) >= 0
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
            .border({ width: 2, color: Color.White })
          }
        })
        .accessibilityText($r('app.string.common_more_actions'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.albumMenuItem = album;
            this.albumMenuVisible = true;
            return true;
          }
          return false;
        })
        .onClick(() => {
          this.albumMenuItem = album;
          this.albumMenuVisible = true;
        })
        .bindMenu(this.isAlbumMenuOpen(album), this.AlbumItemMenuBuilder, {
          placement: Placement.BottomRight,
          enableArrow: false,
          onDisappear: () => {
            this.albumMenuVisible = false;
          }
        })
      }
    }
    .width('100%')
    .aspectRatio(1)
    .borderRadius(16)
    .clip(true)
    .backgroundColor(AppTheme.surfaceAlt)
    .id('album-item-' + album.href)
    .onFocus(() => {
      this.focusedAlbumKey = album.href;
    })
    .onBlur(() => {
      if (this.focusedAlbumKey === album.href) {
        this.focusedAlbumKey = '';
      }
    })
    .onClick((event: ClickEvent) => {
      const ctrl: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Ctrl']) : false;
      const shift: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Shift']) : false;
      if (ctrl || shift) {
        if (this.selecting) {
          this.toggleAlbum(album);
        } else {
          this.enterAlbumSelection(album);
        }
        return;
      }
      if (this.selecting) {
        this.toggleAlbum(album);
        return;
      }
      if (event.source === SourceType.Mouse && !this.albumClick.isDouble(album.href)) {
        return;
      }
      this.openAlbum(album);
    })
    .onMouse((event: MouseEvent) => this.handleAlbumMouse(event, album))
    .bindContextMenu(this.AlbumItemMenuBuilder, ResponseType.RightClick, {
      placement: Placement.BottomRight,
      enableArrow: false
    })
    .gesture(LongPressGesture({ repeat: false, duration: 350 }).onAction(() => {
      if (this.selecting) {
        this.toggleAlbum(album);
      } else {
        this.enterAlbumSelection(album);
      }
    }))
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        if (this.selecting) {
          this.toggleAlbum(album);
        } else {
          this.openAlbum(album);
        }
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 相册列表行 */
  AlbumListRow(album: PhotoAlbum) {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.hasCover(album)) {
          CloudThumb({
            account: this.account,
            file: this.coverFile(album),
            previewSize: 320,
            thumbRadius: 6
          })
        } else {
          Image($r('app.media.ic_album'))
            .width(24)
            .height(24)
            .fillColor(AppTheme.accent)
        }
        this.AlbumShareBadge(album, false)
      }
      .width(40)
      .height(40)
      .borderRadius(6)
      .clip(true)
      .backgroundColor('rgba(0, 130, 201, 0.08)')

      Column({ space: 3 }) {
        Text(album.name)
          .fontSize(AppType.bodyLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.albumSubtitle(album))
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.selecting) {
        SelectionCheck({
          selected: this.selectedAlbumKeys.indexOf(this.albumKey(album)) >= 0
        })
      } else {
        Stack({ alignContent: Alignment.Center }) {
          MoreGlyphBadge()
        }
        .width(40)
        .height(40)
        .borderRadius(20)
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
            this.albumMenuItem = album;
            this.albumMenuVisible = true;
            return true;
          }
          return false;
        })
        .onClick(() => {
          this.albumMenuItem = album;
          this.albumMenuVisible = true;
        })
        .bindMenu(this.isAlbumMenuOpen(album), this.AlbumItemMenuBuilder, {
          placement: Placement.BottomRight,
          enableArrow: false,
          onDisappear: () => {
            this.albumMenuVisible = false;
          }
        })
      }
    }
    .width('100%')
    .padding({ left: 10, right: 8, top: 8, bottom: 8 })
    .borderRadius(16)
    .backgroundColor(this.selecting && this.selectedAlbumKeys.indexOf(this.albumKey(album)) >= 0
      ? AppTheme.accentFaint : AppTheme.surfaceCard)
    .id('album-item-' + album.href)
    .onFocus(() => {
      this.focusedAlbumKey = album.href;
    })
    .onBlur(() => {
      if (this.focusedAlbumKey === album.href) {
        this.focusedAlbumKey = '';
      }
    })
    .onClick((event: ClickEvent) => {
      const ctrl: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Ctrl']) : false;
      const shift: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Shift']) : false;
      if (ctrl || shift) {
        if (this.selecting) {
          this.toggleAlbum(album);
        } else {
          this.enterAlbumSelection(album);
        }
        return;
      }
      if (this.selecting) {
        this.toggleAlbum(album);
        return;
      }
      if (event.source === SourceType.Mouse && !this.albumClick.isDouble(album.href)) {
        return;
      }
      this.openAlbum(album);
    })
    .onMouse((event: MouseEvent) => this.handleAlbumMouse(event, album))
    .bindContextMenu(this.AlbumItemMenuBuilder, ResponseType.RightClick, {
      placement: Placement.BottomRight,
      enableArrow: false
    })
    .gesture(LongPressGesture({ repeat: false, duration: 350 }).onAction(() => {
      if (this.selecting) {
        this.toggleAlbum(album);
      } else {
        this.enterAlbumSelection(album);
      }
    }))
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        if (this.selecting) {
          this.toggleAlbum(album);
        } else {
          this.openAlbum(album);
        }
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 单张相册照片 */
  PhotoCell(photo: CloudFile) {
    Stack({ alignContent: Alignment.Center }) {
      CloudThumb({
        account: this.account,
        file: photo,
        previewSize: 512,
        thumbRadius: 12
      })
      if (photo.mimeType.startsWith('video/')) {
        VideoPlayBadge()
      }
      if (this.selecting && this.selectedPhotoIds.indexOf(photo.fileId) >= 0) {
        SelectionOverlay({ radius: 12 })
      }
      if (this.selecting) {
        SelectionCheck({
          selected: this.selectedPhotoIds.indexOf(photo.fileId) >= 0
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
            .border({ width: 2, color: Color.White })
          }
        })
        .accessibilityText($r('app.string.common_more_actions'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.photoMenuItem = photo;
            this.photoMenuVisible = true;
            return true;
          }
          return false;
        })
        .onClick(() => {
          this.photoMenuItem = photo;
          this.photoMenuVisible = true;
        })
        .bindMenu(this.isPhotoMenuOpen(photo), this.PhotoItemMenuBuilder, {
          placement: Placement.BottomRight,
          enableArrow: false,
          onDisappear: () => {
            this.photoMenuVisible = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .borderRadius(12)
    .clip(true)
    .id('album-photo-' + photo.fileId)
    .onFocus(() => {
      this.focusedPhotoId = photo.fileId;
    })
    .onBlur(() => {
      if (this.focusedPhotoId === photo.fileId) {
        this.focusedPhotoId = '';
      }
    })
    .onClick((event: ClickEvent) => {
      const ctrl: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Ctrl']) : false;
      const shift: boolean = event.getModifierKeyState !== undefined
        ? event.getModifierKeyState(['Shift']) : false;
      if (ctrl || shift) {
        if (this.selecting) {
          this.togglePhoto(photo);
        } else {
          this.enterPhotoSelection(photo);
        }
        return;
      }
      if (this.selecting) {
        this.togglePhoto(photo);
        return;
      }
      if (event.source === SourceType.Mouse && !this.photoClick.isDouble(photo.fileId)) {
        return;
      }
      this.openPhoto(photo);
    })
    .onMouse((event: MouseEvent) => this.handlePhotoMouse(event, photo))
    .bindContextMenu(this.PhotoItemMenuBuilder, ResponseType.RightClick, {
      placement: Placement.BottomRight,
      enableArrow: false
    })
    .gesture(LongPressGesture({ repeat: false, duration: 350 }).onAction(() => {
      if (this.selecting) {
        this.togglePhoto(photo);
      } else {
        this.enterPhotoSelection(photo);
      }
    }))
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        if (this.selecting) {
          this.togglePhoto(photo);
        } else {
          this.openPhoto(photo);
        }
        return true;
      }
      return false;
    })
  }

  @Builder
  PhotoGrid() {
    if (this.photoLayout === PHOTO_LAYOUT_WATERFALL) {
      WaterFlow() {
        LazyForEach(this.photoSource, (photo: CloudFile) => {
          FlowItem() {
            this.PhotoCell(photo)
          }
          .width('100%')
          .height(this.photoCellHeight(photo))
        }, (photo: CloudFile): string => `${photo.fileId}|${photo.etag}`)
      }
      .columnsTemplate(this.photoColumns())
      .columnsGap(5)
      .rowsGap(5)
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 12, right: 12, bottom: 0 })
      .contentEndOffset(this.bottomInset + ALBUM_FAB_CLEARANCE)
      .scrollBar(scrollBarState(this.windowWidth))
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(12)
      .onDidScroll(() => {
        this.setFabVisible(false);
      })
      .onScrollStop(() => {
        this.setFabVisible(true);
      })
    } else {
      Grid() {
        LazyForEach(this.photoSource, (photo: CloudFile) => {
          GridItem() {
            this.PhotoCell(photo)
          }
          .aspectRatio(1)
        }, (photo: CloudFile): string => `${photo.fileId}|${photo.etag}`)
      }
      .columnsTemplate(this.photoColumns())
      .columnsGap(5)
      .rowsGap(5)
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 12, right: 12, bottom: 0 })
      .contentEndOffset(this.bottomInset + ALBUM_FAB_CLEARANCE)
      .scrollBar(scrollBarState(this.windowWidth))
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(12)
      .onDidScroll(() => {
        this.setFabVisible(false);
      })
      .onScrollStop(() => {
        this.setFabVisible(true);
      })
    }
  }

  @Builder
  /** 相册详情操作：搜索 + 多选 + 四点菜单 */
  AlbumDetailActions() {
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
      onSelect: (): void => this.enterSelectionMode()
    })

    AppIconButton({
      icon: $r('sys.symbol.dot_grid_2x2'),
      label: $r('app.string.common_more_actions'),
      buttonSize: 40,
      iconSize: AppType.titleMd,
      buttonBackground: AppTheme.surfaceAlt,
      onTap: (): void => {
        this.showAlbumMenu = true;
      }
    })
      .bindMenu(this.showAlbumMenu, this.AlbumMenu, {
        placement: Placement.BottomRight,
        enableArrow: false,
        onDisappear: () => {
          this.showAlbumMenu = false;
        }
      })
  }

  @Builder
  /** 相册详情顶部 */
  AlbumDetailHeader() {
    if (this.selecting) {
      SelectionHeader({
        topInset: this.topInset,
        title: this.currentAlbum !== null ? this.currentAlbum.name : '',
        subtitle: Strings.text($r('app.string.header_selected_count').id, [this.selectedPhotoIds.length]),
        items: this.selectionMenuItems(),
        allSelected: this.allSelected(),
        selectAllEnabled: this.photos.length > 0 && this.workingText.length === 0,
        onExit: (): void => this.exitSelection(),
        onSelectAll: (): void => this.toggleSelectAll(),
        onAction: (key: string): void => this.onSelectionAction(key)
      })
    } else if (this.searchActive) {
      SearchTitleBar({
        query: $query,
        inputId: 'album_photos_search_input',
        placeholder: Strings.text($r('app.string.search_media_placeholder').id),
        onCancel: (): void => {
          this.clearSearch();
        },
        onSubmit: (): void => {
          this.submitSearch();
        },
        onQueryChanged: (): void => {
          this.onSearchInputChanged();
        }
      })
    } else {
      Stack({ alignContent: Alignment.TopEnd }) {
        TabHeader({
          title: this.currentAlbum !== null ? this.currentAlbum.name : '',
          subtitle: this.photoSummaryText(),
          topInset: this.topInset,
          showBack: this.currentAlbum !== null,
          onBack: (): void => this.closeAlbum(),
          trailingWidth: tabHeaderActionsWidth(3)
        })
        Row({ space: 8 }) {
          this.AlbumDetailActions()
        }
        .padding({ right: 16, top: this.topInset + 8 })
      }
      .width('100%')
    }
  }

  /** 相册详情菜单宽度 */
  private albumMenuWidth(): number {
    const labels: string[] = [Strings.text($r('app.string.menu_browse').id)];
    if (this.photoOwnersReady) {
      labels.push(`${Strings.text($r('app.string.filter_owner').id)}  ${this.photoOwnerLabel()}`);
    }
    labels.push(`${Strings.text($r('app.string.media_filter_date').id)}  ${this.photoDateLabel()}`);
    labels.push(`${Strings.text($r('app.string.media_filter_type').id)}  ${this.photoTypeLabel()}`);
    labels.push(Strings.text($r('app.string.menu_view').id));
    labels.push(Strings.text($r('app.string.view_waterfall').id));
    labels.push(Strings.text($r('app.string.view_grid').id));
    labels.push(Strings.text($r('app.string.menu_sort').id));
    labels.push(this.photoSortMenuLabel(Strings.text($r('app.string.sort_media_name').id), PHOTO_SORT_NAME));
    labels.push(this.photoSortMenuLabel(Strings.text($r('app.string.media_filter_date').id), PHOTO_SORT_DATE));
    return compactMenuWidthOf(this.getUIContext(), labels, 140, compactMenuMaxWidth(this.windowWidth));
  }

  /** 相册协作者尾值 */
  private albumCollaboratorTrailing(): string {
    const album: PhotoAlbum | null = this.currentAlbum;
    if (album === null) {
      return '';
    }
    if (album.collaboratorList.length > 0) {
      return `${album.collaboratorList.length}`;
    }
    return album.isShared ? Strings.text($r('app.string.album_shared_badge').id) : '';
  }

  @Builder
  /** 相册更多菜单 */
  AlbumMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_browse').id)) } }) {
        if (this.photoOwnersReady) {
          this.CompactMenuItem(Strings.text($r('app.string.filter_owner').id), browseIconOf('owner'), false,
            AppTheme.accent, false, () => {
              this.openPhotoOwnerPicker();
            }, this.photoOwnerLabel())
        }
        this.CompactMenuItem(Strings.text($r('app.string.media_filter_date').id), browseIconOf('date'), false,
          AppTheme.accent, false, () => {
            this.openPhotoDatePicker();
          }, this.photoDateLabel())
        this.CompactMenuItem(Strings.text($r('app.string.media_filter_type').id), browseIconOf('mediaType'), false,
          AppTheme.accent, false, () => {
            this.openPhotoTypePicker();
          }, this.photoTypeLabel())
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_view').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.view_waterfall').id), $r('app.media.ic_gallery_collage'),
          this.photoLayout === PHOTO_LAYOUT_WATERFALL, AppTheme.textSecondary, false, () => {
            this.showAlbumMenu = false;
            this.setPhotoLayout(PHOTO_LAYOUT_WATERFALL);
          }, '', true)
        this.CompactMenuItem(Strings.text($r('app.string.view_grid').id), $r('sys.symbol.square_grid_2x2'),
          this.photoLayout === PHOTO_LAYOUT_GRID, AppTheme.textSecondary, false, () => {
            this.showAlbumMenu = false;
            this.setPhotoLayout(PHOTO_LAYOUT_GRID);
          })
      }
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_sort').id)) } }) {
        this.CompactMenuItem(this.photoSortMenuLabel(Strings.text($r('app.string.sort_media_name').id), PHOTO_SORT_NAME),
          $r('sys.symbol.textformat'), this.photoSort === PHOTO_SORT_NAME,
          AppTheme.textSecondary, false, () => {
            this.showAlbumMenu = false;
            this.setPhotoSort(PHOTO_SORT_NAME);
          })
        this.CompactMenuItem(this.photoSortMenuLabel(Strings.text($r('app.string.media_filter_date').id), PHOTO_SORT_DATE),
          $r('sys.symbol.calendar'), this.photoSort === PHOTO_SORT_DATE,
          AppTheme.textSecondary, false, () => {
            this.showAlbumMenu = false;
            this.setPhotoSort(PHOTO_SORT_DATE);
          })
      }
      if (this.currentAlbum !== null && !this.currentAlbum.sharedHome) {
        MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_collaboration').id)) } }) {
          this.CompactMenuItem(Strings.text($r('app.string.album_collaborators_title').id),
            browseIconOf('owner'), false, AppTheme.accent, false, () => {
              this.showAlbumMenu = false;
              if (this.currentAlbum !== null) {
                this.openAlbumCollaborators(this.currentAlbum);
              }
            }, this.albumCollaboratorTrailing())
        }
      }
    }
    .width(this.albumMenuWidth())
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
  /** 相册详情筛选面板：复用媒体页「浏览」分组的共享实现 */
  AlbumFilterSheet() {
    MediaBrowseSheet({
      kind: this.albumFilterSheetKind,
      account: this.account,
      folderPaths: [],
      dateStartMs: this.photoDateStartMs,
      dateEndMs: this.photoDateEndMs,
      datePreset: this.photoDatePreset,
      ownerIds: this.photoOwnerIds,
      ownerNames: this.photoOwnerNames,
      mediaTypeModes: $photoTypeModes,
      onOwnerToggle: (item: ShareeItem): void => {
        this.togglePhotoOwner(item);
      },
      onOwnerClose: (): void => {
        this.closeAlbumFilterSheet();
      },
      onOwnerClear: (): void => {
        if (!this.photoOwnerMine && this.photoOwnerIds.length === 0) {
          return;
        }
        this.photoOwnerIds = [];
        this.photoOwnerNames = [];
        this.photoOwnerMine = false;
        this.applyPhotos(this.photos);
      },
      onFolderSelect: (paths: string[], scope: string): void => {
      },
      onFolderCancel: (): void => {
        this.closeAlbumFilterSheet();
      },
      onDateApply: (startMs: number, endMs: number): void => {
        this.applyPhotoDateFilter(startMs, endMs);
      },
      onDateCancel: (): void => {
        this.closeAlbumFilterSheet();
      },
      onDatePreset: (preset: string): void => {
        this.photoDatePreset = preset;
      },
      onTypeToggle: (): void => {
        this.onPhotoTypeToggled();
      },
      onTypeCancel: (): void => {
        this.closeAlbumFilterSheet();
      }
    })
  }

  @Builder
  /** 添加照片系统 Sheet 内容 */
  AlbumPhotoPickerSheet() {
    AlbumPhotoPicker({
      account: this.account,
      topInset: this.topInset,
      bottomInset: this.bottomInset,
      onCancel: () => {
        this.showPicker = false;
      },
      onDone: (items: MediaItem[]) => {
        this.addPhotos(items);
      }
    })
  }

  @Builder
  /** 移动/添加目标相册系统 Sheet 内容 */
  AlbumTargetPickerSheet() {
    if (this.currentAlbum !== null) {
      AlbumPickerSheet({
        account: this.account,
        selectedCount: this.selectedPhotoIds.length,
        excludeAlbumName: this.currentAlbum.name,
        excludeShared: this.currentAlbum.sharedHome,
        sheetTitle: this.albumTargetMode === 'move'
          ? Strings.text($r('app.string.album_move_to').id) : Strings.text($r('app.string.album_add_to').id),
        embedded: true,
        onPick: (albumName: string, shared: boolean) => {
          this.transferSelectedToAlbum(albumName, shared);
        },
        onCancel: () => {
          this.closeAlbumTargetPicker();
        }
      })
    }
  }

  @Builder
  /** 照片共享系统 Sheet 内容 */
  AlbumShareSheet() {
    ShareSheet({
      account: this.account,
      files: this.shareFiles,
      embedded: true,
      onClose: () => {
        this.closeShareSheet();
      },
      onChanged: () => {
      }
    })
  }

  @Builder
  /** 相册协作者 Sheet 内容 */
  AlbumCollaboratorsSheetContent() {
    if (this.collaborationTarget !== null) {
      AlbumCollaboratorsSheet({
        account: this.account,
        album: this.collaborationTarget,
        onClose: (): void => {
          this.closeAlbumCollaborators();
        },
        onChanged: (): void => {
          this.onCollaboratorsChanged();
        }
      })
    }
  }

  @Builder
  /** 单一 Sheet 内容分发 */
  AlbumsSheet() {
    if (this.albumsSheetKind === 'filter') {
      this.AlbumFilterSheet()
    } else if (this.albumsSheetKind === 'picker') {
      this.AlbumPhotoPickerSheet()
    } else if (this.albumsSheetKind === 'target') {
      this.AlbumTargetPickerSheet()
    } else if (this.albumsSheetKind === 'share') {
      this.AlbumShareSheet()
    } else if (this.albumsSheetKind === 'collaborators') {
      this.AlbumCollaboratorsSheetContent()
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (this.searchActive && this.currentAlbum === null) {
          SearchTitleBar({
            query: $query,
            inputId: 'albums_search_input',
            placeholder: Strings.text($r('app.string.album_search').id),
            onCancel: (): void => {
              this.clearSearch();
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
        } else if (this.loading && this.albums.length === 0) {
          Column() {
            LoadingState({ message: $r('app.string.loading_albums') })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0 && this.albums.length === 0) {
          Column() {
            ErrorState({
              message: this.errorText,
              onRetry: () => {
                PreviewService.resetFailures(this.account);
                this.loadAlbums(true);
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.searchSubmitted && this.filteredAlbums().length === 0) {
          Column() {
            EmptyState({
              title: $r('app.string.empty_search_albums'),
              subtitle: $r('app.string.empty_search_hint'),
              icon: $r('app.media.ic_album'),
              useSymbol: true
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.albums.length === 0) {
          Column() {
            EmptyState({
              title: $r('app.string.empty_albums'),
              subtitle: $r('app.string.empty_albums_hint'),
              icon: $r('app.media.ic_album')
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Refresh({ refreshing: this.refreshing }) {
            if (this.albumLayout === 'list') {
              List({ space: 2 }) {
                ForEach(this.visibleAlbums(), (album: PhotoAlbum) => {
                  ListItem() {
                    this.AlbumListRow(album)
                  }
                }, (album: PhotoAlbum): string => album.href)
              }
              .width('100%')
              .height('100%')
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .contentEndOffset(this.bottomInset + ALBUM_FAB_CLEARANCE)
              .scrollBar(scrollBarState(this.windowWidth))
              .edgeEffect(EdgeEffect.Spring)
              .cachedCount(6)
              .onDidScroll(() => {
                this.setFabVisible(false);
              })
              .onScrollStop(() => {
                this.setFabVisible(true);
              })
            } else {
              Grid() {
                ForEach(this.visibleAlbums(), (album: PhotoAlbum) => {
                  GridItem() {
                    this.AlbumCard(album)
                  }
                }, (album: PhotoAlbum): string => album.href)
              }
              .columnsTemplate(this.albumColumns())
              .columnsGap(8)
              .rowsGap(8)
              .width('100%')
              .height('100%')
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .contentEndOffset(this.bottomInset + ALBUM_FAB_CLEARANCE)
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
            PreviewService.resetFailures(this.account);
            this.loadAlbums(true);
          })
          .layoutWeight(1)
        }
      }
      .width('100%')
      .height('100%')

      if (this.currentAlbum !== null) {
        Column() {
          this.AlbumDetailHeader()
          if (this.searchActive && !this.searchSubmitted) {
            Blank()
              .width('100%')
              .layoutWeight(1)
          } else if (this.albumLoading && this.photos.length === 0) {
            Column() {
              LoadingState({ message: $r('app.string.loading_photos') })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else if (this.albumError.length > 0 && this.photos.length === 0) {
            Column() {
              ErrorState({
                message: this.albumError,
                onRetry: () => {
                  PreviewService.resetFailures(this.account);
                  if (this.currentAlbum !== null) {
                    this.loadPhotos(this.currentAlbum);
                  }
                }
              })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else if (this.searchSubmitted && this.visiblePhotos().length === 0) {
            Column() {
              EmptyState({
                title: $r('app.string.empty_album_photos_filtered'),
                subtitle: $r('app.string.empty_search_hint'),
                icon: $r('app.media.ic_photo'),
                useSymbol: true,
                actionText: this.hasActivePhotoFilter() ? $r('app.string.action_clear_filter') : '',
                onAction: (): void => {
                  if (this.hasActivePhotoFilter()) {
                    this.clearPhotoFilters();
                  }
                }
              })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else if (this.visiblePhotos().length === 0) {
            Column() {
              EmptyState({
                title: this.photos.length === 0
                  ? $r('app.string.empty_album_photos') : $r('app.string.empty_album_photos_filtered'),
                subtitle: this.photos.length === 0
                  ? $r('app.string.empty_album_photos_hint')
                  : $r('app.string.empty_album_photos_filtered_hint'),
                icon: $r('app.media.ic_photo'),
                actionText: this.photos.length === 0
                  ? ''
                  : $r('app.string.action_clear_filter'),
                onAction: () => {
                  if (this.photos.length > 0) {
                    this.clearPhotoFilters();
                  }
                }
              })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            this.PhotoGrid()
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor(AppTheme.sheet)

      }

      if (this.currentAlbum === null && !this.searchActive && !this.selecting) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          this.AlbumListFab()
        }
        .width('100%')
        .height('100%')
        .padding({ right: ALBUM_FAB_MARGIN, bottom: this.bottomInset + ALBUM_FAB_MARGIN })
        .hitTestBehavior(HitTestMode.Transparent)
        .zIndex(2)
      } else if (this.currentAlbum !== null && !this.selecting && !this.searchActive) {
        Stack({ alignContent: Alignment.BottomEnd }) {
          this.AlbumDetailFab()
        }
        .width('100%')
        .height('100%')
        .padding({ right: ALBUM_FAB_MARGIN, bottom: this.bottomInset + ALBUM_FAB_MARGIN })
        .hitTestBehavior(HitTestMode.Transparent)
        .zIndex(2)
      }

      if (this.workingText.length > 0) {
        Stack({ alignContent: Alignment.Center }) {
          Column({ space: 10 }) {
            if (this.downloadPercent >= 0) {
              Progress({ value: this.downloadPercent, total: 100, type: ProgressType.Linear })
                .width(140)
                .height(4)
                .color(AppTheme.accent)
            } else {
              LoadingProgress()
                .width(30)
                .height(30)
                .color(AppTheme.accent)
            }
            Text(this.workingText)
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width(150)
              .textAlign(TextAlign.Center)
            if (this.downloadCanCancel) {
              Button($r('app.string.common_cancel'))
                .height(28)
                .fontSize(AppType.caption)
                .fontColor(AppTheme.accent)
                .backgroundColor(AppTheme.accentFaint)
                .borderRadius(14)
                .padding({ left: 14, right: 14 })
                .onClick(() => this.cancelDownload())
            }
          }
          .padding(20)
          .backgroundColor(AppTheme.surface)
          .borderRadius(16)
          .shadow(AppTheme.shadow)
        }
        .width('100%')
        .height('100%')
      }

      if (this.busy) {
        Column() {
          LoadingProgress()
            .width(34)
            .height(34)
            .color(Color.White)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(8, 20, 36, 0.18)')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBackground)
    .id('albums-root')
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onKeyEvent((event: KeyEvent) => this.handleAlbumsKey(event))
    .bindSheet($$this.albumsSheetVisible, this.AlbumsSheet, {
      preferType: SheetType.BOTTOM,
      detents: this.albumsSheetKind === 'filter' && this.albumFilterSheetKind === 'owner'
        ? [SheetSize.MEDIUM, SheetSize.LARGE] : [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.pageBackground,
      onDisappear: (): void => {
        this.albumsSheetVisible = false;
        this.albumsSheetKind = '';
        this.albumFilterSheetVisible = false;
        this.albumFilterSheetKind = '';
        this.showPicker = false;
        this.showAlbumTargetPicker = false;
        this.albumTargetMode = '';
        this.showShareSheet = false;
        this.shareFiles = [];
        this.showAlbumCollaborators = false;
        this.collaborationTarget = null;
        this.onModalChange(this.selecting);
        this.restoreRootFocus();
      }
    })
  }
}
