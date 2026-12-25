/**
 * 所属用户筛选规则。
 * all：不限制；mine：仅当前账号；user：仅所选用户。
 */

import { CloudAccount } from '../model/Models';

/** 统一所有者匹配 */
export class OwnerFilter {
  /** 当前账号用户 ID：userId 优先，回退登录名 */
  static userId(account: CloudAccount): string {
    return account.userId.trim().length > 0 ? account.userId : account.loginName;
  }

  /** 当前账号显示名：displayName 优先，回退登录名 */
  static userName(account: CloudAccount): string {
    return account.displayName.trim().length > 0 ? account.displayName : account.loginName;
  }

  /** 条目是否命中所属用户筛选 */
  static matches(account: CloudAccount, ownerId: string, ownerName: string,
    mode: string, ids: string[], names: string[]): boolean {
    return OwnerFilter.matchesRaw(OwnerFilter.userId(account), OwnerFilter.userName(account),
      ownerId, ownerName, mode, ids, names);
  }

  /** 直接按当前用户 ID/显示名匹配（供纯数据模型使用） */
  static matchesRaw(currentUserId: string, currentUserName: string,
    ownerId: string, ownerName: string, mode: string, ids: string[], names: string[]): boolean {
    if (mode === 'mine') {
      if (ownerId.length > 0 && ownerId === currentUserId) {
        return true;
      }
      return ownerName.length > 0 && ownerName === currentUserName;
    }
    if (mode === 'user') {
      if (ids.length === 0) {
        return true;
      }
      for (let index = 0; index < ids.length; index++) {
        if (ownerId.length > 0 && ownerId === ids[index]) {
          return true;
        }
      }
      // 部分服务器/条目缺失 owner-id，仍需按显示名匹配
      for (let index = 0; index < names.length; index++) {
        if (ownerName.length > 0 && ownerName === names[index]) {
          return true;
        }
      }
      return false;
    }
    return true;
  }
}
