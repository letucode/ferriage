/**
 * 统一搜索标题栏。
 * 搜索态下替代页面标题：左侧返回、中间输入框铺满右侧。
 */

import { AppTheme, AppType } from '../../common/Theme';
import { AppIconButton } from './AppIconButton';

/** 统一搜索标题栏 */
@Component
export struct SearchTitleBar {
  @Link query: string;
  placeholder: ResourceStr = '';
  inputId: string = 'global_search_input';
  onCancel: () => void = () => {};
  onSubmit: () => void = () => {};
  onQueryChanged: () => void = () => {};
  @StorageProp('topSafeArea') topSafeArea: number = 0;

  aboutToAppear(): void {
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus(this.inputId);
      } catch (error) {
        // 页面尚未完成挂载时忽略
      }
    }, 60);
  }

  /** 提交搜索并收起键盘 */
  private submit(): void {
    if (this.query.trim().length === 0) {
      return;
    }
    this.onSubmit();
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (error) {
      // 忽略
    }
  }

  /** 清空输入并重新聚焦 */
  private clearInput(): void {
    this.query = '';
    this.onQueryChanged();
    try {
      this.getUIContext().getFocusController().requestFocus(this.inputId);
    } catch (error) {
      // 忽略
    }
  }

  build() {
    Row({ space: 10 }) {
      AppIconButton({
        icon: $r('sys.symbol.chevron_left'),
        label: $r('app.string.a11y_back'),
        buttonSize: 40,
        iconSize: AppType.titleMd,
        onTap: (): void => {
          this.onCancel();
        }
      })

      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(AppType.bodyLg)
          .fontColor([AppTheme.textSecondary])

        TextInput({ text: this.query, placeholder: this.placeholder })
          .id(this.inputId)
          .layoutWeight(1)
          .height(40)
          .padding(0)
          .fontSize(AppType.body)
          .fontColor(AppTheme.textPrimary)
          .placeholderColor(AppTheme.textTertiary)
          .caretColor(AppTheme.accent)
          .backgroundColor(Color.Transparent)
          .enterKeyType(EnterKeyType.Search)
          .onChange((value: string) => {
            this.query = value;
            this.onQueryChanged();
          })
          .onSubmit(() => {
            this.submit();
          })

        AppIconButton({
          icon: $r('sys.symbol.xmark'),
          label: $r('app.string.common_clear'),
          buttonSize: 24,
          iconSize: AppType.bodySm,
          buttonBackground: AppTheme.inputBackground,
          onTap: (): void => {
            this.clearInput();
          }
        })
      }
      .height(40)
      .layoutWeight(1)
      .padding({ left: 12, right: 8 })
      .borderRadius(20)
      .backgroundColor(AppTheme.inputBackground)
      .border({ width: 1, color: AppTheme.strokeSoft })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.topSafeArea + 8, bottom: 8 })
    .backgroundColor(AppTheme.pageBackground)
  }
}
