import { CloudAccount, ShareeItem, createEmptyAccount } from '../../model/Models';
import { AppTheme, AppType, initialsOf } from '../../common/Theme';
import { OwnerFilter } from '../../common/OwnerFilter';
import { ErrorMapper } from '../../common/ErrorMapper';
import { Strings } from '../../common/Strings';
import { CloudService } from '../../service/CloudService';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';
import {
  FilterChoiceRow,
  FilterSheetHeader,
  SHEET_ICON_GAP,
  SHEET_ICON_SIZE,
  SHEET_LEFT_INSET,
  SHEET_RIGHT_INSET,
  SHEET_ROW_HEIGHT,
  SHEET_TRAILING_SLOT
} from './FilterSheetChrome';

/**
 * 文件/收藏「所属用户」筛选面板。
 * 候选仅来自“当前文件夹内文件/文件夹的所属用户”（另有当前账号恒显示、已选用户恒显示）。
 * 点击用户名即时筛选（并集），再次点击取消；空选择表示不限。
 * 搜索框只对本地候选做过滤，不请求服务器其他账号。
 */
@Component
export struct OwnerUserFilterSheet {
  @Prop account: CloudAccount = createEmptyAccount();
  /** 已应用的用户 ID（父级即时更新），用于显示勾选 */
  @Prop selectedIds: string[] = [];
  /** 已应用的用户显示名（与 selectedIds 对齐） */
  @Prop selectedNames: string[] = [];
  /** 当前文件夹内的所有者候选（父级打开面板时计算一次） */
  @Prop folderOwners: ShareeItem[] = [];
  /** true 时候选用户从服务器拉取（媒体页），false 时沿用本地文件夹候选（文件页） */
  @Prop fetchFromServer: boolean = false;
  onToggleUser: (item: ShareeItem) => void = () => {};
  onClose: () => void = () => {};
  /** 清空已选用户（不限） */
  onClear: () => void = () => {};
  @State query: string = '';
  @State users: ShareeItem[] = [];
  /** 服务器候选用户 */
  @State serverUsers: ShareeItem[] = [];
  @State loading: boolean = false;
  @State errorText: string = '';
  private searchTimer: number = -1;
  private searchSeq: number = 0;

  aboutToAppear(): void {
    if (this.fetchFromServer) {
      this.loadServerUsers('');
    } else {
      this.rebuildUsers();
    }
  }

  aboutToDisappear(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
  }

  /** 从服务器加载可选用户（过滤非用户、当前账号、重复） */
  private async loadServerUsers(query: string): Promise<void> {
    this.searchSeq = this.searchSeq + 1;
    const seq: number = this.searchSeq;
    this.loading = true;
    this.errorText = '';
    try {
      const items: ShareeItem[] = await CloudService.searchSharees(this.account, query, 'file');
      if (seq !== this.searchSeq) {
        return;
      }
      const currentId: string = OwnerFilter.userId(this.account);
      const result: ShareeItem[] = [];
      const seen: Set<string> = new Set<string>();
      for (let index = 0; index < items.length; index++) {
        const item: ShareeItem = items[index];
        if (item.kind !== 'user' || item.id.length === 0 || item.id === currentId ||
          seen.has(item.id)) {
          continue;
        }
        seen.add(item.id);
        result.push(item);
      }
      this.serverUsers = result;
      this.rebuildUsers();
    } catch (error) {
      if (seq === this.searchSeq) {
        this.serverUsers = [];
        this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
        // 服务端搜索失败时仍保留当前账号与已选用户，便于取消选择
        this.rebuildUsers();
      }
    } finally {
      if (seq === this.searchSeq) {
        this.loading = false;
      }
    }
  }

  /** 服务器模式下输入防抖搜索 */
  private scheduleServerSearch(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      this.loadServerUsers(this.query);
    }, 300);
  }

  /** 当前账号对应的候选 */
  private currentAccountItem(): ShareeItem {
    return {
      id: OwnerFilter.userId(this.account),
      displayName: OwnerFilter.userName(this.account),
      shareType: 0,
      kind: 'user'
    };
  }

  /** 是否命中搜索关键词 */
  private matchesQuery(item: ShareeItem, keyword: string): boolean {
    if (keyword.length === 0) {
      return true;
    }
    return item.displayName.toLowerCase().indexOf(keyword) >= 0 ||
      item.id.toLowerCase().indexOf(keyword) >= 0;
  }

  /** 追加候选并去重（过滤非用户、当前账号、重复 id） */
  private appendUsers(result: ShareeItem[], seen: Set<string>, list: ShareeItem[],
    keyword: string): void {
    const currentId: string = OwnerFilter.userId(this.account);
    for (let index = 0; index < list.length; index++) {
      const item: ShareeItem = list[index];
      if (item.kind !== 'user' || item.id.length === 0) {
        continue;
      }
      if (item.id === currentId || seen.has(item.id)) {
        continue;
      }
      if (!this.matchesQuery(item, keyword)) {
        continue;
      }
      seen.add(item.id);
      result.push(item);
    }
  }

  /** 合并：当前账号 + 当前文件夹所有者 + 已选用户 */
  private composeUsers(): ShareeItem[] {
    const keyword: string = this.query.trim().toLowerCase();
    const result: ShareeItem[] = [];
    const seen: Set<string> = new Set<string>();
    const current: ShareeItem = this.currentAccountItem();
    if (current.id.length > 0 && this.matchesQuery(current, keyword)) {
      seen.add(current.id);
      result.push(current);
    }
    this.appendUsers(result, seen,
      this.fetchFromServer ? this.serverUsers : this.folderOwners, keyword);
    // 已选中但不在当前文件夹候选中的用户仍需显示，便于取消勾选
    for (let index = 0; index < this.selectedIds.length; index++) {
      const id: string = this.selectedIds[index];
      if (id.length === 0 || id === current.id || seen.has(id)) {
        continue;
      }
      const name: string = index < this.selectedNames.length && this.selectedNames[index].length > 0
        ? this.selectedNames[index] : id;
      const selectedItem: ShareeItem = {
        id: id,
        displayName: name,
        shareType: 0,
        kind: 'user'
      };
      if (!this.matchesQuery(selectedItem, keyword)) {
        continue;
      }
      seen.add(id);
      result.push(selectedItem);
    }
    // 排序：当前账号置顶 → 已选用户 → 其他（同组按名称）
    const hasCurrent: boolean = result.length > 0 && result[0].id === current.id;
    const head: ShareeItem[] = [];
    if (hasCurrent) {
      head.push(result[0]);
    }
    const selected: ShareeItem[] = [];
    const others: ShareeItem[] = [];
    for (let index = hasCurrent ? 1 : 0; index < result.length; index++) {
      if (this.selectedIds.indexOf(result[index].id) >= 0) {
        selected.push(result[index]);
      } else {
        others.push(result[index]);
      }
    }
    selected.sort((left: ShareeItem, right: ShareeItem): number =>
      left.displayName.localeCompare(right.displayName));
    others.sort((left: ShareeItem, right: ShareeItem): number =>
      left.displayName.localeCompare(right.displayName));
    const merged: ShareeItem[] = [];
    for (let index = 0; index < head.length; index++) {
      merged.push(head[index]);
    }
    for (let index = 0; index < selected.length; index++) {
      merged.push(selected[index]);
    }
    for (let index = 0; index < others.length; index++) {
      merged.push(others[index]);
    }
    return merged;
  }

  /** 重新合并候选项（本地） */
  private rebuildUsers(): void {
    this.users = this.composeUsers();
  }

  /** 是否已选中 */
  private isSelected(userId: string): boolean {
    return this.selectedIds.indexOf(userId) >= 0;
  }

  /** 输入变化：本地立即过滤；服务器模式再防抖补拉 */
  private onQueryChanged(value: string): void {
    this.query = value;
    this.rebuildUsers();
    if (this.fetchFromServer) {
      this.scheduleServerSearch();
    }
  }

  /** 清空搜索并保持输入框焦点 */
  private clearQuery(): void {
    this.query = '';
    this.rebuildUsers();
    this.focusSearch();
  }

  /** 聚焦搜索框 */
  private focusSearch(): void {
    try {
      this.getUIContext().getFocusController().requestFocus('owner-user-search');
    } catch (error) {
      // 聚焦失败时忽略
    }
  }

  @Builder
  UserRow(item: ShareeItem) {
    Row({ space: SHEET_ICON_GAP }) {
      Stack() {
        Text(initialsOf(item.displayName))
          .fontSize(AppType.captionLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.accent)
      }
      .width(SHEET_ICON_SIZE)
      .height(SHEET_ICON_SIZE)
      .borderRadius(SHEET_ICON_SIZE / 2)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(item.displayName)
            .fontSize(AppType.sub)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (item.id === OwnerFilter.userId(this.account)) {
            Text($r('app.string.owner_current_tag'))
              .fontSize(AppType.micro)
              .fontColor(AppTheme.textTertiary)
              .maxLines(1)
          }
        }
        .width('100%')
        Text(item.id)
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
          .opacity(0.7)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Stack() {
        if (this.isSelected(item.id)) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(AppType.bodyLg)
            .fontColor([AppTheme.accent])
        }
      }
      .width(SHEET_TRAILING_SLOT)
      .height(SHEET_TRAILING_SLOT)
      .alignContent(Alignment.Center)
    }
    .width('100%')
    .height(SHEET_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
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
        this.onToggleUser(item);
        return true;
      }
      return false;
    })
    .onClick(() => this.onToggleUser(item))
  }

  build() {
    Column({ space: 12 }) {
      FilterSheetHeader({
        title: $r('app.string.filter_owner'),
        onClose: (): void => {
          this.onClose();
        }
      })

      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.person'))
          .fontSize(AppType.bodyLg)
          .fontColor([AppTheme.textSecondary])
          .padding(6)

        TextInput({ text: this.query, placeholder: $r('app.string.user_search_placeholder') })
          .id('owner-user-search')
          .layoutWeight(1)
          .height(40)
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textPrimary)
          .placeholderColor(AppTheme.textTertiary)
          .backgroundColor(Color.Transparent)
          .borderRadius(10)
          .padding({ left: 2, right: 4 })
          .enterKeyType(EnterKeyType.Search)
          .onChange((value: string) => {
            this.onQueryChanged(value);
          })

        if (this.query.length > 0) {
          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_clear'),
            buttonSize: 24,
            iconSize: AppType.bodySm,
            buttonBackground: Color.Transparent,
            onTap: (): void => {
              this.clearQuery();
            }
          })
        }
      }
      .width('100%')
      .padding({ left: 12, right: 8 })
      .backgroundColor(AppTheme.inputBackground)
      .borderRadius(12)

      FilterChoiceRow({
        label: Strings.text($r('app.string.common_unlimited').id),
        icon: $r('sys.symbol.person'),
        symbolIcon: true,
        tintIcon: false,
        checked: this.selectedIds.length === 0,
        rowEnabled: true,
        onTap: (): void => {
          this.onClear();
        }
      })
      Divider()
        .color(AppTheme.strokeSoft)
        .margin({ left: 12, right: 12 })

      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.danger)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 4 })
      }

      if (this.loading && this.users.length === 0) {
        Text($r('app.string.loading_users'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 20 })
      } else if (this.users.length === 0 && this.errorText.length === 0) {
        Text(this.query.trim().length > 0
            ? $r('app.string.no_matching_users') : $r('app.string.user_search_hint'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 20 })
      } else {
        List() {
          ForEach(this.users, (item: ShareeItem) => {
            ListItem() {
              this.UserRow(item)
            }
          }, (item: ShareeItem): string => item.id)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .divider({ strokeWidth: 1, color: AppTheme.strokeSoft, startMargin: 54, endMargin: 12 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}
