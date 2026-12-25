/**
 * 资源文案访问层。
 * 组件内优先使用 $r()；需要在非 UI 上下文（服务层、AppStorage、持久化记录、Toast）取到
 * string 时统一走本类，保证文案集中管理与多语言可扩展。
 */

import { common } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 日志域 */
const DOMAIN: number = 0x0000;
/** 日志标签 */
const TAG: string = 'Strings';

/** 资源文案访问层 */
export class Strings {
  private static rm: resourceManager.ResourceManager | undefined = undefined;

  /** 由 Ability 在启动时注入资源管理器 */
  static init(resource: resourceManager.ResourceManager): void {
    Strings.rm = resource;
  }

  /** 从上下文注入资源管理器 */
  static initFromContext(context: common.Context): void {
    Strings.rm = context.resourceManager;
  }

  /** 把 ResourceStr 解析为字符串；用于无障碍、日志等必须 string 的场景 */
  static resolve(value: ResourceStr): string {
    return typeof value === 'string' ? value : Strings.text(value.id);
  }

  /** 是否已初始化 */
  static ready(): boolean {
    return Strings.rm !== undefined;
  }

  /** 取文案；未初始化或取不到时返回空串并记录日志，不抛异常 */
  static text(resId: number, args?: Array<string | number>): string {
    return Strings.textOr(resId, '', args);
  }

  /** 取文案；失败时返回调用方提供的兜底文案 */
  static textOr(resId: number, fallback: string, args?: Array<string | number>): string {
    const resource: resourceManager.ResourceManager | undefined = Strings.rm;
    if (resource === undefined) {
      hilog.warn(DOMAIN, TAG, 'resource manager not initialized, resId=%{public}d', resId);
      return fallback;
    }
    try {
      if (args === undefined || args.length === 0) {
        return resource.getStringSync(resId);
      }
      return resource.getStringSync(resId, ...args);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'getStringSync failed, resId=%{public}d', resId);
      return fallback;
    }
  }

  /** 取单复数文案；count 用于选择复数形式，args 用于填充占位符（默认用 count 填充首个） */
  static plural(resId: number, count: number, args?: Array<string | number>): string {
    const resource: resourceManager.ResourceManager | undefined = Strings.rm;
    if (resource === undefined) {
      hilog.warn(DOMAIN, TAG, 'resource manager not initialized, resId=%{public}d', resId);
      return '';
    }
    try {
      const params: Array<string | number> = args !== undefined ? args : [count];
      return resource.getIntPluralStringValueSync(resId, count, ...params);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'getIntPluralStringValueSync failed, resId=%{public}d', resId);
      return '';
    }
  }
}
