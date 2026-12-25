/**
 * 本地化格式化工具。
 * 统一日期、时间、数字、字节、百分比与列表连接符，避免手写中文格式。
 * 无 locale 参数的方法使用当前应用语言；带 For 后缀的方法便于单测。
 */

import { intl } from '@kit.LocalizationKit';
import { i18n } from '@kit.LocalizationKit';
import { Strings } from './Strings';

/** 字节单位（各语言通用） */
const BYTE_UNITS: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];

/** 本地化格式化 */
export class Formatters {
  /** 当前应用语言；无法获取时回落到系统 locale 或 en-US */
  static locale(): string {
    try {
      const preferred: string = i18n.System.getAppPreferredLanguage();
      if (preferred.length > 0 && preferred !== 'default') {
        return preferred;
      }
    } catch (error) {
      // 忽略，继续使用系统 locale
    }
    try {
      const system: string = i18n.System.getSystemLocale();
      if (system.length > 0) {
        return system;
      }
    } catch (error) {
      // 忽略，使用英文兜底
    }
    return 'en-US';
  }

  /** 日期 + 时间 */
  static dateTime(ms: number, placeholder: string = '—'): string {
    return Formatters.dateTimeFor(Formatters.locale(), ms, placeholder);
  }

  /** 日期 + 时间（显式 locale） */
  static dateTimeFor(locale: string, ms: number, placeholder: string = '—'): string {
    if (!Number.isFinite(ms) || ms <= 0) {
      return placeholder;
    }
    try {
      const options: intl.DateTimeOptions = {
        year: 'numeric',
        month: '2-digit',
        day: '2-digit',
        hour: '2-digit',
        minute: '2-digit',
        hour12: false
      };
      return new intl.DateTimeFormat(locale, options).format(new Date(ms));
    } catch (error) {
      return placeholder;
    }
  }

  /** 仅日期 */
  static date(ms: number, placeholder: string = '—'): string {
    return Formatters.dateFor(Formatters.locale(), ms, placeholder);
  }

  /** 仅日期（显式 locale） */
  static dateFor(locale: string, ms: number, placeholder: string = '—'): string {
    if (!Number.isFinite(ms) || ms <= 0) {
      return placeholder;
    }
    try {
      const options: intl.DateTimeOptions = {
        year: 'numeric',
        month: '2-digit',
        day: '2-digit'
      };
      return new intl.DateTimeFormat(locale, options).format(new Date(ms));
    } catch (error) {
      return placeholder;
    }
  }

  /** 年/月标题，如“2026年11月”或“November 2026” */
  static month(year: number, monthIndex: number): string {
    return Formatters.monthFor(Formatters.locale(), year, monthIndex);
  }

  /** 年/月标题（显式 locale） */
  static monthFor(locale: string, year: number, monthIndex: number): string {
    try {
      const options: intl.DateTimeOptions = {
        year: 'numeric',
        month: 'long'
      };
      return new intl.DateTimeFormat(locale, options).format(new Date(year, monthIndex, 1));
    } catch (error) {
      return `${year}-${monthIndex + 1}`;
    }
  }

  /** 月/日，如“11月28日”或“Nov 28” */
  static monthDay(ms: number): string {
    return Formatters.monthDayFor(Formatters.locale(), ms);
  }

  /** 月/日（显式 locale） */
  static monthDayFor(locale: string, ms: number): string {
    if (!Number.isFinite(ms) || ms <= 0) {
      return '';
    }
    try {
      const options: intl.DateTimeOptions = {
        month: 'short',
        day: 'numeric'
      };
      return new intl.DateTimeFormat(locale, options).format(new Date(ms));
    } catch (error) {
      return '';
    }
  }

  /** 数字（千分位） */
  static number(value: number): string {
    return Formatters.numberFor(Formatters.locale(), value);
  }

  /** 数字（显式 locale） */
  static numberFor(locale: string, value: number): string {
    try {
      const options: intl.NumberOptions = { maximumFractionDigits: 0 };
      return new intl.NumberFormat(locale, options).format(value);
    } catch (error) {
      return `${value}`;
    }
  }

  /** 字节大小；单位保持通用 */
  static bytes(size: number): string {
    return Formatters.bytesFor(Formatters.locale(), size);
  }

  /** 字节大小（显式 locale） */
  static bytesFor(locale: string, size: number): string {
    if (!Number.isFinite(size) || size <= 0) {
      return `0 ${BYTE_UNITS[0]}`;
    }
    let value: number = size;
    let unit: number = 0;
    while (value >= 1024 && unit < BYTE_UNITS.length - 1) {
      value = value / 1024;
      unit++;
    }
    if (unit === 0) {
      return `${Math.round(value)} ${BYTE_UNITS[unit]}`;
    }
    try {
      const options: intl.NumberOptions = { maximumFractionDigits: 1 };
      const text: string = new intl.NumberFormat(locale, options).format(value);
      return `${text} ${BYTE_UNITS[unit]}`;
    } catch (error) {
      return `${value.toFixed(1)} ${BYTE_UNITS[unit]}`;
    }
  }

  /** 百分比（入参为 0–100） */
  static percent(value: number): string {
    return Formatters.percentFor(Formatters.locale(), value);
  }

  /** 百分比（显式 locale，入参 0–100） */
  static percentFor(locale: string, value: number): string {
    const safe: number = Number.isFinite(value) ? value : 0;
    try {
      const options: intl.NumberOptions = {
        style: 'percent',
        maximumFractionDigits: 0
      };
      return new intl.NumberFormat(locale, options).format(safe / 100);
    } catch (error) {
      return `${Math.round(safe)}%`;
    }
  }

  /** 列表连接符（中文顿号 / 英文逗号） */
  static list(items: string[]): string {
    return items.join(Strings.text($r('app.string.common_list_separator').id));
  }

  private static collatorLocale: string = '';
  private static collatorInstance: intl.Collator | null = null;

  /** 获取当前应用语言的排序器；语言变化时自动重建 */
  private static collator(): intl.Collator {
    const locale: string = Formatters.locale();
    if (Formatters.collatorInstance === null || Formatters.collatorLocale !== locale) {
      Formatters.collatorInstance = new intl.Collator(locale);
      Formatters.collatorLocale = locale;
    }
    return Formatters.collatorInstance;
  }

  /** 名称排序：忽略大小写，按应用语言排序 */
  static compareNames(a: string, b: string): number {
    try {
      return Formatters.collator().compare(a.toLowerCase(), b.toLowerCase());
    } catch (error) {
      return a < b ? -1 : (a > b ? 1 : 0);
    }
  }

  /** 路径/内部键排序：保留大小写，按应用语言排序 */
  static compareRaw(a: string, b: string): number {
    try {
      return Formatters.collator().compare(a, b);
    } catch (error) {
      return a < b ? -1 : (a > b ? 1 : 0);
    }
  }
}
