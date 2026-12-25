import { UiFeedback } from '../../../common/UiFeedback';
import { Strings } from '../../../common/Strings';
import { Formatters } from '../../../common/Formatters';
import { ErrorMapper } from '../../../common/ErrorMapper';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { AppTheme, AppType, initialsOf } from '../../../common/Theme';
import { UiTokens, centerSheet, scrollBarState, setHandCursor } from '../../../common/UiLayout';
import { isActivateKey } from '../../../common/Interaction';
import { AppIconButton } from '../AppIconButton';
import {
  CloudAccount,
  CloudFile,
  FileShare,
  LinkShare,
  ShareeItem,
  createEmptyAccount
} from '../../../model/Models';
import { CapabilityInfo } from '../../../model/Models';
import { CapabilityStore } from '../../../service/CapabilityStore';
import { BatchLinkEntry, BatchLinkResult, BatchShareResult, FileShareBundle } from '../../../model/ShareModels';
import { ShareService } from '../../../service/ShareService';

/** 统一共享面板：单文件与多文件共用 */
@Component
export struct ShareSheet {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop @Watch('onFilesChanged') files: CloudFile[] = [];
  @Prop embedded: boolean = false;
  onClose: () => void = () => {};
  onChanged: () => void = () => {};
  @StorageProp('windowHeight') windowHeight: number = 800;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @State bundles: FileShareBundle[] = [];
  @State loading: boolean = false;
  @State errorText: string = '';
  @State busy: boolean = false;
  @State statusText: string = '';
  @State sharees: ShareeItem[] = [];
  @State shareeListVisible: boolean = false;
  @State shareeQuery: string = '';
  @State shareeLoading: boolean = false;
  @State shareeRequested: boolean = false;
  @State selectedShareeId: string = '';
  @State internalPermMode: number = 0;
  @State permRead: boolean = true;
  @State permEdit: boolean = false;
  @State permCreate: boolean = false;
  @State permDelete: boolean = false;
  @State permShare: boolean = false;
  @State shareExpireDate: string = '';
  @State linkLabel: string = '';
  @State linkPermMode: number = 0;
  @State linkPermRead: boolean = true;
  @State linkPermEdit: boolean = false;
  @State linkPermCreate: boolean = false;
  @State linkPermDelete: boolean = false;
  @State customShareKey: string = '';
  @State customLinkKey: string = '';
  @State sharingEnabled: boolean = true;
  @State publicLinkSharing: boolean = true;
  @State groupSharing: boolean = true;
  @State emailSharing: boolean = true;
  private loadSeq: number = 0;
  private shareeSeq: number = 0;

  aboutToAppear(): void {
    this.reload();
    this.loadSharingCapabilities();
  }

  /** 读取共享相关能力，控制可用入口 */
  private async loadSharingCapabilities(): Promise<void> {
    if (!this.account.loggedIn) {
      return;
    }
    try {
      const info: CapabilityInfo = await CapabilityStore.get(this.account);
      this.sharingEnabled = info.sharingApi;
      this.publicLinkSharing = info.publicLinkSharing;
      this.groupSharing = info.groupSharing;
      this.emailSharing = info.emailSharing;
    } catch (error) {
      // 能力探测失败时保持默认可用
    }
  }

  /** 当前用户是否可管理该共享 */
  private canEditShare(share: FileShare): boolean {
    return share.canEdit;
  }

  private canDeleteShare(share: FileShare): boolean {
    return share.canDelete;
  }

  private canEditLink(link: LinkShare): boolean {
    return link.canEdit;
  }

  private canDeleteLink(link: LinkShare): boolean {
    return link.canDelete;
  }

  /** 文件集合变化后重置面板 */
  onFilesChanged(): void {
    this.selectedShareeId = '';
    this.sharees = [];
    this.shareeListVisible = false;
    this.shareeQuery = '';
    this.shareeRequested = false;
    this.customShareKey = '';
    this.customLinkKey = '';
    this.resetInternalPermission();
    this.resetLinkPermission();
    this.reload();
  }

  private resetInternalPermission(): void {
    this.internalPermMode = 0;
    this.permRead = true;
    this.permEdit = false;
    this.permCreate = false;
    this.permDelete = false;
    this.permShare = false;
    this.shareExpireDate = '';
  }

  private resetLinkPermission(): void {
    this.linkPermMode = 0;
    this.linkPermRead = true;
    this.linkPermEdit = false;
    this.linkPermCreate = false;
    this.linkPermDelete = false;
  }

  private async reload(): Promise<void> {
    if (this.files.length === 0) {
      this.bundles = [];
      return;
    }
    this.loadSeq = this.loadSeq + 1;
    const seq: number = this.loadSeq;
    this.loading = true;
    this.errorText = '';
    try {
      const next: FileShareBundle[] = await ShareService.loadBundles(this.account, this.files);
      if (seq === this.loadSeq) {
        this.bundles = next;
      }
    } catch (error) {
      if (seq === this.loadSeq) {
        this.bundles = [];
        this.errorText = ErrorMapper.toUserText(error, $r('app.string.error_load').id);
      }
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  private async loadSharees(query: string): Promise<void> {
    this.shareeSeq = this.shareeSeq + 1;
    const seq: number = this.shareeSeq;
    this.shareeRequested = true;
    this.shareeLoading = true;
    try {
      const items: ShareeItem[] = await ShareService.searchSharees(this.account, query, this.files);
      if (seq === this.shareeSeq) {
        const filtered: ShareeItem[] = [];
        for (let index = 0; index < items.length; index++) {
          if (items[index].shareType === 1 && !this.groupSharing) {
            continue;
          }
          if (items[index].shareType === 4 && !this.emailSharing) {
            continue;
          }
          filtered.push(items[index]);
        }
        this.sharees = filtered;
      }
    } catch (error) {
      if (seq === this.shareeSeq) {
        this.sharees = [];
      }
    } finally {
      if (seq === this.shareeSeq) {
        this.shareeLoading = false;
      }
    }
  }

  private clearShareeQuery(): void {
    this.shareeQuery = '';
    this.sharees = [];
    this.shareeListVisible = false;
    this.shareeRequested = false;
    this.selectedShareeId = '';
    this.shareeSeq = this.shareeSeq + 1;
  }

  private toggleShareeList(): void {
    this.shareeListVisible = !this.shareeListVisible;
    if (this.shareeListVisible && this.sharees.length === 0 && !this.shareeRequested) {
      this.loadSharees('');
    }
  }

  private selectSharee(item: ShareeItem): void {
    if (this.selectedShareeId === item.id) {
      this.selectedShareeId = '';
      return;
    }
    this.selectedShareeId = item.id;
    this.resetInternalPermission();
  }

  private selectedSharee(): ShareeItem | null {
    for (let index = 0; index < this.sharees.length; index++) {
      if (this.sharees[index].id === this.selectedShareeId) {
        return this.sharees[index];
      }
    }
    return null;
  }

  private async submitInternalShare(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (!this.sharingEnabled) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    const target: ShareeItem | null = this.selectedSharee();
    if (target === null) {
      this.toast(Strings.text($r('app.string.share_select_recipient').id));
      return;
    }
    this.busy = true;
    this.statusText = this.files.length > 1
      ? Strings.text($r('app.string.share_batch_sharing').id) : Strings.text($r('app.string.share_sharing').id);
    try {
      const permissions: number = ShareService.sharePermissionValue(this.internalPermMode, this.permRead,
        this.permEdit, this.permCreate, this.permDelete, this.permShare);
      const result: BatchShareResult = await ShareService.addInternal(this.account, this.files, target,
        permissions, this.shareExpireDate, this.bundles);
      this.toast(this.batchShareText(result));
      this.shareeListVisible = false;
      this.selectedShareeId = '';
      this.shareeQuery = '';
      this.sharees = [];
      this.shareeRequested = false;
      this.resetInternalPermission();
      await this.reload();
      if (result.success > 0) {
        this.onChanged();
      }
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_share').id);
    } finally {
      this.busy = false;
      this.statusText = '';
    }
  }

  private batchShareText(result: BatchShareResult): string {
    if (result.failed > 0 && result.success === 0 && result.skipped === 0) {
      return result.firstError.length > 0 ? result.firstError : Strings.text($r('app.string.share_failed').id);
    }
    let text: string = Strings.plural($r('app.plural.share_success').id, result.success, [result.success]);
    if (result.skipped > 0) {
      text = text + ' · ' + Strings.text($r('app.string.share_skipped').id, [result.skipped]);
    }
    if (result.failed > 0) {
      text = text + ' · ' + Strings.text($r('app.string.share_failed_count').id, [result.failed]);
    }
    return text;
  }

  private async createLinks(): Promise<void> {
    if (this.busy || this.files.length === 0) {
      return;
    }
    if (!this.sharingEnabled || !this.publicLinkSharing) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    this.busy = true;
    this.statusText = this.files.length > 1
      ? Strings.text($r('app.string.share_batch_links').id) : Strings.text($r('app.string.share_creating_link').id);
    try {
      const permissions: number = ShareService.linkPermissionValue(this.linkPermMode, this.linkPermRead,
        this.linkPermEdit, this.linkPermCreate, this.linkPermDelete);
      const result: BatchLinkResult = await ShareService.createLinks(this.account, this.files,
        this.linkLabel, permissions, this.bundles);
      if (result.links.length > 0) {
        const urls: string[] = [];
        for (let index = 0; index < result.links.length; index++) {
          urls.push(result.links[index].url);
        }
        const copied: boolean = await this.copyText(urls.join('\n'));
        const copyNote: string = copied
          ? Strings.text($r('app.string.share_copied_note').id) : Strings.text($r('app.string.share_copy_failed_note').id);
        if (result.failed > 0) {
          this.toast(Strings.text($r('app.string.share_links_created_partial').id, [result.links.length, result.failed]) + copyNote);
        } else {
          this.toast(result.links.length > 1
            ? Strings.text($r('app.string.share_links_created').id, [result.links.length]) + copyNote
            : Strings.text($r('app.string.share_link_created').id) + copyNote);
        }
      } else {
        this.toast(result.firstError.length > 0
          ? result.firstError : Strings.text($r('app.string.share_link_create_failed').id));
      }
      this.linkLabel = '';
      this.addCreatedLinks(result.entries);
      if (result.links.length > 0) {
        this.onChanged();
      }
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_link_create').id);
    } finally {
      this.busy = false;
      this.statusText = '';
    }
  }

  private shareKey(bundle: FileShareBundle, share: FileShare): string {
    return `${bundle.file.path}::${share.id}`;
  }

  private linkKey(bundle: FileShareBundle, link: LinkShare): string {
    return `${bundle.file.path}::${link.id}`;
  }

  private openSharePermissionMenu(bundle: FileShareBundle, share: FileShare): void {
    if (!this.canEditShare(share)) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    if (this.busy) {
      return;
    }
    this.getUIContext().getPromptAction().showActionMenu({
      title: Strings.text($r('app.string.share_edit_permissions').id),
      buttons: [
        { text: Strings.text($r('app.string.share_view_only').id), color: AppTheme.accentMenu },
        { text: Strings.text($r('app.string.share_can_edit').id), color: AppTheme.accentMenu },
        { text: Strings.text($r('app.string.share_custom').id), color: AppTheme.accentMenu }
      ]
    }, (error: BusinessError, result: promptAction.ActionMenuSuccessResponse) => {
      if (error) {
        return;
      }
      if (result.index === 0) {
        this.applySharePermission(bundle, share, 1, false);
      } else if (result.index === 1) {
        this.applySharePermission(bundle, share, 15, false);
      } else if (result.index === 2) {
        this.openShareCustom(bundle, share);
      }
    });
  }

  private applySharePermission(bundle: FileShareBundle, share: FileShare, permissions: number,
    custom: boolean): Promise<void> {
    return this.updateSharePermission(bundle, share, permissions, custom, '');
  }

  private async updateSharePermission(bundle: FileShareBundle, share: FileShare, permissions: number,
    custom: boolean, expireDate: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.statusText = Strings.text($r('app.string.share_updating_perm').id);
    try {
      await ShareService.updatePermissions(this.account, share.id, permissions, expireDate);
      const next: FileShareBundle[] = [];
      for (let index = 0; index < this.bundles.length; index++) {
        const current: FileShareBundle = this.bundles[index];
        if (current.file.path !== bundle.file.path) {
          next.push(current);
          continue;
        }
        const shares: FileShare[] = [];
        for (let shareIndex = 0; shareIndex < current.shares.length; shareIndex++) {
          const item: FileShare = current.shares[shareIndex];
          if (item.id === share.id) {
            shares.push({
              id: item.id,
              shareWith: item.shareWith,
              displayName: item.displayName,
              shareType: item.shareType,
              permissions: permissions,
              ownerId: item.ownerId,
              canEdit: item.canEdit,
              canDelete: item.canDelete,
              custom: custom
            });
          } else {
            shares.push(item);
          }
        }
        next.push({ file: current.file, shares: shares, links: current.links });
      }
      this.bundles = next;
      this.customShareKey = '';
      this.toast(Strings.text($r('app.string.share_permissions_updated').id));
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_permission_update').id);
    } finally {
      this.busy = false;
      this.statusText = '';
    }
  }

  private openShareCustom(bundle: FileShareBundle, share: FileShare): void {
    this.customShareKey = this.shareKey(bundle, share);
    this.customLinkKey = '';
    const value: number = share.permissions & 31;
    this.permRead = (value & 1) === 1;
    this.permEdit = (value & 2) === 2;
    this.permCreate = (value & 4) === 4;
    this.permDelete = (value & 8) === 8;
    this.permShare = (value & 16) === 16;
    this.internalPermMode = 2;
    this.shareExpireDate = '';
  }

  private saveShareCustom(bundle: FileShareBundle, share: FileShare): void {
    const permissions: number = ShareService.sharePermissionValue(2, this.permRead, this.permEdit,
      this.permCreate, this.permDelete, this.permShare);
    this.updateSharePermission(bundle, share, permissions, true, this.shareExpireDate);
  }

  private confirmRemoveShare(bundle: FileShareBundle, share: FileShare): void {
    if (!this.canDeleteShare(share)) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    if (this.busy) {
      return;
    }
    const target: string = share.displayName.length > 0 ? share.displayName : share.shareWith;
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_cancel_share_title'),
      message: $r('app.string.dialog_cancel_share_message', target),
      confirmText: $r('app.string.action_cancel_share'),
      danger: true
    }, (): void => {
      this.removeShare(share);
    });
  }

  private async removeShare(share: FileShare): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.statusText = Strings.text($r('app.string.share_cancelling').id);
    try {
      await ShareService.removeShare(this.account, share.id);
      this.customShareKey = '';
      this.toast(Strings.text($r('app.string.share_removed').id));
      await this.reload();
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_share_cancel').id);
    } finally {
      this.busy = false;
      this.statusText = '';
    }
  }

  private openLinkPermissionMenu(bundle: FileShareBundle, link: LinkShare): void {
    if (!this.canEditLink(link)) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    if (this.busy) {
      return;
    }
    this.getUIContext().getPromptAction().showActionMenu({
      title: Strings.text($r('app.string.share_edit_permissions').id),
      buttons: [
        { text: Strings.text($r('app.string.share_view_only').id), color: AppTheme.accentMenu },
        { text: Strings.text($r('app.string.share_can_edit').id), color: AppTheme.accentMenu },
        { text: Strings.text($r('app.string.share_custom').id), color: AppTheme.accentMenu }
      ]
    }, (error: BusinessError, result: promptAction.ActionMenuSuccessResponse) => {
      if (error) {
        return;
      }
      if (result.index === 0) {
        this.updateLinkPermission(bundle, link, 1, false);
      } else if (result.index === 1) {
        this.updateLinkPermission(bundle, link, 15, false);
      } else if (result.index === 2) {
        this.openLinkCustom(bundle, link);
      }
    });
  }

  private async updateLinkPermission(bundle: FileShareBundle, link: LinkShare, permissions: number,
    custom: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.statusText = Strings.text($r('app.string.share_updating_perm').id);
    try {
      await ShareService.updatePermissions(this.account, link.id, permissions);
      const next: FileShareBundle[] = [];
      for (let index = 0; index < this.bundles.length; index++) {
        const current: FileShareBundle = this.bundles[index];
        if (current.file.path !== bundle.file.path) {
          next.push(current);
          continue;
        }
        const links: LinkShare[] = [];
        for (let linkIndex = 0; linkIndex < current.links.length; linkIndex++) {
          const item: LinkShare = current.links[linkIndex];
          if (item.id === link.id) {
            links.push({
              id: item.id,
              url: item.url,
              label: item.label,
              permissions: permissions,
              ownerId: item.ownerId,
              canEdit: item.canEdit,
              canDelete: item.canDelete,
              custom: custom
            });
          } else {
            links.push(item);
          }
        }
        next.push({ file: current.file, shares: current.shares, links: links });
      }
      this.bundles = next;
      this.customLinkKey = '';
      this.toast(Strings.text($r('app.string.share_permissions_updated').id));
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_permission_update').id);
    } finally {
      this.busy = false;
      this.statusText = '';
    }
  }

  private openLinkCustom(bundle: FileShareBundle, link: LinkShare): void {
    this.customLinkKey = this.linkKey(bundle, link);
    this.customShareKey = '';
    const value: number = link.permissions & 15;
    this.linkPermRead = (value & 1) === 1;
    this.linkPermEdit = (value & 2) === 2;
    this.linkPermCreate = (value & 4) === 4;
    this.linkPermDelete = (value & 8) === 8;
    this.linkPermMode = 2;
  }

  private saveLinkCustom(bundle: FileShareBundle, link: LinkShare): void {
    const permissions: number = ShareService.linkPermissionValue(2, this.linkPermRead, this.linkPermEdit,
      this.linkPermCreate, this.linkPermDelete);
    this.updateLinkPermission(bundle, link, permissions, true);
  }

  private confirmRemoveLink(link: LinkShare): void {
    if (!this.canDeleteLink(link)) {
      this.toast(Strings.text($r('app.string.permission_action_denied').id));
      return;
    }
    if (this.busy) {
      return;
    }
        UiFeedback.confirm(this.getUIContext(), {
      title: $r('app.string.dialog_delete_link_title'),
      message: $r('app.string.dialog_delete_link_message'),
      confirmText: $r('app.string.action_delete_link'),
      danger: true
    }, (): void => {
      this.removeLink(link);
    });
  }

  private async removeLink(link: LinkShare): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.statusText = Strings.text($r('app.string.share_deleting_link').id);
    try {
      await ShareService.removeShare(this.account, link.id);
      this.customLinkKey = '';
      this.toast(Strings.text($r('app.string.share_link_deleted').id));
      await this.reload();
      this.onChanged();
    } catch (error) {
      UiFeedback.error(this.getUIContext(), error, $r('app.string.error_link_delete').id);
    } finally {
      this.busy = false;
      this.statusText = '';
    }
  }

  /** 到期日显示文案：内部仍以 ISO(YYYY-MM-DD) 传给服务端，仅显示层本地化 */
  private shareExpireLabel(): string {
    if (this.shareExpireDate.length === 0) {
      return '';
    }
    const parts: string[] = this.shareExpireDate.split('-');
    if (parts.length !== 3) {
      return this.shareExpireDate;
    }
    const year: number = Number(parts[0]);
    const month: number = Number(parts[1]);
    const day: number = Number(parts[2]);
    if (!Number.isFinite(year) || !Number.isFinite(month) || !Number.isFinite(day)) {
      return this.shareExpireDate;
    }
    return Formatters.date(new Date(year, month - 1, day).getTime());
  }

  private pickShareExpireDate(): void {
    const now: Date = new Date();
    DatePickerDialog.show({
      start: now,
      end: new Date(now.getFullYear() + 10, 11, 31),
      selected: now,
      onDateAccept: (value: Date) => {
        const month: string = (value.getMonth() + 1).toString().padStart(2, '0');
        const day: string = value.getDate().toString().padStart(2, '0');
        this.shareExpireDate = `${value.getFullYear()}-${month}-${day}`;
      }
    });
  }

  private toggleInternalPermission(key: string): void {
    if (key === 'read') {
      this.permRead = !this.permRead;
    } else if (key === 'edit') {
      this.permEdit = !this.permEdit;
    } else if (key === 'create') {
      this.permCreate = !this.permCreate;
    } else if (key === 'delete') {
      this.permDelete = !this.permDelete;
    } else if (key === 'share') {
      this.permShare = !this.permShare;
    }
    this.internalPermMode = 2;
  }

  private internalPermissionChecked(key: string): boolean {
    if (key === 'read') {
      return this.permRead;
    }
    if (key === 'edit') {
      return this.permEdit;
    }
    if (key === 'create') {
      return this.permCreate;
    }
    if (key === 'delete') {
      return this.permDelete;
    }
    return this.permShare;
  }

  private toggleLinkPermission(key: string): void {
    if (key === 'read') {
      this.linkPermRead = !this.linkPermRead;
    } else if (key === 'edit') {
      this.linkPermEdit = !this.linkPermEdit;
    } else if (key === 'create') {
      this.linkPermCreate = !this.linkPermCreate;
    } else if (key === 'delete') {
      this.linkPermDelete = !this.linkPermDelete;
    }
    this.linkPermMode = 2;
  }

  private linkPermissionChecked(key: string): boolean {
    if (key === 'read') {
      return this.linkPermRead;
    }
    if (key === 'edit') {
      return this.linkPermEdit;
    }
    if (key === 'create') {
      return this.linkPermCreate;
    }
    return this.linkPermDelete;
  }

  private async copyText(text: string): Promise<boolean> {
    if (text.length === 0) {
      return false;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await pasteboard.getSystemPasteboard().setData(data);
      return true;
    } catch (error) {
      this.toast(Strings.text($r('app.string.share_copy_failed').id));
      return false;
    }
  }

  private copyLink(url: string): void {
    this.copyText(url).then((copied: boolean): void => {
      this.toast(copied ? Strings.text($r('app.string.share_link_copied').id) : Strings.text($r('app.string.share_link_copy_failed_retry').id));
    }).catch((): void => {
      this.toast(Strings.text($r('app.string.share_link_copy_failed_retry').id));
    });
  }

  private addCreatedLinks(entries: BatchLinkEntry[]): void {
    if (entries.length === 0) {
      return;
    }
    const next: FileShareBundle[] = [];
    for (let index = 0; index < this.bundles.length; index++) {
      const bundle: FileShareBundle = this.bundles[index];
      const links: LinkShare[] = [];
      for (let linkIndex = 0; linkIndex < bundle.links.length; linkIndex++) {
        links.push(bundle.links[linkIndex]);
      }
      for (let entryIndex = 0; entryIndex < entries.length; entryIndex++) {
        const entry: BatchLinkEntry = entries[entryIndex];
        if (entry.filePath === bundle.file.path) {
          links.push(entry.link);
        }
      }
      next.push({ file: bundle.file, shares: bundle.shares, links: links });
    }
    this.bundles = next;
  }

  private hasAnyShare(): boolean {
    for (let index = 0; index < this.bundles.length; index++) {
      if (this.bundles[index].shares.length > 0) {
        return true;
      }
    }
    return false;
  }

  private hasAnyLink(): boolean {
    for (let index = 0; index < this.bundles.length; index++) {
      if (this.bundles[index].links.length > 0) {
        return true;
      }
    }
    return false;
  }

  private toast(message: string): void {
    UiFeedback.toastText(this.getUIContext(), message);
  }

  @Builder
  SectionTitle(label: string, detail: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(AppType.sub)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary)
      if (detail.length > 0) {
        Text(detail)
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
      }
      Blank()
    }
    .width('100%')
  }

  @Builder
  CloseButton() {
    AppIconButton({
      icon: $r('sys.symbol.xmark'),
      label: $r('app.string.common_close'),
      buttonSize: 32,
      iconSize: AppType.bodySm,
      buttonBackground: AppTheme.inputBackground,
      disabled: this.busy,
      onTap: (): void => {
        this.onClose();
      }
    })
  }

  @Builder
  Header() {
    Row({ space: 10 }) {
      Stack() {
        Image($r('app.media.ic_share'))
          .width(18)
          .height(18)
          .fillColor(AppTheme.accent)
      }
      .width(36)
      .height(36)
      .borderRadius(12)
      .backgroundColor(AppTheme.accentFaint)

      Column({ space: 2 }) {
        Text($r('app.string.share_title'))
          .fontSize(AppType.headline)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        Text(this.files.length === 1
            ? this.files[0].name : Strings.plural($r('app.plural.share_items_count').id,
              this.files.length, [this.files.length]))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.busy) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(AppTheme.accent)
        Text(this.statusText)
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textSecondary)
          .maxLines(1)
      } else {
        this.CloseButton()
      }
    }
    .width('100%')
  }

  @Builder
  ShareeRow(item: ShareeItem) {
    Row({ space: 10 }) {
      Stack() {
        Text(initialsOf(item.displayName))
          .fontSize(AppType.captionLg)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.accent)
      }
      .width(34)
      .height(34)
      .borderRadius(17)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 2 }) {
        Text(item.displayName)
          .fontSize(AppType.sub)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.shareType === 1
              ? $r('app.string.share_group') : $r('app.string.share_user'))
          .fontSize(AppType.micro)
          .fontColor(AppTheme.textTertiary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.selectedShareeId === item.id) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(AppType.body)
          .fontColor([AppTheme.accent])
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(11)
    .backgroundColor(this.selectedShareeId === item.id ? AppTheme.accentFaint : AppTheme.surfaceCard)
    .border({ width: 2, color: Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .accessibilityText(item.displayName)
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.selectSharee(item);
        return true;
      }
      return false;
    })
    .onClick(() => this.selectSharee(item))
  }

  @Builder
  InternalPermChip(label: string, mode: number) {
    Text(label)
      .fontSize(AppType.caption)
      .fontColor(this.internalPermMode === mode ? Color.White : AppTheme.textSecondary)
      .backgroundColor(this.internalPermMode === mode ? AppTheme.accent : AppTheme.inputBackground)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(9)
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
          this.internalPermMode = mode;
          return true;
        }
        return false;
      })
      .onClick(() => {
        this.internalPermMode = mode;
      })
  }

  @Builder
  LinkPermChip(label: string, mode: number) {
    Text(label)
      .fontSize(AppType.caption)
      .fontColor(this.linkPermMode === mode ? Color.White : AppTheme.textSecondary)
      .backgroundColor(this.linkPermMode === mode ? AppTheme.accent : AppTheme.inputBackground)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(9)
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
          this.linkPermMode = mode;
          return true;
        }
        return false;
      })
      .onClick(() => {
        this.linkPermMode = mode;
      })
  }

  @Builder
  InternalPermToggle(label: string, key: string) {
    Row({ space: 4 }) {
      if (this.internalPermissionChecked(key)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(AppType.bodySm)
          .fontColor([AppTheme.accent])
      }
      Text(label)
        .fontSize(AppType.micro)
        .fontColor(this.internalPermissionChecked(key) ? AppTheme.accent : AppTheme.textSecondary)
    }
    .padding({ left: 7, right: 7, top: 5, bottom: 5 })
    .margin({ right: 5, bottom: 5 })
    .borderRadius(8)
    .backgroundColor(this.internalPermissionChecked(key) ? AppTheme.accentFaint : AppTheme.inputBackground)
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
        this.toggleInternalPermission(key);
        return true;
      }
      return false;
    })
    .onClick(() => this.toggleInternalPermission(key))
  }

  @Builder
  LinkPermToggle(label: string, key: string) {
    Row({ space: 4 }) {
      if (this.linkPermissionChecked(key)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(AppType.bodySm)
          .fontColor([AppTheme.accent])
      }
      Text(label)
        .fontSize(AppType.micro)
        .fontColor(this.linkPermissionChecked(key) ? AppTheme.accent : AppTheme.textSecondary)
    }
    .padding({ left: 7, right: 7, top: 5, bottom: 5 })
    .margin({ right: 5, bottom: 5 })
    .borderRadius(8)
    .backgroundColor(this.linkPermissionChecked(key) ? AppTheme.accentFaint : AppTheme.inputBackground)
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
        this.toggleLinkPermission(key);
        return true;
      }
      return false;
    })
    .onClick(() => this.toggleLinkPermission(key))
  }

  @Builder
  InternalAddForm() {
    Column({ space: 9 }) {
      Row({ space: 6 }) {
        Stack({ alignContent: Alignment.Center }) {
          Image($r('app.media.ic_person'))
            .width(14)
            .height(14)
            .fillColor(AppTheme.accent)
        }
        .width(28)
        .height(28)
        .borderRadius(8)
        .border({ width: 2, color: Color.Transparent })
        .margin({ left: 2 })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.accent })
          }
        })
        .accessibilityText($r('app.string.share_search_placeholder'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.toggleShareeList();
            return true;
          }
          return false;
        })
        .onClick(() => this.toggleShareeList())

        TextInput({ text: this.shareeQuery, placeholder: $r('app.string.share_search_placeholder') })
          .layoutWeight(1)
          .height(32)
          .fontSize(AppType.caption)
          .placeholderFont({ size: 10 })
          .fontColor(AppTheme.textPrimary)
          .placeholderColor(AppTheme.textTertiary)
          .padding({ left: 2, right: 8 })
          .backgroundColor(Color.Transparent)
          .enterKeyType(EnterKeyType.Search)
          .onChange((value: string) => {
            this.shareeQuery = value;
            if (value.length > 0) {
              this.shareeListVisible = true;
              this.loadSharees(value);
            } else {
              this.shareeListVisible = false;
              this.sharees = [];
              this.shareeRequested = false;
              this.shareeSeq = this.shareeSeq + 1;
            }
          })
          .onSubmit(() => {
            if (this.shareeQuery.trim().length > 0) {
              this.loadSharees(this.shareeQuery);
            }
          })

        if (this.shareeQuery.length > 0) {
          AppIconButton({
            icon: $r('sys.symbol.xmark'),
            label: $r('app.string.common_clear'),
            buttonSize: 22,
            iconSize: AppType.bodySm,
            buttonBackground: Color.Transparent,
            onTap: (): void => {
              this.clearShareeQuery();
            }
          })
            .margin({ right: 7 })
        }
      }
      .width('100%')
      .backgroundColor(AppTheme.inputBackground)
      .borderRadius(11)

      if (this.shareeListVisible) {
        if (this.shareeLoading) {
          Row({ space: 7 }) {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(AppTheme.accent)
            Text($r('app.string.share_searching'))
              .fontSize(AppType.caption)
              .fontColor(AppTheme.textSecondary)
          }
          .width('100%')
        } else if (this.sharees.length > 0) {
          Scroll() {
            Column({ space: 5 }) {
              ForEach(this.sharees, (sharee: ShareeItem) => {
                this.ShareeRow(sharee)
              }, (sharee: ShareeItem): string => `${sharee.shareType}|${sharee.id}`)
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxHeight: 180 })
          .scrollBar(scrollBarState(this.windowWidth))
        } else if (this.shareeRequested) {
          Text(this.shareeQuery.trim().length > 0
              ? $r('app.string.share_no_match') : $r('app.string.share_no_recipients'))
            .fontSize(AppType.caption)
            .fontColor(AppTheme.textTertiary)
            .width('100%')
        }
      }

      Row({ space: 6 }) {
        this.InternalPermChip(Strings.text($r('app.string.share_view_only').id), 0)
        this.InternalPermChip(Strings.text($r('app.string.share_can_edit').id), 1)
        this.InternalPermChip(Strings.text($r('app.string.share_custom').id), 2)
      }
      .width('100%')

      if (this.internalPermMode === 2) {
        Flex({ wrap: FlexWrap.Wrap }) {
          this.InternalPermToggle(Strings.text($r('app.string.share_read').id), 'read')
          this.InternalPermToggle(Strings.text($r('app.string.share_create_perm').id), 'create')
          this.InternalPermToggle(Strings.text($r('app.string.share_edit_perm').id), 'edit')
          this.InternalPermToggle(Strings.text($r('app.string.share_share_perm').id), 'share')
          this.InternalPermToggle(Strings.text($r('app.string.share_delete_perm').id), 'delete')
        }
        .width('100%')
      }

      Row({ space: 8 }) {
        Text($r('app.string.share_expire'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
        Blank()
        Text(this.shareExpireDate.length > 0
              ? this.shareExpireLabel() : $r('app.string.share_not_set'))
          .fontSize(AppType.caption)
          .fontColor(this.shareExpireDate.length > 0 ? AppTheme.accent : AppTheme.textTertiary)
        if (this.shareExpireDate.length > 0) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(AppType.bodySm)
            .fontColor([AppTheme.textTertiary])
            .onClick(() => {
              this.shareExpireDate = '';
            })
        }
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor(AppTheme.surfaceCard)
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
          this.pickShareExpireDate();
          return true;
        }
        return false;
      })
      .onClick(() => this.pickShareExpireDate())

      Button($r('app.string.share_create_share'))
        .width('100%')
        .height(38)
        .fontSize(AppType.sub)
        .fontColor(Color.White)
        .backgroundColor(this.selectedShareeId.length > 0 ? AppTheme.accent : AppTheme.textTertiary)
        .borderRadius(12)
        .enabled(this.selectedShareeId.length > 0 && !this.busy)
        .onClick(() => this.submitInternalShare())
    }
    .width('100%')
  }

  @Builder
  InternalShareHeader() {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text($r('app.string.share_internal'))
          .fontSize(AppType.sub)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary)
        if (this.files.length > 1) {
          Text(Strings.plural($r('app.plural.share_with_count').id,
            this.files.length, [this.files.length]))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  @Builder
  ExistingSharesBlock() {
    Column({ space: 6 }) {
      Text($r('app.string.share_shared_with'))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textTertiary)
        .width('100%')

      if (this.loading) {
        Row({ space: 7 }) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(AppTheme.accent)
          Text($r('app.string.share_loading_shares'))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.textTertiary)
        }
        .width('100%')
      } else if (!this.hasAnyShare()) {
        Text($r('app.string.share_no_internal'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
      } else {
        ForEach(this.bundles, (bundle: FileShareBundle) => {
          if (bundle.shares.length > 0) {
            Column({ space: 5 }) {
              if (this.files.length > 1) {
                Text(bundle.file.name)
                  .fontSize(AppType.micro)
                  .fontColor(AppTheme.textTertiary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              ForEach(bundle.shares, (share: FileShare) => {
                this.ShareRow(bundle, share)
              }, (share: FileShare): string => `${bundle.file.path}|${share.id}|${share.permissions}|${share.custom}`)
            }
            .width('100%')
          }
        }, (bundle: FileShareBundle): string => bundle.file.path)
      }
    }
    .width('100%')
  }

  @Builder
  InternalShareSection() {
    Column({ space: 10 }) {
      this.InternalShareHeader()

      if (this.sharingEnabled) {
        this.InternalAddForm()

        Divider()
          .color(AppTheme.strokeSoft)
      }

      this.ExistingSharesBlock()
    }
    .width('100%')
    .padding(12)
    .borderRadius(16)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @Builder
  ShareRow(bundle: FileShareBundle, share: FileShare) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Stack() {
          Text(initialsOf(share.displayName))
            .fontSize(AppType.micro)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.accent)
        }
        .width(30)
        .height(30)
        .borderRadius(15)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 2 }) {
          Text(share.displayName)
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(ShareService.permissionLabel(share.permissions, share.custom) +
            (share.shareType === 1 ? Strings.text($r('app.string.share_group_suffix').id) : ''))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.accent)
            .opacity(share.canEdit ? 1 : 0.4)
            .borderRadius(6)
            .border({ width: 2, color: Color.Transparent })
            .hoverEffect(share.canEdit ? HoverEffect.Highlight : HoverEffect.None)
            .focusable(share.canEdit)
            .stateStyles({
              focused: {
                .border({ width: 2, color: AppTheme.accent })
              }
            })
            .onHover((isHover: boolean) => {
              setHandCursor(isHover && share.canEdit);
            })
            .onKeyEvent((event: KeyEvent) => {
              if (isActivateKey(event)) {
                this.openSharePermissionMenu(bundle, share);
                return true;
              }
              return false;
            })
            .onClick(() => this.openSharePermissionMenu(bundle, share))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Stack() {
          Image($r('app.media.ic_trash'))
            .width(16)
            .height(16)
            .fillColor(AppTheme.danger)
        }
        .width(32)
        .height(32)
        .borderRadius(16)
        .backgroundColor('rgba(217, 83, 79, 0.10)')
        .border({ width: 2, color: Color.Transparent })
        .opacity(share.canDelete ? 1 : 0.4)
        .hoverEffect(share.canDelete ? HoverEffect.Highlight : HoverEffect.None)
        .focusable(share.canDelete)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.danger })
          }
        })
        .accessibilityText($r('app.string.common_remove'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover && share.canDelete);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.confirmRemoveShare(bundle, share);
            return true;
          }
          return false;
        })
        .onClick(() => this.confirmRemoveShare(bundle, share))
      }
      .width('100%')

      if (this.customShareKey === this.shareKey(bundle, share)) {
        Column({ space: 7 }) {
          Flex({ wrap: FlexWrap.Wrap }) {
            this.InternalPermToggle(Strings.text($r('app.string.share_read').id), 'read')
            this.InternalPermToggle(Strings.text($r('app.string.share_create_perm').id), 'create')
            this.InternalPermToggle(Strings.text($r('app.string.share_edit_perm').id), 'edit')
            this.InternalPermToggle(Strings.text($r('app.string.share_share_perm').id), 'share')
            this.InternalPermToggle(Strings.text($r('app.string.share_delete_perm').id), 'delete')
          }
          .width('100%')

          Row({ space: 8 }) {
            Text($r('app.string.share_expire'))
              .fontSize(AppType.micro)
              .fontColor(AppTheme.textSecondary)
            Blank()
            Text(this.shareExpireDate.length > 0
              ? this.shareExpireLabel() : $r('app.string.share_not_set'))
              .fontSize(AppType.micro)
              .fontColor(this.shareExpireDate.length > 0 ? AppTheme.accent : AppTheme.textTertiary)
          }
          .width('100%')
          .padding({ left: 8, right: 8, top: 6, bottom: 6 })
          .borderRadius(8)
          .backgroundColor(AppTheme.surface)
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
              this.pickShareExpireDate();
              return true;
            }
            return false;
          })
          .onClick(() => this.pickShareExpireDate())

          Button($r('app.string.share_save_perm'))
            .width('100%')
            .height(32)
            .fontSize(AppType.caption)
            .fontColor(Color.White)
            .backgroundColor(AppTheme.accent)
            .borderRadius(10)
            .onClick(() => this.saveShareCustom(bundle, share))
        }
        .width('100%')
        .padding(8)
        .borderRadius(10)
        .backgroundColor(AppTheme.inputBackground)
      }
    }
    .width('100%')
    .padding({ left: 9, right: 9, top: 7, bottom: 7 })
    .borderRadius(11)
    .backgroundColor(AppTheme.surface)
  }

  @Builder
  LinkRow(bundle: FileShareBundle, link: LinkShare) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Stack() {
          Image($r('app.media.ic_link'))
            .width(14)
            .height(14)
            .fillColor(AppTheme.accent)
        }
        .width(30)
        .height(30)
        .borderRadius(15)
        .backgroundColor(AppTheme.accentSoft)

        Column({ space: 2 }) {
          Text(link.label.length > 0 ? link.label : link.url)
            .fontSize(AppType.captionLg)
            .fontColor(AppTheme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(ShareService.linkPermissionLabel(link.permissions, link.custom))
            .fontSize(AppType.micro)
            .fontColor(AppTheme.accent)
            .opacity(link.canEdit ? 1 : 0.4)
            .borderRadius(6)
            .border({ width: 2, color: Color.Transparent })
            .hoverEffect(link.canEdit ? HoverEffect.Highlight : HoverEffect.None)
            .focusable(link.canEdit)
            .stateStyles({
              focused: {
                .border({ width: 2, color: AppTheme.accent })
              }
            })
            .onHover((isHover: boolean) => {
              setHandCursor(isHover && link.canEdit);
            })
            .onKeyEvent((event: KeyEvent) => {
              if (isActivateKey(event)) {
                this.openLinkPermissionMenu(bundle, link);
                return true;
              }
              return false;
            })
            .onClick(() => this.openLinkPermissionMenu(bundle, link))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Stack() {
          Image($r('app.media.ic_copy'))
            .width(15)
            .height(15)
            .fillColor(AppTheme.accent)
        }
        .width(30)
        .height(30)
        .borderRadius(15)
        .backgroundColor(AppTheme.accentFaint)
        .border({ width: 2, color: Color.Transparent })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.accent })
          }
        })
        .accessibilityText($r('app.string.action_copy'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.copyLink(link.url);
            return true;
          }
          return false;
        })
        .onClick(() => {
          this.copyLink(link.url);
        })

        Stack() {
          Image($r('app.media.ic_trash'))
            .width(15)
            .height(15)
            .fillColor(AppTheme.danger)
        }
        .width(30)
        .height(30)
        .borderRadius(15)
        .backgroundColor('rgba(217, 83, 79, 0.10)')
        .border({ width: 2, color: Color.Transparent })
        .opacity(link.canDelete ? 1 : 0.4)
        .hoverEffect(link.canDelete ? HoverEffect.Highlight : HoverEffect.None)
        .focusable(link.canDelete)
        .stateStyles({
          focused: {
            .border({ width: 2, color: AppTheme.danger })
          }
        })
        .accessibilityText($r('app.string.common_remove'))
        .onHover((isHover: boolean) => {
          setHandCursor(isHover && link.canDelete);
        })
        .onKeyEvent((event: KeyEvent) => {
          if (isActivateKey(event)) {
            this.confirmRemoveLink(link);
            return true;
          }
          return false;
        })
        .onClick(() => this.confirmRemoveLink(link))
      }
      .width('100%')

      if (this.customLinkKey === this.linkKey(bundle, link)) {
        Column({ space: 7 }) {
          Flex({ wrap: FlexWrap.Wrap }) {
            this.LinkPermToggle(Strings.text($r('app.string.share_read').id), 'read')
            this.LinkPermToggle(Strings.text($r('app.string.share_create_perm').id), 'create')
            this.LinkPermToggle(Strings.text($r('app.string.share_edit_perm').id), 'edit')
            this.LinkPermToggle(Strings.text($r('app.string.share_delete_perm').id), 'delete')
          }
          .width('100%')

          Button($r('app.string.share_save_perm'))
            .width('100%')
            .height(32)
            .fontSize(AppType.caption)
            .fontColor(Color.White)
            .backgroundColor(AppTheme.accent)
            .borderRadius(10)
            .onClick(() => this.saveLinkCustom(bundle, link))
        }
        .width('100%')
        .padding(8)
        .borderRadius(10)
        .backgroundColor(AppTheme.inputBackground)
      }
    }
    .width('100%')
    .padding({ left: 9, right: 9, top: 7, bottom: 7 })
    .borderRadius(11)
    .backgroundColor(AppTheme.surface)
  }

  @Builder
  LinkSection() {
    Column({ space: 9 }) {
      this.SectionTitle(Strings.text($r('app.string.share_external').id), '')

      if (this.sharingEnabled && this.publicLinkSharing) {
      Row({ space: 7 }) {
        Image($r('app.media.ic_link'))
          .width(14)
          .height(14)
          .fillColor(AppTheme.accent)
          .margin({ left: 9 })
        TextInput({ text: this.linkLabel, placeholder: $r('app.string.share_link_name_placeholder') })
          .layoutWeight(1)
          .height(32)
          .fontSize(AppType.caption)
          .placeholderFont({ size: 10 })
          .fontColor(AppTheme.textPrimary)
          .placeholderColor(AppTheme.textTertiary)
          .padding({ left: 2, right: 8 })
          .backgroundColor(Color.Transparent)
          .enterKeyType(EnterKeyType.Done)
          .onChange((value: string) => {
            this.linkLabel = value;
          })
          .onSubmit(() => {
            if (!this.busy) {
              this.createLinks();
            }
          })
      }
      .width('100%')
      .backgroundColor(AppTheme.inputBackground)
      .borderRadius(11)

      Row({ space: 6 }) {
        this.LinkPermChip(Strings.text($r('app.string.share_view_only').id), 0)
        this.LinkPermChip(Strings.text($r('app.string.share_can_edit').id), 1)
        this.LinkPermChip(Strings.text($r('app.string.share_custom').id), 2)
      }
      .width('100%')

      if (this.linkPermMode === 2) {
        Flex({ wrap: FlexWrap.Wrap }) {
          this.LinkPermToggle(Strings.text($r('app.string.share_read').id), 'read')
          this.LinkPermToggle(Strings.text($r('app.string.share_create_perm').id), 'create')
          this.LinkPermToggle(Strings.text($r('app.string.share_edit_perm').id), 'edit')
          this.LinkPermToggle(Strings.text($r('app.string.share_delete_perm').id), 'delete')
        }
        .width('100%')
      }

      Button(this.files.length > 1
              ? Strings.plural($r('app.plural.share_create_links_for').id,
                this.files.length, [this.files.length])
              : $r('app.string.share_create_link'))
        .width('100%')
        .height(36)
        .fontSize(AppType.captionLg)
        .fontColor(Color.White)
        .backgroundColor(AppTheme.accent)
        .borderRadius(11)
        .enabled(!this.busy && this.files.length > 0)
        .onClick(() => this.createLinks())
      }

      Text($r('app.string.share_existing_links'))
        .fontSize(AppType.caption)
        .fontColor(AppTheme.textTertiary)
        .width('100%')

      if (!this.hasAnyLink() && !this.loading) {
        Text($r('app.string.share_no_links'))
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
      } else {
        ForEach(this.bundles, (bundle: FileShareBundle) => {
          if (bundle.links.length > 0) {
            Column({ space: 6 }) {
              if (this.files.length > 1) {
                Text(bundle.file.name)
                  .fontSize(AppType.micro)
                  .fontColor(AppTheme.textTertiary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              ForEach(bundle.links, (link: LinkShare) => {
                this.LinkRow(bundle, link)
              }, (link: LinkShare): string => `${bundle.file.path}|${link.id}|${link.permissions}|${link.custom}`)
            }
            .width('100%')
          }
        }, (bundle: FileShareBundle): string => bundle.file.path)
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(16)
    .backgroundColor(AppTheme.surfaceCard)
    .border({ width: 1, color: AppTheme.strokeSoft })
  }

  @Builder
  Body() {
    Column({ space: 12 }) {
      this.Header()

      if (this.files.length === 0) {
        Text($r('app.string.share_no_items'))
          .fontSize(AppType.captionLg)
          .fontColor(AppTheme.textTertiary)
          .width('100%')
          .padding({ top: 20, bottom: 20 })
      } else {
        Scroll() {
          Column({ space: 12 }) {
            if (this.errorText.length > 0) {
              Text(this.errorText)
                .fontSize(AppType.caption)
                .fontColor(AppTheme.danger)
                .width('100%')
            }
            this.InternalShareSection()
            this.LinkSection()
          }
          .width('100%')
          .padding({ bottom: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(scrollBarState(this.windowWidth))
        .edgeEffect(EdgeEffect.Spring)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 14, bottom: 10 })
  }

  /** 是否使用桌面居中弹层 */
  private wideOverlay(): boolean {
    return centerSheet(this.windowWidth);
  }

  build() {
    this.Body()
  }
}
