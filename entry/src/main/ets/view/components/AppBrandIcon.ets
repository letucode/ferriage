/**
 * 统一应用品牌图标。
 * 优先引用应用声明的图标（AppScope/app.json5 的 icon），保证与桌面/关于页/锁屏一致；
 * 仅当系统无法读取图标资源时，回退到「前景图 + 品牌蓝底」组合。
 */

import { DrawableDescriptor } from '@kit.ArkUI';

@Component
export struct AppBrandIcon {
  @Prop iconSize: number = 56;
  @Prop radius: number = 19;
  private appIcon: DrawableDescriptor | null = null;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    try {
      this.appIcon = context.resourceManager.getDrawableDescriptor(context.applicationInfo.iconId);
    } catch (error) {
      this.appIcon = null;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.appIcon !== null) {
        Image(this.appIcon)
          .width(this.iconSize)
          .height(this.iconSize)
          .objectFit(ImageFit.Contain)
      } else {
        Image($r('app.media.foreground'))
          .width(this.iconSize)
          .height(this.iconSize)
          .objectFit(ImageFit.Contain)
      }
    }
    .width(this.iconSize)
    .height(this.iconSize)
    .borderRadius(this.radius)
    .clip(true)
    .backgroundColor(this.appIcon !== null ? Color.Transparent : '#0082C9')
  }
}
