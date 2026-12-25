/**
 * 收藏写入服务。
 * 统一处理服务器收藏状态写入、重复请求防护与批量结果。
 */

import { CloudAccount } from '../model/Models';
import { AccountIdentity } from '../common/AccountIdentity';
import { CloudService } from './CloudService';
import { Strings } from '../common/Strings';

/** 批量收藏结果 */
export interface FavoriteBatchResult {
  done: number;
  failed: number;
  succeeded: string[];
}

/** 收藏状态服务 */
export class FavoriteService {
  private static pending: Set<string> = new Set();

  private static keyOf(account: CloudAccount, path: string): string {
    return `${AccountIdentity.accountId(account)}|${path}`;
  }

  /** 同一路径是否正在更新 */
  static isPending(account: CloudAccount, path: string): boolean {
    return FavoriteService.pending.has(FavoriteService.keyOf(account, path));
  }

  /** 设置单次收藏状态；失败抛错 */
  static async setFavorite(account: CloudAccount, path: string, next: boolean): Promise<void> {
    const key: string = FavoriteService.keyOf(account, path);
    if (FavoriteService.pending.has(key)) {
      throw new Error(Strings.text($r('app.string.error_favorite_busy').id));
    }
    FavoriteService.pending.add(key);
    try {
      await CloudService.setFavorite(account, path, next);
    } finally {
      FavoriteService.pending.delete(key);
    }
  }

  /** 批量设置收藏状态；逐项继续并返回成功/失败结果 */
  static async setFavorites(account: CloudAccount, paths: string[],
    next: boolean): Promise<FavoriteBatchResult> {
    const result: FavoriteBatchResult = { done: 0, failed: 0, succeeded: [] };
    for (let index = 0; index < paths.length; index++) {
      try {
        await FavoriteService.setFavorite(account, paths[index], next);
        result.done = result.done + 1;
        result.succeeded.push(paths[index]);
      } catch (error) {
        result.failed = result.failed + 1;
      }
    }
    return result;
  }
}
