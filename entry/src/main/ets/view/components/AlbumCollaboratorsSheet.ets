import { CloudAccount, ShareeItem, createEmptyAccount } from '../../model/Models';
import { AlbumCollaborator, PhotoAlbum, createEmptyPhotoAlbum } from '../../model/PhotoAlbum';
import { AppTheme, AppType, initialsOf } from '../../common/Theme';
import { Strings } from '../../common/Strings';
import { UiFeedback } from '../../common/UiFeedback';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { CloudService } from '../../service/CloudService';
import { AlbumShareService } from '../../service/AlbumShareService';
import {
  FilterSheetHeader,
  SHEET_ICON_SIZE,
  SHEET_LEFT_INSET,
  SHEET_RIGHT_INSET,
  SHEET_ROW_HEIGHT,
  SHEET_TRAILING_SLOT
} from './FilterSheetChrome';
import { AppIconButton } from './AppIconButton';

/** 相册协作者管理面板 */
@Component
export struct AlbumCollaboratorsSheet {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop album: PhotoAlbum = createEmptyPhotoAlbum();
  onClose: () => void = () => {};
  onChanged: () => void = () => {};
  @State collaborators: AlbumCollaborator[] = [];
  @State backend: string = 'none';
  @State supported: boolean = false;
  @State loading: boolean = true;
  @State working: boolean = false;
  @State query: string = '';
  @State results: ShareeItem[] = [];
  @State searching: boolean = false;
  @State newCanEdit: boolean = false;
  private searchTimer: number = -1;
  private searchSeq: number = 0;

  aboutToAppear(): void {
    this.load();
  }

  aboutToDisappear(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
  }

  /** 当前账号是否可管理共享 */
  private canManage(): boolean {
    return this.supported && this.album.canManageShares;
  }

  /** 加载共享能力与协作者 */
  private async load(): Promise<void> {
    this.loading = true;
    try {
      const backend: string = await AlbumShareService.probe(this.account, this.album);
      this.backend = backend;
      this.supported = backend !== 'none';
      this.collaborators = await AlbumShareService.listCollaborators(this.account, this.album);
    } catch (error) {
      this.supported = false;
      this.collaborators = this.album.collaboratorList;
    } finally {
      this.loading = false;
    }
  }

  /** 所有者显示名 */
  private ownerName(): string {
    if (this.album.ownerDisplayName.length > 0) {
      return this.album.ownerDisplayName;
    }
    if (this.album.isOwnedByMe) {
      return this.account.displayName.length > 0 ? this.account.displayName : this.account.loginName;
    }
    return this.album.ownerId;
  }

  /** 是否已是协作者 */
  private isCollaborator(item: ShareeItem): boolean {
    for (let index = 0; index < this.collaborators.length; index++) {
      if (this.collaborators[index].principalId === item.id) {
        return true;
      }
    }
    const ownerId: string = this.album.ownerId;
    return ownerId.length > 0 && item.id === ownerId;
  }

  /** 搜索可添加的用户/群组 */
  private async searchSharees(term: string): Promise<void> {
    this.searchSeq = this.searchSeq + 1;
    const seq: number = this.searchSeq;
    const keyword: string = term.trim();
    if (keyword.length === 0) {
      this.results = [];
      this.searching = false;
      return;
    }
    this.searching = true;
    try {
      let list: ShareeItem[] = [];
      try {
        list = await CloudService.searchSharees(this.account, keyword, 'album');
      } catch (error) {
        list = await CloudService.searchSharees(this.account, keyword, 'file');
      }
      if (seq !== this.searchSeq) {
        return;
      }
      const result: ShareeItem[] = [];
      for (let index = 0; index < list.length; index++) {
        const item: ShareeItem = list[index];
        if (item.id.length === 0 || item.id === this.account.userId || this.isCollaborator(item)) {
          continue;
        }
        result.push(item);
      }
      this.results = result;
    } catch (error) {
      if (seq === this.searchSeq) {
        this.results = [];
      }
    } finally {
      if (seq === this.searchSeq) {
        this.searching = false;
      }
    }
  }

  /** 输入防抖 */
  private onQueryChanged(value: string): void {
    this.query = value;
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      this.searchSharees(this.query);
    }, 300);
  }

  /** 添加协作者 */
  private async addCollaborator(item: ShareeItem): Promise<void> {
    if (this.working || !this.canManage()) {
      return;
    }
    this.working = true;
    try {
      await AlbumShareService.addCollaborator(this.account, this.album, item, this.newCanEdit);
      UiFeedback.toast(this.getUIContext(), $r('app.string.album_collaborator_added').id);
      this.query = '';
      this.results = [];
      await this.load();
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.album_share_failed').id);
    } finally {
      this.working = false;
    }
  }

  /** 更新协作者权限 */
  private async updatePermission(item: AlbumCollaborator, canEdit: boolean): Promise<void> {
    if (this.working || !this.canManage() || item.isOwner || this.backend === 'dav') {
      return;
    }
    this.working = true;
    try {
      await AlbumShareService.updateCollaborator(this.account, this.album, item, canEdit);
      await this.load();
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.album_share_failed').id);
      await this.load();
    } finally {
      this.working = false;
    }
  }

  /** 确认移除协作者 */
  private confirmRemove(item: AlbumCollaborator): void {
    if (!this.canManage() || item.isOwner) {
      return;
    }
    UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.album_remove_collaborator'),
      message: $r('app.string.album_remove_collaborator_message', item.displayName),
      confirmText: $r('app.string.common_remove'),
      danger: true
    }, (): void => {
      this.removeCollaborator(item);
    });
  }

  /** 移除协作者 */
  private async removeCollaborator(item: AlbumCollaborator): Promise<void> {
    if (this.working || !this.canManage() || item.isOwner) {
      return;
    }
    this.working = true;
    try {
      await AlbumShareService.removeCollaborator(this.account, this.album, item);
      UiFeedback.toast(this.getUIContext(), $r('app.string.album_collaborator_removed').id);
      await this.load();
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.album_share_failed').id);
    } finally {
      this.working = false;
    }
  }

  @Builder
  Avatar(name: string) {
    Stack() {
      Text(initialsOf(name))
        .fontSize(AppType.captionLg)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.accent)
    }
    .width(SHEET_ICON_SIZE)
    .height(SHEET_ICON_SIZE)
    .borderRadius(SHEET_ICON_SIZE / 2)
    .backgroundColor(AppTheme.accentSoft)
  }

  @Builder
  OwnerRow() {
    Row({ space: 10 }) {
      this.Avatar(this.ownerName())
      Column({ space: 2 }) {
        Text(this.ownerName())
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($r('app.string.album_owner_label'))
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height(SHEET_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  CollaboratorRow(item: AlbumCollaborator) {
    Row({ space: 10 }) {
      this.Avatar(item.displayName)
      Column({ space: 2 }) {
        Text(item.displayName)
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.type === 'group' ? $r('app.string.share_group') : $r('app.string.share_user'))
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.canManage()) {
        if (this.backend !== 'dav') {
          Text(item.canEdit
            ? $r('app.string.album_collaborator_can_edit') : $r('app.string.album_collaborator_readonly'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
          Toggle({ type: ToggleType.Switch, isOn: item.canEdit })
            .onChange((isOn: boolean) => {
              this.updatePermission(item, isOn);
            })
        }
        Stack() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(AppType.bodySm)
            .fontColor([AppTheme.danger])
        }
        .width(SHEET_TRAILING_SLOT)
        .height(SHEET_TRAILING_SLOT)
        .borderRadius(SHEET_TRAILING_SLOT / 2)
        .backgroundColor(AppTheme.inputBackground)
        .focusable(true)
        .onClick(() => this.confirmRemove(item))
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.confirmRemove(item);
            return true;
          }
          return false;
        })
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
      } else if (this.backend !== 'dav') {
        Text(item.canEdit
          ? $r('app.string.album_collaborator_can_edit') : $r('app.string.album_collaborator_readonly'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textTertiary)
      }
    }
    .width('100%')
    .height(SHEET_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .border({ width: 2, color: Color.Transparent })
    .borderRadius(10)
    .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  SearchResultRow(item: ShareeItem) {
    Row({ space: 10 }) {
      this.Avatar(item.displayName)
      Column({ space: 2 }) {
        Text(item.displayName)
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.kind === 'group' ? $r('app.string.share_group') : $r('app.string.share_user'))
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      SymbolGlyph($r('sys.symbol.plus'))
        .fontSize(AppType.bodyLg)
        .fontColor([AppTheme.accent])
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 8, bottom: 8 })
    .border({ width: 2, color: Color.Transparent })
    .borderRadius(10)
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
      this.addCollaborator(item);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.addCollaborator(item);
        return true;
      }
      return false;
    })
  }

  @Builder
  AddSection() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text($r('app.string.album_add_collaborator'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textSecondary)
          .layoutWeight(1)
        if (this.backend !== 'dav') {
          Text(this.newCanEdit
            ? $r('app.string.album_collaborator_can_edit') : $r('app.string.album_collaborator_readonly'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
          Toggle({ type: ToggleType.Switch, isOn: this.newCanEdit })
            .onChange((isOn: boolean) => {
              this.newCanEdit = isOn;
            })
        }
      }
      .width('100%')

      TextInput({ text: this.query, placeholder: $r('app.string.album_collaborator_search_placeholder') })
        .height(40)
        .fontSize(AppType.sub)
        .fontColor(AppTheme.textPrimary)
        .placeholderColor(AppTheme.textTertiary)
        .backgroundColor(AppTheme.inputBackground)
        .borderRadius(10)
        .padding({ left: 12, right: 12 })
        .onChange((value: string) => {
          this.onQueryChanged(value);
        })

      if (this.searching) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(AppTheme.accent)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 8, bottom: 8 })
      } else {
        ForEach(this.results, (item: ShareeItem) => {
          this.SearchResultRow(item)
        }, (item: ShareeItem): string => `${item.kind}|${item.id}`)
      }
    }
    .width('100%')
    .padding({ top: 8 })
  }

  build() {
    Column({ space: 12 }) {
      FilterSheetHeader({
        title: $r('app.string.album_collaborators_title'),
        onClose: (): void => {
          this.onClose();
        }
      })

      if (!this.supported && this.album.canManageShares) {
        Text($r('app.string.album_share_unsupported'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textSecondary)
          .width('100%')
          .padding({ top: 8, bottom: 8 })
      }

      if (this.loading) {
        Row() {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(AppTheme.accent)
        }
        .width('100%')
        .justifyContent(FlexAlign.Start)
        .padding({ top: 16 })
      } else {
        Scroll() {
          Column({ space: 0 }) {
            this.OwnerRow()
            Divider()
              .color(AppTheme.strokeSoft)
              .margin({ left: 12, right: 12 })
            if (this.collaborators.length === 0) {
              Text($r('app.string.album_no_collaborators'))
                .fontSize(AppType.captionLg)
                .fontColor(AppTheme.textTertiary)
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding({ top: 16, bottom: 16 })
            } else {
              ForEach(this.collaborators, (item: AlbumCollaborator) => {
                this.CollaboratorRow(item)
              }, (item: AlbumCollaborator): string => item.shareId.length > 0
                ? item.shareId : item.principalId)
            }
            if (this.canManage()) {
              Divider()
                .color(AppTheme.strokeSoft)
                .margin({ left: 12, right: 12 })
              this.AddSection()
            }
          }
          .width('100%')
          .justifyContent(FlexAlign.Start)
          .alignItems(HorizontalAlign.Start)
          .borderRadius(14)
          .backgroundColor(AppTheme.surfaceCard)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}
