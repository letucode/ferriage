/**
 * 备份网络门禁。
 * 仅判断“系统默认网络是否为 Wi-Fi”，并用网络事件驱动等待；
 * 不做网络绑定，上传沿用系统默认路由。
 */

import { AsyncCallback } from '@ohos.base';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'BackupNetwork';
/** 等待下一个网络事件的兜底超时 */
const WAIT_TIMEOUT_MS: number = 3000;

/** 备份网络门禁 */
export class BackupNetwork {
  private static netConnection: connection.NetConnection | null = null;
  private static observer: AsyncCallback<void> | null = null;
  private static waiters: Array<() => void> = [];
  private static refCount: number = 0;

  /** 标记有备份使用网络监听（引用计数） */
  static retain(): void {
    BackupNetwork.refCount = BackupNetwork.refCount + 1;
    BackupNetwork.ensureListeners();
  }

  /** 释放引用；为 0 时注销全部监听 */
  static release(): void {
    BackupNetwork.refCount = BackupNetwork.refCount > 0 ? BackupNetwork.refCount - 1 : 0;
    if (BackupNetwork.refCount === 0) {
      BackupNetwork.dispose();
    }
  }

  /** 主动唤醒所有等待者（用于取消 WiFi 等待） */
  static wake(): void {
    BackupNetwork.notifyWaiters();
  }

  /** 当前系统默认网络是否为允许的备份网络（Wi-Fi 或以太网） */
  static defaultIsAllowedNetwork(): boolean {
    try {
      const net: connection.NetHandle = connection.getDefaultNetSync();
      if (net === undefined || net.netId === 0) {
        return false;
      }
      const capabilities: connection.NetCapabilities = connection.getNetCapabilitiesSync(net);
      return capabilities.bearerTypes.indexOf(connection.NetBearType.BEARER_WIFI) >= 0 ||
        capabilities.bearerTypes.indexOf(connection.NetBearType.BEARER_ETHERNET) >= 0;
    } catch (error) {
      return false;
    }
  }

  /** 等待默认网络切回允许的备份网络；被取消时返回 false */
  static async waitForWifi(isCancelled: () => boolean, onWait: () => void): Promise<boolean> {
    BackupNetwork.ensureListeners();
    while (true) {
      if (BackupNetwork.defaultIsAllowedNetwork()) {
        return true;
      }
      if (isCancelled()) {
        return false;
      }
      onWait();
      await BackupNetwork.waitNext(WAIT_TIMEOUT_MS);
    }
  }

  /**
   * 引用计数归零时仅唤醒等待者，不注销监听。
   * 连接与监听在进程内单例复用，避免反复 retain/release 造成
   * 匿名事件处理器无法移除而泄漏（net.on 的匿名函数无法 off）。
   */
  static dispose(): void {
    BackupNetwork.notifyWaiters();
  }

  /** 懒注册网络事件监听 */
  private static ensureListeners(): void {
    if (BackupNetwork.netConnection !== null) {
      return;
    }
    try {
      const net: connection.NetConnection = connection.createNetConnection();
      const observer: AsyncCallback<void> = (error: BusinessError): void => {
        BackupNetwork.notifyWaiters();
      };
      net.register(observer);
      net.on('netAvailable', (handle: connection.NetHandle): void => {
        BackupNetwork.notifyWaiters();
      });
      net.on('netLost', (handle: connection.NetHandle): void => {
        BackupNetwork.notifyWaiters();
      });
      net.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
        BackupNetwork.notifyWaiters();
      });
      BackupNetwork.netConnection = net;
      BackupNetwork.observer = observer;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'register listeners failed: %{public}s',
        error instanceof Error ? error.message : 'unknown');
      BackupNetwork.netConnection = null;
      BackupNetwork.observer = null;
    }
  }

  /** 唤醒全部等待者 */
  private static notifyWaiters(): void {
    if (BackupNetwork.waiters.length === 0) {
      return;
    }
    const pending: Array<() => void> = BackupNetwork.waiters;
    BackupNetwork.waiters = [];
    for (let index = 0; index < pending.length; index++) {
      pending[index]();
    }
  }

  /** 等待下一个网络事件，超时兜底；被提前唤醒时清理定时器 */
  private static waitNext(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      let settled: boolean = false;
      let timer: number = -1;
      const finish: () => void = (): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer >= 0) {
          clearTimeout(timer);
          timer = -1;
        }
        resolve();
      };
      BackupNetwork.waiters.push(finish);
      timer = setTimeout((): void => {
        const index: number = BackupNetwork.waiters.indexOf(finish);
        if (index >= 0) {
          BackupNetwork.waiters.splice(index, 1);
        }
        finish();
      }, ms);
    });
  }
}
