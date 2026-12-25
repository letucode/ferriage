import { UiFeedback } from '../common/UiFeedback';
import { ErrorMapper } from '../common/ErrorMapper';
import { common } from '@kit.AbilityKit';
import { AppTheme, AppType, FileKind, fileKindIcon, fileKindOf } from '../common/Theme';
import { BackCoordinator } from '../common/BackCoordinator';
import { scrollBarState, setHandCursor } from '../common/UiLayout';
import { isActivateKey, isCtrlPressed } from '../common/Interaction';
import { OwnerFilter } from '../common/OwnerFilter';
import { LengthMetrics } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import {
  ActivityEntry,
  ActivityPreview,
  CloudAccount,
  CloudFile,
  ShareeItem,
  createEmptyAccount,
  createEmptyCloudFile
} from '../model/Models';
import { MediaFilter } from '../model/MediaFilter';
import { ActivityPage, ActivityService } from '../service/ActivityService';
import { AccountHealthService } from '../service/AccountHealthService';
import { ActivityCache, ActivityStore } from '../service/ActivityStore';
import { AccountStore } from '../service/AccountStore';
import { AvatarService } from '../service/AvatarService';
import { FileSearchService } from '../service/FileSearchService';
import { PreviewService } from '../service/PreviewService';
import { ActivityMetaRow } from './components/ActivityMetaRow';
import { CloudThumb } from './components/CloudThumb';
import { EmptyState, ErrorState, LoadingState } from './components/CommonViews';
import { AppIconButton } from './components/AppIconButton';
import { SearchTitleBar } from './components/SearchTitleBar';
import { TabHeader, tabHeaderActionsWidth } from './components/TabHeader';
import { CompactMenuHeader, BrowseMenuRow, browseIconOf } from './components/CompactMenu';
import { compactMenuWidthOf, compactMenuMaxWidth } from './components/CompactMenuMetrics';
import { MediaBrowseSheet } from './components/MediaBrowseFilters';
import { PreviewLauncher, PreviewRequest } from './components/preview/PreviewLauncher';
import {
  PreviewItem,
  makePreviewItemOf
} from './components/preview/PreviewTypes';
import { Strings } from '../common/Strings';

/** 动态列表视图 */
@Component
export struct ActivityView {
  @Prop @Watch('onAccountSwitched') account: CloudAccount = createEmptyAccount();
  @Prop wide: boolean = false;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  onModalChange: (open: boolean) => void = () => {};
  @StorageProp('windowHeight') windowHeight: number = 800;
  @StorageProp('windowWidth') windowWidth: number = 360;
  /* ---------- 动态数据、加载态与筛选 ---------- */
  @State entries: ActivityEntry[] = [];
  @State visibleEntries: ActivityEntry[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State refreshing: boolean = false;
  @State fetching: boolean = false;
  @State loadingOlder: boolean = false;
  @State hasMore: boolean = true;
  @State query: string = '';
  @State searchActive: boolean = false;
  @State searchSubmitted: boolean = false;
  @State appliedQuery: string = '';
  /* ---------- 浏览分组筛选 ---------- */
  @State activityMenuVisible: boolean = false;
  @State activityFilterSheetVisible: boolean = false;
  @State activityFilterSheetKind: string = '';
  @State activityOwnerIds: string[] = [];
  @State activityOwnerNames: string[] = [];
  @State activityDateStartMs: number = 0;
  @State activityDateEndMs: number = 0;
  @State activityDatePreset: string = 'any';
  @State activityTypeModes: string[] = [];
  /** 当前动态流：空串=全部(filter=all)；非空=该用户(filter=by) */
  @State streamUser: string = '';
  /* ---------- 媒体预览 ---------- */
  @State previewFile: CloudFile | null = null;
  @State previewVisible: boolean = false;
  @State previewItems: PreviewItem[] = [];
  @State previewStartIndex: number = 0;
  private cacheDir: string = '';
  private newestId: number = 0;
  private oldestId: number = 0;
  private generation: number = 0;
  /** 筛选/搜索空结果时自动补载更早分页，防止无列表可滚导致永远无法加载 */
  private autoFilling: boolean = false;
  /** 自动补页防抖定时器，避免搜索逐键触发多次分页请求 */
  private autoFillTimer: number = -1;
  /** 上次账号 id：用于识别同账号的资料/偏好刷新，避免误重置 */
  private lastAccountId: string = '';

  aboutToAppear(): void {
    BackCoordinator.register('activity', (): boolean => this.handleBack());
    this.lastAccountId = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      this.cacheDir = context.cacheDir;
      this.loadCache(context);
    }
    this.loadLatest(false);
    setTimeout((): void => {
      try {
        this.getUIContext().getFocusController().requestFocus('activity-root');
      } catch (error) {
        // 页面尚未挂载时忽略
      }
    }, 0);
  }

  /** PC 键盘：Ctrl+F 搜索、Esc 退出搜索 */
  private handleActivityKey(event: KeyEvent): boolean {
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

  aboutToDisappear(): void {
    BackCoordinator.unregister('activity');
    this.generation = this.generation + 1;
    if (this.autoFillTimer !== -1) {
      clearTimeout(this.autoFillTimer);
      this.autoFillTimer = -1;
    }
    this.autoFilling = false;
    AvatarService.trimMemory();
    PreviewService.trimMemory();
  }


  /** 账号切换后清空并重新加载 */
  onAccountSwitched(): void {
    const id: string = this.account.loggedIn ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      // 同账号的资料/偏好刷新：不重置视图、不重载
      return;
    }
    this.lastAccountId = id;
    this.generation = this.generation + 1;
    if (this.autoFillTimer !== -1) {
      clearTimeout(this.autoFillTimer);
      this.autoFillTimer = -1;
    }
    this.autoFilling = false;
    this.entries = [];
    this.visibleEntries = [];
    this.query = '';
    this.activityOwnerIds = [];
    this.activityOwnerNames = [];
    this.activityDateStartMs = 0;
    this.activityDateEndMs = 0;
    this.activityDatePreset = 'any';
    this.activityTypeModes = [];
    this.streamUser = '';
    this.activityFilterSheetVisible = false;
    this.activityFilterSheetKind = '';
    this.newestId = 0;
    this.oldestId = 0;
    this.hasMore = true;
    this.errorText = '';
    this.previewFile = null;
    this.previewVisible = false;
    this.previewItems = [];
    this.fetching = false;
    this.loadingOlder = false;
    this.refreshing = false;
    this.loading = false;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context !== undefined && context !== null) {
      this.cacheDir = context.cacheDir;
      this.loadCache(context);
    }
    this.loadLatest(false);
  }

  /** 读取本地缓存 */
  private loadCache(context: common.UIAbilityContext): void {
    if (this.streamUser.length > 0) {
      return;
    }
    const cache: ActivityCache = ActivityStore.load(context, this.account);
    if (cache.entries.length === 0) {
      return;
    }
    this.entries = cache.entries;
    this.newestId = cache.newestId;
    this.oldestId = cache.oldestId;
    this.applyFilter();
    this.loading = false;
  }

  /** 保存本地缓存（仅默认“全部”流持久化，避免覆盖） */
  private persist(): void {
    if (this.streamUser.length > 0) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    const cache: ActivityCache = {
      entries: this.entries,
      newestId: this.newestId,
      oldestId: this.oldestId
    };
    ActivityStore.save(context, this.account, cache);
  }

  /** 拉取最新动态 */
  private async loadLatest(showLoading: boolean): Promise<void> {
    if (this.fetching) {
      this.refreshing = false;
      return;
    }
    if (showLoading) {
      this.loading = true;
    }
    this.fetching = true;
    this.errorText = '';
    const gen: number = this.generation;
    const account: CloudAccount = this.account;
    const filter: string = this.streamUser.length > 0 ? 'by' : 'all';
    const byUser: string = this.streamUser;
    try {
      const page: ActivityPage = await ActivityService.fetch(account, 0, filter, byUser);
      if (gen !== this.generation) {
        return;
      }
      if (!page.notModified && page.items.length > 0) {
        this.mergeItems(page.items);
        this.persist();
      }
      this.hasMore = true;
    } catch (error) {
      // 切号后丢弃在途失败，避免把新账号错误标记为需要重新登录
      if (gen !== this.generation) {
        return;
      }
      hilog.error(0x0100, 'ActivityView', 'loadLatest failed: %{public}s', `${error}`);
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) {
        AccountHealthService.report(host, account, error);
      }
      if (this.entries.length === 0) {
        this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
      }
    } finally {
      if (gen === this.generation) {
        this.fetching = false;
        this.loading = false;
        this.refreshing = false;
        // mergeItems 内 applyFilter 早于 hasMore=true，这里补一次自动补页判断
        this.tryAutoFill();
      }
    }
  }

  /** 拉取更早动态 */
  private async loadOlder(): Promise<void> {
    if (!this.hasMore || this.loadingOlder || this.fetching || this.oldestId <= 0) {
      return;
    }
    this.loadingOlder = true;
    const gen: number = this.generation;
    const before: number = this.entries.length;
    const filter: string = this.streamUser.length > 0 ? 'by' : 'all';
    const byUser: string = this.streamUser;
    try {
      const page: ActivityPage = await ActivityService.fetch(this.account, this.oldestId, filter, byUser);
      if (gen !== this.generation) {
        return;
      }
      if (page.items.length === 0) {
        this.hasMore = false;
      } else {
        this.mergeItems(page.items);
        if (this.entries.length === before) {
          this.hasMore = false;
        }
        this.persist();
      }
    } catch (error) {
      // 保留 hasMore，允许用户再次触底重试
    } finally {
      if (gen === this.generation) {
        this.loadingOlder = false;
      }
    }
  }

  /** 合并动态并按时间倒序 */
  private mergeItems(incoming: ActivityEntry[]): void {
    for (let index = 0; index < incoming.length; index++) {
      const item: ActivityEntry = incoming[index];
      let found: boolean = false;
      for (let current = 0; current < this.entries.length; current++) {
        if (this.entries[current].id === item.id) {
          this.entries[current] = item;
          found = true;
          break;
        }
      }
      if (!found) {
        this.entries.push(item);
      }
    }
    this.entries.sort((left: ActivityEntry, right: ActivityEntry): number => right.timeMs - left.timeMs);
    this.newestId = this.numericId(this.entries[0].id);
    this.oldestId = this.numericId(this.entries[this.entries.length - 1].id);
    this.applyFilter();
  }

  /** 字符串 id 转数字 */
  private numericId(value: string): number {
    const parsed: number = Number(value);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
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
    this.applyFilter();
  }

  /** 输入变化：立即过滤动态 */
  private onSearchInputChanged(): void {
    const term: string = this.query.trim();
    this.appliedQuery = term;
    this.searchSubmitted = term.length > 0;
    this.applyFilter();
  }

  /** 键盘搜索 */
  private submitSearch(): void {
    this.onSearchInputChanged();
  }

  /** 按关键字与浏览分组条件过滤 */
  private applyFilter(): void {
    const key: string = this.appliedQuery.trim().toLowerCase();
    const filtered: ActivityEntry[] = [];
    for (let index = 0; index < this.entries.length; index++) {
      const entry: ActivityEntry = this.entries[index];
      if (key.length > 0) {
        const text: string = `${entry.subject} ${entry.objectName} ${entry.message} ${entry.user}`.toLowerCase();
        if (text.indexOf(key) < 0) {
          continue;
        }
      }
      if (!this.matchesActivityOwner(entry)) {
        continue;
      }
      if (!this.matchesActivityDate(entry)) {
        continue;
      }
      if (!this.matchesActivityType(entry)) {
        continue;
      }
      filtered.push(entry);
    }
    this.visibleEntries = filtered;
    this.tryAutoFill();
  }

  /** 筛选/搜索空结果且仍有更早分页时，自动补载，避免空态无列表可滚动导致无法加载 */
  private tryAutoFill(): void {
    if (this.autoFilling) {
      return;
    }
    if (this.visibleEntries.length > 0) {
      return;
    }
    if (!this.hasMore || this.loadingOlder || this.fetching || this.oldestId <= 0) {
      return;
    }
    if (!this.hasActiveActivityFilter() && !this.searchSubmitted) {
      return;
    }
    this.scheduleAutoFill();
  }

  /** 防抖调度自动补页 */
  private scheduleAutoFill(): void {
    if (this.autoFillTimer !== -1) {
      clearTimeout(this.autoFillTimer);
    }
    this.autoFillTimer = setTimeout(() => {
      this.autoFillTimer = -1;
      this.autoFillForFilter();
    }, 300);
  }

  /** 自动补载循环（最多 5 页，防重入并在无进展时停止） */
  private async autoFillForFilter(): Promise<void> {
    if (this.autoFilling) {
      return;
    }
    this.autoFilling = true;
    let attempts: number = 0;
    while (attempts < 5 && this.visibleEntries.length === 0 && this.hasMore &&
      !this.loadingOlder && !this.fetching && this.oldestId > 0 &&
      (this.hasActiveActivityFilter() || this.searchSubmitted)) {
      attempts = attempts + 1;
      const before: number = this.oldestId;
      await this.loadOlder();
      if (this.oldestId === before) {
        break;
      }
    }
    this.autoFilling = false;
  }

  /** 清空浏览分组全部筛选并即时刷新 */
  private clearActivityFilters(): void {
    this.activityOwnerIds = [];
    this.activityOwnerNames = [];
    this.activityDateStartMs = 0;
    this.activityDateEndMs = 0;
    this.activityDatePreset = 'any';
    this.activityTypeModes = [];
    if (this.streamUser.length > 0) {
      this.switchStream('');
    } else {
      this.applyFilter();
    }
  }

  /** 动态类型归类：favorite / share / change / other */
  private activityKind(entry: ActivityEntry): string {
    const type: string = entry.type.toLowerCase();
    if (type.indexOf('favorite') >= 0) {
      return 'favorite';
    }
    if (type.indexOf('share') >= 0) {
      return 'share';
    }
    if (type.indexOf('file_') === 0 || entry.app === 'files') {
      return 'change';
    }
    return 'other';
  }

  /** 用户标识比较：兼容大小写差异（活动接口可能返回登录名或 userId） */
  private sameActivityUser(left: string, right: string): boolean {
    return left.length > 0 && right.length > 0 &&
      left.toLowerCase() === right.toLowerCase();
  }

  /** 候选是否代表当前账号（userId/loginName/displayName 任一） */
  private isSelfActivityId(value: string): boolean {
    return this.sameActivityUser(value, OwnerFilter.userId(this.account)) ||
      this.sameActivityUser(value, this.account.loginName) ||
      this.sameActivityUser(value, OwnerFilter.userName(this.account));
  }

  /** 动态条目用户是否代表当前账号 */
  private isSelfActivityUser(value: string): boolean {
    return this.isSelfActivityId(value);
  }

  /** 动态条目是否匹配候选用户（自己兼容 id/登录名/显示名） */
  private matchesActivityUser(entryUser: string, candidate: string): boolean {
    if (this.sameActivityUser(entryUser, candidate)) {
      return true;
    }
    return this.isSelfActivityId(candidate) && this.isSelfActivityUser(entryUser);
  }

  /** 是否命中所属用户筛选（by 用户流要求条目确属该用户，避免服务器忽略 by 时展示错误数据） */
  private matchesActivityOwner(entry: ActivityEntry): boolean {
    if (this.streamUser.length > 0) {
      return this.matchesActivityUser(entry.user, this.streamUser);
    }
    if (this.activityOwnerIds.length === 0) {
      return true;
    }
    for (let index = 0; index < this.activityOwnerIds.length; index++) {
      if (this.matchesActivityUser(entry.user, this.activityOwnerIds[index])) {
        return true;
      }
    }
    return false;
  }

  /** 是否命中修改日期范围 */
  private matchesActivityDate(entry: ActivityEntry): boolean {
    if (this.activityDateStartMs > 0 && entry.timeMs < this.activityDateStartMs) {
      return false;
    }
    if (this.activityDateEndMs > 0 && entry.timeMs > this.activityDateEndMs) {
      return false;
    }
    return true;
  }

  /** 是否命中动态类型筛选（多选并集，空集合或全选=不限） */
  private matchesActivityType(entry: ActivityEntry): boolean {
    if (this.activityTypeModes.length === 0 || this.activityTypeModes.length >= 4) {
      return true;
    }
    return this.activityTypeModes.indexOf(this.activityKind(entry)) >= 0;
  }

  /** 是否启用了任一浏览分组筛选 */
  private hasActiveActivityFilter(): boolean {
    const typeActive: boolean = this.activityTypeModes.length > 0 &&
      this.activityTypeModes.length < 4;
    return this.streamUser.length > 0 || this.activityOwnerIds.length > 0 ||
      this.activityDateStartMs > 0 || this.activityDateEndMs > 0 || typeActive;
  }

  /** 是否仍可加载更早动态（空流/无游标时不显示无效入口） */
  private canLoadMoreActivity(): boolean {
    return this.hasMore && this.oldestId > 0 && this.entries.length > 0;
  }

  /** 动态中出现的所属用户候选（去重，去除空值） */
  private activityOwnerCandidates(): ShareeItem[] {
    const result: ShareeItem[] = [];
    const seen: Set<string> = new Set<string>();
    for (let index = 0; index < this.entries.length; index++) {
      const user: string = this.entries[index].user;
      if (user.length === 0 || seen.has(user)) {
        continue;
      }
      seen.add(user);
      result.push({ id: user, displayName: user, shareType: 0, kind: 'user' });
    }
    result.sort((left: ShareeItem, right: ShareeItem): number =>
      left.displayName.localeCompare(right.displayName));
    return result;
  }

  /** 单一动态类型文案 */
  private singleActivityTypeLabel(mode: string): string {
    if (mode === 'favorite') {
      return Strings.text($r('app.string.activity_type_favorite').id);
    }
    if (mode === 'change') {
      return Strings.text($r('app.string.activity_type_file_change').id);
    }
    if (mode === 'share') {
      return Strings.text($r('app.string.activity_type_share').id);
    }
    if (mode === 'other') {
      return Strings.text($r('app.string.activity_type_other').id);
    }
    return Strings.text($r('app.string.file_type_all').id);
  }

  /** 动态类型展示顺序：收藏 → 文件更改 → 分享 */
  private activityTypeOrder(mode: string): number {
    if (mode === 'favorite') {
      return 0;
    }
    if (mode === 'change') {
      return 1;
    }
    if (mode === 'share') {
      return 2;
    }
    return 3;
  }

  /** 动态类型筛选文案（空集合或全选四类显示不限；多类顿号连接） */
  private activityTypeLabel(modes: string[]): string {
    if (modes.length === 0 || modes.length >= 4) {
      return Strings.text($r('app.string.common_unlimited').id);
    }
    const sorted: string[] = modes.slice(0);
    sorted.sort((left: string, right: string): number =>
      this.activityTypeOrder(left) - this.activityTypeOrder(right));
    if (sorted.length === 1) {
      return this.singleActivityTypeLabel(sorted[0]);
    }
    const labels: string[] = [];
    for (let index = 0; index < sorted.length; index++) {
      labels.push(this.singleActivityTypeLabel(sorted[index]));
    }
    return labels.join('、');
  }

  /** 当前所属用户筛选文案 */
  private activityOwnerLabel(): string {
    return MediaFilter.ownerModesLabel(this.activityOwnerIds, this.activityOwnerNames,
      OwnerFilter.userId(this.account), OwnerFilter.userName(this.account));
  }

  /** 当前动态日期筛选文案（完整日期，未设置显示不限） */
  private activityDateLabel(): string {
    return MediaFilter.menuDateLabel(this.activityDateStartMs, this.activityDateEndMs);
  }

  /** 四点菜单宽度 */
  private activityMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.menu_browse').id),
      `${Strings.text($r('app.string.filter_owner').id)}  ${this.activityOwnerLabel()}`,
      `${Strings.text($r('app.string.activity_date').id)}  ${this.activityDateLabel()}`,
      `${Strings.text($r('app.string.activity_type_sheet_title').id)}  ${this.activityTypeLabel(this.activityTypeModes)}`
    ], 140, compactMenuMaxWidth(this.windowWidth));
  }

  /** 打开所属用户筛选面板 */
  private openActivityOwnerFilter(): void {
    this.activityMenuVisible = false;
    this.activityFilterSheetKind = 'owner';
    this.activityFilterSheetVisible = true;
    this.onModalChange(true);
  }

  /** 打开动态日期筛选面板 */
  private openActivityDateFilter(): void {
    this.activityMenuVisible = false;
    this.activityFilterSheetKind = 'date';
    this.activityFilterSheetVisible = true;
    this.onModalChange(true);
  }

  /** 打开动态类型筛选面板 */
  private openActivityTypeFilter(): void {
    this.activityMenuVisible = false;
    this.activityFilterSheetKind = 'type';
    this.activityFilterSheetVisible = true;
    this.onModalChange(true);
  }

  /** 单选所属用户：选中他人切到该用户动态流，取消/选自己回到全部 */
  private toggleActivityOwner(item: ShareeItem): void {
    const already: boolean = this.activityOwnerIds.length === 1 &&
      this.activityOwnerIds[0] === item.id;
    if (already) {
      this.activityOwnerIds = [];
      this.activityOwnerNames = [];
      this.switchStream('');
      return;
    }
    const currentId: string = OwnerFilter.userId(this.account);
    this.activityOwnerIds = [item.id];
    this.activityOwnerNames = [item.displayName];
    this.switchStream(item.id === currentId ? '' : item.id);
  }

  /** 切换动态流：空串=全部(filter=all)；非空=该用户(filter=by) */
  private switchStream(userId: string): void {
    if (this.streamUser === userId) {
      this.applyFilter();
      return;
    }
    this.streamUser = userId;
    this.generation = this.generation + 1;
    this.fetching = false;
    this.loadingOlder = false;
    this.refreshing = false;
    this.entries = [];
    this.visibleEntries = [];
    this.newestId = 0;
    this.oldestId = 0;
    this.hasMore = true;
    this.errorText = '';
    if (userId.length === 0) {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (context !== undefined && context !== null) {
        this.cacheDir = context.cacheDir;
        this.loadCache(context);
      }
    }
    this.loadLatest(this.entries.length === 0);
  }

  /** 应用修改日期范围并即时过滤 */
  private applyActivityDateFilter(startMs: number, endMs: number): void {
    this.activityDateStartMs = startMs;
    this.activityDateEndMs = endMs;
    this.applyFilter();
  }

  /** 关闭筛选面板 */
  private closeActivityFilterSheet(): void {
    this.activityFilterSheetVisible = false;
    this.onModalChange(this.previewVisible);
  }

  /** 预览 source 的文件名 */
  private previewSourceName(preview: ActivityPreview): string {
    let value: string = preview.source;
    const query: number = value.indexOf('?');
    if (query >= 0) {
      value = value.substring(0, query);
    }
    const hash: number = value.indexOf('#');
    if (hash >= 0) {
      value = value.substring(0, hash);
    }
    const slash: number = value.lastIndexOf('/');
    let name: string = slash >= 0 ? value.substring(slash + 1) : value;
    try {
      name = decodeURIComponent(name);
    } catch (error) {
      // 保留原始名称
    }
    return name.toLowerCase();
  }

  /** 预览文件类型 */
  private previewKind(preview: ActivityPreview): FileKind {
    if (preview.view === 'trashbin') {
      return FileKind.Folder;
    }
    const source: string = this.previewSourceName(preview);
    const mime: string = preview.mimeType.toLowerCase();
    if (mime.indexOf('directory') >= 0 || source.indexOf('folder') >= 0 ||
      source === 'dir.svg' || source.startsWith('dir.')) {
      return FileKind.Folder;
    }
    if (source.indexOf('pdf') >= 0) {
      return FileKind.Pdf;
    }
    if (source.indexOf('spreadsheet') >= 0 || source.indexOf('sheet') >= 0 ||
      source.indexOf('excel') >= 0 || source.indexOf('ods') >= 0) {
      return FileKind.Sheet;
    }
    if (source.indexOf('presentation') >= 0 || source.indexOf('powerpoint') >= 0 ||
      source.indexOf('slides') >= 0 || source.indexOf('odp') >= 0) {
      return FileKind.Slides;
    }
    if (source.indexOf('word') >= 0 || source.indexOf('document') >= 0 ||
      source.indexOf('odt') >= 0) {
      return FileKind.Word;
    }
    if (source.indexOf('archive') >= 0 || source.indexOf('zip') >= 0 ||
      source.indexOf('compressed') >= 0) {
      return FileKind.Archive;
    }
    if (source.indexOf('video') >= 0 || source.indexOf('movie') >= 0) {
      return FileKind.Video;
    }
    if (source.indexOf('image') >= 0 || source.indexOf('photo') >= 0) {
      return FileKind.Image;
    }
    if (source.indexOf('audio') >= 0 || source.indexOf('music') >= 0) {
      return FileKind.Audio;
    }
    if (source.indexOf('code') >= 0 || source.indexOf('source') >= 0) {
      return FileKind.Code;
    }
    if (source.indexOf('text') >= 0) {
      return FileKind.Text;
    }
    return fileKindOf('', false, preview.mimeType);
  }

  /** 预览是否为可显示缩略图的媒体 */
  private isMediaPreview(preview: ActivityPreview): boolean {
    if (preview.isMimeTypeIcon || preview.view === 'trashbin') {
      return false;
    }
    const kind: FileKind = this.previewKind(preview);
    return kind === FileKind.Image || kind === FileKind.Video;
  }

  /** 预览占位图标 */
  private previewIcon(preview: ActivityPreview): Resource {
    if (preview.view === 'trashbin') {
      return $r('app.media.ic_trash');
    }
    const kind: FileKind = this.previewKind(preview);
    if (kind === FileKind.Folder) {
      return $r('app.media.ic_folder');
    }
    if (kind === FileKind.Pdf) {
      return $r('app.media.ic_file_pdf');
    }
    if (kind === FileKind.Word) {
      return $r('app.media.ic_file_doc');
    }
    if (kind === FileKind.Sheet) {
      return $r('app.media.ic_file_sheet');
    }
    if (kind === FileKind.Slides) {
      return $r('app.media.ic_file_slides');
    }
    if (kind === FileKind.Archive) {
      return $r('app.media.ic_file_archive');
    }
    if (kind === FileKind.Video) {
      return $r('app.media.ic_file_video');
    }
    if (kind === FileKind.Image) {
      return $r('app.media.ic_file_image');
    }
    if (kind === FileKind.Audio) {
      return $r('app.media.ic_file_audio');
    }
    if (kind === FileKind.Code) {
      return $r('app.media.ic_file_code');
    }
    if (kind === FileKind.Text) {
      return $r('app.media.ic_file_text');
    }
    if (kind === FileKind.Font) {
      return $r('app.media.ic_file_font');
    }
    if (kind === FileKind.Ebook) {
      return $r('app.media.ic_file_ebook');
    }
    if (kind === FileKind.Installer) {
      return $r('app.media.ic_file_installer');
    }
    if (kind === FileKind.Design) {
      return $r('app.media.ic_file_design');
    }
    return $r('app.media.ic_file_generic');
  }

  /** 预览条缩进：与他人头像对齐 */
  private previewIndent(entry: ActivityEntry): number {
    return entry.user.length > 0 && entry.user !== this.account.userId ? 80 : 40;
  }

  /** 预览缩略图使用的 CloudFile */
  private previewCloudFile(preview: ActivityPreview): CloudFile {
    const kind: FileKind = this.previewKind(preview);
    const file: CloudFile = createEmptyCloudFile();
    file.fileId = preview.fileId;
    file.mimeType = preview.mimeType;
    if (file.mimeType.length === 0) {
      if (kind === FileKind.Video) {
        file.mimeType = 'video/mp4';
      } else if (kind === FileKind.Image) {
        file.mimeType = 'image/jpeg';
      }
    }
    const sourceName: string = this.previewSourceName(preview);
    const usableName: boolean = sourceName.length > 0 &&
      !sourceName.endsWith('.svg') && sourceName.indexOf('preview') !== 0;
    file.path = '__activity__';
    file.hrefPath = '__activity__';
    file.name = usableName
      ? sourceName
      : (kind === FileKind.Video ? 'video.mp4' : 'image.jpg');
    file.hasPreview = !preview.isMimeTypeIcon;
    return file;
  }

  /** 打开预览 */
  private async openPreview(preview: ActivityPreview): Promise<void> {
    if (preview.view === 'trashbin') {
      this.toast(Strings.text($r('app.string.activity_trash').id));
      return;
    }
    try {
      const file: CloudFile | null = await FileSearchService.findByFileId(this.account, preview.fileId);
      if (file === null) {
        this.toast(Strings.text($r('app.string.activity_cannot_locate').id));
        return;
      }
      if (file.isDir) {
        this.toast(Strings.text($r('app.string.activity_folder_in_files').id));
        return;
      }
      const mime: string = file.mimeType.toLowerCase();
      if (mime.startsWith('image/')) {
        this.openImage(file);
        return;
      }
      if (mime.startsWith('video/')) {
        await this.openVideo(file);
        return;
      }
      this.toast(Strings.text($r('app.string.activity_preview_unsupported').id));
    } catch (error) {
      this.toast(Strings.text($r('app.string.activity_preview_failed').id));
    }
  }

  /** 打开图片预览 */
  private async openImage(file: CloudFile): Promise<void> {
    this.previewFile = file;
    this.previewItems = [makePreviewItemOf(file, '', '', '')];
    this.previewStartIndex = 0;
    this.previewVisible = true;
    this.openGlobalPreview();
    this.onModalChange(true);
  }

  /** 打开视频预览 */
  private async openVideo(file: CloudFile): Promise<void> {
    this.previewFile = file;
    this.previewItems = [makePreviewItemOf(file, '', '', '')];
    this.previewStartIndex = 0;
    this.previewVisible = true;
    this.openGlobalPreview();
    this.onModalChange(true);
  }

  /** 提交到根级全局预览宿主（单文件） */
  private openGlobalPreview(): void {
    const request: PreviewRequest = new PreviewRequest();
    request.account = this.account;
    request.items = this.previewItems;
    request.startIndex = 0;
    request.onClose = (): void => {
      this.closePreview();
    };
    PreviewLauncher.open(request);
  }

  /** 关闭预览 */
  private closePreview(): void {
    this.previewFile = null;
    this.previewVisible = false;
    this.previewItems = [];
    this.previewStartIndex = 0;
    this.onModalChange(false);
  }

  /** 关闭图片预览 */
  private closeImage(): void {
    this.closePreview();
  }

  /** 关闭视频预览 */
  private closeVideo(): void {
    this.closePreview();
  }

  /** 预览关闭后同步状态 */
  private onPreviewCoverDisappear(): void {
    if (this.previewVisible) {
      this.closePreview();
    } else {
      this.onModalChange(false);
    }
  }

  /** 系统返回：筛选面板 → 预览 → 搜索 */
  private handleBack(): boolean {
    if (this.activityFilterSheetVisible) {
      this.closeActivityFilterSheet();
      return true;
    }
    if (this.previewVisible) {
      this.closePreview();
      return true;
    }
    if (this.searchActive) {
      this.clearSearch();
      return true;
    }
    return false;
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  @Builder
  /** 顶部操作：搜索 + 四点菜单 */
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
    Stack() {
      SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
        .fontSize(AppType.titleMd)
        .fontColor([AppTheme.textPrimary])
    }
    .width(40)
    .height(40)
    .borderRadius(20)
    .backgroundColor(AppTheme.surfaceAlt)
    .useEffect(true)
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .accessibilityText($r('app.string.common_more_actions'))
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.activityMenuVisible = true;
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.activityMenuVisible = true;
    })
    .bindMenu(this.activityMenuVisible, this.ActivityMenu, {
      placement: Placement.BottomRight,
      enableArrow: false,
      onDisappear: () => {
        this.activityMenuVisible = false;
      }
    })
  }

  @Builder
  /** 紧凑分组标题 */
  CompactMenuGroupHeader(label: string) {
    CompactMenuHeader({ label: label })
  }

  @Builder
  /** 紧凑菜单行内容（必须在 @Builder 体内实例化自定义组件） */
  CompactMenuItemContent(label: string, icon: Resource, color: ResourceColor, trailing: string) {
    BrowseMenuRow({
      label: label,
      icon: icon,
      checked: false,
      color: color,
      danger: false,
      trailing: trailing,
      imageIcon: false
    })
  }

  @Builder
  /** 紧凑菜单项：固定 34vp 行高，右侧显示当前取值 */
  CompactMenuItem(label: string, icon: Resource, color: ResourceColor,
    action: () => void, trailing: string) {
    MenuItem(() => {
      this.CompactMenuItemContent(label, icon, color, trailing)
    })
      .onClick(action)
  }

  @Builder
  /** 浏览分组四点菜单 */
  ActivityMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_browse').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.filter_owner').id), browseIconOf('owner'),
          AppTheme.accent, () => {
            this.openActivityOwnerFilter();
          }, this.activityOwnerLabel())
        this.CompactMenuItem(Strings.text($r('app.string.activity_date').id), browseIconOf('date'),
          AppTheme.accent, () => {
            this.openActivityDateFilter();
          }, this.activityDateLabel())
        this.CompactMenuItem(Strings.text($r('app.string.activity_type_sheet_title').id), browseIconOf('activityType'),
          AppTheme.accent, () => {
            this.openActivityTypeFilter();
          }, this.activityTypeLabel(this.activityTypeModes))
      }
    }
    .width(this.activityMenuWidth())
    .radius(18)
    .font({
      size: 13,
      family: 'HarmonyOS Sans',
      weight: FontWeight.Regular
    })
    .menuItemDivider({ strokeWidth: LengthMetrics.vp(0) })
    .menuItemGroupDivider({ strokeWidth: LengthMetrics.vp(0) })
  }

  @Builder
  /** 筛选面板分发（复用共享浏览筛选面板） */
  ActivityFilterSheet() {
    MediaBrowseSheet({
      kind: this.activityFilterSheetKind,
      account: this.account,
      fetchFromServer: false,
      folderOwners: this.activityOwnerCandidates(),
      dateTitle: Strings.text($r('app.string.activity_date').id),
      typeVariant: 'activity',
      dateStartMs: this.activityDateStartMs,
      dateEndMs: this.activityDateEndMs,
      datePreset: this.activityDatePreset,
      ownerIds: this.activityOwnerIds,
      ownerNames: this.activityOwnerNames,
      mediaTypeModes: $activityTypeModes,
      onOwnerToggle: (item: ShareeItem): void => {
        this.toggleActivityOwner(item);
      },
      onOwnerClose: (): void => {
        this.closeActivityFilterSheet();
      },
      onOwnerClear: (): void => {
        this.activityOwnerIds = [];
        this.activityOwnerNames = [];
        this.switchStream('');
      },
      onFolderSelect: (paths: string[], scope: string): void => {
      },
      onFolderCancel: (): void => {
        this.closeActivityFilterSheet();
      },
      onDateApply: (startMs: number, endMs: number): void => {
        this.applyActivityDateFilter(startMs, endMs);
      },
      onDateCancel: (): void => {
        this.closeActivityFilterSheet();
      },
      onDatePreset: (preset: string): void => {
        this.activityDatePreset = preset;
      },
      onTypeToggle: (): void => {
        this.applyFilter();
      },
      onTypeCancel: (): void => {
        this.closeActivityFilterSheet();
      }
    })
  }

  @Builder
  /** 顶部标题与搜索 */
  HeaderBar() {
    Stack({ alignContent: Alignment.TopEnd }) {
      TabHeader({
        title: Strings.text($r('app.string.activity_title').id),
        subtitle: Strings.plural($r('app.plural.activity_count').id, this.entries.length, [this.entries.length]),
        topInset: this.topInset,
        trailingWidth: tabHeaderActionsWidth(2)
      })
      Row({ space: 8 }) {
        this.HeaderActions()
      }
      .padding({ right: 16, top: this.topInset + 8 })
    }
    .width('100%')
  }

  @Builder
  /** 单条动态 */
  ActivityRow(entry: ActivityEntry) {
    Column({ space: 8 }) {
      ActivityMetaRow({ account: this.account, entry: entry })

      if (entry.previews.length > 0) {
        Row({ space: 6 }) {
          ForEach(entry.previews, (preview: ActivityPreview) => {
            this.PreviewThumb(entry, preview)
          }, (preview: ActivityPreview): string => `${entry.id}-${preview.fileId}`)
          Blank()
        }
        .width('100%')
        .padding({ left: this.previewIndent(entry) })
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor(AppTheme.surfaceCard)
  }

  @Builder
  /** 预览缩略图 */
  PreviewThumb(entry: ActivityEntry, preview: ActivityPreview) {
    Stack({ alignContent: Alignment.Center }) {
      if (this.isMediaPreview(preview)) {
        CloudThumb({
          account: this.account,
          file: this.previewCloudFile(preview),
          previewSize: 256,
          thumbRadius: 8
        })
      } else if (preview.view === 'trashbin') {
        Image(this.previewIcon(preview))
          .width(18)
          .height(18)
          .fillColor(AppTheme.danger)
      } else if (this.previewKind(preview) === FileKind.Folder) {
        Image(this.previewIcon(preview))
          .width(22)
          .height(22)
          .fillColor(AppTheme.accent)
      } else {
        Image(this.previewIcon(preview))
          .width(22)
          .height(22)
      }
      if (this.isMediaPreview(preview) && preview.mimeType.startsWith('video/')) {
        Text('▶')
          .fontSize(AppType.bodySm)
          .fontColor(Color.White)
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
          .borderRadius(9)
          .backgroundColor(AppTheme.overlay)
      }
    }
    .width(54)
    .height(36)
    .borderRadius(8)
    .clip(true)
    .backgroundColor(AppTheme.inputBackground)
    .border({ width: 2, color: Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .accessibilityText(entry.objectName)
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.openPreview(preview);
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.openPreview(preview);
    })
  }

  @Builder
  /** 底部状态 */
  FooterBar() {
    Column({ space: 6 }) {
      if (this.loadingOlder) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(AppTheme.accent)
      } else if (!this.hasMore && this.entries.length > 0) {
        Text($r('app.string.activity_no_more'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textTertiary)
      }
    }
    .width('100%')
    .height(64)
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (this.searchActive) {
          SearchTitleBar({
            query: $query,
            inputId: 'activity_search_input',
            placeholder: Strings.text($r('app.string.activity_search_placeholder').id),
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
        } else if (this.loading && this.entries.length === 0) {
          Column() {
            LoadingState({ message: $r('app.string.loading_activity') })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0 && this.entries.length === 0) {
          Column() {
            ErrorState({
              message: this.errorText,
              onRetry: () => {
                this.loadLatest(true);
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.visibleEntries.length === 0) {
          Column() {
            EmptyState({
              title: this.searchSubmitted && this.appliedQuery.length > 0
                ? $r('app.string.empty_search_activity')
                : (this.hasActiveActivityFilter()
                  ? $r('app.string.activity_filtered_empty') : $r('app.string.empty_activity')),
              subtitle: this.searchSubmitted && this.appliedQuery.length > 0
                ? $r('app.string.empty_search_hint')
                : (this.hasActiveActivityFilter()
                  ? $r('app.string.activity_filtered_empty_hint')
                  : $r('app.string.empty_activity_hint')),
              icon: $r('app.media.ic_activity'),
              useSymbol: (this.searchSubmitted && this.appliedQuery.length > 0) ||
                this.hasActiveActivityFilter(),
              actionText: this.canLoadMoreActivity()
                ? $r('app.string.action_load_more')
                : (this.hasActiveActivityFilter() ? $r('app.string.action_clear_filter') : ''),
              onAction: (): void => {
                if (this.canLoadMoreActivity()) {
                  this.loadOlder();
                  return;
                }
                if (this.hasActiveActivityFilter()) {
                  this.clearActivityFilters();
                }
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Refresh({ refreshing: this.refreshing }) {
            List({ space: 8 }) {
              ForEach(this.visibleEntries, (entry: ActivityEntry) => {
                ListItem() {
                  this.ActivityRow(entry)
                }
              }, (entry: ActivityEntry): string => entry.id)

              ListItem() {
                this.FooterBar()
              }
            }
            .width('100%')
            .height('100%')
            .padding({ left: 16, right: 16, top: 6 })
            .contentEndOffset(this.bottomInset + 8)
            .scrollBar(scrollBarState(this.windowWidth))
            .edgeEffect(EdgeEffect.Spring)
            .cachedCount(8)
            .onReachEnd(() => {
              this.loadOlder();
            })
          }
          .layoutWeight(1)
          .width('100%')
          .onRefreshing(() => {
            this.refreshing = true;
            AvatarService.resetFailures();
            PreviewService.resetFailures(this.account);
            this.loadLatest(false);
          })
        }
      }
      .width('100%')
      .height('100%')

    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBackground)
    .id('activity-root')
    .focusable(true)
    .onKeyEvent((event: KeyEvent) => this.handleActivityKey(event))
    .bindSheet($$this.activityFilterSheetVisible, this.ActivityFilterSheet, {
      preferType: SheetType.BOTTOM,
      detents: this.activityFilterSheetKind === 'owner'
        ? [SheetSize.MEDIUM, SheetSize.LARGE] : [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      backgroundColor: AppTheme.pageBackground,
      onDisappear: () => {
        this.activityFilterSheetVisible = false;
        this.activityFilterSheetKind = '';
        this.onModalChange(this.previewVisible);
      }
    })
  }
}
