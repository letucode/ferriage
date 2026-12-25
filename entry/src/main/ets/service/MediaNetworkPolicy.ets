/**
 * 媒体网络策略：默认网络是否计费、缓冲目标、蜂窝提示与完整转码门禁。
 */

import { BackupNetwork } from './BackupNetwork';

/** 媒体网络策略 */
export class MediaNetworkPolicy {
  /** 蜂窝下允许自动完整转码的最大文件大小 */
  static readonly CELLULAR_TRANSCODE_LIMIT: number = 100 * 1024 * 1024;
  /** 每次运行只提示一次蜂窝限流 */
  private static cellularNoticeShown: boolean = false;
  /** 测试开关：强制跳过代理直连，走边转 */
  private static forceProgressive: boolean = false;

  /** 当前默认网络是否非计费（Wi-Fi / 以太网） */
  static isUnmetered(): boolean {
    return BackupNetwork.defaultIsAllowedNetwork();
  }

  /** 缓冲目标秒数：Wi-Fi 上限 300s，蜂窝 60s（prepared 后会按码率再调整） */
  static bufferSeconds(): number {
    return MediaNetworkPolicy.isUnmetered() ? 300 : 60;
  }

  /** 起播/恢复水位：Wi-Fi 5s，蜂窝 3s（更快开播） */
  static playingWaterlineSeconds(): number {
    return MediaNetworkPolicy.isUnmetered() ? 5 : 3;
  }

  /** 是否强制边转（仅诊断测试） */
  static isForceProgressive(): boolean {
    return MediaNetworkPolicy.forceProgressive;
  }

  /** 设置强制边转测试开关 */
  static setForceProgressive(value: boolean): void {
    MediaNetworkPolicy.forceProgressive = value;
  }

  /** 变速追赶水位：比起播水位大 2s */
  static quickPlayThreshold(): number {
    return MediaNetworkPolicy.playingWaterlineSeconds() + 2;
  }

  /** 是否应弹出蜂窝限流提示（每次运行一次） */
  static shouldShowCellularNotice(): boolean {
    if (MediaNetworkPolicy.isUnmetered()) {
      return false;
    }
    if (MediaNetworkPolicy.cellularNoticeShown) {
      return false;
    }
    MediaNetworkPolicy.cellularNoticeShown = true;
    return true;
  }

  /** 蜂窝下是否允许自动完整转码（大小未知时放行） */
  static allowsFullTranscode(size: number): boolean {
    if (MediaNetworkPolicy.isUnmetered()) {
      return true;
    }
    if (size <= 0) {
      return true;
    }
    return size <= MediaNetworkPolicy.CELLULAR_TRANSCODE_LIMIT;
  }
}
