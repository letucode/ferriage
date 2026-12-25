/**
 * 媒体播放源编排。
 * 负责：WebDAV 源解析、远程音视频完整转码为本地 MP4、兼容产物缓存、
 * 进度上报与生命周期释放；本地文件直接返回播放源。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { FileKind } from '../common/Theme';
import { AccountIdentity } from '../common/AccountIdentity';
import { CloudAccount, CloudFile } from '../model/Models';
import { PreviewItem } from '../view/components/preview/PreviewTypes';
import { AdaptiveRangePolicy } from './AdaptiveRangePolicy';
import { CloudService } from './CloudService';
import { createEmptyFfmpegProbe, FfmpegBridge, FfmpegProbeInfo } from './FfmpegBridge';
import { FileLookupResult, FileSearchService } from './FileSearchService';
import { HttpBinaryResult, HttpService } from './HttpService';
import { MediaDiagnostics } from './MediaDiagnostics';
import { MediaPlaybackDiagnostics } from './MediaPlaybackDiagnostics';
import { MediaNetworkPolicy } from './MediaNetworkPolicy';
import { MediaStreamServer, StreamDeliveryDiag, StreamSource, StreamTuning } from './MediaStreamServer';
import { DavMediaLoader } from './DavMediaLoader';
import { DeviceMediaProfile, DeviceMediaProfileStore } from './DeviceMediaProfile';

/** 播放源 */
export interface PlaybackSource {
  /** 直连地址；本地文件为空 */
  url: string;
  /** 本地文件路径；远程为空 */
  localPath: string;
  /** 请求头（AVPlayer MediaSource 使用） */
  headers: Record<string, string>;
  /** 请求头文本（FFmpeg 使用，CRLF 结尾） */
  headersText: string;
  /** 媒体类型 */
  mimeType: string;
  /** 总大小（未知时为 0） */
  totalSize: number;
  /** direct / local / preview / download / system */
  mode: string;
  /** 完整转码断点：输出对应的原始起始毫秒（0 表示从头） */
  startMs: number;
  jobId: string;
  cached: boolean;
}

/** 兼容处理方案 */
export interface CompatPlan {
  /** 是否可直连播放 */
  direct: boolean;
  /** direct | remux | copyvideo | copyaudio | alltranscode | audio */
  mode: string;
  videoOk: boolean;
  audioOk: boolean;
  containerOk: boolean;
  reason: string;
}

/** 空播放源 */
export function createEmptyPlaybackSource(): PlaybackSource {
  return {
    url: '',
    localPath: '',
    headers: {},
    headersText: '',
    mimeType: 'video/mp4',
    totalSize: 0,
    mode: '',
    startMs: 0,
    jobId: '',
    cached: false
  };
}

/** 缓存 sidecar 元数据 */
interface CompatCacheMeta {
  serverUrl: string;
  userId: string;
  fileId: string;
  path: string;
  size: number;
  modifiedAt: number;
  etag: string;
  kind: string;
  profile: string;
  createdAt: number;
  /** 完整转码输出对应的原始起始毫秒 */
  startMs: number;
}

/** 可复用的断点缓存 */
interface ResumeCacheHit {
  path: string;
  startMs: number;
}

/** 远程媒体元数据状态 */
interface RemoteMediaStatus {
  file: CloudFile | null;
  notFound: boolean;
  unavailable: boolean;
}

/** 并行下载共享状态 */
interface ParallelDownloadState {
  nextOffset: number;
  completed: number;
  failed: boolean;
}

/** 兼容产物上限 */
const COMPAT_MAX_BYTES: number = 2 * 1024 * 1024 * 1024;
const COMPAT_TTL: number = 14 * 24 * 60 * 60 * 1000;
const COMPAT_PROFILE_VERSION: string = 'smart-video-v2';

/** 播放源编排 */
/** 边转边播会话：把 ffmpeg 任务、本地代理源、增长文件加载器与产物路径绑定在一起 */
class ProgressiveSession {
  /** ffmpeg 任务 id */
  jobId: string = '';
  /** 本地代理 token；任务结束或会话释放时归还 */
  proxyToken: string = '';
  /** fragmented MP4 产物路径 */
  outputPath: string = '';
  /** 完成标记 */
  markerPath: string = '';
  /** 元数据 sidecar */
  metaPath: string = '';
  /** 归属账号与条目（缓存使用） */
  account: CloudAccount | null = null;
  item: PreviewItem | null = null;
  /** 增长文件加载器（播放器绑定用） */
  loader: DavMediaLoader | null = null;
  /** 任务是否已成功完成 */
  done: boolean = false;
  /** audio | video */
  kind: string = 'video';
}

export class MediaPlaybackService {
  /** 总开关：设为 false 即退回「本地代理 + AVTranscoder」 */
  static FFMPEG_ENABLED: boolean = true;
  /** 智能路由总开关 */
  static SMART_ROUTING: boolean = true;
  private static activeJobId: string = '';
  /** 探测结果缓存：key=账号|fileId|path|size|etag，避免重复直连时反复 probe 联网 */
  private static readonly probeCache: Map<string, FfmpegProbeInfo> =
    new Map<string, FfmpegProbeInfo>();
  /** 本次代理/job 的 probe 结果，用于成功/失败回写画像 */
  private static readonly probeByJobId: Map<string, FfmpegProbeInfo> =
    new Map<string, FfmpegProbeInfo>();
  private static readonly kindByJobId: Map<string, string> = new Map<string, string>();
  private static readonly planModeByJobId: Map<string, string> = new Map<string, string>();
  /** 边转边播：ffmpeg jobId 到增长文件加载器 */
  private static readonly progressiveSessions: Map<string, ProgressiveSession> =
    new Map<string, ProgressiveSession>();
  /** 最近一次完整转码是否被蜂窝门禁拦截 */
  private static cellularTranscodeBlocked: boolean = false;

  /** 解析初始播放源 */
  static async resolve(account: CloudAccount, item: PreviewItem): Promise<PlaybackSource> {
    if (item.localPath.length > 0 && MediaPlaybackService.exists(item.localPath)) {
      const size: number = MediaPlaybackService.statSize(item.localPath);
      return {
        url: '',
        localPath: item.localPath,
        headers: {},
        headersText: '',
        mimeType: item.file.mimeType,
        totalSize: size > 0 ? size : item.file.size,
        mode: 'local',
        startMs: 0,
        jobId: '',
        cached: true
      };
    }
    let url: string = item.videoUrl;
    if (url.length === 0 && item.file.path.length > 0) {
      url = CloudService.fileUrl(account, item.file.path);
    }
    if (url.length === 0) {
      return createEmptyPlaybackSource();
    }
    return {
      url: url,
      localPath: '',
      headers: MediaPlaybackService.headersFor(account),
      headersText: MediaPlaybackService.headersTextFor(account),
      mimeType: item.file.mimeType.length > 0
        ? item.file.mimeType : (item.kind === FileKind.Audio ? 'audio/mp4' : 'video/mp4'),
      totalSize: item.file.size,
      mode: 'direct',
      startMs: 0,
      jobId: '',
      cached: false
    };
  }

  /**
   * 代理直连：远程 URL 经 MediaStreamServer 并行 Range 转发，
   * AVPlayer 只访问 127.0.0.1，避免其原生 Range 在部分服务器上停滞。
   */
  static async prepareProxyDirect(account: CloudAccount,
    item: PreviewItem): Promise<PlaybackSource | null> {
    if (MediaNetworkPolicy.isForceProgressive()) {
      MediaDiagnostics.log('direct', 'force progressive test');
      return null;
    }
    const direct: PlaybackSource = await MediaPlaybackService.resolve(account, item);
    if (direct.localPath.length > 0 || direct.url.length === 0) {
      return null;
    }
    const proxy: StreamSource = await MediaStreamServer.shared().registerProxy(
      account, item.file, direct.url);
    if (proxy.url.length === 0) {
      return null;
    }
    MediaDiagnostics.log('direct', `proxy ${proxy.url.substring(0, 22)}`);
    return {
      url: proxy.url,
      localPath: '',
      headers: {},
      headersText: '',
      mimeType: direct.mimeType.length > 0
        ? direct.mimeType : (item.kind === FileKind.Audio ? 'audio/mp4' : 'video/mp4'),
      totalSize: direct.totalSize,
      mode: 'direct',
      startMs: 0,
      jobId: proxy.token,
      cached: false
    };
  }

  /** 代理直连源 */
  private static directSourceOf(direct: PlaybackSource, proxy: StreamSource,
    item: PreviewItem): PlaybackSource {
    return {
      url: proxy.url,
      localPath: '',
      headers: {},
      headersText: '',
      mimeType: direct.mimeType.length > 0
        ? direct.mimeType : (item.kind === FileKind.Audio ? 'audio/mp4' : 'video/mp4'),
      totalSize: direct.totalSize,
      mode: 'direct',
      startMs: 0,
      jobId: proxy.token,
      cached: false
    };
  }

  /** 按类型/码率选择代理 Range 参数 */
  private static tuningFor(kind: string, bitrateBps: number): StreamTuning {
    if (kind === 'audio') {
      return {
        blockBytes: 256 * 1024,
        downloadChunkBytes: 1024 * 1024,
        cacheLimitBytes: 16 * 1024 * 1024,
        readAheadBytes: 8 * 1024 * 1024,
        maxConcurrentRanges: 2
      };
    }
    if (bitrateBps >= 20 * 1000 * 1000) {
      return {
        blockBytes: 1024 * 1024,
        downloadChunkBytes: 8 * 1024 * 1024,
        cacheLimitBytes: 64 * 1024 * 1024,
        readAheadBytes: 32 * 1024 * 1024,
        maxConcurrentRanges: 4
      };
    }
    return {
      blockBytes: 512 * 1024,
      downloadChunkBytes: 4 * 1024 * 1024,
      cacheLimitBytes: 32 * 1024 * 1024,
      readAheadBytes: 16 * 1024 * 1024,
      maxConcurrentRanges: 4
    };
  }

  /**
   * 统一初始入口：设备画像 → 代理 → probe → 路由 → 直连/边转/完整转码。
   */
  static async prepareAuto(account: CloudAccount, item: PreviewItem,
    context: common.UIAbilityContext,
    onProgress: (percent: number) => void,
    onJobStarted: (jobId: string) => void): Promise<PlaybackSource | null> {
    if (!MediaPlaybackService.SMART_ROUTING) {
      return await MediaPlaybackService.prepareProxyDirect(account, item);
    }
    await DeviceMediaProfileStore.ensure(context);
    const direct: PlaybackSource = await MediaPlaybackService.resolve(account, item);
    if (direct.localPath.length > 0) {
      return direct;
    }
    if (direct.url.length === 0) {
      return null;
    }
    const proxy: StreamSource = await MediaStreamServer.shared().registerProxy(
      account, item.file, direct.url);
    if (proxy.url.length === 0) {
      return null;
    }
    const defaultKind: string = item.kind === FileKind.Audio ? 'audio' : 'video';
    MediaStreamServer.shared().setStreamTuning(proxy.token,
      MediaPlaybackService.tuningFor(defaultKind, 0));
    const probe: FfmpegProbeInfo =
      await MediaPlaybackService.cachedProbe(account, item, proxy.url, '');
    let kind: string = defaultKind;
    if (probe.ok && !probe.hasVideo && probe.hasAudio) {
      kind = 'audio';
    }
    const plan: CompatPlan = await MediaPlaybackService.routePlan(probe, kind);
    MediaPlaybackService.probeByJobId.set(proxy.token, probe);
    MediaPlaybackService.kindByJobId.set(proxy.token, kind);
    MediaPlaybackService.planModeByJobId.set(proxy.token, plan.mode);
    const bitrate: number = probe.durationMs > 0 && item.file.size > 0
      ? item.file.size * 8 * 1000 / probe.durationMs : 0;
    MediaStreamServer.shared().setStreamTuning(proxy.token,
      MediaPlaybackService.tuningFor(kind, bitrate));
    MediaPlaybackDiagnostics.setRoute(kind, plan.mode, plan.reason, probe.container,
      probe.videoCodec, probe.audioCodec);
    MediaStreamServer.shared().resetDeliveryStats(proxy.token);
    MediaDiagnostics.log('route',
      `kind=${kind} container=${probe.container} v=${probe.videoCodec} ` +
      `a=${probe.audioCodec} plan=${plan.mode} reason=${plan.reason}`);
    if (plan.direct && !MediaNetworkPolicy.isForceProgressive()) {
      MediaStreamServer.shared().prefetchHead(proxy.token,
        kind === 'audio' ? 1024 * 1024 : 2 * 1024 * 1024);
      return MediaPlaybackService.directSourceOf(direct, proxy, item);
    }
    if (kind === 'video') {
      const progressive: PlaybackSource | null = await MediaPlaybackService.startProgressiveVideo(
        account, item, context, onProgress, onJobStarted, proxy, probe, plan);
      if (progressive !== null) {
        return progressive;
      }
    } else {
      const audioProgressive: PlaybackSource | null =
        await MediaPlaybackService.startProgressiveAudio(account, item, context,
          onProgress, onJobStarted, proxy, probe, plan);
      if (audioProgressive !== null) {
        return audioProgressive;
      }
    }
    MediaStreamServer.shared().release(proxy.token);
    return await MediaPlaybackService.preparePreview(account, item, context,
      onProgress, onJobStarted, false, 0, kind);
  }

  /** 探测缓存 key */
  private static probeKeyOf(account: CloudAccount, item: PreviewItem): string {
    const etag: string = MediaPlaybackService.normalizeEtag(item.file.etag);
    return `${AccountIdentity.accountId(account)}|${item.id}|${item.file.path}|` +
      `${item.file.size}|${etag}`;
  }

  /** 已知不可直连（来自 probe 缓存），用于跳过无效代理尝试 */
  static async cachedNeedsTranscode(account: CloudAccount, item: PreviewItem): Promise<boolean> {
    const probe: FfmpegProbeInfo | undefined =
      MediaPlaybackService.probeCache.get(MediaPlaybackService.probeKeyOf(account, item));
    if (probe === undefined) {
      return false;
    }
    const kind: string = item.kind === FileKind.Audio ? 'audio' : 'video';
    const plan: CompatPlan = await MediaPlaybackService.routePlan(probe, kind);
    return !plan.direct;
  }

  /** 带缓存的 probe：命中直接返回，仅缓存成功结果 */
  private static async cachedProbe(account: CloudAccount, item: PreviewItem,
    url: string, headersText: string): Promise<FfmpegProbeInfo> {
    const key: string = MediaPlaybackService.probeKeyOf(account, item);
    const cached: FfmpegProbeInfo | undefined = MediaPlaybackService.probeCache.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const probe: FfmpegProbeInfo = await MediaPlaybackService.probeWithTimeout(url, headersText);
    if (probe.ok) {
      MediaPlaybackService.probeCache.set(key, probe);
    }
    return probe;
  }

  /** 2 秒超时 probe；超时/异常返回空结果，不缓存失败 */
  private static async probeWithTimeout(url: string, headersText: string): Promise<FfmpegProbeInfo> {
    let timer: number = -1;
    const timeoutTask: Promise<FfmpegProbeInfo> = new Promise<FfmpegProbeInfo>(
      (resolve: (value: FfmpegProbeInfo) => void) => {
        timer = setTimeout(() => {
          resolve(createEmptyFfmpegProbe());
        }, 2000);
      });
    try {
      const result: FfmpegProbeInfo = await Promise.race([
        FfmpegBridge.probe(url, headersText), timeoutTask
      ]);
      return result;
    } catch (error) {
      return createEmptyFfmpegProbe();
    } finally {
      if (timer >= 0) {
        clearTimeout(timer);
      }
    }
  }

  /**
   * 路由：先判断音视频编码，再判断容器。
   * 编码都支持且仅容器不支持 → remux；单轨编码不支持 → 只转该轨。
   */
  static async routePlan(probe: FfmpegProbeInfo, kind: string): Promise<CompatPlan> {
    if (!probe.ok) {
      return {
        direct: true, mode: 'direct', videoOk: true, audioOk: true,
        containerOk: true, reason: 'probe-failed'
      };
    }
    const containerOk: boolean =
      DeviceMediaProfileStore.containerAllowed(kind, probe.container);
    if (!probe.hasVideo) {
      if (!probe.hasAudio) {
        return {
          direct: false, mode: 'alltranscode', videoOk: false, audioOk: false,
          containerOk: containerOk, reason: 'no-streams'
        };
      }
      const audioOnlyOk: boolean =
        DeviceMediaProfileStore.audioCodecAllowed(probe.audioCodec);
      const directOnlyAudio: boolean = audioOnlyOk && containerOk;
      return {
        direct: directOnlyAudio,
        mode: directOnlyAudio ? 'direct' : 'audio',
        videoOk: false,
        audioOk: audioOnlyOk,
        containerOk: containerOk,
        reason: directOnlyAudio ? 'direct' : (audioOnlyOk ? 'container' : 'audio')
      };
    }
    const videoOk: boolean = DeviceMediaProfileStore.videoCodecAllowed(probe.videoCodec);
    const audioOk: boolean = !probe.hasAudio ||
      DeviceMediaProfileStore.audioCodecAllowed(probe.audioCodec);
    const direct: boolean = videoOk && audioOk && containerOk;
    let mode: string = 'alltranscode';
    let reason: string = 'both-codecs';
    if (direct) {
      mode = 'direct';
      reason = 'direct';
    } else if (videoOk && audioOk) {
      mode = 'remux';
      reason = 'container';
    } else if (videoOk) {
      mode = 'copyvideo';
      reason = 'audio-codec';
    } else if (audioOk) {
      mode = 'copyaudio';
      reason = 'video-codec';
    }
    return {
      direct: direct, mode: mode, videoOk: videoOk, audioOk: audioOk,
      containerOk: containerOk, reason: reason
    };
  }

  /**
   * 预览兼容：远程音视频统一完整转码为 H.264 + AAC + MP4。
   * startMs>0 时从该位置开始断点转码，输出时间线由 native 归零。
   * 转码完成后返回本地文件；失败由界面提示“下载后播放”。
   */
  static async preparePreview(account: CloudAccount, item: PreviewItem,
    context: common.UIAbilityContext,
    onProgress: (percent: number) => void,
    onJobStarted: (jobId: string) => void = (jobId: string): void => {},
    forceTranscode: boolean = false, startMs: number = 0,
    kindOverride: string = ''): Promise<PlaybackSource | null> {
    MediaPlaybackService.cellularTranscodeBlocked = false;
    if (!MediaPlaybackService.FFMPEG_ENABLED || !FfmpegBridge.isAvailable()) {
      return null;
    }
    const direct: PlaybackSource = await MediaPlaybackService.resolve(account, item);
    if (direct.url.length === 0 && direct.localPath.length === 0) {
      return null;
    }
    MediaPlaybackService.trimCache(context, account);
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (error) {
      return null;
    }

    const kind: string = kindOverride.length > 0
      ? kindOverride : (item.kind === FileKind.Audio ? 'audio' : 'video');
    const prefix: string = forceTranscode ? 'preview_transcode' : 'preview';
    const resumeStart: number = kind === 'video' && startMs >= 30000 ? startMs : 0;
    const startSuffix: string = resumeStart > 0 ? `_at${Math.floor(resumeStart / 1000)}` : '';
    const baseKey: string = `${prefix}_${kind}_${MediaPlaybackService.hashOf(
      `${AccountIdentity.accountId(account)}|${item.id}|${item.file.path}`)}`;
    const key: string = `${baseKey}${startSuffix}`;
    const outputPath: string = `${dir}/${key}.mp4`;
    const markerPath: string = `${outputPath}.ok`;
    const metaPath: string = `${outputPath}.meta`;
    if (resumeStart > 0) {
      const reusable: ResumeCacheHit | null =
        await MediaPlaybackService.findReusableResumeCache(dir, baseKey, resumeStart,
          account, item, kind);
      if (reusable !== null) {
        MediaDiagnostics.log('compat',
          `resume cache hit start=${reusable.startMs} request=${resumeStart}`);
        return MediaPlaybackService.localSource(reusable.path,
          kind === 'audio' ? 'audio/mp4' : 'video/mp4', 'local', reusable.startMs);
      }
    }
    const valid: boolean = await MediaPlaybackService.isCacheValid(account, item, kind,
      outputPath, markerPath, metaPath);
    if (valid) {
      onProgress(100);
      MediaDiagnostics.log('compat', `cache hit ${kind}`);
      const meta: CompatCacheMeta | null = MediaPlaybackService.readCompatMeta(metaPath);
      return MediaPlaybackService.localSource(outputPath,
        kind === 'audio' ? 'audio/mp4' : 'video/mp4', 'local',
        meta !== null && meta.startMs !== undefined ? meta.startMs : 0);
    }
    // 蜂窝下大文件且输入为远程：不自动完整转码，避免绕过缓冲限制产生大流量
    if (direct.localPath.length === 0 &&
      !MediaNetworkPolicy.allowsFullTranscode(item.file.size)) {
      MediaPlaybackService.cellularTranscodeBlocked = true;
      MediaDiagnostics.warn('compat',
        `cellular full transcode blocked size=${item.file.size}`);
      return null;
    }
    if (resumeStart > 0) {
      MediaPlaybackService.trimResumeCaches(dir, baseKey);
    }
    // 先确认未命中再淘汰，避免把刚命中的缓存当作最旧项删除
    MediaPlaybackService.trimCache(context, account);
    MediaPlaybackService.removeFile(outputPath);
    MediaPlaybackService.removeFile(markerPath);
    MediaPlaybackService.removeFile(metaPath);
    MediaPlaybackService.removeFile(`${outputPath}.start`);

    if (direct.localPath.length > 0) {
      const localResult: number = await MediaPlaybackService.runTranscodeJob(account, item,
        key, kind, outputPath, markerPath, metaPath, direct.localPath, '', 'local', 0, 100,
        onJobStarted, onProgress, !forceTranscode, resumeStart);
      return localResult === 1 ? MediaPlaybackService.localSource(outputPath,
        kind === 'audio' ? 'audio/mp4' : 'video/mp4', 'preview',
        MediaPlaybackService.readStartMs(outputPath)) : null;
    }

    const proxy: StreamSource = await MediaStreamServer.shared().registerProxy(
      account, item.file, direct.url);
    if (proxy.url.length > 0) {
      MediaDiagnostics.log('compat', `input=proxy ${proxy.url.substring(0, 22)}`);
      let proxyResult: number = 0;
      try {
        proxyResult = await MediaPlaybackService.runTranscodeJob(account, item, key, kind,
          outputPath, markerPath, metaPath, proxy.url, '', 'proxy', 0, 100,
          onJobStarted, onProgress, !forceTranscode, resumeStart);
      } finally {
        MediaStreamServer.shared().release(proxy.token);
      }
      if (proxyResult === 1) {
        return MediaPlaybackService.localSource(outputPath,
          kind === 'audio' ? 'audio/mp4' : 'video/mp4', 'preview',
          MediaPlaybackService.readStartMs(outputPath));
      }
      if (proxyResult === -1) {
        return null;
      }
      MediaDiagnostics.warn('compat', 'proxy failed, fallback download');
    }

    const downloaded: PlaybackSource | null = await MediaPlaybackService.downloadToCache(
      account, item, context, (percent: number) => {
        onProgress(Math.min(50, Math.floor(percent / 2)));
      });
    if (downloaded === null || downloaded.localPath.length === 0) {
      return null;
    }
    MediaDiagnostics.log('compat',
      `input=download-fallback size=${MediaPlaybackService.statSize(downloaded.localPath)}`);
    const downloadResult: number = await MediaPlaybackService.runTranscodeJob(account, item,
      key, kind, outputPath, markerPath, metaPath, downloaded.localPath, '',
      'download-fallback', 50, 50, onJobStarted, onProgress, !forceTranscode, resumeStart);
    return downloadResult === 1 ? MediaPlaybackService.localSource(outputPath,
      kind === 'audio' ? 'audio/mp4' : 'video/mp4', 'preview',
      MediaPlaybackService.readStartMs(outputPath)) : null;
  }

  /**
   * 统一兼容入口：视频优先边转边播（转出即可看），
   * 不适用或失败再走一次智能完整转码；音频直接完整转码。
   */
  static async prepareCompatible(account: CloudAccount, item: PreviewItem,
    context: common.UIAbilityContext,
    onProgress: (percent: number) => void,
    onJobStarted: (jobId: string) => void,
    startMs: number = 0, forcePlan: boolean = false): Promise<PlaybackSource | null> {
    if (!FfmpegBridge.isAvailable()) {
      return null;
    }
    if (item.kind === FileKind.Video) {
      const progressive: PlaybackSource | null =
        await MediaPlaybackService.startProgressiveVideo(account, item, context,
          onProgress, onJobStarted, null, null, null, forcePlan);
      if (progressive !== null) {
        MediaDiagnostics.log('compat', `progressive ready mode=${progressive.mode}`);
        return progressive;
      }
    } else {
      const audioProgressive: PlaybackSource | null =
        await MediaPlaybackService.startProgressiveAudio(account, item, context,
          onProgress, onJobStarted);
      if (audioProgressive !== null) {
        MediaDiagnostics.log('compat', 'audio progressive ready');
        return audioProgressive;
      }
    }
    return await MediaPlaybackService.preparePreview(account, item, context,
      onProgress, onJobStarted, false, startMs);
  }

  /**
   * 边转边播：仅针对需视频重编码的远程视频（如 HEVC 10bit）。
   * 输出分片 mp4 到本地文件，转出一段即可播放；完成后写入缓存 sidecar。
   * 返回 mode='progressive' 的播放源；不适用（可直连/本地）返回 null。
   */
  static async startProgressiveVideo(account: CloudAccount, item: PreviewItem,
    context: common.UIAbilityContext,
    onProgress: (percent: number) => void,
    onJobStarted: (jobId: string) => void,
    sharedProxy: StreamSource | null = null,
    sharedProbe: FfmpegProbeInfo | null = null,
    sharedPlan: CompatPlan | null = null,
    forcePlan: boolean = false): Promise<PlaybackSource | null> {
    if (item.kind !== FileKind.Video || !FfmpegBridge.isAvailable()) {
      return null;
    }
    const direct: PlaybackSource = await MediaPlaybackService.resolve(account, item);
    if (direct.url.length === 0 || direct.localPath.length > 0) {
      return null;
    }
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (error) {
      return null;
    }
    const key: string = `preview_video_${MediaPlaybackService.hashOf(
      `${AccountIdentity.accountId(account)}|${item.id}|${item.file.path}`)}`;
    const outputPath: string = `${dir}/${key}.prog.mp4`;
    const markerPath: string = `${outputPath}.ok`;
    const metaPath: string = `${outputPath}.meta`;
    const valid: boolean = await MediaPlaybackService.isCacheValid(account, item, 'video',
      outputPath, markerPath, metaPath);
    if (valid) {
      MediaDiagnostics.log('progressive', 'cache hit mp4');
      return MediaPlaybackService.localSource(outputPath, 'video/mp4', 'local');
    }
    let proxy: StreamSource | null = sharedProxy;
    if (proxy === null) {
      proxy = await MediaStreamServer.shared().registerProxy(account, item.file, direct.url);
    }
    if (proxy.url.length === 0) {
      return null;
    }
    let keepProxy: boolean = false;
    try {
      let probe: FfmpegProbeInfo | null = sharedProbe;
      if (probe === null) {
        probe = await MediaPlaybackService.cachedProbe(account, item, proxy.url, '');
      }
      let plan: CompatPlan | null = sharedPlan;
      if (plan === null) {
        plan = await MediaPlaybackService.routePlan(probe, 'video');
      }
      if (forcePlan && plan.direct) {
        plan.direct = false;
        if (plan.videoOk && plan.audioOk) {
          plan.mode = 'remux';
        } else if (plan.videoOk) {
          plan.mode = 'copyvideo';
        } else if (plan.audioOk) {
          plan.mode = 'copyaudio';
        } else {
          plan.mode = 'alltranscode';
        }
        plan.reason = 'forced-fallback';
      }
      MediaDiagnostics.log('progressive',
        `probe ok=${probe.ok} v=${probe.videoCodec} pix=${probe.pixFmt} next=${plan.mode}`);
      if (!probe.ok || !probe.hasVideo || plan.direct ||
        (plan.mode !== 'copyaudio' && plan.mode !== 'alltranscode' &&
          plan.mode !== 'remux' && plan.mode !== 'copyvideo')) {
        return null;
      }
      MediaPlaybackService.removeFile(outputPath);
      MediaPlaybackService.removeFile(markerPath);
      MediaPlaybackService.removeFile(metaPath);
      const jobId: string = `${key}_prog`;
      if (probe !== null) {
        MediaPlaybackService.probeByJobId.set(jobId, probe);
        MediaPlaybackService.kindByJobId.set(jobId, 'video');
        MediaPlaybackService.planModeByJobId.set(jobId, plan.mode);
      }
      let options: string = '';
      if (plan.mode === 'remux') {
        options = FfmpegBridge.optionsText('remux', '', '', 'mp4', 0, 0, 0, true);
      } else if (plan.mode === 'copyvideo') {
        options = FfmpegBridge.optionsText('copyvideo', '', 'aac', 'mp4', 128000, 0, 0, true);
      } else if (plan.mode === 'copyaudio') {
        options = FfmpegBridge.optionsText('copyaudio', 'h264', '', 'mp4', 0, 2000000, 720, true);
      } else {
        options = FfmpegBridge.optionsText('video', 'h264', 'aac', 'mp4', 128000, 2000000, 720, true);
      }
      if (MediaPlaybackService.activeJobId.length > 0 &&
        MediaPlaybackService.activeJobId !== jobId) {
        FfmpegBridge.cancelJob(MediaPlaybackService.activeJobId);
      }
      MediaPlaybackService.activeJobId = jobId;
      const started: boolean = await FfmpegBridge.start(jobId, proxy.url, outputPath,
        options, '');
      if (!started) {
        MediaPlaybackService.activeJobId = '';
        return null;
      }
      onJobStarted(jobId);
      const firstBytes: number = 512 * 1024;
      const deadline: number = Date.now() + 8000;
      let size: number = 0;
      while (Date.now() < deadline) {
        const state: string = FfmpegBridge.stateOf(jobId);
        if (state === 'error' || state === 'canceled' || state === 'unsupported') {
          FfmpegBridge.cancelJob(jobId);
          MediaPlaybackService.activeJobId = '';
          return null;
        }
        size = MediaPlaybackService.statSize(outputPath);
        if (size >= firstBytes) {
          break;
        }
        await MediaPlaybackService.sleep(100);
      }
      if (size <= 0) {
        FfmpegBridge.cancelJob(jobId);
        MediaPlaybackService.activeJobId = '';
        return null;
      }
      const loader: DavMediaLoader = new DavMediaLoader(account, '', outputPath,
        'video/mp4', 0, true);
      const session: ProgressiveSession = new ProgressiveSession();
      session.jobId = jobId;
      session.proxyToken = proxy.token;
      session.outputPath = outputPath;
      session.markerPath = markerPath;
      session.metaPath = metaPath;
      session.account = account;
      session.item = item;
      session.loader = loader;
      session.kind = 'video';
      keepProxy = true;
      MediaPlaybackService.progressiveSessions.set(jobId, session);
      MediaDiagnostics.log('progressive',
        `loader ready size=${size} job=${jobId.substring(0, 22)}`);
      MediaPlaybackService.watchProgressive(session, onProgress);
      onProgress(0);
      return {
        url: '',
        localPath: '',
        headers: {},
        headersText: '',
        mimeType: 'video/mp4',
        totalSize: 0,
        mode: 'progressive',
        startMs: 0,
        jobId: jobId,
        cached: false
      };
    } catch (error) {
      return null;
    } finally {
      if (!keepProxy) {
        MediaStreamServer.shared().release(proxy.token);
      }
    }
  }

  /**
   * 音频边转边播：不支持音频编码时只转音频为 AAC fMP4，转出即可播放。
   */
  static async startProgressiveAudio(account: CloudAccount, item: PreviewItem,
    context: common.UIAbilityContext,
    onProgress: (percent: number) => void,
    onJobStarted: (jobId: string) => void,
    sharedProxy: StreamSource | null = null,
    sharedProbe: FfmpegProbeInfo | null = null,
    sharedPlan: CompatPlan | null = null): Promise<PlaybackSource | null> {
    if (!FfmpegBridge.isAvailable()) {
      return null;
    }
    const direct: PlaybackSource = await MediaPlaybackService.resolve(account, item);
    if (direct.url.length === 0 || direct.localPath.length > 0) {
      return null;
    }
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (error) {
      return null;
    }
    const key: string = `preview_audio_${MediaPlaybackService.hashOf(
      `${AccountIdentity.accountId(account)}|${item.id}|${item.file.path}`)}`;
    const outputPath: string = `${dir}/${key}.prog-audio.mp4`;
    const markerPath: string = `${outputPath}.ok`;
    const metaPath: string = `${outputPath}.meta`;
    const valid: boolean = await MediaPlaybackService.isCacheValid(account, item, 'audio',
      outputPath, markerPath, metaPath);
    if (valid) {
      MediaDiagnostics.log('progressive', 'cache hit audio');
      return MediaPlaybackService.localSource(outputPath, 'audio/mp4', 'local');
    }
    let proxy: StreamSource | null = sharedProxy;
    if (proxy === null) {
      proxy = await MediaStreamServer.shared().registerProxy(account, item.file, direct.url);
    }
    if (proxy.url.length === 0) {
      return null;
    }
    let keepProxy: boolean = false;
    try {
      let probe: FfmpegProbeInfo | null = sharedProbe;
      if (probe === null) {
        probe = await MediaPlaybackService.cachedProbe(account, item, proxy.url, '');
      }
      let plan: CompatPlan | null = sharedPlan;
      if (plan === null) {
        plan = await MediaPlaybackService.routePlan(probe, 'audio');
      }
      if (!probe.ok || plan.direct) {
        return null;
      }
      MediaPlaybackService.removeFile(outputPath);
      MediaPlaybackService.removeFile(markerPath);
      MediaPlaybackService.removeFile(metaPath);
      const jobId: string = `${key}_prog_audio`;
      const options: string = FfmpegBridge.optionsText('audio', '', 'aac', 'mp4',
        128000, 0, 0, true);
      MediaPlaybackService.probeByJobId.set(jobId, probe);
      MediaPlaybackService.kindByJobId.set(jobId, 'audio');
      MediaPlaybackService.planModeByJobId.set(jobId, 'audio');
      if (MediaPlaybackService.activeJobId.length > 0 &&
        MediaPlaybackService.activeJobId !== jobId) {
        FfmpegBridge.cancelJob(MediaPlaybackService.activeJobId);
      }
      MediaPlaybackService.activeJobId = jobId;
      const started: boolean = await FfmpegBridge.start(jobId, proxy.url, outputPath,
        options, '');
      if (!started) {
        MediaPlaybackService.activeJobId = '';
        return null;
      }
      onJobStarted(jobId);
      const firstBytes: number = 256 * 1024;
      const deadline: number = Date.now() + 10000;
      let size: number = 0;
      while (Date.now() < deadline) {
        const state: string = FfmpegBridge.stateOf(jobId);
        if (state === 'error' || state === 'canceled' || state === 'unsupported') {
          FfmpegBridge.cancelJob(jobId);
          MediaPlaybackService.activeJobId = '';
          return null;
        }
        size = MediaPlaybackService.statSize(outputPath);
        if (size >= firstBytes) {
          break;
        }
        await MediaPlaybackService.sleep(100);
      }
      if (size <= 0) {
        FfmpegBridge.cancelJob(jobId);
        MediaPlaybackService.activeJobId = '';
        return null;
      }
      const loader: DavMediaLoader = new DavMediaLoader(account, '', outputPath,
        'audio/mp4', 0, true);
      const session: ProgressiveSession = new ProgressiveSession();
      session.jobId = jobId;
      session.proxyToken = proxy.token;
      session.outputPath = outputPath;
      session.markerPath = markerPath;
      session.metaPath = metaPath;
      session.account = account;
      session.item = item;
      session.loader = loader;
      session.kind = 'audio';
      keepProxy = true;
      MediaPlaybackService.progressiveSessions.set(jobId, session);
      MediaPlaybackService.watchProgressive(session, onProgress);
      onProgress(0);
      return {
        url: '',
        localPath: '',
        headers: {},
        headersText: '',
        mimeType: 'audio/mp4',
        totalSize: 0,
        mode: 'progressive',
        startMs: 0,
        jobId: jobId,
        cached: false
      };
    } catch (error) {
      return null;
    } finally {
      if (!keepProxy) {
        MediaStreamServer.shared().release(proxy.token);
      }
    }
  }

  /** 后台跟踪边转边播任务：完成标记、失败清理 */
  private static async watchProgressive(session: ProgressiveSession,
    onProgress: (percent: number) => void): Promise<void> {
    const jobId: string = session.jobId;
    try {
      while (true) {
        if (MediaPlaybackService.progressiveSessions.get(jobId) !== session) {
          return;
        }
        const state: string = FfmpegBridge.stateOf(jobId);
        if (state === 'done') {
          break;
        }
        if (state === 'error' || state === 'canceled' || state === 'unsupported') {
          if (session.loader !== null) {
            session.loader.markFailed();
          }
          MediaPlaybackService.releaseProgressiveProxy(session);
          MediaPlaybackService.removeFile(session.outputPath);
          MediaPlaybackService.removeFile(session.markerPath);
          MediaPlaybackService.removeFile(session.metaPath);
          MediaDiagnostics.warn('progressive', `job failed state=${state}`);
          return;
        }
        onProgress(Math.max(0, Math.min(99, FfmpegBridge.progressOf(jobId))));
        await MediaPlaybackService.sleep(500);
      }
      session.done = true;
      if (session.loader !== null) {
        session.loader.markComplete();
      }
      MediaPlaybackService.releaseProgressiveProxy(session);
      if (MediaPlaybackService.activeJobId === jobId) {
        MediaPlaybackService.activeJobId = '';
      }
      const size: number = MediaPlaybackService.statSize(session.outputPath);
      MediaDiagnostics.log('progressive', `job done size=${size}`);
      if (size > 0) {
        MediaPlaybackService.writeProgressiveCache(session);
      }
      onProgress(100);
    } catch (error) {
      if (session.loader !== null) {
        session.loader.markFailed();
      }
    }
  }

  /** 边转完成：写入 TS 缓存 sidecar */
  private static writeProgressiveCache(session: ProgressiveSession): void {
    if (session.account === null || session.item === null) {
      return;
    }
    const meta: CompatCacheMeta = MediaPlaybackService.buildMeta(session.account,
      session.item, session.kind);
    if (!MediaPlaybackService.writeCompatMeta(session.metaPath, meta)) {
      return;
    }
    MediaPlaybackService.writeMarker(session.markerPath);
  }


  /** 归还边转边播的本地代理源（幂等） */
  private static releaseProgressiveProxy(session: ProgressiveSession): void {
    if (session.proxyToken.length === 0) {
      return;
    }
    MediaStreamServer.shared().release(session.proxyToken);
    session.proxyToken = '';
  }

  /** 获取边转边播加载器（播放器绑定用） */
  static progressiveLoaderOf(jobId: string): DavMediaLoader | null {
    const session: ProgressiveSession | undefined =
      MediaPlaybackService.progressiveSessions.get(jobId);
    return session !== undefined && session.loader !== null ? session.loader : null;
  }

  /**
   * 执行一次 FFmpeg 任务。
   * 返回：1 成功 / 0 失败 / -1 用户取消。
   */
  private static async runTranscodeJob(account: CloudAccount, item: PreviewItem, key: string,
    kind: string, outputPath: string, markerPath: string, metaPath: string,
    inputUrl: string, inputHeaders: string, inputLabel: string, progressBase: number,
    progressSpan: number,     onJobStarted: (jobId: string) => void,
    onProgress: (percent: number) => void,
    allowRemux: boolean = true, startMs: number = 0): Promise<number> {
    let jobMode: string = 'video';
    if (kind === 'video') {
      const probe: FfmpegProbeInfo =
        await MediaPlaybackService.cachedProbe(account, item, inputUrl, inputHeaders);
      const plan: CompatPlan = await MediaPlaybackService.routePlan(probe, 'video');
      if (!allowRemux || plan.direct) {
        jobMode = 'video';
      } else {
        jobMode = plan.mode === 'alltranscode' ? 'video' : plan.mode;
      }
      MediaDiagnostics.log('compat',
        `probe ok=${probe.ok} container=${probe.container} v=${probe.videoCodec} ` +
        `a=${probe.audioCodec} pix=${probe.pixFmt} plan=${plan.mode} mode=${jobMode}`);
    }
    const options: string = kind === 'audio'
      ? FfmpegBridge.optionsText('audio', '', 'aac', 'mp4', 128000, 0, 0)
      : (jobMode === 'remux' ? FfmpegBridge.optionsText('remux', '', '', 'mp4', 128000, 0, 0) :
        (jobMode === 'copyvideo' ? FfmpegBridge.optionsText('copyvideo', '', 'aac', 'mp4',
          128000, 0, 0) :
          (jobMode === 'copyaudio' ? FfmpegBridge.optionsText('copyaudio', 'h264', '', 'mp4',
            0, 2000000, 720) :
            FfmpegBridge.optionsText('video', 'h264', 'aac', 'mp4', 128000, 2000000, 720))));
    const startOption: string = kind === 'video' && startMs >= 30000
      ? `;startus=${Math.floor(startMs * 1000)}` : '';
    const jobOptions: string = options + startOption;
    if (MediaPlaybackService.activeJobId.length > 0 &&
      MediaPlaybackService.activeJobId !== key) {
      FfmpegBridge.cancelJob(MediaPlaybackService.activeJobId);
    }
    MediaPlaybackService.activeJobId = key;
    MediaDiagnostics.log('compat',
      `start ${kind} job=${key} via=${inputLabel} mode=${jobMode} ` +
      `url=${inputUrl.substring(0, 18)}`);
    const started: boolean = await FfmpegBridge.start(key, inputUrl, outputPath, jobOptions,
      inputHeaders);
    if (!started) {
      MediaPlaybackService.activeJobId = '';
      MediaDiagnostics.warn('compat', `start rejected ${kind} via=${inputLabel}`);
      return 0;
    }
    onJobStarted(key);
    onProgress(progressBase);
    let failed: boolean = false;
    let lastState: string = 'running';
    while (true) {
      const state: string = FfmpegBridge.stateOf(key);
      lastState = state;
      if (state === 'done') {
        break;
      }
      if (state === 'error' || state === 'canceled' || state === 'unsupported') {
        failed = true;
        break;
      }
      const progress: number = FfmpegBridge.progressOf(key);
      onProgress(progressBase + Math.floor(progress * progressSpan / 100));
      await MediaPlaybackService.sleep(300);
    }
    if (MediaPlaybackService.activeJobId === key) {
      MediaPlaybackService.activeJobId = '';
    }
    const size: number = MediaPlaybackService.statSize(outputPath);
    if (failed || size <= 0) {
      MediaPlaybackService.removeFile(outputPath);
      MediaPlaybackService.removeFile(markerPath);
      MediaPlaybackService.removeFile(metaPath);
      MediaPlaybackService.removeFile(`${outputPath}.start`);
      MediaDiagnostics.warn('compat',
        `failed ${kind} state=${lastState} via=${inputLabel} job=${key} size=${size}`);
      const canceled: boolean = lastState === 'canceled';
      if (!canceled) {
        FfmpegBridge.probe(inputUrl, inputHeaders).then((probe) => {
          MediaDiagnostics.warn('compat',
            `probe ok=${probe.ok} container=${probe.container} v=${probe.videoCodec} ` +
            `a=${probe.audioCodec} pix=${probe.pixFmt} ${probe.width}x${probe.height} ` +
            `hasVideo=${probe.hasVideo} hasAudio=${probe.hasAudio}`);
        }).catch(() => {
          MediaDiagnostics.warn('compat', 'probe failed');
        });
      }
      return canceled ? -1 : 0;
    }
    const meta: CompatCacheMeta = {
      serverUrl: account.serverUrl,
      userId: account.userId,
      fileId: item.id,
      path: item.file.path,
      size: item.file.size,
      modifiedAt: item.file.modifiedAt,
      etag: item.file.etag,
      kind: kind,
      profile: COMPAT_PROFILE_VERSION,
      createdAt: Date.now(),
      startMs: MediaPlaybackService.readStartMs(outputPath)
    };
    if (!MediaPlaybackService.writeCompatMeta(metaPath, meta)) {
      MediaPlaybackService.removeFile(outputPath);
      MediaPlaybackService.removeFile(markerPath);
      MediaPlaybackService.removeFile(metaPath);
      MediaDiagnostics.warn('compat', `meta write failed ${kind} via=${inputLabel}`);
      return 0;
    }
    MediaPlaybackService.writeMarker(markerPath);
    MediaDiagnostics.log('compat',
      `done ${kind} size=${size} via=${inputLabel} mode=${jobMode}`);
    onProgress(progressBase + progressSpan);
    return 1;
  }

  /** 下载原文件到缓存后本地播放（网络问题兜底） */
  static async downloadToCache(account: CloudAccount, item: PreviewItem,
    context: common.UIAbilityContext,
    onProgress: (percent: number) => void): Promise<PlaybackSource | null> {
    let url: string = item.videoUrl;
    if (url.length === 0 && item.file.path.length > 0) {
      url = CloudService.fileUrl(account, item.file.path);
    }
    if (url.length === 0) {
      return null;
    }
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (error) {
      return null;
    }
    const key: string = `download_${MediaPlaybackService.hashOf(
      `${AccountIdentity.accountId(account)}|${item.id}|${item.file.path}|${item.file.size}|` +
      `${item.file.modifiedAt}`)}`;
    const extension: string = MediaPlaybackService.extensionOf(item.file.name);
    const outputPath: string = `${dir}/${key}.${extension}`;
    const markerPath: string = `${outputPath}.ok`;
    if (MediaPlaybackService.exists(markerPath) && MediaPlaybackService.statSize(outputPath) > 0 &&
      item.file.size > 0 && MediaPlaybackService.statSize(outputPath) >= item.file.size) {
      onProgress(100);
      return MediaPlaybackService.localSource(outputPath,
        item.file.mimeType.length > 0 ? item.file.mimeType : 'video/mp4', 'download');
    }
    MediaPlaybackService.removeFile(outputPath);
    MediaPlaybackService.removeFile(markerPath);
    const total: number = item.file.size > 0 ? item.file.size : 0;
    if (total <= 0) {
      return null;
    }
    const policy = new AdaptiveRangePolicy();
    const state: ParallelDownloadState = {
      nextOffset: 0,
      completed: 0,
      failed: false
    };
    try {
      const seed: fileIo.File = fileIo.openSync(outputPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.closeSync(seed);
      const workers: Promise<void>[] = [];
      for (let index = 0; index < AdaptiveRangePolicy.MAX_CONNECTIONS; index++) {
        workers.push(MediaPlaybackService.downloadRangeWorker(url, account, outputPath, total,
          policy, state, onProgress, index));
      }
      await Promise.all(workers);
      if (state.failed || state.completed < total) {
        throw new Error(`download incomplete ${state.completed}/${total}`);
      }
    } catch (error) {
      MediaPlaybackService.removeFile(outputPath);
      MediaPlaybackService.removeFile(markerPath);
      const message: string = error instanceof Error ? error.message : 'download failed';
      MediaDiagnostics.warn('download', `failed ${url} ${message}`);
      return null;
    }
    const size: number = MediaPlaybackService.statSize(outputPath);
    if (size <= 0 || size < total) {
      MediaPlaybackService.removeFile(outputPath);
      return null;
    }
    MediaPlaybackService.writeMarker(markerPath);
    onProgress(100);
    MediaDiagnostics.log('download', `done size=${size}`);
    return MediaPlaybackService.localSource(outputPath,
      item.file.mimeType.length > 0 ? item.file.mimeType : 'video/mp4', 'download');
  }

  /** 并行 Range 下载 worker */
  private static async downloadRangeWorker(url: string, account: CloudAccount,
    outputPath: string, total: number, policy: AdaptiveRangePolicy,
    state: ParallelDownloadState, onProgress: (percent: number) => void,
    workerIndex: number): Promise<void> {
    let file: fileIo.File | null = null;
    try {
      file = fileIo.openSync(outputPath, fileIo.OpenMode.READ_WRITE);
      while (!state.failed) {
        while (!state.failed && state.nextOffset < total &&
          workerIndex >= policy.connections()) {
          await MediaPlaybackService.sleep(100);
        }
        if (state.failed || state.nextOffset >= total) {
          break;
        }
        const start: number = state.nextOffset;
        const chunk: number = policy.nextChunkSize(total - start);
        const end: number = Math.min(total - 1, start + chunk - 1);
        const expected: number = end - start + 1;
        state.nextOffset = end + 1;
        const begin: number = Date.now();
        let result: HttpBinaryResult | null = null;
        try {
          result = await HttpService.getBinaryRange(url, account, `bytes=${start}-${end}`);
        } catch (error) {
          result = null;
        }
        const elapsed: number = Math.max(1, Date.now() - begin);
        if (result === null || result.body === undefined || result.code !== 206 ||
          result.body.byteLength !== expected) {
          state.failed = true;
          policy.onResult(0, elapsed, false);
          break;
        }
        const body: ArrayBuffer = result.body;
        fileIo.lseek(file.fd, 0, fileIo.WhenceType.SEEK_SET);
        const written: number = fileIo.writeSync(file.fd, body, {
          offset: start,
          length: expected
        });
        if (written !== expected) {
          state.failed = true;
          policy.onResult(0, elapsed, false);
          break;
        }
        state.completed += expected;
        onProgress(Math.min(99, Math.round(state.completed / total * 100)));
        policy.onResult(expected, elapsed, true);
      }
    } catch (error) {
      state.failed = true;
    } finally {
      if (file !== null) {
        fileIo.closeSync(file);
      }
    }
  }

  /** 释放播放源 */
  static release(source: PlaybackSource): void {
    if (source.jobId.length === 0) {
      return;
    }
    MediaPlaybackService.probeByJobId.delete(source.jobId);
    MediaPlaybackService.kindByJobId.delete(source.jobId);
    MediaPlaybackService.planModeByJobId.delete(source.jobId);
    if (source.mode === 'direct') {
      MediaStreamServer.shared().release(source.jobId);
      return;
    }
    if (source.mode === 'progressive') {
      const session: ProgressiveSession | undefined =
        MediaPlaybackService.progressiveSessions.get(source.jobId);
      if (session !== undefined) {
        MediaPlaybackService.progressiveSessions.delete(source.jobId);
        if (session.loader !== null) {
          session.loader.release();
          session.loader = null;
        }
        MediaPlaybackService.releaseProgressiveProxy(session);
        if (!session.done) {
          MediaPlaybackService.removeFile(session.outputPath);
          MediaPlaybackService.removeFile(session.markerPath);
          MediaPlaybackService.removeFile(session.metaPath);
        }
      }
      if (MediaPlaybackService.activeJobId === source.jobId) {
        FfmpegBridge.cancelJob(source.jobId);
        MediaPlaybackService.activeJobId = '';
      }
      return;
    }
    if (MediaPlaybackService.activeJobId === source.jobId) {
      FfmpegBridge.cancelJob(source.jobId);
      MediaPlaybackService.activeJobId = '';
    }
  }

  /** 取消当前活动任务 */
  static cancelActive(): void {
    if (MediaPlaybackService.activeJobId.length > 0) {
      FfmpegBridge.cancelJob(MediaPlaybackService.activeJobId);
      MediaPlaybackService.activeJobId = '';
    }
  }

  /** 设置代理读前字节数 */
  static setProxyReadAhead(jobId: string, bytes: number): void {
    MediaStreamServer.shared().setReadAhead(jobId, bytes);
  }

  /** 代理源尾部预取（moov） */
  static warmProxyTail(jobId: string): void {
    MediaStreamServer.shared().warmTail(jobId);
  }

  /** 代理源头部预取 */
  static prefetchProxyHead(jobId: string, bytes: number): void {
    MediaStreamServer.shared().prefetchHead(jobId, bytes);
  }

  /** 代理块缓存命中数 */
  static proxyCacheHits(jobId: string): number {
    return MediaStreamServer.shared().cacheHitsOf(jobId);
  }

  /** 代理推流送达诊断 */
  static proxyDelivery(jobId: string): StreamDeliveryDiag | null {
    if (jobId.length === 0) {
      return null;
    }
    return MediaStreamServer.shared().deliveryOf(jobId);
  }

  /** 代理直连实际下载速率（bytes/sec） */
  static proxyBytesPerSec(jobId: string): number {
    if (jobId.length === 0) {
      return 0;
    }
    return MediaStreamServer.shared().diagOf(jobId).bytesPerSec;
  }

  /** 读取并清除“蜂窝转码被拦截”标记 */
  static consumeCellularTranscodeBlocked(): boolean {
    const blocked: boolean = MediaPlaybackService.cellularTranscodeBlocked;
    MediaPlaybackService.cellularTranscodeBlocked = false;
    return blocked;
  }

  /** 错误分类：codec / network / unknown */
  static errorKind(code: number): string {
    if (code === 5400106) {
      return 'codec';
    }
    if (code === 5400103 || code === 5400104 || code === 5400105) {
      return 'network';
    }
    // AVPlayer 的错误码是 5400xxx；401/403 在系统里是通用参数错误，不是 HTTP 鉴权失败，
    // 不能据此提示“登录状态已失效”，否则会造成误判重新登录。
    return 'unknown';
  }

  /** 直连播放成功后回写设备画像 */
  static async markDirectSuccess(jobId: string, context: common.Context): Promise<void> {
    const probe: FfmpegProbeInfo | undefined = MediaPlaybackService.probeByJobId.get(jobId);
    const kind: string | undefined = MediaPlaybackService.kindByJobId.get(jobId);
    if (probe === undefined || kind === undefined) {
      return;
    }
    await DeviceMediaProfileStore.markDirectSuccess(context, probe, kind);
  }

  /** 5400106 后按当前模式回写设备画像 */
  static async markPlaybackFailure(jobId: string, context: common.Context,
    mode: string): Promise<void> {
    if (mode.length === 0) {
      const learned: string | undefined = MediaPlaybackService.planModeByJobId.get(jobId);
      if (learned !== undefined) {
        mode = learned;
      }
    }
    const probe: FfmpegProbeInfo | undefined = MediaPlaybackService.probeByJobId.get(jobId);
    const kind: string | undefined = MediaPlaybackService.kindByJobId.get(jobId);
    if (probe === undefined || kind === undefined) {
      return;
    }
    await DeviceMediaProfileStore.markDirectFailure(context, probe, kind, mode);
  }

  /** 续播存储 key */
  static progressKey(account: CloudAccount, item: PreviewItem): string {
    return `${AccountIdentity.accountId(account)}|${item.id}|${item.file.size}`;
  }

  /** 账号请求头 */
  static headersFor(account: CloudAccount): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['Authorization'] = HttpService.authHeader(account);
    return headers;
  }

  /** 账号请求头文本（FFmpeg） */
  static headersTextFor(account: CloudAccount): string {
    return `Authorization: ${HttpService.authHeader(account)}\r\n`;
  }

  /** 构造本地源 */
  private static localSource(path: string, mimeType: string, mode: string,
    startMs: number = 0): PlaybackSource {
    return {
      url: '',
      localPath: path,
      headers: {},
      headersText: '',
      mimeType: mimeType.length > 0 ? mimeType : 'video/mp4',
      totalSize: MediaPlaybackService.statSize(path),
      mode: mode,
      startMs: startMs,
      jobId: '',
      cached: true
    };
  }

  /** 校验缓存 sidecar 与远程元数据 */
  private static async isCacheValid(account: CloudAccount, item: PreviewItem, kind: string,
    outputPath: string, markerPath: string, metaPath: string): Promise<boolean> {
    if (!MediaPlaybackService.exists(outputPath) || !MediaPlaybackService.exists(markerPath) ||
      !MediaPlaybackService.exists(metaPath) || MediaPlaybackService.statSize(outputPath) <= 0) {
      return false;
    }
    const meta: CompatCacheMeta | null = MediaPlaybackService.readCompatMeta(metaPath);
    if (meta === null || meta.profile !== COMPAT_PROFILE_VERSION ||
      !MediaPlaybackService.sameCacheIdentity(meta, account, item, kind)) {
      return false;
    }
    return true;
  }

  /** sidecar 是否与当前预览项一致 */
  private static sameCacheIdentity(meta: CompatCacheMeta, account: CloudAccount,
    item: PreviewItem, kind: string): boolean {
    if (meta.serverUrl !== account.serverUrl || meta.userId !== account.userId ||
      meta.fileId !== item.id || meta.path !== item.file.path || meta.kind !== kind) {
      return false;
    }
    if (meta.size !== item.file.size ||
      Math.abs(meta.modifiedAt - item.file.modifiedAt) > 1000) {
      return false;
    }
    const metaEtag: string = MediaPlaybackService.normalizeEtag(meta.etag);
    const itemEtag: string = MediaPlaybackService.normalizeEtag(item.file.etag);
    return metaEtag.length === 0 || itemEtag.length === 0 || metaEtag === itemEtag;
  }

  /** 构造缓存 sidecar */
  private static buildMeta(account: CloudAccount, item: PreviewItem,
    kind: string, startMs: number = 0): CompatCacheMeta {
    return {
      serverUrl: account.serverUrl,
      userId: account.userId,
      fileId: item.id,
      path: item.file.path,
      size: item.file.size,
      modifiedAt: item.file.modifiedAt,
      etag: item.file.etag,
      kind: kind,
      profile: COMPAT_PROFILE_VERSION,
      createdAt: Date.now(),
      startMs: startMs
    };
  }

  /** 读取转码实际起点（毫秒），无 sidecar 返回 0 */
  private static readStartMs(outputPath: string): number {
    const path: string = `${outputPath}.start`;
    try {
      if (!MediaPlaybackService.exists(path)) {
        return 0;
      }
      const text: string = fileIo.readTextSync(path).trim();
      const value: number = Number(text);
      return Number.isFinite(value) && value >= 0 ? Math.floor(value) : 0;
    } catch (error) {
      return 0;
    }
  }

  /** 读取 sidecar */
  private static readCompatMeta(path: string): CompatCacheMeta | null {
    try {
      if (!MediaPlaybackService.exists(path)) {
        return null;
      }
      const raw: string = fileIo.readTextSync(path);
      if (raw.length === 0) {
        return null;
      }
      return JSON.parse(raw) as CompatCacheMeta;
    } catch (error) {
      return null;
    }
  }

  /** 写入 sidecar */
  private static writeCompatMeta(path: string, meta: CompatCacheMeta): boolean {
    try {
      const file: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(meta));
      } finally {
        fileIo.closeSync(file);
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  /** 获取远程最新元数据；失败返回 null */
  /** 获取远程最新元数据状态 */
  private static async remoteFileStatus(account: CloudAccount, item: PreviewItem): Promise<RemoteMediaStatus> {
    if (item.file.path.length > 0) {
      const result: FileLookupResult = await FileSearchService.lookupByPath(account, item.file.path);
      if (result.networkError) {
        return { file: null, notFound: false, unavailable: true };
      }
      if (result.file === null) {
        if (result.code === 404) {
          return { file: null, notFound: true, unavailable: false };
        }
        return { file: null, notFound: false, unavailable: true };
      }
      return { file: result.file, notFound: false, unavailable: false };
    }
    const fileId: string = item.file.fileId.length > 0 ? item.file.fileId : item.id;
    if (fileId.length > 0) {
      try {
        const file: CloudFile | null = await FileSearchService.findByFileId(account, fileId);
        if (file !== null) {
          return { file: file, notFound: false, unavailable: false };
        }
      } catch (error) {
        return { file: null, notFound: false, unavailable: true };
      }
    }
    return { file: null, notFound: false, unavailable: true };
  }

  /** etag 归一化 */
  private static normalizeEtag(value: string): string {
    let etag: string = value.trim();
    if (etag.startsWith('W/')) {
      etag = etag.substring(2).trim();
    }
    if (etag.startsWith('"') && etag.endsWith('"') && etag.length >= 2) {
      etag = etag.substring(1, etag.length - 1);
    }
    return etag;
  }

  /** 延迟 */
  private static sleep(milliseconds: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), milliseconds);
    });
  }

  /** 写入完成标记 */
  private static writeMarker(path: string): void {
    try {
      const file: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.closeSync(file);
    } catch (error) {
      return;
    }
  }

  /** 账号兼容转码目录 */
  private static accountCompatDir(context: common.Context, account: CloudAccount): string {
    return `${context.cacheDir}/compat/${AccountIdentity.accountHash(account)}`;
  }

  /** 当前账号转码缓存占用 */
  static accountCacheSize(context: common.Context, account: CloudAccount): number {
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    let total: number = 0;
    try {
      if (!fileIo.accessSync(dir)) {
        return 0;
      }
      const names: string[] = fileIo.listFileSync(dir);
      for (let index = 0; index < names.length; index++) {
        const name: string = names[index];
        if (name.endsWith('.ok') || name.endsWith('.meta')) {
          continue;
        }
        total += MediaPlaybackService.statSize(`${dir}/${name}`);
      }
    } catch (error) {
      return total;
    }
    return total;
  }

  /** 清理当前账号转码缓存 */
  static clearAccountCache(context: common.Context, account: CloudAccount): void {
    MediaPlaybackService.cancelActive();
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        return;
      }
      const names: string[] = fileIo.listFileSync(dir);
      for (let index = 0; index < names.length; index++) {
        MediaPlaybackService.removeFile(`${dir}/${names[index]}`);
      }
    } catch (error) {
      return;
    }
  }

  /** 查找起点不大于请求位置、且起点最大的可复用缓存 */
  private static async findReusableResumeCache(dir: string, baseKey: string,
    requestedStart: number, account: CloudAccount, item: PreviewItem,
    kind: string): Promise<ResumeCacheHit | null> {
    try {
      if (!fileIo.accessSync(dir)) {
        return null;
      }
      const names: string[] = fileIo.listFileSync(dir);
      const prefix: string = `${baseKey}_at`;
      let best: ResumeCacheHit | null = null;
      for (let index = 0; index < names.length; index++) {
        const name: string = names[index];
        if (!name.startsWith(prefix) || !name.endsWith('.mp4')) {
          continue;
        }
        const path: string = `${dir}/${name}`;
        const metaPath: string = `${path}.meta`;
        const markerPath: string = `${path}.ok`;
        if (!(await MediaPlaybackService.isCacheValid(account, item, kind,
          path, markerPath, metaPath))) {
          continue;
        }
        const meta: CompatCacheMeta | null = MediaPlaybackService.readCompatMeta(metaPath);
        const start: number = meta !== null && meta.startMs !== undefined ? meta.startMs : 0;
        if (start > requestedStart) {
          continue;
        }
        if (best === null || start > best.startMs) {
          best = { path: path, startMs: start };
        }
      }
      return best;
    } catch (error) {
      return null;
    }
  }

  /** 每个视频最多保留 2 个起点缓存（新的创建前淘汰最旧） */
  private static trimResumeCaches(dir: string, baseKey: string): void {
    try {
      if (!fileIo.accessSync(dir)) {
        return;
      }
      const names: string[] = fileIo.listFileSync(dir);
      const paths: string[] = [];
      const times: number[] = [];
      const prefix: string = `${baseKey}_at`;
      for (let index = 0; index < names.length; index++) {
        const name: string = names[index];
        if (!name.startsWith(prefix) || !name.endsWith('.mp4')) {
          continue;
        }
        const full: string = `${dir}/${name}`;
        try {
          const info = fileIo.statSync(full);
          paths.push(full);
          times.push(info.mtime);
        } catch (error) {
          continue;
        }
      }
      while (paths.length >= 2) {
        let oldest: number = 0;
        for (let index = 1; index < times.length; index++) {
          if (times[index] < times[oldest]) {
            oldest = index;
          }
        }
        const path: string = paths[oldest];
        MediaPlaybackService.removeFile(path);
        MediaPlaybackService.removeFile(`${path}.ok`);
        MediaPlaybackService.removeFile(`${path}.meta`);
        MediaPlaybackService.removeFile(`${path}.start`);
        paths.splice(oldest, 1);
        times.splice(oldest, 1);
      }
    } catch (error) {
      return;
    }
  }

  /** 清理过期兼容产物 */
  private static trimCache(context: common.UIAbilityContext, account: CloudAccount): void {
    const dir: string = MediaPlaybackService.accountCompatDir(context, account);
    try {
      if (!fileIo.accessSync(dir)) {
        return;
      }
      const names: string[] = fileIo.listFileSync(dir);
      const now: number = Date.now();
      let total: number = 0;
      const paths: string[] = [];
      const sizes: number[] = [];
      const times: number[] = [];
      for (let index = 0; index < names.length; index++) {
        const full: string = `${dir}/${names[index]}`;
        try {
          const info = fileIo.statSync(full);
          const mtimeMs: number = info.mtime < 100000000000 ? info.mtime * 1000 : info.mtime;
          if (full.endsWith('.prog.ts')) {
            MediaPlaybackService.removeFile(full);
            MediaPlaybackService.removeFile(`${full}.ok`);
            MediaPlaybackService.removeFile(`${full}.meta`);
            MediaPlaybackService.removeFile(`${full}.start`);
            continue;
          }
          if (full.endsWith('.ok') || full.endsWith('.meta')) {
            continue;
          }
          if (MediaPlaybackService.isCachePathProtected(full)) {
            continue;
          }
          if (now - mtimeMs > COMPAT_TTL) {
            MediaPlaybackService.removeFile(full);
            MediaPlaybackService.removeFile(`${full}.ok`);
            MediaPlaybackService.removeFile(`${full}.meta`);
            MediaPlaybackService.removeFile(`${full}.start`);
            continue;
          }
          paths.push(full);
          sizes.push(info.size);
          times.push(mtimeMs);
          total += info.size;
        } catch (statError) {
          continue;
        }
      }
      while (total > COMPAT_MAX_BYTES && paths.length > 0) {
        let oldest: number = 0;
        for (let index = 1; index < times.length; index++) {
          if (times[index] < times[oldest]) {
            oldest = index;
          }
        }
        total -= sizes[oldest];
        MediaPlaybackService.removeFile(paths[oldest]);
        MediaPlaybackService.removeFile(`${paths[oldest]}.ok`);
        MediaPlaybackService.removeFile(`${paths[oldest]}.meta`);
        MediaPlaybackService.removeFile(`${paths[oldest]}.start`);
        paths.splice(oldest, 1);
        sizes.splice(oldest, 1);
        times.splice(oldest, 1);
      }
    } catch (error) {
      return;
    }
  }

  /** 正在播放/转码的缓存文件不参与淘汰 */
  private static isCachePathProtected(path: string): boolean {
    if (MediaPlaybackService.activeJobId.length > 0 &&
      path.indexOf(MediaPlaybackService.activeJobId) >= 0) {
      return true;
    }
    let protectedPath: boolean = false;
    MediaPlaybackService.progressiveSessions.forEach((session: ProgressiveSession): void => {
      if (session.outputPath === path) {
        protectedPath = true;
      }
    });
    return protectedPath;
  }

  /** 文件是否存在 */
  private static exists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (error) {
      return false;
    }
  }

  /** 文件大小 */
  private static statSize(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return 0;
    }
  }

  /** 删除文件 */
  private static removeFile(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (error) {
      return;
    }
  }

  /** 扩展名 */
  private static extensionOf(name: string): string {
    const dot: number = name.lastIndexOf('.');
    if (dot < 0 || dot === name.length - 1) {
      return 'bin';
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
    return ext.length > 0 ? ext : 'bin';
  }

  /** 字符串哈希 */
  private static hashOf(text: string): string {
    let hash: number = 0;
    for (let index = 0; index < text.length; index++) {
      hash = (hash * 31 + text.charCodeAt(index)) % 2147483647;
    }
    return hash.toString(16);
  }
}
