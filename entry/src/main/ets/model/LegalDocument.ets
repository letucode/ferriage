/**
 * 应用内法务文档数据模型。
 * 正文由开发者维护在 resources/rawfile/legal/*.txt（已被 git 忽略，可自行编辑）。
 */

/** 法务文档类型 */
export enum LegalDocKind {
  Privacy = 'privacy',
  Agreement = 'agreement'
}

/** 一个章节：标题 + 若干段落 */
export class LegalSection {
  title: string = '';
  paragraphs: string[] = [];

  constructor(title: string) {
    this.title = title;
  }
}

/** 完整法务文档 */
export class LegalDocument {
  title: string = '';
  version: string = '';
  effectiveDate: string = '';
  sections: LegalSection[] = [];
}
