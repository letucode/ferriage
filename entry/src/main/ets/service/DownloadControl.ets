/**
 * 用户下载任务的取消控制。
 * 同一控制对象可复用于批量下载，取消后后续条目不再开始。
 */

import { rcp } from '@kit.RemoteCommunicationKit';

export class DownloadControl {
  private canceled: boolean = false;
  private session: rcp.Session | null = null;
  private request: rcp.Request | null = null;

  /** 是否已请求取消 */
  isCanceled(): boolean {
    return this.canceled;
  }

  /** 请求取消当前传输；可在任意阶段重复调用 */
  cancel(): void {
    if (this.canceled) {
      this.abortActive();
      return;
    }
    this.canceled = true;
    this.abortActive();
  }

  /** 绑定当前活动请求；若已取消则立即中止 */
  attach(session: rcp.Session, request: rcp.Request): void {
    this.session = session;
    this.request = request;
    if (this.canceled) {
      this.abortActive();
    }
  }

  /** 请求结束后解除绑定 */
  detach(): void {
    this.session = null;
    this.request = null;
  }

  private abortActive(): void {
    const session: rcp.Session | null = this.session;
    const request: rcp.Request | null = this.request;
    this.session = null;
    this.request = null;
    if (session === null) {
      return;
    }
    try {
      if (request !== null) {
        session.cancel(request);
      }
    } catch (error) {
      // 请求已完成时忽略
    }
    try {
      session.close();
    } catch (error) {
      // 会话已关闭时忽略
    }
  }
}
