import { AppTheme } from '../common/Theme';
import { Strings } from '../common/Strings';
import { isCompactWidth, useRail, maxContentWidthOf, settingsContentWidthOf, sidebarWidthOf, setHandCursor } from '../common/UiLayout';
import { PageMotion } from '../common/Motion';
import { isActivateKey, ctrlDigit } from '../common/Interaction';
import { BackCoordinator } from '../common/BackCoordinator';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import { AccountStore } from '../service/AccountStore';
import { ActivityView } from './ActivityView';
import { AlbumsView } from './AlbumsView';
import { FilesView } from './FilesView';
import { MediaView } from './MediaView';
import { SettingsView } from './SettingsView';
import { EmptyState } from './components/CommonViews';
import { PreviewLauncher } from './components/preview/PreviewLauncher';
import { common } from '@kit.AbilityKit';

/** 系统符号统一缩放：星标/媒体/动态/设置使用同一字号，避免逐项微调导致大小不一 */
const TAB_SYMBOL_SCALE: number = 0.95;
/** 相册 picture_2_fill 自带较大内边距，略放大以对齐其它符号的视觉外廓 */
const TAB_ALBUM_SCALE: number = 1.03;
/** Nextcloud 文件夹为宽扁图形（约 1.25:1），按视觉高度补偿 */
const TAB_IMAGE_SCALE: number = 0.96;

/** 计算单个 Tab 图标的渲染缩放：图片图标单独处理，相册符号补偿，其余符号统一 */
function tabIconScale(itemIndex: number, iconIsImage: boolean): number {
  if (iconIsImage) {
    return TAB_IMAGE_SCALE;
  }
  return itemIndex === 3 ? TAB_ALBUM_SCALE : TAB_SYMBOL_SCALE;
}

@Component
/** 底部 Tab 单项：图标 + 文字，选中时显示覆盖两者的透明圆形背景 */
struct BottomTabItem {
  @Prop selected: boolean = false;
  @Prop itemHeight: number = 54;
  @Prop iconSize: number = 22;
  @Prop labelSize: number = 10;
  label: ResourceStr = '';
  icon: Resource = $r('sys.symbol.folder_fill');
  /** 是否使用图片资源渲染图标（Nextcloud 自定义文件夹图标） */
  iconIsImage: boolean = false;
  itemIndex: number = 0;
  onPick: (index: number) => void = () => {};
  @State focused: boolean = false;
  @State hovered: boolean = false;

  /** 导航项文字（资源转字符串，用于无障碍） */
  private labelText(): string {
    return typeof this.label === 'string' ? this.label : Strings.text(this.label.id);
  }

  /** 渲染单个底部导航项：仅通过图标与文字颜色区分选中态 */
  build() {
    Column({ space: 2 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.iconIsImage) {
          Image(this.icon)
            .width(this.iconSize * tabIconScale(this.itemIndex, true))
            .height(this.iconSize * tabIconScale(this.itemIndex, true))
            .objectFit(ImageFit.Contain)
            .fillColor(this.selected ? AppTheme.accent : AppTheme.textSecondary)
        } else {
          SymbolGlyph(this.icon)
            .fontSize(this.iconSize * tabIconScale(this.itemIndex, false))
            .fontColor([this.selected ? AppTheme.accent : AppTheme.textSecondary])
        }
      }
      .width(this.iconSize)
      .height(this.iconSize)
      Text(this.label)
        .fontSize(this.labelSize)
        .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.selected ? AppTheme.accent : AppTheme.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .height(this.itemHeight)
    .justifyContent(FlexAlign.Center)
    .borderRadius(14)
    .backgroundColor(this.hovered && !this.selected ? AppTheme.surfaceAlt : Color.Transparent)
    .border({ width: 2, color: this.focused ? AppTheme.accent : Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .accessibilityText(this.labelText())
    .accessibilityLevel('yes')
    .accessibilityDescription(this.selected
      ? Strings.text($r('app.string.common_selected_state').id) : '')
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
      setHandCursor(isHover);
    })
    .onFocus(() => {
      this.focused = true;
    })
    .onBlur(() => {
      this.focused = false;
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.onPick(this.itemIndex);
        return true;
      }
      return false;
    })
    .onClick(() => this.onPick(this.itemIndex))
  }
}

@Component
/** 宽屏侧边导航项 */
struct RailTabItem {
  @Prop selected: boolean = false;
  label: ResourceStr = '';
  icon: Resource = $r('sys.symbol.folder_fill');
  @Prop iconSize: number = 24;
  @Prop itemHeight: number = 58;
  @Prop labelSize: number = 10;
  /** 是否使用图片资源渲染图标（Nextcloud 自定义文件夹图标） */
  iconIsImage: boolean = false;
  itemIndex: number = 0;
  onPick: (index: number) => void = () => {};
  @State focused: boolean = false;
  @State hovered: boolean = false;

  /** 导航项文字（资源转字符串，用于无障碍） */
  private labelText(): string {
    return typeof this.label === 'string' ? this.label : Strings.text(this.label.id);
  }

  /** 渲染单个侧边导航项：图标与文字左右并排 */
  build() {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.iconIsImage) {
          Image(this.icon)
            .width(this.iconSize * tabIconScale(this.itemIndex, true))
            .height(this.iconSize * tabIconScale(this.itemIndex, true))
            .objectFit(ImageFit.Contain)
            .fillColor(this.selected ? AppTheme.accent : AppTheme.textSecondary)
        } else {
          SymbolGlyph(this.icon)
            .fontSize(this.iconSize * tabIconScale(this.itemIndex, false))
            .fontColor([this.selected ? AppTheme.accent : AppTheme.textSecondary])
        }
      }
      .width(this.iconSize)
      .height(this.iconSize)
      Text(this.label)
        .fontSize(this.labelSize)
        .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.selected ? AppTheme.accent : AppTheme.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(this.itemHeight)
    .padding({ left: 14, right: 12 })
    .justifyContent(FlexAlign.Start)
    .borderRadius(14)
    .backgroundColor(this.selected ? AppTheme.accentSoft
      : (this.hovered ? AppTheme.surfaceAlt : Color.Transparent))
    .border({ width: 2, color: this.focused ? AppTheme.accent : Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .accessibilityText(this.labelText())
    .accessibilityLevel('yes')
    .accessibilityDescription(this.selected
      ? Strings.text($r('app.string.common_selected_state').id) : '')
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
      setHandCursor(isHover);
    })
    .onFocus(() => {
      this.focused = true;
    })
    .onBlur(() => {
      this.focused = false;
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.onPick(this.itemIndex);
        return true;
      }
      return false;
    })
    .onClick(() => this.onPick(this.itemIndex))
  }
}

@Component
/** 主界面布局容器 */
export struct MainView {
  @Prop @Watch('onAccountChanged') account: CloudAccount = createEmptyAccount();
  @Prop accounts: CloudAccount[] = [];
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
  onRequestLogin: () => void = () => {};
  /* ---------- 全局安全区、窗口宽度与 Tab 配置 ---------- */
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('leftSafeArea') leftSafeArea: number = 0;
  @StorageProp('rightSafeArea') rightSafeArea: number = 0;
  @StorageProp('windowWidth') @Watch('onWindowWidthChanged') windowWidth: number = 360;
  @StorageProp('windowHeight') windowHeight: number = 800;
  @StorageProp('visibleTabs') @Watch('onVisibleTabsChanged') visibleTabs: string = '0,1,2';
  @State activeTab: number = 0;
  @State browseMode: string = 'files';
  @State modalOpen: boolean = false;
  private railScroller: Scroller = new Scroller();
  private railScrollTimer: number = -1;
  /** 上次账号 id，用于忽略同账号的配额/健康刷新 */
  private lastAccountId: string = '';

  /** 初始化：识别设备类型并恢复 Tab 配置 */
  aboutToAppear(): void {
    this.lastAccountId = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    BackCoordinator.register('main', (): boolean => this.handleBack());
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AccountStore.loadAppTabs(host, this.account.visibleTabs).then((tabs: string): void => {
        this.visibleTabs = tabs;
        AppStorage.setOrCreate<string>('visibleTabs', tabs);
      }).catch((): void => {});
    }
    this.scheduleRailScroll();
  }

  aboutToDisappear(): void {
    BackCoordinator.unregister('main');
    this.clearRailScrollTimer();
  }

  /** 账号切换后保留当前 Tab，由各视图自行按新账号重载；仅退出依赖旧账号的子浏览模式 */
  onAccountChanged(): void {
    const id: string = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      return;
    }
    this.lastAccountId = id;
    PreviewLauncher.requestClose();
    this.modalOpen = false;
  }

  /** 页签配置变化后，若当前 Tab 被隐藏则回退到文件页 */
  onVisibleTabsChanged(): void {
    if (this.activeTab !== 5 && !this.tabVisible(this.activeTab)) {
      this.activeTab = 0;
      this.browseMode = 'files';
      this.modalOpen = false;
    }
    this.scheduleRailScroll();
  }

  /** 窗口宽度变化（旋转/分屏）后定位侧栏当前 Tab */
  private onWindowWidthChanged(): void {
    this.scheduleRailScroll();
  }

  /** 侧栏短高度紧凑模式 */
  private compactRail(): boolean {
    return this.windowHeight < 520;
  }

  /** 侧栏单项高度（横向条目） */
  private railItemHeight(): number {
    return this.compactRail() ? 40 : 46;
  }

  /** 侧栏 Tab 图标尺寸 */
  private railTabIconSize(): number {
    return this.compactRail() ? 22 : 24;
  }

  /** 侧栏 Tab 文字尺寸（横向条目） */
  private railLabelSize(): number {
    return this.compactRail() ? 13 : 14;
  }

  /** 当前 Tab 在侧栏 List 中的索引（设置也在 List 内） */
  private railIndexForTab(tab: number): number {
    let index: number = 0;
    for (let i = 0; i < tab; i++) {
      if (this.tabVisible(i)) {
        index = index + 1;
      }
    }
    return index;
  }

  /** 延迟滚动到当前 Tab，等待侧栏 List 完成布局 */
  private scheduleRailScroll(): void {
    this.clearRailScrollTimer();
    if (!this.isWide()) {
      return;
    }
    this.railScrollTimer = setTimeout(() => {
      this.railScrollTimer = -1;
      const index: number = this.railIndexForTab(this.activeTab);
      if (index >= 0) {
        try {
          this.railScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
        } catch (error) {
          // List 尚未布局完成时忽略
        }
      }
    }, 120);
  }

  /** 清理侧栏滚动定时器 */
  private clearRailScrollTimer(): void {
    if (this.railScrollTimer >= 0) {
      clearTimeout(this.railScrollTimer);
      this.railScrollTimer = -1;
    }
  }

  /** 系统返回：其他 Tab 或浏览模式回文件根目录 */
  private handleBack(): boolean {
    if (this.activeTab !== 0 || this.browseMode !== 'files') {
      this.activeTab = 0;
      this.browseMode = 'files';
      this.modalOpen = false;
      return true;
    }
    return false;
  }

  /** 退出文件页二级模式 */
  private exitBrowseMode(): void {
    this.browseMode = 'files';
    this.modalOpen = false;
  }

  /** 判断某个 Tab 是否被用户启用 */
  private tabVisible(index: number): boolean {
    const parts: string[] = this.visibleTabs.split(',');
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].trim() === `${index}`) {
        return true;
      }
    }
    return false;
  }

  /** 是否使用更宽松的导航尺寸：只按窗口宽度判断，避免分屏误判 */
  private relaxedTabs(): boolean {
    return !isCompactWidth(this.windowWidth);
  }

  /** 导航栏最大宽度（宽度驱动，不再按设备类型区分） */
  private tabMaxWidth(): number {
    return isCompactWidth(this.windowWidth) ? 400 : 560;
  }

  /** 导航栏左右留白（Tab 较多时自动收紧） */
  private tabSideMargin(): number {
    if (this.visibleTabCount() >= 6) {
      return this.relaxedTabs() ? 24 : 12;
    }
    return this.relaxedTabs() ? 28 : 30;
  }

  /** 当前显示的 Tab 数量（含固定的文件与“设置”） */
  private visibleTabCount(): number {
    let count: number = 2;
    for (let index = 1; index <= 4; index++) {
      if (this.tabVisible(index)) {
        count = count + 1;
      }
    }
    return count;
  }

  /** 单个 Tab 的期望宽度 */
  private tabBarItemWidth(): number {
    return this.relaxedTabs() ? 88 : 70;
  }

  /** 根据 Tab 数量与窗口宽度计算导航栏宽度 */
  private tabBarWidth(): number {
    const desired: number = this.visibleTabCount() * this.tabBarItemWidth() + 16;
    const safeWidth: number = Math.max(0, this.windowWidth - this.leftSafeArea - this.rightSafeArea);
    const available: number = Math.max(Math.min(160, safeWidth), safeWidth - this.tabSideMargin() * 2);
    const capped: number = available < this.tabMaxWidth() ? available : this.tabMaxWidth();
    const aimed: number = desired < capped ? desired : capped;
    // 最终宽度不超过安全可用宽度，避免极窄窗口下圆角胶囊溢出
    return Math.min(aimed, safeWidth);
  }

  /** 导航栏圆角 */
  /** 导航栏圆角：取整体高度的一半，形成标准胶囊形（左右半圆） */
  private tabRadius(): number {
    // 上下内边距各 5vp，整体高度 = 单项高度 + 10vp
    return (this.tabItemHeight() + 10) / 2;
  }

  /** Tab 单项高度 */
  private tabItemHeight(): number {
    return this.relaxedTabs() ? 56 : 50;
  }

  /** Tab 图标尺寸：按每个 Tab 实际槽宽自适应 */
  private tabIconSize(): number {
    const slot: number = this.tabBarWidth() / this.visibleTabCount();
    if (slot < 52) {
      return 22;
    }
    if (slot < 66) {
      return 24;
    }
    return 26;
  }

  /** Tab 文字尺寸 */
  private tabLabelSize(): number {
    return this.relaxedTabs() ? 11 : 10;
  }

  /** 是否宽屏：>=720vp 使用图标侧栏 */
  private isWide(): boolean {
    return useRail(this.windowWidth);
  }

  /** 内容列最大宽度：2in1 超宽时居中限宽，设置页收得更窄以提升可读性 */
  private contentMaxWidth(): number {
    return this.activeTab === 5 ? settingsContentWidthOf(this.windowWidth)
      : maxContentWidthOf(this.windowWidth);
  }

  /** 底部 Tab 栏实际占用的留白；宽屏侧栏或 Tab 栏隐藏（modalOpen）时为 0 */
  private tabBarReserve(): number {
    if (this.isWide() || this.modalOpen) {
      return 0;
    }
    return 76;
  }

  /** 切换 Tab：离开文件浏览时清空回收站等子模式，回到文件根目录 */
  private selectTab(index: number): void {
    PreviewLauncher.requestClose();
    this.browseMode = 'files';
    this.activeTab = index;
    this.modalOpen = false;
  }

  /** 当前可见页签按显示顺序排列（含固定的文件与设置） */
  private visibleTabOrder(): number[] {
    const order: number[] = [0];
    for (let index = 1; index <= 4; index++) {
      if (this.tabVisible(index)) {
        order.push(index);
      }
    }
    order.push(5);
    return order;
  }

  /** Ctrl+数字：按可见顺序切换页签（PC 键盘） */
  private handleTabShortcut(event: KeyEvent): boolean {
    const digit: number = ctrlDigit(event);
    if (digit <= 0) {
      return false;
    }
    const order: number[] = this.visibleTabOrder();
    if (digit > order.length) {
      return false;
    }
    this.selectTab(order[digit - 1]);
    return true;
  }

  /** 底部悬浮导航栏 */
  @Builder
  TabStrip() {
    Row() {
      BottomTabItem({
        itemHeight: this.tabItemHeight(),
        iconSize: this.tabIconSize(),
        labelSize: this.tabLabelSize(),
        selected: this.activeTab === 0,
        label: $r('app.string.tab_files'),
        icon: $r('app.media.ic_tab_folder'),
        iconIsImage: true,
        itemIndex: 0,
        onPick: (index: number) => this.selectTab(index)
      })
      if (this.tabVisible(1)) {
        BottomTabItem({
          itemHeight: this.tabItemHeight(),
          iconSize: this.tabIconSize(),
          labelSize: this.tabLabelSize(),
          selected: this.activeTab === 1,
          label: $r('app.string.tab_favorites'),
          icon: $r('sys.symbol.star_fill'),
          itemIndex: 1,
          onPick: (index: number) => this.selectTab(index)
        })
      }
      if (this.tabVisible(2)) {
        BottomTabItem({
          itemHeight: this.tabItemHeight(),
          iconSize: this.tabIconSize(),
          labelSize: this.tabLabelSize(),
          selected: this.activeTab === 2,
          label: $r('app.string.tab_media'),
          icon: $r('sys.symbol.picture_fill'),
          itemIndex: 2,
          onPick: (index: number) => this.selectTab(index)
        })
      }
      if (this.tabVisible(3)) {
        BottomTabItem({
          itemHeight: this.tabItemHeight(),
          iconSize: this.tabIconSize(),
          labelSize: this.tabLabelSize(),
          selected: this.activeTab === 3,
          label: $r('app.string.tab_albums'),
          icon: $r('sys.symbol.picture_2_fill'),
          itemIndex: 3,
          onPick: (index: number) => this.selectTab(index)
        })
      }
      if (this.tabVisible(4)) {
        BottomTabItem({
          itemHeight: this.tabItemHeight(),
          iconSize: this.tabIconSize(),
          labelSize: this.tabLabelSize(),
          selected: this.activeTab === 4,
          label: $r('app.string.tab_activity'),
          icon: $r('sys.symbol.bolt_fill'),
          itemIndex: 4,
          onPick: (index: number) => this.selectTab(index)
        })
      }
      BottomTabItem({
        itemHeight: this.tabItemHeight(),
        iconSize: this.tabIconSize(),
        labelSize: this.tabLabelSize(),
        selected: this.activeTab === 5,
        label: $r('app.string.tab_settings'),
        icon: $r('sys.symbol.gearshape_fill'),
        itemIndex: 5,
        onPick: (index: number) => this.selectTab(index)
      })
    }
    .width(this.tabBarWidth())
    .padding({ left: 6, right: 6, top: 5, bottom: 5 })
    .backgroundColor(AppTheme.surface)
    .borderRadius(this.tabRadius())
    .border({ width: 1, color: AppTheme.tabBarBorder })
    .shadow({ radius: 30, color: 'rgba(0, 118, 181, 0.22)', offsetX: 0, offsetY: 14 })
    .margin({
      left: this.leftSafeArea,
      right: this.rightSafeArea,
      bottom: this.bottomSafeArea > 0 ? this.bottomSafeArea + 4 : 10
    })
    .zIndex(1)
  }

  /** 宽屏左侧导航栏：全部 Tab（含设置）一起上下滚动 */
  @Builder
  SideRail() {
    Column() {
      List({ space: this.compactRail() ? 4 : 6, scroller: this.railScroller }) {
        ListItem() {
          RailTabItem({
            itemHeight: this.railItemHeight(),
            labelSize: this.railLabelSize(),
            iconSize: this.railTabIconSize(),
            selected: this.activeTab === 0,
            label: $r('app.string.tab_files'),
            icon: $r('app.media.ic_tab_folder'),
            iconIsImage: true,
            itemIndex: 0,
            onPick: (index: number) => this.selectTab(index)
          })
        }
        if (this.tabVisible(1)) {
          ListItem() {
            RailTabItem({
              itemHeight: this.railItemHeight(),
              labelSize: this.railLabelSize(),
              iconSize: this.railTabIconSize(),
              selected: this.activeTab === 1,
              label: $r('app.string.tab_favorites'),
              icon: $r('sys.symbol.star_fill'),
              itemIndex: 1,
              onPick: (index: number) => this.selectTab(index)
            })
          }
        }
        if (this.tabVisible(2)) {
          ListItem() {
            RailTabItem({
              itemHeight: this.railItemHeight(),
              labelSize: this.railLabelSize(),
              iconSize: this.railTabIconSize(),
              selected: this.activeTab === 2,
              label: $r('app.string.tab_media'),
              icon: $r('sys.symbol.picture_fill'),
              itemIndex: 2,
              onPick: (index: number) => this.selectTab(index)
            })
          }
        }
        if (this.tabVisible(3)) {
          ListItem() {
            RailTabItem({
              itemHeight: this.railItemHeight(),
              labelSize: this.railLabelSize(),
              iconSize: this.railTabIconSize(),
              selected: this.activeTab === 3,
              label: $r('app.string.tab_albums'),
              icon: $r('sys.symbol.picture_2_fill'),
              itemIndex: 3,
              onPick: (index: number) => this.selectTab(index)
            })
          }
        }
        if (this.tabVisible(4)) {
          ListItem() {
            RailTabItem({
              itemHeight: this.railItemHeight(),
              labelSize: this.railLabelSize(),
              iconSize: this.railTabIconSize(),
              selected: this.activeTab === 4,
              label: $r('app.string.tab_activity'),
              icon: $r('sys.symbol.bolt_fill'),
              itemIndex: 4,
              onPick: (index: number) => this.selectTab(index)
            })
          }
        }
        ListItem() {
          RailTabItem({
            itemHeight: this.railItemHeight(),
            labelSize: this.railLabelSize(),
            iconSize: this.railTabIconSize(),
            selected: this.activeTab === 5,
            label: $r('app.string.tab_settings'),
            icon: $r('sys.symbol.gearshape_fill'),
            itemIndex: 5,
            onPick: (index: number) => this.selectTab(index)
          })
        }
      }
      .layoutWeight(1)
      .width('100%')
      .padding({
        left: 8,
        right: 8,
        top: this.compactRail() ? 4 : 8,
        bottom: this.compactRail() ? 4 : 8
      })
      .alignListItem(ListItemAlign.Start)
      .scrollBar(BarState.Auto)
      .scrollBarWidth(2)
      .scrollBarColor(AppTheme.strokeSoft)
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(8)
    }
    .width(sidebarWidthOf(this.windowWidth) + this.leftSafeArea)
    .height('100%')
    .padding({
      left: this.leftSafeArea,
      top: this.topSafeArea + 6,
      bottom: this.bottomSafeArea + 6
    })
  }

  /** 内容区：按当前 Tab 渲染对应页面 */
  @Builder
  ContentArea() {
    Stack() {
      if (this.activeTab === 5) {
        Column() {
          SettingsView({
            account: this.account,
            accounts: this.accounts,
            topInset: this.topSafeArea,
            bottomInset: this.bottomSafeArea + this.tabBarReserve(),
            onAddAccount: () => {
              this.onAddAccount();
            },
            onRefreshAccounts: () => {
              this.onRefreshAccounts();
            },
            onOpenAbout: () => {
              this.onOpenAbout();
            },
            onOpenAppLock: () => {
              this.onOpenAppLock();
            },
            onOpenAccounts: () => {
              this.onOpenAccounts();
            },
            onOpenAccountDetail: (id: string) => {
              this.onOpenAccountDetail(id);
            },
            onOpenNavigation: () => {
              this.onOpenNavigation();
            },
            onOpenTheme: () => {
              this.onOpenTheme();
            },
            onOpenKeepScreen: () => {
              this.onOpenKeepScreen();
            },

            onOpenLanguage: () => {
              this.onOpenLanguage();
            },
            onOpenDiagnostics: () => {
              this.onOpenDiagnostics();
            },
            onOpenPhotoBackup: () => {
              this.onOpenPhotoBackup();
            },
            onOpenContactBackup: () => {
              this.onOpenContactBackup();
            },
            onOpenFileBackup: () => {
              this.onOpenFileBackup();
            }
          })
        }
        .width('100%')
        .height('100%')
        .transition(PageMotion.page())
      } else if (!this.account.loggedIn) {
        Column() {
          EmptyState({
            title: $r('app.string.empty_not_logged_in'),
            subtitle: $r('app.string.empty_not_logged_in_hint'),
            icon: $r('app.media.ic_cloud'),
            actionText: $r('app.string.action_login_nextcloud'),
            onAction: () => this.onRequestLogin()
          })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: this.topSafeArea })
        .transition(PageMotion.page())
      } else if (this.activeTab === 0) {
        Column() {
          FilesView({
            account: this.account,
            mode: this.browseMode,
            backKey: 'files-main',
            wide: this.isWide(),
            topInset: this.topSafeArea,
            bottomInset: this.bottomSafeArea + this.tabBarReserve(),
            onModalChange: (open: boolean) => {
              this.modalOpen = open;
            },
            onExitMode: (): void => {
              this.exitBrowseMode();
            }
          })
        }
        .width('100%')
        .height('100%')
        .transition(PageMotion.page())
      } else if (this.activeTab === 1) {
        Column() {
          FilesView({
            account: this.account,
            mode: 'favorites',
            backKey: 'files-favorites',
            wide: this.isWide(),
            topInset: this.topSafeArea,
            bottomInset: this.bottomSafeArea + this.tabBarReserve(),
            onModalChange: (open: boolean) => {
              this.modalOpen = open;
            },
            onExitMode: (): void => {
              this.exitBrowseMode();
            },
          })
        }
        .width('100%')
        .height('100%')
        .transition(PageMotion.page())
      } else if (this.activeTab === 2) {
        Column() {
          MediaView({
            account: this.account,
            wide: this.isWide(),
            topInset: this.topSafeArea,
            bottomInset: this.bottomSafeArea + this.tabBarReserve(),
            onModalChange: (open: boolean) => {
              this.modalOpen = open;
            }
          })
        }
        .width('100%')
        .height('100%')
        .transition(PageMotion.page())
      } else if (this.activeTab === 3) {
        Column() {
          AlbumsView({
            account: this.account,
            wide: this.isWide(),
            topInset: this.topSafeArea,
            bottomInset: this.bottomSafeArea + this.tabBarReserve(),
            onModalChange: (open: boolean) => {
              this.modalOpen = open;
            }
          })
        }
        .width('100%')
        .height('100%')
        .transition(PageMotion.page())
      } else if (this.activeTab === 4) {
        Column() {
          ActivityView({
            account: this.account,
            wide: this.isWide(),
            topInset: this.topSafeArea,
            bottomInset: this.bottomSafeArea + this.tabBarReserve(),
            onModalChange: (open: boolean) => {
              this.modalOpen = open;
            },
          })
        }
        .width('100%')
        .height('100%')
        .transition(PageMotion.page())
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 根布局：宽屏侧栏 + 内容；手机为全屏内容叠悬浮 Tab。
   *  使用单一结构承载 ContentArea，避免宽窄切换时销毁内容子树（旋转会触发 windowWidth 变化）。 */
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Row() {
        if (this.isWide()) {
          this.SideRail()
        }
        // 内容层铺满剩余空间，底部 Tab 悬浮其上；详情弹窗自身留出与 Tab 的间距
        Column() {
          Column() {
            this.ContentArea()
          }
          .width('100%')
          .height('100%')
          .constraintSize({ maxWidth: this.contentMaxWidth() })
          .onAreaChange((oldArea: Area, newArea: Area) => {
            const width: number = Number(newArea.width);
            if (Number.isFinite(width) && width > 0) {
              AppStorage.setOrCreate<number>('contentWidth', Math.round(width));
            }
          })
        }
        .layoutWeight(1)
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({
          left: this.isWide() ? 0 : this.leftSafeArea,
          right: this.rightSafeArea
        })
      }
      .width('100%')
      .height('100%')

      if (!this.isWide() && !this.modalOpen) {
        this.TabStrip()
      }
    }
    .width('100%')
    .height('100%')
    .onKeyEvent((event: KeyEvent) => this.handleTabShortcut(event))
  }
}





















