/**
 * 通用云端目录选择器。
 * 单选：面包屑导航 + 逐行单选钮 + 底部目标栏，支持新建文件夹。
 * 多选：保持原「目录范围」交互（复选框 + 使用此范围）。
 */

import { Strings } from '../../common/Strings';
import { Formatters } from '../../common/Formatters';
import { CloudAccount, CloudFile, createEmptyAccount } from '../../model/Models';
import { MediaScope } from '../../model/MediaScope';
import { CloudService } from '../../service/CloudService';
import { DavListing } from '../../service/DavParser';
import { AppTheme, AppType } from '../../common/Theme';
import { OwnerFilter } from '../../common/OwnerFilter';
import { ErrorMapper } from '../../common/ErrorMapper';
import { UiFeedback } from '../../common/UiFeedback';
import { scrollBarState, setHandCursor, centerSheet } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { folderIconOf, folderVisualOf, FolderVisualState } from '../../common/FileIcons';
import { canCreateAny, canCreateFile, canCreateFolder } from '../../common/FilePermissions';
import { AppIconButton } from './AppIconButton';
import {
  FilterChoiceRow,
  SHEET_ICON_GAP,
  SHEET_ICON_SIZE,
  SHEET_LEFT_INSET,
  SHEET_RIGHT_INSET,
  SHEET_ROW_HEIGHT,
  SHEET_TRAILING_SLOT
} from './FilterSheetChrome';
import { TextPromptDialog } from './CommonViews';

/** 目录选择器 */
@Component
export struct FolderPickerSheet {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop title: ResourceStr = $r('app.string.backup_select_folder_title');
  @Prop initialPath: string = '';
  @Prop initialPaths: string[] = [];
  /** 默认备份目录名；非空时单选态顶部显示“使用默认文件夹”入口 */
  @Prop defaultFolderName: string = '';
  /** 目标目录需要允许创建文件（移动/复制文件） */
  @Prop needsFileCreate: boolean = false;
  /** 目标目录需要允许创建文件夹（移动/复制文件夹） */
  @Prop needsFolderCreate: boolean = false;
  @Prop rootLabel: ResourceStr = $r('app.string.backup_whole_account');
  @Prop initialScopeMode: string = 'all';
  @Prop showScopeRoots: boolean = false;
  @Prop multiSelect: boolean = false;
  @Prop embedded: boolean = false;
  /** 所有者筛选模式：all / mine / user */
  @Prop ownerMode: string = 'all';
  /** 指定用户所有者过滤；为空表示不按指定用户过滤 */
  @Prop ownerIds: string[] = [];
  @Prop ownerNames: string[] = [];
  /** 非空时覆盖底部确认按钮文案 */
  @Prop confirmText: string = '';
  /** 进入子目录后是否显示列表顶部的根目录行 */
  @Prop showRootRow: boolean = true;
  /** 是否显示标题栏「新建文件夹」入口（目录范围筛选场景关闭） */
  @Prop showCreateFolder: boolean = true;
  /** facet 候选目录（facetReady=true 时仅展示这些目录及当前已选根） */
  @Prop allowedFolderPaths: string[] = [];
  @Prop facetReady: boolean = false;
  @Prop facetRefreshing: boolean = false;
  @Prop facetIncomplete: boolean = false;
  onSelect: (path: string) => void = () => {};
  onSelectScope: (paths: string[], scope: string) => void = () => {};
  onCancel: () => void = () => {};
  @State browsePath: string = '';
  @State scopeMode: string = 'all';
  @State selectedPaths: string[] = [];
  /** 单选目标目录（与浏览路径分离，可选中子目录而不进入） */
  @State selectedPath: string = '';
  @State folders: CloudFile[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State creatingFolder: boolean = false;
  /** 系统原生新建文件夹弹窗控制器 */
  private createFolderController: CustomDialogController = new CustomDialogController({
    builder: this.createFolderDialogBuilder,
    alignment: DialogAlignment.Center,
    autoCancel: true,
    customStyle: true,
    cancel: (): void => {
      this.closeCreateFolderPrompt();
    }
  });
  /** 多选态：是否展示已选目录管理小面板 */
  @State showSelectedPanel: boolean = false;
  /** 当前浏览目录自身的 oc:permissions */
  @State currentPermissions: string = '';
  /** 当前目录权限是否已成功加载 */
  @State currentPermissionsLoaded: boolean = false;
  /** 目录加载序号，避免快速切换时旧响应覆盖新目录 */
  private loadSeq: number = 0;
  /** 当前浏览目录的文件夹视觉状态，供子目录图标继承 */
  @State currentFolderState: FolderVisualState = FolderVisualState.Normal;
  /** 已访问目录的视觉状态缓存 */
  private stateByPath: Map<string, FolderVisualState> = new Map<string, FolderVisualState>();
  @StorageProp('windowWidth') windowWidth: number = 360;
  /** 非 embedded 时系统底部弹窗显隐 */
  @State sheetVisible: boolean = false;
  /** 是否通过确认按钮关闭，用于区分下滑/遮罩取消 */
  private confirmed: boolean = false;

  /** 宽屏使用居中弹窗，手机使用底部弹窗 */
  private isWideSheet(): boolean {
    return centerSheet(this.windowWidth);
  }

  aboutToAppear(): void {
    this.scopeMode = this.initialScopeMode;
    this.selectedPaths = MediaScope.normalize(this.initialPaths);
    if (this.selectedPaths.length === 0 && this.initialPath.trim().length > 0) {
      this.selectedPaths = MediaScope.normalize([this.initialPath]);
    }
    let path: string = this.initialPath;
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (!this.multiSelect) {
      this.selectedPath = path;
    }
    this.stateByPath.set('', FolderVisualState.Normal);
    if (path.length > 0) {
      this.stateByPath.set(path, FolderVisualState.Normal);
    }
    this.load(path);
    this.sheetVisible = true;
  }

  /** 加载子目录 */
  private async load(path: string): Promise<void> {
    this.loadSeq = this.loadSeq + 1;
    const seq: number = this.loadSeq;
    this.browsePath = path;
    const cached: FolderVisualState | undefined = this.stateByPath.get(path);
    this.currentFolderState = cached === undefined ? FolderVisualState.Normal : cached;
    if (!this.multiSelect) {
      this.selectedPath = path;
    }
    this.loading = true;
    this.errorText = '';
    this.currentPermissions = '';
    this.currentPermissionsLoaded = false;
    try {
      const listing: DavListing = await CloudService.listFolderDetail(this.account, path);
      if (seq !== this.loadSeq) {
        return;
      }
      this.currentPermissions = listing.permissions;
      this.currentPermissionsLoaded = true;
      const items: CloudFile[] = listing.files;
      const result: CloudFile[] = [];
      for (let index = 0; index < items.length; index++) {
        if (!items[index].isDir) {
          continue;
        }
        if (!this.matchesOwner(items[index])) {
          continue;
        }
        result.push(items[index]);
      }
      result.sort((left: CloudFile, right: CloudFile): number =>
        Formatters.compareNames(left.name, right.name));
      this.folders = result;
      this.browsePath = path;
    } catch (error) {
      if (seq !== this.loadSeq) {
        return;
      }
      this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  /** 目录是否可写（可创建子项）；权限串为空时保守放行 */
  private isFolderWritable(folder: CloudFile): boolean {
    if (!this.needsFileCreate && !this.needsFolderCreate) {
      return canCreateAny(folder.permissions);
    }
    let allowed: boolean = true;
    if (this.needsFileCreate) {
      allowed = allowed && canCreateFile(folder.permissions);
    }
    if (this.needsFolderCreate) {
      allowed = allowed && canCreateFolder(folder.permissions);
    }
    return allowed;
  }

  /** 当前浏览目录是否允许新建文件夹 */
  private canCreateFolderHere(): boolean {
    return this.currentPermissionsLoaded && !this.loading && canCreateFolder(this.currentPermissions);
  }

  /** 单选目标是否需要创建子项权限 */
  private currentTargetNeedsCreate(): boolean {
    return !this.multiSelect && !this.showScopeRoots &&
      (this.needsFileCreate || this.needsFolderCreate);
  }

  /** 当前目录是否满足目标创建需求 */
  private currentTargetWritable(): boolean {
    if (!this.currentTargetNeedsCreate()) {
      return true;
    }
    if (!this.currentPermissionsLoaded || this.loading) {
      return false;
    }
    let allowed: boolean = true;
    if (this.needsFileCreate) {
      allowed = allowed && canCreateFile(this.currentPermissions);
    }
    if (this.needsFolderCreate) {
      allowed = allowed && canCreateFolder(this.currentPermissions);
    }
    return allowed;
  }

  /** 默认备份目录需要当前目录可建文件夹且可写文件；默认目录尚未创建时允许尝试 */
  private canSelectDefaultFolder(): boolean {
    if (this.browsePath === this.defaultFolderName && !this.currentPermissionsLoaded &&
      this.errorText.length > 0) {
      return true;
    }
    return this.canCreateFolderHere() && this.currentTargetWritable();
  }

  /** 当前选择是否可确认 */
  private canConfirmSelection(): boolean {
    if (this.multiSelect || this.showScopeRoots) {
      return !this.loading && this.errorText.length === 0;
    }
    if (this.defaultFolderName.length > 0 && this.selectedPath === this.defaultFolderName) {
      return this.canSelectDefaultFolder();
    }
    if (this.selectedPath === this.browsePath) {
      return this.currentTargetWritable();
    }
    const childPrefix: string = this.browsePath.length > 0 ? `${this.browsePath}/` : '';
    return this.selectedPath.startsWith(childPrefix);
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 父目录路径 */
  private parentOf(path: string): string {
    const index: number = path.lastIndexOf('/');
    return index >= 0 ? path.substring(0, index) : '';
  }

  /** 进入目录（记录继承状态；单选进入只读目录时目标回退父目录） */
  private openFolder(folder: CloudFile): void {
    const next: FolderVisualState = folderVisualOf(folder, this.currentFolderState);
    this.stateByPath.set(folder.path, next);
    this.load(folder.path);
    if (!this.multiSelect && !this.isFolderWritable(folder)) {
      this.selectedPath = this.parentOf(folder.path);
    }
  }

  /** 单选：直接选中某目录（不导航，只读目录不可选） */
  private selectFolder(folder: CloudFile): void {
    if (!this.isFolderWritable(folder)) {
      return;
    }
    this.selectedPath = folder.path;
  }

  /** 选择默认备份目录（不导航，确认时缺失则静默创建） */
  private selectDefaultFolder(): void {
    if (!this.canSelectDefaultFolder()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    this.selectedPath = this.defaultFolderName;
  }

  /** 单选确认按钮文案 */
  private singleConfirmLabel(): ResourceStr {
    if (this.confirmText.length > 0) {
      return this.confirmText;
    }
    return $r('app.string.folder_use_current');
  }

  /** 面包屑累计路径层级（首项为空串代表根） */
  private pathLevels(): string[] {
    const result: string[] = [''];
    if (this.browsePath.length === 0) {
      return result;
    }
    const parts: string[] = this.browsePath.split('/');
    let acc: string = '';
    for (let index = 0; index < parts.length; index++) {
      if (parts[index].length === 0) {
        continue;
      }
      acc = acc.length === 0 ? parts[index] : `${acc}/${parts[index]}`;
      result.push(acc);
    }
    return result;
  }

  /** 面包屑单级显示名 */
  private levelName(level: string): string {
    if (level.length === 0) {
      return this.textOf(this.rootLabel);
    }
    return level.substring(level.lastIndexOf('/') + 1);
  }

  /** 是否当前面包屑最后一级 */
  private isLastLevel(level: string): boolean {
    const levels: string[] = this.pathLevels();
    return levels.length > 0 && levels[levels.length - 1] === level;
  }

  /** 行是否处于选中态（单选用 selectedPath，多选用 selectedPaths） */
  private isRowSelected(path: string): boolean {
    if (this.multiSelect) {
      return this.isSelected(path);
    }
    return this.selectedPath === path;
  }

  @Builder
  /** 新建文件夹弹窗内容（供 CustomDialogController 引用） */
  createFolderDialogBuilder() {
    TextPromptDialog({
      dialogTitle: $r('app.string.action_new_folder'),
      placeholder: $r('app.string.placeholder_folder_name'),
      confirmLabel: $r('app.string.action_create'),
      titleIcon: $r('app.media.ic_ft_folder'),
      onCancel: (): void => {
        this.closeCreateFolderPrompt();
      },
      onConfirm: (value: string): void => {
        this.confirmCreateFolderPrompt(value);
      }
    })
  }

  /** 打开新建文件夹弹窗 */
  private openCreateFolderPrompt(): void {
    if (!this.canCreateFolderHere()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    this.creatingFolder = true;
    this.createFolderController.open();
  }

  /** 关闭新建文件夹弹窗 */
  private closeCreateFolderPrompt(): void {
    this.createFolderController.close();
    this.creatingFolder = false;
  }

  /** 确认新建文件夹 */
  private confirmCreateFolderPrompt(value: string): void {
    this.createFolderController.close();
    this.createFolder(value);
  }

  /** 新建文件夹：创建后刷新并进入新目录 */
  private async createFolder(name: string): Promise<void> {
    if (!this.canCreateFolderHere()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    const clean: string = name.trim();
    if (clean.length === 0 || clean.indexOf('/') >= 0) {
      return;
    }
    const child: string = this.browsePath.length > 0 ? `${this.browsePath}/${clean}` : clean;
    try {
      await CloudService.createFolder(this.account, child);
      this.creatingFolder = false;
      await this.load(child);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_create').id);
    }
  }

  /** 实际所有者模式（兼容旧调用只传 ownerIds/scopeMode） */
  private effectiveOwnerMode(): string {
    if (this.ownerMode !== 'all') {
      return this.ownerMode;
    }
    if (this.ownerIds.length > 0) {
      return 'user';
    }
    return this.scopeMode === 'personal' ? 'mine' : 'all';
  }

  /** 目录是否命中当前所有者范围 */
  private matchesOwner(folder: CloudFile): boolean {
    return OwnerFilter.matches(this.account, folder.ownerId, folder.ownerDisplayName,
      this.effectiveOwnerMode(), this.ownerIds, this.ownerNames);
  }

  /** 目录是否在 facet 候选范围内 */
  private isFolderAllowed(path: string): boolean {
    // 候选未就绪/刷新中/不完整/为空时不限制，避免把扫描未覆盖的文件夹错误隐藏
    if (!this.facetReady || this.facetRefreshing || this.facetIncomplete ||
      this.allowedFolderPaths.length === 0) {
      return true;
    }
    if (this.allowedFolderPaths.indexOf(path) >= 0) {
      return true;
    }
    // 已选中的根始终可导航
    for (let index = 0; index < this.selectedPaths.length; index++) {
      if (MediaScope.contains(path, this.selectedPaths[index])) {
        return true;
      }
    }
    return false;
  }

  /** 当前浏览目录下、命中 facet 候选的子目录 */
  private visibleFolders(): CloudFile[] {
    const result: CloudFile[] = [];
    for (let index = 0; index < this.folders.length; index++) {
      if (this.isFolderAllowed(this.folders[index].path)) {
        result.push(this.folders[index]);
      }
    }
    return result;
  }

  /** 清空选择并回到目录根 */
  private resetToRoot(): void {
    if (this.multiSelect) {
      this.selectedPaths = [];
    }
    this.load('');
  }

  /** 返回上一级 */
  private goParent(): void {
    if (this.browsePath.length === 0) {
      return;
    }
    const index: number = this.browsePath.lastIndexOf('/');
    this.load(index >= 0 ? this.browsePath.substring(0, index) : '');
  }

  /** 是否精确选中 */
  private isSelected(path: string): boolean {
    return this.selectedPaths.indexOf(path) >= 0;
  }

  /** 是否有更短的已选父目录覆盖此路径 */
  private hasSelectedAncestor(path: string): boolean {
    for (let index = 0; index < this.selectedPaths.length; index++) {
      if (this.selectedPaths[index] !== path &&
        MediaScope.contains(this.selectedPaths[index], path)) {
        return true;
      }
    }
    return false;
  }

  /** 勾选/取消文件夹，父子路径自动折叠 */
  private togglePath(path: string): void {
    const normalized: string[] = MediaScope.normalize([path]);
    if (normalized.length === 0) {
      return;
    }
    const value: string = normalized[0];
    if (this.selectedPaths.indexOf(value) >= 0) {
      const next: string[] = [];
      for (let index = 0; index < this.selectedPaths.length; index++) {
        if (this.selectedPaths[index] !== value) {
          next.push(this.selectedPaths[index]);
        }
      }
      this.selectedPaths = MediaScope.normalize(next);
      return;
    }
    for (let index = 0; index < this.selectedPaths.length; index++) {
      if (MediaScope.contains(this.selectedPaths[index], value)) {
        return;
      }
    }
    const next: string[] = [];
    for (let index = 0; index < this.selectedPaths.length; index++) {
      next.push(this.selectedPaths[index]);
    }
    next.push(value);
    this.selectedPaths = MediaScope.normalize(next);
  }

  /** 从已选范围移除某个目录 */
  private removeSelectedPath(path: string): void {
    const next: string[] = [];
    for (let index = 0; index < this.selectedPaths.length; index++) {
      if (this.selectedPaths[index] !== path) {
        next.push(this.selectedPaths[index]);
      }
    }
    this.selectedPaths = MediaScope.normalize(next);
  }

  /** 多选确认按钮文案：空选=整个范围，否则显示数量 */
  private confirmLabel(): string {
    if (this.selectedPaths.length === 0) {
      return Strings.text($r('app.string.folder_use_whole_scope').id);
    }
    return `${Strings.text($r('app.string.scope_use_this').id)}（${this.selectedPaths.length}）`;
  }

  /** 确认选择 */
  private confirm(): void {
    if (!this.canConfirmSelection()) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    this.confirmed = true;
    if (this.multiSelect) {
      this.onSelectScope(this.selectedPaths, this.scopeMode);
      return;
    }
    if (this.showScopeRoots) {
      this.onSelectScope(this.browsePath.trim().length > 0 ? [this.browsePath] : [],
        this.scopeMode);
      return;
    }
    this.onSelect(this.selectedPath);
  }

  /** 把 ResourceStr 解析为字符串 */
  private textOf(value: ResourceStr): string {
    return typeof value === 'string' ? value : Strings.text(value.id);
  }

  /** 当前范围模式的显示名 */
  private scopeLabel(): string {
    if (!this.showScopeRoots) {
      return this.textOf(this.rootLabel);
    }
    return this.scopeMode === 'personal'
      ? Strings.text($r('app.string.media_scope_personal').id) : Strings.text($r('app.string.media_scope_all').id);
  }

  /** 当前选择名称 */
  private currentName(): string {
    if (this.browsePath.length === 0) {
      return this.scopeLabel();
    }
    const index: number = this.browsePath.lastIndexOf('/');
    return this.browsePath.substring(index + 1);
  }

  /** 当前选择完整路径 */
  private currentPath(): string {
    return this.browsePath.length === 0
      ? this.scopeLabel() : `${this.scopeLabel()} / ${this.browsePath}`;
  }

  /** 多选范围卡片标题 */
  private rangeCardTitle(): string {
    if (this.multiSelect) {
      if (this.selectedPaths.length > 0) {
        return Strings.plural($r('app.plural.folder_selected_n').id,
          this.selectedPaths.length, [this.selectedPaths.length]);
      }
      return this.showScopeRoots
      ? Strings.text($r('app.string.folder_all_dirs').id) : this.textOf(this.rootLabel);
    }
    return this.currentName();
  }

  /** 多选范围卡片副标题 */
  private rangeCardSubtitle(): string {
    if (this.multiSelect) {
      return this.selectedPaths.length === 0
        ? '' : MediaScope.names(this.selectedPaths, 2);
    }
    return this.currentPath() !== this.currentName() ? this.currentPath() : '';
  }

  /** 多选范围卡片是否显示勾选 */
  private rangeCardChecked(): boolean {
    return !this.multiSelect || this.selectedPaths.length === 0;
  }

  @Builder
  /** 范围模式胶囊 */
  ScopePill(label: string, icon: Resource, scope: string) {
    Row({ space: 6 }) {
      SymbolGlyph(icon)
        .fontSize(AppType.body)
        .fontColor([this.scopeMode === scope ? Color.White : AppTheme.textSecondary])
      Text(label)
        .fontSize(AppType.sub)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.scopeMode === scope ? Color.White : AppTheme.textSecondary)
        .maxLines(1)
    }
    .height(34)
    .padding({ left: 14, right: 14 })
    .borderRadius(17)
    .backgroundColor(this.scopeMode === scope ? AppTheme.accentDeep : AppTheme.inputBackground)
    .border({ width: 1,
      color: this.scopeMode === scope ? AppTheme.accentDeep : AppTheme.strokeSoft })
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
        this.scopeMode = scope;
        this.load('');
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.scopeMode = scope;
      this.load('');
    })
  }

  @Builder
  /** 单选面包屑导航 */
  Breadcrumb() {
    Scroll() {
      Row({ space: 6 }) {
        ForEach(this.pathLevels(), (level: string, index: number) => {
          if (index > 0) {
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(AppType.iconChevron)
              .fontColor([AppTheme.textTertiary])
          }
          Row({ space: 4 }) {
            Image(this.isLastLevel(level) ? $r('app.media.ic_ft_folder') : $r('app.media.ic_folder'))
              .width(16)
              .height(16)
              .fillColor(this.isLastLevel(level) ? AppTheme.accent : AppTheme.textSecondary)
            Text(this.levelName(level))
              .fontSize(AppType.captionLg)
              .fontWeight(this.isLastLevel(level) ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.isLastLevel(level) ? AppTheme.textPrimary : AppTheme.textSecondary)
              .maxLines(1)
          }
          .padding({ left: 4, right: 4, top: 4, bottom: 4 })
          .onClick(() => this.load(level))
        }, (level: string): string => `crumb-${level}`)
      }
      .padding({ left: 2, right: 2 })
    }
    .width('100%')
    .height(36)
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .padding({ left: 8, right: 8 })
    .borderRadius(18)
    .backgroundColor(AppTheme.inputBackground)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @Builder
  /** 单选态：使用默认文件夹入口 */
  DefaultFolderRow() {
    Row({ space: SHEET_ICON_GAP }) {
      Stack() {
        Image($r('app.media.ic_ft_folder'))
          .width(20)
          .height(20)
          .fillColor(AppTheme.accent)
      }
      .width(SHEET_ICON_SIZE)
      .height(SHEET_ICON_SIZE)
      .borderRadius(SHEET_ICON_SIZE / 2)
      .backgroundColor(AppTheme.accentSoft)

      Text($r('app.string.folder_use_default', this.defaultFolderName))
        .fontSize(AppType.sub)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.selectedPath === this.defaultFolderName ? AppTheme.accent : AppTheme.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Stack() {
        if (this.selectedPath === this.defaultFolderName) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(AppType.bodySm)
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
    .borderRadius(12)
    .backgroundColor(this.selectedPath === this.defaultFolderName
      ? AppTheme.accentFaint : AppTheme.surfaceCard)
    .border({ width: 1,
      color: this.selectedPath === this.defaultFolderName ? AppTheme.accent : AppTheme.strokeSoft })
    .opacity(this.canSelectDefaultFolder() ? 1 : 0.4)
    .focusable(this.canSelectDefaultFolder())
    .hoverEffect(this.canSelectDefaultFolder() ? HoverEffect.Highlight : HoverEffect.None)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && this.canSelectDefaultFolder());
    })
    .onClick(() => this.selectDefaultFolder())
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.selectDefaultFolder();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 多选范围：整个账号（清空已选） */
  AllScopeRow() {
    FilterChoiceRow({
      label: this.textOf(this.rootLabel),
      icon: $r('sys.symbol.folder'),
      symbolIcon: true,
      tintIcon: false,
      checked: this.selectedPaths.length === 0,
      rowEnabled: true,
      onTap: (): void => {
        this.selectedPaths = [];
      }
    })
  }

  @Builder
  /** 目录行 */
  FolderRow(folder: CloudFile) {
    Row({ space: 8 }) {
      Row({ space: SHEET_ICON_GAP }) {
        Stack() {
          Image(folderIconOf(folder, this.currentFolderState))
            .width(20)
            .height(20)
            .fillColor(AppTheme.accent)
        }
        .width(SHEET_ICON_SIZE)
        .height(SHEET_ICON_SIZE)
        .borderRadius(SHEET_ICON_SIZE / 2)
        .backgroundColor(AppTheme.accentSoft)

        Text(folder.name)
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .layoutWeight(1)
      .onClick(() => this.openFolder(folder))

      if (!this.showScopeRoots) {
        Stack() {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(AppType.iconChevron)
            .fontColor([AppTheme.textTertiary])
        }
        .width(SHEET_TRAILING_SLOT)
        .height(SHEET_TRAILING_SLOT)
        .alignContent(Alignment.Center)
        .onClick(() => this.openFolder(folder))
      }

      if (this.multiSelect && !this.hasSelectedAncestor(folder.path)) {
        Stack() {
          if (this.isSelected(folder.path)) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(AppType.bodySm)
              .fontColor([Color.White])
          }
        }
        .width(20)
        .height(20)
        .responseRegion({ x: -10, y: -10, width: 40, height: 40 })
        .borderRadius(10)
        .backgroundColor(this.isSelected(folder.path) ? AppTheme.accent : AppTheme.inputBackground)
        .border({ width: 1,
          color: this.isSelected(folder.path) ? AppTheme.accent : AppTheme.textTertiary })
        .focusable(true)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.accent })
          }
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.togglePath(folder.path);
            return true;
          }
          return false;
        })
        .onClick(() => this.togglePath(folder.path))
      }

      if (!this.multiSelect) {
        if (this.isFolderWritable(folder)) {
          Stack() {
            if (this.selectedPath === folder.path) {
              Column()
                .width(12)
                .height(12)
                .borderRadius(6)
                .backgroundColor(AppTheme.accent)
            }
          }
          .width(20)
          .height(20)
          .responseRegion({ x: -10, y: -10, width: 40, height: 40 })
          .borderRadius(10)
          .backgroundColor(this.selectedPath === folder.path ? AppTheme.accentFaint : Color.Transparent)
          .border({ width: 1.5,
            color: this.selectedPath === folder.path ? AppTheme.accent : AppTheme.textTertiary })
          .onClick(() => this.selectFolder(folder))
        } else {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.lock'))
              .fontSize(AppType.bodySm)
              .fontColor([AppTheme.textTertiary])
            Text($r('app.string.folder_read_only'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textTertiary)
          }
        }
      }
    }
    .width('100%')
    .height(SHEET_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .borderRadius(12)
    .backgroundColor(this.isRowSelected(folder.path) ? AppTheme.accentFaint : AppTheme.surfaceCard)
    .border({ width: 1,
      color: this.isRowSelected(folder.path) ? AppTheme.accent : AppTheme.surfaceCard })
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
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.openFolder(folder);
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 当前路径面包屑 */
  PathPill() {
    Row({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.folder'))
        .fontSize(AppType.bodySm)
        .fontColor([AppTheme.textSecondary])
      Text(this.currentPath())
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(32)
    .padding({ left: 12, right: 12 })
    .borderRadius(16)
    .backgroundColor(AppTheme.inputBackground)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }


  @Builder
  /** 单选态：当前范围卡片（仅多选沿用） */
  ScopeCard() {
    Column({ space: 6 }) {
      Text($r('app.string.folder_current_scope'))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textTertiary)
        .width('100%')
      Row({ space: 10 }) {
        Image(this.selectedPaths.length > 0 || this.browsePath.length > 0
          ? $r('app.media.ic_folder') : $r('app.media.ic_ft_folder'))
          .width(22)
          .height(22)
          .fillColor(AppTheme.accent)
        Column({ space: 2 }) {
          Text(this.rangeCardTitle())
            .fontSize(AppType.bodySm)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (this.rangeCardSubtitle().length > 0) {
            Row({ space: 8 }) {
              Text(this.rangeCardSubtitle())
                .fontSize(AppType.caption)
                .fontColor(AppTheme.textTertiary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (this.selectedPaths.length > 0) {
                Text($r('app.string.action_clear_all'))
                  .fontSize(AppType.caption)
                  .fontColor(AppTheme.accent)
                  .onClick(() => this.resetToRoot())
              }
            }
            .width('100%')
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (this.rangeCardChecked()) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(AppType.titleMd)
            .fontColor([AppTheme.accent])
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(14)
    .backgroundColor(AppTheme.accentFaint)
    .border({ width: 1, color: AppTheme.accent })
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
    .onClick(() => {
      this.resetToRoot();
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.resetToRoot();
        return true;
      }
      return false;
    })
  }

  @Builder
  /** 单选态：目录加载失败/缺失的友好空态 */
  ErrorState() {
    Column({ space: 10 }) {
      Text(this.errorText)
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.textSecondary)
        .width('100%')
      Row({ space: 10 }) {
        Button($r('app.string.common_retry'))
          .layoutWeight(1)
          .height(40)
          .fontSize(AppType.bodySm)
          .fontColor(AppTheme.textPrimary)
          .backgroundColor(AppTheme.inputBackground)
          .borderRadius(12)
          .onClick(() => {
            this.load(this.browsePath);
          })
        Button($r('app.string.action_new_folder'))
          .layoutWeight(1)
          .height(40)
          .fontSize(AppType.bodySm)
          .fontColor(Color.White)
          .backgroundColor(AppTheme.accent)
          .borderRadius(12)
          .enabled(this.canCreateFolderHere())
          .onClick(() => {
            if (!this.canCreateFolderHere()) {
              this.toast(Strings.text($r('app.string.permission_action_denied').id));
              return;
            }
            this.openCreateFolderPrompt();
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 12, bottom: 12 })
    .borderRadius(14)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @Builder
  /** 单选态：底部操作栏 */
  TargetBar() {
    Button(this.singleConfirmLabel())
      .width('100%')
      .height(42)
      .fontSize(AppType.bodySm)
      .fontColor(Color.White)
      .backgroundColor(AppTheme.accent)
      .borderRadius(14)
      .opacity(this.canConfirmSelection() ? 1 : 0.5)
      .enabled(this.canConfirmSelection())
      .onClick(() => this.confirm())
  }

  @Builder
  /** 多选态：底部已选汇总（纯文本，仅 N>0 显示） */
  ScopeSummaryRow() {
    if (this.selectedPaths.length > 0) {
      Row({ space: 8 }) {
        Text(Strings.plural($r('app.plural.folder_selected_n').id,
          this.selectedPaths.length, [this.selectedPaths.length]))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text($r('app.string.scope_view_selected'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.accent)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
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
          .onClick(() => {
            this.showSelectedPanel = true;
          })
      }
      .width('100%')
      .height(34)
      .padding({ left: 2, right: 2 })
    }
  }

  @Builder
  /** 多选态：已选目录管理小面板 */
  SelectedPanel() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(8, 20, 36, 0.28)')
        .onClick(() => {
          this.showSelectedPanel = false;
        })

      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Text($r('app.string.scope_selected_title'))
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .layoutWeight(1)
          Text(Strings.plural($r('app.plural.folder_selected_n').id,
            this.selectedPaths.length, [this.selectedPaths.length]))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textSecondary)
          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_close'),
            buttonSize: 30,
            iconSize: AppType.bodySm,
            buttonBackground: AppTheme.inputBackground,
            onTap: (): void => {
              this.showSelectedPanel = false;
            }
          })
        }
        .width('100%')

        if (this.selectedPaths.length === 0) {
          Text($r('app.string.folder_all_dirs'))
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 16, bottom: 16 })
        } else {
          List({ space: 6 }) {
            ForEach(this.selectedPaths, (path: string) => {
              ListItem() {
                Row({ space: 10 }) {
                  Image($r('app.media.ic_folder'))
                    .width(20)
                    .height(20)
                    .fillColor(AppTheme.accent)
                  Column({ space: 2 }) {
                    Text(MediaScope.displayName(path))
                      .fontSize(AppType.sub)
                      .fontColor(AppTheme.textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(path)
                      .fontSize(AppType.micro)
                      .fontColor(AppTheme.textTertiary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  AppIconButton({
                    icon: $r('sys.symbol.xmark'),
                    label: $r('app.string.common_clear'),
                    buttonSize: 26,
                    iconSize: AppType.bodySm,
                    buttonBackground: Color.Transparent,
                    onTap: (): void => {
                      this.removeSelectedPath(path);
                    }
                  })
                }
                .width('100%')
                .padding({ left: 10, right: 8, top: 8, bottom: 8 })
                .borderRadius(12)
                .backgroundColor(AppTheme.surfaceCard)
              }
            }, (path: string): string => `sel-${path}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
        }

        Row({ space: 10 }) {
          Button($r('app.string.action_clear_all'))
            .layoutWeight(1)
            .height(42)
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.accent)
            .backgroundColor(AppTheme.inputBackground)
            .borderRadius(14)
            .enabled(this.selectedPaths.length > 0)
            .opacity(this.selectedPaths.length > 0 ? 1 : 0.5)
            .onClick(() => {
              this.selectedPaths = [];
            })
          Button($r('app.string.action_done'))
            .layoutWeight(1)
            .height(42)
            .fontSize(AppType.bodySm)
            .fontColor(Color.White)
            .backgroundColor(AppTheme.accent)
            .borderRadius(14)
            .onClick(() => {
              this.showSelectedPanel = false;
            })
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxHeight: 460 })
      .padding({ left: 16, right: 16, top: 16, bottom: 16 })
      .borderRadius({ topLeft: 20, topRight: 20 })
      .backgroundColor(AppTheme.pageBackground)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  Body() {
    Column({ space: 12 }) {
        Row({ space: 10 }) {
          if (this.browsePath.length > 0 && this.showScopeRoots) {
            AppIconButton({
              icon: $r('sys.symbol.chevron_left'),
              label: $r('app.string.a11y_back'),
              buttonSize: 40,
              iconSize: AppType.titleMd,
              buttonBackground: AppTheme.inputBackground,
              onTap: (): void => {
                this.goParent();
              }
            })
          }
          Text(this.title)
            .fontSize(AppType.bodyLg)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.showCreateFolder) {
            AppIconButton({
              icon: $r('sys.symbol.plus'),
              label: $r('app.string.action_new_folder'),
              buttonSize: 30,
              iconSize: AppType.bodySm,
              buttonBackground: AppTheme.inputBackground,
              disabled: !this.canCreateFolderHere(),
              onTap: (): void => {
                if (!this.canCreateFolderHere()) {
                  this.toast(Strings.text($r('app.string.permission_action_denied').id));
                  return;
                }
                this.openCreateFolderPrompt();
              }
            })
          }
          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_close'),
            buttonSize: 30,
            iconSize: AppType.bodySm,
            buttonBackground: AppTheme.inputBackground,
            onTap: (): void => {
              this.onCancel();
            }
          })
        }
        .width('100%')

        if (this.showScopeRoots) {
          Row({ space: 8 }) {
            this.ScopePill(Strings.text($r('app.string.media_scope_all').id), $r('sys.symbol.folder'), 'all')
            this.ScopePill(Strings.text($r('app.string.media_scope_personal').id), $r('sys.symbol.person'), 'personal')
          }
          .width('100%')
        }

        if (this.showScopeRoots && this.browsePath.length > 0) {
          this.PathPill()
        } else {
          this.Breadcrumb()
        }

        if (!this.multiSelect && this.defaultFolderName.length > 0) {
          this.DefaultFolderRow()
        }

        if (this.facetRefreshing) {
          Text($r('app.string.facet_refreshing'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
            .padding({ top: 6, bottom: 6 })
        }

        if (this.loading) {
          Row({ space: 8 }) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(AppTheme.accent)
            Text($r('app.string.loading_folder'))
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
          }
          .width('100%')
          .padding({ top: 12, bottom: 12 })
        } else if (this.errorText.length > 0) {
          if (this.multiSelect) {
            Column({ space: 10 }) {
              Text(this.errorText)
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.danger)
                .width('100%')
              Button($r('app.string.common_retry'))
                .height(38)
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.accent)
                .backgroundColor(AppTheme.inputBackground)
                .borderRadius(12)
                .onClick(() => {
                  this.load(this.browsePath);
                })
            }
            .width('100%')
            .padding({ top: 10, bottom: 10 })
          } else {
            this.ErrorState()
          }
        } else {
          List({ space: 6 }) {
            if (this.multiSelect) {
              ListItem() {
                this.AllScopeRow()
              }
            }
            ForEach(this.visibleFolders(), (folder: CloudFile) => {
              ListItem() {
                this.FolderRow(folder)
              }
            }, (folder: CloudFile): string => folder.path)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(scrollBarState(this.windowWidth))
          .edgeEffect(EdgeEffect.Spring)
        }

        if (this.multiSelect) {
          this.ScopeSummaryRow()
          Button(this.confirmLabel())
            .width('100%')
            .height(42)
            .fontSize(AppType.bodySm)
            .fontColor(Color.White)
            .backgroundColor(AppTheme.accent)
            .borderRadius(14)
            .onClick(() => this.confirm())
        } else {
          this.TargetBar()
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Start)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }

  @Builder
  /** 选择器内容（Body + 新建文件夹对话框），embedded 与系统弹窗共用 */
  Content() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.Body()
      if (this.multiSelect && this.showSelectedPanel) {
        this.SelectedPanel()
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    if (this.embedded) {
      this.Content()
    } else {
      Column()
        .width(0)
        .height(0)
        .bindSheet($$this.sheetVisible, this.Content, {
          preferType: SheetType.BOTTOM,
          detents: [SheetSize.MEDIUM, SheetSize.LARGE],
          dragBar: true,
          showClose: false,
          backgroundColor: AppTheme.pageBackground,
          onDisappear: (): void => {
            if (!this.confirmed) {
              this.onCancel();
            }
          }
        })
    }
  }
}
