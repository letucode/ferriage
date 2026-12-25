/**
 * 账号健康检查：检测凭据失效并标记需要重新登录。
 */

import { common } from '@kit.AbilityKit';
import { CloudAccount } from '../model/Models';
import { AccountStore } from './AccountStore';
import { CloudService } from './CloudService';
import { ErrorMapper } from '../common/ErrorMapper';

/** 账号健康检查 */
export class AccountHealthService {
  /** 是否为认证失效错误 */
  static isAuthError(error: Object): boolean {
    return ErrorMapper.isUnauthorized(error);
  }

  /** 页面请求失败时上报：仅认证失效才标记 */
  static report(context: common.Context, account: CloudAccount, error: Object): void {
    if (account.needsReauth || !AccountHealthService.isAuthError(error)) {
      return;
    }
    AccountStore.markNeedsReauth(context, account).catch((): void => {});
  }

  /** 主动检查账号；认证失效时标记，恢复后清除标记 */
  static async check(context: common.Context, account: CloudAccount): Promise<boolean> {
    if (!account.loggedIn || account.appPassword.length === 0) {
      return false;
    }
    try {
      const info = await CloudService.loadUser(account);
      if (info !== null && account.needsReauth) {
        await AccountStore.clearNeedsReauth(context, account);
        return true;
      }
    } catch (error) {
      if (AccountHealthService.isAuthError(error) && !account.needsReauth) {
        await AccountStore.markNeedsReauth(context, account);
        return true;
      }
    }
    return false;
  }
}
