/**
 * 单页图片预览。
 * 支持本地文件与服务端 2048 预览图，双指缩放、双击缩放、拖动与下滑关闭回调。
 */

import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { AppTheme, AppType } from '../../../common/Theme';
import { Strings } from '../../../common/Strings';
import { CloudAccount, createEmptyAccount } from '../../../model/Models';
import { PreviewService } from '../../../service/PreviewService';
import { PreviewItem, createEmptyPreviewItem } from './PreviewTypes';

@Component
export struct PreviewImagePage {
  @Prop account: CloudAccount = createEmptyAccount();
  @Prop @Watch('onItemPropChanged') item: PreviewItem = createEmptyPreviewItem();
  @Prop @Watch('onActiveChanged') active: boolean = false;
  /** 内容旋转角度：0 / 90 / 180 / 270 */
  @Prop @Watch('onRotationChanged') rotation: number = 0;
  @StorageProp('windowWidth') windowWidth: number = 360;
  @StorageProp('windowHeight') windowHeight: number = 800;
  /** 当前预览激活项 id：切换页时复位缩放，避免放大态/Pan 方向残留 */
  @StorageProp('previewActiveId') @Watch('onActiveIdChanged') activeId: string = '';
  onToggleChrome: () => void = () => {};
  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  onContentFailed: (failed: boolean) => void = () => {};
  /** 错误区点击：显示顶栏 */
  onRevealChrome: () => void = () => {};
  onZoomChange: (zoomed: boolean) => void = () => {};
  onDismissUpdate: (offset: number) => void = () => {};
  onDismissEnd: (velocity: number) => void = () => {};
  @State pixel: image.PixelMap | undefined = undefined;
  @State localSource: string = '';
  @State loading: boolean = true;
  @State @Watch('onFailedChanged') failed: boolean = false;
  @State contentOpacity: number = 0;
  @State scaleValue: number = 1;
  @State offsetX: number = 0;
  @State offsetY: number = 0;
  @State anchorX: number = 0;
  @State anchorY: number = 0;
  private pinchStartScale: number = 1;
  private panStartX: number = 0;
  private panStartY: number = 0;
  @State containerWidth: number = 360;
  @State containerHeight: number = 640;
  private generation: number = 0;
  private lastItemId: string = '';

  aboutToAppear(): void {
    this.lastItemId = this.item.id;
    this.load();
  }

  /** item 变化（数据重建等）：仅 id 变化时重载，正常翻页复用不重载 */
  private onItemPropChanged(): void {
    if (this.lastItemId === this.item.id) {
      return;
    }
    this.lastItemId = this.item.id;
    this.resetZoom();
    this.load();
  }

  /** 页面重新激活时复位缩放 */
  onActiveChanged(): void {
    if (this.active) {
      this.resetZoom();
    }
  }

  /** 本页是否为当前激活项 */
  private isPageActive(): boolean {
    return this.activeId.length > 0 && this.activeId === this.item.id;
  }

  /** 激活项切换：本页成为当前项时复位缩放与位移（同时恢复竖向手势，允许横滑翻页） */
  private onActiveIdChanged(): void {
    if (this.isPageActive()) {
      this.resetZoom();
    }
  }

  /** 旋转后坐标基准变化，复位缩放与位移 */
  onRotationChanged(): void {
    this.resetZoom();
  }

  /** 失败状态变化：通知父级锁定/恢复顶栏 */
  private onFailedChanged(): void {
    this.onContentFailed(this.failed);
  }

  /** 是否为 90°/270° 旋转 */
  private isQuarterTurn(): boolean {
    return this.rotation === 90 || this.rotation === 270;
  }

  /** 实际内容区宽度 */
  private areaWidth(): number {
    return this.containerWidth > 0 ? this.containerWidth : this.windowWidth;
  }

  /** 实际内容区高度 */
  private areaHeight(): number {
    return this.containerHeight > 0 ? this.containerHeight : this.windowHeight;
  }

  /** 旋转后的绘制宽度 */
  private framedWidth(): number {
    return this.isQuarterTurn() ? this.areaHeight() : this.areaWidth();
  }

  /** 旋转后的绘制高度 */
  private framedHeight(): number {
    return this.isQuarterTurn() ? this.areaWidth() : this.areaHeight();
  }

  /** 复位缩放与位移 */
  private resetZoom(): void {
    this.scaleValue = 1;
    this.offsetX = 0;
    this.offsetY = 0;
    this.onZoomChange(false);
  }

  /** 加载图片 */
  private async load(): Promise<void> {
    this.generation = this.generation + 1;
    const gen: number = this.generation;
    this.loading = true;
    this.failed = false;
    this.contentOpacity = 0;
    this.pixel = undefined;
    this.localSource = '';
    if (this.item.localPath.length > 0) {
      this.localSource = fileUri.getUriFromPath(this.item.localPath);
      this.loading = false;
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (context === undefined || context === null) {
      this.failed = true;
      this.loading = false;
      return;
    }
    try {
      // 先取小图快速首显
      const quick: image.PixelMap | undefined =
        await PreviewService.previewPixel(this.account, this.item.file, 512, context.cacheDir);
      if (gen !== this.generation) {
        return;
      }
      if (quick !== undefined) {
        this.pixel = quick;
        this.loading = false;
        this.fadeIn();
      }
      // 再取高清升级
      const full: image.PixelMap | undefined =
        await PreviewService.previewPixel(this.account, this.item.file, 1024, context.cacheDir);
      if (gen !== this.generation) {
        return;
      }
      if (full !== undefined) {
        this.pixel = full;
        this.fadeIn();
      } else if (this.pixel === undefined) {
        this.failed = true;
      }
    } catch (error) {
      if (gen === this.generation && this.pixel === undefined) {
        this.failed = true;
      }
    } finally {
      if (gen === this.generation) {
        this.loading = false;
      }
    }
  }

  /** 淡入图片 */
  private fadeIn(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.contentOpacity = 1;
    });
  }

  /** 双击缩放 */
  private toggleZoom(x: number, y: number): void {
    const next: number = this.scaleValue > 1 ? 1 : 2.5;
    this.anchorX = x;
    this.anchorY = y;
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      this.scaleValue = next;
      if (next === 1) {
        this.offsetX = 0;
        this.offsetY = 0;
      }
    });
    this.onZoomChange(next > 1);
  }

  /** 限制拖动范围 */
  private clampOffsets(): void {
    const maxX: number = this.containerWidth * (this.scaleValue - 1) / 2;
    const maxY: number = this.containerHeight * (this.scaleValue - 1) / 2;
    this.offsetX = Math.min(maxX, Math.max(-maxX, this.offsetX));
    this.offsetY = Math.min(maxY, Math.max(-maxY, this.offsetY));
  }

  /** 图片内容：旋转作用在舞台容器上，Image 始终 100% 填充 */
  @Builder
  ImageContent() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.pixel !== undefined) {
        Image(this.pixel)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.High)
          .opacity(this.contentOpacity)
          .scale({
            x: this.scaleValue,
            y: this.scaleValue,
            centerX: this.anchorX,
            centerY: this.anchorY
          })
          .translate({ x: this.offsetX, y: this.offsetY })
      } else if (this.localSource.length > 0) {
        Image(this.localSource)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.High)
          .opacity(this.contentOpacity)
          .scale({
            x: this.scaleValue,
            y: this.scaleValue,
            centerX: this.anchorX,
            centerY: this.anchorY
          })
          .translate({ x: this.offsetX, y: this.offsetY })
          .onComplete(() => {
            this.loading = false;
            this.fadeIn();
          })
          .onError(() => {
            this.loading = false;
            this.failed = true;
          })
      }
    }
    .width(this.framedWidth())
    .height(this.framedHeight())
    .rotate({ angle: this.rotation, centerX: '50%', centerY: '50%' })
  }

  /** 失败态 */
  @Builder
  ErrorContent() {
    Column({ space: 12 }) {
      Image($r('app.media.ic_photo'))
        .width(34)
        .height(34)
        .fillColor(AppTheme.textTertiary)
      Text($r('app.string.preview_image_failed'))
        .fontSize(AppType.bodySm)
        .fontColor(AppTheme.textSecondary)
      Button($r('app.string.common_retry'))
        .height(34)
        .fontSize(AppType.captionLg)
        .fontColor(AppTheme.textPrimary)
        .backgroundColor(AppTheme.previewControlBackground)
        .border({ width: 1, color: AppTheme.previewControlBorder })
        .borderRadius(17)
        .padding({ left: 18, right: 18 })
        .onClick(() => this.load())
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.failed) {
        this.ErrorContent()
      } else {
        this.ImageContent()
      }
      if (this.loading) {
        LoadingProgress()
          .width(36)
          .height(36)
          .color(AppTheme.accent)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.previewBackground)
    .onAreaChange((oldArea: Area, newArea: Area) => {
      const width: number = Number(newArea.width);
      const height: number = Number(newArea.height);
      const sizeChanged: boolean = Math.abs(width - this.containerWidth) > 1 ||
        Math.abs(height - this.containerHeight) > 1;
      this.containerWidth = width > 0 ? width : 360;
      this.containerHeight = height > 0 ? height : 640;
      if (sizeChanged && this.scaleValue > 1) {
        this.resetZoom();
      }
    })
    .parallelGesture(
      GestureGroup(GestureMode.Parallel,
        PinchGesture({ fingers: 2 })
          .onActionStart(() => {
            this.pinchStartScale = this.scaleValue;
          })
          .onActionUpdate((event: GestureEvent) => {
            const next: number = Math.min(5, Math.max(1, this.pinchStartScale * event.scale));
            this.anchorX = event.pinchCenterX;
            this.anchorY = event.pinchCenterY;
            this.scaleValue = next;
            if (next === 1) {
              this.offsetX = 0;
              this.offsetY = 0;
            }
            this.onZoomChange(next > 1);
          })
          .onActionEnd(() => {
            this.clampOffsets();
            this.onZoomChange(this.scaleValue > 1);
          }),
        PanGesture({
          fingers: 1,
          distance: 6,
          // 未放大：仅竖向，横向交给 Swiper 翻页；放大：全方向平移图片
          direction: this.scaleValue > 1 ? PanDirection.All : PanDirection.Vertical
        })
          .onActionStart(() => {
            this.panStartX = this.offsetX;
            this.panStartY = this.offsetY;
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.scaleValue > 1) {
              const maxX: number = this.containerWidth * (this.scaleValue - 1) / 2;
              const maxY: number = this.containerHeight * (this.scaleValue - 1) / 2;
              this.offsetX = Math.min(maxX, Math.max(-maxX, this.panStartX + event.offsetX));
              this.offsetY = Math.min(maxY, Math.max(-maxY, this.panStartY + event.offsetY));
            } else if (event.offsetY > 0 &&
              Math.abs(event.offsetY) > Math.abs(event.offsetX) * 1.2) {
              this.onDismissUpdate(event.offsetY);
            }
          })
          .onActionEnd((event: GestureEvent) => {
            if (this.scaleValue > 1) {
              this.clampOffsets();
            } else {
              this.onDismissEnd(event.velocityY);
            }
          }),
        GestureGroup(GestureMode.Exclusive,
          TapGesture({ count: 2 })
            .onAction((event: GestureEvent) => {
              const finger = event.fingerList.length > 0 ? event.fingerList[0] : null;
              const x: number = finger !== null ? finger.localX : this.containerWidth / 2;
              const y: number = finger !== null ? finger.localY : this.containerHeight / 2;
              this.toggleZoom(x, y);
            }),
          TapGesture({ count: 1 })
            .onAction(() => {
              if (this.failed) {
                this.onRevealChrome();
              } else {
                this.onToggleChrome();
              }
            })
        )
      )
    )
  }
}
