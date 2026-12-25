import { CapabilityInfo, CloudAccount, createDefaultCapabilities } from '../model/Models';
import { CloudService } from './CloudService';

/** 能力缓存条目 */
interface CapabilityCacheEntry {
  info: CapabilityInfo;
  loadedAt: number;
}

/** 服务器能力缓存：按服务器 + 用户缓存，避免每个视图重复请求 */
export class CapabilityStore {
  private static readonly TTL_MS: number = 5 * 60 * 1000;
  private static cache: Map<string, CapabilityCacheEntry> = new Map();

  private static keyOf(account: CloudAccount): string {
    return `${account.serverUrl}|${account.userId}`;
  }

  /** 读取能力集；过期或 force 时重新请求，失败时保留上一次成功值 */
  static async get(account: CloudAccount, force: boolean = false): Promise<CapabilityInfo> {
    const key: string = CapabilityStore.keyOf(account);
    const cached: CapabilityCacheEntry | undefined = CapabilityStore.cache.get(key);
    const fresh: boolean = cached !== undefined && Date.now() - cached.loadedAt <= CapabilityStore.TTL_MS;
    if (cached !== undefined && fresh && !force) {
      return cached.info;
    }
    try {
      const info: CapabilityInfo = await CloudService.loadCapabilities(account, true);
      CapabilityStore.cache.set(key, { info: info, loadedAt: Date.now() });
      return info;
    } catch (error) {
      if (cached !== undefined) {
        return cached.info;
      }
      return createDefaultCapabilities();
    }
  }

  /** 强制刷新能力集 */
  static refresh(account: CloudAccount): Promise<CapabilityInfo> {
    return CapabilityStore.get(account, true);
  }

  /** 清空缓存（账号退出或调试用） */
  static clear(): void {
    CapabilityStore.cache.clear();
  }
}
