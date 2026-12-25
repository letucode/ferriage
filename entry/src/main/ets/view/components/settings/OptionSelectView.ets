/**
 * 通用单选设置页。
 * 主题模式、屏幕常亮与语言共用；选中后立即生效并停留在当前页。
 */

import { AppTheme, AppType } from '../../../common/Theme';
import { PageMotion } from '../../../common/Motion';
import { detailSidePadding, settingsContentWidthOf, scrollBarState, setHandCursor } from '../../../common/UiLayout';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import { AppearanceMode, AppearanceService } from '../../../service/AppearanceService';
import { AwakeMode, DisplaySettingsService } from '../../../service/DisplaySettingsService';
import { AppLanguage, LanguageService } from '../../../service/LanguageService';
import { Strings } from '../../../common/Strings';
import { SettingsPageHeader } from '../SettingsPageChrome';

/** 单选选项 */
interface OptionItem {
  value: string;
  label: ResourceStr;
  description: ResourceStr;
  icon: Resource;
}

@Component
export struct OptionSelectView {
  @State pageOpacity: number = 0;
  /** theme=主题模式，awake=屏幕常亮，language=语言 */
  @Prop kind: string = 'theme';
  @StorageProp('topSafeArea') topSafeArea: number = 0;
  @StorageProp('bottomSafeArea') bottomSafeArea: number = 0;
  @StorageProp('appearanceMode') appearanceMode: string = AppearanceMode.System;
  @StorageProp('keepScreenMode') screenMode: string = AwakeMode.Off;
  @StorageProp('appLanguage') appLanguage: string = AppLanguage.FollowSystem;
  private pathStack: NavPathStack = new NavPathStack();

  /** 是否主题模式 */
  private isTheme(): boolean {
    return this.kind === 'theme';
  }

  /** 是否语言设置 */
  private isLanguage(): boolean {
    return this.kind === 'language';
  }

  /** 页面标题 */
  private pageTitle(): ResourceStr {
    if (this.isLanguage()) {
      return $r('app.string.settings_language');
    }
    return this.isTheme() ? $r('app.string.option_theme_title') : $r('app.string.option_awake_title');
  }

  /** 页面说明 */
  private pageSubtitle(): ResourceStr {
    if (this.isLanguage()) {
      return $r('app.string.settings_language_hint');
    }
    return this.isTheme()
      ? $r('app.string.option_theme_subtitle')
      : $r('app.string.option_awake_subtitle');
  }

  /** 选项列表 */
  private options(): OptionItem[] {
    if (this.isLanguage()) {
      return [
        {
          value: AppLanguage.FollowSystem,
          label: $r('app.string.common_follow_system'),
          description: $r('app.string.language_follow_system_hint'),
          icon: $r('sys.symbol.circle_lefthalf_inset_filled')
        },
        {
          value: AppLanguage.Chinese,
          label: $r('app.string.language_chinese'),
          description: $r('app.string.language_chinese_hint'),
          icon: $r('sys.symbol.textformat')
        },
        {
          value: AppLanguage.English,
          label: $r('app.string.language_english'),
          description: $r('app.string.language_english_hint'),
          icon: $r('sys.symbol.textformat')
        }
      ];
    }
    if (this.isTheme()) {
      return [
        {
          value: AppearanceMode.System,
          label: $r('app.string.common_follow_system'),
          description: $r('app.string.option_theme_system_hint'),
          icon: $r('sys.symbol.circle_lefthalf_inset_filled')
        },
        {
          value: AppearanceMode.Light,
          label: $r('app.string.option_theme_light'),
          description: $r('app.string.option_theme_light_hint'),
          icon: $r('sys.symbol.sun_max')
        },
        {
          value: AppearanceMode.Dark,
          label: $r('app.string.option_theme_dark'),
          description: $r('app.string.option_theme_dark_hint'),
          icon: $r('sys.symbol.moon')
        }
      ];
    }
    return [
      {
        value: AwakeMode.Off,
        label: $r('app.string.common_follow_system'),
        description: $r('app.string.option_awake_system_hint'),
        icon: $r('sys.symbol.display')
      },
      {
        value: AwakeMode.On,
        label: $r('app.string.option_awake_on'),
        description: $r('app.string.option_awake_on_hint'),
        icon: $r('sys.symbol.sun_max')
      },
      {
        value: AwakeMode.Charging,
        label: $r('app.string.option_awake_charging'),
        description: $r('app.string.option_awake_charging_hint'),
        icon: $r('sys.symbol.battery_bolt')
      }
    ];
  }

  /** 当前选中值 */
  private selectedValue(): string {
    if (this.isLanguage()) {
      return this.appLanguage;
    }
    return this.isTheme() ? this.appearanceMode : this.screenMode;
  }

  /** ResourceStr 转字符串（仅用于无障碍文本） */
  private labelText(value: ResourceStr): string {
    return typeof value === 'string' ? value : Strings.text(value.id);
  }

  /** 选择并立即保存 */
  private select(value: string): void {
    if (value === this.selectedValue()) {
      return;
    }
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      return;
    }
    if (this.isLanguage()) {
      // 语言切换后返回设置页，确保当前值按新语言重新渲染
      LanguageService.save(host, value).then((): void => {
        this.pathStack.pop();
      }).catch((): void => {});
    } else if (this.isTheme()) {
      AppearanceService.save(host, value);
    } else {
      DisplaySettingsService.saveMode(host, value);
    }
  }

  @Builder
  /** 单选行 */
  OptionRow(item: OptionItem) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(item.icon)
          .fontSize(AppType.headline)
          .fontColor([this.selectedValue() === item.value ? AppTheme.accent : AppTheme.textSecondary])
      }
      .width(34)
      .height(34)
      .borderRadius(12)
      .backgroundColor(AppTheme.accentSoft)

      Column({ space: 3 }) {
        Text(item.label)
          .fontSize(AppType.body)
          .fontWeight(this.selectedValue() === item.value ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.selectedValue() === item.value ? AppTheme.accent : AppTheme.textPrimary)
          .maxLines(2)
        Text(item.description)
          .fontSize(AppType.caption)
          .fontColor(AppTheme.textTertiary)
          .maxLines(2)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(20)
          .height(20)
          .borderRadius(10)
          .border({
            width: 2,
            color: this.selectedValue() === item.value ? AppTheme.accent : AppTheme.textTertiary
          })
        if (this.selectedValue() === item.value) {
          Column()
            .width(12)
            .height(12)
            .borderRadius(6)
            .backgroundColor(AppTheme.accent)
        }
      }
      .width(24)
      .height(24)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 13, bottom: 13 })
    .borderRadius(AppTheme.radiusCard)
    .backgroundColor(this.selectedValue() === item.value ? AppTheme.accentSoft : AppTheme.surfaceCard)
    .border({
      width: 1,
      color: this.selectedValue() === item.value ? AppTheme.accent : AppTheme.strokeSoft
    })
    .accessibilityText(this.selectedValue() === item.value
      ? Strings.text($r('app.string.common_selected').id, [this.labelText(item.label)])
      : this.labelText(item.label))
    .focusable(true)
    .hoverEffect(HoverEffect.Highlight)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onClick(() => {
      this.select(item.value);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down &&
        (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_SPACE)) {
        this.select(item.value);
        return true;
      }
      return false;
    })
  }

  @StorageProp('windowWidth') windowWidth: number = 360;

  /** 宽屏居中限宽留白 */
  private sidePad(): number {
    return detailSidePadding(this.windowWidth, settingsContentWidthOf(this.windowWidth));
  }

  build() {
    NavDestination() {
      Column() {
        SettingsPageHeader({
          sidePadding: this.sidePad(),
          title: this.pageTitle(),
          topInset: this.topSafeArea,
          onBack: (): void => {
            this.pathStack.pop();
          }
        })

        List({ space: 10 }) {
          ListItem() {
            Text(this.pageSubtitle())
              .fontSize(AppType.caption)
              .lineHeight(17)
              .fontColor(AppTheme.textTertiary)
              .width('100%')
              .padding({ left: 6, right: 6, top: 2, bottom: 4 })
          }
          ForEach(this.options(), (item: OptionItem) => {
            ListItem() {
              this.OptionRow(item)
            }
          }, (item: OptionItem): string => item.value)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: this.sidePad(), right: this.sidePad(), top: 6, bottom: 24 })
        .contentEndOffset(this.bottomSafeArea + 8)
        .scrollBar(scrollBarState(this.windowWidth))
        .edgeEffect(EdgeEffect.Spring)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.pageBackground)
    }
    .hideTitleBar(true)
    .opacity(this.pageOpacity)
    .customTransition((operation: NavigationOperation, isEnter: boolean): NavDestinationTransition[] => {
      return [PageMotion.navTransition(operation, isEnter, this.getUIContext(), (value: number): void => {
        this.pageOpacity = value;
      })];
    })
    .backgroundColor(Color.Transparent)
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
    })
  }
}
