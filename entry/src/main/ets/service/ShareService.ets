import { CloudAccount, CloudFile, FileShare, LinkShare, ShareeItem } from '../model/Models';
import { ErrorMapper } from '../common/ErrorMapper';
import { Strings } from '../common/Strings';
import { BatchLinkEntry, BatchLinkResult, BatchShareResult, FileShareBundle } from '../model/ShareModels';
import { CloudService } from './CloudService';

/** 共享业务逻辑：批量加载、创建、权限与删除 */
export class ShareService {
  /** 加载多个文件的内部共享与公开链接 */
  static async loadBundles(account: CloudAccount, files: CloudFile[]): Promise<FileShareBundle[]> {
    const bundles: FileShareBundle[] = [];
    for (let index = 0; index < files.length; index++) {
      const file: CloudFile = files[index];
      let shares: FileShare[] = [];
      let links: LinkShare[] = [];
      try {
        const shareTask: Promise<FileShare[]> = CloudService.listFileShares(account, file.path);
        const linkTask: Promise<LinkShare[]> = CloudService.listLinkShares(account, file.path);
        const result: [FileShare[], LinkShare[]] = await Promise.all([shareTask, linkTask]);
        shares = result[0];
        links = result[1];
      } catch (error) {
        shares = [];
        links = [];
      }
      bundles.push({ file: file, shares: shares, links: links });
    }
    return bundles;
  }

  /** 搜索共享对象；混合选择时优先按文件类型搜索 */
  static async searchSharees(account: CloudAccount, query: string, files: CloudFile[]): Promise<ShareeItem[]> {
    let allFolders: boolean = files.length > 0;
    for (let index = 0; index < files.length; index++) {
      if (!files[index].isDir) {
        allFolders = false;
        break;
      }
    }
    return CloudService.searchSharees(account, query, allFolders ? 'folder' : 'file');
  }

  /** 批量共享给同一用户/群组，已存在的目标跳过 */
  static async addInternal(account: CloudAccount, files: CloudFile[], target: ShareeItem,
    permissions: number, expireDate: string, existing: FileShareBundle[]): Promise<BatchShareResult> {
    let success: number = 0;
    let skipped: number = 0;
    let failed: number = 0;
    let firstError: string = '';
    for (let index = 0; index < files.length; index++) {
      const file: CloudFile = files[index];
      if (ShareService.hasShare(existing, file.path, target)) {
        skipped = skipped + 1;
        continue;
      }
      try {
        const shareId: string = await CloudService.createInternalShare(account, file.path, target.id,
          target.shareType, permissions, expireDate);
        if (shareId.length === 0) {
          throw new Error(Strings.text($r('app.string.error_share_no_permission').id));
        }
        success = success + 1;
      } catch (error) {
        failed = failed + 1;
        if (firstError.length === 0) {
          firstError = ErrorMapper.toUserText(error, $r('app.string.error_share').id);
        }
      }
    }
    return { success: success, skipped: skipped, failed: failed, firstError: firstError };
  }

  /** 批量创建公开链接；attributesJson 透传分享属性新特性 */
  static async createLinks(account: CloudAccount, files: CloudFile[], label: string,
    permissions: number, existing: FileShareBundle[], attributesJson: string = ''): Promise<BatchLinkResult> {
    const links: LinkShare[] = [];
    const entries: BatchLinkEntry[] = [];
    let failed: number = 0;
    let firstError: string = '';
    const base: string = label.trim().length > 0 ? label.trim() : Strings.text($r('app.string.share_link_default').id);
    for (let index = 0; index < files.length; index++) {
      const file: CloudFile = files[index];
      const current: LinkShare[] = ShareService.linksOf(existing, file.path);
      const linkLabel: string = ShareService.uniqueLinkLabel(current, base);
      try {
        const link: LinkShare = await CloudService.createShareLink(account, file.path, permissions,
          linkLabel, attributesJson);
        links.push(link);
        entries.push({ filePath: file.path, link: link });
      } catch (error) {
        failed = failed + 1;
        if (firstError.length === 0) {
          firstError = ErrorMapper.toUserText(error, $r('app.string.error_link_create').id);
        }
      }
    }
    return { links: links, entries: entries, failed: failed, firstError: firstError };
  }

  /** 更新共享权限；clearExpire 清除到期时间，attributesJson 透传分享属性 */
  static async updatePermissions(account: CloudAccount, shareId: string, permissions: number,
    expireDate: string = '', clearExpire: boolean = false, attributesJson: string = ''): Promise<void> {
    await CloudService.updateSharePermissions(account, shareId, permissions, expireDate, clearExpire,
      attributesJson);
  }

  /** 删除共享或链接 */
  static async removeShare(account: CloudAccount, shareId: string): Promise<void> {
    await CloudService.deleteShare(account, shareId);
  }

  /** 内部共享权限值 */
  static sharePermissionValue(mode: number, read: boolean, edit: boolean, create: boolean,
    remove: boolean, share: boolean): number {
    if (mode === 0) {
      return 1;
    }
    if (mode === 1) {
      return 15;
    }
    let value: number = 0;
    if (read) {
      value = value + 1;
    }
    if (edit) {
      value = value + 2;
    }
    if (create) {
      value = value + 4;
    }
    if (remove) {
      value = value + 8;
    }
    if (share) {
      value = value + 16;
    }
    return value === 0 ? 1 : value;
  }

  /** 公开链接权限值 */
  static linkPermissionValue(mode: number, read: boolean, edit: boolean, create: boolean,
    remove: boolean): number {
    if (mode === 0) {
      return 1;
    }
    if (mode === 1) {
      return 15;
    }
    let value: number = 0;
    if (read) {
      value = value + 1;
    }
    if (edit) {
      value = value + 2;
    }
    if (create) {
      value = value + 4;
    }
    if (remove) {
      value = value + 8;
    }
    return value === 0 ? 1 : value;
  }

  /** 内部共享权限文字 */
  static permissionLabel(permissions: number, custom: boolean): string {
    if (custom) {
      return Strings.text($r('app.string.share_custom').id);
    }
    const value: number = permissions & 31;
    if (value === 1) {
      return Strings.text($r('app.string.share_view_only').id);
    }
    if (value === 15 || value === 31) {
      return Strings.text($r('app.string.share_can_edit').id);
    }
    return Strings.text($r('app.string.share_custom').id);
  }

  /** 链接权限文字 */
  static linkPermissionLabel(permissions: number, custom: boolean): string {
    if (custom) {
      return Strings.text($r('app.string.share_custom').id);
    }
    const value: number = permissions & 15;
    if (value === 1) {
      return Strings.text($r('app.string.share_view_only').id);
    }
    if (value === 15) {
      return Strings.text($r('app.string.share_can_edit').id);
    }
    return Strings.text($r('app.string.share_custom').id);
  }

  /** 生成不重复的链接名称 */
  static uniqueLinkLabel(existing: LinkShare[], base: string): string {
    const labels: string[] = [];
    for (let index = 0; index < existing.length; index++) {
      if (existing[index].label.length > 0) {
        labels.push(existing[index].label);
      }
    }
    if (labels.indexOf(base) < 0) {
      return base;
    }
    let suffix: number = 1;
    while (labels.indexOf(`${base} ${suffix}`) >= 0) {
      suffix = suffix + 1;
    }
    return `${base} ${suffix}`;
  }

  /** 同一文件是否已共享给该目标 */
  private static hasShare(bundles: FileShareBundle[], path: string, target: ShareeItem): boolean {
    for (let index = 0; index < bundles.length; index++) {
      if (bundles[index].file.path !== path) {
        continue;
      }
      const shares: FileShare[] = bundles[index].shares;
      for (let shareIndex = 0; shareIndex < shares.length; shareIndex++) {
        const share: FileShare = shares[shareIndex];
        if (share.shareWith === target.id && share.shareType === target.shareType) {
          return true;
        }
      }
    }
    return false;
  }

  /** 找到某文件已有链接 */
  private static linksOf(bundles: FileShareBundle[], path: string): LinkShare[] {
    for (let index = 0; index < bundles.length; index++) {
      if (bundles[index].file.path === path) {
        return bundles[index].links;
      }
    }
    return [];
  }
}
