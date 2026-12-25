import { AppTheme, AppType } from '../../common/Theme';

/** 浏览分组语义项对应的统一图标 */
export function browseIconOf(kind: string): Resource {
  if (kind === 'owner') {
    return $r('sys.symbol.person');
  }
  if (kind === 'folder') {
    return $r('sys.symbol.folder');
  }
  if (kind === 'date') {
    return $r('sys.symbol.calendar');
  }
  if (kind === 'mediaType') {
    return $r('sys.symbol.picture');
  }
  if (kind === 'fileType') {
    return $r('sys.symbol.doc');
  }
  if (kind === 'activityType') {
    return $r('sys.symbol.bolt');
  }
  return $r('sys.symbol.doc');
}

/** 紧凑菜单分组标题（浏览 / 视图 / 排序 / 其他） */
@Component
export struct CompactMenuHeader {
  @Prop label: ResourceStr = '';

  build() {
    Text(this.label)
      .fontSize(AppType.sub)
      .fontWeight(FontWeight.Bold)
      .fontFamily('HarmonyOS Sans')
      .fontColor(AppTheme.textSecondary)
      .letterSpacing(0.2)
      .padding({ left: 8, right: 8, top: 2 })
  }
}

/** 紧凑菜单行内容：图标 + 文案 + 右侧取值 + 勾选，供各页 MenuItem 复用 */
@Component
export struct CompactMenuRow {
  @Prop label: ResourceStr = '';
  @Prop icon: Resource = $r('app.media.ic_ft_file');
  @Prop checked: boolean = false;
  @Prop color: ResourceColor = AppTheme.textSecondary;
  @Prop danger: boolean = false;
  @Prop trailing: string = '';
  /** 使用普通图片资源而非系统 Symbol */
  @Prop imageIcon: boolean = false;
  @Prop rowHeight: number = 34;
  @Prop trailingFontSize: number = AppType.captionLg;
  @Prop trailingMaxWidth: number = 9999;

  private iconColor(): ResourceColor {
    if (this.danger) {
      return AppTheme.danger;
    }
    return this.checked ? AppTheme.accent : this.color;
  }

  build() {
    Row({ space: 10 }) {
      if (this.imageIcon) {
        Image(this.icon)
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
          .fillColor(this.iconColor())
      } else {
        SymbolGlyph(this.icon)
          .fontSize(AppType.bodyLg)
          .fontColor([this.iconColor()])
      }
      Text(this.label)
        .fontSize(AppType.sub)
        .fontColor(this.danger ? AppTheme.danger : AppTheme.textPrimary)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.trailing.length > 0) {
        Text(this.trailing)
          .fontSize(this.trailingFontSize)
          .fontColor(AppTheme.textTertiary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: this.trailingMaxWidth })
      }
      if (this.checked && !this.danger) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(AppType.body)
          .fontColor([AppTheme.accent])
      }
    }
    .width('100%')
    .height(this.rowHeight)
    .padding({ left: 8, right: 8 })
  }
}

/** 浏览分组菜单行：固定样式，保证五个页面视觉与交互一致 */
@Component
export struct BrowseMenuRow {
  @Prop label: ResourceStr = '';
  @Prop icon: Resource = $r('sys.symbol.person');
  @Prop checked: boolean = false;
  @Prop color: ResourceColor = AppTheme.accent;
  @Prop danger: boolean = false;
  @Prop trailing: string = '';
  @Prop imageIcon: boolean = false;

  build() {
    CompactMenuRow({
      label: this.label,
      icon: this.icon,
      checked: this.checked,
      color: this.color,
      danger: this.danger,
      trailing: this.trailing,
      imageIcon: this.imageIcon,
      rowHeight: 34,
      trailingFontSize: AppType.captionLg,
      trailingMaxWidth: 9999
    })
  }
}
