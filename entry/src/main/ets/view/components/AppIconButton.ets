/**
 * 统一圆形图标按钮。
 * 同时适配触摸、鼠标与键盘：悬停手型光标 + 高亮、键盘焦点环、Enter/Space 激活。
 */

import { AppTheme } from '../../common/Theme';
import { setHandCursor } from '../../common/UiLayout';
import { isActivateKey } from '../../common/Interaction';
import { Strings } from '../../common/Strings';

@Component
export struct AppIconButton {
  icon: Resource = $r('sys.symbol.more');
  /** 无障碍标签 */
  label: ResourceStr = '';
  /** 深色底（用于预览/遮罩层） */
  dark: boolean = false;
  /** 禁用态：不响应点击、不可聚焦 */
  disabled: boolean = false;
  buttonSize: number = 40;
  iconSize: number = 18;
  /** 自定义底色；为空时按 dark 使用默认底色 */
  buttonBackground: ResourceColor = Color.Transparent;
  onTap: () => void = () => {};
  @State focused: boolean = false;

  /** 触发点击（禁用态忽略） */
  private activate(): void {
    if (this.disabled) {
      return;
    }
    this.onTap();
  }

  /** 无障碍标签文本（ResourceStr 统一转 string 以匹配重载） */
  private labelText(): string {
    return typeof this.label === 'string' ? this.label : Strings.text(this.label.id);
  }

  /** 实际底色：优先自定义，其次按 dark 取默认 */
  private fillColor(): ResourceColor {
    if (this.buttonBackground !== Color.Transparent) {
      return this.buttonBackground;
    }
    return this.dark ? '#1A1A1A' : AppTheme.surfaceAlt;
  }

  /** 点击热区尺寸：小于 24vp 的图标按钮扩展到 40vp，保证最小可点面积 */
  private hitSize(): number {
    return this.buttonSize < 24 ? 40 : this.buttonSize;
  }

  build() {
    Stack() {
      SymbolGlyph(this.icon)
        .fontSize(this.iconSize)
        .fontColor([this.dark ? Color.White : AppTheme.textPrimary])
    }
    .width(this.buttonSize)
    .height(this.buttonSize)
    .responseRegion({
      x: -(this.hitSize() - this.buttonSize) / 2,
      y: -(this.hitSize() - this.buttonSize) / 2,
      width: this.hitSize(),
      height: this.hitSize()
    })
    .borderRadius(this.buttonSize / 2)
    .backgroundColor(this.fillColor())
    .border({ width: 2, color: this.focused ? AppTheme.accent : Color.Transparent })
    .opacity(this.disabled ? 0.4 : 1)
    .useEffect(true)
    .hoverEffect(HoverEffect.Highlight)
    .enabled(!this.disabled)
    .focusable(!this.disabled)
    .accessibilityText(this.labelText())
    .onHover((isHover: boolean) => {
      setHandCursor(isHover && !this.disabled);
    })
    .onFocus(() => {
      this.focused = true;
    })
    .onBlur(() => {
      this.focused = false;
    })
    .onClick(() => this.activate())
    .onKeyEvent((event: KeyEvent) => {
      if (isActivateKey(event)) {
        this.activate();
        return true;
      }
      return false;
    })
  }
}
