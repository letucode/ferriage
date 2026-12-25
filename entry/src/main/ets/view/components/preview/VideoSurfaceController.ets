/**
 * XComponent Surface 生命周期控制器。
 * AVPlayer 通过 surfaceId 将视频帧渲染到 XComponent 的 Surface。
 */

export class VideoSurfaceController extends XComponentController {
  onCreated: (surfaceId: string) => void = () => {};
  onChanged: (width: number, height: number) => void = () => {};
  onDestroyed: (surfaceId: string) => void = () => {};

  onSurfaceCreated(surfaceId: string): void {
    this.onCreated(surfaceId);
  }

  onSurfaceChanged(surfaceId: string, rect: SurfaceRect): void {
    this.onChanged(rect.surfaceWidth, rect.surfaceHeight);
  }

  onSurfaceDestroyed(surfaceId: string): void {
    this.onDestroyed(surfaceId);
  }
}
