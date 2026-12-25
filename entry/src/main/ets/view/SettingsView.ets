import { AppTheme, AppType, formatBytes, prettyHost } from '../common/Theme';
import { setHandCursor, scrollBarState } from '../common/UiLayout';
import { isCtrlPressed } from '../common/Interaction';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { appVersionName } from '../common/AppInfo';
import { BackCoordinator } from '../common/BackCoordinator';
import { accountUserId, CloudAccount, createEmptyAccount } from '../model/Models';
import { AccountStore } from '../service/AccountStore';
import { EmptyState } from './components/CommonViews';
import { AppIconButton } from './components/AppIconButton';
import { AvatarBubble } from './components/AvatarBubble';
import { SearchTitleBar } from './components/SearchTitleBar';
import { TabHeader, tabHeaderActionsWidth } from './components/TabHeader';
import { AppLockSection } from './components/settings/AppLockSection';
import { AppearanceMode } from '../service/AppearanceService';
import { AppLanguage } from '../service/LanguageService';
import { Strings } from '../common/Strings';
import { AwakeMode } from '../service/DisplaySettingsService';
import {
  DEFAULT_NAVIGATION_TABS,
  isNavigationTabOn,
  NAVIGATION_TAB_OPTIONS,
  NavigationTabOption
} from '../common/NavigationTabs';

/** 设置页 */
@Component
export struct SettingsView {
  @Prop @Watch('onAccountChanged') account: CloudAccount = createEmptyAccount();
  @Prop accounts: CloudAccount[] = [];
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onAddAccount: () => void = () => {};
  onRefreshAccounts: () => void = () => {};
  onOpenAbout: () => void = () => {};
  onOpenAppLock: () => void = () => {};
  onOpenAccounts: () => void = () => {};
  onOpenAccountDetail: (id: string) => void = () => {};
  onOpenNavigation: () => void = () => {};
  onOpenTheme: () => void = () => {};
  onOpenKeepScreen: () => void = () => {};
  onOpenLanguage: () => void = () => {};
  onOpenDiagnostics: () => void = () => {};
  onOpenPhotoBackup: () => void = () => {};
  onOpenContactBackup: () => void = () => {};
  onOpenFileBackup: () => void = () => {};
  @StorageProp('appearanceMode') appearanceMode: string = AppearanceMode.System;
  @StorageProp('keepScreenMode') screenMode: string = AwakeMode.Off;
  @StorageProp('appLanguage') appLanguage: string = AppLanguage.FollowSystem;
  @StorageProp('languageRevision') @Watch('onLanguageRevisionChanged') languageRevision: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageLink('visibleTabs') @Watch('onVisibleTabsChanged') visibleTabs: string = DEFAULT_NAVIGATION_TABS;
  /* ---------- 设置页状态 ---------- */
  @State navSummaryText: string = '';
  @State query: string = '';
  @State searchActive: boolean = false;
  @State searchSubmitted: boolean = false;
  @State appliedQuery: string = '';
  @State appVersion: string = '';
  /** 上次账号 id，用于区分真正切换与同账号资料刷新 */
  private lastAccountId: string = '';

  /** 账号切换后清理与旧账号相关的搜索状态 */
  onAccountChanged(): void {
    const id: string = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      return;
    }
    this.lastAccountId = id;
    this.clearSearch();
  }

  aboutToAppear(): void {
    this.lastAccountId = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    this.appVersion = appVersionName();
    this.onVisibleTabsChanged();
    this.onRefreshAccounts();
    BackCoordinator.register('settings', (): boolean => this.handleBack());
    setTimeout((): void => {
      try {
        this.getUIContext().getFocusController().requestFocus('settings-root');
      } catch (error) {
        // 页面尚未挂载时忽略
      }
    }, 0);
  }

  /** PC 键盘：Ctrl+F 搜索、Esc 退出搜索 */
  private handleSettingsKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (this.searchActive) {
      if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
        this.clearSearch();
        return true;
      }
      return false;
    }
    if (isCtrlPressed(event) && event.keyCode === KeyCode.KEYCODE_F) {
      this.beginSearch();
      return true;
    }
    return false;
  }

  /** 页签配置变化后刷新设置页摘要，避免返回设置页时仍显示旧值 */
  private onVisibleTabsChanged(): void {
    this.navSummaryText = this.tabSummary();
  }

  /** 语言切换后刷新摘要中依赖本地化文案的内容 */
  private onLanguageRevisionChanged(): void {
    this.onVisibleTabsChanged();
  }

  aboutToDisappear(): void {
    BackCoordinator.unregister('settings');
  }

  /** 关于行版本标签 */
  private versionLabel(): string {
    return this.appVersion.length > 0 ? 'v' + this.appVersion : '';
  }

  /** 系统返回：搜索态 → 退出搜索 */
  private handleBack(): boolean {
    if (this.searchActive) {
      this.clearSearch();
      return true;
    }
    return false;
  }

  /** 判断账号是否为当前账号 */
  private isCurrent(item: CloudAccount): boolean {
    return this.account.loggedIn && AccountStore.accountId(item) === AccountStore.accountId(this.account);
  }

  /** 总空间文案：无限/不可用/格式化容量 */
  private quotaTotalLabel(item: CloudAccount): string {
    if (item.quotaTotal === -3) {
      return Strings.text($r('app.string.settings_quota_unlimited').id);
    }
    if (item.quotaTotal <= 0) {
      return Strings.text($r('app.string.settings_quota_unavailable').id);
    }
    return formatBytes(item.quotaTotal);
  }

  /** 配额搜索文案：已使用 / 总空间 */
  private quotaLabelOf(item: CloudAccount): string {
    return Strings.text($r('app.string.settings_quota_usage').id, [formatBytes(item.quotaUsed), this.quotaTotalLabel(item)]);
  }

  /** 关键词匹配（空关键词视为匹配） */
  private matches(text: string): boolean {
    const keyword: string = this.appliedQuery.trim().toLowerCase();
    if (keyword.length === 0) {
      return true;
    }
    return text.toLowerCase().includes(keyword);
  }

  /** 搜索是否为空 */
  private queryEmpty(): boolean {
    return this.appliedQuery.trim().length === 0;
  }

  /** 过滤后的账号 */
  private filteredAccounts(): CloudAccount[] {
    const keyword: string = this.appliedQuery.trim().toLowerCase();
    if (keyword.length === 0) {
      return this.accounts;
    }
    return this.accounts.filter((item: CloudAccount): boolean => {
      const text: string = `${item.displayName} ${item.loginName} ${item.serverUrl} ` +
        `${this.quotaLabelOf(item)}`.toLowerCase();
      return text.includes(keyword);
    });
  }

  /** 当前账号 id；游客态为空串 */
  private currentAccountId(): string {
    return this.account.loggedIn ? AccountStore.accountId(this.account) : '';
  }

  /** 已退出账号：非当前账号 */
  private savedAccounts(): CloudAccount[] {
    const result: CloudAccount[] = [];
    const currentId: string = this.currentAccountId();
    for (let index = 0; index < this.accounts.length; index++) {
      if (AccountStore.accountId(this.accounts[index]) !== currentId) {
        result.push(this.accounts[index]);
      }
    }
    return result;
  }

  /** 账号分区是否显示 */
  private showAccountsSection(): boolean {
    return this.queryEmpty() || this.filteredAccounts().length > 0 ||
      this.matches(Strings.text($r('app.string.settings_kw_accounts').id)) ||
      (!this.account.loggedIn && this.matches(Strings.text($r('app.string.settings_kw_guest').id)));
  }

  /** 导航栏分区是否显示：跟随应用设置，游客也可调整 */
  private showTabsSection(): boolean {
    return this.queryEmpty() ||
      this.matches(Strings.text($r('app.string.settings_kw_nav').id));
  }

  /** 备份分区是否显示：仅当前账号 */
  private showBackupSection(): boolean {
    return this.account.loggedIn &&
      (this.queryEmpty() ||
        this.matches(Strings.text($r('app.string.settings_kw_backup').id)));
  }

  /** 应用设置分区是否显示：父分区关键词或任一子分区关键词命中均显示，避免子项被门控屏蔽 */
  private showAppSettingsSection(): boolean {
    return this.queryEmpty() ||
      this.matches(Strings.text($r('app.string.settings_kw_app').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_appearance').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_language').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_awake').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_nav').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_privacy').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_diagnostics').id)) ||
      this.matches(Strings.text($r('app.string.settings_kw_about').id));
  }

  /** 隐私与安全分区是否显示 */
  private showPrivacySection(): boolean {
    return this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_privacy').id));
  }

  /** 颜色模式卡片是否显示 */
  private showAppearanceSection(): boolean {
    return this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_appearance').id));
  }

  /** 语言卡片是否显示 */
  private showLanguageSection(): boolean {
    return this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_language').id));
  }

  /** 屏幕常亮卡片是否显示 */
  private showKeepScreenSection(): boolean {
    return this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_awake').id));
  }

  /** 诊断分区是否显示 */
  private showDiagnosticsSection(): boolean {
    return this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_diagnostics').id));
  }

  /** 关于分区是否显示 */
  private showAboutSection(): boolean {
    return this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_about').id));
  }

  /** 搜索是否无结果 */
  private searchEmpty(): boolean {
    if (this.queryEmpty()) {
      return false;
    }
    return !this.showAccountsSection() && !this.showTabsSection() &&
      !this.showBackupSection() && !this.showAppSettingsSection();
  }

  /** 进入搜索态 */
  private beginSearch(): void {
    this.clearSearch();
    this.searchActive = true;
  }

  /** 清空搜索状态 */
  private clearSearch(): void {
    this.query = '';
    this.appliedQuery = '';
    this.searchActive = false;
    this.searchSubmitted = false;
  }

  /** 输入变化：立即过滤设置 */
  private onSearchInputChanged(): void {
    const term: string = this.query.trim();
    this.appliedQuery = term;
    this.searchSubmitted = term.length > 0;
  }

  /** 键盘搜索 */
  private submitSearch(): void {
    this.onSearchInputChanged();
  }

  /** 主题模式当前值 */
  private themeLabel(): ResourceStr {
    if (this.appearanceMode === AppearanceMode.Light) {
      return $r('app.string.option_theme_light');
    }
    if (this.appearanceMode === AppearanceMode.Dark) {
      return $r('app.string.option_theme_dark');
    }
    return $r('app.string.common_follow_system');
  }

  /** 语言当前值 */
  private languageLabel(): ResourceStr {
    if (this.appLanguage === AppLanguage.Chinese) {
      return $r('app.string.language_chinese');
    }
    if (this.appLanguage === AppLanguage.English) {
      return $r('app.string.language_english');
    }
    return $r('app.string.common_follow_system');
  }

  /** 屏幕常亮当前值 */
  private awakeLabel(): ResourceStr {
    if (this.screenMode === AwakeMode.On) {
      return $r('app.string.option_awake_on');
    }
    if (this.screenMode === AwakeMode.Charging) {
      return $r('app.string.option_awake_charging');
    }
    return $r('app.string.common_follow_system');
  }

  /** 当前启用的页签摘要 */
  private tabSummary(): string {
    const names: string[] = [];
    for (let index = 0; index < NAVIGATION_TAB_OPTIONS.length; index++) {
      const option: NavigationTabOption = NAVIGATION_TAB_OPTIONS[index];
      if (isNavigationTabOn(this.visibleTabs, option.index)) {
        const label: ResourceStr = option.label;
        names.push(typeof label === 'string' ? label : Strings.text(label.id));
      }
    }
    return names.length > 0
      ? names.join(Strings.text($r('app.string.common_list_separator').id))
      : Strings.text($r('app.string.nav_tabs_only').id);
  }

  /** 点击账号卡片：打开账号详情路由 */
  private openAccount(item: CloudAccount): void {
    this.clearSearch();
    this.onOpenAccountDetail(AccountStore.accountId(item));
  }

  @Builder
  /** 设置页操作：仅搜索 */
  HeaderActions() {
    AppIconButton({
      icon: $r('sys.symbol.magnifyingglass'),
      label: $r('app.string.a11y_search'),
      buttonSize: 40,
      iconSize: AppType.titleMd,
      onTap: (): void => {
        this.beginSearch();
      }
    })
  }

  @Builder
  /** 设置标题栏 */
  HeaderBar() {
    Stack({ alignContent: Alignment.TopEnd }) {
      TabHeader({
        title: Strings.text($r('app.string.settings_title').id),
        subtitle: Strings.text($r('app.string.settings_subtitle').id),
        topInset: this.topInset,
        trailingWidth: tabHeaderActionsWidth(1)
      })
      Row({ space: 8 }) {
        this.HeaderActions()
      }
      .padding({ right: 16, top: this.topInset + 8 })
    }
    .width('100%')
  }

  @Builder
  /** 分区小标题，可附带归属范围 */
  SectionLabel(text: ResourceStr, scope: ResourceStr = '') {
    Row({ space: 8 }) {
      Text(text)
        .fontSize(AppType.captionLg)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary)
        .layoutWeight(1)
      if (this.hasText(scope)) {
        Text(scope)
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .borderRadius(7)
          .backgroundColor(AppTheme.inputBackground)
      }
    }
    .width('100%')
    .padding({ left: 6, right: 6, top: 10, bottom: 4 })
  }

  /** ResourceStr 是否有内容 */
  private hasText(value: ResourceStr): boolean {
    return typeof value === 'string' ? value.length > 0 : true;
  }

  @Builder
  /** 语言设置行：值直接读取 appLanguage，切换语言后立即刷新 */
  LanguageRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.textformat'))
          .fontSize(AppType.headline)
          .fontColor([AppTheme.accent])
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text($r('app.string.settings_language'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.settings_language_hint'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(this.languageLabel())
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 0, color: AppTheme.strokeSoft })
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
    .onClick(() => {
      this.onOpenLanguage();
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onOpenLanguage();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 主题模式行：值直接读取 appearanceMode，切换后立即刷新 */
  ThemeRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.circle_lefthalf_inset_filled'))
          .fontSize(AppType.headline)
          .fontColor([AppTheme.accent])
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text($r('app.string.settings_theme'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.settings_theme_sub'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(this.themeLabel())
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 0, color: AppTheme.strokeSoft })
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
    .onClick(() => {
      this.onOpenTheme();
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onOpenTheme();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 屏幕常亮行：值直接读取 screenMode，切换后立即刷新 */
  AwakeRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.hourglass'))
          .fontSize(AppType.headline)
          .fontColor([AppTheme.accent])
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text($r('app.string.settings_awake'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.settings_awake_sub'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(this.awakeLabel())
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 0, color: AppTheme.strokeSoft })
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
    .onClick(() => {
      this.onOpenKeepScreen();
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onOpenKeepScreen();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 通用设置行 */
  SettingRow(icon: Resource, title: ResourceStr, subtitle: ResourceStr, value: ResourceStr,
    danger: boolean, action: () => void, imageIcon: boolean = false) {
    Row({ space: 12 }) {
      Stack() {
        if (imageIcon) {
          Image(icon)
            .width(18)
            .height(18)
            .objectFit(ImageFit.Contain)
            .fillColor(danger ? AppTheme.danger : AppTheme.accent)
        } else {
          SymbolGlyph(icon)
            .fontSize(AppType.headline)
            .fontColor([danger ? AppTheme.danger : AppTheme.accent])
        }
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(danger ? 'rgba(217, 83, 79, 0.10)' : AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text(title)
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(danger ? AppTheme.danger : AppTheme.textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.hasText(subtitle)) {
          Text(subtitle)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.hasText(value)) {
        Text(value)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .maxLines(1)
      }
      if (!danger) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(AppType.iconChevron)
          .fontColor([AppTheme.textTertiary])
      }
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 0, color: AppTheme.strokeSoft })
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
    .onClick(action)
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        action();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 账号卡片 */
  AccountRow(item: CloudAccount) {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        AvatarBubble({
          account: item,
          user: accountUserId(item),
          label: accountUserId(item),
          avatarSize: 40,
          avatarRadius: 14
        })

        Column({ space: 2 }) {
          Text(item.displayName.length > 0 ? item.displayName : item.loginName)
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.isCurrent(item) ? item.loginName
            : `${item.loginName} · ${prettyHost(item.serverUrl)}`)
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (item.needsReauth) {
          Text($r('app.string.settings_need_login'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.danger)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor('rgba(217, 83, 79, 0.10)')
        } else if (this.isCurrent(item)) {
          Text($r('app.string.settings_current'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.accent)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(AppTheme.accentSoft)
        } else {
          Text($r('app.string.settings_signed_out'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textSecondary)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(8)
            .backgroundColor(AppTheme.inputBackground)
        }

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(AppType.iconChevron)
          .fontColor([AppTheme.textTertiary])
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(18)
    .backgroundColor(AppTheme.surfaceCard)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onClick(() => {
      this.openAccount(item);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.openAccount(item);
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 导航栏单一入口行（摘要使用独立状态，页签变化后立即刷新） */
  NavigationEntryRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.satellite_map'))
          .fontSize(AppType.headline)
          .fontColor([AppTheme.accent])
      }
      .width(40)
      .height(40)
      .borderRadius(14)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text($r('app.string.settings_nav'))
          .fontSize(AppType.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.navSummaryText)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(AppType.iconChevron)
        .fontColor([AppTheme.textTertiary])
    }
    .width('100%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 0, color: AppTheme.strokeSoft })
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
    .onClick(() => {
      this.onOpenNavigation();
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.onOpenNavigation();
        return true;
      }
      return false;
    })
  }


  @Builder
  /** 设置主页内容 */
  MyContent() {
    List({ space: 2 }) {
      if (this.showAccountsSection()) {
        ListItem() {
          this.SectionLabel($r('app.string.settings_accounts'))
        }
        if (this.account.loggedIn) {
          ListItem() {
            this.AccountRow(this.account)
          }
        }
        if (!this.account.loggedIn && (this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_guest').id)))) {
          ListItem() {
            Text($r('app.string.settings_guest_hint'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
              .width('100%')
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          }
        }
        if (this.savedAccounts().length > 0 &&
          (this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_saved').id)))) {
          ListItem() {
            this.SettingRow($r('sys.symbol.person_2'), $r('app.string.settings_saved_accounts'),
              $r('app.string.settings_saved_accounts_hint'), '', false, () => {
                this.onOpenAccounts();
              })
          }
        }
        if (this.queryEmpty() || this.matches(Strings.text($r('app.string.settings_kw_add').id))) {
          ListItem() {
            this.SettingRow($r('sys.symbol.person_badge_plus'), $r('app.string.settings_add_account'),
              $r('app.string.settings_add_account_sub'), '', false, () => {
                this.onAddAccount();
              })
          }
        }
      }

      if (this.showBackupSection()) {
        ListItem() {
          this.SectionLabel($r('app.string.settings_backup'), $r('app.string.settings_scope_account'))
        }
        ListItem() {
          this.SettingRow($r('sys.symbol.person_3'), $r('app.string.settings_contact_backup'),
            $r('app.string.settings_contact_backup_sub'), '', false, () => {
              this.onOpenContactBackup();
            })
        }
        ListItem() {
          this.SettingRow($r('sys.symbol.picture'), $r('app.string.settings_photo_backup'),
            $r('app.string.settings_photo_backup_sub'), '', false, () => {
              this.onOpenPhotoBackup();
            })
        }
        ListItem() {
          this.SettingRow($r('sys.symbol.folder'), $r('app.string.settings_file_backup'),
            $r('app.string.settings_file_backup_sub'), '', false, () => {
              this.onOpenFileBackup();
            })
        }
      }

      if (this.showAppSettingsSection()) {
        ListItem() {
          this.SectionLabel($r('app.string.settings_app'), $r('app.string.settings_scope_device'))
        }
        if (this.showLanguageSection()) {
          ListItem() {
            this.LanguageRow()
          }
        }
        if (this.showAppearanceSection()) {
          ListItem() {
            this.ThemeRow()
          }
        }
        if (this.showKeepScreenSection()) {
          ListItem() {
            this.AwakeRow()
          }
        }
        if (this.showPrivacySection()) {
          ListItem() {
            AppLockSection({
              mode: 'master',
              onOpenDetail: (): void => {
                this.onOpenAppLock();
              }
            })
          }
        }
        if (this.showTabsSection()) {
          ListItem() {
            this.NavigationEntryRow()
          }
        }
        if (this.showDiagnosticsSection()) {
          ListItem() {
            this.SettingRow($r('app.media.ic_questionnaire'), $r('app.string.settings_diagnostics'),
              $r('app.string.settings_diagnostics_sub'), '', false, () => {
                this.onOpenDiagnostics();
              }, true)
          }
        }
        if (this.showAboutSection()) {
          ListItem() {
            this.SettingRow($r('sys.symbol.info_circle'), $r('app.string.settings_about'),
              $r('app.string.settings_about_sub'), this.versionLabel(), false, () => {
                this.onOpenAbout();
              })
          }
        }
      }

      if (this.searchEmpty()) {
        ListItem() {
          Column() {
            EmptyState({
              title: $r('app.string.empty_search_settings'),
              subtitle: $r('app.string.empty_search_hint'),
              useSymbol: true
            })
          }
          .width('100%')
          .height(300)
          .justifyContent(FlexAlign.Center)
        }
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 6, bottom: 24 })
    .contentEndOffset(this.bottomInset + 120)
    .scrollBar(scrollBarState(this.windowWidth))
    .edgeEffect(EdgeEffect.Spring)
    .visibility(this.languageRevision < 0 ? Visibility.None : Visibility.Visible)
    .layoutWeight(1)
    .width('100%')
  }

  build() {
    Column() {
      if (this.searchActive) {
        SearchTitleBar({
          query: $query,
          inputId: 'settings_search_input',
          placeholder: Strings.text($r('app.string.settings_search').id),
          onCancel: (): void => {
            this.clearSearch();
          },
          onSubmit: (): void => {
            this.submitSearch();
          },
          onQueryChanged: (): void => {
            this.onSearchInputChanged();
          }
        })
      } else {
        this.HeaderBar()
      }
      if (this.searchActive && !this.searchSubmitted) {
        Blank()
          .width('100%')
          .layoutWeight(1)
      } else {
        this.MyContent()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBackground)
    .id('settings-root')
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onKeyEvent((event: KeyEvent) => this.handleSettingsKey(event))
  }
}

