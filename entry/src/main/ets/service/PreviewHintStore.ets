/** 预览界面一次性提示状态 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

const STORE_NAME: string = 'nextcloud_preview_hints';
const KEY_DOC_TOP: string = 'doc_top_hint_shown';
const KEY_FAVORITES_SCOPE: string = 'favorites_scope_hint_shown';

export class PreviewHintStore {
  /** 是否还需要展示文档顶部工具栏提示 */
  static async shouldShowDocTop(context: common.UIAbilityContext): Promise<boolean> {
    return PreviewHintStore.shouldShow(context, KEY_DOC_TOP);
  }

  /** 标记文档顶部工具栏提示已展示 */
  static async markDocTopShown(context: common.UIAbilityContext): Promise<void> {
    await PreviewHintStore.markShown(context, KEY_DOC_TOP);
  }

  /** 是否还需要展示收藏同文件夹滑动提示 */
  static async shouldShowFavoritesScope(context: common.UIAbilityContext): Promise<boolean> {
    return PreviewHintStore.shouldShow(context, KEY_FAVORITES_SCOPE);
  }

  /** 标记收藏同文件夹滑动提示已展示 */
  static async markFavoritesScopeShown(context: common.UIAbilityContext): Promise<void> {
    await PreviewHintStore.markShown(context, KEY_FAVORITES_SCOPE);
  }

  private static async shouldShow(context: common.UIAbilityContext, key: string): Promise<boolean> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(key, false);
      return raw !== true;
    } catch (error) {
      return false;
    }
  }

  private static async markShown(context: common.UIAbilityContext, key: string): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(key, true);
      await store.flush();
    } catch (error) {
      return;
    }
  }
}
