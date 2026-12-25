/**
 * 视频与音频预览页。
 * 视频使用 AVPlayer + XComponent(Surface) 渲染，音频使用 AVPlayer；
 * 远程音视频统一由 FFmpeg 完整转码后播放，本地缓存文件直接播放。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppTheme, AppType, formatBytes } from '../../../common/Theme';
import { CloudAccount, createEmptyAccount } from '../../../model/Models';
import { FfmpegBridge } from '../../../service/FfmpegBridge';
import { DavMediaLoader } from '../../../service/DavMediaLoader';
import { MediaBufferMath } from '../../../service/MediaBufferMath';
import { MediaDiagnostics } from '../../../service/MediaDiagnostics';
import { MediaNetworkPolicy } from '../../../service/MediaNetworkPolicy';
import { MediaPlaybackDiagnostics } from '../../../service/MediaPlaybackDiagnostics';
import {
  MediaPlaybackService,
  PlaybackSource,
  createEmptyPlaybackSource
} from '../../../service/MediaPlaybackService';
import { PlaybackProgressStore } from '../../../service/PlaybackProgressStore';
import { setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';
import { albumPhotoDisplayName } from '../../../common/AlbumPhotoName';

import { PreviewItem, createEmptyPreviewItem } from './PreviewTypes';
import { VideoSurfaceController } from './VideoSurfaceController';
import { MediaProgressBar } from './MediaProgressBar';
import { Strings } from '../../../common/Strings';

/** 预览底部控件与系统安全区之间的最小间距 */
const PREVIEW_BOTTOM_GAP: number = 16;
/** 底部进度条行高 */
const PREVIEW_PROGRESS_HEIGHT: number = 28;

  /** 时间格式化 */
function previewTimeText(ms: number): string {
  const total: number = Math.max(0, Math.floor(ms / 1000));
  const minutes: number = Math.floor(total / 60);
  const hours: number = Math.floor(minutes / 60);
  const seconds: number = total % 60;
  const mm: string = `${minutes % 60 < 10 ? '0' : ''}${minutes % 60}`;
  const ss: string = `${seconds < 10 ? '0' : ''}${seconds}`;
  return hours > 0 ? `${hours}:${mm}:${ss}` : `${minutes}:${ss}`;
}

  /** 视频预览页 */
@Component
export struct PreviewVideoPage {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop @Watch('onItemPropChanged') item: PreviewItem = createEmptyPreviewItem();
  @Prop bottomInset: number = 0;
  @Prop leftInset: number = 0;
  @Prop rightInset: number = 0;
  @Prop fullscreen: boolean = false;
  @Prop chromeVisible: boolean = true;
  @Prop @Watch('onActiveChanged') active: boolean = false;
  /** 内容旋转角度：0 / 90 / 180 / 270 */
  @Prop rotation: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageProp('windowHeight') windowHeight: number = 800;
  /** 当前预览激活项 id：仅当前项起播，避免 Swiper 邻页误播 */
  @StorageProp('previewActiveId') @Watch('onActiveIdChanged') activeId: string = '';
  onPlayingChange: (playing: boolean) => void = () => {};
  /** 进度条拖动状态：上报父级以暂停翻页手势 */
  onScrubState: (scrubbing: boolean) => void = () => {};
  onToggleChrome: () => void = () => {};
  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  onContentFailed: (failed: boolean) => void = () => {};
  /** 错误区点击：显示顶栏 */
  onRevealChrome: () => void = () => {};
  @State prepared: boolean = false;
  @State @Watch('onFailedChanged') failed: boolean = false;
  @State errorText: string = '';
  @State playing: boolean = false;
  @State controlsVisible: boolean = true;
  @State durationMs: number = 0;
  @State positionMs: number = 0;
  @State buffering: boolean = false;
  @State videoWidth: number = 0;
  @State videoHeight: number = 0;
  @State areaWidth: number = 0;
  @State areaHeight: number = 0;
  @State compatPreparing: boolean = false;
  @State compatProgress: number = 0;
  @State compatLabel: string = Strings.text($r('app.string.preview_loading').id);
  @State readyToPlay: boolean = false;
  @State rate: number = 1.0;
  private source: PlaybackSource = createEmptyPlaybackSource();
  private player: media.AVPlayer | null = null;
  private localFd: number = -1;
  private autoPlayOnPrepared: boolean = true;
  private surfaceController: VideoSurfaceController = new VideoSurfaceController();
  private surfaceId: string = '';
  private initialized: boolean = false;
  private sourceAttached: boolean = false;
  private prepareCalled: boolean = false;
  private scaleApplied: boolean = false;
  private upgrading: boolean = false;
  private previewJobId: string = '';
  private inactiveCancelTimer: number = -1;
  /** 失活后延时释放播放器，避免邻页长期占用资源 */
  private inactiveReleaseTimer: number = -1;
  private canceledForInactive: boolean = false;
  private prepareToken: number = 0;
  private fallbackAttempted: boolean = false;
  private fallbackResumeMs: number = 0;
  /** 已缓冲毫秒数（CACHED_DURATION） */
  @State bufferedMs: number = 0;
  /** 时长未知时的缓冲百分比（BUFFERING_PERCENT） */
  @State bufferedPercent: number = 0;

  private disposed: boolean = false;
  private started: boolean = false;
  private lastItemId: string = '';
  private giveUp: boolean = false;
  private hideTimer: number = -1;
  private scrubbing: boolean = false;
  private resumeApplied: boolean = false;
  private speedSteps: number[] = [0.5, 1.0, 1.25, 1.5, 2.0];
  private firstFrameSeen: boolean = false;
  private watchdogFallback: boolean = false;
  private firstFrameTimer: number = -1;
  private stallTimer: number = -1;
  private lastPositionMs: number = 0;
  private playStartedAt: number = 0;
  /** 缓冲看门狗定时器：缓冲超过阈值即软恢复或转码兜底 */
  private bufferingTimer: number = -1;
  private audioBufferExtends: number = 0;
  private audioFullTried: boolean = false;
  private audioProgressiveTimer: number = -1;
  private audioProgressiveProgress: number = -1;
  private audioProgressiveExtends: number = 0;
  /** 是否已做过一次 seek 软恢复 */
  private bufferingRecovered: boolean = false;
  /** 上次落盘的播放位置，用于节流写盘 */
  private lastProgressSavedMs: number = 0;
  /** 缓冲信息轮询节流/防重入 */
  private bufferPollAt: number = 0;
  private bufferPollBusy: boolean = false;
  /** 停滞判定：位置/下载速率/延长次数 */
  private lastStallPosition: number = 0;
  private lastDownloadRate: number = 0;
  private stallExtensions: number = 0;
  private remoteWatchdogExtends: number = 0;
  /** 网络错误后是否已尝试重建代理 */
  private proxyRetried: boolean = false;
  /** 当前网络是否非计费 + 检查节流 */
  private networkUnmetered: boolean = true;
  private netCheckAt: number = 0;
  /** 完整转码起点（原始时间轴）与播放器内时长 */
  private basePositionMs: number = 0;
  private playerDurationMs: number = 0;
  /** 码率/提示状态 */
  private mediaBitrateBps: number = 0;
  private lowRateCount: number = 0;
  private bandwidthWarned: boolean = false;
  private decodeWarned: boolean = false;
  private lastPositionChangeAt: number = 0;
  private healthPositionMs: number = 0;
  private stallTicks: number = 0;
  private progressiveProgress: number = -1;
  private progressiveExtends: number = 0;
  private profileMarked: boolean = false;

  aboutToAppear(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.lastItemId = this.item.id;
    this.surfaceController.onCreated = (surfaceId: string): void => {
      this.surfaceId = surfaceId;
      this.attachSurface();
    };
    this.surfaceController.onDestroyed = (surfaceId: string): void => {
      this.surfaceId = '';
    };
    if (this.isPageActive()) {
      this.begin();
    }
  }

  /** 本页是否为当前激活项 */
  private isPageActive(): boolean {
    return this.activeId.length > 0 && this.activeId === this.item.id;
  }

  /** 激活项切换（Swiper 翻页）：当前页起播，其余暂停并取消未完成转码 */
  private onActiveIdChanged(): void {
    if (!this.isPageActive()) {
      if (this.player !== null) {
        try {
          this.player.pause();
        } catch (error) {
          return;
        }
      }
      this.scheduleInactiveCancel();
      this.scheduleInactiveRelease();
      return;
    }
    this.clearInactiveCancel();
    this.clearInactiveRelease();
    if (this.failed) {
      // 失败项回访：自动重试一次（不自动播放）
      this.giveUp = false;
      this.failed = false;
      this.errorText = '';
      this.readyToPlay = false;
      if (this.source.mode.length > 0) {
        this.openPlayer(this.source, false);
      } else {
        this.begin();
      }
      return;
    }
    if (this.canceledForInactive && !this.compatPreparing && !this.prepared) {
      this.canceledForInactive = false;
      this.begin();
      return;
    }
    if (!this.prepared && !this.compatPreparing && this.player === null) {
      this.begin();
    }
  }

  /** item 变化（数据重建等）：仅 id 变化时重载，正常翻页复用不重载 */
  private onItemPropChanged(): void {
    if (this.lastItemId === this.item.id) {
      return;
    }
    this.lastItemId = this.item.id;
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    this.prepared = false;
    if (this.isPageActive()) {
      this.begin();
    }
  }

  /** 滑出当前页时暂停播放，避免后台声音 */
  private onActiveChanged(): void {
    this.onActiveIdChanged();
  }

  /** 滑出 1 秒后取消本页未完成转码 */
  private scheduleInactiveCancel(): void {
    this.clearInactiveCancel();
    if (!this.compatPreparing && this.previewJobId.length === 0) {
      return;
    }
    this.inactiveCancelTimer = setTimeout(() => {
      this.inactiveCancelTimer = -1;
      if (this.active || this.previewJobId.length === 0) {
        return;
      }
      const jobId: string = this.previewJobId;
      this.previewJobId = '';
      this.canceledForInactive = true;
      this.compatPreparing = false;
      FfmpegBridge.cancelJob(jobId);
      MediaDiagnostics.log('compat', `cancel inactive job=${jobId}`);
    }, 1000);
  }

  /** 清理滑出取消定时器 */
  private clearInactiveCancel(): void {
    if (this.inactiveCancelTimer >= 0) {
      clearTimeout(this.inactiveCancelTimer);
      this.inactiveCancelTimer = -1;
    }
  }

  /** 失活 2.5s 后释放播放器（保留 source，回来重新准备），避免邻页长期占用 */
  private scheduleInactiveRelease(): void {
    this.clearInactiveRelease();
    this.inactiveReleaseTimer = setTimeout(() => {
      this.inactiveReleaseTimer = -1;
      if (this.disposed || this.isPageActive()) {
        return;
      }
      this.releasePlayer();
      this.prepared = false;
      this.readyToPlay = false;
    }, 2500);
  }

  /** 清理失活释放定时器 */
  private clearInactiveRelease(): void {
    if (this.inactiveReleaseTimer >= 0) {
      clearTimeout(this.inactiveReleaseTimer);
      this.inactiveReleaseTimer = -1;
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.onScrubState(false);
    this.clearHideTimer();
    this.clearInactiveCancel();
    this.clearInactiveRelease();
    if (this.previewJobId.length > 0) {
      FfmpegBridge.cancelJob(this.previewJobId);
      MediaDiagnostics.log('compat', `cancel own job=${this.previewJobId}`);
      this.previewJobId = '';
    }
    this.saveProgress();
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
  }

  /** 解析源：本地直接播放；远程先走官方原生直连 */
  private async begin(): Promise<void> {
    if (this.giveUp) {
      return;
    }
    MediaPlaybackDiagnostics.reset();
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    this.fallbackAttempted = false;
    this.fullTranscodeTried = false;
    this.proxyRetried = false;
    this.fallbackResumeMs = 0;
    if (this.source.mode.length > 0) {
      MediaPlaybackService.release(this.source);
      this.source = createEmptyPlaybackSource();
    }
    const source: PlaybackSource = await MediaPlaybackService.resolve(this.account, this.item);
    if (this.disposed || token !== this.prepareToken) {
      return;
    }
    if (!this.isPageActive()) {
      MediaPlaybackService.release(source);
      return;
    }
    if (source.url.length === 0 && source.localPath.length === 0) {
      this.fail(Strings.text($r('app.string.preview_no_source').id));
      return;
    }
    if (source.localPath.length > 0) {
      this.source = source;
      this.openPlayer(source, false);
      return;
    }
    this.canceledForInactive = false;
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_loading').id);
    this.readyToPlay = false;
    this.previewJobId = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const proxy: PlaybackSource | null =
      await MediaPlaybackService.prepareAuto(this.account, this.item, context,
        (percent: number) => {
          this.updateLoadingProgress(percent);
        }, (jobId: string) => {
          this.previewJobId = jobId;
        });
    if (this.disposed || token !== this.prepareToken) {
      if (proxy !== null) {
        MediaPlaybackService.release(proxy);
      }
      return;
    }
    if (proxy === null) {
      this.compatPreparing = false;
      this.fallbackToTranscode();
      return;
    }
    this.compatPreparing = false;
    this.source = proxy;
    MediaDiagnostics.log('video', `auto source mode=${proxy.mode} url=${proxy.url.substring(0, 22)}`);
    if (MediaNetworkPolicy.shouldShowCellularNotice()) {
      this.getUIContext().getPromptAction().showToast({
        message: Strings.text($r('app.string.preview_cellular_buffer_limited').id),
        duration: 2500
      });
    }
    this.openPlayer(proxy, false);
  }

  /** 更新“正在加载”文案与进度 */
  private updateLoadingProgress(percent: number): void {
    const value: number = percent > 0 ? Math.min(100, Math.floor(percent)) : 0;
    this.compatProgress = value;
    this.compatLabel = value > 0
      ? Strings.text($r('app.string.preview_loading_progress').id, [value]) + '%' : Strings.text($r('app.string.preview_loading').id);
  }

  /** 仅本地文件播放保留看门狗；远程统一走转码 */
  private isDirectPlayback(): boolean {
    return this.source.mode === 'local';
  }

  /** 启动首帧/停滞看门狗 */
  private startPlaybackWatchdog(): void {
    this.clearPlaybackWatchdog();
    if (this.source.mode === 'direct') {
      this.startRemoteDirectWatchdog();
      return;
    }
    if (this.source.mode === 'progressive') {
      this.startProgressiveWatchdog();
      return;
    }
    if (!this.isDirectPlayback()) {
      return;
    }
    this.firstFrameSeen = this.videoWidth > 0 && this.videoHeight > 0;
    this.lastPositionMs = this.positionMs;
    this.firstFrameTimer = setTimeout(() => {
      this.firstFrameTimer = -1;
      if (this.disposed || this.failed || this.upgrading || this.compatPreparing ||
        !this.isDirectPlayback() || this.firstFrameSeen) {
        return;
      }
      if (this.buffering) {
        this.firstFrameTimer = setTimeout(() => this.startPlaybackWatchdog(), 1000);
        return;
      }
      this.fallbackFromDirect('first frame timeout, fallback transcode');
    }, 2500);
    this.stallTimer = setTimeout(() => this.checkStall(), 3000);
  }

  /** 远程直连有界首帧看门狗：超时自动转码兜底，避免卡死 */
  private startRemoteDirectWatchdog(): void {
    this.firstFrameSeen = this.videoWidth > 0 && this.videoHeight > 0;
    this.firstFrameTimer = setTimeout(() => this.checkRemoteFirstFrame(), 8000);
  }

  /** 首帧检查：缓冲中延长 5s，最多 3 次 */
  private checkRemoteFirstFrame(): void {
    this.firstFrameTimer = -1;
    if (this.disposed || this.failed || this.upgrading || this.compatPreparing ||
      this.source.mode !== 'direct' || this.firstFrameSeen || this.fallbackAttempted) {
      return;
    }
    if (this.buffering && this.remoteWatchdogExtends < 2) {
      this.remoteWatchdogExtends = this.remoteWatchdogExtends + 1;
      this.firstFrameTimer = setTimeout(() => this.checkRemoteFirstFrame(), 4000);
      return;
    }
    const delivery = MediaPlaybackService.proxyDelivery(this.source.jobId);
    if (delivery !== null && delivery.playerRangeRequests === 0) {
      MediaPlaybackDiagnostics.setNote('push: no range request');
      MediaDiagnostics.warn('video', 'no range request, fallback transcode');
      this.fallbackToTranscode();
      return;
    }
    if (delivery !== null && delivery.sentBytes > 0) {
      MediaPlaybackDiagnostics.setNote('push: sent but no first frame');
    }
    MediaDiagnostics.warn('video',
      `direct first frame timeout, fallback transcode pos=${this.positionMs}`);
    this.fallbackToTranscode();
  }

  /** 边转首帧/进度看门狗 */
  private startProgressiveWatchdog(): void {
    this.firstFrameTimer = setTimeout(() => this.checkProgressiveProgress(), 10000);
  }

  private checkProgressiveProgress(): void {
    this.firstFrameTimer = -1;
    if (this.disposed || this.failed || this.upgrading || this.compatPreparing ||
      this.source.mode !== 'progressive' || this.firstFrameSeen ||
      this.fullTranscodeTried) {
      return;
    }
    const progress: number = FfmpegBridge.progressOf(this.source.jobId);
    if (progress > this.progressiveProgress && this.progressiveExtends < 2) {
      this.progressiveProgress = progress;
      this.progressiveExtends = this.progressiveExtends + 1;
      this.firstFrameTimer = setTimeout(() => this.checkProgressiveProgress(), 5000);
      return;
    }
    MediaPlaybackDiagnostics.setNote('progressive: no first frame');
    MediaDiagnostics.warn('video', `progressive no first frame progress=${progress}`);
    this.fallbackToTranscode(true);
  }

  /** 播放停滞检查 */
  private checkStall(): void {
    this.stallTimer = -1;
    if (this.disposed || this.failed || this.upgrading || this.compatPreparing ||
      !this.playing || (this.source.mode !== 'direct' && this.source.mode !== 'local')) {
      return;
    }
    if (!this.buffering && this.positionMs <= this.lastPositionMs + 100) {
      this.stallTicks = this.stallTicks + 1;
      if (this.stallTicks >= 5 && this.bufferedMs - this.positionMs < 2000) {
        if (this.source.mode === 'local') {
          this.fallbackFromDirect(`stall fallback pos=${this.positionMs}`);
        } else {
          this.fallbackToTranscode();
        }
        return;
      }
    } else {
    this.stallTicks = 0;
    this.progressiveProgress = -1;
    this.progressiveExtends = 0;
    this.profileMarked = false;
    }
    this.lastPositionMs = this.positionMs;
    this.stallTimer = setTimeout(() => this.checkStall(), 1000);
  }

  /** 本地文件首帧/停滞异常时直接提示失败 */
  private fallbackFromDirect(reason: string): void {
    if (this.watchdogFallback || this.upgrading || this.compatPreparing ||
      this.failed || this.disposed) {
      return;
    }
    this.watchdogFallback = true;
    this.clearPlaybackWatchdog();
    MediaDiagnostics.warn('video', reason);
    this.fail(Strings.text($r('app.string.preview_cannot_play').id));
  }

  /** 清理看门狗 */
  private clearPlaybackWatchdog(): void {
    if (this.firstFrameTimer >= 0) {
      clearTimeout(this.firstFrameTimer);
      this.firstFrameTimer = -1;
    }
    if (this.stallTimer >= 0) {
      clearTimeout(this.stallTimer);
      this.stallTimer = -1;
    }
    this.clearBufferingWatchdog();
  }

  /** 启动缓冲看门狗：持续缓冲超过阈值即处理，避免永久卡在“正在缓冲” */
  private startBufferingWatchdog(timeoutMs: number): void {
    this.clearBufferingWatchdog();
    if (this.disposed) {
      return;
    }
    this.bufferingTimer = setTimeout(() => {
      this.bufferingTimer = -1;
      if (this.disposed || this.failed || this.upgrading || this.compatPreparing ||
        !this.buffering || !this.playing) {
        return;
      }
      this.onBufferingStalled();
    }, timeoutMs);
  }

  /** 清理缓冲看门狗 */
  private clearBufferingWatchdog(): void {
    if (this.bufferingTimer >= 0) {
      clearTimeout(this.bufferingTimer);
      this.bufferingTimer = -1;
    }
  }

  /** 缓冲超时处理：直连先 seek 软恢复，再不行转码兜底；其余来源直接兜底/失败 */
  private onBufferingStalled(): void {
    const mode: string = this.source.mode;
    MediaDiagnostics.warn('video',
      `buffering stalled mode=${mode} pos=${this.positionMs} recovered=${this.bufferingRecovered ? 1 : 0}`);
    if (mode === 'direct' && !this.bufferingRecovered) {
      this.bufferingRecovered = true;
      const player: media.AVPlayer | null = this.player;
      if (player !== null) {
        try {
          // 主动 seek 到当前位置，逼出一个新的 Range 请求，可打断僵死的连接
          player.seek(Math.max(0, this.positionMs - this.basePositionMs));
        } catch (error) {
          this.saveProgress();
          this.fallbackToTranscode();
          return;
        }
      }
      this.startBufferingWatchdog(5000);
      return;
    }
    if (mode === 'direct') {
      const advanced: boolean = this.positionMs > this.lastStallPosition + 200;
      const downloading: boolean = this.lastDownloadRate > 0;
      if ((advanced || downloading) && this.stallExtensions < 2) {
        this.stallExtensions = this.stallExtensions + 1;
        this.lastStallPosition = this.positionMs;
        this.startBufferingWatchdog(5000);
        return;
      }
      this.saveProgress();
      this.fallbackToTranscode();
      return;
    }
    if (mode === 'progressive') {
      this.saveProgress();
      this.fallbackToTranscode(true);
      return;
    }
    // 本地文件 / 转码产物持续缓冲属于异常文件，提示并可重试（重试会从断点继续）
    this.saveProgress();
    this.fail(Strings.text($r('app.string.preview_stalled').id));
  }

  /** 创建播放器并绑定数据源 */
  private async openPlayer(source: PlaybackSource, autoPlay: boolean): Promise<void> {
    if (this.disposed || !this.isPageActive()) {
      return;
    }
    MediaDiagnostics.log('video', `open mode=${source.mode} local=${source.localPath.length} size=${source.totalSize}`);
    MediaPlaybackDiagnostics.updateSource(source.mode,
      source.totalSize > 0 ? source.totalSize : this.item.file.size,
      source.mimeType, MediaNetworkPolicy.bufferSeconds(),
      MediaNetworkPolicy.playingWaterlineSeconds(),
      MediaNetworkPolicy.isUnmetered() ? 'Wi-Fi' : 'cellular');
    this.basePositionMs = source.startMs > 0 ? source.startMs : 0;
    this.playerDurationMs = 0;
    this.positionMs = this.basePositionMs;
    this.mediaBitrateBps = 0;
    this.lowRateCount = 0;
    this.bandwidthWarned = false;
    this.decodeWarned = false;
    this.lastPositionChangeAt = 0;
    this.healthPositionMs = this.basePositionMs;
    this.stallTicks = 0;
    this.autoPlayOnPrepared = autoPlay;
    this.readyToPlay = false;
    this.clearPlaybackWatchdog();
    this.firstFrameSeen = false;
    this.watchdogFallback = false;
    this.lastPositionMs = 0;
    this.playStartedAt = 0;
    this.bufferingRecovered = false;
    this.lastProgressSavedMs = 0;
    this.bufferedMs = 0;
    this.bufferedPercent = 0;
    this.bufferPollAt = 0;
    this.buffering = true;
    this.lastStallPosition = 0;
    this.lastDownloadRate = 0;
    this.stallExtensions = 0;
    this.remoteWatchdogExtends = 0;
    this.networkUnmetered = MediaNetworkPolicy.isUnmetered();
    this.netCheckAt = 0;
    this.resumeApplied = false;
    this.scaleApplied = false;
    this.releasePlayer();
    this.prepared = false;
    this.failed = false;
    this.errorText = '';
    this.initialized = false;
    this.sourceAttached = false;
    this.prepareCalled = false;
    this.scaleApplied = false;
    this.resumeApplied = false;
    this.positionMs = 0;
    this.durationMs = 0;
    this.buffering = true;
    try {
      const player: media.AVPlayer = await media.createAVPlayer();
      if (this.disposed) {
        player.release();
        return;
      }
      this.player = player;
      this.registerEvents(player);
      if (source.localPath.length > 0) {
        await this.attachLocalSource(player, source);
      } else if (source.mode === 'progressive') {
        await this.attachProgressiveSource(player, source);
      } else if (source.mode === 'direct' && source.url.length > 0) {
        await this.attachRemoteSource(player, source);
      } else {
        throw new Error('unsupported source');
      }
      this.sourceAttached = true;
      if (player.state === 'initialized') {
        this.initialized = true;
        this.tryPrepare(false);
      }
      setTimeout(() => {
        if (!this.disposed && !this.prepared) {
          this.tryPrepare(true);
        }
      }, 1500);
    } catch (error) {
      MediaDiagnostics.warn('player', `open failed ${error instanceof Error ? error.message : ''}`);
      if (source.mode === 'direct') {
        this.fallbackToTranscode();
        return;
      }
      this.fail(Strings.text($r('app.string.preview_cannot_open').id));
    }
  }

  /** 绑定远程代理源 */
  private async attachRemoteSource(player: media.AVPlayer, source: PlaybackSource): Promise<void> {
    const mediaSource: media.MediaSource | undefined =
      media.createMediaSourceWithUrl(source.url, source.headers);
    if (mediaSource === undefined) {
      throw new Error('createMediaSourceWithUrl failed');
    }
    await player.setMediaSource(mediaSource, this.playbackStrategy());
  }

  /** 绑定边转边播增长文件源（自定义 MediaSourceLoader，无长度语义） */
  private async attachProgressiveSource(player: media.AVPlayer,
    source: PlaybackSource): Promise<void> {
    const loader: DavMediaLoader | null = MediaPlaybackService.progressiveLoaderOf(source.jobId);
    if (loader === null) {
      throw new Error('progressive loader missing');
    }
    const headers: Record<string, string> = {};
    const mediaSource: media.MediaSource | undefined =
      media.createMediaSourceWithUrl('https://progressive.nxtcloud.local/media.mp4', headers);
    if (mediaSource === undefined) {
      throw new Error('createMediaSourceWithUrl failed');
    }
    mediaSource.setMediaResourceLoaderDelegate(loader);
    await player.setMediaSource(mediaSource, this.playbackStrategy());
  }

  /** 绑定本地文件源 */
  private async attachLocalSource(player: media.AVPlayer, source: PlaybackSource): Promise<void> {
    const file: fileIo.File = fileIo.openSync(source.localPath, fileIo.OpenMode.READ_ONLY);
    this.localFd = file.fd;
    const mediaSource: media.MediaSource | undefined = media.createMediaSourceWithFd({
      fd: file.fd,
      offset: 0,
      length: source.totalSize > 0 ? source.totalSize : undefined
    });
    if (mediaSource === undefined) {
      throw new Error('createMediaSourceWithFd failed');
    }
    await player.setMediaSource(mediaSource, this.playbackStrategy());
  }

  /** 播放策略（可指定缓冲秒数） */
  private strategyWithBuffer(bufferSeconds: number): media.PlaybackStrategy {
    const strategy: media.PlaybackStrategy = {
      preferredBufferDuration: bufferSeconds,
      preferredBufferDurationForPlaying: MediaNetworkPolicy.playingWaterlineSeconds(),
      showFirstFrameOnPrepare: true,
      thresholdForAutoQuickPlay: MediaNetworkPolicy.quickPlayThreshold()
    };
    return strategy;
  }

  /** 播放策略 */
  private playbackStrategy(): media.PlaybackStrategy {
    return this.strategyWithBuffer(MediaNetworkPolicy.bufferSeconds());
  }

  /** 注册 AVPlayer 事件 */
  private registerEvents(player: media.AVPlayer): void {
    player.on('stateChange', (state: media.AVPlayerState) => {
      MediaDiagnostics.log('video', `state=${state}`);
      if (state === 'initialized') {
        this.initialized = true;
        this.tryPrepare(false);
      } else if (state === 'prepared') {
        this.prepared = true;
        this.compatPreparing = false;
        this.buffering = false;
        this.playerDurationMs = player.duration;
        this.positionMs = this.basePositionMs;
        this.durationMs = this.basePositionMs + this.playerDurationMs;
        if (this.playerDurationMs > 0 && this.item.file.size > 0) {
          this.mediaBitrateBps = this.item.file.size * 8 * 1000 / this.playerDurationMs;
          if (this.source.mode === 'direct') {
            const readAhead: number = Math.max(8 * 1024 * 1024,
              Math.min(32 * 1024 * 1024, Math.floor(this.mediaBitrateBps)));
            MediaPlaybackService.setProxyReadAhead(this.source.jobId, readAhead);
            MediaPlaybackService.warmProxyTail(this.source.jobId);
            const targetBytes: number = 128 * 1024 * 1024;
            const maxBufferSec: number = MediaNetworkPolicy.bufferSeconds();
            const bufferSec: number = Math.max(Math.min(30, maxBufferSec),
              Math.min(maxBufferSec, Math.floor(targetBytes * 8 / this.mediaBitrateBps)));
            player.setPlaybackStrategy(this.strategyWithBuffer(bufferSec)).catch(() => {
            });
          }
        }
        MediaPlaybackDiagnostics.prepared(this.playerDurationMs, this.videoWidth, this.videoHeight);
        if (this.source.localPath.length > 0) {
          this.bufferedMs = this.playerDurationMs;
        }
        this.refreshBufferInfo();
        this.applyVideoScale(player);
        this.applyResume();
        if (this.autoPlayOnPrepared && this.isPageActive()) {
          this.playStartedAt = Date.now();
          player.play();
          this.startPlaybackWatchdog();
        } else {
          this.readyToPlay = true;
          this.controlsVisible = false;
        }
      } else if (state === 'playing') {
        this.playing = true;
        this.controlsVisible = true;
        this.buffering = false;
        this.bufferingRecovered = false;
        this.clearBufferingWatchdog();
        this.onPlayingChange(true);
        this.scheduleHide();
        if (this.firstFrameTimer < 0 && this.stallTimer < 0) {
          this.startPlaybackWatchdog();
        }
      } else if (state === 'paused') {
        this.playing = false;
        this.controlsVisible = true;
        this.clearHideTimer();
        this.clearPlaybackWatchdog();
        this.saveProgress();
        this.onPlayingChange(false);
      } else if (state === 'completed') {
        const endedAt: number = this.positionMs;
        this.playing = false;
        this.controlsVisible = true;
        this.clearPlaybackWatchdog();
        this.positionMs = this.durationMs;
        this.onPlayingChange(false);
        const elapsed: number = this.playStartedAt > 0 ? Date.now() - this.playStartedAt : 0;
        const earlyLimit: number = Math.min(2000, this.durationMs * 0.5);
        const endedEarly: boolean = this.durationMs <= 0 || !this.firstFrameSeen ||
          (this.durationMs > 3000 && endedAt < earlyLimit) ||
          (this.durationMs > 6000 && endedAt < this.durationMs - 2000);
        MediaDiagnostics.log('video',
          `completed pos=${endedAt}/${this.durationMs} first=${this.firstFrameSeen} ` +
          `mode=${this.source.mode} elapsed=${elapsed} early=${endedEarly}`);
        if (this.isDirectPlayback() && (!this.firstFrameSeen || endedEarly)) {
          this.fallbackFromDirect(`early completed pos=${endedAt}/${this.durationMs}`);
          return;
        }
        if (this.source.mode === 'direct' && (endedEarly || !this.firstFrameSeen)) {
          MediaDiagnostics.warn('player', 'direct early completed, fallback transcode');
          this.fallbackToTranscode();
          return;
        }
        if (this.source.mode === 'progressive' && (endedEarly || !this.firstFrameSeen)) {
          MediaDiagnostics.warn('player', 'progressive early completed, fallback full transcode');
          this.fallbackToTranscode(true);
          return;
        }
        if (this.source.mode === 'preview' && (endedEarly || !this.firstFrameSeen)) {
          MediaDiagnostics.warn('player', 'preview early completed');
          this.fail(Strings.text($r('app.string.preview_transcode_still_failed').id));
          return;
        }
      }
    });
    player.on('timeUpdate', (time: number) => {
      const absolute: number = this.basePositionMs + time;
      if (!this.scrubbing) {
        this.positionMs = absolute;
      }
      this.maybeRefreshBuffer();
      this.maybeCheckNetwork();
      MediaPlaybackDiagnostics.updatePosition(this.positionMs, this.bufferedMs,
        this.bufferedBarPercent());
      if (this.playing && Math.abs(absolute - this.lastProgressSavedMs) >= 10000) {
        this.lastProgressSavedMs = absolute;
        this.saveProgress();
      }
    });
    player.on('durationUpdate', (duration: number) => {
      this.playerDurationMs = duration;
      this.durationMs = this.basePositionMs + duration;
      if (this.source.localPath.length > 0) {
        this.bufferedMs = duration;
      }
      MediaPlaybackDiagnostics.prepared(duration, this.videoWidth, this.videoHeight);
    });
    player.on('bufferingUpdate', (infoType: media.BufferingInfoType, value: number) => {
      if (infoType === media.BufferingInfoType.BUFFERING_START) {
        this.buffering = true;
        this.lastStallPosition = this.positionMs;
        this.stallExtensions = 0;
        MediaPlaybackDiagnostics.bufferStart(this.positionMs, this.bufferedMs);
        MediaDiagnostics.log('rebuffer', `mode=${this.source.mode} pos=${this.positionMs} ` +
          `buffered=${this.bufferedMs}`);
        this.startBufferingWatchdog(8000);
      } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
        this.buffering = false;
        this.bufferingRecovered = false;
        this.stallExtensions = 0;
        MediaPlaybackDiagnostics.bufferEnd();
        this.clearBufferingWatchdog();
      } else if (infoType === media.BufferingInfoType.CACHED_DURATION) {
        if (this.source.localPath.length === 0 && value > this.bufferedMs) {
          this.bufferedMs = value;
        }
      } else if (infoType === media.BufferingInfoType.BUFFERING_PERCENT) {
        if (this.source.localPath.length === 0 && value > this.bufferedPercent) {
          this.bufferedPercent = Math.min(100, value);
        }
      }
    });
    player.on('seekDone', (time: number) => {
      this.positionMs = this.basePositionMs + time;
      this.lastProgressSavedMs = this.positionMs;
      this.scrubbing = false;
      this.bufferedMs = 0;
      this.bufferedPercent = 0;
      this.bufferPollAt = 0;
      setTimeout(() => {
        if (!this.disposed) {
          this.refreshBufferInfo();
        }
      }, 300);
    });
    player.on('videoSizeChange', (width: number, height: number) => {
      if (width > 0 && height > 0) {
        this.videoWidth = width;
        this.videoHeight = height;
        this.firstFrameSeen = true;
        if (this.source.mode === 'direct' && this.source.jobId.length > 0 && !this.profileMarked) {
          this.profileMarked = true;
          const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
          MediaPlaybackService.markDirectSuccess(this.source.jobId, context).catch((): void => {});
        }
        MediaPlaybackDiagnostics.prepared(this.durationMs, width, height);
      }
    });
    player.on('audioInterrupt', (event: audio.InterruptEvent) => {
      player.pause();
    });
    player.on('error', (error: BusinessError) => {
      this.onPlayerError(error.code);
    });
  }

  /** prepared 之后再设置缩放模式，避免 initialized 状态报 5400102 */
  private applyVideoScale(player: media.AVPlayer): void {
    if (this.scaleApplied) {
      return;
    }
    this.scaleApplied = true;
    try {
      player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
    } catch (error) {
      MediaDiagnostics.warn('video', 'videoScaleType failed');
    }
  }

  /** 等待 Surface 后 prepare */
  private tryPrepare(force: boolean): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null || !this.initialized || !this.sourceAttached ||
      this.prepared || this.prepareCalled) {
      return;
    }
    if (this.surfaceId.length === 0 && !force) {
      return;
    }
    MediaDiagnostics.log('video', `prepare force=${force} surface=${this.surfaceId.length}`);
    if (this.surfaceId.length > 0) {
      try {
        player.surfaceId = this.surfaceId;
      } catch (error) {
        return;
      }
    }
    this.prepareCalled = true;
    try {
      player.prepare();
    } catch (error) {
      this.prepareCalled = false;
      MediaDiagnostics.warn('player', 'prepare failed');
    }
  }

  /** Surface 就绪后附着 */
  private attachSurface(): void {
    const player: media.AVPlayer | null = this.player;
    MediaDiagnostics.log('video', `surface created len=${this.surfaceId.length}`);
    if (player === null || this.surfaceId.length === 0) {
      return;
    }
    try {
      player.surfaceId = this.surfaceId;
    } catch (error) {
      return;
    }
    this.tryPrepare(false);
  }

  /** 续播 */
  private async applyResume(): Promise<void> {
    if (this.resumeApplied || this.player === null) {
      return;
    }
    this.resumeApplied = true;
    // 边转边播是仍在增长的 TS 流，没有可 seek 区间；此时 seek 会触发播放器参数错误并中断播放。
    if (this.source.mode === 'progressive') {
      MediaDiagnostics.log('video', 'skip resume on progressive stream');
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let saved: number = this.fallbackResumeMs;
    if (saved <= 0) {
      saved = await PlaybackProgressStore.load(context,
        MediaPlaybackService.progressKey(this.account, this.item));
    }
    const duration: number = this.player.duration > 0
      ? this.player.duration : this.playerDurationMs;
    MediaDiagnostics.log('video',
      `resume saved=${saved} base=${this.basePositionMs} duration=${duration}`);
    if (this.basePositionMs > 0) {
      this.positionMs = this.basePositionMs;
      const localSaved: number = saved - this.basePositionMs;
      if (localSaved > 5000 && duration > 0 && localSaved < duration - 5000) {
        try {
          this.player.seek(localSaved);
        } catch (error) {
          return;
        }
      }
      return;
    }
    if (saved > 5000 && duration > 0 && saved < duration - 5000) {
      try {
        this.player.seek(saved);
      } catch (error) {
        return;
      }
    }
  }

  /** 保存进度 */
  private saveProgress(): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    const position: number = this.basePositionMs + player.currentTime;
    const duration: number = this.basePositionMs + player.duration;
    if (position <= 5000 || duration <= 0 || position >= duration - 5000) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    PlaybackProgressStore.save(context, MediaPlaybackService.progressKey(this.account, this.item),
      position).catch(() => {
    });
  }

  /** 播放器错误 */
  private onPlayerError(code: number): void {
    if (this.disposed || this.upgrading || this.giveUp || this.failed) {
      return;
    }
    if (code === 5400102 && (this.prepared || this.playing)) {
      MediaDiagnostics.warn('player', `ignore benign code=${code}`);
      return;
    }
    MediaPlaybackDiagnostics.setNote(`error=${code} mode=${this.source.mode}`);
    MediaDiagnostics.error('player', `code=${code} mode=${this.source.mode}`);
    this.prepared = false;
    this.clearPlaybackWatchdog();
    const kind: string = MediaPlaybackService.errorKind(code);
    if (kind === 'auth') {
      this.fail(Strings.text($r('app.string.preview_session_expired').id));
      return;
    }
    if (kind === 'network') {
      if (this.source.mode === 'direct' && !this.proxyRetried) {
        this.proxyRetried = true;
        MediaDiagnostics.warn('player', 'network error, rebuild proxy');
        this.retryProxyDirect();
        return;
      }
      this.fail(Strings.text($r('app.string.preview_network_failed').id));
      return;
    }
    if (kind === 'codec' && this.source.mode === 'direct' && this.source.jobId.length > 0) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      MediaPlaybackService.markPlaybackFailure(this.source.jobId, context, 'direct')
        .catch((): void => {});
    }
    if (this.source.mode === 'direct') {
      MediaDiagnostics.warn('player', `direct error code=${code}, fallback transcode`);
      this.fallbackToTranscode();
      return;
    }
    if (this.source.mode === 'progressive') {
      if (kind === 'codec' && this.source.jobId.length > 0) {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        MediaPlaybackService.markPlaybackFailure(this.source.jobId, context, '')
          .catch((): void => {});
      }
      MediaDiagnostics.warn('player', `progressive error code=${code}, fallback full transcode`);
      this.fallbackToTranscode(true);
      return;
    }
    if (this.source.mode === 'preview') {
      this.fail(Strings.text($r('app.string.preview_transcode_still_failed').id));
      return;
    }
    if (kind === 'codec' && this.source.mode === 'local') {
      MediaDiagnostics.warn('video', 'local codec unsupported, full transcode');
      this.fallbackToTranscode(true);
      return;
    }
    this.fail(Strings.text($r('app.string.preview_cannot_play').id));
  }

  /** 网络错误后重建一次代理直连 */
  private async retryProxyDirect(): Promise<void> {
    if (this.disposed) {
      return;
    }
    let resumeMs: number = this.positionMs;
    if (this.player !== null) {
      try {
        resumeMs = this.player.currentTime;
      } catch (error) {
        resumeMs = this.positionMs;
      }
    }
    this.fallbackResumeMs = resumeMs > 0 ? resumeMs : 0;
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    const proxy: PlaybackSource | null =
      await MediaPlaybackService.prepareProxyDirect(this.account, this.item);
    if (this.disposed || token !== this.prepareToken) {
      if (proxy !== null) {
        MediaPlaybackService.release(proxy);
      }
      return;
    }
    if (proxy === null) {
      this.fail(Strings.text($r('app.string.preview_network_failed').id));
      return;
    }
    this.source = proxy;
    this.proxyRetried = true;
    this.openPlayer(proxy, false);
  }

  private fullTranscodeTried: boolean = false;

  /**
   * 转码回退：fullOnly=false 走统一入口（边转优先）；
   * fullOnly=true 表示边转播放失败，只做一次完整转码。
   */
  private async fallbackToTranscode(fullOnly: boolean = false): Promise<void> {
    if (this.disposed) {
      return;
    }
    if (fullOnly) {
      if (this.fullTranscodeTried) {
        this.fail(Strings.text($r('app.string.preview_transcode_failed').id));
        return;
      }
      this.fullTranscodeTried = true;
    } else {
      if (this.fallbackAttempted) {
        this.fail(Strings.text($r('app.string.preview_transcode_failed').id));
        return;
      }
      this.fallbackAttempted = true;
    }
    MediaPlaybackDiagnostics.setNote(fullOnly ? 'fallback: full transcode' : 'fallback: transcode');
    let resumeMs: number = this.positionMs;
    if (this.player !== null) {
      try {
        resumeMs = this.basePositionMs + this.player.currentTime;
      } catch (error) {
        resumeMs = this.positionMs;
      }
    }
    this.fallbackResumeMs = resumeMs > 0 ? resumeMs : 0;
    const resumeStart: number = resumeMs >= 30000 ? resumeMs : 0;
    if (resumeStart > 0) {
      this.fullTranscodeTried = true;
    }
    this.saveProgress();
    this.giveUp = false;
    this.failed = false;
    this.errorText = '';
    MediaPlaybackService.release(this.source);
    this.releasePlayer();
    this.source = createEmptyPlaybackSource();
    this.prepared = false;
    this.readyToPlay = false;
    this.buffering = true;
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_transcoding').id);
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    this.previewJobId = '';
    this.canceledForInactive = false;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let preview: PlaybackSource | null = null;
    if (fullOnly || resumeStart > 0) {
      preview = await MediaPlaybackService.preparePreview(this.account, this.item, context,
        (percent: number) => {
          this.updateLoadingProgress(percent);
        }, (jobId: string) => {
          this.previewJobId = jobId;
        }, false, resumeStart);
    } else {
      preview = await MediaPlaybackService.prepareCompatible(this.account, this.item, context,
        (percent: number) => {
          this.updateLoadingProgress(percent);
        }, (jobId: string) => {
          this.previewJobId = jobId;
        }, 0, true);
    }
    if (this.disposed || token !== this.prepareToken) {
      if (preview !== null) {
        MediaPlaybackService.release(preview);
      }
      return;
    }
    if (preview === null) {
      this.compatPreparing = false;
      this.previewJobId = '';
      if (this.canceledForInactive) {
        return;
      }
      if (MediaPlaybackService.consumeCellularTranscodeBlocked()) {
        MediaPlaybackDiagnostics.setNote('cellular transcode blocked');
        this.fail(Strings.text($r('app.string.preview_cellular_transcode_blocked').id));
        return;
      }
      this.fail(Strings.text($r('app.string.preview_transcode_failed').id));
      return;
    }
    this.previewJobId = '';
    this.compatPreparing = false;
    this.compatProgress = 100;
    this.source = preview;
    this.openPlayer(preview, false);
  }

  /** 用户主动下载原文件后播放 */
  private async tryDownloadFallback(): Promise<void> {
    if (this.upgrading) {
      return;
    }
    this.giveUp = false;
    this.failed = false;
    this.upgrading = true;
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_downloading_media').id);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const previous: PlaybackSource = this.source;
    const next: PlaybackSource | null = await MediaPlaybackService.downloadToCache(this.account,
      this.item, context, (percent: number) => {
        this.compatProgress = percent;
      });
    if (this.disposed) {
      this.upgrading = false;
      return;
    }
    this.upgrading = false;
    this.compatPreparing = false;
    if (next !== null) {
      this.source = next;
      this.openPlayer(next, false);
      MediaPlaybackService.release(previous);
      return;
    }
    this.fail(Strings.text($r('app.string.preview_download_failed').id));
  }

  /** 失败态 */
  private fail(message: string): void {
    // 重试需要从断点继续：失败前先把当前位置落盘并留在内存
    this.saveProgress();
    if (this.positionMs > 5000) {
      this.fallbackResumeMs = this.positionMs;
    }
    this.clearPlaybackWatchdog();
    this.giveUp = true;
    this.failed = true;
    this.errorText = message;
    this.playing = false;
    this.prepared = false;
    this.buffering = false;
    this.compatPreparing = false;
    this.readyToPlay = false;
  }

  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  private onFailedChanged(): void {
    this.onContentFailed(this.failed);
  }

  /** 重试：从上次位置继续，而不是从头播放 */
  private retry(): void {
    if (this.positionMs > 5000) {
      this.fallbackResumeMs = this.positionMs;
    }
    this.bufferingRecovered = false;
    this.lastProgressSavedMs = 0;
    this.giveUp = false;
    this.failed = false;
    this.errorText = '';
    this.openPlayer(this.source, false);
  }

  /** 释放播放器 */
  private releasePlayer(): void {
    this.clearPlaybackWatchdog();
    const player: media.AVPlayer | null = this.player;
    this.player = null;
    this.initialized = false;
    this.sourceAttached = false;
    this.prepareCalled = false;
    this.scaleApplied = false;
    this.prepared = false;
    if (player !== null) {
      try {
        player.release();
      } catch (error) {
        return;
      }
    }
    if (this.localFd >= 0) {
      try {
        fileIo.closeSync(this.localFd);
      } catch (error) {
        return;
      }
      this.localFd = -1;
    }
  }

  /** 清理自动隐藏定时器 */
  private clearHideTimer(): void {
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
      this.hideTimer = -1;
    }
  }

  /** 播放中 3 秒后隐藏控件 */
  private scheduleHide(): void {
    this.clearHideTimer();
    if (!this.playing) {
      return;
    }
    this.hideTimer = setTimeout(() => {
      this.hideTimer = -1;
      if (this.playing) {
        this.controlsVisible = false;
      }
    }, 3000);
  }

  /** 画面点击：保证底部控件与顶栏同显同隐 */
  private handleSurfaceTap(): void {
    if (!this.controlsVisible || !this.chromeVisible) {
      this.controlsVisible = true;
      this.scheduleHide();
      if (!this.chromeVisible) {
        this.onToggleChrome();
      }
      return;
    }
    this.clearHideTimer();
    this.controlsVisible = false;
    this.onToggleChrome();
  }

  /** 转码完成后点击“播放”开始 */
  private startReadyPlayback(): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    this.readyToPlay = false;
    this.controlsVisible = true;
    this.playStartedAt = Date.now();
    player.play();
    this.startPlaybackWatchdog();
  }

  /** 播放/暂停 */
  private togglePlay(): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    if (this.readyToPlay) {
      this.startReadyPlayback();
      return;
    }
    if (this.playing) {
      player.pause();
      return;
    }
    if (this.durationMs > 0 && this.positionMs >= this.durationMs - 300) {
      this.positionMs = 0;
      player.seek(0);
    }
    player.play();
  }

  /** 切换倍速 */
  private cycleSpeed(): void {
    let index: number = this.speedSteps.indexOf(this.rate);
    index = (index + 1) % this.speedSteps.length;
    this.rate = this.speedSteps[index];
    const player: media.AVPlayer | null = this.player;
    if (player !== null) {
      try {
        player.setPlaybackRate(this.rate);
      } catch (error) {
        return;
      }
    }
  }

  /** 安全区底部 */
  private safeBottom(): number {
    return Math.max(0, this.bottomInset);
  }

  /** 区域宽度 */
  private viewWidth(): number {
    return this.areaWidth > 0 ? this.areaWidth : this.windowWidth;
  }

  /** 区域高度 */
  private viewHeight(): number {
    return this.areaHeight > 0 ? this.areaHeight : this.windowHeight;
  }

  /** 是否为 90°/270° 旋转 */
  private isQuarterTurn(): boolean {
    return this.rotation === 90 || this.rotation === 270;
  }

  /** 旋转后的绘制宽度 */
  private rotatedWidth(): number {
    return this.isQuarterTurn() ? this.viewHeight() : this.viewWidth();
  }

  /** 旋转后的绘制高度 */
  private rotatedHeight(): number {
    return this.isQuarterTurn() ? this.viewWidth() : this.viewHeight();
  }

  /** 横屏矮窗口：底部控件更紧凑，避免与旋转胶囊/时间轴拥挤 */
  private compactLandscape(): boolean {
    return this.viewWidth() > this.viewHeight() && this.viewHeight() < 420;
  }

  /** 底部安全区间距：紧凑横屏时收窄 */
  private bottomGap(): number {
    return this.compactLandscape() ? 8 : PREVIEW_BOTTOM_GAP;
  }

  /** 视频进度条顶部位置：安全区 + 间距 + 行高 */
  private videoProgressTop(): number {
    return Math.max(0,
      this.viewHeight() - this.safeBottom() - this.bottomGap() - PREVIEW_PROGRESS_HEIGHT);
  }

  /** 缓冲段占进度条的比例（%）：与已播放段同用绝对时间轴 */
  private bufferedBarPercent(): number {
    return MediaBufferMath.percent(this.positionMs, this.bufferedMs,
      this.durationMs, this.bufferedPercent);
  }

  /** 进度条拖动开始：实时预览时间 */
  private scrubStart(value: number): void {
    this.scrubbing = true;
    this.onScrubState(true);
    this.clearHideTimer();
    this.positionMs = value;
  }

  /** 进度条拖动中：仅更新时间，不立即 seek */
  private scrubMove(value: number): void {
    this.positionMs = value;
  }

  /** 进度条拖动结束：松手才 seek（按可播放起点偏移） */
  private scrubEnd(value: number): void {
    this.positionMs = value;
    this.scrubbing = false;
    this.onScrubState(false);
    const player: media.AVPlayer | null = this.player;
    // 时长未知（如边转边播的增长流）时不可 seek，避免播放器报参数错误
    if (player !== null && this.durationMs > this.basePositionMs && this.source.mode !== 'progressive') {
      player.seek(Math.max(0, value - this.basePositionMs));
    }
    this.scheduleHide();
  }

  /** 节流刷新缓冲信息 */
  private maybeRefreshBuffer(): void {
    const now: number = Date.now();
    if (now - this.bufferPollAt < 1000) {
      return;
    }
    this.bufferPollAt = now;
    this.refreshBufferInfo();
  }

  /** 每 5 秒检查网络变化，动态更新缓冲策略 */
  private maybeCheckNetwork(): void {
    const now: number = Date.now();
    if (now - this.netCheckAt < 5000) {
      return;
    }
    this.netCheckAt = now;
    const unmetered: boolean = MediaNetworkPolicy.isUnmetered();
    if (unmetered === this.networkUnmetered) {
      return;
    }
    this.networkUnmetered = unmetered;
    const player: media.AVPlayer | null = this.player;
    if (player !== null && (this.prepared || this.playing)) {
      player.setPlaybackStrategy(this.playbackStrategy()).catch(() => {
      });
      if (!unmetered) {
        this.getUIContext().getPromptAction().showToast({
          message: Strings.text($r('app.string.preview_cellular_buffer_limited').id),
          duration: 2500
        });
      }
    }
  }

  /** 码率/解码健康提示（不自动降画质） */
  private checkPlaybackHealth(proxyRateBps: number, playerBufferSec: number): void {
    const now: number = Date.now();
    if (Math.abs(this.positionMs - this.healthPositionMs) >= 250) {
      this.healthPositionMs = this.positionMs;
      this.lastPositionChangeAt = now;
    }
    if (this.mediaBitrateBps <= 0 || proxyRateBps <= 0) {
      this.lowRateCount = 0;
      return;
    }
    if (proxyRateBps * 8 < this.mediaBitrateBps * 0.9) {
      this.lowRateCount = this.lowRateCount + 1;
    } else {
      this.lowRateCount = 0;
    }
    if (this.lowRateCount >= 3 && !this.bandwidthWarned) {
      this.bandwidthWarned = true;
      this.getUIContext().getPromptAction().showToast({
        message: Strings.text($r('app.string.preview_bandwidth_low').id),
        duration: 3000
      });
    }
    if (this.playing && this.lastPositionChangeAt > 0 &&
      now - this.lastPositionChangeAt > 5000 && playerBufferSec > 3 &&
      proxyRateBps * 8 >= this.mediaBitrateBps * 0.8 && !this.decodeWarned) {
      this.decodeWarned = true;
      this.getUIContext().getPromptAction().showToast({
        message: Strings.text($r('app.string.preview_decode_bottleneck').id),
        duration: 3000
      });
    }
  }

  /** 通过官方 getPlaybackInfo 读取缓冲时长（秒） */
  private async refreshBufferInfo(): Promise<void> {
    if (this.bufferPollBusy || this.source.localPath.length > 0) {
      return;
    }
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    this.bufferPollBusy = true;
    try {
      const info: media.PlaybackInfo = await player.getPlaybackInfo();
      const rateRaw: Object | undefined = info[media.PlaybackInfoKey.AVG_DOWNLOAD_RATE];
      const bufferRaw: Object | undefined = info[media.PlaybackInfoKey.BUFFER_DURATION];
      const downloadRaw: Object | undefined = info[media.PlaybackInfoKey.IS_DOWNLOADING];
      const rate: number = typeof rateRaw === 'number' ? rateRaw : -1;
      const playerBufferSec: number = typeof bufferRaw === 'number' ? bufferRaw : -1;
      const downloading: number = typeof downloadRaw === 'number' ? downloadRaw : -1;
      MediaPlaybackDiagnostics.info(rate, playerBufferSec, downloading);
      this.lastDownloadRate = rate;
      if (this.source.mode === 'direct') {
        const proxyRate: number = MediaPlaybackService.proxyBytesPerSec(this.source.jobId);
        MediaPlaybackDiagnostics.setProxyRate(proxyRate);
        MediaPlaybackDiagnostics.setCacheHits(MediaPlaybackService.proxyCacheHits(this.source.jobId));
        const delivery = MediaPlaybackService.proxyDelivery(this.source.jobId);
        if (delivery !== null) {
          MediaPlaybackDiagnostics.setDelivery(delivery.pushState,
            delivery.playerRangeRequests, delivery.sentBytes);
        }
        this.checkPlaybackHealth(proxyRate, playerBufferSec);
      }
      if (typeof bufferRaw === 'number' && bufferRaw >= 0) {
        const next: number = bufferRaw * 1000;
        if (next > this.bufferedMs + 500) {
          this.bufferedMs = next;
        }
      }
    } catch (error) {
      return;
    } finally {
      this.bufferPollBusy = false;
    }
  }

  /** 视频播放/倍速按钮顶部位置 */
  private videoActionTop(): number {
    return this.videoProgressTop() - 56;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Center }) {
        XComponent({
          id: 'media_video_surface',
          type: XComponentType.SURFACE,
          controller: this.surfaceController
        })
          .width('100%')
          .height('100%')
      }
      .width(this.rotatedWidth())
      .height(this.rotatedHeight())
      .rotate({ angle: this.rotation, centerX: '50%', centerY: '50%' })

      Column()
        .width('100%')
        .height('100%')
        .onClick(() => this.handleSurfaceTap())

      if (this.compatPreparing) {
        Column({ space: 10 }) {
          Progress({ value: this.compatProgress, total: 100, type: ProgressType.Linear })
            .width(150)
            .height(4)
            .color(Color.White)
          Text(this.compatLabel)
            .fontSize(AppType.sub)
            .fontColor(Color.White)
        }
        .padding({ left: 18, right: 18, top: 12, bottom: 12 })
        .borderRadius(14)
        .backgroundColor('rgba(24, 24, 24, 0.72)')
      } else if (this.buffering && !this.failed) {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(34)
            .height(34)
            .color(Color.White)
          Text($r('app.string.preview_buffering'))
            .fontSize(AppType.captionLg)
            .fontColor('rgba(255, 255, 255, 0.8)')
        }
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        .borderRadius(14)
        .backgroundColor('rgba(24, 24, 24, 0.55)')
      }

      if (this.readyToPlay && !this.failed) {
        Column({ space: 8 }) {
          Stack() {
            SymbolGlyph($r('sys.symbol.play_fill'))
              .fontSize(26)
              .fontColor([Color.White])
          }
          .width(56)
          .height(56)
          .borderRadius(28)
          .backgroundColor('rgba(24, 24, 24, 0.72)')
          .border({ width: 1, color: 'rgba(255, 255, 255, 0.18)' })
        }
        .padding(4)
        .borderRadius(40)
        .border({ width: 2, color: Color.Transparent })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .stateStyles({
          focused: {
            .border({ width: 2, color: Color.White })
          }
        })
        .accessibilityText($r('app.string.preview_play'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.startReadyPlayback();
            return true;
          }
          return false;
        })
        .onClick(() => this.startReadyPlayback())
      }

      if (this.chromeVisible && this.controlsVisible && this.prepared && !this.readyToPlay) {
        Column()
          .width('100%')
          .height(160)
          .linearGradient({
            angle: 180,
            colors: [['rgba(0, 0, 0, 0)', 0.0], ['rgba(0, 0, 0, 0.55)', 1.0]]
          })
          .position({
            x: 0,
            y: this.viewHeight() - this.safeBottom() - 160
          })
          .hitTestBehavior(HitTestMode.None)

        Row({ space: 10 }) {
          Text(previewTimeText(this.positionMs))
            .fontSize(AppType.caption)
            .fontColor('rgba(255, 255, 255, 0.78)')
          Column() {
            MediaProgressBar({
              positionMs: this.positionMs,
              durationMs: this.durationMs,
              basePositionMs: this.basePositionMs,
              onScrubStart: (value: number): void => {
                this.scrubStart(value);
              },
              onScrubMove: (value: number): void => {
                this.scrubMove(value);
              },
              onScrubEnd: (value: number): void => {
                this.scrubEnd(value);
              }
            })
          }
          .layoutWeight(1)
          .height(22)
          Text(previewTimeText(this.durationMs))
            .fontSize(AppType.caption)
            .fontColor('rgba(255, 255, 255, 0.78)')
        }
        .width(this.viewWidth() - this.leftInset - this.rightInset - 32)
        .height(28)
        .alignItems(VerticalAlign.Center)
        .position({
          x: this.leftInset + 16,
          y: this.videoProgressTop()
        })

        Stack() {
          SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
            .fontSize(20)
            .fontColor([Color.White])
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        .backgroundColor('rgba(24, 24, 24, 0.55)')
        .border({ width: 1, color: 'rgba(255, 255, 255, 0.16)' })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .stateStyles({
          focused: {
            .border({ width: 2, color: Color.White })
          }
        })
        .accessibilityText(this.playing
        ? Strings.text($r('app.string.preview_pause').id) : Strings.text($r('app.string.preview_play').id))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.togglePlay();
            return true;
          }
          return false;
        })
        .onClick(() => this.togglePlay())
        .position({
          x: this.leftInset + 16,
          y: this.videoActionTop()
        })

        Row() {
          Text(`${this.rate}x`)
            .fontSize(AppType.captionLg)
            .fontColor(Color.White)
        }
        .width(66)
        .height(34)
        .justifyContent(FlexAlign.Center)
        .borderRadius(17)
        .backgroundColor('rgba(24, 24, 24, 0.55)')
        .border({ width: 1, color: 'rgba(255, 255, 255, 0.16)' })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .stateStyles({
          focused: {
            .border({ width: 2, color: Color.White })
          }
        })
        .accessibilityText($r('app.string.preview_speed'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.cycleSpeed();
            return true;
          }
          return false;
        })
        .onClick(() => this.cycleSpeed())
        .position({
          x: this.leftInset + 70,
          y: this.videoActionTop() + 5
        })
      }

      if (this.failed) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(AppTheme.previewBackground)
            .onClick(() => this.onRevealChrome())
          Column({ space: 12 }) {
            Image($r('app.media.ic_file_video'))
              .width(36)
              .height(36)
              .fillColor(AppTheme.textTertiary)
            Text($r('app.string.preview_cannot_play_video'))
              .fontSize(AppType.bodySm)
              .fontColor(AppTheme.textPrimary)
            Text(this.errorText)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
              .textAlign(TextAlign.Center)
              .padding({ left: 32, right: 32 })
            Row({ space: 10 }) {
              Button($r('app.string.common_retry'))
                .height(34)
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.textPrimary)
                .backgroundColor(AppTheme.previewControlBackground)
                .border({ width: 1, color: AppTheme.previewControlBorder })
                .borderRadius(17)
                .padding({ left: 18, right: 18 })
                .onClick(() => this.retry())
              Button($r('app.string.preview_download_to_play'))
                .height(34)
                .fontSize(AppType.captionLg)
                .fontColor(Color.White)
                .backgroundColor(AppTheme.accent)
                .borderRadius(17)
                .padding({ left: 18, right: 18 })
                .onClick(() => this.tryDownloadFallback())
            }
          }
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.areaWidth = Number(newValue.width);
      this.areaHeight = Number(newValue.height);
    })
    .backgroundColor(AppTheme.previewBackground)
  }
}

  /** 音频预览页 */
@Component
export struct PreviewAudioPage {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop @Watch('onItemPropChanged') item: PreviewItem = createEmptyPreviewItem();
  @Prop bottomInset: number = 0;
  @Prop leftInset: number = 0;
  @Prop rightInset: number = 0;
  @Prop fullscreen: boolean = false;
  @Prop chromeVisible: boolean = true;
  @Prop @Watch('onActiveChanged') active: boolean = false;
  /** 内容旋转角度：0 / 90 / 180 / 270 */
  @Prop rotation: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageProp('windowHeight') windowHeight: number = 800;
  /** 当前预览激活项 id：仅当前项起播，避免 Swiper 邻页误播 */
  @StorageProp('previewActiveId') @Watch('onActiveIdChanged') activeId: string = '';
  onToggleChrome: () => void = () => {};
  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  onContentFailed: (failed: boolean) => void = () => {};
  /** 错误区点击：显示顶栏 */
  onRevealChrome: () => void = () => {};
  /** 进度条拖动状态：上报父级以暂停翻页手势 */
  onScrubState: (scrubbing: boolean) => void = () => {};
  @State areaWidth: number = 0;
  @State areaHeight: number = 0;
  @State prepared: boolean = false;
  @State playing: boolean = false;
  @State positionMs: number = 0;
  @State durationMs: number = 0;
  @State buffering: boolean = false;
  @State @Watch('onErrorTextChanged') errorText: string = '';
  @State compatPreparing: boolean = false;
  @State compatProgress: number = 0;
  @State compatLabel: string = Strings.text($r('app.string.preview_loading').id);
  @State readyToPlay: boolean = false;
  @State rate: number = 1.0;
  @State metaTitle: string = '';
  @State metaArtist: string = '';
  @State metaAlbum: string = '';
  @State cover: image.PixelMap | undefined = undefined;
  @State bufferedMs: number = 0;
  @State bufferedPercent: number = 0;
  private player: media.AVPlayer | null = null;
  private localFd: number = -1;
  private source: PlaybackSource = createEmptyPlaybackSource();
  private autoPlayOnPrepared: boolean = true;
  private upgrading: boolean = false;
  private previewJobId: string = '';
  private inactiveCancelTimer: number = -1;
  /** 失活后延时释放播放器，避免邻页长期占用资源 */
  private inactiveReleaseTimer: number = -1;
  private canceledForInactive: boolean = false;
  private prepareToken: number = 0;
  private disposed: boolean = false;
  private lastItemId: string = '';
  private scrubbing: boolean = false;
  private resumeApplied: boolean = false;
  private fallbackAttempted: boolean = false;
  private fallbackResumeMs: number = 0;
  private proxyRetried: boolean = false;
  private bufferPollAt: number = 0;
  private bufferPollBusy: boolean = false;
  private bufferingTimer: number = -1;
  private audioBufferExtends: number = 0;
  private audioFullTried: boolean = false;
  private audioProgressiveTimer: number = -1;
  private audioProgressiveProgress: number = -1;
  private audioProgressiveExtends: number = 0;
  private lastDownloadRate: number = 0;
  private networkUnmetered: boolean = true;
  private netCheckAt: number = 0;
  private basePositionMs: number = 0;
  private playerDurationMs: number = 0;
  private mediaBitrateBps: number = 0;
  private lowRateCount: number = 0;
  private bandwidthWarned: boolean = false;
  private decodeWarned: boolean = false;
  private lastPositionChangeAt: number = 0;
  private healthPositionMs: number = 0;
  private stallTicks: number = 0;
  private progressiveProgress: number = -1;
  private progressiveExtends: number = 0;
  private profileMarked: boolean = false;
  private speedSteps: number[] = [0.5, 1.0, 1.25, 1.5, 2.0];

  aboutToAppear(): void {
    this.lastItemId = this.item.id;
    if (this.isPageActive()) {
      this.prepare();
    }
  }

  /** 本页是否为当前激活项 */
  private isPageActive(): boolean {
    return this.activeId.length > 0 && this.activeId === this.item.id;
  }

  /** 激活项切换（Swiper 翻页）：当前页起播，其余暂停并取消未完成转码 */
  private onActiveIdChanged(): void {
    if (!this.isPageActive()) {
      if (this.player !== null) {
        try {
          this.player.pause();
        } catch (error) {
          return;
        }
      }
      this.scheduleInactiveCancel();
      this.scheduleInactiveRelease();
      return;
    }
    this.clearInactiveCancel();
    this.clearInactiveRelease();
    if (this.errorText.length > 0) {
      // 失败项回访：自动重试一次（不自动播放）
      this.prepare();
      return;
    }
    if (this.canceledForInactive && !this.compatPreparing && !this.prepared) {
      this.canceledForInactive = false;
      this.prepare();
      return;
    }
    if (!this.prepared && !this.compatPreparing && this.player === null) {
      this.prepare();
    }
  }

  /** item 变化（数据重建等）：仅 id 变化时重载，正常翻页复用不重载 */
  private onItemPropChanged(): void {
    if (this.lastItemId === this.item.id) {
      return;
    }
    this.lastItemId = this.item.id;
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    this.prepared = false;
    if (this.isPageActive()) {
      this.prepare();
    }
  }

  /** 滑出当前页时暂停播放，避免后台声音 */
  private onActiveChanged(): void {
    this.onActiveIdChanged();
  }

  /** 滑出 1 秒后取消本页未完成转码 */
  private scheduleInactiveCancel(): void {
    this.clearInactiveCancel();
    if (!this.compatPreparing && this.previewJobId.length === 0) {
      return;
    }
    this.inactiveCancelTimer = setTimeout(() => {
      this.inactiveCancelTimer = -1;
      if (this.active || this.previewJobId.length === 0) {
        return;
      }
      const jobId: string = this.previewJobId;
      this.previewJobId = '';
      this.canceledForInactive = true;
      this.compatPreparing = false;
      FfmpegBridge.cancelJob(jobId);
      MediaDiagnostics.log('compat', `cancel inactive job=${jobId}`);
    }, 1000);
  }

  /** 清理滑出取消定时器 */
  private clearInactiveCancel(): void {
    if (this.inactiveCancelTimer >= 0) {
      clearTimeout(this.inactiveCancelTimer);
      this.inactiveCancelTimer = -1;
    }
  }

  /** 失活 2.5s 后释放播放器（保留 source，回来重新准备），避免邻页长期占用 */
  private scheduleInactiveRelease(): void {
    this.clearInactiveRelease();
    this.inactiveReleaseTimer = setTimeout(() => {
      this.inactiveReleaseTimer = -1;
      if (this.disposed || this.isPageActive()) {
        return;
      }
      this.releasePlayer();
      this.prepared = false;
      this.readyToPlay = false;
    }, 2500);
  }

  /** 清理失活释放定时器 */
  private clearInactiveRelease(): void {
    if (this.inactiveReleaseTimer >= 0) {
      clearTimeout(this.inactiveReleaseTimer);
      this.inactiveReleaseTimer = -1;
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.onScrubState(false);
    this.clearInactiveCancel();
    this.clearInactiveRelease();
    if (this.previewJobId.length > 0) {
      FfmpegBridge.cancelJob(this.previewJobId);
      MediaDiagnostics.log('compat', `cancel own job=${this.previewJobId}`);
      this.previewJobId = '';
    }
    this.saveProgress();
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    if (this.cover !== undefined) {
      this.cover.release();
      this.cover = undefined;
    }
  }

  /** 解析：本地直接播放，远程完整转码后等待播放 */
  private async prepare(): Promise<void> {
    this.errorText = '';
    MediaPlaybackDiagnostics.reset();
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    this.failedReset();
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    const source: PlaybackSource = await MediaPlaybackService.resolve(this.account, this.item);
    if (this.disposed || token !== this.prepareToken) {
      return;
    }
    if (!this.isPageActive()) {
      MediaPlaybackService.release(source);
      return;
    }
    if (source.url.length === 0 && source.localPath.length === 0) {
      this.errorText = Strings.text($r('app.string.preview_no_source').id);
      return;
    }
    if (source.localPath.length > 0) {
      this.source = source;
      this.openPlayer(source, false);
      this.loadMetadata(source);
      return;
    }
    this.canceledForInactive = false;
    this.fallbackAttempted = false;
    this.fallbackResumeMs = 0;
    this.proxyRetried = false;
    this.audioBufferExtends = 0;
    this.audioFullTried = false;
    this.audioProgressiveTimer = -1;
    this.audioProgressiveProgress = -1;
    this.audioProgressiveExtends = 0;
    this.profileMarked = false;
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_loading').id);
    this.readyToPlay = false;
    this.previewJobId = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const proxy: PlaybackSource | null =
      await MediaPlaybackService.prepareAuto(this.account, this.item, context,
        (percent: number) => {
          this.updateLoadingProgress(percent);
        }, (jobId: string) => {
          this.previewJobId = jobId;
        });
    if (this.disposed || token !== this.prepareToken) {
      if (proxy !== null) {
        MediaPlaybackService.release(proxy);
      }
      return;
    }
    if (proxy === null) {
      this.compatPreparing = false;
      this.fallbackToCompatible();
      return;
    }
    this.compatPreparing = false;
    this.source = proxy;
    MediaDiagnostics.log('audio', `auto source mode=${proxy.mode} url=${proxy.url.substring(0, 22)}`);
    if (MediaNetworkPolicy.shouldShowCellularNotice()) {
      this.getUIContext().getPromptAction().showToast({
        message: Strings.text($r('app.string.preview_cellular_buffer_limited').id),
        duration: 2500
      });
    }
    this.openPlayer(proxy, false);
    this.loadMetadata(source);
  }

  /** 更新“正在加载”文案与进度 */
  private updateLoadingProgress(percent: number): void {
    const value: number = percent > 0 ? Math.min(100, Math.floor(percent)) : 0;
    this.compatProgress = value;
    this.compatLabel = value > 0
      ? Strings.text($r('app.string.preview_loading_progress').id, [value]) + '%' : Strings.text($r('app.string.preview_loading').id);
  }

  /** 重置播放态 */
  private failedReset(): void {
    this.compatPreparing = false;
    this.compatProgress = 0;
    this.readyToPlay = false;
    this.prepared = false;
    this.buffering = true;
    this.playing = false;
    this.positionMs = 0;
    this.durationMs = 0;
    this.resumeApplied = false;
    this.bufferedMs = 0;
    this.bufferedPercent = 0;
  }

  /** 音频边转源（增长 fMP4） */
  private async attachAudioProgressiveSource(player: media.AVPlayer,
    source: PlaybackSource): Promise<void> {
    const loader: DavMediaLoader | null = MediaPlaybackService.progressiveLoaderOf(source.jobId);
    if (loader === null) {
      throw new Error('audio progressive loader missing');
    }
    const headers: Record<string, string> = {};
    const mediaSource: media.MediaSource | undefined =
      media.createMediaSourceWithUrl('https://progressive.nxtcloud.local/audio.mp4', headers);
    if (mediaSource === undefined) {
      throw new Error('createMediaSourceWithUrl failed');
    }
    mediaSource.setMediaResourceLoaderDelegate(loader);
    await player.setMediaSource(mediaSource, this.playbackStrategy());
  }

  /** 创建播放器 */
  private async openPlayer(source: PlaybackSource, autoPlay: boolean): Promise<void> {
    if (this.disposed || !this.isPageActive()) {
      return;
    }
    MediaDiagnostics.log('audio', `open mode=${source.mode} local=${source.localPath.length} size=${source.totalSize}`);
    MediaPlaybackDiagnostics.updateSource(source.mode,
      source.totalSize > 0 ? source.totalSize : this.item.file.size,
      source.mimeType, MediaNetworkPolicy.bufferSeconds(),
      MediaNetworkPolicy.playingWaterlineSeconds(),
      MediaNetworkPolicy.isUnmetered() ? 'Wi-Fi' : 'cellular');
    this.autoPlayOnPrepared = autoPlay;
    this.readyToPlay = false;
    this.prepared = false;
    this.resumeApplied = false;
    this.bufferedMs = 0;
    this.bufferedPercent = 0;
    this.bufferPollAt = 0;
    this.buffering = true;
    this.networkUnmetered = MediaNetworkPolicy.isUnmetered();
    this.netCheckAt = 0;
    this.releasePlayer();
    try {
      const player: media.AVPlayer = await media.createAVPlayer();
      if (this.disposed) {
        player.release();
        return;
      }
      this.player = player;
      this.registerEvents(player);
      if (source.localPath.length > 0) {
        const file: fileIo.File = fileIo.openSync(source.localPath, fileIo.OpenMode.READ_ONLY);
        this.localFd = file.fd;
        const mediaSource: media.MediaSource | undefined = media.createMediaSourceWithFd({
          fd: file.fd,
          offset: 0,
          length: source.totalSize > 0 ? source.totalSize : undefined
        });
        if (mediaSource === undefined) {
          throw new Error('createMediaSourceWithFd failed');
        }
        await player.setMediaSource(mediaSource, this.playbackStrategy());
      } else if (source.mode === 'progressive') {
        await this.attachAudioProgressiveSource(player, source);
      } else if (source.url.length > 0) {
        const mediaSource: media.MediaSource | undefined =
          media.createMediaSourceWithUrl(source.url, source.headers);
        if (mediaSource === undefined) {
          throw new Error('createMediaSourceWithUrl failed');
        }
        await player.setMediaSource(mediaSource, this.playbackStrategy());
      } else {
        throw new Error('no media source');
      }
    } catch (error) {
      MediaDiagnostics.warn('audio', 'open failed');
      if (this.source.mode === 'direct' && !this.fallbackAttempted) {
        this.fallbackToCompatible();
        return;
      }
      if (this.source.mode === 'progressive') {
        this.fallbackToAudioFull();
        return;
      }
      this.errorText = Strings.text($r('app.string.preview_audio_failed').id);
    }
  }

  /** 音频缓冲看门狗：15s 无恢复则降级/提示 */
  private startAudioBufferingWatchdog(): void {
    this.clearAudioBufferingWatchdog();
    this.bufferingTimer = setTimeout(() => {
      this.bufferingTimer = -1;
      if (this.disposed || this.upgrading || !this.buffering) {
        return;
      }
      MediaDiagnostics.warn('audio', `buffering stalled mode=${this.source.mode}`);
      if (this.source.mode === 'direct') {
        if (this.lastDownloadRate > 0 && this.audioBufferExtends < 1) {
          this.audioBufferExtends = this.audioBufferExtends + 1;
          this.bufferingTimer = setTimeout(() => {
            this.startAudioBufferingWatchdog();
          }, 1);
          return;
        }
        this.fallbackToCompatible();
        return;
      }
      if (this.source.mode === 'progressive') {
        this.fallbackToAudioFull();
        return;
      }
      this.buffering = false;
      this.errorText = Strings.text($r('app.string.preview_stalled').id);
    }, 15000);
  }

  /** 清理音频缓冲看门狗 */
  private clearAudioBufferingWatchdog(): void {
    if (this.bufferingTimer >= 0) {
      clearTimeout(this.bufferingTimer);
      this.bufferingTimer = -1;
    }
  }

  /** 音频边转看门狗：15s 无首帧/进度则完整音频兜底 */
  private startAudioProgressiveWatchdog(): void {
    if (this.audioProgressiveTimer >= 0) {
      clearTimeout(this.audioProgressiveTimer);
    }
    this.audioProgressiveTimer = setTimeout(() => {
      this.audioProgressiveTimer = -1;
      if (this.disposed || this.audioFullTried || this.source.mode !== 'progressive' ||
        this.positionMs > 0) {
        return;
      }
      const progress: number = FfmpegBridge.progressOf(this.source.jobId);
      if (progress > this.audioProgressiveProgress && this.audioProgressiveExtends < 2) {
        this.audioProgressiveProgress = progress;
        this.audioProgressiveExtends = this.audioProgressiveExtends + 1;
        this.startAudioProgressiveWatchdog();
        return;
      }
      MediaDiagnostics.warn('audio', `progressive no first frame progress=${progress}`);
      this.fallbackToAudioFull();
    }, 15000);
  }

  /** 播放策略 */
  private playbackStrategy(): media.PlaybackStrategy {
    const strategy: media.PlaybackStrategy = {
      preferredBufferDuration: MediaNetworkPolicy.bufferSeconds(),
      preferredBufferDurationForPlaying: MediaNetworkPolicy.playingWaterlineSeconds(),
      showFirstFrameOnPrepare: true,
      thresholdForAutoQuickPlay: MediaNetworkPolicy.quickPlayThreshold()
    };
    return strategy;
  }

  /** 事件 */
  private registerEvents(player: media.AVPlayer): void {
    player.on('stateChange', (state: media.AVPlayerState) => {
      MediaDiagnostics.log('audio', `state=${state}`);
      if (state === 'initialized') {
        player.prepare();
      } else if (state === 'prepared') {
        this.prepared = true;
        if (this.source.mode === 'direct' && this.source.jobId.length > 0 && !this.profileMarked) {
          this.profileMarked = true;
          const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
          MediaPlaybackService.markDirectSuccess(this.source.jobId, context).catch((): void => {});
        }
        this.playerDurationMs = player.duration;
        this.positionMs = this.basePositionMs;
        this.durationMs = this.basePositionMs + this.playerDurationMs;
        MediaPlaybackDiagnostics.prepared(this.playerDurationMs, 0, 0);
        this.compatPreparing = false;
        this.buffering = false;
        this.audioBufferExtends = 0;
        this.clearAudioBufferingWatchdog();
        if (this.source.localPath.length > 0) {
          this.bufferedMs = this.durationMs;
        }
        this.refreshBufferInfo();
        this.applyResume();
        if (this.autoPlayOnPrepared && this.isPageActive()) {
          player.play();
        } else {
          this.readyToPlay = true;
        }
      } else if (state === 'playing') {
        this.playing = true;
        this.clearAudioBufferingWatchdog();
        if (this.source.mode === 'progressive') {
          this.startAudioProgressiveWatchdog();
        }
      } else if (state === 'paused') {
        this.playing = false;
        this.saveProgress();
      } else if (state === 'completed') {
        this.playing = false;
        this.positionMs = this.durationMs;
      }
    });
    player.on('timeUpdate', (time: number) => {
      if (!this.scrubbing) {
        this.positionMs = time;
      }
      this.maybeRefreshBuffer();
      this.maybeCheckNetwork();
      MediaPlaybackDiagnostics.updatePosition(this.positionMs, this.bufferedMs,
        this.bufferedBarPercent());
    });
    player.on('durationUpdate', (duration: number) => {
      this.playerDurationMs = duration;
      this.durationMs = this.basePositionMs + duration;
      if (this.source.localPath.length > 0) {
        this.bufferedMs = duration;
      }
      MediaPlaybackDiagnostics.prepared(duration, 0, 0);
    });
    player.on('bufferingUpdate', (infoType: media.BufferingInfoType, value: number) => {
      if (infoType === media.BufferingInfoType.BUFFERING_START) {
        this.buffering = true;
        MediaPlaybackDiagnostics.bufferStart(this.positionMs, this.bufferedMs);
        MediaDiagnostics.log('rebuffer', `mode=${this.source.mode} pos=${this.positionMs} ` +
          `buffered=${this.bufferedMs}`);
        this.startAudioBufferingWatchdog();
      } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
        this.buffering = false;
        this.clearAudioBufferingWatchdog();
        MediaPlaybackDiagnostics.bufferEnd();
      } else if (infoType === media.BufferingInfoType.CACHED_DURATION) {
        if (this.source.localPath.length === 0 && value > this.bufferedMs) {
          this.bufferedMs = value;
        }
      } else if (infoType === media.BufferingInfoType.BUFFERING_PERCENT) {
        if (this.source.localPath.length === 0 && value > this.bufferedPercent) {
          this.bufferedPercent = Math.min(100, value);
        }
      }
    });
    player.on('seekDone', (time: number) => {
      this.positionMs = time;
      this.scrubbing = false;
      this.bufferedMs = 0;
      this.bufferedPercent = 0;
      this.bufferPollAt = 0;
      setTimeout(() => {
        if (!this.disposed) {
          this.refreshBufferInfo();
        }
      }, 300);
    });
    player.on('audioInterrupt', (event: audio.InterruptEvent) => {
      player.pause();
    });
    player.on('error', (error: BusinessError) => {
      this.onPlayerError(error.code);
    });
  }

  /** 续播 */
  private async applyResume(): Promise<void> {
    if (this.resumeApplied || this.player === null) {
      return;
    }
    this.resumeApplied = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let saved: number = this.fallbackResumeMs;
    if (saved <= 0) {
      saved = await PlaybackProgressStore.load(context,
        MediaPlaybackService.progressKey(this.account, this.item));
    }
    const duration: number = this.player.duration > 0 ? this.player.duration : this.durationMs;
    MediaDiagnostics.log('audio', `resume saved=${saved} duration=${duration}`);
    if (saved > 5000 && duration > 0 && saved < duration - 5000) {
      try {
        this.player.seek(saved);
      } catch (error) {
        return;
      }
    }
  }

  /** 保存进度 */
  private saveProgress(): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    const position: number = player.currentTime;
    const duration: number = player.duration;
    if (position <= 5000 || duration <= 0 || position >= duration - 5000) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    PlaybackProgressStore.save(context, MediaPlaybackService.progressKey(this.account, this.item),
      position).catch(() => {
    });
  }

  /** 错误 */
  private onPlayerError(code: number): void {
    if (this.disposed || this.upgrading) {
      return;
    }
    if (code === 5400102 && (this.prepared || this.playing)) {
      return;
    }
    MediaPlaybackDiagnostics.setNote(`error=${code} mode=${this.source.mode}`);
    MediaDiagnostics.error('audio', `code=${code} mode=${this.source.mode}`);
    this.playing = false;
    this.buffering = false;
    this.readyToPlay = false;
    this.prepared = false;
    const kind: string = MediaPlaybackService.errorKind(code);
    if (kind === 'auth') {
      this.errorText = Strings.text($r('app.string.preview_session_expired').id);
      return;
    }
    if (kind === 'network') {
      if (this.source.mode === 'direct' && !this.proxyRetried) {
        this.proxyRetried = true;
        MediaDiagnostics.warn('audio', 'network error, rebuild proxy');
        this.retryAudioDirect();
        return;
      }
      this.errorText = Strings.text($r('app.string.preview_network_failed').id);
      return;
    }
    if (kind === 'codec' && this.source.jobId.length > 0) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      MediaPlaybackService.markPlaybackFailure(this.source.jobId, context,
        this.source.mode === 'direct' ? 'direct' : '').catch((): void => {});
    }
    if (this.source.mode === 'progressive') {
      this.fallbackToAudioFull();
      return;
    }
    if (this.source.mode === 'direct') {
      this.fallbackToCompatible();
      return;
    }
    if (this.source.mode === 'preview') {
      this.errorText = Strings.text($r('app.string.preview_transcode_still_failed').id);
      return;
    }
    this.errorText = Strings.text($r('app.string.preview_cannot_play').id);
  }

  /** 音频网络错误后重建一次代理直连 */
  private async retryAudioDirect(): Promise<void> {
    if (this.disposed) {
      return;
    }
    let resumeMs: number = this.positionMs;
    if (this.player !== null) {
      try {
        resumeMs = this.player.currentTime;
      } catch (error) {
        resumeMs = this.positionMs;
      }
    }
    this.fallbackResumeMs = resumeMs > 0 ? resumeMs : 0;
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    const proxy: PlaybackSource | null =
      await MediaPlaybackService.prepareProxyDirect(this.account, this.item);
    if (this.disposed || token !== this.prepareToken) {
      if (proxy !== null) {
        MediaPlaybackService.release(proxy);
      }
      return;
    }
    if (proxy === null) {
      this.errorText = Strings.text($r('app.string.preview_network_failed').id);
      return;
    }
    this.source = proxy;
    this.openPlayer(proxy, false);
  }

  /** 音频边转失败/卡住：完整音频转码兜底 */
  private async fallbackToAudioFull(): Promise<void> {
    if (this.disposed || this.audioFullTried) {
      return;
    }
    this.audioFullTried = true;
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    MediaPlaybackService.release(this.source);
    this.releasePlayer();
    this.source = createEmptyPlaybackSource();
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_transcoding').id);
    this.readyToPlay = false;
    this.errorText = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const next: PlaybackSource | null = await MediaPlaybackService.preparePreview(
      this.account, this.item, context, (percent: number) => {
        this.updateLoadingProgress(percent);
      }, (jobId: string) => {
        this.previewJobId = jobId;
      }, false, 0, 'audio');
    if (this.disposed || token !== this.prepareToken) {
      if (next !== null) {
        MediaPlaybackService.release(next);
      }
      return;
    }
    if (next === null) {
      this.compatPreparing = false;
      this.errorText = Strings.text($r('app.string.preview_transcode_failed').id);
      return;
    }
    this.compatPreparing = false;
    this.openPlayer(next, false);
  }

  /** 原生直连失败后转码 */
  private async fallbackToCompatible(): Promise<void> {
    if (this.disposed) {
      return;
    }
    if (this.fallbackAttempted) {
      this.errorText = Strings.text($r('app.string.preview_transcode_failed').id);
      return;
    }
    this.fallbackAttempted = true;
    MediaPlaybackDiagnostics.setNote('fallback: audio compatible');
    let resumeMs: number = this.positionMs;
    if (this.player !== null) {
      try {
        resumeMs = this.player.currentTime;
      } catch (error) {
        resumeMs = this.positionMs;
      }
    }
    this.fallbackResumeMs = resumeMs > 0 ? resumeMs : 0;
    this.releasePlayer();
    MediaPlaybackService.release(this.source);
    this.source = createEmptyPlaybackSource();
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_transcoding').id);
    this.readyToPlay = false;
    this.errorText = '';
    const token: number = this.prepareToken + 1;
    this.prepareToken = token;
    this.previewJobId = '';
    this.canceledForInactive = false;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const next: PlaybackSource | null = await MediaPlaybackService.prepareCompatible(
      this.account, this.item, context, (percent: number) => {
        this.updateLoadingProgress(percent);
      }, (jobId: string) => {
        this.previewJobId = jobId;
      });
    if (this.disposed || token !== this.prepareToken) {
      if (next !== null) {
        MediaPlaybackService.release(next);
      }
      return;
    }
    if (next === null) {
      this.compatPreparing = false;
      this.previewJobId = '';
      const blocked: boolean = MediaPlaybackService.consumeCellularTranscodeBlocked();
      if (blocked) {
        MediaPlaybackDiagnostics.setNote('cellular transcode blocked');
      }
      this.errorText = blocked
        ? Strings.text($r('app.string.preview_cellular_transcode_blocked').id)
        : Strings.text($r('app.string.preview_transcode_failed').id);
      return;
    }
    this.previewJobId = '';
    this.compatPreparing = false;
    this.compatProgress = 100;
    this.source = next;
    this.openPlayer(next, false);
  }

  /** 用户主动下载原文件后播放 */
  private async downloadFallback(): Promise<void> {
    if (this.upgrading) {
      return;
    }
    this.errorText = '';
    this.upgrading = true;
    this.compatPreparing = true;
    this.compatProgress = 0;
    this.compatLabel = Strings.text($r('app.string.preview_downloading_media').id);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const previous: PlaybackSource = this.source;
    const next: PlaybackSource | null = await MediaPlaybackService.downloadToCache(this.account,
      this.item, context, (percent: number) => {
        this.compatProgress = percent;
      });
    if (this.disposed) {
      this.upgrading = false;
      return;
    }
    this.upgrading = false;
    this.compatPreparing = false;
    if (next !== null) {
      this.source = next;
      this.openPlayer(next, false);
      MediaPlaybackService.release(previous);
      return;
    }
    this.errorText = Strings.text($r('app.string.preview_download_failed').id);
  }

  /** 播放/暂停 */
  private toggle(): void {
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    if (this.readyToPlay) {
      this.readyToPlay = false;
      player.play();
      return;
    }
    if (this.playing) {
      player.pause();
    } else {
      player.play();
    }
  }

  /** 倍速 */
  private cycleSpeed(): void {
    let index: number = this.speedSteps.indexOf(this.rate);
    index = (index + 1) % this.speedSteps.length;
    this.rate = this.speedSteps[index];
    const player: media.AVPlayer | null = this.player;
    if (player !== null) {
      try {
        player.setPlaybackRate(this.rate);
      } catch (error) {
        return;
      }
    }
  }

  /** 读取元数据与封面 */
  private async loadMetadata(source: PlaybackSource): Promise<void> {
    let extractor: media.AVMetadataExtractor | null = null;
    let fd: number = -1;
    try {
      extractor = await media.createAVMetadataExtractor();
      if (source.localPath.length > 0) {
        const file: fileIo.File = fileIo.openSync(source.localPath, fileIo.OpenMode.READ_ONLY);
        fd = file.fd;
        extractor.fdSrc = { fd: file.fd };
      } else {
        extractor.setUrlSource(source.url, source.headers);
      }
      const metadata: media.AVMetadata = await extractor.fetchMetadata();
      this.metaTitle = metadata.title !== undefined ? metadata.title : '';
      this.metaArtist = metadata.artist !== undefined ? metadata.artist : '';
      this.metaAlbum = metadata.album !== undefined ? metadata.album : '';
      try {
        const picture: image.PixelMap = await extractor.fetchAlbumCover();
        if (picture !== undefined && picture !== null) {
          if (this.cover !== undefined) {
            this.cover.release();
          }
          this.cover = picture;
        }
      } catch (artworkError) {
        // 无封面时忽略
      }
    } catch (error) {
      // 元数据失败不影响播放
    } finally {
      if (extractor !== null) {
        await extractor.release();
      }
      if (fd >= 0) {
        fileIo.closeSync(fd);
      }
    }
  }

  /** 释放播放器 */
  private releasePlayer(): void {
    const player: media.AVPlayer | null = this.player;
    this.player = null;
    if (player !== null) {
      try {
        player.release();
      } catch (error) {
        return;
      }
    }
    if (this.localFd >= 0) {
      try {
        fileIo.closeSync(this.localFd);
      } catch (error) {
        return;
      }
      this.localFd = -1;
    }
  }

  /** 安全区底部 */
  private safeBottom(): number {
    return Math.max(0, this.bottomInset);
  }

  /** 区域宽度 */
  private viewWidth(): number {
    return this.areaWidth > 0 ? this.areaWidth : this.windowWidth;
  }

  /** 区域高度 */
  private viewHeight(): number {
    return this.areaHeight > 0 ? this.areaHeight : this.windowHeight;
  }

  /** 是否为 90°/270° 旋转 */
  private isQuarterTurn(): boolean {
    return this.rotation === 90 || this.rotation === 270;
  }

  /** 旋转后的绘制宽度 */
  private rotatedWidth(): number {
    return this.isQuarterTurn() ? this.viewHeight() : this.viewWidth();
  }

  /** 旋转后的绘制高度 */
  private rotatedHeight(): number {
    return this.isQuarterTurn() ? this.viewWidth() : this.viewHeight();
  }

  /** 音频信息卡宽度 */
  private audioCardWidth(): number {
    return Math.min(420, Math.max(220, this.viewWidth() - 64));
  }

  /** 横屏矮窗口：底部控件更紧凑 */
  private compactLandscape(): boolean {
    return this.viewWidth() > this.viewHeight() && this.viewHeight() < 420;
  }

  /** 纵向空间偏紧：缩小信息卡，避免与底部控件重叠 */
  private compactHeight(): boolean {
    return this.viewHeight() < 460;
  }

  /** 底部安全区间距：紧凑横屏时收窄 */
  private bottomGap(): number {
    return this.compactLandscape() ? 8 : PREVIEW_BOTTOM_GAP;
  }

  /** 音频进度条顶部位置（与视频一致） */
  private audioProgressTop(): number {
    return Math.max(0,
      this.viewHeight() - this.safeBottom() - this.bottomGap() - PREVIEW_PROGRESS_HEIGHT);
  }

  /** 缓冲段占进度条的比例（%）：与已播放段同用绝对时间轴 */
  private bufferedBarPercent(): number {
    return MediaBufferMath.percent(this.positionMs, this.bufferedMs,
      this.durationMs, this.bufferedPercent);
  }

  /** 进度条拖动开始：实时预览时间 */
  private scrubStart(value: number): void {
    this.scrubbing = true;
    this.onScrubState(true);
    this.positionMs = value;
  }

  /** 进度条拖动中：仅更新时间，不立即 seek */
  private scrubMove(value: number): void {
    this.positionMs = value;
  }

  /** 进度条拖动结束：松手才按整秒 seek（按可播放起点偏移） */
  private scrubEnd(value: number): void {
    this.positionMs = value;
    this.scrubbing = false;
    this.onScrubState(false);
    const player: media.AVPlayer | null = this.player;
    if (player !== null) {
      player.seek(Math.max(0, Math.floor(value - this.basePositionMs)));
    }
  }

  /** 节流刷新缓冲信息 */
  private maybeRefreshBuffer(): void {
    const now: number = Date.now();
    if (now - this.bufferPollAt < 1000) {
      return;
    }
    this.bufferPollAt = now;
    this.refreshBufferInfo();
  }

  /** 每 5 秒检查网络变化，动态更新缓冲策略 */
  private maybeCheckNetwork(): void {
    const now: number = Date.now();
    if (now - this.netCheckAt < 5000) {
      return;
    }
    this.netCheckAt = now;
    const unmetered: boolean = MediaNetworkPolicy.isUnmetered();
    if (unmetered === this.networkUnmetered) {
      return;
    }
    this.networkUnmetered = unmetered;
    const player: media.AVPlayer | null = this.player;
    if (player !== null && (this.prepared || this.playing)) {
      player.setPlaybackStrategy(this.playbackStrategy()).catch(() => {
      });
      if (!unmetered) {
        this.getUIContext().getPromptAction().showToast({
          message: Strings.text($r('app.string.preview_cellular_buffer_limited').id),
          duration: 2500
        });
      }
    }
  }

  /** 码率/解码健康提示（不自动降画质） */
  private checkPlaybackHealth(proxyRateBps: number, playerBufferSec: number): void {
    const now: number = Date.now();
    if (Math.abs(this.positionMs - this.healthPositionMs) >= 250) {
      this.healthPositionMs = this.positionMs;
      this.lastPositionChangeAt = now;
    }
    if (this.mediaBitrateBps <= 0 || proxyRateBps <= 0) {
      this.lowRateCount = 0;
      return;
    }
    if (proxyRateBps * 8 < this.mediaBitrateBps * 0.9) {
      this.lowRateCount = this.lowRateCount + 1;
    } else {
      this.lowRateCount = 0;
    }
    if (this.lowRateCount >= 3 && !this.bandwidthWarned) {
      this.bandwidthWarned = true;
      this.getUIContext().getPromptAction().showToast({
        message: Strings.text($r('app.string.preview_bandwidth_low').id),
        duration: 3000
      });
    }
    if (this.playing && this.lastPositionChangeAt > 0 &&
      now - this.lastPositionChangeAt > 5000 && playerBufferSec > 3 &&
      proxyRateBps * 8 >= this.mediaBitrateBps * 0.8 && !this.decodeWarned) {
      this.decodeWarned = true;
      this.getUIContext().getPromptAction().showToast({
        message: Strings.text($r('app.string.preview_decode_bottleneck').id),
        duration: 3000
      });
    }
  }

  /** 通过官方 getPlaybackInfo 读取缓冲时长（秒） */
  private async refreshBufferInfo(): Promise<void> {
    if (this.bufferPollBusy || this.source.localPath.length > 0) {
      return;
    }
    const player: media.AVPlayer | null = this.player;
    if (player === null) {
      return;
    }
    this.bufferPollBusy = true;
    try {
      const info: media.PlaybackInfo = await player.getPlaybackInfo();
      const rateRaw: Object | undefined = info[media.PlaybackInfoKey.AVG_DOWNLOAD_RATE];
      const bufferRaw: Object | undefined = info[media.PlaybackInfoKey.BUFFER_DURATION];
      const downloadRaw: Object | undefined = info[media.PlaybackInfoKey.IS_DOWNLOADING];
      const rate: number = typeof rateRaw === 'number' ? rateRaw : -1;
      const playerBufferSec: number = typeof bufferRaw === 'number' ? bufferRaw : -1;
      const downloading: number = typeof downloadRaw === 'number' ? downloadRaw : -1;
      MediaPlaybackDiagnostics.info(rate, playerBufferSec, downloading);
      this.lastDownloadRate = rate;
      if (this.source.mode === 'direct') {
        const proxyRate: number = MediaPlaybackService.proxyBytesPerSec(this.source.jobId);
        MediaPlaybackDiagnostics.setProxyRate(proxyRate);
        MediaPlaybackDiagnostics.setCacheHits(MediaPlaybackService.proxyCacheHits(this.source.jobId));
        const delivery = MediaPlaybackService.proxyDelivery(this.source.jobId);
        if (delivery !== null) {
          MediaPlaybackDiagnostics.setDelivery(delivery.pushState,
            delivery.playerRangeRequests, delivery.sentBytes);
        }
        this.checkPlaybackHealth(proxyRate, playerBufferSec);
      }
      if (typeof bufferRaw === 'number' && bufferRaw >= 0) {
        const next: number = bufferRaw * 1000;
        if (next > this.bufferedMs + 500) {
          this.bufferedMs = next;
        }
      }
    } catch (error) {
      return;
    } finally {
      this.bufferPollBusy = false;
    }
  }

  /** 音频播放/倍速按钮顶部位置（与视频一致） */
  private audioActionTop(): number {
    return this.audioProgressTop() - 56;
  }

  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  private onErrorTextChanged(): void {
    this.onContentFailed(this.errorText.length > 0);
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.cover !== undefined) {
        Stack({ alignContent: Alignment.Center }) {
          Image(this.cover)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .blur(28)
            .opacity(0.55)
        }
        .width(this.rotatedWidth())
        .height(this.rotatedHeight())
        .rotate({ angle: this.rotation, centerX: '50%', centerY: '50%' })
      }

      Column()
        .width('100%')
        .height('100%')
        .onClick(() => this.onToggleChrome())

      if (this.errorText.length > 0) {
        Column({ space: 12 }) {
          Image($r('app.media.ic_file_audio'))
            .width(40)
            .height(40)
            .fillColor(AppTheme.textTertiary)
          Text($r('app.string.preview_audio_failed'))
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.textPrimary)
          Text(this.errorText)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textSecondary)
            .textAlign(TextAlign.Center)
            .padding({ left: 32, right: 32 })
          Row({ space: 10 }) {
            Button($r('app.string.common_retry'))
              .height(34)
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textPrimary)
              .backgroundColor(AppTheme.previewControlBackground)
              .border({ width: 1, color: AppTheme.previewControlBorder })
              .borderRadius(17)
              .padding({ left: 18, right: 18 })
              .onClick(() => this.prepare())
            Button($r('app.string.preview_download_to_play'))
              .height(34)
              .fontSize(AppType.captionLg)
              .fontColor(Color.White)
              .backgroundColor(AppTheme.accent)
              .borderRadius(17)
              .padding({ left: 18, right: 18 })
              .onClick(() => this.downloadFallback())
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .onClick(() => this.onRevealChrome())
      } else if (!this.fullscreen || this.chromeVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column({ space: this.compactHeight() ? 10 : 18 }) {
            Stack({ alignContent: Alignment.Center }) {
            if (this.cover !== undefined) {
              Image(this.cover)
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Contain)
                .borderRadius(32)
            } else {
              Image($r('app.media.ic_file_audio'))
                .width(58)
                .height(58)
            }
            if (this.readyToPlay) {
              Stack() {
                SymbolGlyph($r('sys.symbol.play_fill'))
                  .fontSize(AppType.displaySm)
                  .fontColor([Color.White])
              }
              .width(52)
              .height(52)
              .borderRadius(26)
              .backgroundColor('rgba(24, 24, 24, 0.72)')
              .border({ width: 1, color: 'rgba(255, 255, 255, 0.18)' })
              .hoverEffect(HoverEffect.Highlight)
              .focusable(true)
              .stateStyles({
                focused: {
                  .border({ width: 2, color: Color.White })
                }
              })
              .accessibilityText($r('app.string.preview_play'))
              .onHover((isHover: boolean) => {
                setHandCursor(isHover);
              })
              .onKeyEvent((event: KeyEvent) => {
                if (isActivateKey(event)) {
                  this.toggle();
                  return true;
                }
                return false;
              })
              .onClick(() => this.toggle())
            }
          }
          .width(this.compactHeight() ? 84 : 112)
          .height(this.compactHeight() ? 84 : 112)
          .borderRadius(32)
          .backgroundColor(AppTheme.surfaceAlt)
          .border({ width: 1, color: AppTheme.previewControlBorder })
          .clip(true)

          Text(this.metaTitle.length > 0 ? this.metaTitle : albumPhotoDisplayName(this.item.file))
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(2)
            .textAlign(TextAlign.Center)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 28, right: 28 })
          Text(this.metaArtist.length > 0 ? this.metaArtist : formatBytes(this.item.file.size))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textSecondary)
          if (this.metaAlbum.length > 0) {
            Text(this.metaAlbum)
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
          }
          }
          .width(this.audioCardWidth())
        }
        .width(this.rotatedWidth())
        .height(this.rotatedHeight())
          .rotate({ angle: this.rotation, centerX: '50%', centerY: '50%' })

        if (this.compatPreparing) {
          Column({ space: 8 }) {
            Progress({ value: this.compatProgress, total: 100, type: ProgressType.Linear })
              .width(160)
              .height(4)
              .color(AppTheme.accent)
            Text(this.compatLabel)
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
          }
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .borderRadius(12)
          .backgroundColor(AppTheme.previewControlBackground)
          .border({ width: 1, color: AppTheme.previewControlBorder })
        }
      }
    if (this.prepared && !this.readyToPlay && this.chromeVisible && this.errorText.length === 0) {
      Column()
        .width('100%')
        .height(160)
        .linearGradient({
          angle: 180,
          colors: [['rgba(0, 0, 0, 0)', 0.0], ['rgba(0, 0, 0, 0.55)', 1.0]]
        })
        .position({ x: 0, y: this.viewHeight() - this.safeBottom() - 160 })
        .hitTestBehavior(HitTestMode.None)

      Row({ space: 10 }) {
        Text(previewTimeText(this.positionMs))
          .fontSize(AppType.caption)
          .fontColor('rgba(255, 255, 255, 0.78)')
        Column() {
          MediaProgressBar({
            positionMs: this.positionMs,
            durationMs: this.durationMs,
            basePositionMs: this.basePositionMs,
            onScrubStart: (value: number): void => {
              this.scrubStart(value);
            },
            onScrubMove: (value: number): void => {
              this.scrubMove(value);
            },
            onScrubEnd: (value: number): void => {
              this.scrubEnd(value);
            }
          })
        }
        .layoutWeight(1)
        .height(22)
        Text(previewTimeText(this.durationMs))
          .fontSize(AppType.caption)
          .fontColor('rgba(255, 255, 255, 0.78)')
      }
      .width(this.viewWidth() - this.leftInset - this.rightInset - 32)
      .height(28)
      .alignItems(VerticalAlign.Center)
      .position({ x: this.leftInset + 16, y: this.audioProgressTop() })

      Stack() {
        SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
          .fontSize(20)
          .fontColor([Color.White])
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .backgroundColor('rgba(24, 24, 24, 0.55)')
      .border({ width: 1, color: 'rgba(255, 255, 255, 0.16)' })
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .stateStyles({
        focused: {
          .border({ width: 2, color: Color.White })
        }
      })
      .accessibilityText(this.playing
        ? Strings.text($r('app.string.preview_pause').id) : Strings.text($r('app.string.preview_play').id))
      .onHover((isHover: boolean) => {
        setHandCursor(isHover);
      })
      .onKeyEvent((event: KeyEvent) => {
        if (isActivateKey(event)) {
          this.toggle();
          return true;
        }
        return false;
      })
      .onClick(() => this.toggle())
      .position({ x: this.leftInset + 16, y: this.audioActionTop() })

      Row() {
        Text(`${this.rate}x`)
          .fontSize(AppType.captionLg)
          .fontColor(Color.White)
      }
      .width(66)
      .height(34)
      .justifyContent(FlexAlign.Center)
      .borderRadius(17)
      .backgroundColor('rgba(24, 24, 24, 0.55)')
      .border({ width: 1, color: 'rgba(255, 255, 255, 0.16)' })
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .stateStyles({
        focused: {
          .border({ width: 2, color: Color.White })
        }
      })
      .accessibilityText($r('app.string.preview_speed'))
      .onHover((isHover: boolean) => {
        setHandCursor(isHover);
      })
      .onKeyEvent((event: KeyEvent) => {
        if (isActivateKey(event)) {
          this.cycleSpeed();
          return true;
        }
        return false;
      })
      .onClick(() => this.cycleSpeed())
      .position({ x: this.leftInset + 70, y: this.audioActionTop() + 5 })

      if (this.buffering) {
        LoadingProgress()
          .width(24)
          .height(24)
          .color(Color.White)
          .position({
            x: this.viewWidth() - this.rightInset - 40,
            y: this.audioActionTop() + 5
          })
      }
    }
    }
    .width('100%')
    .height('100%')
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.areaWidth = Number(newValue.width);
      this.areaHeight = Number(newValue.height);
    })
    .backgroundColor(AppTheme.previewBackground)
  }

}
