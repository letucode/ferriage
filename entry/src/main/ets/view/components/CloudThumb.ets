/**
 * 云端缩略图组件。
 * 通过预览服务拉取指定尺寸的缩略图并解码为 PixelMap 展示；
 * 优先内存/磁盘缓存，无预览时回退为文件类型图标。
 */

import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { CloudAccount, CloudFile, createEmptyAccount, createEmptyCloudFile } from '../../model/Models';
import { PreviewService } from '../../service/PreviewService';
import { AppTheme, fileKindIcon, fileKindOf } from '../../common/Theme';

/** 缩略图组件 */
@Component
export struct CloudThumb {
  /** 账号信息（用于鉴权） */
  account: CloudAccount = createEmptyAccount();
  /** 目标文件 */
  @Prop @Watch('onFileChanged') file: CloudFile = createEmptyCloudFile();
  /** 请求的预览尺寸（像素） */
  previewSize: number = 360;
  /** 圆角 */
  thumbRadius: number = 16;
  /** 图片填充方式（媒体流用 Contain 保留原始比例） */
  fit: ImageFit = ImageFit.Cover;
  /** 无缩略图时的背景色（文件列表/网格传透明） */
  fallbackBackground: ResourceColor = AppTheme.surfaceAlt;
  /** 解码后的图片 */
  @State pixel: image.PixelMap | undefined = undefined;
  /** 加载完成后的淡入透明度 */
  @State contentOpacity: number = 0;
  /** 最近一次加载对应的文件标识 */
  private loadedKey: string = '';
  /** 当前活动的请求 key */
  private activeKey: string = '';

  aboutToAppear(): void {
    this.loadPreview();
  }

  aboutToDisappear(): void {
    if (this.activeKey.length > 0) {
      PreviewService.cancel(this.activeKey);
      this.activeKey = '';
    }
    this.loadedKey = '';
    this.pixel = undefined;
  }

  private thumbKey(): string {
    return `${this.file.path}|${this.file.etag}|${this.previewSize}`;
  }

  /** 文件路径或 etag 变化后重新加载 */
  private onFileChanged(): void {
    if (this.loadedKey.length === 0) {
      return;
    }
    const key: string = this.thumbKey();
    if (key === this.loadedKey) {
      return;
    }
    if (this.activeKey.length > 0) {
      PreviewService.cancel(this.activeKey);
      this.activeKey = '';
    }
    this.pixel = undefined;
    this.contentOpacity = 0;
    this.loadPreview();
  }

  /** 从预览服务获取 PixelMap */
  private async loadPreview(): Promise<void> {
    const key: string = this.thumbKey();
    this.loadedKey = key;
    if (!PreviewService.supports(this.file)) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      return;
    }
    try {
      this.activeKey = PreviewService.requestKey(this.account, this.file, this.previewSize);
      const pixelMap: image.PixelMap | undefined =
        await PreviewService.previewPixel(this.account, this.file, this.previewSize, context.cacheDir);
      if (this.loadedKey !== key) {
        return;
      }
      if (pixelMap === undefined) {
        return;
      }
      this.pixel = pixelMap;
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.contentOpacity = 1;
      });
    } catch (error) {
      return;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.pixel !== undefined) {
        Image(this.pixel)
          .width('100%')
          .height('100%')
          .objectFit(this.fit)
          .opacity(this.contentOpacity)
      } else {
        // 无缩略图 / 加载中：显示文件类型图标
        Image(fileKindIcon(fileKindOf(this.file.name, this.file.isDir, this.file.mimeType)))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
      }
    }
    .width('100%')
    .height('100%')
    .borderRadius(this.thumbRadius)
    .clip(true)
    .backgroundColor(this.pixel === undefined ? this.fallbackBackground : Color.Transparent)
  }
}
