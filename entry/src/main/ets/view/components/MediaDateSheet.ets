import { AppTheme, AppType } from '../../common/Theme';
import { Strings } from '../../common/Strings';
import { Formatters } from '../../common/Formatters';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { AppIconButton } from './AppIconButton';
import {
  FilterSheetHeader,
  SHEET_ICON_GAP,
  SHEET_ICON_SIZE,
  SHEET_LEFT_INSET,
  SHEET_RIGHT_INSET,
  SHEET_SINGLE_ROW_HEIGHT,
  SHEET_TRAILING_SLOT
} from './FilterSheetChrome';

/** 日期快捷项范围 */
interface DatePresetRange {
  startMs: number;
  endMs: number;
}

const PRESET_ANY: string = 'any';
const PRESET_TODAY: string = 'today';
const PRESET_LAST7: string = 'last7';
const PRESET_LAST30: string = 'last30';
const PRESET_THIS_YEAR: string = 'thisYear';
const PRESET_LAST_YEAR: string = 'lastYear';
const PRESET_CUSTOM: string = 'custom';

/** 拍摄日期范围筛选弹窗 */
@Component
export struct MediaDateSheet {
  @Prop title: string = Strings.text($r('app.string.media_filter_date').id);
  @Prop startMs: number = 0;
  @Prop endMs: number = 0;
  /** 是否显示快捷项（文件/收藏页开启；媒体页保持关闭） */
  @Prop showPresets: boolean = false;
  /** 是否启用“展开式自定义 + 即时筛选”的文件/收藏浏览交互 */
  @Prop twoLevel: boolean = false;
  /** 已应用的快捷预设（文件/收藏）；打开面板时用于跨午夜重算 */
  @Prop activePreset: string = '';
  onCancel: () => void = () => {};
  onApply: (startMs: number, endMs: number) => void = () => {};
  /** 应用预设时回调预设键（any/today/.../custom） */
  onPresetApplied: (preset: string) => void = () => {};
  @State draftStartMs: number = 0;
  @State draftEndMs: number = 0;
  @State draftPreset: string = PRESET_CUSTOM;
  /** 自定义范围是否展开（仅 twoLevel） */
  @State customExpanded: boolean = false;

  aboutToAppear(): void {
    // 跨午夜：打开面板时按当前时间重算时间型预设并刷新
    if (this.twoLevel && this.isTimePreset(this.activePreset)) {
      const range: DatePresetRange = this.presetRange(this.activePreset);
      this.draftStartMs = range.startMs;
      this.draftEndMs = range.endMs;
      this.draftPreset = this.activePreset;
      if (range.startMs !== this.startMs || range.endMs !== this.endMs) {
        this.onApply(range.startMs, range.endMs);
      }
      return;
    }
    this.draftStartMs = this.startMs;
    this.draftEndMs = this.endMs;
    if (this.twoLevel && this.activePreset === PRESET_CUSTOM) {
      // 用户明确选择过自定义范围：不要按命名预设反推，否则会误判成“今天”等
      this.draftPreset = PRESET_CUSTOM;
      this.customExpanded = this.draftStartMs > 0 || this.draftEndMs > 0;
      return;
    }
    if (this.twoLevel && this.activePreset === PRESET_ANY) {
      this.draftPreset = PRESET_ANY;
      return;
    }
    if (this.showPresets) {
      if (this.twoLevel && this.startMs <= 0 && this.endMs <= 0) {
        this.draftPreset = PRESET_ANY;
      } else {
        this.draftPreset = this.detectPreset(this.startMs, this.endMs);
      }
    } else {
      this.draftPreset = PRESET_CUSTOM;
    }
  }

  /** 是否为按当前时间计算的时间型预设 */
  private isTimePreset(preset: string): boolean {
    return preset === PRESET_TODAY || preset === PRESET_LAST7 || preset === PRESET_LAST30 ||
      preset === PRESET_THIS_YEAR || preset === PRESET_LAST_YEAR;
  }

  /** 当天开始时间 */
  private startOfDay(date: Date): number {
    return new Date(date.getFullYear(), date.getMonth(), date.getDate(), 0, 0, 0, 0).getTime();
  }

  /** 当天结束时间 */
  private endOfDay(date: Date): number {
    return new Date(date.getFullYear(), date.getMonth(), date.getDate(), 23, 59, 59, 999).getTime();
  }

  /** 快捷项对应的范围 */
  private presetRange(preset: string): DatePresetRange {
    const now: Date = new Date();
    const todayEnd: number = this.endOfDay(now);
    if (preset === PRESET_ANY) {
      return { startMs: 0, endMs: 0 };
    }
    if (preset === PRESET_TODAY) {
      return { startMs: this.startOfDay(now), endMs: todayEnd };
    }
    if (preset === PRESET_LAST7) {
      const start: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 6);
      return { startMs: this.startOfDay(start), endMs: todayEnd };
    }
    if (preset === PRESET_LAST30) {
      const start: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 29);
      return { startMs: this.startOfDay(start), endMs: todayEnd };
    }
    if (preset === PRESET_THIS_YEAR) {
      return {
        startMs: new Date(now.getFullYear(), 0, 1, 0, 0, 0, 0).getTime(),
        endMs: new Date(now.getFullYear(), 11, 31, 23, 59, 59, 999).getTime()
      };
    }
    if (preset === PRESET_LAST_YEAR) {
      return {
        startMs: new Date(now.getFullYear() - 1, 0, 1, 0, 0, 0, 0).getTime(),
        endMs: new Date(now.getFullYear() - 1, 11, 31, 23, 59, 59, 999).getTime()
      };
    }
    return { startMs: this.draftStartMs, endMs: this.draftEndMs };
  }

  /** 根据当前范围反推快捷项 */
  private detectPreset(startMs: number, endMs: number): string {
    if (this.twoLevel && startMs <= 0 && endMs <= 0) {
      return PRESET_ANY;
    }
    const presets: string[] = [PRESET_TODAY, PRESET_LAST7, PRESET_LAST30,
      PRESET_THIS_YEAR, PRESET_LAST_YEAR];
    for (let index = 0; index < presets.length; index++) {
      const range: DatePresetRange = this.presetRange(presets[index]);
      if (range.startMs === startMs && range.endMs === endMs) {
        return presets[index];
      }
    }
    return PRESET_CUSTOM;
  }

  /** 选择快捷项：文件/收藏（twoLevel）点击即生效；自定义为展开式切换 */
  private selectPreset(preset: string): void {
    if (this.twoLevel) {
      if (preset === PRESET_CUSTOM) {
        if (this.draftPreset === PRESET_CUSTOM) {
          // 已应用的自定义 → 再次点击：取消并收起
          this.draftPreset = PRESET_ANY;
          this.draftStartMs = 0;
          this.draftEndMs = 0;
          this.customExpanded = false;
          this.onPresetApplied(PRESET_ANY);
          this.onApply(0, 0);
          return;
        }
        if (this.customExpanded) {
          // 展开中但未完成选择 → 收起（不影响其它预设）
          this.customExpanded = false;
          return;
        }
        // 展开，从空开始，不改变当前筛选
        this.customExpanded = true;
        this.draftStartMs = 0;
        this.draftEndMs = 0;
        return;
      }
      // 其它预设：先收起自定义
      this.customExpanded = false;
      if (this.draftPreset === preset) {
        // 再次点击同一预设：取消
        this.draftPreset = PRESET_ANY;
        this.draftStartMs = 0;
        this.draftEndMs = 0;
        this.onPresetApplied(PRESET_ANY);
        this.onApply(0, 0);
        return;
      }
      this.draftPreset = preset;
      const range: DatePresetRange = this.presetRange(preset);
      this.draftStartMs = range.startMs;
      this.draftEndMs = range.endMs;
      this.onPresetApplied(preset);
      this.onApply(range.startMs, range.endMs);
      return;
    }
    // 非两级（媒体/相册）：保持原有草稿语义
    this.draftPreset = preset;
    if (preset === PRESET_CUSTOM) {
      return;
    }
    const range: DatePresetRange = this.presetRange(preset);
    this.draftStartMs = range.startMs;
    this.draftEndMs = range.endMs;
  }

  /** 快捷项文案 */
  private presetLabel(preset: string): string {
    if (preset === PRESET_ANY) {
      return Strings.text($r('app.string.date_any_range').id);
    }
    if (preset === PRESET_TODAY) {
      return Strings.text($r('app.string.date_preset_today').id);
    }
    if (preset === PRESET_LAST7) {
      return Strings.text($r('app.string.date_preset_last7').id);
    }
    if (preset === PRESET_LAST30) {
      return Strings.text($r('app.string.date_preset_last30').id);
    }
    if (preset === PRESET_THIS_YEAR) {
      const label: string = Strings.text($r('app.string.date_preset_this_year').id);
      return this.twoLevel ? `${label} (${new Date().getFullYear()})` : label;
    }
    if (preset === PRESET_LAST_YEAR) {
      const label: string = Strings.text($r('app.string.date_preset_last_year').id);
      return this.twoLevel ? `${label} (${new Date().getFullYear() - 1})` : label;
    }
    return Strings.text($r('app.string.date_preset_custom').id);
  }

  /** 完整日期文案 */
  private fullDateText(ms: number): string {
    return Formatters.date(ms);
  }

  /** 选择开始日期 */
  private pickStartDate(): void {
    const now: Date = new Date();
    const selected: Date = this.draftStartMs > 0 ? new Date(this.draftStartMs) : now;
    DatePickerDialog.show({
      start: new Date(1970, 0, 1),
      end: new Date(now.getFullYear() + 1, 11, 31),
      selected: selected,
      onDateAccept: (value: Date) => {
        this.draftStartMs = this.startOfDay(value);
        if (this.twoLevel) {
          this.autoApplyCustomComplete();
        } else {
          this.draftPreset = PRESET_CUSTOM;
        }
      }
    });
  }

  /** 选择结束日期 */
  private pickEndDate(): void {
    const now: Date = new Date();
    const selected: Date = this.draftEndMs > 0 ? new Date(this.draftEndMs) : now;
    DatePickerDialog.show({
      start: new Date(1970, 0, 1),
      end: new Date(now.getFullYear() + 1, 11, 31),
      selected: selected,
      onDateAccept: (value: Date) => {
        this.draftEndMs = this.endOfDay(value);
        if (this.twoLevel) {
          this.autoApplyCustomComplete();
        } else {
          this.draftPreset = PRESET_CUSTOM;
        }
      }
    });
  }

  /** twoLevel 下清除开始日期：立即按剩余范围刷新 */
  private clearDraftStart(): void {
    this.draftStartMs = 0;
    if (!this.twoLevel) {
      return;
    }
    const preset: string = this.draftEndMs > 0 ? PRESET_CUSTOM : PRESET_ANY;
    this.draftPreset = preset;
    this.onPresetApplied(preset);
    this.onApply(0, this.draftEndMs);
  }

  /** twoLevel 下清除结束日期：立即按剩余范围刷新 */
  private clearDraftEnd(): void {
    this.draftEndMs = 0;
    if (!this.twoLevel) {
      return;
    }
    const preset: string = this.draftStartMs > 0 ? PRESET_CUSTOM : PRESET_ANY;
    this.draftPreset = preset;
    this.onPresetApplied(preset);
    this.onApply(this.draftStartMs, 0);
  }

  /** 应用日期 */
  private applyDraft(): void {
    let start: number = this.draftStartMs;
    let end: number = this.draftEndMs;
    // 二级预设：应用时按系统当前时间重算范围（任何日期为 0/0）
    if (this.twoLevel && this.draftPreset !== PRESET_CUSTOM) {
      const range: DatePresetRange = this.presetRange(this.draftPreset);
      start = range.startMs;
      end = range.endMs;
    }
    if (start > 0 && end > 0 && start > end) {
      const startDay: number = this.startOfDay(new Date(end));
      const endDay: number = this.endOfDay(new Date(start));
      start = startDay;
      end = endDay;
    }
    this.onApply(start, end);
  }

  /** 自定义范围：两端都选好后自动应用（面板保持打开） */
  private autoApplyCustomComplete(): void {
    if (this.draftStartMs <= 0 || this.draftEndMs <= 0) {
      return;
    }
    let start: number = this.draftStartMs;
    let end: number = this.draftEndMs;
    if (start > end) {
      const startDay: number = this.startOfDay(new Date(end));
      const endDay: number = this.endOfDay(new Date(start));
      start = startDay;
      end = endDay;
      this.draftStartMs = start;
      this.draftEndMs = end;
    }
    this.draftPreset = PRESET_CUSTOM;
    this.onPresetApplied(PRESET_CUSTOM);
    this.onApply(start, end);
  }

  /** 快捷项列表 */
  private presetList(): string[] {
    if (this.twoLevel) {
      return [PRESET_ANY, PRESET_TODAY, PRESET_LAST7, PRESET_LAST30, PRESET_THIS_YEAR,
        PRESET_LAST_YEAR, PRESET_CUSTOM];
    }
    return [PRESET_ANY, PRESET_TODAY, PRESET_LAST7, PRESET_LAST30, PRESET_THIS_YEAR,
      PRESET_LAST_YEAR, PRESET_CUSTOM];
  }

  @Builder
  PresetRow(preset: string) {
    Row({ space: SHEET_ICON_GAP }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.calendar'))
          .fontSize(AppType.bodyLg)
          .fontColor([AppTheme.accent])
      }
      .width(SHEET_ICON_SIZE)
      .height(SHEET_ICON_SIZE)
      .borderRadius(SHEET_ICON_SIZE / 2)
      .backgroundColor(AppTheme.accentSoft)

      Text(this.presetLabel(preset))
        .fontSize(AppType.sub)
        .fontColor(AppTheme.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Stack() {
        if (this.draftPreset === preset) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(AppType.bodyLg)
            .fontColor([AppTheme.accent])
        }
      }
      .width(SHEET_TRAILING_SLOT)
      .height(SHEET_TRAILING_SLOT)
      .alignContent(Alignment.Center)
    }
    .width('100%')
    .height(SHEET_SINGLE_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
    .border({ width: 2, color: Color.Transparent })
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .stateStyles({
      focused: {
        .border({ width: 2, color: AppTheme.accent })
      }
    })
    .onHover((isHover: boolean) => {
      setHandCursor(isHover);
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.selectPreset(preset);
        return true;
      }
      return false;
    })
    .onClick(() => this.selectPreset(preset))
  }

  build() {
    Column({ space: 12 }) {
      FilterSheetHeader({
        title: this.title,
        onClose: (): void => {
          this.onCancel();
        }
      })

      Scroll() {
        Column({ space: 12 }) {
      if (this.showPresets) {
        Column({ space: 0 }) {
          ForEach(this.presetList(), (preset: string) => {
            this.PresetRow(preset)
            if (preset !== PRESET_CUSTOM) {
              Divider()
                .color(AppTheme.strokeSoft)
                .margin({ left: 60, right: SHEET_RIGHT_INSET })
            }
          }, (preset: string): string => preset)
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor(AppTheme.surfaceCard)
      }

      if (this.twoLevel ? this.customExpanded : (!this.showPresets || this.draftPreset === PRESET_CUSTOM)) {
        Column({ space: 0 }) {
          Row({ space: 8 }) {
          Row({ space: SHEET_ICON_GAP }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.calendar'))
                .fontSize(AppType.bodyLg)
                .fontColor([AppTheme.accent])
            }
            .width(SHEET_ICON_SIZE)
            .height(SHEET_ICON_SIZE)
            .borderRadius(SHEET_ICON_SIZE / 2)
            .backgroundColor(AppTheme.accentSoft)

            Text($r('app.string.date_start'))
              .fontSize(AppType.sub)
              .fontColor(AppTheme.textPrimary)
              .layoutWeight(1)
            Text(this.draftStartMs > 0
            ? this.fullDateText(this.draftStartMs) : $r('app.string.date_any'))
              .fontSize(AppType.sub)
              .fontColor(this.draftStartMs > 0 ? AppTheme.accent : AppTheme.textTertiary)
          }
          .layoutWeight(1)
          .height(52)
          .border({ width: 2, color: Color.Transparent })
          .borderRadius(10)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .stateStyles({
            focused: {
              .border({ width: 2, color: AppTheme.accent })
            }
          })
          .onHover((isHover: boolean) => {
            setHandCursor(isHover);
          })
          .onKeyEvent((event: KeyEvent) => {
            if (isActivateKey(event)) {
              this.pickStartDate();
              return true;
            }
            return false;
          })
          .onClick(() => this.pickStartDate())

          if (this.draftStartMs > 0) {
            AppIconButton({
              icon: $r('sys.symbol.xmark'),
              label: $r('app.string.common_clear'),
              buttonSize: 20,
              iconSize: AppType.bodySm,
              buttonBackground: AppTheme.inputBackground,
              onTap: (): void => {
                this.clearDraftStart();
              }
            })
          }
        }
        .width('100%')

        Divider()
          .color(AppTheme.strokeSoft)
          .margin({ left: 60, right: SHEET_RIGHT_INSET })

        Row({ space: 8 }) {
          Row({ space: SHEET_ICON_GAP }) {
            Stack() {
              SymbolGlyph($r('sys.symbol.calendar'))
                .fontSize(AppType.bodyLg)
                .fontColor([AppTheme.accent])
            }
            .width(SHEET_ICON_SIZE)
            .height(SHEET_ICON_SIZE)
            .borderRadius(SHEET_ICON_SIZE / 2)
            .backgroundColor(AppTheme.accentSoft)

            Text($r('app.string.date_end'))
              .fontSize(AppType.sub)
              .fontColor(AppTheme.textPrimary)
              .layoutWeight(1)
            Text(this.draftEndMs > 0
            ? this.fullDateText(this.draftEndMs) : $r('app.string.date_any'))
              .fontSize(AppType.sub)
              .fontColor(this.draftEndMs > 0 ? AppTheme.accent : AppTheme.textTertiary)
          }
          .layoutWeight(1)
          .height(52)
          .border({ width: 2, color: Color.Transparent })
          .borderRadius(10)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .stateStyles({
            focused: {
              .border({ width: 2, color: AppTheme.accent })
            }
          })
          .onHover((isHover: boolean) => {
            setHandCursor(isHover);
          })
          .onKeyEvent((event: KeyEvent) => {
            if (isActivateKey(event)) {
              this.pickEndDate();
              return true;
            }
            return false;
          })
          .onClick(() => this.pickEndDate())

          if (this.draftEndMs > 0) {
            AppIconButton({
              icon: $r('sys.symbol.xmark'),
              label: $r('app.string.common_clear'),
              buttonSize: 20,
              iconSize: AppType.bodySm,
              buttonBackground: AppTheme.inputBackground,
              onTap: (): void => {
                this.clearDraftEnd();
              }
            })
          }
        }
        .width('100%')
      }
      .width('100%')
      .borderRadius(14)
      .backgroundColor(AppTheme.surfaceCard)
      }

      Blank()

      if (this.twoLevel) {
        if (this.customExpanded) {
          Button($r('app.string.common_reset'))
            .width('100%')
            .height(42)
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.accent)
            .backgroundColor(AppTheme.inputBackground)
            .borderRadius(14)
            .onClick(() => {
              this.draftStartMs = 0;
              this.draftEndMs = 0;
              this.draftPreset = PRESET_ANY;
              this.customExpanded = false;
              this.onPresetApplied(PRESET_ANY);
              this.onApply(0, 0);
            })
        }
      } else {
        Row({ space: 10 }) {
          Button($r('app.string.common_reset'))
            .layoutWeight(1)
            .height(42)
            .fontSize(AppType.bodySm)
            .fontColor(AppTheme.accent)
            .backgroundColor(AppTheme.inputBackground)
            .borderRadius(14)
            .onClick(() => {
              this.draftStartMs = 0;
              this.draftEndMs = 0;
              this.draftPreset = PRESET_CUSTOM;
            })
          Button($r('app.string.common_apply'))
            .layoutWeight(1)
            .height(42)
            .fontSize(AppType.bodySm)
            .fontColor(Color.White)
            .backgroundColor(AppTheme.accent)
            .borderRadius(14)
            .onClick(() => this.applyDraft())
        }
        .width('100%')
      }
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }
}
