import { UiFeedback } from '../../../common/UiFeedback';
import { Strings } from '../../../common/Strings';
/**
 * 当前账号缓存管理：安全缓存可单项或一键清理。
 */

import { AppTheme, AppType, formatBytes } from '../../../common/Theme';
import { setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';
import { CloudAccount, createEmptyAccount } from '../../../model/Models';
import { AccountCacheService, AccountCacheUsage } from '../../../service/AccountCacheService';
import { AccountStore } from '../../../service/AccountStore';

const CACHE_PREVIEW: string = 'preview';
const CACHE_AVATAR: string = 'avatar';
const CACHE_MEDIA_INDEX: string = 'media_index';
const CACHE_TRANSCODE: string = 'transcode';
const CACHE_DOWNLOAD: string = 'download';
const CACHE_INDEX: string = 'index';

/** 缓存分项行参数（@Builder 按引用传递以响应状态刷新） */
interface AccountCacheRowSpec {
  icon: Resource;
  label: ResourceStr;
  subtitle: ResourceStr;
  value: string;
  action: () => void;
}

@Component
export struct AccountCacheSection {
  @Prop @Watch('onAccountChanged') account: CloudAccount = createEmptyAccount();
  /** summary=账号详情汇总行；detail=缓存明细页 */
  @Prop mode: string = 'detail';
  @Prop @Watch('onRevisionChanged') revision: number = 0;
  onOpenDetail: () => void = () => {};
  @State usage: AccountCacheUsage = new AccountCacheUsage();
  @State loading: boolean = false;
  @State busy: boolean = false;
  /** 上次账号 id：同账号资料刷新时无需重算缓存 */
  private lastAccountId: string = '';

  aboutToAppear(): void {
    this.lastAccountId = this.account.serverUrl.length > 0 ? AccountStore.accountId(this.account) : '';
    this.refresh();
  }

  onAccountChanged(): void {
    const id: string = this.account.serverUrl.length > 0 ? AccountStore.accountId(this.account) : '';
    if (id === this.lastAccountId) {
      return;
    }
    this.lastAccountId = id;
    this.usage = new AccountCacheUsage();
    this.refresh();
  }

  onRevisionChanged(): void {
    this.refresh();
  }

  /** 刷新缓存占用 */
  private async refresh(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.account.serverUrl.length === 0) {
      return;
    }
    this.loading = true;
    try {
      this.usage = await AccountCacheService.usage(host, this.account);
    } catch (error) {
      this.usage = new AccountCacheUsage();
    } finally {
      this.loading = false;
    }
  }

  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  /** 单清确认标题 */
  private clearTitle(kind: string): ResourceStr {
    if (kind === CACHE_PREVIEW) {
      return $r('app.string.cache_clear_preview_title');
    }
    if (kind === CACHE_AVATAR) {
      return $r('app.string.cache_clear_avatar_title');
    }
    if (kind === CACHE_MEDIA_INDEX) {
      return $r('app.string.cache_clear_media_index_title');
    }
    if (kind === CACHE_TRANSCODE) {
      return $r('app.string.cache_clear_transcode_title');
    }
    if (kind === CACHE_DOWNLOAD) {
      return $r('app.string.cache_clear_download_title');
    }
    if (kind === CACHE_INDEX) {
      return $r('app.string.cache_clear_index_title');
    }
    return $r('app.string.cache_clear_generic_title');
  }

  /** 单清影响说明 */
  private clearMessage(kind: string): ResourceStr {
    if (kind === CACHE_PREVIEW) {
      return $r('app.string.cache_clear_preview_message');
    }
    if (kind === CACHE_AVATAR) {
      return $r('app.string.cache_clear_avatar_message');
    }
    if (kind === CACHE_MEDIA_INDEX) {
      return $r('app.string.cache_clear_media_index_message');
    }
    if (kind === CACHE_TRANSCODE) {
      return $r('app.string.cache_clear_transcode_message');
    }
    if (kind === CACHE_DOWNLOAD) {
      return $r('app.string.cache_clear_download_message');
    }
    if (kind === CACHE_INDEX) {
      return $r('app.string.cache_clear_index_message');
    }
    return $r('app.string.cache_clear_generic_message');
  }

  /** 二次确认单项清理 */
  private confirmClear(kind: string): void {
    if (this.busy || this.loading) {
      return;
    }
    UiFeedback.confirm(this.getUIContext(), {
      title: this.clearTitle(kind),
      message: this.clearMessage(kind),
      confirmText: $r('app.string.common_clear'),
      danger: true
    }, (): void => {
      this.runClear(kind);
    });
  }

  /** 二次确认一键清理安全缓存 */
  private confirmClearSafe(): void {
    if (this.busy || this.loading) {
      return;
    }
    UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_clear_cache_title'),
      message: $r('app.string.dialog_clear_cache_message'),
      confirmText: $r('app.string.common_clean'),
      danger: true
    }, (): void => {
      this.runClearSafe();
    });
  }

  /** 执行单项清理 */
  private async runClear(kind: string): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.busy) {
      return;
    }
    this.busy = true;
    try {
      if (kind === CACHE_PREVIEW) {
        AccountCacheService.clearPreview(host, this.account);
      } else if (kind === CACHE_AVATAR) {
        AccountCacheService.clearAvatars(host, this.account);
      } else if (kind === CACHE_MEDIA_INDEX) {
        AccountCacheService.clearActivity(host, this.account);
        await AccountCacheService.clearAlbums(host, this.account);
      } else if (kind === CACHE_TRANSCODE) {
        AccountCacheService.clearTranscodes(host, this.account);
      } else if (kind === CACHE_DOWNLOAD) {
        AccountCacheService.clearDownloads(host, this.account);
      } else if (kind === CACHE_INDEX) {
        await AccountCacheService.clearIndex(host, this.account);
      } else {
        return;
      }
      await this.refresh();
      this.toast(Strings.text($r('app.string.toast_cleared').id));
    } catch (error) {
      this.toast(Strings.text($r('app.string.toast_clear_failed').id));
    } finally {
      this.busy = false;
    }
  }

  /** 执行一键清理安全缓存 */
  private async runClearSafe(): Promise<void> {
    const host = this.getUIContext().getHostContext();
    if (host === undefined || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await AccountCacheService.clearSafe(host, this.account);
      await this.refresh();
      this.toast(Strings.text($r('app.string.toast_cache_cleared').id));
    } catch (error) {
      this.toast(Strings.text($r('app.string.toast_clean_failed').id));
    } finally {
      this.busy = false;
    }
  }

  @Builder
  /** 缓存项行 */
  CacheRow($$: AccountCacheRowSpec) {
    Row({ space: 10 }) {
      Stack() {
        SymbolGlyph($$.icon)
          .fontSize(AppType.body)
          .fontColor([AppTheme.accent])
      }
      .width(32)
      .height(32)
      .borderRadius(10)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text($$.label)
          .fontSize(AppType.bodySm)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        if (Strings.resolve($$.subtitle).length > 0) {
          Text($$.subtitle)
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text($$.value)
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textSecondary)
        .maxLines(1)

      Text($r('app.string.action_clear'))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.accent)
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .borderRadius(9)
        .backgroundColor(AppTheme.accentSoft)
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
            $$.action();
            return true;
          }
          return false;
        })
        .onClick($$.action)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @Builder
  /** 账号详情页缓存汇总行：点击进入明细 */
  SummaryRow() {
    Row({ space: 10 }) {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.archivebox'))
            .fontSize(AppType.headline)
            .fontColor([AppTheme.accent])
        }
        .width(40)
        .height(40)
        .borderRadius(14)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 2 }) {
          Text($r('app.string.settings_cache'))
            .fontSize(AppType.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary)
          Text(this.loading
              ? Strings.text($r('app.string.cache_calculating').id)
              : Strings.text($r('app.string.cache_clearable').id, [formatBytes(this.usage.totalBytes)]))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(AppType.iconChevron)
          .fontColor([AppTheme.textTertiary])
      }
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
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
        this.onOpenDetail();
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.onOpenDetail();
    })
  }

  @Builder
  /** 缓存明细卡片 */
  DetailList() {
    Column({ space: 8 }) {
      this.CacheRow({
        icon: $r('sys.symbol.picture'),
        label: $r('app.string.cache_previews'),
        subtitle: '',
        value: formatBytes(this.usage.previewBytes),
        action: () => {
          this.confirmClear(CACHE_PREVIEW);
        }
      })
      this.CacheRow({
        icon: $r('sys.symbol.person'),
        label: $r('app.string.cache_avatars'),
        subtitle: '',
        value: formatBytes(this.usage.avatarBytes),
        action: () => {
          this.confirmClear(CACHE_AVATAR);
        }
      })
      this.CacheRow({
        icon: $r('sys.symbol.square_grid_2x2'),
        label: $r('app.string.cache_album_index'),
        subtitle: '',
        value: formatBytes(this.usage.activityBytes + this.usage.albumBytes),
        action: () => {
          this.confirmClear(CACHE_MEDIA_INDEX);
        }
      })
      this.CacheRow({
        icon: $r('sys.symbol.play_fill'),
        label: $r('app.string.cache_transcode'),
        subtitle: '',
        value: formatBytes(this.usage.transcodeBytes),
        action: () => {
          this.confirmClear(CACHE_TRANSCODE);
        }
      })
      this.CacheRow({
        icon: $r('sys.symbol.arrow_down_to_line'),
        label: $r('app.string.cache_downloads'),
        subtitle: '',
        value: formatBytes(this.usage.downloadBytes),
        action: () => {
          this.confirmClear(CACHE_DOWNLOAD);
        }
      })
      this.CacheRow({
        icon: $r('sys.symbol.list_bullet'),
        label: $r('app.string.cache_file_index'),
        subtitle: $r('app.string.cache_db_excluded'),
        value: '—',
        action: () => {
          this.confirmClear(CACHE_INDEX);
        }
      })

      Button(this.busy
            ? Strings.text($r('app.string.cache_cleaning').id)
            : Strings.text($r('app.string.cache_clear_all').id))
        .width('100%')
        .height(42)
        .margin({ top: 6 })
        .borderRadius(12)
        .backgroundColor(AppTheme.accentSoft)
        .fontColor(AppTheme.accent)
        .fontSize(AppType.bodySm)
        .enabled(!this.busy && !this.loading)
        .onClick(() => {
          this.confirmClearSafe();
        })
    }
    .width('100%')
  }

  build() {
    Column() {
      if (this.mode === 'summary') {
        this.SummaryRow()
      } else {
        this.DetailList()
      }
    }
    .width('100%')
  }
}

