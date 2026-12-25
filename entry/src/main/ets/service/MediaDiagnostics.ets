/**
 * 媒体播放诊断：统一 hilog 与最近事件环形缓冲，便于定位“为什么播不了”。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { FfmpegBridge } from './FfmpegBridge';
import { Strings } from '../common/Strings';

const MEDIA_DOMAIN: number = 0x0001;
const MEDIA_TAG: string = 'MediaPlay';
const MAX_EVENTS: number = 50;

/** 诊断事件 */
export interface MediaDiagEvent {
  at: number;
  level: string;
  key: string;
  detail: string;
}

/** 播放诊断 */
export class MediaDiagnostics {
  private static events: MediaDiagEvent[] = [];

  /** 普通事件 */
  static log(key: string, detail: string): void {
    hilog.info(MEDIA_DOMAIN, MEDIA_TAG, '[%{public}s] %{public}s', key, detail);
    MediaDiagnostics.push('I', key, detail);
  }

  /** 警告 */
  static warn(key: string, detail: string): void {
    hilog.warn(MEDIA_DOMAIN, MEDIA_TAG, '[%{public}s] %{public}s', key, detail);
    MediaDiagnostics.push('W', key, detail);
  }

  /** 错误 */
  static error(key: string, detail: string): void {
    hilog.error(MEDIA_DOMAIN, MEDIA_TAG, '[%{public}s] %{public}s', key, detail);
    MediaDiagnostics.push('E', key, detail);
  }

  /** 兼容引擎描述 */
  static engineText(): string {
    if (FfmpegBridge.isAvailable()) {
      return `FFmpeg ${FfmpegBridge.versionText()}`;
    }
    return Strings.textOr($r('app.string.diag_engine_disabled').id, 'Stub (disabled)');
  }

  /** 诊断快照 */
  static snapshot(): string {
    const lines: string[] = [`Engine: ${MediaDiagnostics.engineText()}`];
    for (let index = 0; index < MediaDiagnostics.events.length; index++) {
      const item: MediaDiagEvent = MediaDiagnostics.events[index];
      const time: Date = new Date(item.at);
      lines.push(`${time.toTimeString().substring(0, 8)} ${item.level} ${item.key}: ${item.detail}`);
    }
    return lines.join('\n');
  }

  /** 记录到环形缓冲 */
  private static push(level: string, key: string, detail: string): void {
    MediaDiagnostics.events.push({
      at: Date.now(),
      level: level,
      key: key,
      detail: detail
    });
    if (MediaDiagnostics.events.length > MAX_EVENTS) {
      MediaDiagnostics.events.shift();
    }
  }
}
