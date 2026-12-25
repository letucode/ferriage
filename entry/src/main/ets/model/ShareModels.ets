import { CloudFile, FileShare, LinkShare } from './Models';

/** 单个文件的共享数据集合 */
export interface FileShareBundle {
  file: CloudFile;
  shares: FileShare[];
  links: LinkShare[];
}

/** 批量内部共享结果 */
export interface BatchShareResult {
  success: number;
  skipped: number;
  failed: number;
  firstError: string;
}

/** 批量创建成功的链接及所属文件 */
export interface BatchLinkEntry {
  filePath: string;
  link: LinkShare;
}

/** 批量链接创建结果 */
export interface BatchLinkResult {
  links: LinkShare[];
  entries: BatchLinkEntry[];
  failed: number;
  firstError: string;
}
