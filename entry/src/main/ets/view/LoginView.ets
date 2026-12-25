import { common } from '@kit.AbilityKit';
import { PageMotion } from '../common/Motion';
import { AppTheme, AppType, prettyHost } from '../common/Theme';
import { detailSidePadding, scrollBarState, setHandCursor, settingsContentWidthOf } from '../common/UiLayout';
import { isActivateKey } from '../common/Interaction';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import { CloudService } from '../service/CloudService';
import { LoginInitResult, LoginPollResult, LoginService, normalizeServer } from '../service/LoginService';
import { SettingsPageHeader, SettingsPageHint } from './components/SettingsPageChrome';
import { ErrorMapper } from '../common/ErrorMapper';
import { Strings } from '../common/Strings';

@Component
/** 登录视图 */
export struct LoginView {
  @State pageOpacity: number = 0;
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  /* ---------- 表单与流程状态 ---------- */
  @State serverInput: string = '';
  @State manualUser: string = '';
  @State manualPassword: string = '';
  @State showManual: boolean = false;
  @State busy: boolean = false;
  @State phase: number = 0;
  @State statusText: string = '';
  @State errorText: string = '';
  /* ---------- 轮询登录所需端点与定时器 ---------- */
  private pollEndpoint: string = '';
  private pollToken: string = '';
  private timerId: number = -1;
  private pollBusy: boolean = false;
  private pollStartedAt: number = 0;
  /** 轮询代次：取消/离页后丢弃在途响应 */
  private pollSeq: number = 0;
  private static readonly POLL_TIMEOUT_MS: number = 5 * 60 * 1000;
  onLoggedIn: (account: CloudAccount) => void = () => {};
  onCancel: () => void = () => {};

  /** 读取重新登录预填信息 */
  aboutToAppear(): void {
    const server: string | undefined = AppStorage.get<string>('loginPrefillServer');
    const user: string | undefined = AppStorage.get<string>('loginPrefillUser');
    if (server !== undefined && server.length > 0) {
      this.serverInput = server;
      this.showManual = true;
    }
    if (user !== undefined && user.length > 0) {
      this.manualUser = user;
      this.showManual = true;
    }
    AppStorage.setOrCreate<string>('loginPrefillServer', '');
    AppStorage.setOrCreate<string>('loginPrefillUser', '');
  }

  /** 页面销毁时停止轮询，避免内存泄漏 */
  aboutToDisappear(): void {
    this.stopPolling();
  }

  /** 停止授权轮询定时器 */
  private stopPolling(): void {
    this.pollSeq = this.pollSeq + 1;
    if (this.timerId !== -1) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    this.pollBusy = false;
  }

  private errorMessage(error: Object): string {
    return ErrorMapper.toUserText(error, $r('app.string.error_generic').id);
  }

  /** 开始浏览器授权登录：申请登录地址并打开系统浏览器 */
  private async startBrowserLogin(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.errorText = '';
    this.busy = true;
    this.statusText = Strings.text($r('app.string.login_connecting').id);
    const result: LoginInitResult = await LoginService.start(this.serverInput);
    this.busy = false;
    if (!result.ok) {
      this.statusText = '';
      this.errorText = result.message;
      return;
    }
    this.pollEndpoint = result.pollEndpoint;
    this.pollToken = result.token;
    this.phase = 1;
    this.statusText = Strings.text($r('app.string.login_waiting').id);
    const opened: boolean = await this.openBrowser(result.loginUrl);
    if (!opened) {
      this.stopPolling();
      this.phase = 0;
      this.statusText = '';
      this.busy = false;
      return;
    }
    this.stopPolling();
    this.pollStartedAt = Date.now();
    this.timerId = setInterval(() => {
      this.pollOnce();
    }, 1600);
  }

  /** 打开系统浏览器访问授权地址；失败时停止轮询 */
  private async openBrowser(url: string): Promise<boolean> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      this.errorText = Strings.text($r('app.string.login_browser_open_failed').id);
      return false;
    }
    const abilityContext = host as common.UIAbilityContext;
    try {
      await abilityContext.openLink(url);
      return true;
    } catch (error) {
      this.errorText = Strings.text($r('app.string.login_browser_open_failed').id);
      return false;
    }
  }

  /** 轮询一次授权结果，成功后完成登录 */
  private async pollOnce(): Promise<void> {
    if (this.pollBusy || this.phase !== 1) {
      return;
    }
    if (this.pollStartedAt > 0 && Date.now() - this.pollStartedAt > LoginView.POLL_TIMEOUT_MS) {
      this.stopPolling();
      this.phase = 0;
      this.statusText = '';
      this.errorText = Strings.text($r('app.string.login_poll_timeout').id);
      return;
    }
    const seq: number = this.pollSeq;
    this.pollBusy = true;
    const result: LoginPollResult = await LoginService.poll(this.pollEndpoint, this.pollToken);
    this.pollBusy = false;
    // 取消/离页/重新发起后丢弃在途响应
    if (seq !== this.pollSeq || this.phase !== 1) {
      return;
    }
    if (result.done) {
      this.stopPolling();
      await this.finishLogin(result.account);
    } else if (result.message.length > 0) {
      this.statusText = result.message;
    }
  }

  /** 登录收尾：读取用户信息、保存账号并通知父组件 */
  private async finishLogin(account: CloudAccount): Promise<void> {
    this.busy = true;
    this.statusText = Strings.text($r('app.string.login_reading_account').id);
    try {
      const info = await CloudService.loadUser(account);
      if (this.phase !== 1) {
        this.busy = false;
        return;
      }
      if (info !== null) {
        account.userId = info.id;
        account.displayName = info.displayName;
        account.quotaUsed = info.quotaUsed;
        account.quotaTotal = info.quotaTotal;
        account.quotaFree = info.quotaFree;
      }
      this.phase = 0;
      this.onLoggedIn(account);
    } catch (error) {
      this.busy = false;
      this.phase = 0;
      this.statusText = '';
      this.errorText = this.errorMessage(error);
    }
  }

  /** 手动使用应用密码登录 */
  private async manualLogin(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.errorText = '';
    const server: string = normalizeServer(this.serverInput);
    if (server.length === 0 || this.manualUser.trim().length === 0 || this.manualPassword.length === 0) {
      this.errorText = Strings.text($r('app.string.login_fill_all').id);
      return;
    }
    const account: CloudAccount = createEmptyAccount();
    account.serverUrl = server;
    account.loginName = this.manualUser.trim();
    account.appPassword = this.manualPassword;
    account.userId = account.loginName;
    account.displayName = account.loginName;
    this.busy = true;
    this.statusText = Strings.text($r('app.string.login_verifying').id);
    try {
      const info = await CloudService.loadUser(account);
      if (info === null) {
        throw new Error(Strings.text($r('app.string.login_account_unreadable').id));
      }
      account.loggedIn = true;
      account.userId = info.id;
      account.displayName = info.displayName;
      account.quotaUsed = info.quotaUsed;
      account.quotaTotal = info.quotaTotal;
      account.quotaFree = info.quotaFree;
      this.statusText = '';
      this.onLoggedIn(account);
    } catch (error) {
      this.errorText = this.errorMessage(error);
      this.statusText = '';
    } finally {
      this.busy = false;
    }
  }

  /** 取消等待授权 */
  private cancelWaiting(): void {
    this.stopPolling();
    this.pollEndpoint = '';
    this.pollToken = '';
    this.pollStartedAt = 0;
    this.phase = 0;
    this.statusText = '';
    this.errorText = '';
  }

  /** 服务器地址输入卡片 */
  @Builder
  ServerCard() {
    Column({ space: 14 }) {
      Row({ space: 8 }) {
        Text($r('app.string.login_title'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        Blank()
        Text('Login Flow v2')
          .fontSize(AppType.micro)
          .fontColor(AppTheme.accent)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(8)
          .backgroundColor(AppTheme.accentSoft)
      }
      .width('100%')

      TextInput({ text: this.serverInput, placeholder: 'https://cloud.example.com' })
        .height(48)
        .fontSize(AppType.body)
        .fontColor(AppTheme.textPrimary)
        .placeholderColor(AppTheme.textTertiary)
        .backgroundColor(AppTheme.inputBackground)
        .borderRadius(14)
        .padding({ left: 14, right: 14 })
        .enterKeyType(EnterKeyType.Go)
        .onChange((value: string) => {
          this.serverInput = value;
        })
        .onSubmit(() => {
          if (!this.busy) {
            this.startBrowserLogin();
          }
        })

      Button(this.busy ? $r('app.string.login_busy') : $r('app.string.login_browser_button'))
        .width('100%')
        .height(48)
        .fontSize(AppType.body)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(AppTheme.accent)
        .borderRadius(15)
        .enabled(!this.busy)
        .defaultFocus(true)
        .onClick(() => {
          this.startBrowserLogin();
        })

      Row({ space: 6 }) {
        Text(this.showManual ? $r('app.string.login_hide_manual') : $r('app.string.login_show_manual'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.accent)
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(AppType.iconChevron)
          .fontColor([AppTheme.accent])
          .rotate({ angle: this.showManual ? 90 : 0 })
      }
      .width('100%')
      .height(36)
      .justifyContent(FlexAlign.Center)
      .padding({ left: 14 })
      .borderRadius(10)
      .border({ width: 2, color: Color.Transparent })
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .stateStyles({
        focused: {
          .border({ width: 2, color: AppTheme.accent })
        }
      })
      .onHover((isHover: boolean) => {
        setHandCursor(isHover);
      })
      .onKeyEvent((event: KeyEvent) => {
        if (isActivateKey(event)) {
          this.showManual = !this.showManual;
          return true;
        }
        return false;
      })
      .onClick(() => {
        this.showManual = !this.showManual;
      })

      if (this.showManual) {
        Column({ space: 10 }) {
          TextInput({ text: this.manualUser, placeholder: $r('app.string.login_user_placeholder') })
            .height(46)
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.textPrimary)
            .placeholderColor(AppTheme.textTertiary)
            .backgroundColor(AppTheme.inputBackground)
            .borderRadius(13)
            .padding({ left: 14, right: 14 })
            .onChange((value: string) => {
              this.manualUser = value;
            })
          TextInput({ text: this.manualPassword, placeholder: $r('app.string.login_app_password') })
            .type(InputType.Password)
            .height(46)
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.textPrimary)
            .placeholderColor(AppTheme.textTertiary)
            .backgroundColor(AppTheme.inputBackground)
            .borderRadius(13)
            .padding({ left: 14, right: 14 })
            .enterKeyType(EnterKeyType.Done)
            .onChange((value: string) => {
              this.manualPassword = value;
            })
            .onSubmit(() => {
              if (!this.busy) {
                this.manualLogin();
              }
            })
          Text($r('app.string.login_app_password_hint'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
            .padding({ left: 4, right: 4 })
          Button($r('app.string.login_submit'))
            .width('100%')
            .height(44)
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.textPrimary)
            .backgroundColor(AppTheme.accentSoft)
            .borderRadius(14)
            .enabled(!this.busy)
            .onClick(() => {
              this.manualLogin();
            })
        }
        .width('100%')
      }

      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.danger)
          .width('100%')
          .padding({ left: 4 })
      }
    }
    .width('100%')
    .padding(18)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  /** 等待授权提示面板 */
  @Builder
  WaitingPanel() {
    Column({ space: 16 }) {
      Row({ space: 12 }) {
        LoadingProgress()
          .width(30)
          .height(30)
          .color(AppTheme.accent)
        Column({ space: 3 }) {
          Text($r('app.string.login_browser_opened'))
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text($r('app.string.login_browser_return'))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textSecondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Text(this.statusText)
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.accent)
        .width('100%')
        .padding({ left: 4 })

      Row({ space: 8 }) {
        Text(prettyHost(this.serverInput))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.login_cancel_wait'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.danger)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(8)
          .border({ width: 2, color: Color.Transparent })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .stateStyles({
            focused: {
              .border({ width: 2, color: AppTheme.danger })
            }
          })
          .onHover((isHover: boolean) => {
            setHandCursor(isHover);
          })
          .onKeyEvent((event: KeyEvent) => {
            if (isActivateKey(event)) {
              this.cancelWaiting();
              return true;
            }
            return false;
          })
          .onClick(() => this.cancelWaiting())
      }
      .width('100%')
    }
    .width('100%')
    .padding(18)
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @StorageProp('windowWidth') windowWidth: number = 360;

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          sidePadding: this.sidePad(),
          title: $r('app.string.login_add_account'),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.onCancel();
          }
        })

        List({ space: 12 }) {
          ListItem() {
            SettingsPageHint({ text: $r('app.string.login_add_account_hint') })
          }

          if (this.phase === 1) {
            ListItem() {
              this.WaitingPanel()
            }
          } else {
            ListItem() {
              this.ServerCard()
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: this.sidePad(), right: this.sidePad(), top: 6, bottom: 24 })
        .contentEndOffset(this.bottomSafeArea + 8)
        .scrollBar(scrollBarState(this.windowWidth))
        .edgeEffect(EdgeEffect.Spring)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.pageBackground)
    }
    .hideTitleBar(true)
    .opacity(this.pageOpacity)
    .customTransition((operation: NavigationOperation, isEnter: boolean): NavDestinationTransition[] => {
      return [PageMotion.navTransition(operation, isEnter, this.getUIContext(), (value: number): void => {
        this.pageOpacity = value;
      })];
    })
    .backgroundColor(Color.Transparent)
  }
}
