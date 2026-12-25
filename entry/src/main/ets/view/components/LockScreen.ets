/**
 * 全屏应用锁。
 * 支持 6 位 PIN、系统生物识别、连续失败提示与忘记密码重置。
 */

import { AppTheme, AppType } from '../../common/Theme';
import { Strings } from '../../common/Strings';
import { UiFeedback } from '../../common/UiFeedback';
import { userAuth } from '@kit.UserAuthenticationKit';
import { AppLockService, BiometricAuthResult } from '../../service/AppLockService';
import { AppBrandIcon } from './AppBrandIcon';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';

/** 锁屏组件 */
@Component
export struct LockScreen {
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  /** 应用是否在前台；后台时不自动拉起生物识别 */
  @StorageProp('appForeground') @Watch('onAppForegroundChanged') appForeground: boolean = false;
  @Prop @Watch('onBiometricSettingsChanged') fingerprintEnabled: boolean = false;
  @Prop @Watch('onBiometricSettingsChanged') faceEnabled: boolean = false;
  onUnlocked: () => void = () => {};

  @State pin: string = '';
  @State errorText: string = '';
  @State busy: boolean = false;
  @State biometricBusy: boolean = false;
  /** 当前正在验证的类型；0 表示未指定/通用 */
  @State biometricActiveType: number = 0;
  @State fingerprintAvailable: boolean = false;
  @State faceAvailable: boolean = false;
  @State failedCount: number = 0;
  /** 剩余锁定时间（毫秒） */
  @State lockRemainingMs: number = 0;
  private lockTimer: number = -1;
  /** 防止倒计时刷新重入（每秒异步读取持久化状态） */
  private lockRefreshing: boolean = false;
  /** 组件是否已卸载；异步回调据此避免更新已销毁组件或重启定时器 */
  private disposed: boolean = false;
  /** 自动生物识别定时器句柄；卸载/重排时清理，避免对已卸载组件发起验证 */
  private autoBiometricTimer: number = -1;

  aboutToAppear(): void {
    this.disposed = false;
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppLockService.failureCount(host).then((count: number) => {
        this.failedCount = count;
      });
      this.refreshLockState();
    }
    this.refreshBiometricAvailability();
    // 仅在前台时自动拉起生物识别，避免后台被创建锁屏时误触发
    if (this.appForeground && this.hasEnabledBiometric()) {
      const onlyType: userAuth.UserAuthType | null = this.onlyEnabledType();
      if (onlyType !== null) {
        this.scheduleAutoBiometric(onlyType, 350);
      }
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.clearLockTimer();
    this.clearAutoBiometricTimer();
  }

  /** 安排一次自动生物识别；重复调用会替换旧定时器 */
  private scheduleAutoBiometric(authType: userAuth.UserAuthType, delay: number): void {
    this.clearAutoBiometricTimer();
    this.autoBiometricTimer = setTimeout(() => {
      this.autoBiometricTimer = -1;
      // 卸载或已转后台时不再拉起系统验证
      if (this.disposed || !this.appForeground) {
        return;
      }
      this.attemptBiometric(false, authType);
    }, delay);
  }

  /** 取消待触发的自动生物识别 */
  private clearAutoBiometricTimer(): void {
    if (this.autoBiometricTimer !== -1) {
      clearTimeout(this.autoBiometricTimer);
      this.autoBiometricTimer = -1;
    }
  }

  /** 读取并应用剩余锁定时间 */
  private async refreshLockState(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    const remain: number = await AppLockService.lockRemainingMs(host);
    if (this.disposed) {
      return;
    }
    this.applyLockRemaining(remain);
  }

  /** 应用剩余锁定时间并维护倒计时 */
  private applyLockRemaining(remain: number): void {
    this.lockRemainingMs = remain > 0 ? remain : 0;
    if (this.lockRemainingMs > 0) {
      this.startLockTimer();
    } else {
      this.clearLockTimer();
      this.errorText = '';
    }
  }

  /** 启动锁定倒计时：每秒从持久化状态刷新，避免后台挂起/休眠导致本地递减漂移 */
  private startLockTimer(): void {
    if (this.lockTimer !== -1) {
      return;
    }
    this.lockTimer = setInterval(() => {
      if (this.lockRefreshing) {
        return;
      }
      const host = this.getUIContext().getHostContext();
      if (host === undefined) {
        return;
      }
      this.lockRefreshing = true;
      AppLockService.lockRemainingMs(host).then((remain: number): void => {
        this.lockRefreshing = false;
        // 卸载后不要更新状态或重启 interval
        if (this.disposed) {
          return;
        }
        this.applyLockRemaining(remain);
        if (remain <= 0) {
          this.errorText = '';
          this.pin = '';
        }
      }).catch((): void => {
        this.lockRefreshing = false;
      });
    }, 1000);
  }

  /** 停止锁定倒计时 */
  private clearLockTimer(): void {
    if (this.lockTimer !== -1) {
      clearInterval(this.lockTimer);
      this.lockTimer = -1;
    }
  }

  /** 是否启用了任一种生物识别 */
  private hasEnabledBiometric(): boolean {
    return this.fingerprintEnabled || this.faceEnabled;
  }

  /** 刷新可用的人脸/指纹类型 */
  private refreshBiometricAvailability(): void {
    const types: userAuth.UserAuthType[] = AppLockService.availableBiometricTypes();
    this.fingerprintAvailable = types.indexOf(userAuth.UserAuthType.FINGERPRINT) >= 0;
    this.faceAvailable = types.indexOf(userAuth.UserAuthType.FACE) >= 0;
  }

  /** 已启用且设备可用的生物识别类型 */
  private enabledTypes(): userAuth.UserAuthType[] {
    const types: userAuth.UserAuthType[] = [];
    if (this.fingerprintEnabled && this.fingerprintAvailable) {
      types.push(userAuth.UserAuthType.FINGERPRINT);
    }
    if (this.faceEnabled && this.faceAvailable) {
      types.push(userAuth.UserAuthType.FACE);
    }
    return types;
  }

  /** 只有一种已启用且可用的方式时返回它；两种都可用时交给用户选择 */
  private onlyEnabledType(): userAuth.UserAuthType | null {
    const types: userAuth.UserAuthType[] = this.enabledTypes();
    return types.length === 1 ? types[0] : null;
  }

  /** 生物识别开关变化后补触发一次验证 */
  onBiometricSettingsChanged(): void {
    if (this.disposed || !this.appForeground) {
      return;
    }
    if (!this.hasEnabledBiometric() || this.biometricBusy) {
      return;
    }
    this.refreshBiometricAvailability();
    const onlyType: userAuth.UserAuthType | null = this.onlyEnabledType();
    if (onlyType === null) {
      return;
    }
    this.scheduleAutoBiometric(onlyType, 300);
  }

  /** 前后台切换：后台取消自动验证，回前台补触发一次 */
  onAppForegroundChanged(): void {
    if (this.disposed) {
      return;
    }
    if (!this.appForeground) {
      this.clearAutoBiometricTimer();
      return;
    }
    if (this.biometricBusy || !this.hasEnabledBiometric()) {
      return;
    }
    this.refreshBiometricAvailability();
    const onlyType: userAuth.UserAuthType | null = this.onlyEnabledType();
    if (onlyType !== null) {
      this.scheduleAutoBiometric(onlyType, 300);
    }
  }

  /** 提交 PIN */
  private async submitPin(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (this.busy || this.biometricBusy || this.pin.length !== 6 || host === undefined) {
      return;
    }
    // 快照提交瞬间的 PIN，避免 await 期间输入被修改后校验到错误值
    const candidate: string = this.pin;
    // 先占位 busy，避免 await 期间用户连点导致并发校验
    this.busy = true;
    // 以持久化锁定状态为唯一真值：本地倒计时可能因后台挂起/休眠而滞后
    const remain: number = await AppLockService.lockRemainingMs(host);
    if (remain > 0) {
      this.applyLockRemaining(remain);
      const waitSeconds: number = Math.ceil(remain / 1000);
      this.errorText = Strings.plural($r('app.plural.lock_wait_retry').id,
        waitSeconds, [waitSeconds]);
      this.pin = '';
      this.busy = false;
      return;
    }
    this.applyLockRemaining(0);
    const ok: boolean = await AppLockService.verifyPin(host, candidate);
    if (this.disposed) {
      this.busy = false;
      return;
    }
    if (ok) {
      await AppLockService.clearFailures(host);
      this.applyLockRemaining(0);
      this.busy = false;
      this.onUnlocked();
      return;
    }
    const count: number = await AppLockService.recordFailure(host);
    this.failedCount = count;
    this.pin = '';
    this.busy = false;
    const failRemain: number = await AppLockService.lockRemainingMs(host);
    this.applyLockRemaining(failRemain);
    this.errorText = failRemain > 0
      ? Strings.plural($r('app.plural.lock_too_many_attempts').id,
        Math.ceil(failRemain / 1000), [Math.ceil(failRemain / 1000)])
      : Strings.text($r('app.string.lock_pin_wrong').id);
  }

  /** 生物识别 */
  private async attemptBiometric(manual: boolean,
    authType: userAuth.UserAuthType | null): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (this.biometricBusy || this.busy || host === undefined) {
      return;
    }
    this.biometricBusy = true;
    if (manual) {
      // 手动验证时取消待触发的自动验证，避免连续弹窗
      this.clearAutoBiometricTimer();
    }
    if (!AppLockService.hasBiometricPermission()) {
      if (!manual) {
        this.biometricBusy = false;
        return;
      }
      const granted: boolean = await AppLockService.requestBiometricPermission(host);
      if (!granted) {
        this.biometricBusy = false;
        this.errorText = Strings.text($r('app.string.perm_biometric_denied').id);
        return;
      }
    }
    this.refreshBiometricAvailability();
    let title: string = Strings.text($r('app.string.app_lock_title').id);
    try {
      const appName: string = host.resourceManager.getStringSync($r('app.string.app_name').id);
      if (appName.length > 0) {
        title = Strings.text($r('app.string.app_lock_unlock_title').id, [appName]);
      }
    } catch (error) {
      // 取不到应用名时使用通用标题
    }
    let targetType: userAuth.UserAuthType | null = authType;
    if (targetType === null) {
      if (this.fingerprintEnabled && this.fingerprintAvailable) {
        targetType = userAuth.UserAuthType.FINGERPRINT;
      } else if (this.faceEnabled && this.faceAvailable) {
        targetType = userAuth.UserAuthType.FACE;
      }
    }
    if (targetType === null) {
      this.biometricBusy = false;
      if (manual) {
        this.errorText = Strings.text($r('app.string.perm_biometric_unavailable').id);
      }
      return;
    }
    this.biometricActiveType = targetType;
    const result: BiometricAuthResult =
      await AppLockService.authenticateBiometricType(title, targetType);
    if (this.disposed) {
      return;
    }
    this.biometricBusy = false;
    this.biometricActiveType = 0;
    if (result.ok) {
      this.clearAutoBiometricTimer();
      await AppLockService.clearFailures(host);
      this.onUnlocked();
      return;
    }
    if (manual && !result.cancelled) {
      this.errorText = result.message.length > 0
        ? result.message
        : Strings.text($r('app.string.perm_biometric_failed').id);
    }
  }

  /** 是否具备通过生物识别重置应用锁的能力 */
  private canResetWithBiometric(): boolean {
    return this.enabledTypes().length > 0;
  }

  /** 忘记 PIN：有生物识别时确认后重置，否则引导清除应用数据 */
  private onForgotPin(): void {
    if (this.biometricBusy || this.busy) {
      return;
    }
    // 取消待触发的自动验证，避免其抢占用户确认后的重置流程
    this.clearAutoBiometricTimer();
    const ctx: UIContext = this.getUIContext();
    if (!this.canResetWithBiometric()) {
      UiFeedback.alert(ctx,
        $r('app.string.lock_reset_title'),
        $r('app.string.lock_reset_unavailable'));
      return;
    }
    UiFeedback.confirm(ctx, {
      title: $r('app.string.lock_reset_title'),
      message: $r('app.string.lock_reset_message'),
      confirmText: $r('app.string.common_confirm'),
      danger: true
    }, (): void => {
      this.performResetLock();
    });
  }

  /** 生物识别验证通过后关闭应用锁（清空 PIN），随后重新进入应用 */
  private async performResetLock(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.biometricBusy || this.busy) {
      return;
    }
    const types: userAuth.UserAuthType[] = this.enabledTypes();
    if (types.length === 0) {
      UiFeedback.alert(this.getUIContext(),
        $r('app.string.lock_reset_title'),
        $r('app.string.lock_reset_unavailable'));
      return;
    }
    let lastMessage: string = '';
    for (let index = 0; index < types.length; index++) {
      const authType: userAuth.UserAuthType = types[index];
      const label: string = authType === userAuth.UserAuthType.FINGERPRINT
        ? Strings.text($r('app.string.biometric_fingerprint').id)
        : Strings.text($r('app.string.biometric_face').id);
      this.biometricBusy = true;
      this.biometricActiveType = authType;
      const result: BiometricAuthResult = await AppLockService.authenticateBiometricType(
        Strings.text($r('app.string.app_lock_verify').id, [label]), authType);
      if (this.disposed) {
        return;
      }
      this.biometricBusy = false;
      this.biometricActiveType = 0;
      if (result.ok) {
        await AppLockService.setEnabled(host, false);
        AppStorage.setOrCreate<boolean>('appLockEnabled', false);
        AppStorage.setOrCreate<boolean>('appLockFingerprint', false);
        AppStorage.setOrCreate<boolean>('appLockFace', false);
        AppStorage.setOrCreate<boolean>('appLocked', false);
        this.clearAutoBiometricTimer();
        this.clearLockTimer();
        UiFeedback.toast(this.getUIContext(), $r('app.string.lock_reset_done').id);
        this.onUnlocked();
        return;
      }
      if (result.cancelled) {
        // 用户主动取消，停止继续尝试其他类型
        return;
      }
      lastMessage = result.message;
    }
    this.errorText = lastMessage.length > 0
      ? lastMessage
      : Strings.text($r('app.string.perm_biometric_failed').id);
  }

  build() {
    Column() {
      Column({ space: 12 }) {
        AppBrandIcon({ iconSize: 72, radius: 24 })
          .shadow({ radius: 20, color: 'rgba(0, 103, 158, 0.3)', offsetX: 0, offsetY: 10 })

        Text($r('app.string.app_name'))
          .fontSize(AppType.displaySm)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary)
        Text($r('app.string.lock_enter_pin'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textSecondary)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      Column({ space: 12 }) {
        TextInput({ text: this.pin, placeholder: $r('app.string.lock_pin_placeholder') })
          .type(InputType.NUMBER_PASSWORD)
          .maxLength(6)
          .height(54)
          .fontSize(AppType.displaySm)
          .textAlign(TextAlign.Center)
          .fontColor(AppTheme.textPrimary)
          .placeholderColor(AppTheme.textTertiary)
          .caretColor(AppTheme.accent)
          .backgroundColor(AppTheme.inputBackground)
          .borderRadius(16)
          .enterKeyType(EnterKeyType.Done)
          .defaultFocus(true)
          .onChange((value: string) => {
            this.pin = value.replace(/[^0-9]/g, '');
            this.errorText = '';
            if (this.pin.length === 6) {
              this.submitPin();
            }
          })
          .onSubmit(() => {
            if (this.pin.length === 6) {
              this.submitPin();
            }
          })

        if (this.lockRemainingMs > 0) {
          Text(Strings.plural($r('app.plural.lock_wait_retry').id,
            Math.ceil(this.lockRemainingMs / 1000), [Math.ceil(this.lockRemainingMs / 1000)]))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.danger)
            .width('100%')
            .textAlign(TextAlign.Center)
        } else if (this.errorText.length > 0) {
          Text(this.errorText)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.danger)
            .width('100%')
            .textAlign(TextAlign.Center)
        } else if (this.failedCount > 0) {
          Text(Strings.plural($r('app.plural.lock_failed_count').id,
            this.failedCount, [this.failedCount]))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
            .textAlign(TextAlign.Center)
        }

        Button($r('app.string.action_unlock'))
          .width('100%')
          .height(50)
          .borderRadius(25)
          .backgroundColor(AppTheme.accent)
          .fontColor(Color.White)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .enabled(this.pin.length === 6 && !this.busy && !this.biometricBusy &&
            this.lockRemainingMs <= 0)
          .onClick(() => {
            this.submitPin();
          })

        if (this.fingerprintEnabled && this.fingerprintAvailable) {
          Button(this.biometricBusy &&
            this.biometricActiveType === userAuth.UserAuthType.FINGERPRINT
            ? $r('app.string.lock_verifying') : $r('app.string.lock_use_fingerprint'))
            .width('100%')
            .height(46)
            .borderRadius(23)
            .backgroundColor(AppTheme.inputBackground)
            .fontColor(AppTheme.textPrimary)
            .fontSize(AppType.sub)
            .enabled(!this.biometricBusy && !this.busy)
            .onClick(() => {
              this.attemptBiometric(true, userAuth.UserAuthType.FINGERPRINT);
            })
        }
        if (this.faceEnabled && this.faceAvailable) {
          Button(this.biometricBusy &&
            this.biometricActiveType === userAuth.UserAuthType.FACE
            ? $r('app.string.lock_verifying') : $r('app.string.lock_use_face'))
            .width('100%')
            .height(46)
            .borderRadius(23)
            .backgroundColor(AppTheme.inputBackground)
            .fontColor(AppTheme.textPrimary)
            .fontSize(AppType.sub)
            .enabled(!this.biometricBusy && !this.busy)
            .onClick(() => {
              this.attemptBiometric(true, userAuth.UserAuthType.FACE);
            })
        }

        Text($r('app.string.lock_forgot_pin'))
          .fontSize(AppType.sub)
          .fontColor(AppTheme.accent)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(10)
          .border({ width: 2, color: Color.Transparent })
          .hoverEffect(HoverEffect.Highlight)
          .enabled(!this.biometricBusy && !this.busy)
          .focusable(!this.biometricBusy && !this.busy)
          .stateStyles({
            focused: {
              .border({ width: 2, color: AppTheme.accent })
            }
          })
          .onHover((isHover: boolean) => {
            setHandCursor(isHover && !this.biometricBusy && !this.busy);
          })
          .onKeyEvent((event: KeyEvent) => {
            if (!this.biometricBusy && !this.busy && isActivateKey(event)) {
              this.onForgotPin();
              return true;
            }
            return false;
          })
          .onClick(() => {
            this.onForgotPin();
          })

      }
      .width('100%')
      .padding({ top: 36 })

      Blank()

      Text($r('app.string.lock_privacy_hint'))
        .fontSize(AppType.micro)
        .lineHeight(16)
        .fontColor(AppTheme.textTertiary)
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: 32,
      right: 32,
      top: this.topSafeArea + 24,
      bottom: this.bottomSafeArea + 24
    })
    .backgroundColor(AppTheme.pageBackground)
  }
}
