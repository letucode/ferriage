/**
 * 统一反馈：轻提示与确认框。
 * 各页面通过本模块调用，保证文案层级、危险色与按钮顺序一致。
 */

import { AppTheme } from './Theme';
import { ErrorMapper } from './ErrorMapper';
import { Strings } from './Strings';

/** 确认框配置 */
export interface ConfirmOptions {
  title: ResourceStr;
  message: ResourceStr;
  confirmText: ResourceStr;
  /** 默认「取消」 */
  cancelText?: ResourceStr;
  /** 危险操作：确认按钮使用危险色 */
  danger: boolean;
  /** 取消或点击外部关闭时回调（可选） */
  onCancel?: () => void;
}

/** 反馈工具集 */
export class UiFeedback {
  /** 短提示时长 */
  static readonly TOAST_SHORT: number = 1800;
  /** 长提示时长 */
  static readonly TOAST_LONG: number = 2000;

  /** 轻提示（资源 id，支持占位参数） */
  static toast(ctx: UIContext, resId: number, args?: Array<string | number>): void {
    UiFeedback.toastText(ctx, UiFeedback.resolve(ctx, resId, args));
  }

  /** 轻提示（已本地化的动态文案） */
  static toastText(ctx: UIContext, message: string): void {
    if (message.length === 0) {
      return;
    }
    try {
      ctx.getPromptAction().showToast({ message: message, duration: UiFeedback.TOAST_SHORT });
    } catch (error) {
      // 提示失败不影响主流程
    }
  }

  /** 错误提示：走统一错误映射，未知异常使用兜底资源 */
  static error(ctx: UIContext, error: Object, fallbackResId: number): void {
    UiFeedback.toastText(ctx, ErrorMapper.toUserText(error, fallbackResId));
  }

  /** 确认框：取消在左、确认在右；危险操作确认按钮用危险色 */
  static confirm(ctx: UIContext, options: ConfirmOptions, onConfirm: () => void): void {
    const cancelText: ResourceStr = options.cancelText !== undefined
      ? options.cancelText
      : $r('app.string.common_cancel');
    try {
      ctx.showAlertDialog({
        title: options.title,
        message: options.message,
        autoCancel: true,
        primaryButton: {
          value: cancelText,
          fontColor: AppTheme.textSecondary,
          action: (): void => {
            if (options.onCancel !== undefined) {
              options.onCancel();
            }
          }
        },
        secondaryButton: {
          value: options.confirmText,
          fontColor: options.danger ? AppTheme.danger : AppTheme.accent,
          action: (): void => {
            onConfirm();
          }
        }
      });
    } catch (error) {
      // 弹窗失败时静默，避免阻塞
    }
  }

  /** 单按钮提示框：用于必须阅读的引导文案 */
  static alert(ctx: UIContext, title: ResourceStr, message: ResourceStr): void {
    try {
      ctx.showAlertDialog({
        title: title,
        message: message,
        autoCancel: true,
        confirm: {
          value: $r('app.string.common_confirm'),
          fontColor: AppTheme.accent,
          action: (): void => {}
        }
      });
    } catch (error) {
      // 弹窗失败时静默，避免阻塞
    }
  }

  /** 解析资源；优先使用已初始化的 Strings，回退到 UIContext 的资源管理器 */
  private static resolve(ctx: UIContext, resId: number, args?: Array<string | number>): string {
    const fromStrings: string = Strings.text(resId, args);
    if (fromStrings.length > 0) {
      return fromStrings;
    }
    const host = ctx.getHostContext();
    if (host === undefined) {
      return '';
    }
    try {
      if (args === undefined || args.length === 0) {
        return host.resourceManager.getStringSync(resId);
      }
      return host.resourceManager.getStringSync(resId, ...args);
    } catch (error) {
      return '';
    }
  }
}
