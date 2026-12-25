/**
 * 应用锁服务。
 * 负责 PIN 配置、PIN 哈希校验、Asset Store 安全存储、生物识别与隐私遮罩。
 * 不依赖任何 UI 组件，供 Index / LockScreen / 设置页共同使用。
 */

import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { BusinessError, systemDateTime } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { asset } from '@kit.AssetStoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { userAuth } from '@kit.UserAuthenticationKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PREFERENCES_STORE } from './AccountStore';
import { Strings } from '../common/Strings';

const DOMAIN: number = 0x0000;
const TAG: string = 'NxtCloudLock';

/** 应用锁配置 */
export class AppLockSettings {
  enabled: boolean = false;
  fingerprintEnabled: boolean = false;
  faceEnabled: boolean = false;
  requireOnStart: boolean = true;
  privacyScreen: boolean = false;
}

/** 生物识别验证结果 */
export class BiometricAuthResult {
  ok: boolean = false;
  code: number = 0;
  cancelled: boolean = false;
  message: string = '';
}

/** 偏好键 */
const KEY_ENABLED: string = 'lock_enabled';
const KEY_BIOMETRIC: string = 'lock_biometric';
const KEY_FINGERPRINT: string = 'lock_fingerprint';
const KEY_FACE: string = 'lock_face';
const KEY_REQUIRE_START: string = 'lock_require_start';
const KEY_PRIVACY: string = 'lock_privacy_screen';
const KEY_FAIL_COUNT: string = 'lock_fail_count';
const KEY_SALT: string = 'lock_pin_salt';

/** Asset 别名 */
const PIN_ALIAS: string = 'nextcloud_app_lock_pin';
/** 生物识别权限 */
const BIOMETRIC_PERMISSION: Permissions = 'ohos.permission.ACCESS_BIOMETRIC';

/** 应用锁服务 */
export class AppLockService {
  /** PBKDF2 迭代次数（OWASP 推荐下限） */
  private static readonly PIN_ITERATIONS: number = 100000;
  /** PBKDF2 派生密钥字节数 */
  private static readonly PIN_KEY_BYTES: number = 32;
  /** 免锁定失败次数 */
  private static readonly FREE_FAILURES: number = 5;
  /** 首次锁定等待（毫秒），之后按次数指数退避 */
  private static readonly BASE_LOCK_MS: number = 30 * 1000;
  /** 最大锁定等待（毫秒） */
  private static readonly MAX_LOCK_MS: number = 30 * 60 * 1000;
  /** 后台宽限期（毫秒）：短暂切后台返回时不上锁，避免系统弹窗/选择器打扰 */
  static readonly BACKGROUND_GRACE_MS: number = 5 * 1000;
  /** 锁定截止时间偏好键（旧版墙钟，仅作兼容回退） */
  private static readonly KEY_LOCK_UNTIL: string = 'lock_until';
  /** 本次锁定开始时的墙钟时间（重启后回退用） */
  private static readonly KEY_LOCK_START_WALL: string = 'lock_start_wall';
  /** 本次锁定开始时的开机单调时间（毫秒，免疫改时钟） */
  private static readonly KEY_LOCK_START_UP: string = 'lock_start_up';
  /** 本次锁定时长（毫秒） */
  private static readonly KEY_LOCK_DURATION: string = 'lock_duration';
  /** 后台加锁意图标记；进程被回收后用于判定冷启动仍需要解锁 */
  private static readonly KEY_PENDING_LOCK: string = 'lock_pending';
  /** 最近一次成功读取的配置，用于读取失败时回退，避免瞬时异常静默关闭应用锁 */
  private static cachedSettings: AppLockSettings | null = null;
  /** 读取锁配置；配置损坏或 PIN 丢失时自动回落为关闭，避免把用户锁在门外 */
  static async loadSettings(context: common.Context): Promise<AppLockSettings> {
    const settings: AppLockSettings = new AppLockSettings();
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const enabledRaw = await store.get(KEY_ENABLED, false);
      const biometricRaw = await store.get(KEY_BIOMETRIC, false);
      const fingerprintRaw = await store.get(KEY_FINGERPRINT, '');
      const faceRaw = await store.get(KEY_FACE, '');
      const startRaw = await store.get(KEY_REQUIRE_START, true);
      settings.enabled = typeof enabledRaw === 'boolean' ? enabledRaw : false;
      const privacyRaw = await store.get(KEY_PRIVACY, settings.enabled);
      const legacyBiometric: boolean =
        typeof biometricRaw === 'boolean' ? biometricRaw : false;
      const hasSplitKeys: boolean =
        typeof fingerprintRaw === 'boolean' || typeof faceRaw === 'boolean';
      settings.fingerprintEnabled = typeof fingerprintRaw === 'boolean'
        ? fingerprintRaw : (hasSplitKeys ? false : legacyBiometric);
      settings.faceEnabled = typeof faceRaw === 'boolean'
        ? faceRaw : (hasSplitKeys ? false : legacyBiometric);
      settings.requireOnStart = typeof startRaw === 'boolean' ? startRaw : true;
      settings.privacyScreen = typeof privacyRaw === 'boolean' ? privacyRaw : settings.enabled;
      // 用已打开的异步 store 判定盐，避免同步读取单点失败导致静默关闭应用锁
      const saltRaw = await store.get(KEY_SALT, '');
      const saltHex: string = typeof saltRaw === 'string' ? saltRaw : '';
      if (settings.enabled &&
        (AppLockService.readSecret() === null || !AppLockService.isValidSalt(saltHex))) {
        settings.enabled = false;
        settings.fingerprintEnabled = false;
        settings.faceEnabled = false;
      }
      if (!hasSplitKeys) {
        await store.put(KEY_FINGERPRINT, settings.fingerprintEnabled);
        await store.put(KEY_FACE, settings.faceEnabled);
        await store.flush();
      }
      AppLockService.cachedSettings = AppLockService.cloneSettings(settings);
      return settings;
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'unknown';
      hilog.error(DOMAIN, TAG, 'loadSettings failed: %{public}s', message);
      if (AppLockService.cachedSettings !== null) {
        return AppLockService.cloneSettings(AppLockService.cachedSettings);
      }
      return new AppLockSettings();
    }
  }

  /** 复制配置，避免缓存对象被调用方原地修改 */
  private static cloneSettings(source: AppLockSettings): AppLockSettings {
    const copy: AppLockSettings = new AppLockSettings();
    copy.enabled = source.enabled;
    copy.fingerprintEnabled = source.fingerprintEnabled;
    copy.faceEnabled = source.faceEnabled;
    copy.requireOnStart = source.requireOnStart;
    copy.privacyScreen = source.privacyScreen;
    return copy;
  }

  /** 写操作后同步内存缓存，避免读失败时回退到过期配置 */
  private static updateCached(mutate: (target: AppLockSettings) => void): void {
    const base: AppLockSettings = AppLockService.cachedSettings !== null
      ? AppLockService.cloneSettings(AppLockService.cachedSettings)
      : new AppLockSettings();
    mutate(base);
    AppLockService.cachedSettings = base;
  }

  /** 保存布尔配置；返回是否成功落盘，供调用方在失败时回退 UI */
  static async saveFlag(context: common.Context, key: string, value: boolean): Promise<boolean> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      await store.put(key, value);
      await store.flush();
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'saveFlag failed');
      return false;
    }
  }

  /** 读取一次性布尔配置 */
  static async loadFlag(context: common.Context, key: string, fallback: boolean): Promise<boolean> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(key, fallback);
      return typeof raw === 'boolean' ? raw : fallback;
    } catch (error) {
      return fallback;
    }
  }

  /** 设置 PIN：生成随机盐并写入 Asset Store；失败时恢复旧盐与旧密钥，避免作废已有 PIN */
  static async setPin(context: common.Context, pin: string): Promise<void> {
    const salt: Uint8Array = AppLockService.randomBytes(16);
    const hash: Uint8Array = await AppLockService.hashPin(pin, salt);
    const store = await preferences.getPreferences(context, PREFERENCES_STORE);
    // 备份旧密钥与旧盐，供写入失败时恢复
    const previousSecret: Uint8Array | null = AppLockService.readSecret();
    let previousSaltHex: string = '';
    try {
      const raw = await store.get(KEY_SALT, '');
      previousSaltHex = typeof raw === 'string' ? raw : '';
    } catch (readError) {
      previousSaltHex = '';
    }
    await store.put(KEY_SALT, AppLockService.toHex(salt));
    await store.flush();
    try {
      AppLockService.writeSecret(hash);
    } catch (secretError) {
      try {
        if (previousSecret !== null) {
          AppLockService.writeSecret(previousSecret);
        } else {
          AppLockService.removeSecret();
        }
        if (previousSaltHex.length > 0) {
          await store.put(KEY_SALT, previousSaltHex);
        } else {
          await store.delete(KEY_SALT);
        }
        await store.flush();
      } catch (restoreError) {
        // 恢复也失败时保持现状；后续 hasPin 会判定无效并回退关闭应用锁，避免永久锁死
      }
      const message: string = secretError instanceof Error ? secretError.message : 'secret write failed';
      throw new Error(message);
    }
    await AppLockService.clearFailures(context);
  }

  /** 校验 PIN；兼容旧版单次 SHA-256 哈希并自动迁移到 PBKDF2 */
  static async verifyPin(context: common.Context, pin: string): Promise<boolean> {
    try {
      if (await AppLockService.lockRemainingMs(context) > 0) {
        return false;
      }
      const saltHex: string = await AppLockService.loadSalt(context);
      if (saltHex.length === 0) {
        return false;
      }
      const expected: Uint8Array | null = AppLockService.readSecret();
      if (expected === null) {
        return false;
      }
      const salt: Uint8Array = AppLockService.fromHex(saltHex);
      let actual: Uint8Array | null = null;
      try {
        actual = await AppLockService.hashPin(pin, salt);
      } catch (kdfError) {
        // 低版本设备不支持 PBKDF2 时回退旧哈希校验，避免用户被锁在应用外
        actual = null;
      }
      if (actual !== null && AppLockService.constantTimeEqual(actual, expected)) {
        return true;
      }
      const legacy: Uint8Array = await AppLockService.hashPinLegacy(pin, salt);
      if (!AppLockService.constantTimeEqual(legacy, expected)) {
        return false;
      }
      try {
        await AppLockService.setPin(context, pin);
      } catch (migrateError) {
        // 迁移失败不影响本次校验，下次启动继续使用旧哈希
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  /** 修改 PIN（需验证旧 PIN） */
  static async changePin(context: common.Context, oldPin: string, newPin: string): Promise<boolean> {
    const ok: boolean = await AppLockService.verifyPin(context, oldPin);
    if (!ok) {
      return false;
    }
    await AppLockService.setPin(context, newPin);
    return true;
  }

  /** 清空 PIN 与盐 */
  static async clearPin(context: common.Context): Promise<void> {
    AppLockService.removeSecret();
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      await store.delete(KEY_SALT);
      await store.flush();
    } catch (error) {
      // 忽略
    }
  }

  /** 开启/关闭应用锁；开启前必须已经设置 PIN，未设置时返回 false */
  static async setEnabled(context: common.Context, enabled: boolean): Promise<boolean> {
    if (enabled) {
      if (!(await AppLockService.hasPinAsync(context))) {
        return false;
      }
      const enabledSaved: boolean = await AppLockService.saveFlag(context, KEY_ENABLED, true);
      if (!enabledSaved) {
        // 核心开关写入失败：回滚，避免 UI 显示已开启但实际未落盘
        await AppLockService.saveFlag(context, KEY_ENABLED, false);
        return false;
      }
      await AppLockService.saveFlag(context, KEY_PRIVACY, true);
      await AppLockService.setPendingLock(context, false);
      AppLockService.updateCached((target: AppLockSettings): void => {
        target.enabled = true;
        target.privacyScreen = true;
      });
      return true;
    }
    await AppLockService.clearPin(context);
    const disabledSaved: boolean = await AppLockService.saveFlag(context, KEY_ENABLED, false);
    await AppLockService.saveFlag(context, KEY_BIOMETRIC, false);
    await AppLockService.saveFlag(context, KEY_FINGERPRINT, false);
    await AppLockService.saveFlag(context, KEY_FACE, false);
    await AppLockService.saveFlag(context, KEY_PRIVACY, false);
    await AppLockService.clearFailures(context);
    await AppLockService.setPendingLock(context, false);
    AppLockService.updateCached((target: AppLockSettings): void => {
      target.enabled = false;
      target.fingerprintEnabled = false;
      target.faceEnabled = false;
      target.privacyScreen = false;
    });
    return disabledSaved;
  }

  /** 记录/清除“后台曾触发锁定”的意图；同步写入，保证与 onBackground 的置位按调用顺序生效 */
  static async setPendingLock(context: common.Context, value: boolean): Promise<void> {
    // 若先 await 再写，解锁清除的晚写可能覆盖随后后台置位，导致冷启动漏锁
    AppLockService.setPendingLockSync(context, value);
  }

  /** 同步写入后台加锁意图；用于 onBackground，确保进程被回收前已落盘 */
  static setPendingLockSync(context: common.Context, value: boolean): void {
    try {
      const store = preferences.getPreferencesSync(context, { name: PREFERENCES_STORE });
      store.putSync(AppLockService.KEY_PENDING_LOCK, value);
      store.flushSync();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'setPendingLockSync failed');
    }
  }

  /** 是否存在尚未消费的后台加锁意图 */
  static async isPendingLock(context: common.Context): Promise<boolean> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(AppLockService.KEY_PENDING_LOCK, false);
      return typeof raw === 'boolean' ? raw : false;
    } catch (error) {
      return false;
    }
  }

  /** 设备当前可用且已录入的生物识别类型 */
  static availableBiometricTypes(): userAuth.UserAuthType[] {
    const types: userAuth.UserAuthType[] = [];
    try {
      userAuth.getAvailableStatus(userAuth.UserAuthType.FACE, userAuth.AuthTrustLevel.ATL2);
      types.push(userAuth.UserAuthType.FACE);
    } catch (faceError) {
      // 人脸不可用
    }
    try {
      userAuth.getAvailableStatus(userAuth.UserAuthType.FINGERPRINT,
        userAuth.AuthTrustLevel.ATL2);
      types.push(userAuth.UserAuthType.FINGERPRINT);
    } catch (fingerError) {
      // 指纹不可用
    }
    return types;
  }

  /** 设备是否具备可用的生物识别能力（已授权且已录入） */
  static biometricAvailable(): boolean {
    return AppLockService.availableBiometricTypes().length > 0;
  }

  /** 是否已授予生物识别权限 */
  static hasBiometricPermission(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const status = abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        info.appInfo.accessTokenId, BIOMETRIC_PERMISSION);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  /** 请求生物识别权限 */
  static async requestBiometricPermission(context: common.Context): Promise<boolean> {
    if (AppLockService.hasBiometricPermission()) {
      return true;
    }
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context, [BIOMETRIC_PERMISSION]);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (error) {
      return false;
    }
  }

  /** 拉起系统生物识别，供锁屏使用；title 为调用方已本地化的弹窗标题 */
  static async authenticateBiometric(title: string): Promise<BiometricAuthResult> {
    if (!AppLockService.hasBiometricPermission()) {
      return AppLockService.simpleResult(201,
        Strings.text($r('app.string.perm_biometric_denied').id));
    }
    const available: userAuth.UserAuthType[] = AppLockService.availableBiometricTypes();
    if (available.length === 0) {
      return AppLockService.simpleResult(userAuth.UserAuthResultCode.NOT_ENROLLED,
        Strings.text($r('app.string.perm_biometric_unavailable').id));
    }
    if (available.length === 1) {
      return await AppLockService.attemptBiometric(available, title);
    }

    const combined: BiometricAuthResult =
      await AppLockService.attemptBiometric(available, title);
    if (combined.ok || !AppLockService.shouldFallback(combined.code)) {
      return combined;
    }

    let last: BiometricAuthResult = combined;
    const preferred: userAuth.UserAuthType[] = [
      userAuth.UserAuthType.FINGERPRINT,
      userAuth.UserAuthType.FACE
    ];
    for (let index = 0; index < preferred.length; index++) {
      const authType: userAuth.UserAuthType = preferred[index];
      if (available.indexOf(authType) < 0) {
        continue;
      }
      const single: BiometricAuthResult =
        await AppLockService.attemptBiometric([authType], title);
      if (single.ok) {
        return single;
      }
      last = single;
      if (!AppLockService.shouldFallback(single.code)) {
        return single;
      }
    }
    return last;
  }

  /** 使用指定类型拉起系统验证；title 为调用方已本地化的弹窗标题 */
  static async authenticateBiometricType(title: string,
    authType: userAuth.UserAuthType): Promise<BiometricAuthResult> {
    if (!AppLockService.hasBiometricPermission()) {
      return AppLockService.simpleResult(201,
        Strings.text($r('app.string.perm_biometric_denied').id));
    }
    const available: userAuth.UserAuthType[] = AppLockService.availableBiometricTypes();
    if (available.indexOf(authType) < 0) {
      return AppLockService.simpleResult(userAuth.UserAuthResultCode.TYPE_NOT_SUPPORT,
        Strings.text($r('app.string.perm_biometric_unavailable').id));
    }
    return await AppLockService.attemptBiometric([authType], title);
  }

  /** 使用指定类型拉起一次系统验证 */
  private static attemptBiometric(authTypes: userAuth.UserAuthType[],
    title: string): Promise<BiometricAuthResult> {
    return new Promise<BiometricAuthResult>(
      (resolve: (value: BiometricAuthResult) => void): void => {
        let settled: boolean = false;
        let instance: userAuth.UserAuthInstance | null = null;
        const cleanup = (): void => {
          if (instance === null) {
            return;
          }
          try {
            instance.off('result');
          } catch (offError) {
            // 实例已释放时忽略
          }
        };
        const settle = (value: BiometricAuthResult): void => {
          if (settled) {
            return;
          }
          settled = true;
          cleanup();
          resolve(value);
        };
        const resultCallback: userAuth.IAuthCallback = {
          onResult: (result: userAuth.UserAuthResult): void => {
            settle(AppLockService.resultOfCode(result.result));
          }
        };
        try {
          hilog.info(DOMAIN, TAG, 'biometric attempt types=%{public}d', authTypes.length);
          const challenge: Uint8Array = AppLockService.randomBytes(16);
          const authParam: userAuth.AuthParam = {
            challenge: challenge,
            authType: authTypes,
            authTrustLevel: userAuth.AuthTrustLevel.ATL2
          };
          const widgetParam: userAuth.WidgetParam = {
            title: title.length > 0 ? title : Strings.text($r('app.string.app_lock_title').id)
          };
          const authInstance: userAuth.UserAuthInstance =
            userAuth.getUserAuthInstance(authParam, widgetParam);
          instance = authInstance;
          authInstance.on('result', resultCallback);
          try {
            authInstance.start();
          } catch (startError) {
            settle(AppLockService.resultOfError(startError instanceof Error
              ? startError : new Error('Failed to start system biometrics')));
          }
        } catch (error) {
          settle(AppLockService.resultOfError(error instanceof Error
            ? error : new Error('System biometrics unavailable')));
        }
      });
  }

  /** 验证结果码转文案 */
  private static resultOfCode(code: number): BiometricAuthResult {
    const result: BiometricAuthResult = new BiometricAuthResult();
    result.code = code;
    result.ok = code === userAuth.UserAuthResultCode.SUCCESS;
    result.cancelled = code === userAuth.UserAuthResultCode.CANCELED;
    result.message = AppLockService.messageOfCode(code);
    if (!result.ok) {
      hilog.warn(DOMAIN, TAG, 'biometric result %{public}d: %{public}s',
        code, result.message);
    }
    return result;
  }

  /** 启动异常转结果 */
  private static resultOfError(error: Error): BiometricAuthResult {
    const business: BusinessError = error as BusinessError;
    const code: number = typeof business.code === 'number' ? business.code : 0;
    let message: string = AppLockService.messageOfCode(code);
    if (message.length === 0) {
      message = Strings.text($r('app.string.perm_biometric_unavailable').id);
    }
    hilog.warn(DOMAIN, TAG, 'biometric error %{public}d: %{public}s %{public}s',
      code, message, error.message);
    return AppLockService.simpleResult(code, message);
  }

  /** 通用结果构造 */
  private static simpleResult(code: number, message: string): BiometricAuthResult {
    const result: BiometricAuthResult = new BiometricAuthResult();
    result.code = code;
    result.message = message;
    return result;
  }

  /** 错误码文案 */
  private static messageOfCode(code: number): string {
    if (code === userAuth.UserAuthResultCode.SUCCESS) {
      return '';
    }
    if (code === userAuth.UserAuthResultCode.FAIL) {
      return Strings.text($r('app.string.perm_biometric_failed').id);
    }
    if (code === userAuth.UserAuthResultCode.CANCELED) {
      return Strings.text($r('app.string.perm_biometric_cancelled').id);
    }
    if (code === userAuth.UserAuthResultCode.TIMEOUT) {
      return Strings.text($r('app.string.perm_biometric_timeout').id);
    }
    if (code === userAuth.UserAuthResultCode.LOCKED) {
      return Strings.text($r('app.string.perm_biometric_locked').id);
    }
    if (code === userAuth.UserAuthResultCode.NOT_ENROLLED) {
      return Strings.text($r('app.string.perm_biometric_unavailable').id);
    }
    if (code === userAuth.UserAuthResultCode.TYPE_NOT_SUPPORT ||
      code === userAuth.UserAuthResultCode.TRUST_LEVEL_NOT_SUPPORT) {
      return Strings.text($r('app.string.perm_biometric_unavailable').id);
    }
    if (code === userAuth.UserAuthResultCode.BUSY) {
      return Strings.text($r('app.string.perm_biometric_busy').id);
    }
    if (code === 201) {
      return Strings.text($r('app.string.perm_biometric_denied').id);
    }
    if (code === 401) {
      return Strings.text($r('app.string.perm_biometric_unavailable').id);
    }
    return '';
  }

  /** 是否适合回退到单一认证类型 */
  private static shouldFallback(code: number): boolean {
    if (code === userAuth.UserAuthResultCode.SUCCESS ||
      code === userAuth.UserAuthResultCode.FAIL ||
      code === userAuth.UserAuthResultCode.CANCELED ||
      code === userAuth.UserAuthResultCode.TIMEOUT ||
      code === userAuth.UserAuthResultCode.LOCKED ||
      code === userAuth.UserAuthResultCode.NOT_ENROLLED ||
      code === userAuth.UserAuthResultCode.BUSY) {
      return false;
    }
    if (code === 201) {
      return false;
    }
    return true;
  }

  /** 记录一次失败，返回累计次数；达到阈值后写入递增锁定时间 */
  static async recordFailure(context: common.Context): Promise<number> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_FAIL_COUNT, 0);
      const current: number = typeof raw === 'number' ? raw : 0;
      const next: number = current + 1;
      await store.put(KEY_FAIL_COUNT, next);
      if (next >= AppLockService.FREE_FAILURES) {
        const steps: number = next - AppLockService.FREE_FAILURES;
        let delay: number = AppLockService.BASE_LOCK_MS * Math.pow(2, steps);
        if (delay > AppLockService.MAX_LOCK_MS) {
          delay = AppLockService.MAX_LOCK_MS;
        }
        const startWall: number = Date.now();
        await store.put(AppLockService.KEY_LOCK_START_WALL, startWall);
        await store.put(AppLockService.KEY_LOCK_START_UP, AppLockService.uptimeMs());
        await store.put(AppLockService.KEY_LOCK_DURATION, delay);
        // 旧版墙钟截止时间保留，作为新字段缺失时及跨重启的兼容回退
        await store.put(AppLockService.KEY_LOCK_UNTIL, startWall + delay);
      }
      await store.flush();
      return next;
    } catch (error) {
      return 0;
    }
  }

  /**
   * 剩余锁定时间（毫秒）；0 表示未锁定。
   * 同一次开机内用开机单调时间计算，改系统时钟无法缩短/延长；
   * 跨重启（单调时间回退）才回退到墙钟，并做 [0, duration] 夹取。
   */
  static async lockRemainingMs(context: common.Context): Promise<number> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const durationRaw = await store.get(AppLockService.KEY_LOCK_DURATION, 0);
      const duration: number = typeof durationRaw === 'number' ? durationRaw : 0;
      if (duration > 0) {
        const startWallRaw = await store.get(AppLockService.KEY_LOCK_START_WALL, 0);
        const startUpRaw = await store.get(AppLockService.KEY_LOCK_START_UP, 0);
        const startWall: number = typeof startWallRaw === 'number' ? startWallRaw : 0;
        const startUp: number = typeof startUpRaw === 'number' ? startUpRaw : 0;
        const nowUp: number = AppLockService.uptimeMs();
        let elapsed: number;
        if (startUp > 0 && nowUp >= startUp) {
          elapsed = nowUp - startUp;
        } else {
          elapsed = Date.now() - startWall;
          if (elapsed < 0) {
            elapsed = 0;
          }
          if (elapsed > duration) {
            elapsed = duration;
          }
        }
        const remaining: number = duration - elapsed;
        return remaining > 0 ? remaining : 0;
      }
      const untilRaw = await store.get(AppLockService.KEY_LOCK_UNTIL, 0);
      const until: number = typeof untilRaw === 'number' ? untilRaw : 0;
      const remaining: number = until - Date.now();
      return remaining > 0 ? remaining : 0;
    } catch (error) {
      return 0;
    }
  }

  /** 开机单调时间（毫秒）；不可用时返回 0，调用方回退墙钟 */
  private static uptimeMs(): number {
    try {
      return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    } catch (error) {
      return 0;
    }
  }

  /** 供 UI 计算后台宽限期使用的开机单调时间 */
  static uptimeNowMs(): number {
    return AppLockService.uptimeMs();
  }

  /** 清空失败次数 */
  static async clearFailures(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      await store.put(KEY_FAIL_COUNT, 0);
      await store.put(AppLockService.KEY_LOCK_UNTIL, 0);
      await store.put(AppLockService.KEY_LOCK_START_WALL, 0);
      await store.put(AppLockService.KEY_LOCK_START_UP, 0);
      await store.put(AppLockService.KEY_LOCK_DURATION, 0);
      await store.flush();
    } catch (error) {
      // 忽略
    }
  }

  /** 读取累计失败次数 */
  static async failureCount(context: common.Context): Promise<number> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_FAIL_COUNT, 0);
      return typeof raw === 'number' ? raw : 0;
    } catch (error) {
      return 0;
    }
  }

  /** 设置指纹解锁开关；返回是否成功落盘 */
  static async setFingerprint(context: common.Context, enabled: boolean): Promise<boolean> {
    const saved: boolean = await AppLockService.saveFlag(context, KEY_FINGERPRINT, enabled);
    if (saved) {
      AppLockService.updateCached((target: AppLockSettings): void => {
        target.fingerprintEnabled = enabled;
      });
    }
    return saved;
  }

  /** 设置人脸解锁开关；返回是否成功落盘 */
  static async setFace(context: common.Context, enabled: boolean): Promise<boolean> {
    const saved: boolean = await AppLockService.saveFlag(context, KEY_FACE, enabled);
    if (saved) {
      AppLockService.updateCached((target: AppLockSettings): void => {
        target.faceEnabled = enabled;
      });
    }
    return saved;
  }

  /** 设置启动时是否要求解锁；返回是否成功落盘 */
  static async setRequireOnStart(context: common.Context, enabled: boolean): Promise<boolean> {
    const saved: boolean = await AppLockService.saveFlag(context, KEY_REQUIRE_START, enabled);
    if (saved) {
      AppLockService.updateCached((target: AppLockSettings): void => {
        target.requireOnStart = enabled;
      });
    }
    return saved;
  }

  /** 设置隐私遮罩；仅关闭时立即恢复，开启时留到应用进入后台生效；返回是否成功落盘 */
  static async setPrivacyScreen(context: common.Context, enabled: boolean): Promise<boolean> {
    const saved: boolean = await AppLockService.saveFlag(context, KEY_PRIVACY, enabled);
    if (saved) {
      AppLockService.updateCached((target: AppLockSettings): void => {
        target.privacyScreen = enabled;
      });
    }
    if (!enabled) {
      await AppLockService.applyPrivacyScreen(context, false);
    }
    return saved;
  }

  /** 应用/取消隐私遮罩 */
  static async applyPrivacyScreen(context: common.Context, enabled: boolean): Promise<void> {
    try {
      const mainWindow = await window.getLastWindow(context);
      await mainWindow.setWindowPrivacyMode(enabled);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'privacy mode unavailable');
    }
  }

  /** PIN 是否已设置：密钥与合法盐都必须存在；用与 setPin 同源的异步 store 读取 */
  private static async hasPinAsync(context: common.Context): Promise<boolean> {
    if (AppLockService.readSecret() === null) {
      return false;
    }
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_SALT, '');
      return typeof raw === 'string' && AppLockService.isValidSalt(raw);
    } catch (error) {
      return false;
    }
  }

  /** 盐是否为 16 字节（32 位十六进制）的合法格式 */
  private static isValidSalt(hex: string): boolean {
    if (hex.length !== 32) {
      return false;
    }
    for (let index = 0; index < hex.length; index++) {
      const code: number = hex.charCodeAt(index);
      const isDigit: boolean = code >= 48 && code <= 57;
      const isLower: boolean = code >= 97 && code <= 102;
      const isUpper: boolean = code >= 65 && code <= 70;
      if (!isDigit && !isLower && !isUpper) {
        return false;
      }
    }
    return true;
  }

  /** 读取盐 */
  private static async loadSalt(context: common.Context): Promise<string> {
    try {
      const store = await preferences.getPreferences(context, PREFERENCES_STORE);
      const raw = await store.get(KEY_SALT, '');
      return typeof raw === 'string' ? raw : '';
    } catch (error) {
      return '';
    }
  }

  /** 生成随机字节 */
  private static randomBytes(length: number): Uint8Array {
    const random = cryptoFramework.createRandom();
    return random.generateRandomSync(length).data;
  }

  /** 计算 PBKDF2-HMAC-SHA256 派生密钥（迭代 10 万次） */
  private static async hashPin(pin: string, salt: Uint8Array): Promise<Uint8Array> {
    const spec: cryptoFramework.PBKDF2Spec = {
      algName: 'PBKDF2',
      password: pin,
      salt: salt,
      iterations: AppLockService.PIN_ITERATIONS,
      keySize: AppLockService.PIN_KEY_BYTES
    };
    const kdf = cryptoFramework.createKdf('PBKDF2|SHA256');
    const secret = await kdf.generateSecret(spec);
    return secret.data;
  }

  /** 旧版单次 SHA-256(salt + PIN)，仅用于兼容升级前设置的 PIN */
  private static async hashPinLegacy(pin: string, salt: Uint8Array): Promise<Uint8Array> {
    const encoder = new util.TextEncoder();
    const pinBytes: Uint8Array = encoder.encodeInto(pin);
    const input: Uint8Array = new Uint8Array(salt.length + pinBytes.length);
    input.set(salt, 0);
    input.set(pinBytes, salt.length);
    const md = cryptoFramework.createMd('SHA256');
    await md.update({ data: input });
    const digest = await md.digest();
    return digest.data;
  }

  /** 写入 Asset Store */
  private static writeSecret(secret: Uint8Array): void {
    const alias: Uint8Array = new util.TextEncoder().encodeInto(PIN_ALIAS);
    const query = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, alias);
    try {
      asset.removeSync(query);
    } catch (error) {
      // 不存在时忽略
    }
    const attributes = new Map<asset.Tag, asset.Value>();
    attributes.set(asset.Tag.ALIAS, alias);
    attributes.set(asset.Tag.SECRET, secret);
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attributes.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    asset.addSync(attributes);
  }

  /** 读取 Asset Store */
  private static readSecret(): Uint8Array | null {
    try {
      const alias: Uint8Array = new util.TextEncoder().encodeInto(PIN_ALIAS);
      const query = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, alias);
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const result: Array<asset.AssetMap> = asset.querySync(query);
      if (result.length === 0) {
        return null;
      }
      const value: asset.Value | undefined = result[0].get(asset.Tag.SECRET);
      if (value !== undefined && value instanceof Uint8Array) {
        return value;
      }
      return null;
    } catch (error) {
      return null;
    }
  }

  /** 删除 Asset Store 中的 PIN */
  private static removeSecret(): void {
    try {
      const alias: Uint8Array = new util.TextEncoder().encodeInto(PIN_ALIAS);
      const query = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, alias);
      asset.removeSync(query);
    } catch (error) {
      // 忽略
    }
  }

  /** 常量时间比较 */
  private static constantTimeEqual(left: Uint8Array, right: Uint8Array): boolean {
    if (left.length !== right.length) {
      return false;
    }
    let diff: number = 0;
    for (let index = 0; index < left.length; index++) {
      diff |= left[index] ^ right[index];
    }
    return diff === 0;
  }

  /** 字节转十六进制 */
  private static toHex(bytes: Uint8Array): string {
    let text: string = '';
    for (let index = 0; index < bytes.length; index++) {
      const value: string = bytes[index].toString(16);
      text += value.length === 1 ? `0${value}` : value;
    }
    return text;
  }

  /** 十六进制转字节 */
  private static fromHex(hex: string): Uint8Array {
    const length: number = Math.floor(hex.length / 2);
    const bytes: Uint8Array = new Uint8Array(length);
    for (let index = 0; index < length; index++) {
      bytes[index] = parseInt(hex.substring(index * 2, index * 2 + 2), 16);
    }
    return bytes;
  }
}
