/**
 * 全局主题与通用工具函数。
 * 包含品牌色板、玻璃质感色、圆角/阴影常量，以及字节、时间、文件徽标等格式化工具。
 */

import { Strings } from './Strings';
import { Formatters } from './Formatters';

/** 应用主题常量：统一语义色、圆角与阴影，保证各页面视觉一致 */
export class AppTheme {
  /** 品牌主色（Nextcloud 蓝） */
  static get accent(): ResourceColor {
    return $r('app.color.accent');
  }
  /** 系统菜单使用的主色（ActionMenu 只接受字符串） */
  static readonly accentMenu: string = '#0082C9';
  /** 深品牌色 */
  static get accentDeep(): ResourceColor {
    return $r('app.color.accent_deep');
  }
  /** 亮品牌色 */
  static get accentLight(): ResourceColor {
    return $r('app.color.accent_light');
  }
  /** 主色浅底 */
  static get accentSoft(): ResourceColor {
    return $r('app.color.accent_soft');
  }
  /** 主色更浅底 */
  static get accentFaint(): ResourceColor {
    return $r('app.color.accent_faint');
  }
  /** 页面背景 */
  static get pageBackground(): ResourceColor {
    return $r('app.color.page_bg');
  }
  /** 预览页统一背景（跟随系统深浅色） */
  static get previewBackground(): ResourceColor {
    return $r('app.color.preview_bg');
  }
  /** 预览顶栏渐变起点 */
  static get previewScrimStart(): ResourceColor {
    return $r('app.color.preview_scrim_start');
  }
  /** 预览顶栏渐变终点 */
  static get previewScrimEnd(): ResourceColor {
    return $r('app.color.preview_scrim_end');
  }
  /** 预览浮层控件底色 */
  static get previewControlBackground(): ResourceColor {
    return $r('app.color.preview_control_bg');
  }
  /** 预览浮层控件描边 */
  static get previewControlBorder(): ResourceColor {
    return $r('app.color.preview_control_border');
  }
  /** 预览进度条轨道色 */
  static get previewTrack(): ResourceColor {
    return $r('app.color.preview_track');
  }
  /** 预览浮层深色玻璃底（不随浅色/深色主题变化） */
  static get previewChromeBackground(): ResourceColor {
    return 'rgba(20, 20, 20, 0.52)';
  }
  /** 预览浮层主文字/图标 */
  static get previewChromeText(): ResourceColor {
    return 'rgba(255, 255, 255, 0.94)';
  }
  /** 预览浮层次级文字 */
  static get previewChromeTextSecondary(): ResourceColor {
    return 'rgba(255, 255, 255, 0.70)';
  }
  /** 标准表面 */
  static get surface(): ResourceColor {
    return $r('app.color.surface');
  }
  /** 次级表面 */
  static get surfaceAlt(): ResourceColor {
    return $r('app.color.surface_alt');
  }
  /** 卡片表面（约 72% 白 / 深色 8% 白） */
  static get surfaceCard(): ResourceColor {
    return $r('app.color.surface_card');
  }
  /** 半模态/二级页整页背景（浅色近白，深色深底） */
  static get sheet(): ResourceColor {
    return $r('app.color.sheet_bg');
  }
  /** 主文字色 */
  static get textPrimary(): ResourceColor {
    return $r('app.color.text_primary');
  }
  /** 次级文字色 */
  static get textSecondary(): ResourceColor {
    return $r('app.color.text_secondary');
  }
  /** 三级文字色（提示/占位） */
  static get textTertiary(): ResourceColor {
    return $r('app.color.text_tertiary');
  }
  /** 常规玻璃底 */
  static get glass(): ResourceColor {
    return $r('app.color.glass');
  }
  /** 强玻璃底（用于浮层） */
  static get glassStrong(): ResourceColor {
    return $r('app.color.glass_strong');
  }
  /** 弱玻璃底 */
  static get glassFaint(): ResourceColor {
    return $r('app.color.glass_faint');
  }
  /** 高光描边色 */
  static get stroke(): ResourceColor {
    return $r('app.color.stroke');
  }
  /** 柔和分隔线色 */
  static get strokeSoft(): ResourceColor {
    return $r('app.color.stroke_soft');
  }
  /** 输入框底色 */
  static get inputBackground(): ResourceColor {
    return $r('app.color.input_bg');
  }
  /** 遮罩色 */
  static get overlay(): ResourceColor {
    return $r('app.color.overlay');
  }
  /** 危险/错误色 */
  static get danger(): ResourceColor {
    return $r('app.color.danger');
  }
  /** 成功色 */
  static get success(): ResourceColor {
    return $r('app.color.success');
  }
  /** 警告色 */
  static get warning(): ResourceColor {
    return $r('app.color.warning');
  }
  /** 底部导航渐变起点 */
  static get tabBarStart(): ResourceColor {
    return $r('app.color.tab_bar_start');
  }
  /** 底部导航渐变中点 */
  static get tabBarMid(): ResourceColor {
    return $r('app.color.tab_bar_mid');
  }
  /** 底部导航渐变终点 */
  static get tabBarEnd(): ResourceColor {
    return $r('app.color.tab_bar_end');
  }
  /** 底部导航描边 */
  static get tabBarBorder(): ResourceColor {
    return $r('app.color.tab_bar_border');
  }
  /** 小圆角 */
  static readonly radiusSmall: number = 12;
  /** 二级页卡片圆角 */
  static readonly radiusCard: number = 16;
  /** 中圆角 */
  static readonly radiusMedium: number = 18;
  /** 大圆角 */
  static readonly radiusLarge: number = 26;
  /** 超大圆角 */
  static readonly radiusHuge: number = 32;
  /** 页面标准内边距 */
  static readonly pagePadding: number = 20;
  /** 标准卡片阴影 */
  static get shadow(): ShadowOptions {
    return {
      radius: 28,
      color: $r('app.color.shadow'),
      offsetX: 0,
      offsetY: 12
    };
  }
  /** 轻柔阴影（小浮层使用） */
  static get shadowSoft(): ShadowOptions {
    return {
      radius: 16,
      color: $r('app.color.shadow'),
      offsetX: 0,
      offsetY: 6
    };
  }
}

/** 字号令牌：全项目统一文字层级 */
export class AppType {
  /** 页面/详情标题 */
  static readonly title: number = 24;
  /** 次级标题 */
  static readonly titleMd: number = 18;
  /** 强调展示（统计数字） */
  static readonly displaySm: number = 22;
  /** 卡片/区块标题 */
  static readonly headline: number = 17;
  /** 大号正文/卡片标题 */
  static readonly bodyLg: number = 16;
  /** 正文主信息 */
  static readonly body: number = 15;
  /** 小号正文 */
  static readonly bodySm: number = 14;
  /** 次级信息 */
  static readonly sub: number = 13;
  /** 加粗小标题 */
  static readonly captionLg: number = 12;
  /** 辅助/说明 */
  static readonly caption: number = 11;
  /** 极小标注（角标/时间） */
  static readonly micro: number = 10;
  /** 微型数字（角标） */
  static readonly microXs: number = 9;
  /** 列表/导航箭头：保证 SymbolGlyph 渲染墨迹宽 ≥8vp（chevron 宽约 0.5×字号） */
  static readonly iconChevron: number = 18;
}

/** 间距令牌：统一内边距与区块间距 */
export class AppSpace {
  static readonly xs: number = 4;
  static readonly sm: number = 8;
  static readonly md: number = 16;
  static readonly lg: number = 20;
  static readonly xl: number = 24;
}

/** 将字节数格式化为可读文本（按当前语言格式化数字） */
export function formatBytes(bytes: number): string {
  return Formatters.bytes(bytes);
}

/** 将毫秒时间戳格式化为本地日期与时间 */
export function formatDateTime(ms: number): string {
  return Formatters.dateTime(ms);
}

/** 将毫秒时间戳格式化为相对时间（刚刚/N 分钟前/N 小时前/N 天前） */
export function formatRelativeTime(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) {
    return '';
  }
  const diff: number = Date.now() - ms;
  if (diff < 60000) {
    return Strings.text($r('app.string.time_just_now').id);
  }
  if (diff < 3600000) {
    return Strings.text($r('app.string.time_minutes_ago').id,
      [Math.floor(diff / 60000)]);
  }
  if (diff < 86400000) {
    return Strings.text($r('app.string.time_hours_ago').id,
      [Math.floor(diff / 3600000)]);
  }
  if (diff < 604800000) {
    return Strings.text($r('app.string.time_days_ago').id,
      [Math.floor(diff / 86400000)]);
  }
  return formatDateTime(ms);
}

/** 取文件名扩展名（大写），无扩展名返回空串 */
export function fileExtension(name: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0 || dot === name.length - 1) {
    return '';
  }
  return name.substring(dot + 1).toUpperCase();
}

/** 扩展名是否属于指定集合 */
function hasExtension(ext: string, values: string[]): boolean {
  for (let index = 0; index < values.length; index++) {
    if (ext === values[index]) {
      return true;
    }
  }
  return false;
}


/** 生成文件类型徽标文本（DIR/扩展名/IMG/VID/AUD/PDF/FILE） */
export function fileBadge(name: string, isDir: boolean, mimeType: string): string {
  if (isDir) {
    return 'DIR';
  }
  const ext: string = fileExtension(name);
  if (ext.length > 0 && ext.length <= 5) {
    return ext;
  }
  if (mimeType.startsWith('image/')) {
    return 'IMG';
  }
  if (mimeType.startsWith('video/')) {
    return 'VID';
  }
  if (mimeType.startsWith('audio/')) {
    return 'AUD';
  }
  if (mimeType.indexOf('pdf') >= 0) {
    return 'PDF';
  }
  return 'FILE';
}

/** 根据文件类型返回徽标配色 */
export function fileAccent(name: string, isDir: boolean, mimeType: string): string {
  if (isDir) {
    return '#0082C9';
  }
  if (mimeType.startsWith('image/')) {
    return '#2E9E6B';
  }
  if (mimeType.startsWith('video/')) {
    return '#7A5AF8';
  }
  if (mimeType.startsWith('audio/')) {
    return '#E87A3A';
  }
  if (mimeType.indexOf('pdf') >= 0) {
    return '#D9534F';
  }
  if (mimeType.indexOf('zip') >= 0 || mimeType.indexOf('compressed') >= 0) {
    return '#B07A2A';
  }
  const ext: string = fileExtension(name);
  if (ext === 'DOC' || ext === 'DOCX' || ext === 'ODT') {
    return '#2C6BD6';
  }
  if (ext === 'XLS' || ext === 'XLSX' || ext === 'CSV') {
    return '#2E9E6B';
  }
  if (ext === 'PPT' || ext === 'PPTX') {
    return '#D9743A';
  }
  return '#5C6C82';
}

/** 取名称首字母作为头像文字，空名返回 N */
export function initialsOf(value: string): string {
  const text: string = value.trim();
  if (text.length === 0) {
    return 'N';
  }
  return text.substring(0, 1).toUpperCase();
}

/** 从服务器地址中提取主机名（去掉协议与路径） */
export function prettyHost(serverUrl: string): string {
  let text: string = serverUrl;
  text = text.replace('https://', '');
  text = text.replace('http://', '');
  const slash: number = text.indexOf('/');
  return slash >= 0 ? text.substring(0, slash) : text;
}

/** 文件类型分类 */
export enum FileKind {
  Folder = 0,
  Image = 1,
  Video = 2,
  Audio = 3,
  Pdf = 4,
  Word = 5,
  Sheet = 6,
  Slides = 7,
  Archive = 8,
  Code = 9,
  Text = 10,
  Font = 11,
  Ebook = 12,
  Installer = 13,
  Design = 14,
  Generic = 15,
  Calendar = 16,
  VCard = 17,
  Mindmap = 18,
  Whiteboard = 19,
  Form = 20,
  Ofd = 21,
  Url = 22
}

/** 判断文件所属类型分类（MIME 优先，扩展名兜底） */
export function fileKindOf(name: string, isDir: boolean, mimeType: string): FileKind {
  if (isDir) {
    return FileKind.Folder;
  }
  const mime: string = mimeType.toLowerCase();
  const ext: string = fileExtension(name);
  // URL / 网络快捷方式：必须早于 text/* 兜底
  if (mime === 'text/uri-list' || mime.indexOf('internet-shortcut') >= 0 ||
    hasExtension(ext, ['URL', 'WEBDLOC'])) {
    return FileKind.Url;
  }
  // MIME 优先
  if (mime.startsWith('image/')) {
    return FileKind.Image;
  }
  // SVG 即使 MIME 被识别为 text/xml 或 application/xml，也按图片处理
  if (ext === 'SVG') {
    return FileKind.Image;
  }
  if (mime.startsWith('video/')) {
    return FileKind.Video;
  }
  if (mime.startsWith('audio/')) {
    return FileKind.Audio;
  }
  if (mime.indexOf('pdf') >= 0 || ext === 'PDF') {
    return FileKind.Pdf;
  }
  if (ext === 'OFD' || mime === 'general.ofd' || mime.indexOf('ofd') >= 0) {
    return FileKind.Ofd;
  }
  // 特定 text/* 必须在通用 text/* 之前
  if (mime.indexOf('text/calendar') >= 0) {
    return FileKind.Calendar;
  }
  if (mime.indexOf('vcard') >= 0) {
    return FileKind.VCard;
  }
  if (mime.indexOf('x-office-form') >= 0) {
    return FileKind.Form;
  }
  if (mime.indexOf('mindmap') >= 0) {
    return FileKind.Mindmap;
  }
  if (mime.indexOf('whiteboard') >= 0) {
    return FileKind.Whiteboard;
  }
  if (mime.indexOf('word') >= 0) {
    return FileKind.Word;
  }
  if (mime.indexOf('sheet') >= 0 || mime.indexOf('excel') >= 0) {
    return FileKind.Sheet;
  }
  if (mime.indexOf('presentation') >= 0 || mime.indexOf('powerpoint') >= 0) {
    return FileKind.Slides;
  }
  if (mime.indexOf('javascript') >= 0 || mime.indexOf('json') >= 0 ||
    mime.indexOf('xml') >= 0 || mime.indexOf('x-python') >= 0 ||
    mime.indexOf('x-sh') >= 0 || mime.indexOf('x-java') >= 0) {
    return FileKind.Code;
  }
  // 扩展名分类
  if (hasExtension(ext, ['DOC', 'DOCX', 'DOCM', 'DOT', 'DOTX', 'DOTM',
    'ODT', 'RTF', 'PAGES'])) {
    return FileKind.Word;
  }
  if (hasExtension(ext, ['XLS', 'XLSX', 'XLSM', 'XLSB', 'XLTM', 'XLTX',
    'CSV', 'ODS', 'NUMBERS'])) {
    return FileKind.Sheet;
  }
  if (hasExtension(ext, ['PPT', 'PPTX', 'PPTM', 'POT', 'POTX', 'PPS', 'PPSX', 'PPSM',
    'ODP', 'KEY'])) {
    return FileKind.Slides;
  }
  if (hasExtension(ext, ['ZIP', 'RAR', '7Z', 'TAR', 'GZ', 'TGZ', 'TBZ2', 'BZ2',
    'XZ', 'ZST', 'ZSTD']) || mime.indexOf('zip') >= 0 || mime.indexOf('compressed') >= 0) {
    return FileKind.Archive;
  }
  if (hasExtension(ext, ['JS', 'TS', 'JSON', 'XML', 'HTML', 'HTM', 'CSS', 'SCSS', 'LESS',
    'JAVA', 'PY', 'C', 'CPP', 'H', 'SH', 'BAT', 'PS1', 'YAML', 'YML', 'TOML',
    'SQL', 'GO', 'RS', 'SWIFT', 'PHP', 'RB', 'CS', 'LUA', 'R', 'DART', 'VUE',
    'SVELTE', 'PL', 'SCALA', 'HS', 'CLJ', 'EX', 'EXS', 'KT', 'KTS', 'GRADLE',
    'GROOVY', 'CMAKE', 'ETC'])) {
    return FileKind.Code;
  }
  if (hasExtension(ext, ['TTF', 'OTF', 'TTC', 'WOFF', 'WOFF2'])) {
    return FileKind.Font;
  }
  if (hasExtension(ext, ['EPUB', 'MOBI', 'AZW', 'AZW3', 'DJVU', 'FB2', 'CBZ', 'CBR'])) {
    return FileKind.Ebook;
  }
  if (hasExtension(ext, ['APK', 'HAP', 'EXE', 'MSI', 'DEB', 'RPM', 'IPA', 'DMG', 'ISO', 'PKG'])) {
    return FileKind.Installer;
  }
  if (hasExtension(ext, ['PSD', 'AI', 'SKETCH', 'FIG', 'XD', 'INDD', 'BLEND',
    'DRAWIO', 'DRAW', 'OBJ', 'STL', '3MF', 'GLB', 'GLTF', 'DWG', 'DXF'])) {
    return FileKind.Design;
  }
  if (hasExtension(ext, ['ICS', 'ICAL'])) {
    return FileKind.Calendar;
  }
  if (ext === 'VCF') {
    return FileKind.VCard;
  }
  if (hasExtension(ext, ['MM', 'MINDMAP'])) {
    return FileKind.Mindmap;
  }
  if (hasExtension(ext, ['BOARD', 'WHITEBOARD'])) {
    return FileKind.Whiteboard;
  }
  if (hasExtension(ext, ['HEIC', 'HEIF', 'WEBP', 'AVIF', 'BMP', 'TIFF', 'TIF',
    'SVG', 'RAW', 'CR2', 'NEF', 'ARW', 'DNG'])) {
    return FileKind.Image;
  }
  if (hasExtension(ext, ['MOV', 'MKV', 'WEBM', 'AVI', 'WMV', 'FLV', 'M4V', 'MPEG', 'MPG',
    '3GP', '3G2', 'OGV', 'RM', 'RMVB', 'TS', 'M2TS', 'MTS', 'VOB', 'DIVX', 'ASF',
    'MXF', 'H264', 'H265', 'AV1', 'VVC', 'IVF', 'Y4M'])) {
    return FileKind.Video;
  }
  if (hasExtension(ext, ['FLAC', 'M4A', 'M4B', 'M4P', 'OGG', 'WAV', 'AAC', 'OPUS', 'WMA',
    'MKA', 'DTS', 'AC3', 'EAC3', 'APE', 'AIFF', 'AIF', 'AMR', 'MID', 'MIDI', 'RA', 'AU',
    'SPX', 'GSM', 'TTA', 'WV', 'DSF', 'DFF'])) {
    return FileKind.Audio;
  }
  if (hasExtension(ext, ['TXT', 'MD', 'LOG', 'INI', 'CONF', 'TEXT', 'NFO']) ||
    mime.startsWith('text/')) {
    return FileKind.Text;
  }
  return FileKind.Generic;
}

/** 类型分类对应的图标资源 */
export function fileKindIcon(kind: FileKind): Resource {
  if (kind === FileKind.Folder) {
    return $r('app.media.ic_ft_folder');
  }
  if (kind === FileKind.Image) {
    return $r('app.media.ic_ft_image');
  }
  if (kind === FileKind.Video) {
    return $r('app.media.ic_ft_video');
  }
  if (kind === FileKind.Audio) {
    return $r('app.media.ic_ft_audio');
  }
  if (kind === FileKind.Pdf) {
    return $r('app.media.ic_ft_application_pdf');
  }
  if (kind === FileKind.Ofd) {
    return $r('app.media.ic_ft_application_ofd');
  }
  if (kind === FileKind.Word) {
    return $r('app.media.ic_ft_x_office_document');
  }
  if (kind === FileKind.Sheet) {
    return $r('app.media.ic_ft_x_office_spreadsheet');
  }
  if (kind === FileKind.Slides) {
    return $r('app.media.ic_ft_x_office_presentation');
  }
  if (kind === FileKind.Archive) {
    return $r('app.media.ic_ft_application_zip');
  }
  if (kind === FileKind.Code) {
    return $r('app.media.ic_ft_text_code');
  }
  if (kind === FileKind.Text) {
    return $r('app.media.ic_ft_text');
  }
  if (kind === FileKind.Font) {
    return $r('app.media.ic_ft_font');
  }
  if (kind === FileKind.Ebook) {
    return $r('app.media.ic_ft_application_epub');
  }
  if (kind === FileKind.Installer) {
    return $r('app.media.ic_ft_application_installer');
  }
  if (kind === FileKind.Design) {
    return $r('app.media.ic_ft_x_office_drawing');
  }
  if (kind === FileKind.Calendar) {
    return $r('app.media.ic_ft_text_calendar');
  }
  if (kind === FileKind.VCard) {
    return $r('app.media.ic_ft_text_vcard');
  }
  if (kind === FileKind.Mindmap) {
    return $r('app.media.ic_ft_mindmap');
  }
  if (kind === FileKind.Whiteboard) {
    return $r('app.media.ic_ft_whiteboard');
  }
  if (kind === FileKind.Form) {
    return $r('app.media.ic_ft_x_office_form');
  }
  if (kind === FileKind.Url) {
    return $r('app.media.ic_ft_link');
  }
  return $r('app.media.ic_ft_file');
}

/** 类型分类对应的图标颜色 */
export function fileKindColor(kind: FileKind): string {
  if (kind === FileKind.Folder) {
    return '#0082C9';
  }
  if (kind === FileKind.Image) {
    return '#2E9E6B';
  }
  if (kind === FileKind.Video) {
    return '#7A5AF8';
  }
  if (kind === FileKind.Audio) {
    return '#E87A3A';
  }
  if (kind === FileKind.Pdf) {
    return '#D9534F';
  }
  if (kind === FileKind.Ofd) {
    return '#D9534F';
  }
  if (kind === FileKind.Word) {
    return '#2C6BD6';
  }
  if (kind === FileKind.Sheet) {
    return '#2E9E6B';
  }
  if (kind === FileKind.Slides) {
    return '#D9743A';
  }
  if (kind === FileKind.Archive) {
    return '#B07A2A';
  }
  if (kind === FileKind.Code) {
    return '#5C6C82';
  }
  if (kind === FileKind.Font) {
    return '#7A5AF8';
  }
  if (kind === FileKind.Ebook) {
    return '#2C6BD6';
  }
  if (kind === FileKind.Installer) {
    return '#4C7A5A';
  }
  if (kind === FileKind.Design) {
    return '#C24A7A';
  }
  if (kind === FileKind.Calendar) {
    return '#D9534F';
  }
  if (kind === FileKind.VCard) {
    return '#2C6BD6';
  }
  if (kind === FileKind.Mindmap) {
    return '#D9743A';
  }
  if (kind === FileKind.Whiteboard) {
    return '#2E9E6B';
  }
  if (kind === FileKind.Form) {
    return '#7A5AF8';
  }
  if (kind === FileKind.Url) {
    return '#5C6C82';
  }
  return '#5C6C82';
}



