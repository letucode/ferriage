/**
 * 响应式布局断点与尺寸 token。
 * 宽度优先；设备类型只用于能力判断（hover、旋转锁定、窗口化）。
 */

import { pointer } from '@kit.InputKit';

/** 布局宽度类别 */
export class LayoutClass {
  static readonly Compact: string = 'compact';
  static readonly Medium: string = 'medium';
  static readonly Expanded: string = 'expanded';
  static readonly Large: string = 'large';
}

/** 通用尺寸 token */
export class UiTokens {
  /** 底部 Tab 切换为侧栏的宽度 */
  static readonly railBreakpoint: number = 720;
  /** 图标侧栏切换为完整侧栏的宽度 */
  static readonly sidebarBreakpoint: number = 1200;
  /** 居中弹层最大宽度 */
  static readonly dialogMaxWidth: number = 520;
  static readonly sheetMaxWidth: number = 560;
  /** 图标侧栏宽度 */
  static readonly railWidth: number = 96;
  /** 横向导航侧栏最小宽度 */
  static readonly sidebarMinWidth: number = 180;
  /** 横向导航侧栏最大宽度 */
  static readonly sidebarMaxWidth: number = 260;
  /** 页面左右留白 */
  static readonly pagePaddingCompact: number = 16;
  static readonly pagePaddingMedium: number = 24;
  static readonly pagePaddingLarge: number = 32;
  /** 页面标题高度 */
  static readonly headerHeight: number = 56;
  /** 图标按钮与行高 */
  static readonly iconButtonSize: number = 40;
  static readonly rowHeight: number = 44;
  static readonly buttonHeight: number = 42;
  /** 内容列最大宽度（列表类页面，2in1 超宽时居中限宽） */
  static readonly maxContentListWidth: number = 1040;
  /** 内容列最大宽度（设置/表单类页面，可读性优先） */
  static readonly maxContentSettingsWidth: number = 720;
  /** 居中弹层最大高度 */
  static readonly sheetMaxHeight: number = 720;
  /** 弹层圆角 */
  static readonly sheetRadius: number = 24;
}

/** 断点阈值（vp）：全项目唯一来源，禁止在页面内硬编码 */
export class Breakpoints {
  /** 手机 / 平板的边界 */
  static readonly compactMax: number = 600;
  /** 平板单栏 / 宽屏的边界 */
  static readonly mediumMax: number = 840;
  /** 宽屏 / 超宽（PC 全屏）的边界 */
  static readonly largeMin: number = 1200;
}

/** 窗口尺寸类别：由宽度唯一决定 */
export enum WindowSizeClass {
  Compact = 0,
  Medium = 1,
  Expanded = 2,
  Large = 3
}

/** 按窗口宽度返回尺寸类别 */
export function windowSizeClassOf(width: number): WindowSizeClass {
  if (width < Breakpoints.compactMax) {
    return WindowSizeClass.Compact;
  }
  if (width < Breakpoints.mediumMax) {
    return WindowSizeClass.Medium;
  }
  if (width < Breakpoints.largeMin) {
    return WindowSizeClass.Expanded;
  }
  return WindowSizeClass.Large;
}

/** 是否为紧凑（手机竖屏）宽度 */
export function isCompactWidth(width: number): boolean {
  return width < Breakpoints.compactMax;
}

/** 是否为展开及以上（平板横屏 / PC 单栏）宽度 */
export function isExpandedWidth(width: number): boolean {
  return width >= Breakpoints.mediumMax;
}

/** 是否为超宽（PC 全屏）宽度 */
export function isLargeWidth(width: number): boolean {
  return width >= Breakpoints.largeMin;
}

/** 弹层是否应居中显示（平板/PC 用居中弹窗，手机用底部半模态） */
export function centerSheet(width: number): boolean {
  return width >= Breakpoints.mediumMax;
}

/** 列表类页面的内容最大宽度 */
export function maxContentWidthOf(width: number): number {
  return width >= Breakpoints.largeMin ? UiTokens.maxContentListWidth : width;
}

/** 设置/表单类页面的内容最大宽度 */
export function settingsContentWidthOf(width: number): number {
  if (width >= Breakpoints.largeMin) {
    return UiTokens.maxContentSettingsWidth;
  }
  return width;
}

/** 详情/二级页在宽屏下为居中限宽所需的左右留白（窄屏保持 16vp） */
export function detailSidePadding(windowWidth: number, maxContentWidth: number): number {
  const extra: number = Math.round((windowWidth - maxContentWidth) / 2);
  return extra > UiTokens.pagePaddingCompact ? extra : UiTokens.pagePaddingCompact;
}

/** 设置鼠标指针手型（hover 进入）或恢复默认（离开） */
export function setHandCursor(hover: boolean): void {
  try {
    cursorControl.setCursor(hover ? pointer.PointerStyle.HAND_POINTING : pointer.PointerStyle.DEFAULT);
  } catch (error) {
    // 非鼠标设备或调用失败时忽略
  }
}

/** 滚动条策略：宽屏显示、手机隐藏，兼顾桌面可见性与移动端简洁 */
export function scrollBarState(windowWidth: number): BarState {
  return windowWidth >= Breakpoints.mediumMax ? BarState.Auto : BarState.Off;
}

/** 根据窗口宽度返回布局类别 */
export function layoutClassOf(width: number): string {
  if (width < 600) {
    return LayoutClass.Compact;
  }
  if (width < 840) {
    return LayoutClass.Medium;
  }
  if (width < UiTokens.sidebarBreakpoint) {
    return LayoutClass.Expanded;
  }
  return LayoutClass.Large;
}

/** 根据窗口宽度返回页面左右留白 */
export function pagePaddingOf(width: number): number {
  const layout: string = layoutClassOf(width);
  if (layout === LayoutClass.Compact) {
    return UiTokens.pagePaddingCompact;
  }
  if (layout === LayoutClass.Large) {
    return UiTokens.pagePaddingLarge;
  }
  return UiTokens.pagePaddingMedium;
}

/** 内容可用宽度（扣除侧栏后） */
export function contentWidthOf(windowWidth: number, railWidth: number, safeLeft: number,
  safeRight: number): number {
  const left: number = railWidth > 0 ? railWidth : safeLeft;
  return Math.max(240, windowWidth - left - safeRight);
}

/** 是否使用图标侧栏 */
export function useRail(width: number): boolean {
  return width >= UiTokens.railBreakpoint;
}

/** 横向导航侧栏宽度：按窗口宽度自适应，限制在 180~260vp */
export function sidebarWidthOf(windowWidth: number): number {
  const preferred: number = Math.round(windowWidth * 0.18);
  if (preferred < UiTokens.sidebarMinWidth) {
    return UiTokens.sidebarMinWidth;
  }
  if (preferred > UiTokens.sidebarMaxWidth) {
    return UiTokens.sidebarMaxWidth;
  }
  return preferred;
}
