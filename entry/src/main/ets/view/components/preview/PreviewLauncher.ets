/**
 * 全局预览启动器。
 * 各页面只负责构造请求并调用 open，预览覆盖层由根页面的 GlobalPreviewHost 统一承载，
 * 从而保证旋转、布局切换、Tab 重建时预览不被打断。
 */

import { CloudAccount, createEmptyAccount } from '../../../model/Models';
import { PreviewItem } from './PreviewTypes';

/** 一次预览请求的完整参数 */
export class PreviewRequest {
  account: CloudAccount = createEmptyAccount();
  items: PreviewItem[] = [];
  startIndex: number = 0;
  onClose: () => void = (): void => {};
  onIndexChange: (index: number) => void = (): void => {};
  onServerFailed: (item: PreviewItem) => void = (): void => {};
  onCustomAction: (key: string, item: PreviewItem) => boolean = (): boolean => false;
  /** 接近末尾时请求更多（分页列表）；index 为当前索引 */
  onNeedMore: (index: number) => void = (): void => {};
}

/** 全局预览协调器 */
export class PreviewLauncher {
  private static current: PreviewRequest = new PreviewRequest();
  private static seq: number = 0;

  /** 打开预览：写入载荷并通知根级宿主 */
  static open(request: PreviewRequest): void {
    PreviewLauncher.current = request;
    PreviewLauncher.seq += 1;
    AppStorage.setOrCreate<number>('previewLaunchSeq', PreviewLauncher.seq);
    AppStorage.setOrCreate<boolean>('previewOpen', true);
  }

  /** 当前请求载荷 */
  static peek(): PreviewRequest {
    return PreviewLauncher.current;
  }

  /** 分页加载后增量更新列表（仅对当前请求生效，保持当前索引） */
  static updateItems(request: PreviewRequest, items: PreviewItem[]): void {
    if (PreviewLauncher.current !== request) {
      return;
    }
    request.items = items;
    const seq: number = AppStorage.get<number>('previewItemsSeq') ?? 0;
    AppStorage.setOrCreate<number>('previewItemsSeq', seq + 1);
  }

  /** 返回手势：交给预览层分层处理（先显示控件，再关闭） */
  static requestBack(): void {
    const seq: number = AppStorage.get<number>('previewBackSeq') ?? 0;
    AppStorage.setOrCreate<number>('previewBackSeq', seq + 1);
  }

  /** 强制关闭：切换账号/Tab 等场景直接关闭预览 */
  static requestClose(): void {
    const seq: number = AppStorage.get<number>('previewCloseSeq') ?? 0;
    AppStorage.setOrCreate<number>('previewCloseSeq', seq + 1);
  }
}
