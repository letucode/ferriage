import { CloudFile } from '../model/Models';

/** 相册照片显示名：优先 nc:file-name，缺失时剥离 DAV 名的 {fileId}- 前缀 */
export function albumPhotoDisplayName(file: CloudFile): string {
  if (file.displayName.length > 0) {
    return file.displayName;
  }
  const prefix: string = `${file.fileId}-`;
  if (file.fileId.length > 0 && file.name.startsWith(prefix)) {
    return file.name.substring(prefix.length);
  }
  return file.name;
}
