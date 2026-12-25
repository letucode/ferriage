/**
 * 备份任务协调器。
 * 统一查询三种备份的运行状态，并在账号切换/退出/移除前暂停全部备份、
 * 等待服务真正退出，避免 running 标志残留与备份数据写回竞态。
 */

import { PhotoBackupKeys, PhotoBackupService } from '../service/PhotoBackupService';
import { FileBackupKeys, FileBackupService } from '../service/FileBackupService';
import { ContactBackupKeys, ContactBackupService } from '../service/ContactBackupService';
import { BACKUP_BACKGROUND_ERROR } from '../service/BackupTaskKeeper';
import { BackupLabelStore } from '../service/BackupLabelStore';

/** 正在运行的备份任务摘要 */
export class BackupRunningInfo {
  /** 类型标识：photo / contact / file */
  kind: string = '';
  /** 运行中备份的账号 id */
  accountId: string = '';
  /** 运行中备份的账号显示名 */
  accountName: string = '';
  /** 已处理数量 */
  done: number = 0;
  /** 总数 */
  total: number = 0;
}

/** 备份协调器 */
export class BackupCoordinator {
  /** 收集当前正在运行的备份任务 */
  static runningInfos(): BackupRunningInfo[] {
    const result: BackupRunningInfo[] = [];
    if (PhotoBackupService.isRunning()) {
      const info: BackupRunningInfo = new BackupRunningInfo();
      info.kind = 'photo';
      info.accountId = PhotoBackupService.runningAccount();
      info.accountName = AppStorage.get<string>(PhotoBackupKeys.ACCOUNT_NAME) ?? '';
      const done: number = AppStorage.get<number>(PhotoBackupKeys.DONE) ?? 0;
      info.done = done;
      info.total = AppStorage.get<number>(PhotoBackupKeys.TOTAL) ?? 0;
      result.push(info);
    }
    if (ContactBackupService.isRunning()) {
      const info: BackupRunningInfo = new BackupRunningInfo();
      info.kind = 'contact';
      info.accountId = ContactBackupService.runningAccount();
      info.accountName = AppStorage.get<string>(ContactBackupKeys.ACCOUNT_NAME) ?? '';
      info.done = AppStorage.get<number>(ContactBackupKeys.COUNT) ?? 0;
      // 联系人无逐项进度，total 置 0 表示进行中而非“已完成 N/N”
      info.total = 0;
      result.push(info);
    }
    if (FileBackupService.isRunning()) {
      const info: BackupRunningInfo = new BackupRunningInfo();
      info.kind = 'file';
      info.accountId = FileBackupService.runningAccount();
      info.accountName = AppStorage.get<string>(FileBackupKeys.ACCOUNT_NAME) ?? '';
      info.done = AppStorage.get<number>(FileBackupKeys.PROCESSED) ?? 0;
      info.total = AppStorage.get<number>(FileBackupKeys.TOTAL) ?? 0;
      result.push(info);
    }
    return result;
  }

  /** 是否有备份正在运行 */
  static isAnyRunning(): boolean {
    return PhotoBackupService.isRunning() || ContactBackupService.isRunning() ||
      FileBackupService.isRunning();
  }

  /** 运行中备份的账号显示名（多个时取第一个非空名称） */
  static runningAccountName(): string {
    const infos: BackupRunningInfo[] = BackupCoordinator.runningInfos();
    for (let index = 0; index < infos.length; index++) {
      if (infos[index].accountName.length > 0) {
        return infos[index].accountName;
      }
    }
    return '';
  }

  /** 清除跨账号可见的瞬时错误与停止标记，避免新账号备份页显示旧账号错误 */
  static clearTransient(resetStopping: boolean = true): void {
    AppStorage.setOrCreate<string>(PhotoBackupKeys.ERROR, '');
    AppStorage.setOrCreate<string>(FileBackupKeys.ERROR, '');
    AppStorage.setOrCreate<string>(ContactBackupKeys.ERROR, '');
    BackupLabelStore.setRaw(BACKUP_BACKGROUND_ERROR, '');
    if (!resetStopping) {
      return;
    }
    AppStorage.setOrCreate<boolean>(PhotoBackupKeys.STOPPING, false);
    AppStorage.setOrCreate<boolean>(FileBackupKeys.STOPPING, false);
    AppStorage.setOrCreate<boolean>(ContactBackupKeys.STOPPING, false);
  }

  /**
   * 仅暂停指定账号的备份并等待其退出；其他账号的备份不受影响。
   * 返回 true 表示该账号的备份已全部退出；false 表示等待超时。
   */
  static async stopAccountAndWait(accountId: string, timeoutMs: number = 10000): Promise<boolean> {
    const waits: Promise<void>[] = [];
    if (PhotoBackupService.isRunning() && PhotoBackupService.runningAccount() === accountId) {
      PhotoBackupService.cancel();
      waits.push(PhotoBackupService.whenIdle());
    }
    if (ContactBackupService.isRunning() && ContactBackupService.runningAccount() === accountId) {
      ContactBackupService.cancel();
      waits.push(ContactBackupService.whenIdle());
    }
    if (FileBackupService.isRunning() && FileBackupService.runningAccount() === accountId) {
      FileBackupService.cancel();
      waits.push(FileBackupService.whenIdle());
    }
    if (waits.length === 0) {
      return true;
    }
    const settled: Promise<boolean> = Promise.all(waits)
      .then((): boolean => true)
      .catch((): boolean => true);
    let timer: number = -1;
    const timeout: Promise<boolean> = new Promise<boolean>((resolve: (value: boolean) => void): void => {
      timer = setTimeout((): void => {
        resolve(false);
      }, timeoutMs);
    });
    const finished: boolean = await Promise.race([settled, timeout]);
    if (timer >= 0) {
      clearTimeout(timer);
    }
    return finished;
  }

}
