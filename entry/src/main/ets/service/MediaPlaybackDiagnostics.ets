/**
 * 单次媒体播放诊断快照。
 * 只记录事实（路径/码率/缓冲/重缓冲/下载速率），不改变播放行为。
 */

import { DeviceMediaProfileStore } from './DeviceMediaProfile';

/** 播放诊断快照 */
export class MediaPlaybackDiagnostics {
  private static mode: string = '';
  private static network: string = '';
  private static mime: string = '';
  private static fileSize: number = 0;
  private static durationMs: number = 0;
  private static width: number = 0;
  private static height: number = 0;
  private static bufferTargetSec: number = 0;
  private static waterlineSec: number = 0;
  private static positionMs: number = 0;
  private static bufferedMs: number = 0;
  private static bufferedPercent: number = 0;
  private static rebufferCount: number = 0;
  private static bufferingSince: number = 0;
  private static lastBufferDurationMs: number = 0;
  private static lastBufferAt: number = 0;
  private static downloadRateBps: number = -1;
  private static playerBufferSec: number = -1;
  private static downloading: number = -1;
  private static proxyRateBps: number = 0;
  private static cacheHits: number = 0;
  private static route: string = '';
  private static planMode: string = '';
  private static videoCodec: string = '';
  private static audioCodec: string = '';
  private static container: string = '';
  private static pushState: string = '';
  private static rangeRequests: number = 0;
  private static sentBytes: number = 0;
  private static note: string = '';
  private static history: string = '';

  /** 开始一次播放会话时重置（只调用一次） */
  static reset(): void {
    MediaPlaybackDiagnostics.mode = '';
    MediaPlaybackDiagnostics.fileSize = 0;
    MediaPlaybackDiagnostics.mime = '';
    MediaPlaybackDiagnostics.bufferTargetSec = 0;
    MediaPlaybackDiagnostics.waterlineSec = 0;
    MediaPlaybackDiagnostics.network = '';
    MediaPlaybackDiagnostics.history = '';
    MediaPlaybackDiagnostics.durationMs = 0;
    MediaPlaybackDiagnostics.width = 0;
    MediaPlaybackDiagnostics.height = 0;
    MediaPlaybackDiagnostics.positionMs = 0;
    MediaPlaybackDiagnostics.bufferedMs = 0;
    MediaPlaybackDiagnostics.bufferedPercent = 0;
    MediaPlaybackDiagnostics.rebufferCount = 0;
    MediaPlaybackDiagnostics.bufferingSince = 0;
    MediaPlaybackDiagnostics.lastBufferDurationMs = 0;
    MediaPlaybackDiagnostics.lastBufferAt = 0;
    MediaPlaybackDiagnostics.downloadRateBps = -1;
    MediaPlaybackDiagnostics.playerBufferSec = -1;
    MediaPlaybackDiagnostics.downloading = -1;
    MediaPlaybackDiagnostics.proxyRateBps = 0;
    MediaPlaybackDiagnostics.cacheHits = 0;
    MediaPlaybackDiagnostics.route = '';
    MediaPlaybackDiagnostics.planMode = '';
    MediaPlaybackDiagnostics.videoCodec = '';
    MediaPlaybackDiagnostics.audioCodec = '';
    MediaPlaybackDiagnostics.container = '';
    MediaPlaybackDiagnostics.pushState = '';
    MediaPlaybackDiagnostics.rangeRequests = 0;
    MediaPlaybackDiagnostics.sentBytes = 0;
    MediaPlaybackDiagnostics.note = '';
  }

  /** 切换/绑定播放源（不重置重缓冲计数） */
  static updateSource(mode: string, fileSize: number, mime: string, bufferTargetSec: number,
    waterlineSec: number, network: string): void {
    MediaPlaybackDiagnostics.mode = mode;
    MediaPlaybackDiagnostics.fileSize = fileSize;
    MediaPlaybackDiagnostics.mime = mime;
    MediaPlaybackDiagnostics.bufferTargetSec = bufferTargetSec;
    MediaPlaybackDiagnostics.waterlineSec = waterlineSec;
    MediaPlaybackDiagnostics.network = network;
    if (MediaPlaybackDiagnostics.history.length === 0) {
      MediaPlaybackDiagnostics.history = mode;
    } else if (MediaPlaybackDiagnostics.history !== mode) {
      MediaPlaybackDiagnostics.history = `${MediaPlaybackDiagnostics.history}>${mode}`;
    }
    MediaPlaybackDiagnostics.positionMs = 0;
    MediaPlaybackDiagnostics.bufferedMs = 0;
    MediaPlaybackDiagnostics.bufferedPercent = 0;
    MediaPlaybackDiagnostics.downloadRateBps = -1;
    MediaPlaybackDiagnostics.playerBufferSec = -1;
    MediaPlaybackDiagnostics.downloading = -1;
    MediaPlaybackDiagnostics.proxyRateBps = 0;
    MediaPlaybackDiagnostics.cacheHits = 0;
    MediaPlaybackDiagnostics.route = '';
    MediaPlaybackDiagnostics.planMode = '';
    MediaPlaybackDiagnostics.pushState = '';
    MediaPlaybackDiagnostics.rangeRequests = 0;
    MediaPlaybackDiagnostics.sentBytes = 0;
  }

  /** 播放器 prepared */
  static prepared(durationMs: number, width: number, height: number): void {
    MediaPlaybackDiagnostics.durationMs = durationMs;
    MediaPlaybackDiagnostics.width = width;
    MediaPlaybackDiagnostics.height = height;
  }

  /** 路由结果 */
  static setRoute(kind: string, mode: string, reason: string, container: string,
    videoCodec: string, audioCodec: string): void {
    MediaPlaybackDiagnostics.route = kind;
    MediaPlaybackDiagnostics.planMode = `${mode}/${reason}`;
    MediaPlaybackDiagnostics.container = container;
    MediaPlaybackDiagnostics.videoCodec = videoCodec;
    MediaPlaybackDiagnostics.audioCodec = audioCodec;
  }

  /** 缓冲开始 */
  static bufferStart(positionMs: number, bufferedMs: number): void {
    MediaPlaybackDiagnostics.rebufferCount = MediaPlaybackDiagnostics.rebufferCount + 1;
    MediaPlaybackDiagnostics.bufferingSince = Date.now();
    MediaPlaybackDiagnostics.lastBufferAt = MediaPlaybackDiagnostics.bufferingSince;
    MediaPlaybackDiagnostics.positionMs = positionMs;
    MediaPlaybackDiagnostics.bufferedMs = bufferedMs;
  }

  /** 缓冲结束 */
  static bufferEnd(): void {
    if (MediaPlaybackDiagnostics.bufferingSince > 0) {
      MediaPlaybackDiagnostics.lastBufferDurationMs =
        Date.now() - MediaPlaybackDiagnostics.bufferingSince;
      MediaPlaybackDiagnostics.bufferingSince = 0;
    }
  }

  /** 播放器缓冲/下载信息（每秒刷新） */
  static info(downloadRateBps: number, playerBufferSec: number, downloading: number): void {
    MediaPlaybackDiagnostics.downloadRateBps = downloadRateBps;
    MediaPlaybackDiagnostics.playerBufferSec = playerBufferSec;
    MediaPlaybackDiagnostics.downloading = downloading;
  }

  /** 播放位置与缓冲 */
  static updatePosition(positionMs: number, bufferedMs: number, bufferedPercent: number): void {
    MediaPlaybackDiagnostics.positionMs = positionMs;
    MediaPlaybackDiagnostics.bufferedMs = bufferedMs;
    MediaPlaybackDiagnostics.bufferedPercent = bufferedPercent;
  }

  /** 代理层实际下载速率 */
  static setProxyRate(bytesPerSec: number): void {
    MediaPlaybackDiagnostics.proxyRateBps = bytesPerSec > 0 ? bytesPerSec : 0;
  }

  /** 代理块缓存命中数 */
  static setCacheHits(hits: number): void {
    MediaPlaybackDiagnostics.cacheHits = hits > 0 ? hits : 0;
  }

  /** 推流送达诊断 */
  static setDelivery(pushState: string, rangeRequests: number, sentBytes: number): void {
    MediaPlaybackDiagnostics.pushState = pushState;
    MediaPlaybackDiagnostics.rangeRequests = rangeRequests;
    MediaPlaybackDiagnostics.sentBytes = sentBytes;
  }

  /** 备注（回退/错误原因） */
  static setNote(note: string): void {
    MediaPlaybackDiagnostics.note = note;
  }

  /** 诊断文本 */
  static text(): string {
    if (MediaPlaybackDiagnostics.mode.length === 0) {
      return 'media: no playback recorded';
    }
    const sizeMb: number = MediaPlaybackDiagnostics.fileSize > 0
      ? MediaPlaybackDiagnostics.fileSize / (1024 * 1024) : 0;
    const durationSec: number = MediaPlaybackDiagnostics.durationMs > 0
      ? MediaPlaybackDiagnostics.durationMs / 1000 : 0;
    let bitrateMbps: number = -1;
    if (MediaPlaybackDiagnostics.fileSize > 0 && MediaPlaybackDiagnostics.durationMs > 0) {
      bitrateMbps = MediaPlaybackDiagnostics.fileSize * 8 * 1000 /
        MediaPlaybackDiagnostics.durationMs / (1024 * 1024);
    }
    const rateMbps: number = MediaPlaybackDiagnostics.downloadRateBps >= 0
      ? MediaPlaybackDiagnostics.downloadRateBps / (1024 * 1024) : -1;
    const bufferedSec: number = MediaPlaybackDiagnostics.bufferedMs / 1000;
    const positionSec: number = MediaPlaybackDiagnostics.positionMs / 1000;
    const lastBufferSec: number = MediaPlaybackDiagnostics.lastBufferDurationMs / 1000;
    const line1: string = `mode=${MediaPlaybackDiagnostics.mode} ` +
      `path=${MediaPlaybackDiagnostics.history.length > 0 ? MediaPlaybackDiagnostics.history : '-'} ` +
      `net=${MediaPlaybackDiagnostics.network} mime=${MediaPlaybackDiagnostics.mime}`;
    const line2: string = `size=${sizeMb.toFixed(1)}MB duration=${durationSec.toFixed(1)}s ` +
      `res=${MediaPlaybackDiagnostics.width}x${MediaPlaybackDiagnostics.height} ` +
      `bitrate=${bitrateMbps >= 0 ? bitrateMbps.toFixed(2) : '-'}Mbps ` +
      `route=${MediaPlaybackDiagnostics.route.length > 0 ? MediaPlaybackDiagnostics.route : '-'} ` +
      `plan=${MediaPlaybackDiagnostics.planMode.length > 0 ?
        MediaPlaybackDiagnostics.planMode : '-'}`;
    const line2b: string = `container=${MediaPlaybackDiagnostics.container.length > 0 ?
      MediaPlaybackDiagnostics.container : '-'} ` +
      `vcodec=${MediaPlaybackDiagnostics.videoCodec.length > 0 ?
        MediaPlaybackDiagnostics.videoCodec : '-'} ` +
      `acodec=${MediaPlaybackDiagnostics.audioCodec.length > 0 ?
        MediaPlaybackDiagnostics.audioCodec : '-'}`;
    const line2c: string = `push=${MediaPlaybackDiagnostics.pushState.length > 0 ?
      MediaPlaybackDiagnostics.pushState : '-'} ` +
      `req=${MediaPlaybackDiagnostics.rangeRequests} ` +
      `sent=${(MediaPlaybackDiagnostics.sentBytes / (1024 * 1024)).toFixed(2)}MB`;
    const line3: string = `bufTarget=${MediaPlaybackDiagnostics.bufferTargetSec}s ` +
      `waterline=${MediaPlaybackDiagnostics.waterlineSec}s ` +
      `pos=${positionSec.toFixed(1)}s buffered=${bufferedSec.toFixed(1)}s ` +
      `bufPct=${MediaPlaybackDiagnostics.bufferedPercent.toFixed(1)}%`;
    const line4: string = `rebuffer=${MediaPlaybackDiagnostics.rebufferCount} ` +
      `lastBuffer=${lastBufferSec.toFixed(1)}s ` +
      `rate=${rateMbps >= 0 ? rateMbps.toFixed(2) : '-'}Mbps ` +
      `playerBuf=${MediaPlaybackDiagnostics.playerBufferSec >= 0 ?
        MediaPlaybackDiagnostics.playerBufferSec.toFixed(1) : '-'}s ` +
      `downloading=${MediaPlaybackDiagnostics.downloading} ` +
      `proxyRate=${(MediaPlaybackDiagnostics.proxyRateBps / (1024 * 1024)).toFixed(2)}MB/s ` +
      `cacheHits=${MediaPlaybackDiagnostics.cacheHits}`;
    const line5: string = `note=${MediaPlaybackDiagnostics.note.length > 0
      ? MediaPlaybackDiagnostics.note : '-'}`;
    const line6: string = DeviceMediaProfileStore.summaryText();
    return `${line1}\n${line2}\n${line2b}\n${line2c}\n${line3}\n${line4}\n${line5}\n${line6}`;
  }
}
