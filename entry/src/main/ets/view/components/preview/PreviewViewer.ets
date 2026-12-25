import { UiFeedback } from '../../../common/UiFeedback';
/**
 * 统一预览容器。
 * 单文件模式：图片、视频、音频、文档均只展示当前文件，不提供左右翻页。
 * 负责顶栏、标准操作（下载/共享）、淡入淡出转场、系统栏与常亮恢复。
 * 控件分两组：其他控件（返回/标题/四点菜单/旋转）与 小把手；
 * 小把手仅文档类显示，且与其它控件互斥；媒体类无小把手、默认沉浸全屏。
 */

import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { FileKind, formatBytes, formatDateTime } from '../../../common/Theme';
import { AppTheme, AppType } from '../../../common/Theme';
import { Strings } from '../../../common/Strings';
import { CloudAccount, CloudFile, CapabilityInfo, createEmptyAccount } from '../../../model/Models';
import { canShare } from '../../../common/FilePermissions';
import { CapabilityStore } from '../../../service/CapabilityStore';
import { FileSearchService } from '../../../service/FileSearchService';
import { AppearanceService } from '../../../service/AppearanceService';
import { AwakeMode, DisplaySettingsService } from '../../../service/DisplaySettingsService';
import { PreviewHintStore } from '../../../service/PreviewHintStore';
import { DownloadControl } from '../../../service/DownloadControl';
import {
  DownloadCallbacks,
  DownloadResult,
  DownloadService,
  DownloadStatus
} from '../../../service/DownloadService';
import { ShareSheet } from '../share/ShareSheet';
import { PreviewImagePage } from './PreviewImagePage';
import { PreviewVideoPage, PreviewAudioPage } from './PreviewMediaPage';
import { PreviewDocumentPage } from './PreviewDocumentPage';
import { PreviewTopControls } from './PreviewTopControls';
import { PreviewItem, PreviewItemSource, createEmptyPreviewItem } from './PreviewTypes';
import { setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';
import { PageMotion } from '../../../common/Motion';
import { albumPhotoDisplayName } from '../../../common/AlbumPhotoName';


/** 小把手与安全区之间的最小间距 */
const PREVIEW_HANDLE_MARGIN: number = 8;
/** 标题胶囊距安全区顶部的内边距，与 PreviewTopControls 保持一致 */
const PREVIEW_TITLE_PADDING_TOP: number = 8;
/** 标题胶囊高度，与 PreviewTopControls 保持一致 */
const PREVIEW_TITLE_CAPSULE_HEIGHT: number = 44;
/** 顶栏控件自动隐藏时长 */
const PREVIEW_CHROME_HIDE_MS: number = 2000;

/** 统一预览容器 */
@Component
export struct PreviewViewer {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop @Watch('onItemsChanged') items: PreviewItem[] = [];
  @Prop startIndex: number = 0;
  @Prop @Watch('onInsetsChanged') topInset: number = 0;
  @Prop @Watch('onInsetsChanged') bottomInset: number = 0;
  @Prop @Watch('onInsetsChanged') leftInset: number = 0;
  @Prop @Watch('onInsetsChanged') rightInset: number = 0;
  @StorageProp('windowWidth') @Watch('onViewportChanged') windowWidth: number = 360;
  @StorageProp('windowHeight') @Watch('onViewportChanged') windowHeight: number = 800;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  onClose: () => void = () => {};
  onCustomAction: (key: string, item: PreviewItem) => boolean = () => false;
  onIndexChange: (index: number) => void = () => {};
  onServerFailed: (item: PreviewItem) => void = () => {};
  /** 接近末尾时请求更多（分页列表） */
  onNeedMore: (index: number) => void = () => {};
  @State chromeVisible: boolean = true;
  /** 内容旋转角度：0 / 90 / 180 / 270 */
  @State rotationDegrees: number = 0;
  @State zoomed: boolean = false;
  @State dismissOffset: number = 0;
  /** 横滑跟手位移 */
  @State pageOffsetX: number = 0;
  /** 媒体页进度条拖动中：暂停翻页，避免误触 */
  @State previewScrubbing: boolean = false;
  @State sheetVisible: boolean = false;
  @State sheetMode: string = '';
  @State busy: boolean = false;
  @State sharingEnabled: boolean = true;
  @State reshareEnabled: boolean = true;
  @State itemPermissions: string = '';
  @State itemOwnerId: string = '';
  @State itemShareMount: boolean = false;
  @State itemMountType: string = '';
  @State itemEncrypted: boolean = false;
  @State busyText: string = '';
  @State downloadPercent: number = -1;
  @State downloadCanCancel: boolean = false;
  @State docHintVisible: boolean = false;
  @State viewerOpacity: number = 1;
  @State contentScale: number = 1;
  /** 标题区域小把手位置 */
  @State handleX: number = 0;
  @State handleY: number = 0;
  private handleStartX: number = 0;
  private handleStartY: number = 0;
  private handleInited: boolean = false;
  /** 上次视口是否为横向，用于方向翻转时重新居中 */
  private lastLandscape: boolean = false;
  /** 小把手尺寸 */
  private handleW: number = 64;
  private handleH: number = 20;
  /** 视频失败态：锁定顶栏常显 */
  @State contentErrorActive: boolean = false;
  @StorageLink('previewBackSeq') @Watch('onBackRequest') backSeq: number = 0;
  @StorageLink('previewCloseSeq') @Watch('onForceClose') forceCloseSeq: number = 0;
  private chromeTimer: number = -1;
  private docHintTimer: number = -1;
  private enterTimer: number = -1;
  private closeTimer: number = -1;
  private docHintChecking: boolean = false;
  private viewerActive: boolean = false;
  private closing: boolean = false;
  private downloadControl: DownloadControl | null = null;
  /** 当前预览索引（由 Swiper 驱动） */
  @State currentIndex: number = 0;
  private swiperController: SwiperController = new SwiperController();
  private previewSource: PreviewItemSource = new PreviewItemSource();
  /** 上次触发加载更多时的列表长度，避免重复请求 */
  private lastNeedMoreLength: number = -1;
  /** 记录各类预览页的失败状态，切页时据此恢复顶栏锁定 */
  private failedIds: Set<string> = new Set<string>();

  aboutToAppear(): void {
    this.viewerActive = true;
    this.rotationDegrees = 0;
    this.currentIndex = Math.max(0, Math.min(this.startIndex, Math.max(0, this.items.length - 1)));
    this.previewSource.setItems(this.items);
    AppStorage.setOrCreate<string>('previewActiveId', this.currentItem().id);
    AppStorage.setOrCreate<boolean>('previewOpen', true);
    this.applyPreviewWindow();
    if (!this.isMediaPreview()) {
      this.restoreHandlePosition();
      this.lastLandscape = this.windowWidth > this.windowHeight;
    }
    this.showChrome();
    this.playEnterTransition();
    this.loadSharingPolicy();
    this.enrichCurrentPermission();
    this.maybeRequestMore();
  }

  /** 权限缺失时补一次 depth-0 查询（活动预览等入口） */
  private async enrichCurrentPermission(): Promise<void> {
    const file: CloudFile = this.currentItem().file;
    this.itemPermissions = file.permissions;
    this.itemOwnerId = file.ownerId;
    this.itemShareMount = file.isShareMount;
    this.itemMountType = file.mountType;
    this.itemEncrypted = file.isEncrypted;
    if (this.currentItem().skipPermissionLookup) {
      return;
    }
    if (file.permissions.length > 0 && file.ownerId.length > 0) {
      return;
    }
    try {
      const result = await FileSearchService.lookupByPath(this.account, file.path);
      if (!this.viewerActive || this.currentItem().file.path !== file.path || result.file === null) {
        return;
      }
      if (result.file.permissions.length > 0) {
        this.itemPermissions = result.file.permissions;
      }
      if (result.file.ownerId.length > 0) {
        this.itemOwnerId = result.file.ownerId;
      }
      if (result.file.mountType.length > 0) {
        this.itemMountType = result.file.mountType;
      }
      this.itemShareMount = this.itemShareMount || result.file.isShareMount;
      if (result.file.isEncrypted) {
        this.itemEncrypted = true;
      }
    } catch (error) {
      // 查询失败时保持未知
    }
  }

  /** 读取共享能力并刷新预览菜单 */
  private async loadSharingPolicy(): Promise<void> {
    if (!this.account.loggedIn) {
      return;
    }
    try {
      const info: CapabilityInfo = await CapabilityStore.get(this.account);
      if (!this.viewerActive) {
        return;
      }
      this.sharingEnabled = info.sharingApi;
      this.reshareEnabled = info.resharing;
    } catch (error) {
      // 能力探测失败时保持默认可用
    }
  }

  /** 当前预览项是否允许共享 */
  private canShareCurrent(): boolean {
    if (this.currentItem().album !== undefined) {
      // 相册照片不是用户文件树中的可共享路径
      return false;
    }
    return canShare(this.itemOwnerId, this.itemPermissions, this.itemShareMount, this.itemMountType,
      this.account, this.sharingEnabled, this.reshareEnabled, this.itemEncrypted);
  }

  aboutToDisappear(): void {
    this.viewerActive = false;
    if (this.downloadControl !== null) {
      this.downloadControl.cancel();
    }
    this.clearChromeTimer();
    this.clearDocHint();
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.closeTimer >= 0) {
      clearTimeout(this.closeTimer);
      this.closeTimer = -1;
    }
    AppStorage.setOrCreate<boolean>('previewOpen', false);
    AppStorage.setOrCreate<string>('previewActiveId', '');
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
      this.restoreWindowBars(context);
      AppearanceService.restoreSystemBars(context);
      const mode: string = AppStorage.get<string>('keepScreenMode') ?? AwakeMode.Off;
      DisplaySettingsService.applyMode(context, mode);
    }
  }

  /** 整体淡入，内容轻微放大进入 */
  private playEnterTransition(): void {
    this.viewerOpacity = 0;
    this.contentScale = 0.96;
    this.enterTimer = setTimeout(() => {
      this.enterTimer = -1;
      if (!this.viewerActive) {
        return;
      }
      this.getUIContext().animateTo({ duration: PageMotion.fullScreenDuration(), curve: Curve.EaseOut }, () => {
        this.viewerOpacity = 1;
        this.contentScale = 1;
      });
    }, 0);
  }

  /** 除目录/快捷方式外均支持内容旋转，覆盖全部文档类 */
  private supportsRotation(): boolean {
    const kind: FileKind = this.currentKind();
    return kind !== FileKind.Folder && kind !== FileKind.Url;
  }

  /** 是否为媒体类预览（图片/视频/音频）：不显示小把手，默认沉浸全屏 */
  private isMediaPreview(): boolean {
    const kind: FileKind = this.currentKind();
    return kind === FileKind.Image || kind === FileKind.Video || kind === FileKind.Audio;
  }

  /** “其他控件”（返回/标题/四点菜单/旋转）是否显示 */
  private otherControlsVisible(): boolean {
    return this.chromeVisible;
  }

  /** 小把手是否显示：仅文档类且“其他控件”隐藏时，二者互斥；下载遮罩期间不显示 */
  private handleVisible(): boolean {
    return !this.otherControlsVisible() && !this.isMediaPreview() && !this.busy;
  }

  /** 是否为 90°/270° 旋转 */
  private quarterTurn(): boolean {
    return this.rotationDegrees === 90 || this.rotationDegrees === 270;
  }

  /** 旋转坐标系宽度：90°/270° 时与窗口高宽互换，旋转后正好铺满窗口 */
  private previewWidth(): number {
    return this.quarterTurn() ? this.windowHeight : this.windowWidth;
  }

  /** 旋转坐标系高度 */
  private previewHeight(): number {
    return this.quarterTurn() ? this.windowWidth : this.windowHeight;
  }

  /** 旋转后坐标系的顶边对应的物理安全区：90° 时顶边落在物理右侧 */
  private mappedTopInset(): number {
    if (this.rotationDegrees === 90) {
      return this.rightInset;
    }
    if (this.rotationDegrees === 180) {
      return this.bottomInset;
    }
    if (this.rotationDegrees === 270) {
      return this.leftInset;
    }
    return this.topInset;
  }

  /** 旋转坐标系右边对应的物理安全区 */
  private mappedRightInset(): number {
    if (this.rotationDegrees === 90) {
      return this.bottomInset;
    }
    if (this.rotationDegrees === 180) {
      return this.leftInset;
    }
    if (this.rotationDegrees === 270) {
      return this.topInset;
    }
    return this.rightInset;
  }

  /** 旋转坐标系底边对应的物理安全区 */
  private mappedBottomInset(): number {
    if (this.rotationDegrees === 90) {
      return this.leftInset;
    }
    if (this.rotationDegrees === 180) {
      return this.topInset;
    }
    if (this.rotationDegrees === 270) {
      return this.rightInset;
    }
    return this.bottomInset;
  }

  /** 旋转坐标系左边对应的物理安全区 */
  private mappedLeftInset(): number {
    if (this.rotationDegrees === 90) {
      return this.topInset;
    }
    if (this.rotationDegrees === 180) {
      return this.rightInset;
    }
    if (this.rotationDegrees === 270) {
      return this.bottomInset;
    }
    return this.leftInset;
  }

  /** 初始化小把手：落在标题区域正中，避开状态栏/挖孔/PC 窗口标题栏 */
  private initHandlePosition(): void {
    const insetTop: number = this.mappedTopInset();
    const insetLeft: number = this.mappedLeftInset();
    const insetRight: number = this.mappedRightInset();
    const centered: number = Math.round((this.previewWidth() - this.handleW) / 2);
    const minX: number = insetLeft + PREVIEW_HANDLE_MARGIN;
    const maxX: number = Math.max(minX,
      this.previewWidth() - insetRight - PREVIEW_HANDLE_MARGIN - this.handleW);
    this.handleX = Math.min(maxX, Math.max(minX, centered));
    // 默认落在标题胶囊下方、内容区上沿，避免压住 PDF/Office 自带顶部工具栏
    this.handleY = insetTop + PREVIEW_TITLE_PADDING_TOP + PREVIEW_TITLE_CAPSULE_HEIGHT +
      PREVIEW_HANDLE_MARGIN;
    this.handleInited = true;
    this.clampHandle();
  }

  /** 小把手 X 记忆键：按类型记忆，避免跨类型串位 */
  private handleXKey(): string {
    return `previewHandleX_${this.currentKind()}`;
  }

  /** 小把手 Y 记忆键：按类型记忆 */
  private handleYKey(): string {
    return `previewHandleY_${this.currentKind()}`;
  }

  /** 恢复上次拖拽位置；无记忆时回到标题区域 */
  private restoreHandlePosition(): void {
    const storedX: number | undefined = AppStorage.get<number>(this.handleXKey());
    const storedY: number | undefined = AppStorage.get<number>(this.handleYKey());
    if (storedX === undefined || storedY === undefined) {
      this.initHandlePosition();
      return;
    }
    this.handleX = storedX;
    this.handleY = storedY;
    this.handleInited = true;
    this.clampHandle();
  }

  /** 限制小把手在四边安全区内（含底部任务栏/导航指示器） */
  private clampHandle(): void {
    const minX: number = this.mappedLeftInset() + PREVIEW_HANDLE_MARGIN;
    const maxX: number = Math.max(minX,
      this.previewWidth() - this.mappedRightInset() - PREVIEW_HANDLE_MARGIN - this.handleW);
    const minY: number = this.mappedTopInset() + 4;
    const maxY: number = Math.max(minY,
      this.previewHeight() - this.mappedBottomInset() - PREVIEW_HANDLE_MARGIN - this.handleH);
    this.handleX = Math.min(maxX, Math.max(minX, this.handleX));
    this.handleY = Math.min(maxY, Math.max(minY, this.handleY));
  }

  /** 窗口尺寸变化：方向翻转时重新居中，其余情况夹取小把手 */
  private onViewportChanged(): void {
    if (this.isMediaPreview()) {
      return;
    }
    if (!this.handleInited) {
      this.initHandlePosition();
      this.lastLandscape = this.windowWidth > this.windowHeight;
      return;
    }
    const landscape: boolean = this.windowWidth > this.windowHeight;
    if (landscape !== this.lastLandscape) {
      this.lastLandscape = landscape;
      this.initHandlePosition();
      return;
    }
    this.clampHandle();
  }

  /** 安全区变化：已初始化时只夹取，避免把手来回跳动 */
  private onInsetsChanged(): void {
    if (this.isMediaPreview()) {
      return;
    }
    if (!this.handleInited) {
      this.initHandlePosition();
      return;
    }
    this.clampHandle();
  }

  /** 当前账号服务器协议：http/https，用于校验在线文档跳转 */
  private serverScheme(): string {
    const lower: string = this.account.serverUrl.toLowerCase();
    if (lower.startsWith('https://')) {
      return 'https';
    }
    if (lower.startsWith('http://')) {
      return 'http';
    }
    return '';
  }

  /** 内容原地旋转 90°：画面与全部控件作为整体一起旋转 */
  private rotateContent(): void {
    this.rotationDegrees = (this.rotationDegrees + 90) % 360;
    this.dismissOffset = 0;
    // 文档类保留用户拖拽位置，仅在旋转后的坐标系内夹取
    if (this.handleInited && !this.isMediaPreview()) {
      this.clampHandle();
    }
    this.showChrome();
  }

  /** 恢复系统栏；屏幕方向统一由 ability 的 auto_rotation_restricted 策略管理 */
  private restoreWindowBars(context: common.Context): void {
    window.getLastWindow(context).then((win: window.Window) => {
      const names: Array<'status' | 'navigation'> = ['status', 'navigation'];
      win.setWindowSystemBarEnable(names).catch(() => {
      });
    }).catch(() => {
    });
  }

  /** 设置预览态系统栏与屏幕常亮；方向由 ability 的 auto_rotation_restricted 策略统一管理 */
  private applyPreviewWindow(): void {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    const contentColor: string = this.isDarkMode ? '#FFFFFFFF' : '#FF000000';
    window.getLastWindow(context).then((win: window.Window) => {
      // 预览可能在异步获取窗口期间已关闭：跳过迟到的常亮设置，避免覆盖关闭时的恢复
      if (!this.viewerActive) {
        return;
      }
      win.setWindowSystemBarEnable([]).catch(() => {
      });
      win.setWindowSystemBarProperties({
        statusBarContentColor: contentColor,
        navigationBarContentColor: contentColor
      }).catch(() => {
      });
      win.setWindowKeepScreenOn(true).catch(() => {
      });
    }).catch(() => {
    });
  }

  /** 当前预览项 */
  private currentItem(): PreviewItem {
    if (this.items.length === 0) {
      return createEmptyPreviewItem();
    }
    if (this.currentIndex < 0 || this.currentIndex >= this.items.length) {
      return this.items[0];
    }
    return this.items[this.currentIndex];
  }

  /** 列表增量更新：追加时用 onDataAdd 保持当前位置；整体替换时 reload */
  private onItemsChanged(): void {
    const current: number = this.previewSource.totalCount();
    if (this.items.length > current) {
      const more: PreviewItem[] = [];
      for (let index = current; index < this.items.length; index++) {
        more.push(this.items[index]);
      }
      this.previewSource.appendItems(more);
    } else if (this.items.length < current) {
      this.previewSource.setItems(this.items);
    } else if (current > 0) {
      // 同长度替换：全量 id 比对，任一不同则整体替换，避免显示旧项
      let changed: boolean = false;
      for (let index = 0; index < current; index++) {
        if (this.previewSource.getData(index).id !== this.items[index].id) {
          changed = true;
          break;
        }
      }
      if (changed) {
        this.previewSource.setItems(this.items);
      }
    }
    if (this.currentIndex >= this.items.length) {
      const clamped: number = Math.max(0, this.items.length - 1);
      const changedIndex: boolean = clamped !== this.currentIndex;
      this.currentIndex = clamped;
      if (changedIndex) {
        AppStorage.setOrCreate<string>('previewActiveId', this.currentItem().id);
        this.onIndexChange(this.currentIndex);
      }
    }
  }

  /** 接近末尾时请求更多（每次列表增长最多触发一次） */
  private maybeRequestMore(): void {
    if (this.items.length === 0) {
      return;
    }
    if (this.currentIndex < this.items.length - 2) {
      return;
    }
    if (this.lastNeedMoreLength === this.items.length) {
      return;
    }
    this.lastNeedMoreLength = this.items.length;
    this.onNeedMore(this.currentIndex);
  }

  /** Swiper 切页：同步索引、激活态与各页状态 */
  private onPageChanged(index: number): void {
    if (index === this.currentIndex) {
      return;
    }
    this.currentIndex = index;
    this.rotationDegrees = 0;
    this.zoomed = false;
    this.dismissOffset = 0;
    this.pageOffsetX = 0;
    this.previewScrubbing = false;
    this.onContentFailedChanged(this.failedIds.has(this.currentItem().id));
    AppStorage.setOrCreate<string>('previewActiveId', this.currentItem().id);
    this.onIndexChange(index);
    this.enrichCurrentPermission();
    this.maybeRequestMore();
  }

  /** 是否可翻到下一项 */
  private canPageNext(): boolean {
    return this.currentIndex < this.items.length - 1;
  }

  /** 是否可翻到上一项 */
  private canPagePrev(): boolean {
    return this.currentIndex > 0;
  }

  /** 是否允许横向翻页手势 */
  private canSwipePage(): boolean {
    return !(this.quarterTurn() || this.zoomed || this.previewScrubbing || this.busy ||
      this.sheetVisible || this.closing || !this.viewerActive);
  }

  /** 横滑跟手：内容随手水平位移，边界做阻尼 */
  private onPageSwipeUpdate(offsetX: number): void {
    if (!this.canSwipePage()) {
      this.pageOffsetX = 0;
      return;
    }
    const atStartBoundary: boolean = offsetX > 0 && !this.canPagePrev();
    const atEndBoundary: boolean = offsetX < 0 && !this.canPageNext();
    const damped: boolean = atStartBoundary || atEndBoundary;
    this.pageOffsetX = offsetX * (damped ? 0.25 : 0.9);
  }

  /** 父级横向滑动结束：松手提交翻页或回弹 */
  private onPageSwipeEnd(offsetX: number, velocityX: number): void {
    if (!this.canSwipePage()) {
      this.pageOffsetX = 0;
      return;
    }
    const threshold: number = Math.min(160, this.previewWidth() * 0.18);
    const goNext: boolean = (offsetX < -threshold || velocityX < -600) && this.canPageNext();
    const goPrev: boolean = (offsetX > threshold || velocityX > 600) && this.canPagePrev();
    this.getUIContext().animateTo({ duration: 140, curve: Curve.EaseOut }, () => {
      this.pageOffsetX = 0;
    });
    if (goNext) {
      this.swiperController.showNext();
    } else if (goPrev) {
      this.swiperController.showPrevious();
    }
  }

  /** 当前类型 */
  private currentKind(): FileKind {
    return this.currentItem().kind;
  }

  /** 标题第二行：大小 · 日期 */
  private titleMetaText(): string {
    const item: PreviewItem = this.currentItem();
    const parts: string[] = [];
    if (item.file.size > 0) {
      parts.push(formatBytes(item.file.size));
    }
    if (item.file.modifiedAt > 0) {
      parts.push(formatDateTime(item.file.modifiedAt));
    }
    return parts.join(' · ');
  }

  /** 预览底部安全区（纯系统安全区，不含主界面 Tab） */
  private safeBottom(): number {
    return Math.max(0, this.mappedBottomInset());
  }

  /** 预览底栏安全区 */
  private previewBottomInset(): number {
    return this.safeBottom();
  }

  /** 显示顶栏并启动 3 秒自动隐藏 */
  private showChrome(): void {
    if (this.closing) {
      return;
    }
    this.clearDocHint();
    this.chromeVisible = true;
    this.scheduleChromeHide();
  }

  /** 显示/隐藏顶栏 */
  private toggleChrome(): void {
    if (this.chromeVisible) {
      this.chromeVisible = false;
      this.clearChromeTimer();
      this.clearDocHint();
      return;
    }
    this.showChrome();
  }

  /** 2 秒后隐藏顶栏 */
  private scheduleChromeHide(): void {
    this.clearChromeTimer();
    if (this.contentErrorActive) {
      return;
    }
    if (this.sheetVisible) {
      return;
    }
    // 下载/处理中保持顶栏常显，确保返回按钮可点
    if (this.busy) {
      return;
    }
    this.chromeTimer = setTimeout(() => {
      this.chromeTimer = -1;
      if (!this.sheetVisible) {
        this.chromeVisible = false;
        this.maybeShowDocHint();
      }
    }, PREVIEW_CHROME_HIDE_MS);
  }

  /** 清理顶栏定时器 */
  private clearChromeTimer(): void {
    if (this.chromeTimer >= 0) {
      clearTimeout(this.chromeTimer);
      this.chromeTimer = -1;
    }
  }

  /** 内容预览失败态：锁定顶栏常显 */
  private onContentFailedChanged(failed: boolean): void {
    this.contentErrorActive = failed;
    if (failed) {
      this.clearChromeTimer();
      this.chromeVisible = true;
    } else {
      this.scheduleChromeHide();
    }
  }

  /** 预览页失败状态上报：记录所有页，仅当前页影响顶栏 */
  private onPageFailed(itemId: string, failed: boolean): void {
    if (failed) {
      this.failedIds.add(itemId);
    } else {
      this.failedIds.delete(itemId);
    }
    if (itemId === this.currentItem().id) {
      this.onContentFailedChanged(failed);
    }
  }

  /** 首次隐藏顶栏时展示一次性提示 */
  private maybeShowDocHint(): void {
    if (this.chromeVisible || this.docHintChecking) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    this.docHintChecking = true;
    PreviewHintStore.shouldShowDocTop(context).then((show: boolean) => {
      this.docHintChecking = false;
      if (!show || !this.viewerActive || this.chromeVisible) {
        return;
      }
      this.docHintVisible = true;
      PreviewHintStore.markDocTopShown(context);
      this.clearDocHintTimer();
      this.docHintTimer = setTimeout(() => {
        this.docHintTimer = -1;
        this.docHintVisible = false;
      }, 1500);
    }).catch(() => {
      this.docHintChecking = false;
    });
  }

  /** 清理文档提示 */
  private clearDocHint(): void {
    this.docHintVisible = false;
    this.clearDocHintTimer();
  }

  /** 清理文档提示定时器 */
  private clearDocHintTimer(): void {
    if (this.docHintTimer >= 0) {
      clearTimeout(this.docHintTimer);
      this.docHintTimer = -1;
    }
  }

  /** 系统返回：先关共享面板，否则直接退出预览 */
  private onBackRequest(): void {
    if (this.closing) {
      return;
    }
    if (this.sheetVisible) {
      this.sheetVisible = false;
      this.sheetMode = '';
      this.showChrome();
      return;
    }
    this.close();
  }

  /** 切换账号/Tab 等场景强制关闭 */
  private onForceClose(): void {
    this.close();
  }

  /** 关闭预览：整体淡出后通知宿主 */
  private close(): void {
    if (this.closing) {
      return;
    }
    this.closing = true;
    this.clearChromeTimer();
    this.clearDocHint();
    this.contentErrorActive = false;
    if (this.downloadControl !== null) {
      this.downloadControl.cancel();
    }
    const duration: number = PageMotion.fullScreenDuration();
    this.getUIContext().animateTo({ duration: duration, curve: Curve.EaseIn }, () => {
      this.viewerOpacity = 0;
      this.contentScale = 0.96;
      this.dismissOffset = 0;
    });
    this.closeTimer = setTimeout(() => {
      this.closeTimer = -1;
    AppStorage.setOrCreate<boolean>('previewOpen', false);
    AppStorage.setOrCreate<string>('previewActiveId', '');
      this.onClose();
    }, duration);
  }

  /** 下载当前文件 */
  private async downloadCurrent(): Promise<void> {
    if (this.busy) {
      return;
    }
    const item: PreviewItem = this.currentItem();
    const file = item.file;
    if (file.path.length === 0) {
      this.toast(Strings.text($r('app.string.preview_cannot_download').id));
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const control: DownloadControl = new DownloadControl();
    this.downloadControl = control;
    this.busy = true;
    this.showChrome();
    this.busyText = Strings.text($r('app.string.label_choose_save').id);
    this.downloadPercent = -1;
    this.downloadCanCancel = false;
    const callbacks: DownloadCallbacks = new DownloadCallbacks();
    callbacks.onStage = (text: string): void => {
      if (this.downloadControl === control) {
        this.busyText = text;
        this.downloadCanCancel = true;
      }
    };
    callbacks.onProgress = (percent: number): void => {
      if (this.downloadControl === control) {
        this.downloadPercent = percent;
        this.busyText = Strings.text($r('app.string.preview_downloading_progress').id, [percent]) + '%';
        this.downloadCanCancel = true;
      }
    };
    try {
      const result: DownloadResult = await DownloadService.download(context, this.account,
        [item.album !== undefined
          ? DownloadService.albumPhotoItem(item.album, file)
          : DownloadService.fileItem(file)], control, callbacks);
      if (this.downloadControl !== control) {
        return;
      }
      if (result.status === DownloadStatus.Saved) {
        this.toast(Strings.text($r('app.string.toast_saved_local').id));
      } else if (result.status === DownloadStatus.Canceled) {
        this.toast(Strings.text($r('app.string.toast_download_cancelled').id));
      } else {
        this.toast(result.message.length > 0
        ? result.message : Strings.text($r('app.string.error_download').id));
      }
    } finally {
      if (this.downloadControl === control) {
        this.downloadControl = null;
        this.busy = false;
        this.busyText = '';
        this.downloadPercent = -1;
        this.downloadCanCancel = false;
        this.showChrome();
      }
    }
  }

  /** 取消当前下载 */
  private cancelDownload(): void {
    if (this.downloadControl === null) {
      return;
    }
    this.downloadCanCancel = false;
    this.busyText = Strings.text($r('app.string.label_cancelling').id);
    this.downloadControl.cancel();
  }

  /** 处理标准操作 */
  private handleAction(key: string): void {
    const item: PreviewItem = this.currentItem();
    if (this.onCustomAction(key, item)) {
      return;
    }
    if (key === 'share') {
      if (!this.canShareCurrent()) {
        return;
      }
      this.clearChromeTimer();
      this.sheetMode = 'share';
      this.sheetVisible = true;
    } else if (key === 'download') {
      this.downloadCurrent();
    }
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 共享半模态 */
  @Builder
  SheetContent() {
    ShareSheet({
      account: this.account,
      files: [this.currentItem().file],
      embedded: true,
      onClose: () => {
        this.sheetVisible = false;
      },
      onChanged: () => {}
    })
  }

  /** 胶囊内单个工具按钮 */
  @Builder
  PreviewToolButton(icon: Resource, active: boolean, label: string, action: () => void) {
    Stack() {
      SymbolGlyph(icon)
        .fontSize(AppType.titleMd)
        .fontColor([AppTheme.previewChromeText])
    }
    .width(38)
    .height(38)
    .borderRadius(19)
    .backgroundColor(active ? 'rgba(255, 255, 255, 0.16)' : Color.Transparent)
    .border({ width: 2, color: Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.previewChromeText })
      }
    })
    .accessibilityText(label)
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        action();
        return true;
      }
      return false;
    })
    .onClick(action)
  }

  /** 右下角旋转胶囊 */
  @Builder
  PreviewToolCapsule() {
    if (this.otherControlsVisible() && this.supportsRotation()) {
      Row({ space: 2 }) {
        this.PreviewToolButton(
          $r('sys.symbol.screen_rotation'),
          false,
          Strings.text($r('app.string.preview_rotate').id),
          (): void => this.rotateContent()
        )
      }
      .padding(4)
      .borderRadius(23)
      .backgroundColor(AppTheme.previewChromeBackground)
      .position({
        x: this.capsuleLeft(),
        y: this.capsuleTop()
      })
      .zIndex(30)
      .transition(TransitionEffect.OPACITY.animation({ duration: 150, curve: Curve.EaseOut }))
    }
  }

  /** 旋转胶囊水平位置：贴右并限制在左右安全区内 */
  private capsuleLeft(): number {
    const minLeft: number = this.mappedLeftInset() + 16;
    const rightAligned: number = this.previewWidth() - this.mappedRightInset() - 16 - 46;
    return Math.max(minLeft, rightAligned);
  }

  /** 旋转胶囊纵向位置：避让顶栏与底部播放面板/系统栏 */
  private capsuleTop(): number {
    const minTop: number = this.mappedTopInset() + 64;
    const maxTop: number = Math.max(minTop, this.previewHeight() - this.safeBottom() - 16 - 46);
    const preferred: number = this.previewHeight() - this.safeBottom() - 16 - 46 - 104;
    return Math.min(maxTop, Math.max(minTop, preferred));
  }

  /** 处理下滑关闭（旋转态禁用：本地 offsetY 会映射成物理横向位移） */
  private onDismissUpdate(offset: number): void {
    if (this.zoomed || this.quarterTurn()) {
      return;
    }
    this.dismissOffset = Math.max(0, offset);
  }

  /** 处理下滑结束 */
  private onDismissEnd(velocity: number): void {
    if (this.quarterTurn()) {
      this.dismissOffset = 0;
      return;
    }
    if (this.dismissOffset > 120 || velocity > 800) {
      this.close();
      return;
    }
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
      this.dismissOffset = 0;
    });
  }

  /** 单个预览页（按类型分派）；邻页复用，激活态由 previewActiveId 驱动 */
  @Builder
  PreviewPage(item: PreviewItem) {
    if (item.kind === FileKind.Image) {
      PreviewImagePage({
        account: this.account,
        item: item,
        active: true,
        rotation: 0,
        onToggleChrome: (): void => {
          this.toggleChrome();
        },
        onZoomChange: (isZoomed: boolean): void => {
          if (item.id === this.currentItem().id) {
            this.zoomed = isZoomed;
          }
        },
        onDismissUpdate: (offset: number): void => {
          if (item.id === this.currentItem().id) {
            this.onDismissUpdate(offset);
          }
        },
        onDismissEnd: (velocity: number): void => {
          if (item.id === this.currentItem().id) {
            this.onDismissEnd(velocity);
          }
        },
        onContentFailed: (failed: boolean): void => {
          this.onPageFailed(item.id, failed);
        },
        onRevealChrome: (): void => this.showChrome()
      })
    } else if (item.kind === FileKind.Video) {
      PreviewVideoPage({
        account: this.account,
        item: item,
        bottomInset: this.previewBottomInset(),
        leftInset: this.mappedLeftInset(),
        rightInset: this.mappedRightInset(),
        fullscreen: true,
        chromeVisible: this.chromeVisible,
        active: true,
        rotation: 0,
        onToggleChrome: (): void => {
          this.toggleChrome();
        },
        onScrubState: (scrubbing: boolean): void => {
          this.previewScrubbing = scrubbing;
        },
        onContentFailed: (failed: boolean): void => {
          this.onPageFailed(item.id, failed);
        },
        onRevealChrome: (): void => this.showChrome()
      })
    } else if (item.kind === FileKind.Audio) {
      PreviewAudioPage({
        account: this.account,
        item: item,
        bottomInset: this.previewBottomInset(),
        leftInset: this.mappedLeftInset(),
        rightInset: this.mappedRightInset(),
        fullscreen: false,
        chromeVisible: this.chromeVisible,
        active: true,
        rotation: 0,
        onToggleChrome: (): void => {
          this.toggleChrome();
        },
        onScrubState: (scrubbing: boolean): void => {
          this.previewScrubbing = scrubbing;
        },
        onContentFailed: (failed: boolean): void => {
          this.onPageFailed(item.id, failed);
        },
        onRevealChrome: (): void => this.showChrome()
      })
    } else {
      PreviewDocumentPage({
        item: item,
        topInset: this.mappedTopInset(),
        bottomInset: this.previewBottomInset(),
        leftInset: this.mappedLeftInset(),
        rightInset: this.mappedRightInset(),
        rotation: 0,
        expectedScheme: this.serverScheme(),
        onServerFailed: (): void => {
          this.onServerFailed(item);
        },
        onContentFailed: (failed: boolean): void => {
          this.onPageFailed(item.id, failed);
        },
        onRevealChrome: (): void => this.showChrome()
      })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Bottom }) {
      Stack() {
        Column() {
          Swiper(this.swiperController) {
            LazyForEach(this.previewSource, (item: PreviewItem) => {
              this.PreviewPage(item)
            }, (item: PreviewItem): string => item.id)
          }
          .index(this.currentIndex)
          .loop(false)
          .indicator(false)
          .cachedCount(1)
          .duration(200)
          .disableSwipe(true)
          .width('100%')
          .height('100%')
          .onChange((index: number): void => {
            this.onPageChanged(index);
          })
        }
        .width('100%')
        .height('100%')
        .translate({ x: this.pageOffsetX, y: this.dismissOffset })
        .opacity(Math.max(0.35, 1 - this.dismissOffset / 600))
        .gesture(
          PanGesture({ fingers: 1, distance: 10, direction: PanDirection.Horizontal })
            .onActionUpdate((event: GestureEvent) => {
              this.onPageSwipeUpdate(event.offsetX);
            })
            .onActionEnd((event: GestureEvent) => {
              this.onPageSwipeEnd(event.offsetX, event.velocityX);
            })
        )
      }
      .width('100%')
      .height('100%')
      .scale({ x: this.contentScale, y: this.contentScale, centerX: '50%', centerY: '50%' })

      // 下载/处理中遮罩：置于控件之下，保证返回按钮仍可见可点
      if (this.busy) {
        Column({ space: 10 }) {
          if (this.downloadPercent >= 0) {
            Progress({ value: this.downloadPercent, total: 100, type: ProgressType.Linear })
              .width(180)
              .height(4)
              .color(Color.White)
          } else {
            LoadingProgress()
              .width(30)
              .height(30)
              .color(Color.White)
          }
          Text(this.busyText)
            .fontSize(AppType.captionLg)
            .fontColor(Color.White)
          if (this.downloadCanCancel) {
            Button($r('app.string.common_cancel'))
              .height(30)
              .fontSize(AppType.captionLg)
              .fontColor(Color.White)
              .backgroundColor('rgba(255, 255, 255, 0.18)')
              .borderRadius(15)
              .padding({ left: 16, right: 16 })
              .onClick(() => this.cancelDownload())
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(AppTheme.overlay)
      }

      // 小把手：仅文档类显示；与返回/标题/菜单/旋转等其它控件互斥
      if (this.handleVisible()) {
        Stack() {
          Column()
            .width(30)
            .height(4)
            .borderRadius(2)
            .backgroundColor('rgba(255, 255, 255, 0.7)')
        }
        .width(this.handleW)
        .height(this.handleH)
        .borderRadius(10)
        .backgroundColor('rgba(20, 20, 20, 0.35)')
        .position({ x: this.handleX, y: this.handleY })
        .zIndex(35)
        .accessibilityText($r('app.string.preview_toolbar_handle'))
        .responseRegion({ x: -16, y: -12, width: this.handleW + 32, height: this.handleH + 24 })
        .focusable(true)
        .transition(TransitionEffect.OPACITY.animation({ duration: 150, curve: Curve.EaseOut }))
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.showChrome();
            return true;
          }
          return false;
        })
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            PanGesture({ fingers: 1, distance: 4 })
              .onActionStart(() => {
                this.handleStartX = this.handleX;
                this.handleStartY = this.handleY;
              })
              .onActionUpdate((event: GestureEvent) => {
                this.handleX = this.handleStartX + event.offsetX;
                this.handleY = this.handleStartY + event.offsetY;
                this.clampHandle();
              })
              .onActionEnd(() => {
                this.clampHandle();
                AppStorage.setOrCreate<number>(this.handleXKey(), this.handleX);
                AppStorage.setOrCreate<number>(this.handleYKey(), this.handleY);
              }),
            TapGesture({ count: 1 })
              .onAction(() => {
                this.toggleChrome();
              })
          )
        )
      }

      if (this.chromeVisible) {
        Column() {
          PreviewTopControls({
            title: albumPhotoDisplayName(this.currentItem().file),
            meta: this.titleMetaText(),
            topInset: this.mappedTopInset(),
            leftInset: this.mappedLeftInset(),
            rightInset: this.mappedRightInset(),
            layoutWidth: this.previewWidth(),
            shareEnabled: this.canShareCurrent(),
            onBack: (): void => this.close(),
            onShare: (): void => this.handleAction('share'),
            onDownload: (): void => this.handleAction('download')
          })
        }
        .width('100%')
        .position({ x: 0, y: 0 })
        .zIndex(30)
        .transition(TransitionEffect.OPACITY.animation({ duration: 150, curve: Curve.EaseOut }))
      }

      this.PreviewToolCapsule()
    }
    .width(this.previewWidth())
    .height(this.previewHeight())
    .backgroundColor(AppTheme.previewBackground)
    .borderRadius(0)
    .shadow({ radius: 0, color: Color.Transparent })
    // 整层旋转：画面、顶栏、播放控件、旋转胶囊、小把手一起转
    .rotate({ angle: this.rotationDegrees, centerX: '50%', centerY: '50%' })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.previewBackground)
    .opacity(this.viewerOpacity)
    .focusable(true)
    .defaultFocus(true)
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
        this.close();
        return true;
      }
      return false;
    })
    .bindSheet($$this.sheetVisible, this.SheetContent, {
      preferType: SheetType.BOTTOM,
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.sheet,
      onDisappear: () => {
        this.sheetVisible = false;
        this.sheetMode = '';
        this.showChrome();
      }
    })
  }
}
