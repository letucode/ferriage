/**
 * 缓冲进度计算：兼容“相对可播时长/绝对缓冲位置”，并保证长视频可见。
 */

/** 缓冲进度计算 */
export class MediaBufferMath {
  /** 缓冲大于 0 时进度条至少显示的百分比，避免长视频看不见 */
  static readonly MIN_VISIBLE_PERCENT: number = 1.5;

  /** 计算缓冲段占进度条的百分比 */
  static percent(position: number, bufferedMs: number, durationMs: number,
    fallbackPercent: number): number {
    if (durationMs > 0) {
      const end: number = Math.max(position + bufferedMs, bufferedMs);
      let value: number = end / durationMs * 100;
      if (value < 0) {
        value = 0;
      }
      if (value > 100) {
        value = 100;
      }
      if (bufferedMs > 0 && value > 0 && value < MediaBufferMath.MIN_VISIBLE_PERCENT) {
        value = MediaBufferMath.MIN_VISIBLE_PERCENT;
      }
      return value;
    }
    let fallback: number = fallbackPercent;
    if (fallback < 0) {
      fallback = 0;
    }
    if (fallback > 100) {
      fallback = 100;
    }
    if (fallback > 0 && fallback < MediaBufferMath.MIN_VISIBLE_PERCENT) {
      fallback = MediaBufferMath.MIN_VISIBLE_PERCENT;
    }
    return fallback;
  }
}
