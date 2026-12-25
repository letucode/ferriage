/**
 * 显示设置服务。
 * 管理屏幕常亮三态（关闭/常亮/充电时常亮），并监听充电状态变化。
 */

import { BusinessError, commonEventManager, batteryInfo } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PREFERENCES_STORE } from './AccountStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'NxtCloudDisplay';
const KEY_AWAKE_MODE: string = 'keep_screen_mode';
const KEY_LEGACY_AWAKE: string = 'keep_screen_on';

/** 屏幕常亮模式 */
export class AwakeMode {
  static readonly Off: string = 'off';
  static readonly On: string = 'on';
  static readonly Charging: string = 'charging';
}

/** 显示设置服务 */
export class DisplaySettingsService {
  private static subscriber: commonEventManager.CommonEventSubscriber | null = null;

  /** 读取常亮模式，并兼容旧布尔值 */
  static async loadMode(context: common.Context): Promise<string> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_AWAKE_MODE, '');
      if (typeof raw === 'string' && raw.length > 0) {
        return DisplaySettingsService.normalize(raw);
      }
      const legacy = await store.get(KEY_LEGACY_AWAKE, false);
      return typeof legacy === 'boolean' && legacy ? AwakeMode.On : AwakeMode.Off;
    } catch (error) {
      return AwakeMode.Off;
    }
  }

  /** 保存并立即应用常亮模式 */
  static async saveMode(context: common.Context, mode: string): Promise<void> {
    const normalized: string = DisplaySettingsService.normalize(mode);
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      await store.put(KEY_AWAKE_MODE, normalized);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save awake mode failed');
    }
    AppStorage.setOrCreate<string>('keepScreenMode', normalized);
    await DisplaySettingsService.applyMode(context, normalized);
  }

  /** 使用当前窗口应用常亮模式 */
  static async applyMode(context: common.Context, mode: string): Promise<void> {
    try {
      const mainWindow = await window.getLastWindow(context);
      await DisplaySettingsService.applyWithWindow(mainWindow, mode);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(DOMAIN, TAG, 'apply keep screen failed mode=%{public}s code=%{public}d', mode, err.code);
    }
  }

  /** 使用已持有的窗口应用常亮模式 */
  static async applyWithWindow(mainWindow: window.Window, mode: string): Promise<void> {
    try {
      await mainWindow.setWindowKeepScreenOn(DisplaySettingsService.resolve(mode));
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(DOMAIN, TAG, 'setWindowKeepScreenOn failed mode=%{public}s code=%{public}d', mode, err.code);
    }
  }

  /** 计算当前生效的常亮模式：预览覆盖层打开时强制常亮 */
  static effectiveMode(configuredMode: string): string {
    if (AppStorage.get<boolean>('previewOpen') === true) {
      return AwakeMode.On;
    }
    return configuredMode;
  }

  /** 监听充电状态变化，仅在“充电时常亮”模式下生效 */
  static async startWatcher(context: common.Context): Promise<void> {
    if (DisplaySettingsService.subscriber !== null) {
      return;
    }
    try {
      const subscriber = await commonEventManager.createSubscriber({
        events: [commonEventManager.Support.COMMON_EVENT_BATTERY_CHANGED]
      });
      DisplaySettingsService.subscriber = subscriber;
      commonEventManager.subscribe(subscriber,
        (error: BusinessError, data: commonEventManager.CommonEventData) => {
          if (error) {
            return;
          }
          const mode: string = AppStorage.get<string>('keepScreenMode') ?? AwakeMode.Off;
          if (mode === AwakeMode.Charging) {
            // 预览覆盖层打开时按 On 应用，避免拔插充电器覆盖预览的强制常亮
            DisplaySettingsService.applyMode(context, DisplaySettingsService.effectiveMode(mode));
          }
        });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'battery watcher unavailable');
    }
  }

  /** 停止监听 */
  static async stopWatcher(): Promise<void> {
    const subscriber = DisplaySettingsService.subscriber;
    DisplaySettingsService.subscriber = null;
    if (subscriber !== null) {
      try {
        commonEventManager.unsubscribe(subscriber);
      } catch (error) {
        // 忽略
      }
    }
  }

  /** 解析当前模式是否需要保持常亮 */
  private static resolve(mode: string): boolean {
    if (mode === AwakeMode.On) {
      return true;
    }
    if (mode === AwakeMode.Charging) {
      // 以“是否接入充电器”为准，并兜底覆盖充满态（FULL）与限充态
      return batteryInfo.pluggedType !== batteryInfo.BatteryPluggedType.NONE ||
        batteryInfo.chargingStatus === batteryInfo.BatteryChargeState.ENABLE ||
        batteryInfo.chargingStatus === batteryInfo.BatteryChargeState.FULL;
    }
    return false;
  }

  /** 规范化外部传入值 */
  private static normalize(mode: string): string {
    if (mode === AwakeMode.On || mode === AwakeMode.Charging) {
      return mode;
    }
    return AwakeMode.Off;
  }
}
