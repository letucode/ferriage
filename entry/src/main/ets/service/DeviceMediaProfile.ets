/**
 * 设备媒体能力画像：官方 AVPlayer 容器基线 + 设备实际 codec 解码能力。
 * 画像持久化到 preferences，播放路由只读取画像，不再每次临时硬编码判断。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
import { FfmpegBridge } from './FfmpegBridge';
import { FfmpegProbeInfo } from './FfmpegBridge';

const STORE_NAME: string = 'nextcloud_device_media_profile';
const KEY_PROFILE: string = 'profile';
const SCHEMA_VERSION: number = 1;

const BASELINE_VIDEO_CONTAINERS: string[] = [
  'mp4', 'mov', 'm4v', '3gp', '3g2', 'mpegts', 'm2ts', 'matroska'
];
const BASELINE_AUDIO_CONTAINERS: string[] = [
  'm4a', 'mp4', 'aac', 'mp3', 'ogg', 'opus', 'wav', 'flac', 'amr', 'ape'
];
const FALLBACK_VIDEO_CODECS: string[] = [
  'h264', 'avc', 'hevc', 'h265', 'mpeg4', 'vp8', 'vp9', 'av1'
];
const FALLBACK_AUDIO_CODECS: string[] = [
  'aac', 'mp3', 'flac', 'vorbis', 'opus'
];

/** codecCapabilities() 返回的单项 */
export interface CodecCapabilityEntry {
  name: string;
  mime: string;
  hardware: boolean;
  detail: string;
}

/** codecCapabilities() 返回的完整 JSON */
export interface CodecCapabilityJson {
  videoDecoders: CodecCapabilityEntry[];
  videoEncoders: CodecCapabilityEntry[];
  audioDecoders: CodecCapabilityEntry[];
  audioEncoders: CodecCapabilityEntry[];
}

/** 持久化的设备媒体画像 */
export interface DeviceMediaProfile {
  schemaVersion: number;
  apiVersion: number;
  deviceModel: string;
  generatedAt: number;
  videoContainers: string[];
  audioContainers: string[];
  verifiedVideoContainers: string[];
  verifiedAudioContainers: string[];
  rejectedVideoContainers: string[];
  rejectedAudioContainers: string[];
  videoDecoders: string[];
  audioDecoders: string[];
  videoEncoders: string[];
  audioEncoders: string[];
  rejectedVideoCodecs: string[];
  rejectedAudioCodecs: string[];
}

/** 设备媒体画像存储与查询 */
export class DeviceMediaProfileStore {
  static ENABLED: boolean = true;
  private static profile: DeviceMediaProfile | null = null;
  private static loading: Promise<DeviceMediaProfile> | null = null;

  /** 启动/首播时确保画像就绪 */
  static async ensure(context: common.Context): Promise<DeviceMediaProfile> {
    if (!DeviceMediaProfileStore.ENABLED) {
      return DeviceMediaProfileStore.baselineProfile();
    }
    if (DeviceMediaProfileStore.profile !== null) {
      return DeviceMediaProfileStore.profile;
    }
    if (DeviceMediaProfileStore.loading !== null) {
      return DeviceMediaProfileStore.loading;
    }
    DeviceMediaProfileStore.loading = DeviceMediaProfileStore.loadOrCreate(context);
    try {
      return await DeviceMediaProfileStore.loading;
    } finally {
      DeviceMediaProfileStore.loading = null;
    }
  }

  /** 当前画像；未就绪时返回 null */
  static current(): DeviceMediaProfile | null {
    return DeviceMediaProfileStore.profile;
  }

  /** 重新查询设备能力并清空自学习结果 */
  static async refresh(context: common.Context): Promise<DeviceMediaProfile> {
    const codecSet: CodecCapabilityJson = await DeviceMediaProfileStore.capabilities();
    const next: DeviceMediaProfile = DeviceMediaProfileStore.baselineProfile();
    next.generatedAt = Date.now();
    next.videoDecoders = DeviceMediaProfileStore.namesOf(codecSet.videoDecoders, true);
    next.audioDecoders = DeviceMediaProfileStore.namesOf(codecSet.audioDecoders, false);
    next.videoEncoders = DeviceMediaProfileStore.namesOf(codecSet.videoEncoders, true);
    next.audioEncoders = DeviceMediaProfileStore.namesOf(codecSet.audioEncoders, false);
    DeviceMediaProfileStore.profile = next;
    await DeviceMediaProfileStore.save(context, next);
    return next;
  }

  /** 容器是否允许直连 */
  static containerAllowed(kind: string, container: string): boolean {
    const current: DeviceMediaProfile | null = DeviceMediaProfileStore.profile;
    if (current === null) {
      return false;
    }
    const normalized: string = container.toLowerCase();
    if (normalized.length === 0) {
      return false;
    }
    const rejected: string[] = kind === 'audio'
      ? current.rejectedAudioContainers : current.rejectedVideoContainers;
    if (DeviceMediaProfileStore.matchesAny(normalized, rejected)) {
      return false;
    }
    const verified: string[] = kind === 'audio'
      ? current.verifiedAudioContainers : current.verifiedVideoContainers;
    if (DeviceMediaProfileStore.matchesAny(normalized, verified)) {
      return true;
    }
    const baseline: string[] = kind === 'audio'
      ? current.audioContainers : current.videoContainers;
    return DeviceMediaProfileStore.matchesAny(normalized, baseline);
  }

  /** 视频 codec 是否受设备支持 */
  static videoCodecAllowed(codec: string): boolean {
    const current: DeviceMediaProfile | null = DeviceMediaProfileStore.profile;
    if (current === null) {
      return false;
    }
    const normalized: string = codec.toLowerCase();
    if (normalized.length === 0) {
      return false;
    }
    if (DeviceMediaProfileStore.matchesAny(normalized, current.rejectedVideoCodecs)) {
      return false;
    }
    return DeviceMediaProfileStore.matchesAny(normalized, current.videoDecoders);
  }

  /** 音频 codec 是否受设备支持 */
  static audioCodecAllowed(codec: string): boolean {
    const current: DeviceMediaProfile | null = DeviceMediaProfileStore.profile;
    if (current === null) {
      return false;
    }
    const normalized: string = codec.toLowerCase();
    if (normalized.length === 0) {
      return false;
    }
    if (DeviceMediaProfileStore.matchesAny(normalized, current.rejectedAudioCodecs)) {
      return false;
    }
    return DeviceMediaProfileStore.matchesAny(normalized, current.audioDecoders);
  }

  /** 直连成功：标记容器已验证，并恢复对应 codec */
  static async markDirectSuccess(context: common.Context, probe: FfmpegProbeInfo,
    kind: string): Promise<void> {
    const current: DeviceMediaProfile | null = DeviceMediaProfileStore.profile;
    if (current === null || !probe.ok) {
      return;
    }
    const container: string = probe.container.toLowerCase();
    if (container.length > 0) {
      DeviceMediaProfileStore.removeValue(
        kind === 'audio' ? current.rejectedAudioContainers : current.rejectedVideoContainers,
        container);
      DeviceMediaProfileStore.addValue(
        kind === 'audio' ? current.verifiedAudioContainers : current.verifiedVideoContainers,
        container);
    }
    if (probe.hasVideo) {
      DeviceMediaProfileStore.removeValue(current.rejectedVideoCodecs,
        probe.videoCodec.toLowerCase());
    }
    if (probe.hasAudio) {
      DeviceMediaProfileStore.removeValue(current.rejectedAudioCodecs,
        probe.audioCodec.toLowerCase());
    }
    await DeviceMediaProfileStore.save(context, current);
  }

  /** 5400106 失败：按当前模式写入拒绝项 */
  static async markDirectFailure(context: common.Context, probe: FfmpegProbeInfo,
    kind: string, mode: string): Promise<void> {
    const current: DeviceMediaProfile | null = DeviceMediaProfileStore.profile;
    if (current === null || !probe.ok) {
      return;
    }
    if (mode === 'direct') {
      const container: string = probe.container.toLowerCase();
      if (container.length > 0) {
        DeviceMediaProfileStore.removeValue(
          kind === 'audio' ? current.verifiedAudioContainers : current.verifiedVideoContainers,
          container);
        DeviceMediaProfileStore.addValue(
          kind === 'audio' ? current.rejectedAudioContainers : current.rejectedVideoContainers,
          container);
      }
    } else if (mode === 'remux') {
      DeviceMediaProfileStore.addValue(current.rejectedVideoCodecs,
        probe.videoCodec.toLowerCase());
      DeviceMediaProfileStore.addValue(current.rejectedAudioCodecs,
        probe.audioCodec.toLowerCase());
    } else if (mode === 'copyvideo') {
      DeviceMediaProfileStore.addValue(current.rejectedVideoCodecs,
        probe.videoCodec.toLowerCase());
    } else if (mode === 'copyaudio') {
      DeviceMediaProfileStore.addValue(current.rejectedAudioCodecs,
        probe.audioCodec.toLowerCase());
    }
    await DeviceMediaProfileStore.save(context, current);
  }

  /** 诊断摘要 */
  static summaryText(): string {
    const current: DeviceMediaProfile | null = DeviceMediaProfileStore.profile;
    if (current === null) {
      return 'device profile: not ready';
    }
    return `profile api=${current.apiVersion} model=${current.deviceModel} ` +
      `vDec=${current.videoDecoders.length} aDec=${current.audioDecoders.length} ` +
      `rejectedV=${current.rejectedVideoContainers.length}/${current.rejectedVideoCodecs.length} ` +
      `rejectedA=${current.rejectedAudioContainers.length}/${current.rejectedAudioCodecs.length}`;
  }

  private static async loadOrCreate(context: common.Context): Promise<DeviceMediaProfile> {
    const loaded: DeviceMediaProfile | null = await DeviceMediaProfileStore.load(context);
    if (loaded !== null && DeviceMediaProfileStore.valid(loaded)) {
      DeviceMediaProfileStore.profile = loaded;
      return loaded;
    }
    const codecSet: CodecCapabilityJson = await DeviceMediaProfileStore.capabilities();
    const next: DeviceMediaProfile = DeviceMediaProfileStore.baselineProfile();
    next.generatedAt = Date.now();
    next.videoDecoders = DeviceMediaProfileStore.namesOf(codecSet.videoDecoders, true);
    next.audioDecoders = DeviceMediaProfileStore.namesOf(codecSet.audioDecoders, false);
    next.videoEncoders = DeviceMediaProfileStore.namesOf(codecSet.videoEncoders, true);
    next.audioEncoders = DeviceMediaProfileStore.namesOf(codecSet.audioEncoders, false);
    DeviceMediaProfileStore.profile = next;
    await DeviceMediaProfileStore.save(context, next);
    return next;
  }

  private static baselineProfile(): DeviceMediaProfile {
    return {
      schemaVersion: SCHEMA_VERSION,
      apiVersion: DeviceMediaProfileStore.apiVersion(),
      deviceModel: DeviceMediaProfileStore.deviceModel(),
      generatedAt: 0,
      videoContainers: BASELINE_VIDEO_CONTAINERS.slice(),
      audioContainers: BASELINE_AUDIO_CONTAINERS.slice(),
      verifiedVideoContainers: [],
      verifiedAudioContainers: [],
      rejectedVideoContainers: [],
      rejectedAudioContainers: [],
      videoDecoders: FALLBACK_VIDEO_CODECS.slice(),
      audioDecoders: FALLBACK_AUDIO_CODECS.slice(),
      videoEncoders: [],
      audioEncoders: [],
      rejectedVideoCodecs: [],
      rejectedAudioCodecs: []
    };
  }

  private static async capabilities(): Promise<CodecCapabilityJson> {
    try {
      const text: string = await FfmpegBridge.codecCapabilities();
      const parsed: CodecCapabilityJson = JSON.parse(text) as CodecCapabilityJson;
      if (parsed.videoDecoders === undefined || parsed.audioDecoders === undefined) {
        return DeviceMediaProfileStore.emptyCapabilities();
      }
      return parsed;
    } catch (error) {
      return DeviceMediaProfileStore.emptyCapabilities();
    }
  }

  private static emptyCapabilities(): CodecCapabilityJson {
    return {
      videoDecoders: [],
      videoEncoders: [],
      audioDecoders: [],
      audioEncoders: []
    };
  }

  private static namesOf(entries: CodecCapabilityEntry[], video: boolean): string[] {
    const names: string[] = [];
    for (let index = 0; index < entries.length; index++) {
      const codec: string = DeviceMediaProfileStore.codecOfMime(entries[index].mime, video);
      if (codec.length > 0) {
        DeviceMediaProfileStore.addValue(names, codec);
      }
    }
    if (names.length === 0) {
      return (video ? FALLBACK_VIDEO_CODECS : FALLBACK_AUDIO_CODECS).slice();
    }
    return names;
  }

  private static codecOfMime(mime: string, video: boolean): string {
    const normalized: string = mime.toLowerCase();
    if (video) {
      if (normalized === 'video/avc') {
        return 'h264';
      }
      if (normalized === 'video/hevc') {
        return 'hevc';
      }
      if (normalized === 'video/mp4v-es') {
        return 'mpeg4';
      }
      if (normalized === 'video/mpeg2') {
        return 'mpeg2video';
      }
      if (normalized === 'video/h263') {
        return 'h263';
      }
      if (normalized === 'video/x-vnd.on2.vp8') {
        return 'vp8';
      }
      if (normalized === 'video/x-vnd.on2.vp9') {
        return 'vp9';
      }
      if (normalized === 'video/av01') {
        return 'av1';
      }
      return '';
    }
    if (normalized === 'audio/mp4a-latm') {
      return 'aac';
    }
    if (normalized === 'audio/mpeg') {
      return 'mp3';
    }
    if (normalized === 'audio/flac') {
      return 'flac';
    }
    if (normalized === 'audio/vorbis') {
      return 'vorbis';
    }
    if (normalized === 'audio/opus') {
      return 'opus';
    }
    if (normalized === 'audio/ac3') {
      return 'ac3';
    }
    if (normalized === 'audio/eac3') {
      return 'eac3';
    }
    if (normalized === 'audio/vnd.dts') {
      return 'dts';
    }
    if (normalized.startsWith('audio/raw') || normalized.indexOf('pcm') >= 0) {
      return 'pcm_s16le';
    }
    return '';
  }

  private static matchesAny(value: string, list: string[]): boolean {
    for (let index = 0; index < list.length; index++) {
      const token: string = list[index].toLowerCase();
      if (token.length > 0 && value.indexOf(token) >= 0) {
        return true;
      }
    }
    return false;
  }

  private static addValue(list: string[], value: string): void {
    if (value.length === 0 || DeviceMediaProfileStore.matchesAny(value, list)) {
      return;
    }
    list.push(value);
  }

  private static removeValue(list: string[], value: string): void {
    if (value.length === 0) {
      return;
    }
    for (let index = list.length - 1; index >= 0; index--) {
      if (list[index].toLowerCase() === value) {
        list.splice(index, 1);
      }
    }
  }

  private static valid(profile: DeviceMediaProfile): boolean {
    return profile.schemaVersion === SCHEMA_VERSION &&
      profile.apiVersion === DeviceMediaProfileStore.apiVersion() &&
      profile.deviceModel === DeviceMediaProfileStore.deviceModel() &&
      profile.videoContainers !== undefined &&
      profile.audioContainers !== undefined &&
      profile.videoDecoders !== undefined &&
      profile.audioDecoders !== undefined;
  }

  private static async load(context: common.Context): Promise<DeviceMediaProfile | null> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(KEY_PROFILE, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return null;
      }
      return JSON.parse(raw) as DeviceMediaProfile;
    } catch (error) {
      return null;
    }
  }

  private static async save(context: common.Context, profile: DeviceMediaProfile): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(KEY_PROFILE, JSON.stringify(profile));
      await store.flush();
    } catch (error) {
      return;
    }
  }

  private static apiVersion(): number {
    try {
      return deviceInfo.sdkApiVersion;
    } catch (error) {
      return 0;
    }
  }

  private static deviceModel(): string {
    try {
      return deviceInfo.productModel;
    } catch (error) {
      return 'unknown';
    }
  }
}
