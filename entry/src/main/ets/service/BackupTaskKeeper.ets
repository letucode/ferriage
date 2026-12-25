/**
 * 备份长时任务管理器。
 * 三种备份共享同一条 DATA_TRANSFER 长时任务，通过引用计数保证只有最后一个任务结束时才停止，
 * 并只注册一套系统取消/挂起/激活监听，避免并发备份相互停掉长时任务。
 *
 * 关键约束：DATA_TRANSFER 长时任务必须持续上报 live-view 传输进度，
 * 否则系统在约 10 分钟无进度后会挂起并取消任务（息屏时尤其明显）。
 */

import { common, WantAgent, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Strings } from '../common/Strings';
import { BackupLabelStore } from './BackupLabelStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'BackupTaskKeeper';
/** 进度上报间隔：需远小于系统 10 分钟无进度取消阈值 */
const PROGRESS_INTERVAL_MS: number = 25000;
/** 启动长时任务的有界超时：避免系统调用挂起导致串行链永久阻塞 */
const START_TIMEOUT_MS: number = 5000;

/** 共享的“后台长时任务是否生效”状态键 */
export const BACKUP_BACKGROUND_ACTIVE: string = 'backupBackgroundActive';
/** 共享的“后台长时任务错误”状态键 */
export const BACKUP_BACKGROUND_ERROR: string = 'backupBackgroundError';

/** 备份长时任务管理器 */
export class BackupTaskKeeper {
  private static refCount: number = 0;
  private static active: boolean = false;
  private static chain: Promise<void> = Promise.resolve();
  private static continuousTaskId: number = -1;
  private static resolvingTaskId: boolean = false;
  private static osContext: common.UIAbilityContext | null = null;
  private static progressTimer: number = -1;
  private static taskCancelListener: ((info: backgroundTaskManager.ContinuousTaskCancelInfo) => void) |
    null = null;
  private static taskSuspendListener: ((info: backgroundTaskManager.ContinuousTaskSuspendInfo) => void) |
    null = null;

  /** 申请使用长时任务（引用计数 + 1，首个调用真正启动） */
  static retain(context: common.UIAbilityContext): Promise<void> {
    return BackupTaskKeeper.serialize(async (): Promise<void> => {
      BackupTaskKeeper.refCount = BackupTaskKeeper.refCount + 1;
      if (BackupTaskKeeper.active) {
        return;
      }
      await BackupTaskKeeper.start(context);
    });
  }

  /** 释放长时任务（引用计数 - 1，归零时停止） */
  static release(context: common.UIAbilityContext): Promise<void> {
    return BackupTaskKeeper.serialize(async (): Promise<void> => {
      BackupTaskKeeper.refCount = BackupTaskKeeper.refCount > 0
        ? BackupTaskKeeper.refCount - 1 : 0;
      if (BackupTaskKeeper.refCount > 0) {
        return;
      }
      await BackupTaskKeeper.stop(context);
    });
  }

  /** 串行执行，避免 retain/release 在 await 处交错导致长时任务丢失 */
  private static serialize(work: () => Promise<void>): Promise<void> {
    const next: Promise<void> = BackupTaskKeeper.chain.then(work, work);
    BackupTaskKeeper.chain = next.then((): void => {}, (): void => {});
    return next;
  }

  /** 启动长时任务的内核：只负责取 WantAgent + 启动 + 解析 id，不写全局状态；返回 id（-1=已启动但 id 未解析） */
  private static async beginTask(context: common.UIAbilityContext): Promise<number> {
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: context.abilityInfo.bundleName,
        abilityName: 'EntryAbility'
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    const agent: WantAgent = await wantAgent.getWantAgent(info);
    // 使用返回通知信息的重载，才能拿到 continuousTaskId 用于后续进度上报
    const notification: backgroundTaskManager.ContinuousTaskNotification =
      await backgroundTaskManager.startBackgroundRunning(context, ['dataTransfer'], agent);
    let id: number = notification.continuousTaskId !== undefined
      ? notification.continuousTaskId : -1;
    if (id < 0) {
      id = await BackupTaskKeeper.findDataTransferTaskId(context);
    }
    return id;
  }

  /** 启动失败/超时的统一降级清理：尽力停止可能已启动的系统任务并复位状态 */
  private static async failStart(context: common.UIAbilityContext, code: number): Promise<void> {
    await BackupTaskKeeper.stopSystemTaskBounded(context);
    BackupTaskKeeper.unregisterTaskCancelListener();
    BackupTaskKeeper.unregisterSuspendListeners();
    BackupTaskKeeper.active = false;
    BackupTaskKeeper.osContext = null;
    BackupTaskKeeper.continuousTaskId = -1;
    AppStorage.setOrCreate<boolean>(BACKUP_BACKGROUND_ACTIVE, false);
    hilog.warn(DOMAIN, TAG, 'background task unavailable, code=%{public}d', code);
    BackupLabelStore.setText(BACKUP_BACKGROUND_ERROR,
      $r('app.string.backup_background_unavailable').id);
  }

  /** 启动长时任务并注册监听（有界超时，避免系统调用挂起永久阻塞串行链） */
  private static async start(context: common.UIAbilityContext): Promise<void> {
    if (BackupTaskKeeper.active) {
      return;
    }
    BackupTaskKeeper.registerTaskCancelListener();
    BackupTaskKeeper.registerSuspendListeners();
    let timer: number = -1;
    // 超时哨兵 -2 与“已启动但 id 未解析(-1)”区分
    const timeout: Promise<number> = new Promise<number>((resolve: (value: number) => void): void => {
      timer = setTimeout((): void => {
        resolve(-2);
      }, START_TIMEOUT_MS);
    });
    try {
      const taskId: number = await Promise.race(
        [BackupTaskKeeper.beginTask(context), timeout]);
      if (timer >= 0) {
        clearTimeout(timer);
        timer = -1;
      }
      if (taskId === -2) {
        hilog.error(DOMAIN, TAG, 'continuous task start timeout');
        await BackupTaskKeeper.failStart(context, -1);
        return;
      }
      BackupTaskKeeper.osContext = context;
      BackupTaskKeeper.continuousTaskId = taskId;   // 可能为 -1（由 reportProgress 异步重解析）
      BackupTaskKeeper.active = true;
      AppStorage.setOrCreate<boolean>(BACKUP_BACKGROUND_ACTIVE, true);
      BackupLabelStore.setRaw(BACKUP_BACKGROUND_ERROR, '');
      BackupTaskKeeper.startProgressReporter();
    } catch (error) {
      if (timer >= 0) {
        clearTimeout(timer);
      }
      const err: BusinessError = error as BusinessError;
      const message: string = error instanceof Error ? error.message : 'unknown';
      hilog.error(DOMAIN, TAG, 'continuous task unavailable code=%{public}d message=%{public}s',
        err.code, message);
      await BackupTaskKeeper.failStart(context, err.code !== undefined ? err.code : -1);
    }
  }

  /** 停止长时任务并注销监听 */
  private static async stop(context: common.UIAbilityContext): Promise<void> {
    BackupTaskKeeper.unregisterTaskCancelListener();
    BackupTaskKeeper.unregisterSuspendListeners();
    BackupTaskKeeper.stopProgressReporter();
    // refCount 归零时无备份运行，无条件尽力停止：若启动超时曾留下未跟踪的任务，
    // 在此一并清理；无任务时 stopBackgroundRunning 失败会被吞掉，幂等且安全。
    await BackupTaskKeeper.stopSystemTaskBounded(context);
    BackupTaskKeeper.active = false;
    BackupTaskKeeper.osContext = null;
    BackupTaskKeeper.continuousTaskId = -1;
    AppStorage.setOrCreate<boolean>(BACKUP_BACKGROUND_ACTIVE, false);
  }

  /** 有界停止系统长时任务：3s 超时 + 吞错，避免系统调用挂起拖住串行链 */
  private static async stopSystemTaskBounded(context: common.UIAbilityContext): Promise<void> {
    try {
      const stopping: Promise<void> = backgroundTaskManager.stopBackgroundRunning(context)
        .then((): void => {})
        .catch((): void => {});
      let timer: number = -1;
      const timeout: Promise<void> = new Promise<void>((resolve: () => void): void => {
        timer = setTimeout((): void => {
          resolve();
        }, 3000);
      });
      await Promise.race([stopping, timeout]);
      if (timer >= 0) {
        clearTimeout(timer);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'stop continuous task failed');
    }
  }

  /** 通过系统任务列表兜底查询 dataTransfer 任务 id */
  private static async findDataTransferTaskId(context: common.UIAbilityContext): Promise<number> {
    try {
      const tasks: backgroundTaskManager.ContinuousTaskInfo[] =
        await backgroundTaskManager.getAllContinuousTasks(context, true);
      for (let index = 0; index < tasks.length; index++) {
        const modes: string[] = tasks[index].backgroundModes;
        if (modes.indexOf('dataTransfer') >= 0) {
          return tasks[index].continuousTaskId;
        }
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'find continuous task id failed');
    }
    return -1;
  }

  /** taskId 未知时异步重试解析；成功后填 id 并立即补报一次进度（带重入保护） */
  private static resolveTaskIdIfNeeded(): void {
    if (BackupTaskKeeper.resolvingTaskId) {
      return;
    }
    const ctx: common.UIAbilityContext | null = BackupTaskKeeper.osContext;
    if (ctx === null) {
      return;
    }
    BackupTaskKeeper.resolvingTaskId = true;
    let timer: number = -1;
    // 超时哨兵 -2：查询挂起时也能复位 resolvingTaskId，下一 tick 可重试，避免永久卡死
    const timeout: Promise<number> = new Promise<number>((resolve: (value: number) => void): void => {
      timer = setTimeout((): void => {
        resolve(-2);
      }, START_TIMEOUT_MS);
    });
    Promise.race([BackupTaskKeeper.findDataTransferTaskId(ctx), timeout])
      .then((id: number): void => {
        if (timer >= 0) {
          clearTimeout(timer);
        }
        BackupTaskKeeper.resolvingTaskId = false;
        if (id >= 0 && BackupTaskKeeper.active && BackupTaskKeeper.continuousTaskId < 0) {
          BackupTaskKeeper.continuousTaskId = id;
          BackupTaskKeeper.reportProgress();
        }
      })
      .catch((): void => {
        if (timer >= 0) {
          clearTimeout(timer);
        }
        BackupTaskKeeper.resolvingTaskId = false;
      });
  }

  /** 启动进度上报计时器并立即上报一次 */
  private static startProgressReporter(): void {
    BackupTaskKeeper.stopProgressReporter();
    BackupTaskKeeper.reportProgress();
    BackupTaskKeeper.progressTimer = setInterval((): void => {
      BackupTaskKeeper.reportProgress();
    }, PROGRESS_INTERVAL_MS);
  }

  /** 停止进度上报计时器 */
  private static stopProgressReporter(): void {
    if (BackupTaskKeeper.progressTimer >= 0) {
      clearInterval(BackupTaskKeeper.progressTimer);
      BackupTaskKeeper.progressTimer = -1;
    }
  }

  /** 按当前运行中的备份上报 live-view 进度，避免系统因长时间无进度取消任务 */
  private static reportProgress(): void {
    if (!BackupTaskKeeper.active) {
      return;
    }
    const ctx: common.UIAbilityContext | null = BackupTaskKeeper.osContext;
    const taskId: number = BackupTaskKeeper.continuousTaskId;
    if (ctx === null) {
      return;
    }
    if (taskId < 0) {
      // taskId 尚未解析：异步重试解析；成功后下一次 tick（或立即）即可上报进度，
      // 避免“任务在运行却永远收不到 live-view 进度”而被系统判无进度取消。
      BackupTaskKeeper.resolveTaskIdIfNeeded();
      return;
    }
    const photoRunning: boolean = AppStorage.get<boolean>('photoBackupRunning') === true;
    const fileRunning: boolean = AppStorage.get<boolean>('fileBackupRunning') === true;
    const contactRunning: boolean = AppStorage.get<boolean>('contactBackupRunning') === true;
    if (!photoRunning && !fileRunning && !contactRunning) {
      return;
    }
    // 聚合所有运行中服务的进度：任一服务推进都会改变上报值，
    // 避免被上报服务停滞（如等待 Wi-Fi）而其他服务推进时，系统误判“无进度”并取消长时任务。
    let done: number = 0;
    let total: number = 0;
    let fileName: string = '';
    if (photoRunning) {
      done += AppStorage.get<number>('photoBackupDone') ?? 0;
      total += AppStorage.get<number>('photoBackupTotal') ?? 0;
      fileName = AppStorage.get<string>('photoBackupLabel') ?? '';
    }
    if (fileRunning) {
      done += AppStorage.get<number>('fileBackupProcessed') ?? 0;
      total += AppStorage.get<number>('fileBackupTotal') ?? 0;
      if (fileName.length === 0) {
        fileName = AppStorage.get<string>('fileBackupLabel') ?? '';
      }
    }
    if (contactRunning && fileName.length === 0) {
      fileName = AppStorage.get<string>('contactBackupLabel') ?? '';
    }
    const percent: number = total > 0
      ? Math.min(100, Math.max(0, Math.floor(done * 100 / total))) : 0;
    const title: string = Strings.text($r('app.string.backup_notification_title').id);
    const progressInfo: backgroundTaskManager.ProgressInfo = {
      title: title,
      fileName: fileName.length > 0 ? fileName : title,
      progressValue: percent
    };
    const payload: backgroundTaskManager.DataTransferProgress = {
      continuousTaskId: taskId,
      progressInfo: progressInfo
    };
    try {
      // updateDataTransferProgress 自 API 26 起提供，低版本保持旧行为
      if (deviceInfo.sdkApiVersion >= 26) {
        backgroundTaskManager.updateDataTransferProgress(ctx, payload);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'update data transfer progress failed');
    }
  }

  /** 长时任务被系统取消时更新状态并记录原因 */
  private static registerTaskCancelListener(): void {
    if (BackupTaskKeeper.taskCancelListener !== null) {
      return;
    }
    try {
      const listener: (info: backgroundTaskManager.ContinuousTaskCancelInfo) => void =
        (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
          BackupTaskKeeper.active = false;
          BackupTaskKeeper.stopProgressReporter();
          BackupTaskKeeper.osContext = null;
          BackupTaskKeeper.continuousTaskId = -1;
          AppStorage.setOrCreate<boolean>(BACKUP_BACKGROUND_ACTIVE, false);
          BackupLabelStore.setText(BACKUP_BACKGROUND_ERROR,
            BackupTaskKeeper.cancelReasonText(info));
          hilog.warn(DOMAIN, TAG,
            'continuous task cancelled reason=%{public}d detailed=%{public}d',
            info.reason, info.detailedReason !== undefined ? info.detailedReason : -1);
        };
      BackupTaskKeeper.taskCancelListener = listener;
      backgroundTaskManager.on('continuousTaskCancel', listener);
    } catch (error) {
      BackupTaskKeeper.taskCancelListener = null;
      hilog.warn(DOMAIN, TAG, 'register cancel listener failed');
    }
  }

  /** 按取消原因选择提示文案 */
  private static cancelReasonText(info: backgroundTaskManager.ContinuousTaskCancelInfo): number {
    if (info.detailedReason ===
      backgroundTaskManager.ContinuousTaskDetailedCancelReason.SYSTEM_CANCEL_DATA_TRANSFER_NOT_UPDATE) {
      return $r('app.string.backup_background_cancelled_no_progress').id;
    }
    if (info.reason === backgroundTaskManager.ContinuousTaskCancelReason.SYSTEM_CANCEL_DATA_TRANSFER_LOW_SPEED ||
      info.detailedReason ===
      backgroundTaskManager.ContinuousTaskDetailedCancelReason.SYSTEM_CANCEL_DATA_TRANSFER_LOW_SPEED) {
      return $r('app.string.backup_background_cancelled_low_speed').id;
    }
    return $r('app.string.backup_background_cancelled').id;
  }

  /** 注册长时任务挂起/激活监听（API 20+，老系统忽略） */
  private static registerSuspendListeners(): void {
    if (BackupTaskKeeper.taskSuspendListener === null) {
      try {
        const listener: (info: backgroundTaskManager.ContinuousTaskSuspendInfo) => void =
          (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
            hilog.warn(DOMAIN, TAG, 'continuous task suspend state=%{public}d reason=%{public}d',
              info.suspendState ? 1 : 0, info.suspendReason);
            AppStorage.setOrCreate<boolean>(BACKUP_BACKGROUND_ACTIVE,
              !info.suspendState && BackupTaskKeeper.active);
            if (info.suspendState) {
              BackupTaskKeeper.reportProgress();
              BackupLabelStore.setText(BACKUP_BACKGROUND_ERROR,
                $r('app.string.backup_background_suspended').id);
            } else {
              BackupTaskKeeper.reportProgress();
              BackupLabelStore.setRaw(BACKUP_BACKGROUND_ERROR, '');
            }
          };
        BackupTaskKeeper.taskSuspendListener = listener;
        backgroundTaskManager.on('continuousTaskSuspend', listener);
      } catch (error) {
        BackupTaskKeeper.taskSuspendListener = null;
        hilog.warn(DOMAIN, TAG, 'register suspend listener failed');
      }
    }
  }

  /** 注销长时任务取消监听 */
  private static unregisterTaskCancelListener(): void {
    const listener: ((info: backgroundTaskManager.ContinuousTaskCancelInfo) => void) | null =
      BackupTaskKeeper.taskCancelListener;
    BackupTaskKeeper.taskCancelListener = null;
    if (listener !== null) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', listener);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'unregister cancel listener failed');
      }
    }
  }

  /** 注销挂起监听 */
  private static unregisterSuspendListeners(): void {
    const suspendListener: ((info: backgroundTaskManager.ContinuousTaskSuspendInfo) => void) | null =
      BackupTaskKeeper.taskSuspendListener;
    BackupTaskKeeper.taskSuspendListener = null;
    if (suspendListener !== null) {
      try {
        backgroundTaskManager.off('continuousTaskSuspend', suspendListener);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'unregister suspend listener failed');
      }
    }
  }
}
