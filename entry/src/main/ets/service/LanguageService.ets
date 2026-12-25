/**
 * 应用语言服务。
 * 负责语言偏好持久化、立即切换（ApplicationContext.setLanguage）与冷启动偏好设置。
 */

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { i18n } from '@kit.LocalizationKit';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PREFERENCES_STORE } from './AccountStore';
import { Strings } from '../common/Strings';
import { BackupLabelStore } from './BackupLabelStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'NxtCloudLanguage';
const KEY_LANGUAGE: string = 'app_language';

/** 语言值 */
export class AppLanguage {
  /** 跟随系统 */
  static readonly FollowSystem: string = 'default';
  /** 简体中文 */
  static readonly Chinese: string = 'zh-Hans';
  /** English */
  static readonly English: string = 'en-US';
}

/** 语言服务 */
export class LanguageService {
  private static lastApplied: string = '';
  private static localeSubscriber: commonEventManager.CommonEventSubscriber | null = null;

  /** 规范化外部传入值 */
  static normalize(tag: string): string {
    if (tag === AppLanguage.Chinese || tag === AppLanguage.English) {
      return tag;
    }
    return AppLanguage.FollowSystem;
  }

  /** 读取语言偏好，默认跟随系统 */
  static async load(context: common.Context): Promise<string> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_LANGUAGE, AppLanguage.FollowSystem);
      const value: string = typeof raw === 'string' ? raw : AppLanguage.FollowSystem;
      return LanguageService.normalize(value);
    } catch (error) {
      return AppLanguage.FollowSystem;
    }
  }

  /** 冷启动：写入系统级应用语言偏好（下次启动由资源框架直接加载） */
  static async prepareColdStart(context: common.Context): Promise<void> {
    const tag: string = await LanguageService.load(context);
    AppStorage.setOrCreate<string>('appLanguage', tag);
    LanguageService.applyPreferred(tag);
  }

  /** 保存偏好并立即应用 */
  static async save(context: common.Context, tag: string): Promise<void> {
    const normalized: string = LanguageService.normalize(tag);
    // 先落盘：setLanguage 可能触发 Ability 重建，重建时会读取该偏好
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      await store.put(KEY_LANGUAGE, normalized);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save language failed');
    }
    LanguageService.applyPreferred(normalized);
    LanguageService.applyNow(context, normalized);
  }

  /** 立即切换当前界面语言；须在页面加载完成后调用 */
  static applyNow(context: common.Context, tag: string): void {
    const normalized: string = LanguageService.normalize(tag);
    const resolved: string = normalized === AppLanguage.FollowSystem
      ? LanguageService.systemLanguage()
      : normalized;
    AppStorage.setOrCreate<string>('appLanguage', normalized);
    if (resolved !== LanguageService.lastApplied) {
      LanguageService.lastApplied = resolved;
      try {
        context.getApplicationContext().setLanguage(resolved);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'setLanguage failed');
      }
    }
    // 无论有效语言是否变化都刷新资源管理器并递增版本，避免偏好切换后界面停留在旧语言
    Strings.initFromContext(context);
    LanguageService.bumpRevision();
  }

  /** 系统语言变化时由 Ability 配置回调调用 */
  static onSystemLanguageChanged(context: common.Context, language: string): void {
    // 以当前系统实际语言为准应用，兼容不同的语言标签格式
    LanguageService.applySystemLanguage(context);
  }

  /** 开始监听系统语言变更；跟随系统时实时应用新语言 */
  static async startSystemLanguageWatcher(context: common.Context): Promise<void> {
    if (LanguageService.localeSubscriber !== null) {
      return;
    }
    try {
      const subscriber: commonEventManager.CommonEventSubscriber =
        await commonEventManager.createSubscriber({
          events: [commonEventManager.Support.COMMON_EVENT_LOCALE_CHANGED]
        });
      LanguageService.localeSubscriber = subscriber;
      commonEventManager.subscribe(subscriber,
        (error: BusinessError, data: commonEventManager.CommonEventData): void => {
          if (error) {
            return;
          }
          // 延迟到系统语言切换完成后再应用，避免读取到旧语言
          setTimeout((): void => {
            LanguageService.applySystemLanguage(context);
          }, 0);
        });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'locale watcher unavailable');
    }
  }

  /** 停止监听系统语言变更 */
  static async stopSystemLanguageWatcher(): Promise<void> {
    const subscriber: commonEventManager.CommonEventSubscriber | null =
      LanguageService.localeSubscriber;
    LanguageService.localeSubscriber = null;
    if (subscriber !== null) {
      try {
        commonEventManager.unsubscribe(subscriber);
      } catch (error) {
        // 忽略
      }
    }
  }

  /** 跟随系统时，把当前系统语言应用到运行中的界面 */
  private static applySystemLanguage(context: common.Context): void {
    const preference: string = AppStorage.get<string>('appLanguage') ?? AppLanguage.FollowSystem;
    if (preference !== AppLanguage.FollowSystem) {
      return;
    }
    const resolved: string = LanguageService.systemLanguage();
    if (resolved.length === 0 || resolved === LanguageService.lastApplied) {
      return;
    }
    LanguageService.lastApplied = resolved;
    try {
      context.getApplicationContext().setLanguage(resolved);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'apply system language failed');
    }
    Strings.initFromContext(context);
    LanguageService.bumpRevision();
  }

  /** 当前偏好对应的显示资源 */
  static labelResId(tag: string): number {
    const normalized: string = LanguageService.normalize(tag);
    if (normalized === AppLanguage.Chinese) {
      return $r('app.string.language_chinese').id;
    }
    if (normalized === AppLanguage.English) {
      return $r('app.string.language_english').id;
    }
    return $r('app.string.common_follow_system').id;
  }

  /** 递增语言版本，触发页面重新读取资源 */
  static bumpRevision(): void {
    const current: number = AppStorage.get<number>('languageRevision') ?? 0;
    AppStorage.setOrCreate<number>('languageRevision', current + 1);
    BackupLabelStore.refreshAll();
  }

  /** 系统语言（用于跟随系统） */
  private static systemLanguage(): string {
    try {
      const language: string = i18n.System.getSystemLanguage();
      return language.length > 0 ? language : 'en';
    } catch (error) {
      return 'en';
    }
  }

  /** 写入系统级应用语言偏好（冷启动生效） */
  private static applyPreferred(tag: string): void {
    try {
      i18n.System.setAppPreferredLanguage(
        tag === AppLanguage.FollowSystem ? 'default' : tag);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'setAppPreferredLanguage failed');
    }
  }
}
