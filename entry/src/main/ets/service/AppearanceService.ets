/**
 * 外观模式服务。
 * 负责浅色/深色/跟随系统的持久化、ColorMode 应用与系统栏内容色适配。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PREFERENCES_STORE } from './AccountStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'NxtCloudTheme';
const KEY_APPEARANCE: string = 'appearance_mode';

/** 外观模式 */
export class AppearanceMode {
  static readonly Light: string = 'light';
  static readonly Dark: string = 'dark';
  static readonly System: string = 'system';
}

/** 外观服务 */
export class AppearanceService {
  /** 最近一次已应用的模式，避免重复 setColorMode */
  private static lastAppliedMode: string = '';
  /** 正在进行的“恢复已保存模式”流程，从读取偏好起即共享，避免并发竞态 */
  private static storedTask: Promise<void> | null = null;

  /** 读取外观模式，默认跟随系统 */
  static async load(context: common.Context): Promise<string> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_APPEARANCE, AppearanceMode.System);
      const value: string = typeof raw === 'string' ? raw : AppearanceMode.System;
      return AppearanceService.normalize(value);
    } catch (error) {
      return AppearanceMode.System;
    }
  }

  /** 保存并立即应用外观模式 */
  static async save(context: common.Context, mode: string): Promise<void> {
    const normalized: string = AppearanceService.normalize(mode);
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      await store.put(KEY_APPEARANCE, normalized);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save appearance failed');
    }
    await AppearanceService.apply(context, normalized);
  }

  /** 应用已保存的外观模式（幂等：并发调用共享同一次加载与应用） */
  static applyStored(context: common.Context): Promise<void> {
    const running: Promise<void> | null = AppearanceService.storedTask;
    if (running !== null) {
      return running;
    }
    const task: Promise<void> = AppearanceService.runApplyStored(context);
    AppearanceService.storedTask = task;
    return task;
  }

  /** 读取并应用已保存模式；结束后释放共享任务 */
  private static async runApplyStored(context: common.Context): Promise<void> {
    try {
      const mode: string = await AppearanceService.load(context);
      const current: string | undefined = AppStorage.get<string>('appearanceMode');
      if (mode === AppearanceService.lastAppliedMode && current === mode) {
        return;
      }
      await AppearanceService.apply(context, mode);
    } finally {
      AppearanceService.storedTask = null;
    }
  }

  /** 应用外观模式 */
  static async apply(context: common.Context, mode: string): Promise<void> {
    const normalized: string = AppearanceService.normalize(mode);
    // 先写入模式，确保 setColorMode 触发的配置回调读到新值而非旧模式
    AppStorage.setOrCreate<string>('appearanceMode', normalized);
    try {
      const appContext = context.getApplicationContext();
      if (normalized === AppearanceMode.Light) {
        appContext.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
      } else if (normalized === AppearanceMode.Dark) {
        appContext.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
      } else {
        appContext.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'setColorMode failed');
    }
    const dark: boolean = AppearanceService.isDark(normalized);
    AppStorage.setOrCreate<boolean>('isDarkMode', dark);
    AppearanceService.lastAppliedMode = normalized;
    await AppearanceService.applySystemBars(context, dark);
  }

  /** 恢复系统栏颜色（预览关闭后调用） */
  static async restoreSystemBars(context: common.Context): Promise<void> {
    const mode: string = AppStorage.get<string>('appearanceMode') ?? AppearanceMode.System;
    await AppearanceService.applySystemBars(context, AppearanceService.isDark(mode));
  }

  /** 系统深浅色变化时调用；仅在跟随系统时更新系统栏 */
  static async onSystemColorModeChanged(context: common.Context, systemDark: boolean): Promise<void> {
    const mode: string = AppStorage.get<string>('appearanceMode') ?? AppearanceMode.System;
    // 强制浅色/深色时配置回调反映的是应用模式，不能覆盖系统值，否则切回跟随系统会读错
    if (mode !== AppearanceMode.System) {
      return;
    }
    AppStorage.setOrCreate<boolean>('systemDarkMode', systemDark);
    AppStorage.setOrCreate<boolean>('isDarkMode', systemDark);
    await AppearanceService.applySystemBars(context, systemDark);
  }

  /** 前台恢复时按系统实际深浅色同步（仅跟随系统模式） */
  static async syncSystemMode(context: common.UIAbilityContext): Promise<void> {
    const mode: string | undefined = AppStorage.get<string>('appearanceMode');
    // 模式尚未写入时不要按 System 误设系统栏；非跟随系统同样跳过
    if (mode !== AppearanceMode.System) {
      return;
    }
    const cached: boolean = AppStorage.get<boolean>('systemDarkMode') === true;
    let systemDark: boolean = cached;
    try {
      systemDark = context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (error) {
      // 读取失败时沿用缓存值
    }
    const applied: boolean = AppStorage.get<boolean>('isDarkMode') === systemDark;
    if (systemDark === cached && applied) {
      return;
    }
    await AppearanceService.onSystemColorModeChanged(context, systemDark);
  }

  /** 当前是否深色 */
  static isDark(mode: string): boolean {
    if (mode === AppearanceMode.Dark) {
      return true;
    }
    if (mode === AppearanceMode.Light) {
      return false;
    }
    return AppStorage.get<boolean>('systemDarkMode') === true;
  }

  /** 设置透明系统栏并适配图标颜色 */
  private static async applySystemBars(context: common.Context, dark: boolean): Promise<void> {
    try {
      const mainWindow = await window.getLastWindow(context);
      const contentColor: string = dark ? '#FFFFFFFF' : '#FF000000';
      await mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: contentColor,
        navigationBarContentColor: contentColor
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'system bar unavailable');
    }
  }

  /** 规范化外部传入值 */
  private static normalize(mode: string): string {
    if (mode === AppearanceMode.Light || mode === AppearanceMode.Dark) {
      return mode;
    }
    return AppearanceMode.System;
  }
}
