import { MediaItem, isMediaImage, mediaDate } from './MediaItem';
import { MediaScope } from './MediaScope';
import { OwnerFilter } from '../common/OwnerFilter';
import { Formatters } from '../common/Formatters';
import { Strings } from '../common/Strings';

/** 媒体筛选规则与日期文案 */
export class MediaFilter {
  /** 是否启用了日期范围筛选 */
  static hasDate(startMs: number, endMs: number): boolean {
    return startMs > 0 || endMs > 0;
  }

  /** 完整日期文案 */
  static fullDate(ms: number): string {
    return Formatters.date(ms);
  }

  /** 日期范围长文案 */
  static rangeLong(startMs: number, endMs: number): string {
    if (startMs > 0 && endMs > 0) {
      return Strings.text($r('app.string.date_range').id,
        [Formatters.date(startMs), Formatters.date(endMs)]);
    }
    if (startMs > 0) {
      return Strings.text($r('app.string.date_since').id, [Formatters.date(startMs)]);
    }
    if (endMs > 0) {
      return Strings.text($r('app.string.date_until').id, [Formatters.date(endMs)]);
    }
    return Strings.text($r('app.string.date_all').id);
  }

  /** 统一的空值文案（浏览菜单尾值） */
  static unsetText(): string {
    return Strings.text($r('app.string.common_unlimited').id);
  }

  /** 所属用户尾值：未选=不限；单选优先显示名称（本人用账号名）；多选=已选 N 个用户 */
  static ownerModesLabel(ids: string[], names: string[], selfId: string, selfName: string): string {
    if (ids.length === 1) {
      const id: string = ids[0];
      if (names.length > 0 && names[0].length > 0) {
        return names[0];
      }
      if (id === selfId && selfName.length > 0) {
        return selfName;
      }
      return id;
    }
    if (ids.length > 1) {
      return Strings.plural($r('app.plural.owner_user_count').id, ids.length, [ids.length]);
    }
    return MediaFilter.unsetText();
  }

  /** 浏览菜单日期尾值：未设置=不限；否则完整日期范围（rangeLong） */
  static menuDateLabel(startMs: number, endMs: number): string {
    if (startMs <= 0 && endMs <= 0) {
      return MediaFilter.unsetText();
    }
    return MediaFilter.rangeLong(startMs, endMs);
  }

  /** 媒体类型多选标签：同选/同不选=不限，仅一项=对应类型 */
  static typeModesLabel(modes: string[]): string {
    const images: boolean = modes.indexOf('images') >= 0;
    const videos: boolean = modes.indexOf('videos') >= 0;
    if (images === videos) {
      return Strings.text($r('app.string.common_unlimited').id);
    }
    return images
      ? Strings.text($r('app.string.file_type_images').id)
      : Strings.text($r('app.string.file_type_videos').id);
  }

  /** 媒体是否命中当前类型：同选/同不选表示不限 */
  static matchesTypeModes(item: MediaItem, modes: string[]): boolean {
    const images: boolean = modes.indexOf('images') >= 0;
    const videos: boolean = modes.indexOf('videos') >= 0;
    if (images === videos) {
      return true;
    }
    return images ? isMediaImage(item) : item.isVideo;
  }

  /** 是否满足媒体筛选条件 */
  static matches(item: MediaItem, images: boolean, videos: boolean,
    paths: string[], startMs: number, endMs: number,
    ownerId: string, ownerOnly: boolean,
    ownerIds: string[] = [], ownerNames: string[] = [],
    ownerDisplayName: string = ''): boolean {
    const typeMatch: boolean = (images && isMediaImage(item)) || (videos && item.isVideo);
    if (!typeMatch) {
      return false;
    }
    const mode: string = ownerOnly ? 'mine' : (ownerIds.length > 0 ? 'user' : 'all');
    if (!OwnerFilter.matchesRaw(ownerId, ownerDisplayName, item.ownerId,
      item.ownerDisplayName, mode, ownerIds, ownerNames)) {
      return false;
    }
    if (!MediaScope.allows(paths, item.path)) {
      return false;
    }
    const value: number = mediaDate(item);
    if (startMs > 0 && value < startMs) {
      return false;
    }
    if (endMs > 0 && value > endMs) {
      return false;
    }
    return true;
  }
}
