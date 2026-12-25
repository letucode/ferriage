import { UiFeedback } from '../../../common/UiFeedback';
import { Strings } from '../../../common/Strings';
/**
 * 应用锁设置区块（内联在设置一级页）。
 * 包含开关、修改密码、生物识别、启动解锁、隐私遮罩与 PIN 弹层。
 */

import { common } from '@kit.AbilityKit';
import { userAuth } from '@kit.UserAuthenticationKit';
import { AppTheme, AppType } from '../../../common/Theme';
import { AppLockService, AppLockSettings } from '../../../service/AppLockService';
import { AppLockSwitchRow } from './AppLockSwitchRow';
import { AppLockActionRow } from './AppLockActionRow';
import { AppIconButton } from '../AppIconButton';
import { scrollBarState, setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';

/** PIN 弹层模式 */
const SHEET_SET: string = 'set';
const SHEET_CHANGE: string = 'change';
const SHEET_DISABLE: string = 'disable';
/** 生物识别类型 */
const BIOMETRIC_FINGERPRINT: string = 'fingerprint';
const BIOMETRIC_FACE: string = 'face';

@Component
export struct AppLockSection {
  /** master=设置页主行；detail=二级页子项 */
  @Prop mode: string = 'master';
  onOpenDetail: () => void = () => {};
  @StorageProp('windowWidth') windowWidth: number = 360;
  /** 全局应用锁开关，供一级页徽标实时同步，并响应忘记 PIN 重置等外部变更 */
  @StorageProp('appLockEnabled') @Watch('onGlobalLockChanged') lockEnabled: boolean = false;
  @State settings: AppLockSettings = new AppLockSettings();
  /** 生物识别开关在途保护，避免连点并发拉起系统验证 */
  @State biometricToggleBusy: boolean = false;
  /** 启动解锁/隐私遮罩写入在途保护，避免异步写入乱序 */
  @State settingsWriteBusy: boolean = false;
  @State lockOn: boolean = false;
  @State sheetVisible: boolean = false;
  @State sheetMode: string = SHEET_SET;
  @State oldPin: string = '';
  @State newPin: string = '';
  @State confirmPin: string = '';
  @State sheetError: string = '';
  @State sheetBusy: boolean = false;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    AppLockService.loadSettings(host).then((value: AppLockSettings) => {
      this.settings = value;
      this.lockOn = value.enabled;
      AppStorage.setOrCreate<boolean>('appLockEnabled', value.enabled);
      AppStorage.setOrCreate<boolean>('appLockFingerprint', value.fingerprintEnabled);
      AppStorage.setOrCreate<boolean>('appLockFace', value.faceEnabled);
    });
  }

  /** 应用锁卡片：一级页为入口行，二级页带开关 */
  @Builder
  MasterRow(showSwitch: boolean, showChevron: boolean, navigate: boolean) {
    Row({ space: 12 }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.lock_shield'))
            .fontSize(AppType.headline)
            .fontColor([AppTheme.accent])
        }
        .width(40)
        .height(40)
        .borderRadius(14)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 2 }) {
          Text(showSwitch
        ? Strings.text($r('app.string.app_lock_enable').id) : Strings.text($r('app.string.app_lock_title').id))
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text($r('app.string.app_lock_sub'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (!showSwitch) {
          Text(this.lockEnabled ? Strings.text($r('app.string.app_lock_on').id) : Strings.text($r('app.string.app_lock_off').id))
            .fontSize(AppType.micro)
            .fontColor(this.lockEnabled ? AppTheme.accent : AppTheme.textSecondary)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(this.lockEnabled ? AppTheme.accentSoft : AppTheme.inputBackground)
        }

        if (showChevron) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(AppType.iconChevron)
            .fontColor([AppTheme.textTertiary])
        }
      }
      .layoutWeight(1)
      .borderRadius(10)
      .border({ width: 2, color: Color.Transparent })
      .hoverEffect(navigate ? HoverEffect.Highlight : HoverEffect.None)
      .focusable(navigate)
      .stateStyles({
        focused: {
          .border({ width: 2, color: AppTheme.accent })
        }
      })
      .onHover((isHover: boolean) => {
        if (navigate) {
          setHandCursor(isHover);
        }
      })
      .onKeyEvent((event: KeyEvent) => {
        if (navigate && isActivateKey(event)) {
          this.onOpenDetail();
          return true;
        }
        return false;
      })
      .onClick(() => {
        if (navigate) {
          this.onOpenDetail();
        }
      })

      if (showSwitch) {
        Toggle({ type: ToggleType.Switch, isOn: this.lockOn })
          .selectedColor(AppTheme.accent)
          .onChange((value: boolean) => {
            this.handleLockToggle(value);
          })
      }
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 12, bottom: 12 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: this.mode === 'detail' ? 1 : 0, color: AppTheme.strokeSoft })
  }

  /** 复制配置，整体替换以触发 UI 刷新 */
  private copySettings(): AppLockSettings {
    const source: AppLockSettings = this.settings;
    const next: AppLockSettings = new AppLockSettings();
    next.enabled = source.enabled;
    next.fingerprintEnabled = source.fingerprintEnabled;
    next.faceEnabled = source.faceEnabled;
    next.requireOnStart = source.requireOnStart;
    next.privacyScreen = source.privacyScreen;
    return next;
  }

  /** 修改配置并整体替换 */
  private updateSettings(mutate: (target: AppLockSettings) => void): void {
    const next: AppLockSettings = this.copySettings();
    mutate(next);
    this.settings = next;
  }

  /** 全局开关变化（如忘记 PIN 重置）后同步本页状态 */
  onGlobalLockChanged(): void {
    this.lockOn = this.lockEnabled;
    if (!this.lockEnabled) {
      // 外部禁用时同步生物识别全局标志，避免锁屏仍显示生物识别
      AppStorage.setOrCreate<boolean>('appLockFingerprint', false);
      AppStorage.setOrCreate<boolean>('appLockFace', false);
    }
    if (this.settings.enabled === this.lockEnabled) {
      return;
    }
    this.updateSettings((target: AppLockSettings): void => {
      target.enabled = this.lockEnabled;
      if (!this.lockEnabled) {
        target.fingerprintEnabled = false;
        target.faceEnabled = false;
        target.privacyScreen = false;
      }
    });
    if (!this.lockEnabled) {
      this.sheetVisible = false;
    }
  }

  /** 处理应用锁主开关 */
  private handleLockToggle(value: boolean): void {
    if (value === this.settings.enabled) {
      this.lockOn = value;
      return;
    }
    this.lockOn = value;
    this.sheetMode = value ? SHEET_SET : SHEET_DISABLE;
    this.oldPin = '';
    this.newPin = '';
    this.confirmPin = '';
    this.sheetError = '';
    this.sheetVisible = true;
  }

  /** 更新单个生物识别开关及对应全局状态 */
  private setBiometricState(kind: string, enabled: boolean): void {
    this.updateSettings((target: AppLockSettings): void => {
      if (kind === BIOMETRIC_FINGERPRINT) {
        target.fingerprintEnabled = enabled;
      } else {
        target.faceEnabled = enabled;
      }
    });
    if (kind === BIOMETRIC_FINGERPRINT) {
      AppStorage.setOrCreate<boolean>('appLockFingerprint', enabled);
    } else {
      AppStorage.setOrCreate<boolean>('appLockFace', enabled);
    }
  }

  /** 处理指纹或人脸开关 */
  private async toggleBiometric(value: boolean, kind: string): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.biometricToggleBusy) {
      return;
    }
    this.biometricToggleBusy = true;
    try {
      await this.applyBiometricToggle(host, value, kind);
    } finally {
      this.biometricToggleBusy = false;
    }
  }

  /** 持久化指纹/人脸开关 */
  private async persistBiometric(host: common.Context, kind: string,
    enabled: boolean): Promise<boolean> {
    if (kind === BIOMETRIC_FINGERPRINT) {
      return await AppLockService.setFingerprint(host, enabled);
    }
    return await AppLockService.setFace(host, enabled);
  }

  /** 执行生物识别开关切换（调用方已加在途锁） */
  private async applyBiometricToggle(host: common.Context, value: boolean,
    kind: string): Promise<void> {
    if (!value) {
      this.setBiometricState(kind, false);
      const saved: boolean = await this.persistBiometric(host, kind, false);
      if (!saved) {
        // 关闭未落盘：回退为开启，避免 UI 与实际不一致
        this.setBiometricState(kind, true);
        this.toast(Strings.text($r('app.string.error_save').id));
      }
      return;
    }
    // 乐观置位，使开关视觉与手势一致；失败/取消时再回退（确保 @Prop 值变化触发刷新）
    this.setBiometricState(kind, true);
    const granted: boolean = await AppLockService.requestBiometricPermission(host);
    if (!granted) {
      this.setBiometricState(kind, false);
      await this.persistBiometric(host, kind, false);
      UiFeedback.toast(this.getUIContext(), $r('app.string.perm_biometric_denied_short').id);
      return;
    }
    const authType: userAuth.UserAuthType = kind === BIOMETRIC_FINGERPRINT
      ? userAuth.UserAuthType.FINGERPRINT : userAuth.UserAuthType.FACE;
    const label: string = kind === BIOMETRIC_FINGERPRINT
      ? Strings.text($r('app.string.biometric_fingerprint').id) : Strings.text($r('app.string.biometric_face').id);
    const test = await AppLockService.authenticateBiometricType(Strings.text($r('app.string.app_lock_verify').id, [label]), authType);
    if (!test.ok) {
      this.setBiometricState(kind, false);
      await this.persistBiometric(host, kind, false);
      this.toast(test.cancelled ? Strings.text($r('app.string.app_lock_verify_cancelled').id, [label])
        : (test.message.length > 0 ? test.message : Strings.text($r('app.string.app_lock_verify_failed').id, [label])));
      return;
    }
    const saved: boolean = await this.persistBiometric(host, kind, true);
    if (!saved) {
      this.setBiometricState(kind, false);
      this.toast(Strings.text($r('app.string.error_save').id));
    }
  }

  /** 处理启动解锁开关 */
  private async toggleRequireOnStart(value: boolean): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.settingsWriteBusy) {
      return;
    }
    this.settingsWriteBusy = true;
    try {
      this.updateSettings((target: AppLockSettings): void => {
        target.requireOnStart = value;
      });
      const saved: boolean = await AppLockService.setRequireOnStart(host, value);
      if (!saved) {
        this.updateSettings((target: AppLockSettings): void => {
          target.requireOnStart = !value;
        });
        this.toast(Strings.text($r('app.string.error_save').id));
      }
    } finally {
      this.settingsWriteBusy = false;
    }
  }

  /** 处理隐私遮罩开关 */
  private async togglePrivacy(value: boolean): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.settingsWriteBusy) {
      return;
    }
    this.settingsWriteBusy = true;
    try {
      this.updateSettings((target: AppLockSettings): void => {
        target.privacyScreen = value;
      });
      const saved: boolean = await AppLockService.setPrivacyScreen(host, value);
      if (!saved) {
        this.updateSettings((target: AppLockSettings): void => {
          target.privacyScreen = !value;
        });
        this.toast(Strings.text($r('app.string.error_save').id));
      }
    } finally {
      this.settingsWriteBusy = false;
    }
  }

  /** 提交 PIN 弹层 */
  private async submitSheet(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.sheetBusy) {
      return;
    }
    this.sheetError = '';
    // 快照提交瞬间的输入，避免 await 期间输入框被修改后校验到错误值
    const oldPin: string = this.oldPin;
    const newPin: string = this.newPin;
    const confirmPin: string = this.confirmPin;
    if (this.sheetMode === SHEET_DISABLE) {
      if (oldPin.length !== 6) {
        this.sheetError = Strings.text($r('app.string.app_lock_enter_current_pin').id);
        return;
      }
      // 先占位 busy，避免 await 期间重复提交
      this.sheetBusy = true;
      const disableRemain: number = await AppLockService.lockRemainingMs(host);
      if (disableRemain > 0) {
        const seconds: number = Math.ceil(disableRemain / 1000);
        this.sheetBusy = false;
        this.sheetError = Strings.plural($r('app.plural.lock_too_many_attempts').id, seconds, [seconds]);
        return;
      }
      const ok: boolean = await AppLockService.verifyPin(host, oldPin);
      if (!ok) {
        this.sheetBusy = false;
        this.sheetError = Strings.text($r('app.string.app_lock_pin_wrong').id);
        return;
      }
      await AppLockService.setEnabled(host, false);
      this.updateSettings((target: AppLockSettings): void => {
        target.enabled = false;
        target.fingerprintEnabled = false;
        target.faceEnabled = false;
        target.privacyScreen = false;
      });
      this.lockOn = false;
      this.sheetBusy = false;
      this.sheetVisible = false;
      AppStorage.setOrCreate<boolean>('appLockEnabled', false);
      AppStorage.setOrCreate<boolean>('appLockFingerprint', false);
      AppStorage.setOrCreate<boolean>('appLockFace', false);
      AppStorage.setOrCreate<boolean>('appLocked', false);
      this.toast(Strings.text($r('app.string.app_lock_disabled').id));
      return;
    }

    if (newPin.length !== 6 || confirmPin.length !== 6) {
      this.sheetError = Strings.text($r('app.string.app_lock_enter_new_pin').id);
      return;
    }
    if (newPin !== confirmPin) {
      this.sheetError = Strings.text($r('app.string.app_lock_pin_mismatch').id);
      return;
    }

    this.sheetBusy = true;
    if (this.sheetMode === SHEET_CHANGE) {
      if (oldPin.length !== 6) {
        this.sheetBusy = false;
        this.sheetError = Strings.text($r('app.string.app_lock_enter_current_pin_short').id);
        return;
      }
      const changeRemain: number = await AppLockService.lockRemainingMs(host);
      if (changeRemain > 0) {
        const seconds: number = Math.ceil(changeRemain / 1000);
        this.sheetBusy = false;
        this.sheetError = Strings.plural($r('app.plural.lock_too_many_attempts').id, seconds, [seconds]);
        return;
      }
      let changed: boolean = false;
      try {
        changed = await AppLockService.changePin(host, oldPin, newPin);
      } catch (error) {
        this.sheetBusy = false;
        this.sheetError = Strings.text($r('app.string.error_save').id);
        return;
      }
      this.sheetBusy = false;
      if (!changed) {
        this.sheetError = Strings.text($r('app.string.app_lock_pin_wrong').id);
        return;
      }
      this.sheetVisible = false;
      this.toast(Strings.text($r('app.string.app_lock_updated').id));
      return;
    }

    try {
      await AppLockService.setPin(host, newPin);
      const enabled: boolean = await AppLockService.setEnabled(host, true);
      if (!enabled) {
        this.sheetBusy = false;
        this.sheetError = Strings.text($r('app.string.app_lock_enable_failed').id);
        return;
      }
    } catch (error) {
      this.sheetBusy = false;
      this.sheetError = Strings.text($r('app.string.error_save').id);
      return;
    }
    await AppLockService.setFingerprint(host, false);
    await AppLockService.setFace(host, false);
    this.updateSettings((target: AppLockSettings): void => {
      target.enabled = true;
      target.fingerprintEnabled = false;
      target.faceEnabled = false;
      target.privacyScreen = true;
    });
    this.lockOn = true;
    this.sheetBusy = false;
    this.sheetVisible = false;
    AppStorage.setOrCreate<boolean>('appLockEnabled', true);
    AppStorage.setOrCreate<boolean>('appLockFingerprint', false);
    AppStorage.setOrCreate<boolean>('appLockFace', false);
    AppStorage.setOrCreate<boolean>('appLocked', false);
    this.toast(Strings.text($r('app.string.app_lock_enabled').id));
  }

  /** 弹层关闭时回滚未完成的开关 */
  private onSheetClosed(): void {
    if (this.sheetBusy) {
      // 在途提交未完成（如拖拽关闭）：保持 busy，避免并发二次提交
      return;
    }
    this.lockOn = this.settings.enabled;
    this.sheetError = '';
    this.sheetBusy = false;
    this.oldPin = '';
    this.newPin = '';
    this.confirmPin = '';
  }

  /** PIN 输入框 */
  @Builder
  PinField(labelText: string, pinValue: string, onInput: (value: string) => void, isFirst: boolean) {
    Column({ space: 6 }) {
      Text(labelText)
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .width('100%')
      TextInput({ text: pinValue, placeholder: $r('app.string.app_lock_pin_placeholder') })
        .type(InputType.NUMBER_PASSWORD)
        .maxLength(6)
        .enabled(!this.sheetBusy)
        .height(48)
        .fontSize(AppType.titleMd)
        .textAlign(TextAlign.Center)
        .fontColor(AppTheme.textPrimary)
        .placeholderColor(AppTheme.textTertiary)
        .backgroundColor(AppTheme.inputBackground)
        .borderRadius(14)
        .enterKeyType(EnterKeyType.Done)
        .defaultFocus(isFirst)
        .onChange((value: string) => {
          onInput(value.replace(/[^0-9]/g, ''));
        })
        .onSubmit(() => {
          if (!this.sheetBusy) {
            this.submitSheet();
          }
        })
    }
    .width('100%')
  }

  /** PIN 设置/修改/关闭弹层 */
  @Builder
  PinSheet() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Text(this.sheetMode === SHEET_SET ? Strings.text($r('app.string.app_lock_set_pin').id) :
            (this.sheetMode === SHEET_CHANGE
        ? Strings.text($r('app.string.app_lock_change_pin').id)
        : Strings.text($r('app.string.app_lock_disable').id)))
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary)
            .layoutWeight(1)

          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_close'),
            buttonSize: 30,
            iconSize: AppType.bodySm,
            buttonBackground: AppTheme.inputBackground,
            disabled: this.sheetBusy,
            onTap: (): void => {
              this.sheetVisible = false;
            }
          })
        }
        .width('100%')

        Text(this.sheetMode === SHEET_DISABLE
          ? Strings.text($r('app.string.app_lock_disable_hint').id)
          : Strings.text($r('app.string.app_lock_set_hint').id))
          .fontSize(AppType.caption)
          .lineHeight(17)
          .fontColor(AppTheme.textSecondary)
          .width('100%')

        if (this.sheetMode === SHEET_CHANGE || this.sheetMode === SHEET_DISABLE) {
          this.PinField(Strings.text($r('app.string.app_lock_current_pin').id), this.oldPin, (value: string) => {
            this.oldPin = value;
          }, true)
        }
        if (this.sheetMode !== SHEET_DISABLE) {
          this.PinField(this.sheetMode === SHEET_SET
        ? Strings.text($r('app.string.app_lock_pin').id) : Strings.text($r('app.string.app_lock_new_pin').id), this.newPin,
            (value: string) => {
              this.newPin = value;
            }, this.sheetMode === SHEET_SET)
          this.PinField(Strings.text($r('app.string.app_lock_confirm_pin').id), this.confirmPin, (value: string) => {
            this.confirmPin = value;
          }, false)
        }

        if (this.sheetError.length > 0) {
          Text(this.sheetError)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.danger)
            .width('100%')
        }

        Button($r('app.string.common_confirm'))
          .width('100%')
          .height(46)
          .borderRadius(23)
          .backgroundColor(AppTheme.accent)
          .fontColor(Color.White)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .enabled(!this.sheetBusy)
          .onClick(() => {
            this.submitSheet();
          })
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 8, bottom: 24 })
    }
    .width('100%')
    .scrollBar(scrollBarState(this.windowWidth))
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.Top)
  }

  /** toast */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  build() {
    Column({ space: 8 }) {
      if (this.mode === 'detail') {
        this.MasterRow(true, false, false)

        if (!this.settings.enabled) {
          Text($r('app.string.app_lock_settings_hint'))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }

        AppLockActionRow({
          icon: $r('sys.symbol.key'),
          title: Strings.text($r('app.string.app_lock_change_pin').id),
          subtitle: this.settings.enabled
            ? Strings.text($r('app.string.app_lock_change_sub').id) : Strings.text($r('app.string.app_lock_change_disabled_sub').id),
          rowEnabled: this.settings.enabled,
          onSelect: (): void => {
            if (!this.settings.enabled) {
              return;
            }
            this.sheetMode = SHEET_CHANGE;
            this.oldPin = '';
            this.newPin = '';
            this.confirmPin = '';
            this.sheetError = '';
            this.sheetVisible = true;
          }
        })

        AppLockSwitchRow({
          icon: $r('sys.symbol.hand'),
          title: Strings.text($r('app.string.app_lock_fingerprint').id),
          subtitle: Strings.text($r('app.string.app_lock_fingerprint_sub').id),
          isOn: this.settings.fingerprintEnabled,
          rowEnabled: this.settings.enabled && !this.biometricToggleBusy,
          onChange: (value: boolean): void => {
            this.toggleBiometric(value, BIOMETRIC_FINGERPRINT);
          }
        })

        AppLockSwitchRow({
          icon: $r('sys.symbol.person_rectangle_portrait'),
          title: Strings.text($r('app.string.app_lock_face').id),
          subtitle: Strings.text($r('app.string.app_lock_face_sub').id),
          isOn: this.settings.faceEnabled,
          rowEnabled: this.settings.enabled && !this.biometricToggleBusy,
          onChange: (value: boolean): void => {
            this.toggleBiometric(value, BIOMETRIC_FACE);
          }
        })

        AppLockSwitchRow({
          icon: $r('sys.symbol.power'),
          title: Strings.text($r('app.string.app_lock_launch').id),
          subtitle: Strings.text($r('app.string.app_lock_launch_sub').id),
          isOn: this.settings.requireOnStart,
          rowEnabled: this.settings.enabled && !this.settingsWriteBusy,
          onChange: (value: boolean): void => {
            this.toggleRequireOnStart(value);
          }
        })

        AppLockSwitchRow({
          icon: $r('sys.symbol.eye_slash'),
          title: Strings.text($r('app.string.app_lock_mask').id),
          subtitle: Strings.text($r('app.string.app_lock_mask_sub').id),
          isOn: this.settings.privacyScreen,
          rowEnabled: this.settings.enabled && !this.settingsWriteBusy,
          onChange: (value: boolean): void => {
            this.togglePrivacy(value);
          }
        })
      } else {
        this.MasterRow(false, true, true)
      }
    }
    .width('100%')
    .bindSheet($$this.sheetVisible, this.PinSheet, {
      preferType: SheetType.BOTTOM,
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.pageBackground,
      keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY,
      onDisappear: () => {
        this.onSheetClosed();
      }
    })
  }
}
