import { UiFeedback } from '../../common/UiFeedback';
import { ErrorMapper } from '../../common/ErrorMapper';
/**
 * 相册选择面板。
 * 从服务端读取 Photos 相册，供媒体多选后批量加入；支持新建相册。
 */

import { AppTheme, AppType } from '../../common/Theme';
import {
  SHEET_ICON_GAP,
  SHEET_ICON_SIZE,
  SHEET_LEFT_INSET,
  SHEET_RIGHT_INSET,
  SHEET_ROW_HEIGHT,
  SHEET_TRAILING_SLOT
} from './FilterSheetChrome';
import { UiTokens, centerSheet, scrollBarState, setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';
import { CloudAccount, createEmptyAccount } from '../../model/Models';
import { PhotoAlbum } from '../../model/PhotoAlbum';
import { AlbumsService } from '../../service/AlbumsService';
import { EmptyState, LoadingState } from './CommonViews';
import { Strings } from '../../common/Strings';
import { albumKeyOf } from '../../common/AlbumIdentity';

/** 相册选择面板 */
@Component
export struct AlbumPickerSheet {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop selectedCount: number = 0;
  @Prop excludeAlbumName: string = '';
  /** excludeAlbumName 是否指代 sharedalbums 中的相册 */
  @Prop excludeShared: boolean = false;
  @Prop sheetTitle: string = Strings.text($r('app.string.action_add_to_album').id);
  @Prop embedded: boolean = false;
  onPick: (albumName: string, shared: boolean) => void = () => {};
  onCancel: () => void = () => {};
  @State albums: PhotoAlbum[] = [];
  @State loading: boolean = true;
  @State errorText: string = '';
  @State showCreate: boolean = false;
  @State newAlbumName: string = '';
  @State busy: boolean = false;
  @StorageProp('windowWidth') windowWidth: number = 360;

  aboutToAppear(): void {
    this.load();
  }

  /** 读取相册列表 */
  private async load(): Promise<void> {
    this.loading = true;
    this.errorText = '';
    try {
      this.albums = await AlbumsService.listAlbums(this.account);
    } catch (error) {
      this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
    } finally {
      this.loading = false;
    }
  }

  /** 可选择的相册列表 */
  private visibleAlbums(): PhotoAlbum[] {
    if (this.excludeAlbumName.length === 0) {
      return this.albums;
    }
    return this.albums.filter((album: PhotoAlbum): boolean =>
      album.name !== this.excludeAlbumName || album.sharedHome !== this.excludeShared);
  }

  /** 新建相册并选中 */
  private async createAlbum(value: string): Promise<void> {
    this.showCreate = false;
    this.newAlbumName = '';
    const name: string = value.trim();
    if (name.length < 3 || name.length > 30 || name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
      this.toast(Strings.text($r('app.string.album_validation').id));
      return;
    }
    this.busy = true;
    try {
      await AlbumsService.createAlbum(this.account, name);
      this.onPick(name, false);
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_album_create').id);
    } finally {
      this.busy = false;
    }
  }

  /** 轻提示 */
  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  @Builder
  /** 相册行 */
  AlbumRow(album: PhotoAlbum) {
    Row({ space: SHEET_ICON_GAP }) {
      Stack() {
        Image($r('app.media.ic_album'))
          .width(20)
          .height(20)
          .fillColor(AppTheme.accent)
      }
      .width(SHEET_ICON_SIZE)
      .height(SHEET_ICON_SIZE)
      .borderRadius(SHEET_ICON_SIZE / 2)
      .backgroundColor(AppTheme.accentFaint)

      Column({ space: 2 }) {
        Text(album.name)
          .fontSize(AppType.sub)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(Strings.plural($r('app.plural.album_items_count').id, album.itemCount, [album.itemCount]))
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Stack() {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(AppType.iconChevron)
          .fontColor([AppTheme.textTertiary])
      }
      .width(SHEET_TRAILING_SLOT)
      .height(SHEET_TRAILING_SLOT)
      .alignContent(Alignment.Center)
    }
    .width('100%')
    .height(SHEET_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .borderRadius(14)
    .backgroundColor(AppTheme.surfaceCard)
    .focusable(!this.busy)
    .hoverEffect(HoverEffect.Highlight)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && !this.busy);
    })
    .onClick(() => {
      if (!this.busy) {
        this.onPick(album.name, album.sharedHome);
      }
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event) && !this.busy) {
        this.onPick(album.name, album.sharedHome);
        return true;
      }
      return false;
    })
  }

  @Builder
  Body() {
    Column({ space: 10 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(this.sheetTitle)
              .fontSize(AppType.headline)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textPrimary)
            Text(Strings.plural($r('app.plural.album_selected_media').id,
              this.selectedCount, [this.selectedCount]))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_close'),
            buttonSize: 32,
            iconSize: AppType.bodySm,
            buttonBackground: AppTheme.inputBackground,
            onTap: (): void => {
              this.onCancel();
            }
          })
        }
        .width('100%')

        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(AppType.bodyLg)
            .fontColor([Color.White])
          Text($r('app.string.album_create'))
            .fontSize(AppType.sub)
            .fontColor(Color.White)
        }
        .width('100%')
        .height(42)
        .padding({ left: 14, right: 14 })
        .borderRadius(16)
        .backgroundColor(AppTheme.accent)
        .border({ width: 2, color: Color.Transparent })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(!this.busy)
        .stateStyles({
          focused: {
            .border({ width: 2, color: Color.White })
          }
        })
        .onHover((isHover: boolean) => {
          setHandCursor(isHover && !this.busy);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (!this.busy && isActivateKey(event)) {
            this.showCreate = true;
            return true;
          }
          return false;
        })
        .onClick(() => {
          if (!this.busy) {
            this.showCreate = true;
          }
        })

        if (this.showCreate) {
          Row({ space: 8 }) {
            TextInput({ text: this.newAlbumName, placeholder: $r('app.string.album_name_placeholder') })
              .layoutWeight(1)
              .height(40)
              .fontSize(AppType.sub)
              .backgroundColor(AppTheme.inputBackground)
              .borderRadius(12)
              .enterKeyType(EnterKeyType.Done)
              .defaultFocus(true)
              .onChange((value: string) => {
                this.newAlbumName = value;
              })
              .onSubmit(() => {
                if (!this.busy) {
                  this.createAlbum(this.newAlbumName);
                }
              })
            Button($r('app.string.common_cancel'))
              .height(40)
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.textSecondary)
              .backgroundColor(AppTheme.inputBackground)
              .borderRadius(12)
              .onClick(() => {
                this.showCreate = false;
                this.newAlbumName = '';
              })
            Button($r('app.string.action_create'))
              .height(40)
              .fontSize(AppType.captionLg)
              .fontColor(Color.White)
              .backgroundColor(AppTheme.accent)
              .borderRadius(12)
              .enabled(!this.busy)
              .onClick(() => this.createAlbum(this.newAlbumName))
          }
          .width('100%')
        }

        if (this.loading) {
          Column() {
            LoadingState({ message: $r('app.string.loading_albums') })
          }
          .width('100%')
          .height(180)
          .justifyContent(FlexAlign.Center)
        } else if (this.errorText.length > 0) {
          Column({ space: 8 }) {
            Text(this.errorText)
              .fontSize(AppType.captionLg)
              .fontColor(AppTheme.danger)
            Button($r('app.string.common_retry'))
              .height(32)
              .fontSize(AppType.captionLg)
              .backgroundColor(AppTheme.surfaceAlt)
              .fontColor(AppTheme.textPrimary)
              .onClick(() => this.load())
          }
          .width('100%')
          .height(180)
          .justifyContent(FlexAlign.Center)
        } else if (this.visibleAlbums().length === 0) {
          EmptyState({
            title: this.excludeAlbumName.length > 0
              ? $r('app.string.empty_other_albums') : $r('app.string.empty_albums'),
            subtitle: $r('app.string.empty_albums_pick_hint'),
            icon: $r('app.media.ic_album')
          })
            .width('100%')
            .height(180)
        } else {
          List({ space: 6 }) {
            ForEach(this.visibleAlbums(), (album: PhotoAlbum) => {
              ListItem() {
                this.AlbumRow(album)
              }
            }, (album: PhotoAlbum): string => albumKeyOf(album))
          }
          .width('100%')
          .height(300)
          .scrollBar(scrollBarState(this.windowWidth))
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Start)
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 16, bottom: 18 })
  }

  /** 是否使用桌面居中弹层 */
  private wideOverlay(): boolean {
    return centerSheet(this.windowWidth);
  }

  build() {
    this.Body()
  }
}
