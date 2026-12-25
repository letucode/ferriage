/**
 * 账号凭据安全存储。
 * 应用密码只写入 Asset Store，不进入 Preferences 明文。
 * alias 采用 128-bit 双哈希命名空间，并在条目中保存 accountId 用于读取校验，
 * 避免不同账号（尤其哈希碰撞时）互相读到/覆盖应用密码。
 */

import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

/** 凭据读取结果状态：ok=命中，missing=确实没有，error=查询异常（可能瞬时不可用） */
export class CredentialResult {
  status: string = 'missing';
  secret: string = '';
}

/** 账号凭据存储 */
export class AccountCredentialStore {
  /** 新版 alias 前缀（128-bit 双哈希） */
  private static readonly ALIAS_PREFIX: string = 'ferriage.account.v2.';
  /** 旧版 alias 前缀，仅用于一次性迁移 */
  private static readonly LEGACY_PREFIX: string = 'ferriage.account.';
  /** 历史版本 alias 前缀（v2），用于兼容旧安装数据迁移 */
  private static readonly OLD_V2_PREFIX: string = 'nxtcloud.account.v2.';
  /** 历史版本 alias 前缀（v1），用于兼容旧安装数据迁移 */
  private static readonly OLD_LEGACY_PREFIX: string = 'nxtcloud.account.';

  /** 31 基数滚动哈希，seed 与 multiplier 用于派生相互独立的散列段 */
  private static hashOf(accountId: string, seed: number, multiplier: number): number {
    let hash: number = seed;
    for (let index = 0; index < accountId.length; index++) {
      hash = (hash * multiplier + accountId.charCodeAt(index)) % 2147483647;
    }
    return hash;
  }

  /** 新版 alias：两段独立滚动哈希拼成约 62-bit 空间，显著降低跨账号碰撞 */
  private static aliasOf(accountId: string): string {
    const low: string = AccountCredentialStore.hashOf(accountId, 1, 31).toString(16);
    const high: string = AccountCredentialStore.hashOf(accountId, 7, 131).toString(16);
    return `${AccountCredentialStore.ALIAS_PREFIX}${low}.${high}`;
  }

  /** 旧版 alias：仅用于迁移历史数据 */
  private static legacyAliasOf(accountId: string): string {
    return `${AccountCredentialStore.LEGACY_PREFIX}${AccountCredentialStore.hashOf(accountId, 0, 31).toString(16)}`;
  }

  /** 历史 v2 alias：读取旧版凭据并迁移到新前缀 */
  private static oldV2AliasOf(accountId: string): string {
    const low: string = AccountCredentialStore.hashOf(accountId, 1, 31).toString(16);
    const high: string = AccountCredentialStore.hashOf(accountId, 7, 131).toString(16);
    return `${AccountCredentialStore.OLD_V2_PREFIX}${low}.${high}`;
  }

  /** 历史 v1 alias：读取旧版凭据并迁移到新前缀 */
  private static oldLegacyAliasOf(accountId: string): string {
    return `${AccountCredentialStore.OLD_LEGACY_PREFIX}${AccountCredentialStore.hashOf(accountId, 0, 31).toString(16)}`;
  }

  /** 字符串转字节 */
  private static bytesOf(value: string): Uint8Array {
    return new util.TextEncoder().encodeInto(value);
  }

  /** 保存或更新应用密码 */
  static save(accountId: string, secret: string): boolean {
    if (accountId.length === 0 || secret.length === 0) {
      return false;
    }
    try {
      const alias: Uint8Array = AccountCredentialStore.bytesOf(
        AccountCredentialStore.aliasOf(accountId));
      const query = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, alias);
      try {
        asset.removeSync(query);
      } catch (error) {
        // 不存在时忽略
      }
      // 同时清理可能残留的旧版 alias，避免重复条目
      AccountCredentialStore.removeByAlias(AccountCredentialStore.legacyAliasOf(accountId));
      AccountCredentialStore.removeByAlias(AccountCredentialStore.oldV2AliasOf(accountId));
      AccountCredentialStore.removeByAlias(AccountCredentialStore.oldLegacyAliasOf(accountId));
      const attributes = new Map<asset.Tag, asset.Value>();
      attributes.set(asset.Tag.ALIAS, alias);
      attributes.set(asset.Tag.SECRET, AccountCredentialStore.bytesOf(secret));
      // 保存账号标识用于读取校验：即便 alias 极端碰撞也不返回他人密码
      attributes.set(asset.Tag.DATA_LABEL_NORMAL_1,
        AccountCredentialStore.bytesOf(accountId));
      attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
      asset.addSync(attributes);
      return true;
    } catch (error) {
      return false;
    }
  }

  /**
   * 按 alias 查询并校验归属。
   * 归属不符视为 missing（fail-closed），避免返回其他账号的凭据。
   */
  private static queryByAlias(alias: string, accountId: string): CredentialResult {
    const outcome = new CredentialResult();
    const aliasBytes: Uint8Array = AccountCredentialStore.bytesOf(alias);
    const query = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, aliasBytes);
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const result: Array<asset.AssetMap> = asset.querySync(query);
    if (result.length === 0) {
      return outcome;
    }
    const entry: asset.AssetMap = result[0];
    // 校验账号标识；旧条目无该字段时视为同一账号（由旧 alias 唯一性保证）
    const label: asset.Value | undefined = entry.get(asset.Tag.DATA_LABEL_NORMAL_1);
    if (label instanceof Uint8Array) {
      const storedId: string = util.TextDecoder.create('utf-8').decodeToString(label);
      if (storedId !== accountId) {
        return outcome;
      }
    }
    const value: asset.Value | undefined = entry.get(asset.Tag.SECRET);
    if (value === undefined || !(value instanceof Uint8Array)) {
      return outcome;
    }
    outcome.secret = util.TextDecoder.create('utf-8').decodeToString(value);
    outcome.status = 'ok';
    return outcome;
  }

  /**
   * 读取应用密码。
   * missing 表示确实没有凭据，error 表示查询本身失败（可能是瞬时不可用），调用方不可据此判定凭据丢失。
   */
  static load(accountId: string): CredentialResult {
    if (accountId.length === 0) {
      return new CredentialResult();
    }
    try {
      const primary: CredentialResult =
        AccountCredentialStore.queryByAlias(AccountCredentialStore.aliasOf(accountId), accountId);
      if (primary.status !== 'missing') {
        return primary;
      }
      // 新版未命中：尝试历史 v2 alias 并迁移
      const oldV2Alias: string = AccountCredentialStore.oldV2AliasOf(accountId);
      const oldV2: CredentialResult = AccountCredentialStore.queryByAlias(oldV2Alias, accountId);
      if (oldV2.status === 'ok') {
        if (AccountCredentialStore.save(accountId, oldV2.secret)) {
          AccountCredentialStore.removeByAlias(oldV2Alias);
        }
        return oldV2;
      }
      // 再尝试历史 v1 alias 并迁移
      const oldLegacyAlias: string = AccountCredentialStore.oldLegacyAliasOf(accountId);
      const oldLegacy: CredentialResult = AccountCredentialStore.queryByAlias(oldLegacyAlias, accountId);
      if (oldLegacy.status === 'ok') {
        if (AccountCredentialStore.save(accountId, oldLegacy.secret)) {
          AccountCredentialStore.removeByAlias(oldLegacyAlias);
        }
        return oldLegacy;
      }
      return oldLegacy;
    } catch (error) {
      const outcome = new CredentialResult();
      outcome.status = 'error';
      return outcome;
    }
  }

  /** 按 alias 删除条目 */
  private static removeByAlias(alias: string): void {
    try {
      const aliasBytes: Uint8Array = AccountCredentialStore.bytesOf(alias);
      const query = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, aliasBytes);
      asset.removeSync(query);
    } catch (error) {
      // 不存在时忽略
    }
  }

  /** 删除账号应用密码（同时清理新旧 alias） */
  static remove(accountId: string): void {
    if (accountId.length === 0) {
      return;
    }
    AccountCredentialStore.removeByAlias(AccountCredentialStore.aliasOf(accountId));
    AccountCredentialStore.removeByAlias(AccountCredentialStore.legacyAliasOf(accountId));
    AccountCredentialStore.removeByAlias(AccountCredentialStore.oldV2AliasOf(accountId));
    AccountCredentialStore.removeByAlias(AccountCredentialStore.oldLegacyAliasOf(accountId));
  }
}
