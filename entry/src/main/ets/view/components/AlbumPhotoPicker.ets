/**
 * 相册添加照片选择器。
 * 从账号媒体中多选图片/视频，支持路径、日期和类型筛选。
 */

import { LengthMetrics } from '@kit.ArkUI';
import { UiTokens, scrollBarState, setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { CloudAccount, ShareeItem, createEmptyAccount } from '../../model/Models';
import { MediaItem, mediaDate, mediaToCloudFile } from '../../model/MediaItem';
import { MediaFilter } from '../../model/MediaFilter';
import { MediaScope } from '../../model/MediaScope';
import {
  MEDIA_DATE_FIELD_MODIFIED,
  MEDIA_DATE_FIELD_ORIGINAL,
  MediaPageResult,
  MediaSearchResult,
  MediaSearchService
} from '../../service/MediaSearchService';
import { MediaItemSource } from '../../service/MediaDataSource';
import { AppTheme, AppType } from '../../common/Theme';
import { Formatters } from '../../common/Formatters';
import { OwnerFilter } from '../../common/OwnerFilter';
import { CloudThumb } from './CloudThumb';
import { EmptyState, LoadingState } from './CommonViews';
import { MediaBrowseSheet } from './MediaBrowseFilters';
import { compactMenuWidthOf, compactMenuMaxWidth } from './CompactMenuMetrics';
import { CompactMenuHeader, BrowseMenuRow, browseIconOf } from './CompactMenu';
import { VideoPlayBadge } from './VideoPlayBadge';
import { SelectionCheck, SelectionOverlay } from './SelectionViews';
import { ErrorMapper } from '../../common/ErrorMapper';
import { Strings } from '../../common/Strings';

/** 筛选面板顶部让出“添加到相册”标题栏高度 */
const FILTER_PANEL_TOP: number = 50;
/** 下拉关闭阈值 */
const FILTER_DISMISS_OFFSET: number = 80;

/** 相册照片选择器 */
@Component
export struct AlbumPhotoPicker {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @StorageProp('windowHeight') windowHeight: number = 800;
  @StorageProp('windowWidth') windowWidth: number = 360;
  onCancel: () => void = () => {};
  onDone: (items: MediaItem[]) => void = () => {};
  @State items: MediaItem[] = [];
  @State displayItems: MediaItem[] = [];
  @State selectedIds: string[] = [];
  @State loading: boolean = true;
  @State loadingMore: boolean = false;
  @State errorText: string = '';
  @State mediaTypeModes: string[] = [];
  @State mediaPaths: string[] = [];
  @State mediaOwnerOnly: boolean = false;
  @State mediaOwnerIds: string[] = [];
  @State mediaOwnerNames: string[] = [];
  @State dateStartMs: number = 0;
  @State dateEndMs: number = 0;
  @State mediaDatePreset: string = 'any';
  @State showFilterMenu: boolean = false;
  @State filterSheetVisible: boolean = false;
  @State filterSheetKind: string = '';
  @State filterDragOffset: number = 0;
  private source: MediaItemSource = new MediaItemSource();
  @State hasMore: boolean = false;
  private nextToken: string = '';
  private nextOffset: number = 0;
  private serverPaginated: boolean = false;
  private olderUpper: number = 0;
  private queryUpper: number = 0;
  private queryLower: number = 0;
  private loadSeq: number = 0;
  private ownerServerUnsupported: boolean = false;
  private dateServerUnsupported: boolean = false;
  private ownerFillAttempts: number = 0;

  aboutToAppear(): void {
    this.loadFirstPage();
  }

  /** 当前查询范围 */
  private scopePath(): string {
    return MediaScope.commonAncestor(this.mediaPaths);
  }

  /** 服务端可用的单所有者过滤 */
  private ownerId(): string {
    if (this.mediaOwnerOnly) {
      return OwnerFilter.userId(this.account);
    }
    return this.mediaOwnerIds.length === 1 ? this.mediaOwnerIds[0] : '';
  }

  /** 当前所有者文案：未启用显示不限 */
  private mediaOwnerLabel(): string {
    if (this.mediaOwnerIds.length === 0 && this.mediaOwnerOnly) {
      const name: string = OwnerFilter.userName(this.account);
      return name.length > 0 ? name : OwnerFilter.userId(this.account);
    }
    return MediaFilter.ownerModesLabel(this.mediaOwnerIds, this.mediaOwnerNames,
      OwnerFilter.userId(this.account), OwnerFilter.userName(this.account));
  }

  /** 本地过滤使用的所有者列表 */
  private effectiveOwnerIds(): string[] {
    if (this.mediaOwnerOnly) {
      return [];
    }
    return this.mediaOwnerIds;
  }

  /** 本地过滤使用的所有者名称列表 */
  private effectiveOwnerNames(): string[] {
    if (this.mediaOwnerOnly) {
      return [];
    }
    return this.mediaOwnerNames;
  }

  /** 所有者签名，用于判断是否变化 */
  private ownerSignature(mode: string, ids: string[]): string {
    if (mode !== 'user') {
      return mode;
    }
    const sorted: string[] = this.copyStrings(ids);
    sorted.sort((left: string, right: string): number => Formatters.compareRaw(left, right));
    return `user:${sorted.join('|')}`;
  }

  /** 复制字符串数组 */
  private copyStrings(source: string[]): string[] {
    const result: string[] = [];
    for (let index = 0; index < source.length; index++) {
      result.push(source[index]);
    }
    return result;
  }

  /** 当前范围文案：未启用显示不限 */
  private mediaScopeLabel(): string {
    const normalized: string[] = MediaScope.normalize(this.mediaPaths);
    if (normalized.length === 0) {
      return Strings.text($r('app.string.common_unlimited').id);
    }
    if (normalized.length === 1) {
      return MediaScope.displayName(normalized[0]);
    }
    return Strings.plural($r('app.plural.folder_selected_n').id,
      normalized.length, [normalized.length]);
  }

  /** 当前日期文案（完整日期，未启用显示不限） */
  private dateFilterLabel(): string {
    return MediaFilter.menuDateLabel(this.dateStartMs, this.dateEndMs);
  }

  /** 当前媒体类型标签 */
  private mediaTypeLabel(): string {
    return MediaFilter.typeModesLabel(this.mediaTypeModes);
  }

  /** 是否显示图片（模式为空或包含 images） */
  private typeImagesEnabled(): boolean {
    return this.mediaTypeModes.length === 0 || this.mediaTypeModes.indexOf('images') >= 0;
  }

  /** 是否显示视频（模式为空或包含 videos） */
  private typeVideosEnabled(): boolean {
    return this.mediaTypeModes.length === 0 || this.mediaTypeModes.indexOf('videos') >= 0;
  }

  /** 是否启用了图片/视频类型筛选（仅选一项时为真） */
  private hasTypeFilter(): boolean {
    return this.typeImagesEnabled() !== this.typeVideosEnabled();
  }

  /** 是否启用了筛选 */
  private hasActiveFilter(): boolean {
    return this.hasTypeFilter() || this.mediaPaths.length > 0 ||
      this.mediaOwnerOnly || this.mediaOwnerIds.length > 0 ||
      MediaFilter.hasDate(this.dateStartMs, this.dateEndMs);
  }

  /** 清空全部浏览筛选并重新加载 */
  private clearAllFilters(): void {
    this.mediaOwnerOnly = false;
    this.mediaOwnerIds = [];
    this.mediaOwnerNames = [];
    this.mediaPaths = [];
    this.mediaTypeModes = [];
    this.dateStartMs = 0;
    this.dateEndMs = 0;
    this.mediaDatePreset = 'any';
    this.ownerServerUnsupported = false;
    this.dateServerUnsupported = false;
    this.loadFirstPage();
  }

  /** 是否启用了所属用户筛选 */
  private ownerFilterActive(): boolean {
    return this.mediaOwnerOnly || this.mediaOwnerIds.length > 0;
  }

  /** 当前服务端日期查询字段 */
  private currentDateField(): string {
    if (MediaFilter.hasDate(this.dateStartMs, this.dateEndMs) && !this.dateServerUnsupported) {
      return MEDIA_DATE_FIELD_ORIGINAL;
    }
    return MEDIA_DATE_FIELD_MODIFIED;
  }

  /** 无日期预筛时的查询上界 */
  private fullQueryUpper(): number {
    return Date.now() + 86400000;
  }

  /** 搜索媒体；服务端不支持 owner/原图日期条件时自动回退为本地过滤 */
  private async searchMedia(upper: number, lower: number,
    paginate: boolean): Promise<MediaSearchResult> {
    const queryId: string = this.ownerServerUnsupported ? '' : this.ownerId();
    const queryIds: string[] = this.ownerServerUnsupported ? [] : this.effectiveOwnerIds();
    const dateField: string = this.currentDateField();
    try {
      return await MediaSearchService.search(this.account, this.scopePath(), upper, lower,
        paginate, queryId, queryIds, dateField);
    } catch (error) {
      if (!this.ownerServerUnsupported && this.ownerFilterActive()) {
        this.ownerServerUnsupported = true;
        return await this.searchMedia(upper, lower, paginate);
      }
      if (dateField === MEDIA_DATE_FIELD_ORIGINAL) {
        this.dateServerUnsupported = true;
        this.queryUpper = this.fullQueryUpper();
        this.queryLower = 0;
        return await this.searchMedia(this.queryUpper, this.queryLower, paginate);
      }
      throw error instanceof Error ? error : new Error('Media search failed');
    }
  }

  /** 加载分页；服务端不支持 owner/原图日期条件时自动回退 */
  private async fetchMediaPage(upper: number, lower: number,
    token: string, offset: number): Promise<MediaPageResult> {
    const queryId: string = this.ownerServerUnsupported ? '' : this.ownerId();
    const queryIds: string[] = this.ownerServerUnsupported ? [] : this.effectiveOwnerIds();
    const dateField: string = this.currentDateField();
    try {
      return await MediaSearchService.fetchPage(this.account, this.scopePath(), upper, lower,
        MediaSearchService.pageSize(), token, offset, queryId, queryIds, dateField);
    } catch (error) {
      if (!this.ownerServerUnsupported && this.ownerFilterActive()) {
        this.ownerServerUnsupported = true;
        return await this.fetchMediaPage(upper, lower, token, offset);
      }
      if (dateField === MEDIA_DATE_FIELD_ORIGINAL) {
        this.dateServerUnsupported = true;
        this.queryUpper = this.fullQueryUpper();
        this.queryLower = 0;
        return await this.fetchMediaPage(this.queryUpper, this.queryLower, '', 0);
      }
      throw error instanceof Error ? error : new Error('Media search failed');
    }
  }

  /** 加载第一页 */
  private async loadFirstPage(): Promise<void> {
    const seq: number = this.loadSeq + 1;
    this.loadSeq = seq;
    this.loading = true;
    this.loadingMore = false;
    this.errorText = '';
    this.items = [];
    this.displayItems = [];
    this.selectedIds = [];
    this.source.setItems([]);
    this.hasMore = false;
    this.nextToken = '';
    this.nextOffset = 0;
    this.serverPaginated = false;
    this.olderUpper = 0;
    this.ownerFillAttempts = 0;
    const dateActive: boolean = MediaFilter.hasDate(this.dateStartMs, this.dateEndMs) &&
      !this.dateServerUnsupported;
    this.queryUpper = dateActive && this.dateEndMs > 0 ? this.dateEndMs : this.fullQueryUpper();
    this.queryLower = dateActive ? this.dateStartMs : 0;
    try {
      const result: MediaSearchResult = await this.searchMedia(
        this.queryUpper, this.queryLower, false);
      if (seq !== this.loadSeq) {
        return;
      }
      this.items = result.items;
      this.nextToken = result.nextToken;
      this.nextOffset = result.nextOffset;
      this.serverPaginated = result.serverPaginated;
      this.olderUpper = this.oldestOf(result.items);
      if (this.serverPaginated) {
        this.hasMore = result.hasMore;
      } else {
        // 服务端未提供分页头：以“日期窗口可继续”判定是否还有更旧数据
        this.hasMore = result.items.length > 0 && this.olderUpper > this.queryLower;
      }
      this.applyFilter(true);
    } catch (error) {
      if (seq !== this.loadSeq) {
        return;
      }
      this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
        if (this.displayItems.length === 0 && this.hasMore && this.ownerFilterActive() &&
          this.ownerFillAttempts < 8) {
          this.ownerFillAttempts = this.ownerFillAttempts + 1;
          this.loadMore();
        }
      }
    }
  }

  /** 加载更多媒体 */
  private async loadMore(): Promise<void> {
    if (this.loading || this.loadingMore || !this.hasMore) {
      return;
    }
    const seq: number = this.loadSeq;
    this.loadingMore = true;
    try {
      const oldest: number = this.olderUpper;
      let pageItems: MediaItem[] = [];
      // 1) 服务端游标：用最旧时间收紧上界，避免固定全跨度导致空页/重复
      if (this.serverPaginated && (this.nextToken.length > 0 || this.nextOffset > 0)) {
        const upper: number = oldest > 0 ? oldest : this.queryUpper;
        const page = await this.fetchMediaPage(upper, this.queryLower, this.nextToken, this.nextOffset);
        if (seq !== this.loadSeq) {
          return;
        }
        if (page.items.length > 0) {
          pageItems = page.items;
          this.nextToken = page.nextToken;
          this.nextOffset = page.nextOffset;
          this.serverPaginated = page.serverPaginated;
        } else {
          // 游标耗尽：清空游标，转为日期窗口续拉（不再早退）
          this.serverPaginated = false;
          this.nextToken = '';
          this.nextOffset = 0;
        }
      }
      // 2) 日期窗口续拉（游标为空或已耗尽时）
      if (pageItems.length === 0) {
        if (oldest <= this.queryLower) {
          this.hasMore = false;
          return;
        }
        const upper: number = Math.max(this.queryLower, oldest - 1);
        const result: MediaSearchResult = await this.searchMedia(upper, this.queryLower, false);
        if (seq !== this.loadSeq) {
          return;
        }
        pageItems = result.items;
        this.nextToken = result.nextToken;
        this.nextOffset = result.nextOffset;
        this.serverPaginated = result.serverPaginated;
      }
      if (pageItems.length === 0) {
        this.hasMore = false;
        return;
      }
      // 3) 追加 + 进度判定（新增且最旧时间前移才算进展，避免误停/死循环）
      const beforeCount: number = this.items.length;
      this.appendUnique(pageItems);
      const newOldest: number = this.oldestOf(this.items);
      const progressed: boolean = this.items.length > beforeCount &&
        newOldest > 0 && (oldest <= 0 || newOldest < oldest);
      if (newOldest > 0) {
        this.olderUpper = newOldest;
      }
      this.appendDisplay(pageItems);
      this.hasMore = progressed && this.olderUpper > this.queryLower;
    } catch (error) {
      this.hasMore = false;
    } finally {
      if (seq === this.loadSeq) {
        this.loadingMore = false;
        if (this.displayItems.length === 0 && this.hasMore && this.ownerFilterActive() &&
          this.ownerFillAttempts < 8) {
          this.ownerFillAttempts = this.ownerFillAttempts + 1;
          this.loadMore();
        }
      }
    }
  }

  /** 去重追加 */
  private appendUnique(incoming: MediaItem[]): void {
    const seen: Set<string> = new Set<string>();
    for (let index = 0; index < this.items.length; index++) {
      seen.add(this.items[index].fileId);
    }
    for (let index = 0; index < incoming.length; index++) {
      if (!seen.has(incoming[index].fileId)) {
        seen.add(incoming[index].fileId);
        this.items.push(incoming[index]);
      }
    }
  }

  /** 最小查询日期，用于服务端翻页游标 */
  private oldestOf(list: MediaItem[]): number {
    let oldest: number = 0;
    const originalDate: boolean = this.currentDateField() === MEDIA_DATE_FIELD_ORIGINAL;
    for (let index = 0; index < list.length; index++) {
      const value: number = originalDate ? mediaDate(list[index]) : list[index].modifiedAt;
      if (value > 0 && (oldest === 0 || value < oldest)) {
        oldest = value;
      }
    }
    return oldest;
  }

  /** 增量追加首页之后、符合当前筛选且尚未展示的项（避免全量重载） */
  private appendDisplay(incoming: MediaItem[]): void {
    if (incoming.length === 0) {
      return;
    }
    const shown: Set<string> = new Set<string>();
    for (let index = 0; index < this.displayItems.length; index++) {
      shown.add(this.displayItems[index].fileId);
    }
    const added: MediaItem[] = [];
    for (let index = 0; index < incoming.length; index++) {
      const item: MediaItem = incoming[index];
      if (shown.has(item.fileId)) {
        continue;
      }
      if (MediaFilter.matches(item, this.typeImagesEnabled(), this.typeVideosEnabled(),
        this.mediaPaths, this.dateStartMs, this.dateEndMs,
        OwnerFilter.userId(this.account), this.mediaOwnerOnly,
        this.effectiveOwnerIds(), this.effectiveOwnerNames(),
        OwnerFilter.userName(this.account))) {
        shown.add(item.fileId);
        added.push(item);
      }
    }
    if (added.length === 0) {
      return;
    }
    this.displayItems = this.displayItems.concat(added);
    this.source.appendItems(added);
  }

  /** 应用筛选 */
  private applyFilter(clearSelection: boolean): void {
    const filtered: MediaItem[] = [];
    for (let index = 0; index < this.items.length; index++) {
      if (MediaFilter.matches(this.items[index], this.typeImagesEnabled(), this.typeVideosEnabled(),
        this.mediaPaths, this.dateStartMs, this.dateEndMs,
        OwnerFilter.userId(this.account), this.mediaOwnerOnly,
        this.effectiveOwnerIds(), this.effectiveOwnerNames(),
        OwnerFilter.userName(this.account))) {
        filtered.push(this.items[index]);
      }
    }
    filtered.sort((left: MediaItem, right: MediaItem): number => {
      const diff: number = mediaDate(right) - mediaDate(left);
      return diff !== 0 ? diff : Formatters.compareNames(right.name, left.name);
    });
    this.displayItems = filtered;
    this.source.setItems(filtered);
    if (clearSelection) {
      this.selectedIds = [];
    }
  }

  /** 已选统计 */
  private selectedSummary(): string {
    const base: string = Strings.text($r('app.string.header_selected_count').id, [this.selectedIds.length]);
    const other: number = this.nonSelfSelectedCount();
    if (other > 0) {
      return `${base} · ${Strings.text($r('app.string.album_add_non_self_hint').id, [other])}`;
    }
    return base;
  }

  /** 当前选择中属于他人的媒体数量 */
  private nonSelfSelectedCount(): number {
    let count: number = 0;
    for (let index = 0; index < this.items.length; index++) {
      const item: MediaItem = this.items[index];
      if (this.selectedIds.indexOf(item.fileId) >= 0 && this.isOtherOwner(item)) {
        count = count + 1;
      }
    }
    return count;
  }

  /** 是否属于其他用户 */
  private isOtherOwner(item: MediaItem): boolean {
    const selfId: string = OwnerFilter.userId(this.account);
    return item.ownerId.length > 0 && item.ownerId !== selfId;
  }

  /** 他人 owner 文案 */
  private otherOwnerLabel(item: MediaItem): string {
    return item.ownerDisplayName.length > 0
      ? item.ownerDisplayName : Strings.text($r('app.string.album_media_other_owner').id);
  }

  /** 当前是否已全选 */
  private allSelected(): boolean {
    return this.displayItems.length > 0 && this.selectedIds.length === this.displayItems.length;
  }

  /** 全选/取消全选当前筛选结果 */
  private toggleSelectAll(): void {
    if (this.displayItems.length === 0) {
      return;
    }
    if (this.allSelected()) {
      this.selectedIds = [];
      return;
    }
    const ids: string[] = [];
    for (let index = 0; index < this.displayItems.length; index++) {
      ids.push(this.displayItems[index].fileId);
    }
    this.selectedIds = ids;
  }

  /** 打开筛选弹窗 */
  private openFilterSheet(kind: string): void {
    this.showFilterMenu = false;
    this.filterSheetKind = kind;
    this.filterDragOffset = 0;
    this.filterSheetVisible = true;
  }

  /** 关闭筛选弹窗（保留 kind，避免连续切换时出现空面板过渡帧） */
  private closeFilterSheet(): void {
    this.filterDragOffset = 0;
    this.filterSheetVisible = false;
  }

  /** 筛选面板下拉关闭手势 */
  private onFilterDragUpdate(event: GestureEvent): void {
    this.filterDragOffset = Math.max(0, event.offsetY);
  }

  /** 下拉超过阈值关闭筛选面板，否则回弹 */
  private onFilterDragEnd(): void {
    if (this.filterDragOffset >= FILTER_DISMISS_OFFSET) {
      this.closeFilterSheet();
      return;
    }
    this.filterDragOffset = 0;
  }

  /** 即时切换所属用户（并集），变化后重新加载 */
  private toggleOwner(item: ShareeItem): void {
    const ids: string[] = [];
    const names: string[] = [];
    let found: boolean = false;
    for (let index = 0; index < this.mediaOwnerIds.length; index++) {
      const id: string = this.mediaOwnerIds[index];
      if (id === item.id) {
        found = true;
      } else {
        ids.push(id);
        names.push(this.mediaOwnerNames.length > index ? this.mediaOwnerNames[index] : '');
      }
    }
    if (!found) {
      ids.push(item.id);
      names.push(item.displayName);
    }
    const oldSignature: string = this.ownerSignature(
      this.mediaOwnerIds.length > 0 ? 'user' : 'all', this.mediaOwnerIds);
    this.mediaOwnerOnly = false;
    this.mediaOwnerIds = ids;
    this.mediaOwnerNames = names;
    const nextSignature: string = this.ownerSignature(ids.length > 0 ? 'user' : 'all', ids);
    if (oldSignature !== nextSignature) {
      this.ownerServerUnsupported = false;
    }
    this.loadFirstPage();
  }

  /** 清空所属用户筛选（不限）并重新加载 */
  private clearOwnerFilter(): void {
    if (!this.ownerFilterActive()) {
      return;
    }
    this.mediaOwnerOnly = false;
    this.mediaOwnerIds = [];
    this.mediaOwnerNames = [];
    this.ownerServerUnsupported = false;
    this.loadFirstPage();
  }

  /** 应用类型筛选（本地即时过滤；首屏不匹配时自动补页） */
  private applyTypeFilter(): void {
    this.applyFilter(true);
    this.fillForTypeFilter();
  }

  /** 类型筛选下自动补页，避免首屏全是另一类型时误显示空态 */
  private async fillForTypeFilter(): Promise<void> {
    let attempts: number = 0;
    while (attempts < 5 && this.displayItems.length === 0 && this.hasMore &&
      !this.loading && !this.loadingMore && this.hasTypeFilter()) {
      attempts = attempts + 1;
      const before: number = this.items.length;
      await this.loadMore();
      if (this.items.length === before) {
        break;
      }
    }
  }

  /** 切换选择 */
  private toggle(item: MediaItem): void {
    const position: number = this.selectedIds.indexOf(item.fileId);
    const next: string[] = [];
    for (let index = 0; index < this.selectedIds.length; index++) {
      if (index !== position) {
        next.push(this.selectedIds[index]);
      }
    }
    if (position < 0) {
      next.push(item.fileId);
    }
    this.selectedIds = next;
  }

  /** 完成选择 */
  private done(): void {
    if (this.selectedIds.length === 0) {
      return;
    }
    const chosen: MediaItem[] = [];
    for (let index = 0; index < this.items.length; index++) {
      if (this.selectedIds.indexOf(this.items[index].fileId) >= 0) {
        chosen.push(this.items[index]);
      }
    }
    this.onDone(chosen);
  }

  @Builder
  /** 紧凑分组标题 */
  CompactMenuGroupHeader(label: string) {
    CompactMenuHeader({ label: label })
  }

  @Builder
  /** 紧凑菜单行内容 */
  CompactMenuItemContent(label: string, icon: Resource, checked: boolean,
    color: ResourceColor, trailing: string = '') {
    BrowseMenuRow({
      label: label,
      icon: icon,
      checked: checked,
      color: color,
      danger: false,
      trailing: trailing,
      imageIcon: false
    })
  }

  @Builder
  /** 紧凑菜单项 */
  CompactMenuItem(label: string, icon: Resource, checked: boolean,
    color: ResourceColor, action: () => void, trailing: string = '') {
    MenuItem(() => {
      this.CompactMenuItemContent(label, icon, checked, color, trailing)
    })
      .onClick(action)
  }

  /** 筛选菜单宽度 */
  private filterMenuWidth(): number {
    return compactMenuWidthOf(this.getUIContext(), [
      Strings.text($r('app.string.menu_browse').id),
      `${Strings.text($r('app.string.filter_owner').id)}  ${this.mediaOwnerLabel()}`,
      `${Strings.text($r('app.string.filter_folder_scope').id)}  ${this.mediaScopeLabel()}`,
      `${Strings.text($r('app.string.media_filter_date').id)}  ${this.dateFilterLabel()}`,
      `${Strings.text($r('app.string.media_filter_type').id)}  ${this.mediaTypeLabel()}`
    ], 140, compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  /** 媒体筛选菜单（复用媒体页「浏览」分组） */
  FilterMenu() {
    Menu() {
      MenuItemGroup({ header: () => { this.CompactMenuGroupHeader(Strings.text($r('app.string.menu_browse').id)) } }) {
        this.CompactMenuItem(Strings.text($r('app.string.filter_owner').id), browseIconOf('owner'), false, AppTheme.accent, () => {
          this.openFilterSheet('owner');
        }, this.mediaOwnerLabel())
        this.CompactMenuItem(Strings.text($r('app.string.filter_folder_scope').id), browseIconOf('folder'), false, AppTheme.accent, () => {
          this.openFilterSheet('folder');
        }, this.mediaScopeLabel())
        this.CompactMenuItem(Strings.text($r('app.string.media_filter_date').id), browseIconOf('date'), false, AppTheme.accent, () => {
          this.openFilterSheet('date');
        }, this.dateFilterLabel())
        this.CompactMenuItem(Strings.text($r('app.string.media_filter_type').id), browseIconOf('mediaType'), false, AppTheme.accent, () => {
          this.openFilterSheet('type');
        }, this.mediaTypeLabel())
      }
    }
    .width(this.filterMenuWidth())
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
  /** 筛选弹窗内容（复用媒体页四个浏览筛选面板） */
  FilterSheet() {
    MediaBrowseSheet({
      kind: this.filterSheetKind,
      account: this.account,
      folderPaths: this.mediaPaths,
      dateStartMs: this.dateStartMs,
      dateEndMs: this.dateEndMs,
      datePreset: this.mediaDatePreset,
      ownerIds: this.mediaOwnerIds,
      ownerNames: this.mediaOwnerNames,
      mediaTypeModes: $mediaTypeModes,
      onOwnerToggle: (item: ShareeItem): void => {
        this.toggleOwner(item);
      },
      onOwnerClose: (): void => {
        this.closeFilterSheet();
      },
      onOwnerClear: (): void => {
        this.clearOwnerFilter();
      },
      onFolderSelect: (paths: string[], scope: string): void => {
        this.closeFilterSheet();
        this.mediaPaths = MediaScope.normalize(paths);
        this.loadFirstPage();
      },
      onFolderCancel: (): void => {
        this.closeFilterSheet();
      },
      onDateApply: (startMs: number, endMs: number): void => {
        this.closeFilterSheet();
        this.dateStartMs = startMs;
        this.dateEndMs = endMs;
        this.dateServerUnsupported = false;
        this.loadFirstPage();
      },
      onDateCancel: (): void => {
        this.closeFilterSheet();
      },
      onDatePreset: (preset: string): void => {
        this.mediaDatePreset = preset;
      },
      onTypeToggle: (): void => {
        this.applyTypeFilter();
      },
      onTypeCancel: (): void => {
        this.closeFilterSheet();
      }
    })
  }

  @Builder
  /** 标题栏 */
  TopBar() {
    Row({ space: 10 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(AppType.bodyLg)
          .fontColor([AppTheme.textPrimary])
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(AppTheme.surfaceAlt)
      .border({ width: 2, color: Color.Transparent })
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .stateStyles({
        focused: {
          .border({ width: 2, color: AppTheme.accent })
        }
      })
      .accessibilityText($r('app.string.common_close'))
      .onHover((isHover: boolean) => {
        setHandCursor(isHover);
      })
      .onKeyEvent((event: KeyEvent) => {
        if (isActivateKey(event)) {
          this.onCancel();
          return true;
        }
        return false;
      })
      .onClick(() => this.onCancel())

      Text($r('app.string.action_add_to_album'))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(AppTheme.textPrimary)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)

      Stack() {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(AppType.titleMd)
          .fontColor([this.selectedIds.length > 0 ? Color.White : AppTheme.textTertiary])
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(this.selectedIds.length > 0 ? AppTheme.accent : AppTheme.inputBackground)
      .border({ width: 2, color: Color.Transparent })
      .hoverEffect(HoverEffect.Highlight)
      .enabled(this.selectedIds.length > 0)
      .focusable(this.selectedIds.length > 0)
      .stateStyles({
        focused: {
          .border({ width: 2, color: AppTheme.accent })
        }
      })
      .accessibilityText($r('app.string.action_done'))
      .onHover((isHover: boolean) => {
        setHandCursor(isHover && this.selectedIds.length > 0);
      })
      .onKeyEvent((event: KeyEvent) => {
        if (this.selectedIds.length > 0 && isActivateKey(event)) {
          this.done();
          return true;
        }
        return false;
      })
      .onClick(() => this.done())
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 6 })
  }

  @Builder
  /** 已选统计与筛选入口 */
  SelectionBar() {
    Row({ space: 8 }) {
      Text(this.selectedSummary())
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Button(this.allSelected()
        ? $r('app.string.action_deselect_all') : $r('app.string.action_select_all'))
        .height(30)
        .fontSize(AppType.captionLg)
        .fontColor(this.displayItems.length > 0 ? AppTheme.accent : AppTheme.textTertiary)
        .backgroundColor(AppTheme.inputBackground)
        .borderRadius(15)
        .padding({ left: 12, right: 12 })
        .enabled(this.displayItems.length > 0)
        .onClick(() => this.toggleSelectAll())

      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
          .fontSize(AppType.bodySm)
          .fontColor([this.hasActiveFilter() ? AppTheme.accent : AppTheme.textSecondary])
        Text($r('app.string.menu_browse'))
          .fontSize(AppType.captionLg)
          .fontColor(this.hasActiveFilter() ? AppTheme.accent : AppTheme.textSecondary)
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(15)
      .backgroundColor(AppTheme.inputBackground)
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
          this.showFilterMenu = true;
          return true;
        }
        return false;
      })
      .onClick(() => {
        this.showFilterMenu = true;
      })
      .bindMenu(this.showFilterMenu, this.FilterMenu, {
        placement: Placement.BottomRight,
        enableArrow: false,
        onDisappear: () => {
          this.showFilterMenu = false;
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 8 })
  }

  @Builder
  /** 媒体列表 */
  MediaContent() {
    if (this.loading) {
      Column() {
        LoadingState({ message: $r('app.string.loading_media') })
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else if (this.errorText.length > 0) {
      Column({ space: 10 }) {
        Text(this.errorText)
          .fontSize(AppType.sub)
          .fontColor(AppTheme.danger)
        Button($r('app.string.common_retry'))
          .height(34)
          .fontSize(AppType.captionLg)
          .fontColor(Color.White)
          .backgroundColor(AppTheme.accent)
          .borderRadius(12)
          .onClick(() => this.loadFirstPage())
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else if (this.displayItems.length === 0) {
      Column() {
        if (this.loadingMore) {
          LoadingState({ message: $r('app.string.loading_more_media') })
        } else {
          EmptyState({
            title: $r('app.string.empty_add_media'),
            subtitle: this.hasMore
              ? $r('app.string.empty_add_media_loaded_hint')
              : (this.hasActiveFilter() ? $r('app.string.empty_add_media_filter_hint')
                : $r('app.string.empty_add_media_empty')),
            icon: $r('app.media.ic_photo'),
            actionText: this.hasMore
              ? $r('app.string.action_load_more')
              : (this.hasActiveFilter() ? $r('app.string.action_clear_filter') : ''),
            onAction: () => {
              if (this.hasMore) {
                this.loadMore();
                return;
              }
              if (this.hasActiveFilter()) {
                this.clearAllFilters();
              }
            }
          })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      Grid() {
        LazyForEach(this.source, (item: MediaItem) => {
          GridItem() {
            Stack({ alignContent: Alignment.Center }) {
              CloudThumb({
                account: this.account,
                file: mediaToCloudFile(item),
                previewSize: 256,
                thumbRadius: 12
              })
              if (this.selectedIds.indexOf(item.fileId) >= 0) {
                SelectionOverlay({ radius: 12 })
              }
              if (item.isVideo) {
                VideoPlayBadge()
              }
              if (this.isOtherOwner(item)) {
                Text(this.otherOwnerLabel(item))
                  .fontSize(AppType.micro)
                  .fontColor(Color.White)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 92 })
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor('rgba(6, 14, 26, 0.62)')
                  .position({ left: 6, bottom: 6 })
              }
              SelectionCheck({
                selected: this.selectedIds.indexOf(item.fileId) >= 0
              })
                .position({ right: 8, top: 8 })
            }
            .width('100%')
            .height('100%')
            .borderRadius(12)
            .clip(true)
            .focusable(true)
            .hoverEffect(HoverEffect.Highlight)
            .stateStyles({
              focused: {
                .border({ width: 2, color: AppTheme.accent })
              }
            })
            .onHover((isHover: boolean) => {
              setHandCursor(isHover);
            })
            .onClick(() => this.toggle(item))
            .onKeyEvent((event: KeyEvent) => {
              if (isActivateKey(event)) {
                this.toggle(item);
                return true;
              }
              return false;
            })
          }
          .aspectRatio(1)
        }, (item: MediaItem): string => item.fileId)
        if (this.loadingMore || this.hasMore) {
          GridItem() {
            Row() {
              if (this.loadingMore) {
                LoadingProgress()
                  .width(20)
                  .height(20)
                  .color(AppTheme.accent)
                Text($r('app.string.loading_more_media'))
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.textSecondary)
                  .margin({ left: 8 })
              } else {
                Button($r('app.string.action_load_more'))
                  .height(32)
                  .fontSize(AppType.captionLg)
                  .fontColor(AppTheme.accent)
                  .backgroundColor(AppTheme.accentFaint)
                  .borderRadius(16)
                  .padding({ left: 16, right: 16 })
                  .onClick(() => this.loadMore())
              }
            }
            .width('100%')
            .padding({ top: 12, bottom: 12 })
            .justifyContent(FlexAlign.Center)
          }
          .columnStart(0)
          .columnEnd(2)
        }
      }
      .columnsTemplate('1fr 1fr 1fr')
      .columnsGap(6)
      .rowsGap(6)
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 12, right: 12 })
      .contentEndOffset(this.bottomInset + 16)
      .scrollBar(scrollBarState(this.windowWidth))
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(9)
      .onScrollIndex((first: number, last: number) => {
        if (this.hasMore && !this.loadingMore && last >= this.displayItems.length - 6) {
          this.loadMore();
        }
      })
      .onReachEnd(() => {
        this.loadMore();
      })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.TopBar()
        this.SelectionBar()
        this.MediaContent()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.pageBackground)

      if (this.filterSheetVisible) {
        Column() {
          Column()
            .width('100%')
            .height(FILTER_PANEL_TOP)
            .hitTestBehavior(HitTestMode.Transparent)

          Stack({ alignContent: Alignment.Bottom }) {
            Column() {
              Row() {
                Column()
                  .width(44)
                  .height(4)
                  .borderRadius(2)
                  .backgroundColor(AppTheme.textTertiary)
              }
              .width('100%')
              .height(40)
              .justifyContent(FlexAlign.Center)

              Column() {
                this.FilterSheet()
              }
              .width('100%')
              .layoutWeight(1)
            }
            .width('100%')
            .height('100%')
            .backgroundColor(AppTheme.pageBackground)
            .borderRadius({ topLeft: 24, topRight: 24 })
            .border({ width: { top: 1 }, color: AppTheme.strokeSoft })
            .shadow(AppTheme.shadow)
            .translate({ y: this.filterDragOffset })
            .gesture(
              PanGesture({ direction: PanDirection.Vertical, distance: 8 })
                .onActionUpdate((event: GestureEvent): void => {
                  this.onFilterDragUpdate(event);
                })
                .onActionEnd((): void => {
                  this.onFilterDragEnd();
                })
            )
            .hitTestBehavior(HitTestMode.Block)
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width('100%')
        .height('100%')
        .zIndex(20)
      }
    }
    .width('100%')
    .height('100%')
  }
}
