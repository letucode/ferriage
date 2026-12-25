import { display, UIContext } from '@kit.ArkUI';

/** 页面切换统一动效：300ms 纯淡入淡出 */
export class PageMotion {
  static readonly duration: number = 300;
  static readonly curve: Curve = Curve.EaseInOut;

  /**
   * 全屏页面转场时长：按设备物理对角线分档。
   * >12 英寸用 300ms；8.5–12 英寸与 <8.5 英寸设备用 250ms（均满足各档下限）。
   */
  static fullScreenDuration(): number {
    try {
      const info = display.getDefaultDisplaySync();
      const dpi: number = info.densityPixels > 0 ? info.densityPixels * 160 : 160;
      const inches: number =
        Math.sqrt(info.width * info.width + info.height * info.height) / dpi;
      return inches > 12 ? 300 : 250;
    } catch (error) {
      return 250;
    }
  }
  /** 路由转场保护窗口：避免快速连按返回连续弹栈 */
  private static activeUntilMs: number = 0;

  /** 主界面 Tab 条件页面 */
  static page(): TransitionEffect {
    return TransitionEffect.OPACITY.animation({
      duration: PageMotion.duration,
      curve: PageMotion.curve
    });
  }

  /** 标记路由转场正在执行 */
  static markActive(): void {
    PageMotion.activeUntilMs = Date.now() + PageMotion.duration + 80;
  }

  /** 路由转场是否仍在保护窗口内 */
  static isActive(): boolean {
    return Date.now() < PageMotion.activeUntilMs;
  }

  /** NavDestination 路由页：进入淡入、退出淡出 */
  static navTransition(operation: NavigationOperation, isEnter: boolean,
    ui: UIContext, setOpacity: (value: number) => void): NavDestinationTransition {
    return {
      duration: PageMotion.duration,
      curve: PageMotion.curve,
      event: (): void => {
        PageMotion.markActive();
        // 只有 POP 的退出页需要淡出；PUSH 时旧页面保持不动，新页面覆盖淡入
        const target: number = operation === NavigationOperation.POP && !isEnter ? 0 : 1;
        // 显式驱动动画，避免仅赋值导致系统使用默认极短过渡
        ui.animateTo({ duration: PageMotion.duration, curve: PageMotion.curve }, (): void => {
          setOpacity(target);
        });
      },
      onTransitionEnd: (): void => {
        // 进入动画结束（含 POP 后重新露出的页面）强制恢复完全可见
        if (isEnter) {
          setOpacity(1);
        }
      }
    };
  }
}
