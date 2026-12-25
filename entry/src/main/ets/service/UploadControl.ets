/**
 * 用户上传任务的取消控制。
 * 同一控制对象可复用于单文件上传与分块并行上传，取消后立即中止在途请求；
 * 分块上传的会话进度由 TransferStore 保留，下次备份可续传。
 */

import { rcp } from '@kit.RemoteCommunicationKit';

/** 上传被用户取消（与普通网络错误的区分标志） */
export class UploadCanceledError extends Error {
  constructor(message: string = 'Upload cancelled') {
    super(message);
    this.name = 'UploadCanceledError';
  }
}

/** 上传取消控制 */
export class UploadControl {
  private canceled: boolean = false;
  private sessions: Map<number, rcp.Session> = new Map<number, rcp.Session>();
  private requests: Map<number, rcp.Request> = new Map<number, rcp.Request>();

  /** 是否已请求取消 */
  isCanceled(): boolean {
    return this.canceled;
  }

  /** 请求取消当前上传；可在任意阶段重复调用 */
  cancel(): void {
    this.canceled = true;
    this.abortAll();
  }

  /** 绑定一个在途请求；若已取消则立即中止 */
  attach(token: number, session: rcp.Session, request: rcp.Request): void {
    this.sessions.set(token, session);
    this.requests.set(token, request);
    if (this.canceled) {
      this.abort(token);
    }
  }

  /** 请求结束后解除绑定 */
  detach(token: number): void {
    this.sessions.delete(token);
    this.requests.delete(token);
  }

  /** 中止全部在途请求 */
  private abortAll(): void {
    const tokens: number[] = [];
    this.sessions.forEach((session: rcp.Session, token: number): void => {
      tokens.push(token);
    });
    for (let index = 0; index < tokens.length; index++) {
      this.abort(tokens[index]);
    }
  }

  /** 中止指定请求 */
  private abort(token: number): void {
    const session: rcp.Session | undefined = this.sessions.get(token);
    const request: rcp.Request | undefined = this.requests.get(token);
    this.sessions.delete(token);
    this.requests.delete(token);
    if (session === undefined) {
      return;
    }
    try {
      if (request !== undefined) {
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
