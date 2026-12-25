/**
 * 传输会话存储：持久化分块上传会话与下载断点，用于失败后断点续传。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DownloadCheckpoint, UploadSession } from '../model/Models';

const STORE_NAME: string = 'nextcloud_harmony_store';
const UPLOAD_KEY: string = 'upload_sessions';
const DOWNLOAD_KEY: string = 'download_checkpoints';
/** 会话/断点保留时长（毫秒） */
const SESSION_TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
/** 每类最多保留条数 */
const MAX_ENTRIES: number = 200;

export class TransferStore {
  /** 串行化队列：避免并发上传/下载的读-改-写互相覆盖 */
  private static chain: Promise<void> = Promise.resolve();

  /** 将任务追加到串行队列，前序失败不影响后续任务 */
  private static serialize(task: () => Promise<void>): Promise<void> {
    const run: () => Promise<void> = async (): Promise<void> => {
      try {
        await task();
      } catch (error) {
        // 单个任务失败不阻断后续任务
      }
    };
    const next: Promise<void> = TransferStore.chain.then(run, run);
    TransferStore.chain = next;
    return next;
  }

  /** 等待此前排队的写操作全部完成 */
  private static async awaitChain(): Promise<void> {
    try {
      await TransferStore.chain;
    } catch (error) {
      // 队列内部已吸收异常
    }
  }

  /** 上传会话标识：账号 + 远端路径 + 总大小 + 本地修改时间 */
  static uploadKey(accountId: string, remotePath: string, totalSize: number,
    mtime: number): string {
    return `${accountId}|${remotePath}|${totalSize}|${mtime}`;
  }

  /** 下载断点标识：账号 + 远端路径 */
  static downloadKey(accountId: string, remotePath: string): string {
    return `${accountId}|${remotePath}`;
  }

  private static async readList(context: common.UIAbilityContext, key: string): Promise<string> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(key, '[]');
      return typeof raw === 'string' ? raw : '[]';
    } catch (error) {
      return '[]';
    }
  }

  private static async writeList(context: common.UIAbilityContext, key: string, value: string): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(key, value);
      await store.flush();
    } catch (error) {
      return;
    }
  }

  /** 清理账号的上传会话与下载断点 */
  static async clearAccount(context: common.Context, accountId: string): Promise<void> {
    if (accountId.length === 0) {
      return;
    }
    await TransferStore.serialize(async (): Promise<void> => {
      const prefix: string = `${accountId}|`;
      try {
        const store = await preferences.getPreferences(context, STORE_NAME);
        const uploadRaw = await store.get(UPLOAD_KEY, '[]');
        let sessions: UploadSession[] = [];
        try {
          sessions = typeof uploadRaw === 'string'
            ? JSON.parse(uploadRaw) as UploadSession[] : [];
        } catch (parseError) {
          sessions = [];
        }
        const keptSessions: UploadSession[] = [];
        for (let index = 0; index < sessions.length; index++) {
          if (!sessions[index].key.startsWith(prefix)) {
            keptSessions.push(sessions[index]);
          }
        }
        await store.put(UPLOAD_KEY, JSON.stringify(keptSessions));
        const downloadRaw = await store.get(DOWNLOAD_KEY, '[]');
        let items: DownloadCheckpoint[] = [];
        try {
          items = typeof downloadRaw === 'string'
            ? JSON.parse(downloadRaw) as DownloadCheckpoint[] : [];
        } catch (parseError) {
          items = [];
        }
        const keptItems: DownloadCheckpoint[] = [];
        for (let index = 0; index < items.length; index++) {
          if (!items[index].key.startsWith(prefix)) {
            keptItems.push(items[index]);
          }
        }
        await store.put(DOWNLOAD_KEY, JSON.stringify(keptItems));
        await store.flush();
      } catch (error) {
        return;
      }
    });
  }

  /** 账号 id 变化时迁移上传会话与下载断点的 key 前缀 */
  static async renameAccount(context: common.Context, previousId: string, nextId: string): Promise<void> {
    if (previousId.length === 0 || nextId.length === 0 || previousId === nextId) {
      return;
    }
    await TransferStore.serialize(async (): Promise<void> => {
      const previousPrefix: string = `${previousId}|`;
      const nextPrefix: string = `${nextId}|`;
      try {
        const store = await preferences.getPreferences(context, STORE_NAME);
        const uploadRaw = await store.get(UPLOAD_KEY, '[]');
        let sessions: UploadSession[] = [];
        try {
          sessions = typeof uploadRaw === 'string' ? JSON.parse(uploadRaw) as UploadSession[] : [];
        } catch (parseError) {
          sessions = [];
        }
        const uploadExisting = new Set<string>();
        for (let index = 0; index < sessions.length; index++) {
          if (!sessions[index].key.startsWith(previousPrefix)) {
            uploadExisting.add(sessions[index].key);
          }
        }
        let uploadChanged: boolean = false;
        const uploadKept: UploadSession[] = [];
        for (let index = 0; index < sessions.length; index++) {
          const session: UploadSession = sessions[index];
          if (!session.key.startsWith(previousPrefix)) {
            uploadKept.push(session);
            continue;
          }
          const nextKey: string = `${nextPrefix}${session.key.substring(previousPrefix.length)}`;
          // 新键已存在（补跑场景）：丢弃旧会话，避免覆盖较新的新会话
          if (uploadExisting.has(nextKey)) {
            uploadChanged = true;
            continue;
          }
          session.key = nextKey;
          uploadExisting.add(nextKey);
          uploadKept.push(session);
          uploadChanged = true;
        }
        if (uploadChanged) {
          await store.put(UPLOAD_KEY, JSON.stringify(uploadKept));
        }
        const downloadRaw = await store.get(DOWNLOAD_KEY, '[]');
        let items: DownloadCheckpoint[] = [];
        try {
          items = typeof downloadRaw === 'string' ? JSON.parse(downloadRaw) as DownloadCheckpoint[] : [];
        } catch (parseError) {
          items = [];
        }
        const downloadExisting = new Set<string>();
        for (let index = 0; index < items.length; index++) {
          if (!items[index].key.startsWith(previousPrefix)) {
            downloadExisting.add(items[index].key);
          }
        }
        let downloadChanged: boolean = false;
        const downloadKept: DownloadCheckpoint[] = [];
        for (let index = 0; index < items.length; index++) {
          const checkpoint: DownloadCheckpoint = items[index];
          if (!checkpoint.key.startsWith(previousPrefix)) {
            downloadKept.push(checkpoint);
            continue;
          }
          const nextKey: string = `${nextPrefix}${checkpoint.key.substring(previousPrefix.length)}`;
          // 新键已存在（补跑场景）：丢弃旧断点，避免覆盖较新的新断点
          if (downloadExisting.has(nextKey)) {
            downloadChanged = true;
            continue;
          }
          checkpoint.key = nextKey;
          downloadExisting.add(nextKey);
          downloadKept.push(checkpoint);
          downloadChanged = true;
        }
        if (downloadChanged) {
          await store.put(DOWNLOAD_KEY, JSON.stringify(downloadKept));
        }
        if (uploadChanged || downloadChanged) {
          await store.flush();
        }
      } catch (error) {
        return;
      }
    });
  }

  static async loadUploadSession(context: common.UIAbilityContext, key: string): Promise<UploadSession | null> {
    await TransferStore.awaitChain();
    const raw: string = await TransferStore.readList(context, UPLOAD_KEY);
    let sessions: UploadSession[] = [];
    try {
      sessions = JSON.parse(raw) as UploadSession[];
    } catch (parseError) {
      return null;
    }
    for (let i = 0; i < sessions.length; i++) {
      if (sessions[i].key === key) {
        return sessions[i];
      }
    }
    return null;
  }

  static async saveUploadSession(context: common.UIAbilityContext, session: UploadSession): Promise<void> {
    await TransferStore.serialize(async (): Promise<void> => {
      const raw: string = await TransferStore.readList(context, UPLOAD_KEY);
      let sessions: UploadSession[] = [];
      try {
        sessions = JSON.parse(raw) as UploadSession[];
      } catch (parseError) {
        sessions = [];
      }
      let replaced: boolean = false;
      for (let i = 0; i < sessions.length; i++) {
        if (sessions[i].key === session.key) {
          sessions[i] = session;
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        sessions.push(session);
      }
      const pruned: UploadSession[] = TransferStore.pruneUploads(sessions);
      await TransferStore.writeList(context, UPLOAD_KEY, JSON.stringify(pruned));
    });
  }

  /** 清理过期与超量的上传会话，避免会话无限增长 */
  private static pruneUploads(sessions: UploadSession[]): UploadSession[] {
    const now: number = Date.now();
    const kept: UploadSession[] = [];
    for (let i = 0; i < sessions.length; i++) {
      const updatedAt: number = typeof sessions[i].updatedAt === 'number'
        ? sessions[i].updatedAt : 0;
      if (now - updatedAt <= SESSION_TTL_MS) {
        kept.push(sessions[i]);
      }
    }
    if (kept.length <= MAX_ENTRIES) {
      return kept;
    }
    kept.sort((a: UploadSession, b: UploadSession): number => a.updatedAt - b.updatedAt);
    return kept.slice(kept.length - MAX_ENTRIES);
  }

  /** 清理过期与超量的下载断点 */
  private static pruneCheckpoints(items: DownloadCheckpoint[]): DownloadCheckpoint[] {
    const now: number = Date.now();
    const kept: DownloadCheckpoint[] = [];
    for (let i = 0; i < items.length; i++) {
      const updatedAt: number = typeof items[i].updatedAt === 'number'
        ? items[i].updatedAt : 0;
      if (now - updatedAt <= SESSION_TTL_MS) {
        kept.push(items[i]);
      }
    }
    if (kept.length <= MAX_ENTRIES) {
      return kept;
    }
    kept.sort((a: DownloadCheckpoint, b: DownloadCheckpoint): number => a.updatedAt - b.updatedAt);
    return kept.slice(kept.length - MAX_ENTRIES);
  }

  static async removeUploadSession(context: common.UIAbilityContext, key: string): Promise<void> {
    await TransferStore.serialize(async (): Promise<void> => {
      const raw: string = await TransferStore.readList(context, UPLOAD_KEY);
      let sessions: UploadSession[] = [];
      try {
        sessions = JSON.parse(raw) as UploadSession[];
      } catch (parseError) {
        sessions = [];
      }
      const remaining: UploadSession[] = [];
      for (let i = 0; i < sessions.length; i++) {
        if (sessions[i].key !== key) {
          remaining.push(sessions[i]);
        }
      }
      await TransferStore.writeList(context, UPLOAD_KEY, JSON.stringify(remaining));
    });
  }

  static async loadCheckpoint(context: common.UIAbilityContext, key: string): Promise<DownloadCheckpoint | null> {
    await TransferStore.awaitChain();
    const raw: string = await TransferStore.readList(context, DOWNLOAD_KEY);
    let items: DownloadCheckpoint[] = [];
    try {
      items = JSON.parse(raw) as DownloadCheckpoint[];
    } catch (parseError) {
      return null;
    }
    for (let i = 0; i < items.length; i++) {
      if (items[i].key === key) {
        return items[i];
      }
    }
    return null;
  }

  static async saveCheckpoint(context: common.UIAbilityContext, checkpoint: DownloadCheckpoint): Promise<void> {
    await TransferStore.serialize(async (): Promise<void> => {
      const raw: string = await TransferStore.readList(context, DOWNLOAD_KEY);
      let items: DownloadCheckpoint[] = [];
      try {
        items = JSON.parse(raw) as DownloadCheckpoint[];
      } catch (parseError) {
        items = [];
      }
      let replaced: boolean = false;
      for (let i = 0; i < items.length; i++) {
        if (items[i].key === checkpoint.key) {
          items[i] = checkpoint;
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        items.push(checkpoint);
      }
      const pruned: DownloadCheckpoint[] = TransferStore.pruneCheckpoints(items);
      await TransferStore.writeList(context, DOWNLOAD_KEY, JSON.stringify(pruned));
    });
  }

  static async removeCheckpoint(context: common.UIAbilityContext, key: string): Promise<void> {
    await TransferStore.serialize(async (): Promise<void> => {
      const raw: string = await TransferStore.readList(context, DOWNLOAD_KEY);
      let items: DownloadCheckpoint[] = [];
      try {
        items = JSON.parse(raw) as DownloadCheckpoint[];
      } catch (parseError) {
        items = [];
      }
      const remaining: DownloadCheckpoint[] = [];
      for (let i = 0; i < items.length; i++) {
        if (items[i].key !== key) {
          remaining.push(items[i]);
        }
      }
      await TransferStore.writeList(context, DOWNLOAD_KEY, JSON.stringify(remaining));
    });
  }
}
