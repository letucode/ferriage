/** 媒体多文件夹范围路径工具 */
import { Strings } from '../common/Strings';
import { Formatters } from '../common/Formatters';
export class MediaScope {
  /** 规范化路径：去首尾斜杠、去重、排序并折叠父子目录 */
  static normalize(paths: string[]): string[] {
    const cleaned: string[] = [];
    for (let index = 0; index < paths.length; index++) {
      let value: string = paths[index].trim();
      while (value.startsWith('/')) {
        value = value.substring(1);
      }
      while (value.endsWith('/')) {
        value = value.substring(0, value.length - 1);
      }
      if (value.length === 0) {
        return [];
      }
      const segments: string[] = value.split('/');
      const parts: string[] = [];
      for (let partIndex = 0; partIndex < segments.length; partIndex++) {
        if (segments[partIndex].length > 0) {
          parts.push(segments[partIndex]);
        }
      }
      const normalized: string = parts.join('/');
      if (normalized.length === 0) {
        return [];
      }
      if (cleaned.indexOf(normalized) < 0) {
        cleaned.push(normalized);
      }
    }
    cleaned.sort((left: string, right: string): number => Formatters.compareRaw(left, right));
    const result: string[] = [];
    for (let index = 0; index < cleaned.length; index++) {
      let covered: boolean = false;
      for (let resultIndex = 0; resultIndex < result.length; resultIndex++) {
        if (MediaScope.contains(result[resultIndex], cleaned[index])) {
          covered = true;
          break;
        }
      }
      if (!covered) {
        result.push(cleaned[index]);
      }
    }
    return result;
  }

  /** 所选路径的公共祖先；空数组表示账号根目录 */
  static commonAncestor(paths: string[]): string {
    const normalized: string[] = MediaScope.normalize(paths);
    if (normalized.length === 0) {
      return '';
    }
    const firstParts: string[] = normalized[0].split('/');
    let commonLength: number = firstParts.length;
    for (let index = 1; index < normalized.length; index++) {
      const parts: string[] = normalized[index].split('/');
      commonLength = Math.min(commonLength, parts.length);
      for (let partIndex = 0; partIndex < commonLength; partIndex++) {
        if (parts[partIndex] !== firstParts[partIndex]) {
          commonLength = partIndex;
          break;
        }
      }
    }
    if (commonLength <= 0) {
      return '';
    }
    return firstParts.slice(0, commonLength).join('/');
  }

  /** 文件是否位于某个目录之内 */
  static contains(scopePath: string, filePath: string): boolean {
    let scope: string = scopePath.trim();
    while (scope.startsWith('/')) {
      scope = scope.substring(1);
    }
    while (scope.endsWith('/')) {
      scope = scope.substring(0, scope.length - 1);
    }
    if (scope.length === 0) {
      return true;
    }
    let file: string = filePath.trim();
    while (file.startsWith('/')) {
      file = file.substring(1);
    }
    return file === scope || file.startsWith(`${scope}/`);
  }

  /** 文件是否在所选路径范围内；空数组表示整个账号 */
  static allows(paths: string[], filePath: string): boolean {
    const normalized: string[] = MediaScope.normalize(paths);
    if (normalized.length === 0) {
      return true;
    }
    for (let index = 0; index < normalized.length; index++) {
      if (MediaScope.contains(normalized[index], filePath)) {
        return true;
      }
    }
    return false;
  }

  /** 路径最后一级名称 */
  static displayName(path: string): string {
    let value: string = path.trim();
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.length === 0) {
      return '';
    }
    const index: number = value.lastIndexOf('/');
    return index >= 0 ? value.substring(index + 1) : value;
  }

  /** 范围标签：根 / 单文件夹 / 多个文件夹 */
  static label(paths: string[], prefix: string): string {
    const normalized: string[] = MediaScope.normalize(paths);
    if (normalized.length === 0) {
      return prefix;
    }
    if (normalized.length === 1) {
      return `${prefix} / ${MediaScope.displayName(normalized[0])}`;
    }
    return Strings.plural($r('app.plural.folder_count').id, normalized.length, [normalized.length]);
  }

  /** 已选路径名称摘要 */
  static names(paths: string[], limit: number): string {
    const normalized: string[] = MediaScope.normalize(paths);
    if (normalized.length === 0) {
      return '';
    }
    const names: string[] = [];
    for (let index = 0; index < normalized.length; index++) {
      if (names.length >= limit) {
        break;
      }
      names.push(MediaScope.displayName(normalized[index]));
    }
    if (normalized.length > names.length) {
      return Strings.text($r('app.string.scope_names_more').id,
        [Formatters.list(names), normalized.length]);
    }
    return Formatters.list(names);
  }
}
