/**
 * FFmpeg 原生桥封装。
 * 原生模块未提供（stub）时 isAvailable() 返回 false，调用方退化为系统播放器 + AVTranscoder。
 */

import ffmpegBridge from 'libffmpegbridge.so';
import { Strings } from '../common/Strings';

/** 探测结果 */
export interface FfmpegProbeInfo {
  available: boolean;
  ok: boolean;
  container: string;
  videoCodec: string;
  audioCodec: string;
  pixFmt: string;
  profile: string;
  width: number;
  height: number;
  durationMs: number;
  hasVideo: boolean;
  hasAudio: boolean;
}

/** 空探测结果 */
export function createEmptyFfmpegProbe(): FfmpegProbeInfo {
  return {
    available: false,
    ok: false,
    container: '',
    videoCodec: '',
    audioCodec: '',
    pixFmt: '',
    profile: '',
    width: 0,
    height: 0,
    durationMs: 0,
    hasVideo: false,
    hasAudio: false
  };
}

/** 兼容模式 */
export enum CompatMode {
  Remux = 'remux',
  Audio = 'audio',
  Video = 'video'
}

/** 原生桥 */
export class FfmpegBridge {
  /** 是否具备真实 FFmpeg 能力 */
  static isAvailable(): boolean {
    try {
      return ffmpegBridge.version() !== 'stub';
    } catch (error) {
      return false;
    }
  }

  /** 原生库版本 */
  static versionText(): string {
    try {
      return ffmpegBridge.version();
    } catch (error) {
      return Strings.textOr($r('app.string.diag_value_disabled').id, 'stub');
    }
  }

  /** 原生库编译配置 */
  static configurationText(): string {
    try {
      return ffmpegBridge.configuration();
    } catch (error) {
      return Strings.textOr($r('app.string.diag_value_disabled').id, 'stub');
    }
  }

  /** 枚举本机 AVCodec 编解码能力（JSON 字符串） */
  static async codecCapabilities(): Promise<string> {
    try {
      return await ffmpegBridge.codecCapabilities();
    } catch (error) {
      return '{}';
    }
  }

  /** 探测媒体信息 */
  static async probe(url: string, headers: string = ''): Promise<FfmpegProbeInfo> {
    if (url.length === 0 || !FfmpegBridge.isAvailable()) {
      return createEmptyFfmpegProbe();
    }
    try {
      const probeTask: Promise<string> = ffmpegBridge.probe(url, headers);
      const text: string = await probeTask;
      const parsed: FfmpegProbeInfo = JSON.parse(text) as FfmpegProbeInfo;
      return parsed;
    } catch (error) {
      return createEmptyFfmpegProbe();
    }
  }

  /** 构造原生任务参数（key=value;key=value） */
  static optionsText(mode: string, videoCodec: string, audioCodec: string, format: string,
    audioBitrate: number, videoBitrate: number, maxHeight: number,
    frag: boolean = false): string {
    return `mode=${mode};vcodec=${videoCodec};acodec=${audioCodec};format=${format};` +
      `abitrate=${audioBitrate};vbitrate=${videoBitrate};maxheight=${maxHeight};` +
      `frag=${frag ? '1' : '0'}`;
  }

  /** 启动异步兼容任务 */
  static async start(jobId: string, inputUrl: string, outputPath: string,
    options: string, headers: string = ''): Promise<boolean> {
    if (!FfmpegBridge.isAvailable()) {
      return false;
    }
    try {
      return await ffmpegBridge.startJob(jobId, inputUrl, outputPath, options, headers);
    } catch (error) {
      return false;
    }
  }

  /** 任务进度 0-100 */
  static progressOf(jobId: string): number {
    try {
      return ffmpegBridge.progress(jobId);
    } catch (error) {
      return 0;
    }
  }

  /** 任务状态 */
  static stateOf(jobId: string): string {
    try {
      return ffmpegBridge.state(jobId);
    } catch (error) {
      return 'error';
    }
  }

  /** 取消任务 */
  static cancelJob(jobId: string): void {
    try {
      ffmpegBridge.cancel(jobId);
    } catch (error) {
      return;
    }
  }
}
