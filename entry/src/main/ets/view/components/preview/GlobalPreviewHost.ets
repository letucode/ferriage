/**
 * 根级预览宿主。
 * 挂在页面根部统一承载 PreviewViewer，使预览生命周期与 Tab / 布局分支解耦，
 * 设备旋转或窗口尺寸变化时预览不会被销毁。
 */

import { CloudAccount, createEmptyAccount } from '../../../model/Models';
import { PreviewLauncher, PreviewRequest } from './PreviewLauncher';
import { PreviewViewer } from './PreviewViewer';
import { PreviewItem } from './PreviewTypes';

@Component
export struct GlobalPreviewHost {
  @StorageLink('previewLaunchSeq') @Watch('onLaunch') launchSeq: number = 0;
  /** 预览列表增量更新信号（分页加载） */
  @StorageLink('previewItemsSeq') @Watch('onItemsSeq') itemsSeq: number = 0;
  /** 硬隐藏信号：跳过关闭动画立即移除预览（用于锁定兜底） */
  @StorageProp('previewHardHideSeq') @Watch('onHardHide') hardHideSeq: number = 0;
  @StorageProp('topSafeArea') topInset: number = 0;
  @StorageProp('bottomSafeArea') bottomInset: number = 0;
  @StorageProp('leftSafeArea') leftInset: number = 0;
  @StorageProp('rightSafeArea') rightInset: number = 0;
  @State visible: boolean = false;
  @State account: CloudAccount = createEmptyAccount();
  @State items: PreviewItem[] = [];
  @State startIndex: number = 0;
  private request: PreviewRequest = new PreviewRequest();
  private finishing: boolean = false;

  /** 收到新的预览请求 */
  onLaunch(): void {
    if (this.launchSeq <= 0) {
      return;
    }
    const request: PreviewRequest = PreviewLauncher.peek();
    this.request = request;
    this.account = request.account;
    this.items = request.items;
    this.startIndex = request.startIndex;
    this.finishing = false;
    this.visible = true;
  }

  /** 硬隐藏：不依赖关闭动画，直接移除覆盖层（锁定/长时返回兜底） */
  onHardHide(): void {
    if (!this.visible) {
      return;
    }
    this.closeFromViewer();
  }

  /** 分页加载后刷新列表（保持当前索引） */
  onItemsSeq(): void {
    if (!this.visible) {
      return;
    }
    this.items = PreviewLauncher.peek().items.slice(0);
  }

  /** 由 PreviewViewer 触发关闭，保证只回调一次 */
  private closeFromViewer(): void {
    if (this.finishing) {
      return;
    }
    this.finishing = true;
    this.visible = false;
    AppStorage.setOrCreate<boolean>('previewOpen', false);
    this.request.onClose();
  }

  /** 覆盖层消失兜底 */
  private onCoverDisappear(): void {
    if (this.visible) {
      this.closeFromViewer();
    }
    AppStorage.setOrCreate<boolean>('previewOpen', false);
    this.finishing = false;
  }

  @Builder
  PreviewCover() {
    PreviewViewer({
      account: this.account,
      items: this.items,
      startIndex: this.startIndex,
      topInset: this.topInset,
      bottomInset: this.bottomInset,
      leftInset: this.leftInset,
      rightInset: this.rightInset,
      onClose: (): void => {
        this.closeFromViewer();
      },
      onIndexChange: (index: number): void => {
        this.request.onIndexChange(index);
      },
      onServerFailed: (item: PreviewItem): void => {
        this.request.onServerFailed(item);
      },
      onCustomAction: (key: string, item: PreviewItem): boolean => {
        return this.request.onCustomAction(key, item);
      },
      onNeedMore: (index: number): void => {
        this.request.onNeedMore(index);
      }
    })
  }

  build() {
    Stack() {
    }
    .width(1)
    .height(1)
    .position({ x: 0, y: 0 })
    .hitTestBehavior(HitTestMode.None)
    .bindContentCover($$this.visible, this.PreviewCover, {
      modalTransition: ModalTransition.NONE,
      onWillDismiss: (action: DismissContentCoverAction): void => {
        if (action.reason === DismissReason.PRESS_BACK) {
          PreviewLauncher.requestBack();
          return;
        }
        PreviewLauncher.requestClose();
      },
      onDisappear: (): void => {
        this.onCoverDisappear();
      }
    })
  }
}
