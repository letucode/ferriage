import { SelectionMenuItemSpec } from './SelectionViews';

/** 条目二点菜单动作 key */
export class ItemActionKey {
  static readonly FAVORITE: string = 'favorite';
  static readonly ACTIVITY: string = 'activity';
  static readonly SHARE: string = 'share';
  static readonly RENAME: string = 'rename';
  static readonly DOWNLOAD: string = 'download';
  static readonly MOVE: string = 'move';
  static readonly COPY: string = 'copy';
  static readonly RESTORE: string = 'restore';
  static readonly REMOVE: string = 'remove';
  static readonly DELETE: string = 'delete';
}

/** 该动作是否使用普通图片资源（无对应系统符号） */
export function itemActionUsesImage(key: string): boolean {
  return key === ItemActionKey.MOVE || key === ItemActionKey.COPY || key === ItemActionKey.SHARE;
}

/** 统一动作图标 */
export function itemActionIcon(key: string, active: boolean): Resource {
  if (key === ItemActionKey.FAVORITE) {
    return active ? $r('sys.symbol.star_fill') : $r('sys.symbol.star');
  }
  if (key === ItemActionKey.ACTIVITY) {
    return $r('sys.symbol.bolt');
  }
  if (key === ItemActionKey.SHARE) {
    return $r('app.media.ic_share');
  }
  if (key === ItemActionKey.RENAME) {
    return $r('sys.symbol.rename');
  }
  if (key === ItemActionKey.DOWNLOAD) {
    return $r('sys.symbol.download');
  }
  if (key === ItemActionKey.MOVE) {
    return $r('app.media.ic_move');
  }
  if (key === ItemActionKey.COPY) {
    return $r('app.media.ic_copy');
  }
  if (key === ItemActionKey.RESTORE) {
    return $r('sys.symbol.arrow_counterclockwise');
  }
  if (key === ItemActionKey.REMOVE) {
    return $r('sys.symbol.minus_circle');
  }
  if (key === ItemActionKey.DELETE) {
    return $r('sys.symbol.trash');
  }
  return $r('sys.symbol.doc');
}

/** 统一动作顺序权重 */
export function itemActionRank(key: string): number {
  if (key === ItemActionKey.FAVORITE) {
    return 10;
  }
  if (key === ItemActionKey.ACTIVITY) {
    return 20;
  }
  if (key === ItemActionKey.SHARE) {
    return 30;
  }
  if (key === ItemActionKey.RENAME) {
    return 40;
  }
  if (key === ItemActionKey.DOWNLOAD) {
    return 50;
  }
  if (key === ItemActionKey.MOVE) {
    return 60;
  }
  if (key === ItemActionKey.COPY) {
    return 70;
  }
  if (key === ItemActionKey.RESTORE) {
    return 80;
  }
  if (key === ItemActionKey.REMOVE) {
    return 90;
  }
  return 100;
}

/** 生成规范条目 */
export function buildItemAction(key: string, label: ResourceStr, enabled: boolean = true,
  danger: boolean = false, active: boolean = false): SelectionMenuItemSpec {
  const spec: SelectionMenuItemSpec = {
    key: key,
    label: label,
    icon: itemActionIcon(key, active),
    danger: danger,
    enabled: enabled
  };
  if (itemActionUsesImage(key)) {
    spec.imageIcon = true;
  }
  return spec;
}

/** 按统一顺序排序 */
export function orderItemActions(items: SelectionMenuItemSpec[]): SelectionMenuItemSpec[] {
  const ordered: SelectionMenuItemSpec[] = items.slice(0);
  ordered.sort((left: SelectionMenuItemSpec, right: SelectionMenuItemSpec): number => {
    return itemActionRank(left.key) - itemActionRank(right.key);
  });
  return ordered;
}
