import { Strings } from '../common/Strings';

/** 静态文案的元数据后缀，避免与现有 AppStorage 键冲突 */
const RES_SUFFIX: string = '#res';
const KIND_SUFFIX: string = '#kind';
const COUNT_SUFFIX: string = '#count';
const CACHED_SUFFIX: string = '#cached';

/**
 * 备份进度文案存储。
 * 静态状态记录资源 ID，切换语言时可重算；文件名/百分比/错误等动态文本只写原值，
 * 刷新时若当前 LABEL 已被动态文本覆盖则跳过，避免误覆盖。
 */
export class BackupLabelStore {
  private static readonly PHOTO_KEY: string = 'photoBackupLabel';
  private static readonly FILE_KEY: string = 'fileBackupLabel';
  private static readonly CONTACT_KEY: string = 'contactBackupLabel';
  private static readonly BACKGROUND_KEY: string = 'backupBackgroundError';

  /** 写入静态单数文案 */
  static setText(key: string, resId: number): void {
    const text: string = Strings.text(resId);
    AppStorage.setOrCreate<number>(key + RES_SUFFIX, resId);
    AppStorage.setOrCreate<number>(key + KIND_SUFFIX, 0);
    AppStorage.setOrCreate<number>(key + COUNT_SUFFIX, 0);
    AppStorage.setOrCreate<string>(key + CACHED_SUFFIX, text);
    AppStorage.setOrCreate<string>(key, text);
  }

  /** 写入静态复数文案；count 同时用于选择复数形式与填充首个占位符 */
  static setPlural(key: string, resId: number, count: number): void {
    const text: string = Strings.plural(resId, count, [count]);
    AppStorage.setOrCreate<number>(key + RES_SUFFIX, resId);
    AppStorage.setOrCreate<number>(key + KIND_SUFFIX, 1);
    AppStorage.setOrCreate<number>(key + COUNT_SUFFIX, count);
    AppStorage.setOrCreate<string>(key + CACHED_SUFFIX, text);
    AppStorage.setOrCreate<string>(key, text);
  }

  /** 写入带一个数字参数的静态文案（如后台任务错误码） */
  static setTextWithCode(key: string, resId: number, code: number): void {
    const text: string = Strings.text(resId, [code]);
    AppStorage.setOrCreate<number>(key + RES_SUFFIX, resId);
    AppStorage.setOrCreate<number>(key + KIND_SUFFIX, 2);
    AppStorage.setOrCreate<number>(key + COUNT_SUFFIX, code);
    AppStorage.setOrCreate<string>(key + CACHED_SUFFIX, text);
    AppStorage.setOrCreate<string>(key, text);
  }

  /** 写入动态文本（文件名、百分比、错误等），并清除静态元数据 */
  static setRaw(key: string, text: string): void {
    AppStorage.setOrCreate<number>(key + RES_SUFFIX, 0);
    AppStorage.setOrCreate<number>(key + KIND_SUFFIX, 0);
    AppStorage.setOrCreate<number>(key + COUNT_SUFFIX, 0);
    AppStorage.setOrCreate<string>(key + CACHED_SUFFIX, '');
    AppStorage.setOrCreate<string>(key, text);
  }

  /** 按当前语言重算静态文案；当前显示动态文本时不覆盖 */
  static refresh(key: string): void {
    const resId: number = AppStorage.get<number>(key + RES_SUFFIX) ?? 0;
    if (resId <= 0) {
      return;
    }
    const cached: string = AppStorage.get<string>(key + CACHED_SUFFIX) ?? '';
    const current: string = AppStorage.get<string>(key) ?? '';
    if (current !== cached) {
      return;
    }
    const kind: number = AppStorage.get<number>(key + KIND_SUFFIX) ?? 0;
    const count: number = AppStorage.get<number>(key + COUNT_SUFFIX) ?? 0;
    let text: string = '';
    if (kind === 1) {
      text = Strings.plural(resId, count, [count]);
    } else if (kind === 2) {
      text = Strings.text(resId, [count]);
    } else {
      text = Strings.text(resId);
    }
    AppStorage.setOrCreate<string>(key + CACHED_SUFFIX, text);
    AppStorage.setOrCreate<string>(key, text);
  }

  /** 刷新三类备份进度与后台任务错误文案 */
  static refreshAll(): void {
    BackupLabelStore.refresh(BackupLabelStore.PHOTO_KEY);
    BackupLabelStore.refresh(BackupLabelStore.FILE_KEY);
    BackupLabelStore.refresh(BackupLabelStore.CONTACT_KEY);
    BackupLabelStore.refresh(BackupLabelStore.BACKGROUND_KEY);
  }
}
