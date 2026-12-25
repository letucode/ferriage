/**
 * 账号标识工具：统一账号 ID 与缓存哈希。
 */

import { CloudAccount } from '../model/Models';

/** 账号标识 */
export class AccountIdentity {
  /** 用户 ID：userId 优先，回退登录名 */
  static userId(account: CloudAccount): string {
    return account.userId.length > 0 ? account.userId : account.loginName;
  }

  /** 账号唯一 ID：服务器 + 用户 */
  static accountId(account: CloudAccount): string {
    return `${account.serverUrl}|${AccountIdentity.userId(account)}`;
  }

  /** 31 基数滚动哈希，seed 与 multiplier 用于派生相互独立的散列段 */
  private static hashOf(source: string, seed: number, multiplier: number): number {
    let hash: number = seed;
    for (let index = 0; index < source.length; index++) {
      hash = (hash * multiplier + source.charCodeAt(index)) % 2147483647;
    }
    return hash;
  }

  /**
   * 稳定哈希，用于缓存目录/文件名。
   * 采用两段约 62-bit 拼接，降低不同账号碰撞导致缓存命名空间串用的概率。
   */
  static accountHash(account: CloudAccount): string {
    const source: string = AccountIdentity.accountId(account);
    const low: string = AccountIdentity.hashOf(source, 1, 31).toString(16);
    const high: string = AccountIdentity.hashOf(source, 7, 131).toString(16);
    return `${low}-${high}`;
  }
}
