import { bundleManager } from '@kit.AbilityKit';
import { i18n } from '@kit.LocalizationKit';

/** 读取当前 HAP 的 versionName；失败时返回空字符串。 */
export function appVersionName(): string {
  try {
    const info = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    return info.versionName;
  } catch (error) {
    return '';
  }
}

/** 把应用语言标签归一化为服务器可识别的形式（Nextcloud 使用 zh_CN/zh_TW） */
function normalizeServerLanguage(tag: string): string {
  if (tag.startsWith('zh-Hans')) {
    return 'zh-CN';
  }
  if (tag.startsWith('zh-Hant')) {
    return 'zh-TW';
  }
  return tag;
}

/** 当前应用语言标签（用于 HTTP Accept-Language）；显式偏好优先，否则系统语言，最终回退 en */
export function appLanguageTag(): string {
  try {
    const preferred: string = i18n.System.getAppPreferredLanguage();
    if (preferred.length > 0 && preferred !== 'default') {
      return normalizeServerLanguage(preferred);
    }
  } catch (error) {
    // 忽略，继续使用系统语言
  }
  try {
    const system: string = i18n.System.getSystemLanguage();
    if (system.length > 0) {
      return normalizeServerLanguage(system);
    }
  } catch (error) {
    // 忽略，使用英文兜底
  }
  return 'en';
}

let cachedUserAgent: string = '';

/** 动态生成 HTTP User-Agent：Ferriage/<versionName> (HarmonyOS) */
export function appUserAgent(): string {
  if (cachedUserAgent.length > 0) {
    return cachedUserAgent;
  }
  const version: string = appVersionName();
  cachedUserAgent = version.length > 0
    ? `Ferriage/${version} (HarmonyOS)`
    : 'Ferriage (HarmonyOS)';
  return cachedUserAgent;
}
