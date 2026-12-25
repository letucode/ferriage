import { AppTheme, AppType } from '../../common/Theme';
import { LengthMetrics } from '@kit.ArkUI';
import { compactMenuWidthOf, compactMenuMaxWidth } from './CompactMenuMetrics';
import { Strings } from '../../common/Strings';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';

/** 四点菜单项 */
export interface SelectionMenuItemSpec {
  key: string;
  label: ResourceStr;
  icon: Resource;
  danger: boolean;
  enabled: boolean;
  /** 使用普通图片资源而非系统 Symbol */
  imageIcon?: boolean;
}

@Component
/** 统一选择勾选控件 */
export struct SelectionCheck {
  @Prop selected: boolean = false;
  @Prop checkSize: number = 24;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.selected) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(AppType.bodySm)
          .fontColor([Color.White])
      }
    }
    .width(this.checkSize)
    .height(this.checkSize)
    .borderRadius(this.checkSize / 2)
    .backgroundColor(this.selected ? AppTheme.accent : AppTheme.surfaceAlt)
    .border({
      width: this.selected ? 1 : 1.5,
      color: this.selected ? AppTheme.accent : AppTheme.textTertiary
    })
    .hitTestBehavior(HitTestMode.None)
    .accessibilityText(Strings.text(this.selected
      ? $r('app.string.common_selected').id : $r('app.string.common_unselected').id))
    .accessibilityLevel('yes')
  }
}

@Component
/** 进入多选的标题栏按钮 */
export struct SelectModeButton {
  onSelect: () => void = () => {};

  build() {
    AppIconButton({
      icon: $r('sys.symbol.checkmark_square_on_square'),
      label: Strings.text($r('app.string.action_select_mode').id),
      buttonSize: 40,
      iconSize: AppType.titleMd,
      onTap: (): void => {
        this.onSelect();
      }
    })
  }
}

@Component
/** 统一选择态头部：关闭、页面标题、选中数量、全选胶囊、四点菜单 */
export struct SelectionHeader {
  @Prop title: ResourceStr = '';
  @Prop subtitle: ResourceStr = '';
  @Prop titleSize: number = 24;
  @Prop topInset: number = 0;
  @Prop items: SelectionMenuItemSpec[] = [];
  @Prop allSelected: boolean = false;
  @Prop selectAllEnabled: boolean = true;
  onExit: () => void = () => {};
  onSelectAll: () => void = () => {};
  onAction: (key: string) => void = () => {};
  @State showMenu: boolean = false;
  @State actionsFocused: boolean = false;

  @Builder
  MenuBuilder() {
    SelectionMenu({
      items: this.items,
      onAction: (key: string): void => {
        this.onAction(key);
      }
    })
  }

  build() {
    Column() {
      Row({ space: 10 }) {
      AppIconButton({
        icon: $r('sys.symbol.xmark'),
        label: Strings.text($r('app.string.action_exit_selection').id),
        buttonSize: 40,
        iconSize: AppType.titleMd,
        onTap: (): void => {
          this.onExit();
        }
      })

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(this.titleSize)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.subtitle)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Button(this.allSelected ? $r('app.string.action_deselect_all') : $r('app.string.action_select_all'))
        .height(30)
        .fontSize(AppType.captionLg)
        .fontColor(this.selectAllEnabled ? AppTheme.accent : AppTheme.textTertiary)
        .backgroundColor(AppTheme.inputBackground)
        .borderRadius(15)
        .padding({ left: 12, right: 12 })
        .enabled(this.selectAllEnabled)
        .onClick(() => this.onSelectAll())

      Stack() {
        SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
          .fontSize(AppType.titleMd)
          .fontColor([AppTheme.textPrimary])
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(AppTheme.surfaceAlt)
      .border({ width: 2, color: this.actionsFocused ? AppTheme.accent : Color.Transparent })
      .useEffect(true)
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .accessibilityText(Strings.text($r('app.string.action_selection_actions').id))
      .onHover((isHover: boolean) => {
        setHandCursor(isHover);
      })
      .onFocus(() => {
        this.actionsFocused = true;
      })
      .onBlur(() => {
        this.actionsFocused = false;
      })
      .onKeyEvent((event: KeyEvent) => {
        if (isActivateKey(event)) {
          this.showMenu = true;
          return true;
        }
        return false;
      })
      .onClick(() => {
        this.showMenu = true;
      })
      .bindMenu(this.showMenu, this.MenuBuilder, {
        placement: Placement.BottomRight,
        enableArrow: false,
        onDisappear: () => {
          this.showMenu = false;
        }
      })
      }
      .width('100%')
      .height(48)
    }
    .width('100%')
    .height(this.topInset + 56)
    .padding({ left: 16, right: 16, top: this.topInset + 8 })
    .justifyContent(FlexAlign.Center)
    .backgroundColor(AppTheme.pageBackground)
  }
}

@Component
/** 统一网格选中遮罩 */
export struct SelectionOverlay {
  @Prop radius: number = 10;

  build() {
    Column()
      .width('100%')
      .height('100%')
      .borderRadius(this.radius)
      .border({ width: 2, color: AppTheme.accent })
      .backgroundColor('rgba(0, 130, 201, 0.12)')
      .hitTestBehavior(HitTestMode.None)
  }
}

@Component
/** 统一选择态四点菜单 */
export struct SelectionMenu {
  @Prop items: SelectionMenuItemSpec[] = [];
  @StorageProp('windowWidth') windowWidth: number = 360;
  onAction: (key: string) => void = () => {};

  /** 选择菜单宽度 */
  private menuWidth(): number {
    const labels: string[] = [];
    for (let index = 0; index < this.items.length; index++) {
      labels.push(Strings.resolve(this.items[index].label));
    }
    return compactMenuWidthOf(this.getUIContext(), labels, 88,
      compactMenuMaxWidth(this.windowWidth));
  }

  @Builder
  ItemContent(item: SelectionMenuItemSpec) {
    Row({ space: 10 }) {
      if (item.imageIcon === true) {
        Image(item.icon)
          .width(16)
          .height(16)
          .fillColor(item.danger ? AppTheme.danger : AppTheme.accent)
      } else {
        SymbolGlyph(item.icon)
          .fontSize(AppType.bodyLg)
          .fontColor([item.danger ? AppTheme.danger : AppTheme.accent])
      }
      Text(item.label)
        .fontSize(AppType.sub)
        .fontColor(item.danger ? AppTheme.danger : AppTheme.textPrimary)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(38)
    .padding({ left: 8, right: 8 })
    .opacity(item.enabled ? 1 : 0.4)
  }

  build() {
    Menu() {
      ForEach(this.items, (item: SelectionMenuItemSpec) => {
        MenuItem(() => {
          this.ItemContent(item)
        })
          .enabled(item.enabled)
          .onClick(() => this.onAction(item.key))
      }, (item: SelectionMenuItemSpec): string => item.key)
    }
    .width(this.menuWidth())
    .radius(18)
    .font({
      size: 13,
      family: 'HarmonyOS Sans',
      weight: FontWeight.Regular
    })
    .menuItemDivider({ strokeWidth: LengthMetrics.vp(0) })
    .menuItemGroupDivider({ strokeWidth: LengthMetrics.vp(0) })
  }
}
