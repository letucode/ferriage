import { UIContext } from '@kit.ArkUI';

const MENU_MIN_WIDTH: number = 140;
const MENU_HARD_MAX: number = 480;
const MENU_EXTRA_WIDTH: number = 67;
const MENU_SCREEN_MARGIN: number = 24;

/** 按窗口宽度计算菜单上限，避免窄屏溢出、宽屏被硬性上限卡住（单位 vp） */
export function compactMenuMaxWidth(windowWidth: number): number {
  return Math.max(MENU_MIN_WIDTH, Math.min(MENU_HARD_MAX, windowWidth - MENU_SCREEN_MARGIN));
}

/** 按最长文案计算紧凑菜单宽度，单位 vp */
export function compactMenuWidthOf(context: UIContext, labels: string[],
  minWidth: number = MENU_MIN_WIDTH, maxWidth: number = MENU_HARD_MAX,
  extraWidth: number = MENU_EXTRA_WIDTH): number {
  try {
    const measure = context.getMeasureUtils();
    let maxTextPx: number = 0;
    for (let index = 0; index < labels.length; index++) {
      const width: number = measure.measureText({
        textContent: labels[index],
        fontSize: 13,
        fontFamily: 'HarmonyOS Sans'
      });
      if (width > maxTextPx) {
        maxTextPx = width;
      }
    }
    const contentWidth: number = context.px2vp(maxTextPx) + extraWidth;
    return Math.max(minWidth, Math.min(maxWidth, Math.ceil(contentWidth)));
  } catch (error) {
    return Math.max(minWidth, Math.min(maxWidth, 188));
  }
}
