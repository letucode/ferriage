/**
 * 应用内法务文档加载与解析。
 * 正文来源：resources/rawfile/legal/{privacy-policy,user-agreement}.txt
 * 该目录被 git 忽略，正文由开发者自行编辑；文件缺失时返回空文档，由界面兜底提示。
 */

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { LegalDocument, LegalDocKind, LegalSection } from '../model/LegalDocument';

const PRIVACY_FILE: string = 'legal/privacy-policy.txt';
const AGREEMENT_FILE: string = 'legal/user-agreement.txt';

/** 法务文档服务 */
export class LegalDocumentService {
  /** 加载指定类型的法务文档（失败时返回空文档） */
  static async load(context: common.Context, kind: LegalDocKind): Promise<LegalDocument> {
    const file: string = kind === LegalDocKind.Agreement ? AGREEMENT_FILE : PRIVACY_FILE;
    try {
      const data: Uint8Array = await context.resourceManager.getRawFileContent(file);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      const text: string = decoder.decodeToString(data);
      return LegalDocumentService.parse(text);
    } catch (error) {
      return new LegalDocument();
    }
  }

  /**
   * 解析纯文本协议。
   * 约定：# 文档标题；`版本：`/`版本:` 版本；`生效日期：`/`生效日期:` 生效日期；
   * ## 章节标题；空行分段；其余非空行累积为当前段落。
   */
  static parse(text: string): LegalDocument {
    const doc: LegalDocument = new LegalDocument();
    const lines: string[] = text.split('\n');
    let current: LegalSection | null = null;
    let buffer: string = '';

    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        if (current !== null && buffer.length > 0) {
          current.paragraphs.push(buffer);
          buffer = '';
        }
        continue;
      }
      if (line.startsWith('## ')) {
        if (current !== null && buffer.length > 0) {
          current.paragraphs.push(buffer);
          buffer = '';
        }
        current = new LegalSection(line.substring(3).trim());
        doc.sections.push(current);
        continue;
      }
      if (line.startsWith('# ')) {
        doc.title = line.substring(2).trim();
        continue;
      }
      if (line.startsWith('版本：') || line.startsWith('版本:')) {
        doc.version = LegalDocumentService.metaValue(line);
        continue;
      }
      if (line.startsWith('生效日期：') || line.startsWith('生效日期:')) {
        doc.effectiveDate = LegalDocumentService.metaValue(line);
        continue;
      }
      if (current === null) {
        current = new LegalSection('');
        doc.sections.push(current);
      }
      if (LegalDocumentService.isListItem(line)) {
        if (buffer.length > 0) {
          current.paragraphs.push(buffer);
          buffer = '';
        }
        current.paragraphs.push(line);
        continue;
      }
      if (buffer.length > 0) {
        buffer = buffer + ' ' + line;
      } else {
        buffer = line;
      }
    }
    if (current !== null && buffer.length > 0) {
      current.paragraphs.push(buffer);
    }
    return doc;
  }

  /** 是否为列表项（- 、* 、•  或 1. 2. 这类有序项），列表项单独成段 */
  private static isListItem(line: string): boolean {
    if (line.startsWith('- ') || line.startsWith('* ') || line.startsWith('• ')) {
      return true;
    }
    const dot: number = line.indexOf('. ');
    if (dot <= 0) {
      return false;
    }
    for (let i = 0; i < dot; i++) {
      const code: number = line.charCodeAt(i);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    return true;
  }

  /** 取 `键：值` / `键:值` 中冒号后的内容 */
  private static metaValue(line: string): string {
    const fullIdx: number = line.indexOf('：');
    const halfIdx: number = line.indexOf(':');
    let pos: number = fullIdx;
    if (pos < 0 || (halfIdx >= 0 && halfIdx < pos)) {
      pos = halfIdx;
    }
    if (pos < 0) {
      return '';
    }
    return line.substring(pos + 1).trim();
  }
}
