/**
 * 导航栏页签配置。
 * 设置页入口与二级页面共用选项与开关计算；文件与设置固定显示。
 */

/** 可配置的导航页签 */
export interface NavigationTabOption {
  index: number;
  label: ResourceStr;
  description: ResourceStr;
}

/** 可配置页签（文件 0 与设置固定显示，不在此列） */
export const NAVIGATION_TAB_OPTIONS: NavigationTabOption[] = [
  { index: 1, label: $r('app.string.tab_favorites'), description: $r('app.string.tab_favorites_desc') },
  { index: 2, label: $r('app.string.tab_media'), description: $r('app.string.tab_media_desc') },
  { index: 3, label: $r('app.string.tab_albums'), description: $r('app.string.tab_albums_desc') },
  { index: 4, label: $r('app.string.tab_activity'), description: $r('app.string.tab_activity_desc') }
];

/** 默认显示：文件、收藏、媒体 */
export const DEFAULT_NAVIGATION_TABS: string = '0,1,2';

/** 判断某个页签是否启用 */
export function isNavigationTabOn(value: string, index: number): boolean {
  const parts: string[] = value.split(',');
  for (let i = 0; i < parts.length; i++) {
    if (parts[i].trim() === `${index}`) {
      return true;
    }
  }
  return false;
}

/** 切换页签并返回规范化后的配置（去重、排序、强制包含文件页签） */
export function toggleNavigationTab(value: string, index: number, on: boolean): string {
  const kept: number[] = [];
  const parts: string[] = value.split(',');
  for (let i = 0; i < parts.length; i++) {
    const item: number = Number(parts[i].trim());
    // 仅接受合法的页签索引 0..4，丢弃损坏/越界值，保持与布局计算一致
    if (!isNaN(item) && item >= 0 && item <= 4 && item !== index) {
      kept.push(item);
    }
  }
  if (on) {
    kept.push(index);
  }
  if (kept.indexOf(0) < 0) {
    kept.push(0);
  }
  kept.sort((a: number, b: number): number => a - b);
  const joined: string[] = [];
  for (let i = 0; i < kept.length; i++) {
    joined.push(`${kept[i]}`);
  }
  return joined.join(',');
}
