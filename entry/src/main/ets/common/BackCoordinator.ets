/**
 * 系统返回键分层处理器。
 * 各页面在 aboutToAppear 注册返回处理器、aboutToDisappear 注销；
 * 后注册者优先执行，使子页面先于父容器消费返回事件。
 */

/** 返回处理器：返回 true 表示已消费本次返回 */
export type AppBackHandler = () => boolean;

/** 返回处理器注册表 */
export class BackCoordinator {
  private static handlers: Map<string, AppBackHandler> = new Map<string, AppBackHandler>();
  private static order: string[] = [];

  /** 注册/更新处理器，并将其移到优先级末尾（最后执行） */
  static register(key: string, handler: AppBackHandler): void {
    BackCoordinator.handlers.set(key, handler);
    const index: number = BackCoordinator.order.indexOf(key);
    if (index >= 0) {
      BackCoordinator.order.splice(index, 1);
    }
    BackCoordinator.order.push(key);
  }

  /** 注销处理器 */
  static unregister(key: string): void {
    BackCoordinator.handlers.delete(key);
    const index: number = BackCoordinator.order.indexOf(key);
    if (index >= 0) {
      BackCoordinator.order.splice(index, 1);
    }
  }

  /** 从后往前调用处理器，第一个返回 true 的处理器消费本次返回 */
  static handle(): boolean {
    for (let index = BackCoordinator.order.length - 1; index >= 0; index--) {
      const key: string = BackCoordinator.order[index];
      const handler: AppBackHandler | undefined = BackCoordinator.handlers.get(key);
      if (handler !== undefined && handler()) {
        return true;
      }
    }
    return false;
  }
}
