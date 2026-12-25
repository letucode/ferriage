/**
 * 跨输入方式（触摸/鼠标/键盘）的统一交互辅助。
 * 集中双击判定、激活键与修饰键判断，避免各页面各写一套。
 */

import { KeyCode } from '@ohos.multimodalInput.keyCode';

/** 鼠标双击判定阈值（毫秒） */
export const DOUBLE_CLICK_MS: number = 400;

/**
 * 按条目 key 维护鼠标双击状态。
 * 命中一次双击后立即复位，避免三击被误判为第二次双击。
 */
export class DoubleClickTracker {
  private lastKey: string = '';
  private lastAt: number = 0;

  /** 返回本次鼠标点击是否构成同一 key 的双击 */
  isDouble(key: string): boolean {
    const now: number = Date.now();
    const matched: boolean = key === this.lastKey && (now - this.lastAt) <= DOUBLE_CLICK_MS;
    if (matched) {
      this.lastKey = '';
      this.lastAt = 0;
    } else {
      this.lastKey = key;
      this.lastAt = now;
    }
    return matched;
  }
}

/** Ctrl 是否按下；KeyEvent 的 getModifierKeyState 为可选方法，需先判空 */
export function isCtrlPressed(event: KeyEvent): boolean {
  return event.getModifierKeyState !== undefined
    ? event.getModifierKeyState(['Ctrl']) : false;
}

/** 是否为 Enter / Space 激活键（仅在按下时返回 true） */
export function isActivateKey(event: KeyEvent): boolean {
  return event.type === KeyType.Down &&
    (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE);
}

/** 是否为 Esc 取消键（仅在按下时返回 true） */
export function isEscapeKey(event: KeyEvent): boolean {
  return event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE;
}

/** Ctrl + 数字键返回 1..9；非该组合返回 0（用于页签快捷切换） */
export function ctrlDigit(event: KeyEvent): number {
  if (!isCtrlPressed(event)) {
    return 0;
  }
  switch (event.keyCode) {
    case KeyCode.KEYCODE_1:
      return 1;
    case KeyCode.KEYCODE_2:
      return 2;
    case KeyCode.KEYCODE_3:
      return 3;
    case KeyCode.KEYCODE_4:
      return 4;
    case KeyCode.KEYCODE_5:
      return 5;
    case KeyCode.KEYCODE_6:
      return 6;
    case KeyCode.KEYCODE_7:
      return 7;
    case KeyCode.KEYCODE_8:
      return 8;
    case KeyCode.KEYCODE_9:
      return 9;
    default:
      return 0;
  }
}
