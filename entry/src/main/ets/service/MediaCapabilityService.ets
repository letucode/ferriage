/**
 * 本机 AVCodec 能力诊断服务。
 * Native 层返回 JSON，这里解析成强类型快照并做进程内缓存。
 */

import { FfmpegBridge } from './FfmpegBridge';

/** 单个编解码器能力 */
export interface MediaCodecCapability {
  name: string;
  mime: string;
  hardware: boolean;
  detail: string;
}

/** 本机能力快照 */
export interface MediaCapabilitySnapshot {
  videoDecoders: MediaCodecCapability[];
  videoEncoders: MediaCodecCapability[];
  audioDecoders: MediaCodecCapability[];
  audioEncoders: MediaCodecCapability[];
}

/** 空快照 */
export function createEmptyMediaCapabilitySnapshot(): MediaCapabilitySnapshot {
  return {
    videoDecoders: [],
    videoEncoders: [],
    audioDecoders: [],
    audioEncoders: []
  };
}

/** AVCodec 能力查询 */
export class MediaCapabilityService {
  private static cached: MediaCapabilitySnapshot | null = null;

  /** 读取本机能力；force 为 true 时忽略缓存 */
  static async load(force: boolean = false): Promise<MediaCapabilitySnapshot> {
    if (!force && MediaCapabilityService.cached !== null) {
      return MediaCapabilityService.cached;
    }
    const text: string = await FfmpegBridge.codecCapabilities();
    if (text.length === 0) {
      return createEmptyMediaCapabilitySnapshot();
    }
    const raw = JSON.parse(text) as MediaCapabilitySnapshot;
    const snapshot: MediaCapabilitySnapshot = {
      videoDecoders: raw.videoDecoders ?? [],
      videoEncoders: raw.videoEncoders ?? [],
      audioDecoders: raw.audioDecoders ?? [],
      audioEncoders: raw.audioEncoders ?? []
    };
    MediaCapabilityService.cached = snapshot;
    return snapshot;
  }

  /** 清空缓存 */
  static clear(): void {
    MediaCapabilityService.cached = null;
  }
}
