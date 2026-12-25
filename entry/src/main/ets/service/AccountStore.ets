/**
 * 账号与本地偏好持久化服务。
 * 使用 @ohos.data.preferences 保存多账号列表、当前账号 id 与底部 Tab 显示配置。
 * 旧版单账号数据（account_profile）在首次读取时自动迁移为账号列表第一项。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { CloudAccount, createEmptyAccount } from '../model/Models';
import { MediaScope } from '../model/MediaScope';
import { MetadataRepository } from './MetadataRepository';
import { AccountCredentialStore, CredentialResult } from './AccountCredentialStore';
import { AccountDataMigration } from './AccountDataMigration';
import { normalizeServer } from './LoginService';

/** 偏好文件名（账号、设置、传输检查点共用） */
export const PREFERENCES_STORE: string = 'nextcloud_harmony_store';
const STORE_NAME: string = PREFERENCES_STORE;
/** 账号列表键（JSON 数组） */
const ACCOUNTS_KEY: string = 'accounts_list';
/** 当前账号 id 键（空串表示游客态） */
const CURRENT_KEY: string = 'current_account_id';
/** 旧版单账号键，仅用于迁移 */
const LEGACY_ACCOUNT_KEY: string = 'account_profile';
/** 底部 Tab 可见性键（历史账号级/全局迁移用） */
const TABS_KEY: string = 'visible_tabs';
/** 应用级页签可见性键（跟随应用设置，不再跟随账号） */
const APP_TABS_KEY: string = 'app_visible_tabs';
/** 默认显示的页签：文件、收藏、媒体 */
const DEFAULT_TABS: string = '0,1,2';
/** 账号数据结构版本 */
const ACCOUNT_SCHEMA_KEY: string = 'account_schema_version';
const ACCOUNT_SCHEMA_VERSION: string = '3';
/** 上次成功账号列表备份 */
const ACCOUNTS_BACKUP_KEY: string = 'accounts_list_backup';
/** 用户主动清空账号列表的标记（'1' 表示合法空列表，避免被备份恢复误还原） */
const ACCOUNTS_CLEARED_KEY: string = 'accounts_cleared';
/** 待补跑的账号 id 迁移标记（JSON：previous/next），保证迁移可续跑 */
const PENDING_MIGRATION_KEY: string = 'pending_account_migration';

/** 待补跑的迁移标记结构 */
interface PendingMigrationRaw {
  previous?: string;
  next?: string;
}

/** 账号快照：全部账号与当前账号 id */
export class AccountSnapshot {
  /** 已保存的账号列表 */
  accounts: CloudAccount[] = [];
  /** 当前账号 id，空串表示游客态 */
  currentId: string = '';
}

/** 账号偏好变更回调（用于同步内存中的账号列表） */
export type AccountMutationListener = (id: string, account: CloudAccount) => void;

/** 账号存储服务 */
export class AccountStore {
  /** 串行写队列，避免 loadAll → persist 交叉覆盖 */
  private static writeQueue: Promise<void> = Promise.resolve();
  /** 正在执行的补跑迁移（用于并发去重） */
  private static migrationInFlight: Promise<void> | null = null;
  /** 账号偏好落盘后的内存同步回调 */
  private static mutationListener: AccountMutationListener | null = null;

  /** 注册偏好变更回调；传 null 取消 */
  static setMutationListener(listener: AccountMutationListener | null): void {
    AccountStore.mutationListener = listener;
  }

  /** 通知外部账号偏好已更新（深拷贝，避免共享可变对象） */
  private static notifyMutation(target: CloudAccount): void {
    const listener: AccountMutationListener | null = AccountStore.mutationListener;
    if (listener === null) {
      return;
    }
    try {
      const copy: CloudAccount | null = AccountStore.normalize(
        JSON.parse(JSON.stringify(target)) as CloudAccount);
      if (copy !== null) {
        listener(AccountStore.accountId(copy), copy);
      }
    } catch (error) {
      // 通知失败不影响落盘结果
    }
  }

  /** 将写操作串行化 */
  private static enqueue<T>(task: () => Promise<T>): Promise<T> {
    const next: Promise<T> = AccountStore.writeQueue.then(task, task);
    AccountStore.writeQueue = next.then((): void => {}, (): void => {});
    return next;
  }

  /** 等待当前写队列中的任务落盘完成（用于读取磁盘前避免读到未写入的数据） */
  static whenIdle(): Promise<void> {
    return AccountStore.writeQueue;
  }

  /** 复制账号偏好字段（鉴权与资料字段由调用方单独设置） */
  private static copyPreferences(target: CloudAccount, source: CloudAccount): void {
    target.mediaPath = source.mediaPath;
    target.mediaPaths = MediaScope.normalize(source.mediaPaths);
    target.mediaOwnerOnly = source.mediaOwnerOnly;
    target.mediaColumns = source.mediaColumns;
    target.mediaLayout = source.mediaLayout;
    target.mediaSort = source.mediaSort;
    target.mediaAscending = source.mediaAscending;
    target.favoriteLayout = source.favoriteLayout;
    target.favoriteSort = source.favoriteSort;
    target.favoriteAscending = source.favoriteAscending;
    target.favoriteDirectoryOnTop = source.favoriteDirectoryOnTop;
    target.favoriteHiddenFiles = source.favoriteHiddenFiles;
    target.fileScope = source.fileScope;
    target.filePathRoots = MediaScope.normalize(source.filePathRoots);
    target.favoritePathRoots = MediaScope.normalize(source.favoritePathRoots);
    target.favoriteOwnerScope = source.favoriteOwnerScope;
    target.sharesWithMe = source.sharesWithMe;
    target.visibleTabs = source.visibleTabs;
    target.fileLayout = source.fileLayout;
    target.fileSort = source.fileSort;
    target.fileAscending = source.fileAscending;
    target.fileDirectoryOnTop = source.fileDirectoryOnTop;
    target.fileFavoriteOnTop = source.fileFavoriteOnTop;
    target.fileHiddenFiles = source.fileHiddenFiles;
    target.fileColumns = source.fileColumns;
    target.albumLayout = source.albumLayout;
    target.albumSort = source.albumSort;
    target.albumAscending = source.albumAscending;
    target.albumPhotoSort = source.albumPhotoSort;
    target.albumPhotoAscending = source.albumPhotoAscending;
    target.albumPhotoLayout = source.albumPhotoLayout;
  }

  /** 在写队列内更新指定账号的偏好 */
  private static async mutateAccount(context: common.Context, account: CloudAccount,
    mutate: (target: CloudAccount) => void): Promise<void> {
    await AccountStore.enqueue(async (): Promise<void> => {
      try {
        const snapshot: AccountSnapshot = await AccountStore.loadStrict(context, true);
        const id: string = AccountStore.accountId(account);
        for (let index = 0; index < snapshot.accounts.length; index++) {
          if (AccountStore.accountId(snapshot.accounts[index]) === id) {
            mutate(snapshot.accounts[index]);
            await AccountStore.persist(context, snapshot.accounts, snapshot.currentId);
            AccountStore.notifyMutation(snapshot.accounts[index]);
            return;
          }
        }
      } catch (error) {
        return;
      }
    });
  }

  /** 账号唯一标识：服务器地址 + 用户 id（同服务器多用户可区分） */
  static accountId(account: CloudAccount): string {
    const user: string = account.userId !== '' ? account.userId : account.loginName;
    return `${account.serverUrl}|${user}`;
  }

  /** 从 JSON 文本解析账号列表，过滤无效项 */
  private static parseList(raw: string): CloudAccount[] {
    const result: CloudAccount[] = [];
    try {
      const parsed = JSON.parse(raw) as CloudAccount[];
      if (!Array.isArray(parsed)) {
        return result;
      }
      for (let i = 0; i < parsed.length; i++) {
        const account = AccountStore.normalize(parsed[i]);
        if (account !== null) {
          result.push(account);
        }
      }
    } catch (error) {
      return result;
    }
    return result;
  }

  /** 校验并补全单个账号对象，无效时返回 null */
  private static normalize(parsed: CloudAccount): CloudAccount | null {
    if (parsed === null || parsed === undefined) {
      return null;
    }
    if (parsed.serverUrl === undefined || parsed.serverUrl.length === 0) {
      return null;
    }
    const account: CloudAccount = createEmptyAccount();
    // 统一为规范形态（去尾斜杠/index.php、补全协议、host 小写），与登录一致，
    // 避免同一服务器因写法差异被识别为不同账号（备份历史随之分裂）
    account.serverUrl = normalizeServer(parsed.serverUrl);
    account.loginName = parsed.loginName ?? '';
    account.appPassword = parsed.appPassword ?? '';
    account.userId = parsed.userId !== undefined && parsed.userId.length > 0 ? parsed.userId : parsed.loginName;
    account.displayName = parsed.displayName !== undefined && parsed.displayName.length > 0
      ? parsed.displayName : parsed.loginName;
    account.quotaUsed = parsed.quotaUsed ?? 0;
    account.quotaTotal = parsed.quotaTotal ?? 0;
    account.quotaFree = parsed.quotaFree ?? 0;
    account.mediaPath = parsed.mediaPath ?? '';
    if (parsed.mediaPaths !== undefined && parsed.mediaPaths !== null) {
      account.mediaPaths = MediaScope.normalize(parsed.mediaPaths);
    } else if (account.mediaPath.trim().length > 0) {
      account.mediaPaths = MediaScope.normalize([account.mediaPath]);
    }
    account.mediaPath = account.mediaPaths.length === 1 ? account.mediaPaths[0] : '';
    account.mediaOwnerOnly = parsed.mediaOwnerOnly ?? false;
    account.mediaColumns = parsed.mediaColumns ?? 0;
    account.mediaLayout = parsed.mediaLayout ?? 'ratio';
    account.mediaSort = parsed.mediaSort ?? 'shot';
    account.mediaAscending = parsed.mediaAscending ?? false;
    account.favoriteLayout = parsed.favoriteLayout ?? 'list';
    account.favoriteSort = parsed.favoriteSort ?? 'name';
    account.favoriteAscending = parsed.favoriteAscending ?? true;
    account.favoriteDirectoryOnTop = parsed.favoriteDirectoryOnTop ?? true;
    account.favoriteHiddenFiles = parsed.favoriteHiddenFiles ?? false;
    account.fileScope = parsed.fileScope === 'personal' ? 'personal' : 'all';
    account.filePathRoots = MediaScope.normalize(parsed.filePathRoots ?? []);
    account.favoritePathRoots = MediaScope.normalize(parsed.favoritePathRoots ?? []);
    account.favoriteOwnerScope = parsed.favoriteOwnerScope === 'personal' ? 'personal' : 'all';
    account.sharesWithMe = parsed.sharesWithMe ?? false;
    account.visibleTabs = parsed.visibleTabs ?? '';
    account.fileLayout = parsed.fileLayout ?? 'list';
    account.fileSort = parsed.fileSort ?? 'name';
    account.fileAscending = parsed.fileAscending ?? true;
    account.fileDirectoryOnTop = parsed.fileDirectoryOnTop ?? true;
    account.fileFavoriteOnTop = parsed.fileFavoriteOnTop ?? false;
    account.fileHiddenFiles = parsed.fileHiddenFiles ?? false;
    account.fileColumns = parsed.fileColumns ?? 0;
    account.albumLayout = parsed.albumLayout ?? 'grid';
    account.albumSort = parsed.albumSort ?? 'name';
    account.albumAscending = parsed.albumAscending ?? true;
    account.albumPhotoSort = parsed.albumPhotoSort ?? 'date';
    account.albumPhotoAscending = parsed.albumPhotoAscending ?? false;
    account.albumPhotoLayout = parsed.albumPhotoLayout ?? 'waterfall';
    account.needsReauth = parsed.needsReauth ?? false;
    account.loggedIn = true;
    return account;
  }

  /** 在列表中查找账号 */
  static findById(accounts: CloudAccount[], id: string): CloudAccount | null {
    for (let i = 0; i < accounts.length; i++) {
      if (AccountStore.accountId(accounts[i]) === id) {
        return accounts[i];
      }
    }
    return null;
  }

  /** 写入账号列表与当前账号 id；appPassword 只写安全存储 */
  private static async persist(context: common.Context, accounts: CloudAccount[],
    currentId: string, persistSecrets: boolean = false,
    allowEmptyAccounts: boolean = false): Promise<void> {
    // 防止读取异常时把空/部分列表误写回，导致已有账号被清空；仅合法删除最后一个账号时允许为空
    if (accounts.length === 0 && !allowEmptyAccounts) {
      throw new Error('Refusing to persist empty account list');
    }
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const previousRaw = await store.get(ACCOUNTS_KEY, '');
      if (typeof previousRaw === 'string' && previousRaw.length > 0) {
        const previousAccounts: CloudAccount[] = AccountStore.parseList(previousRaw);
        if (previousAccounts.length > 0) {
          for (let index = 0; index < previousAccounts.length; index++) {
            previousAccounts[index].appPassword = '';
          }
          await store.put(ACCOUNTS_BACKUP_KEY, JSON.stringify(previousAccounts));
        }
      }
      if (persistSecrets) {
        for (let index = 0; index < accounts.length; index++) {
          const account: CloudAccount = accounts[index];
          if (account.appPassword.length === 0) {
            continue;
          }
          const saved: boolean = AccountCredentialStore.save(
            AccountStore.accountId(account), account.appPassword);
          if (!saved) {
            throw new Error('Failed to save credentials');
          }
        }
      }
      const safeAccounts: CloudAccount[] =
        JSON.parse(JSON.stringify(accounts)) as CloudAccount[];
      for (let index = 0; index < safeAccounts.length; index++) {
        safeAccounts[index].appPassword = '';
      }
      await store.put(ACCOUNTS_KEY, JSON.stringify(safeAccounts));
      await store.put(CURRENT_KEY, currentId);
      await store.put(ACCOUNT_SCHEMA_KEY, ACCOUNT_SCHEMA_VERSION);
      // 记录本次是否为用户主动清空，供下次读取区分"合法空列表"与"异常空列表"
      await store.put(ACCOUNTS_CLEARED_KEY, accounts.length === 0 ? '1' : '0');
      await store.flush();
    } catch (error) {
      const message: string = error instanceof Error ? error.message : 'Failed to save account';
      throw new Error(message);
    }
  }

  /**
   * 读取全部账号与当前账号 id（含旧版单账号迁移与凭据迁移）。
   * 读取失败时抛出异常，供读-改-写调用方中止，避免把空快照误写回而清空账号。
   */
  static async loadStrict(context: common.Context,
    alreadyQueued: boolean = false): Promise<AccountSnapshot> {
    const snapshot: AccountSnapshot = new AccountSnapshot();
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const listRaw = await store.get(ACCOUNTS_KEY, '');
      const listText: string = typeof listRaw === 'string' ? listRaw : '';
      const hasPrimary: boolean = listText.length > 0;
      const clearedRawValue = await store.get(ACCOUNTS_CLEARED_KEY, '');
      const clearedRaw: string = typeof clearedRawValue === 'string' ? clearedRawValue : '';
      // '[]' 仅在"未被标记为误空"时视为合法空列表：
      // cleared='1' 表示用户主动清空 → 合法；cleared='0' 表示新版本写入却为空 → 疑似异常，允许备份恢复；
      // 缺省键（旧版本数据）沿用原行为，避免升级后误恢复已删除账号。
      const validEmpty: boolean = hasPrimary && listText.trim() === '[]' && clearedRaw !== '0';
      let parsedAccounts: CloudAccount[] = [];
      let needsPersist: boolean = false;
      if (hasPrimary) {
        parsedAccounts = AccountStore.parseList(listText);
      }
      if (parsedAccounts.length === 0 && !validEmpty) {
        const backupRaw = await store.get(ACCOUNTS_BACKUP_KEY, '');
        if (typeof backupRaw === 'string' && backupRaw.length > 0) {
          parsedAccounts = AccountStore.parseList(backupRaw);
          needsPersist = parsedAccounts.length > 0;
        }
      }
      if (parsedAccounts.length === 0 && !hasPrimary) {
        const legacyRaw = await store.get(LEGACY_ACCOUNT_KEY, '');
        if (typeof legacyRaw === 'string' && legacyRaw.length > 0) {
          try {
            const migratedLegacy: CloudAccount | null =
              AccountStore.normalize(JSON.parse(legacyRaw) as CloudAccount);
            if (migratedLegacy !== null) {
              parsedAccounts.push(migratedLegacy);
              needsPersist = true;
            }
          } catch (parseError) {
            parsedAccounts = [];
          }
        }
      }
      const seen: Set<string> = new Set<string>();
      let hasPlaintextSecret: boolean = false;
      for (let index = 0; index < parsedAccounts.length; index++) {
        const account: CloudAccount = parsedAccounts[index];
        const id: string = AccountStore.accountId(account);
        if (seen.has(id)) {
          needsPersist = true;
          continue;
        }
        seen.add(id);
        if (account.appPassword.length > 0) {
          hasPlaintextSecret = true;
          if (!AccountCredentialStore.save(id, account.appPassword)) {
            if (!account.needsReauth) {
              needsPersist = true;
            }
            account.needsReauth = true;
          }
        } else {
          const credential: CredentialResult = AccountCredentialStore.load(id);
          if (credential.status === 'ok') {
            account.appPassword = credential.secret;
          } else if (credential.status === 'missing') {
            if (!account.needsReauth) {
              needsPersist = true;
            }
            account.needsReauth = true;
          }
          // error：查询失败可能只是瞬时不可用，保留原有 needsReauth 状态且不写回，下次启动重试
        }
        snapshot.accounts.push(account);
      }
      const currentRaw = await store.get(CURRENT_KEY, '');
      snapshot.currentId = typeof currentRaw === 'string' ? currentRaw : '';
      if (snapshot.currentId !== '' &&
        AccountStore.findById(snapshot.accounts, snapshot.currentId) === null) {
        snapshot.currentId = '';
        needsPersist = true;
      }
      const schemaRaw = await store.get(ACCOUNT_SCHEMA_KEY, '');
      const schema: string = typeof schemaRaw === 'string' ? schemaRaw : '';
      if (schema !== ACCOUNT_SCHEMA_VERSION) {
        const legacyTabsRaw = await store.get(TABS_KEY, '');
        const legacyTabs: string = typeof legacyTabsRaw === 'string' && legacyTabsRaw.length > 0
          ? AccountStore.ensureFileTab(legacyTabsRaw) : DEFAULT_TABS;
        for (let index = 0; index < snapshot.accounts.length; index++) {
          if (snapshot.accounts[index].visibleTabs.length === 0) {
            snapshot.accounts[index].visibleTabs = legacyTabs;
          }
        }
        needsPersist = true;
      }
      if (hasPlaintextSecret) {
        needsPersist = true;
      }
      if (needsPersist) {
        // 此处已完成读取与迁移校验，空列表可信（如合法清空），允许写入。
        // 已在写队列中（upsert/remove 等）则直接写；否则入队串行化，避免与写队列并发覆盖账号列表。
        if (alreadyQueued) {
          await AccountStore.persist(context, snapshot.accounts, snapshot.currentId, false,
            snapshot.accounts.length === 0);
        } else {
          // 队列内重新读取，基于最新磁盘状态判定并落盘，避免用陈旧快照覆盖并发写入
          await AccountStore.enqueue(async (): Promise<void> => {
            await AccountStore.loadStrict(context, true);
          });
        }
        if (typeof listRaw === 'string' && listRaw.length > 0) {
          await store.delete(LEGACY_ACCOUNT_KEY);
          await store.flush();
        }
      }
      return snapshot;
    } catch (error) {
      // 读取失败直接抛出，调用方据此中止读-改-写，避免误写空列表
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('Failed to load accounts');
    }
  }

  /** 读取全部账号与当前账号 id；读取失败返回空快照（只读场景，禁止据此落盘） */
  static async loadAll(context: common.Context): Promise<AccountSnapshot> {
    try {
      return await AccountStore.loadStrict(context);
    } catch (error) {
      return new AccountSnapshot();
    }
  }

  /** 写入待补跑的账号 id 迁移标记 */
  private static async setPendingMigration(context: common.Context, previousId: string,
    nextId: string): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const marker: PendingMigrationRaw = { previous: previousId, next: nextId };
      await store.put(PENDING_MIGRATION_KEY, JSON.stringify(marker));
      await store.flush();
    } catch (error) {
      // 标记写入失败不阻塞登录；迁移仍会同步尝试一次
    }
  }

  /** 清除待补跑的迁移标记 */
  private static async clearPendingMigration(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.delete(PENDING_MIGRATION_KEY);
      await store.flush();
    } catch (error) {
      // 忽略
    }
  }

  /** 启动/前台补跑未完成的账号 id 迁移（幂等，带并发去重） */
  static resumePendingMigration(context: common.Context): Promise<void> {
    if (AccountStore.migrationInFlight !== null) {
      return AccountStore.migrationInFlight;
    }
    const task: Promise<void> = AccountStore.doResumePendingMigration(context)
      .finally((): void => {
        AccountStore.migrationInFlight = null;
      });
    AccountStore.migrationInFlight = task;
    return task;
  }

  /** 实际补跑逻辑 */
  private static async doResumePendingMigration(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(PENDING_MIGRATION_KEY, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return;
      }
      let marker: PendingMigrationRaw | null = null;
      try {
        marker = JSON.parse(raw) as PendingMigrationRaw;
      } catch (parseError) {
        await AccountStore.clearPendingMigration(context);
        return;
      }
      if (marker === null || marker.previous === undefined || marker.next === undefined) {
        await AccountStore.clearPendingMigration(context);
        return;
      }
      const previousId: string = marker.previous;
      const nextId: string = marker.next;
      if (previousId.length === 0 || nextId.length === 0 || previousId === nextId) {
        await AccountStore.clearPendingMigration(context);
        return;
      }
      await AccountDataMigration.migrate(context, previousId, nextId);
      await AccountStore.clearPendingMigration(context);
    } catch (error) {
      // 补跑失败保留标记，下次再试
    }
  }

  /** 新增或更新账号，返回账号 id */
  static async upsert(context: common.Context, account: CloudAccount): Promise<string> {
    return await AccountStore.enqueue(async (): Promise<string> => {
      try {
        const snapshot: AccountSnapshot = await AccountStore.loadStrict(context, true);
        const userId: string = account.userId !== '' ? account.userId : account.loginName;
        const wantedId: string = AccountStore.accountId(account);
        let index: number = -1;
        for (let i = 0; i < snapshot.accounts.length; i++) {
          if (AccountStore.accountId(snapshot.accounts[i]) === wantedId) {
            index = i;
            break;
          }
        }
        let previousId: string = '';
        if (index < 0) {
          for (let i = 0; i < snapshot.accounts.length; i++) {
            const candidate: CloudAccount = snapshot.accounts[i];
            const candidateUser: string = candidate.userId !== '' ? candidate.userId : candidate.loginName;
            if (candidate.serverUrl === account.serverUrl &&
              (candidate.loginName === account.loginName || candidateUser === userId)) {
              index = i;
              previousId = AccountStore.accountId(candidate);
              break;
            }
          }
        }
        let saved: CloudAccount;
        if (index >= 0) {
          saved = snapshot.accounts[index];
          previousId = AccountStore.accountId(saved);
        } else {
          saved = createEmptyAccount();
          AccountStore.copyPreferences(saved, account);
        }
        saved.serverUrl = account.serverUrl;
        saved.loginName = account.loginName;
        saved.appPassword = account.appPassword;
        saved.userId = userId;
        saved.displayName = account.displayName !== '' ? account.displayName : account.loginName;
        saved.quotaUsed = account.quotaUsed;
        saved.quotaTotal = account.quotaTotal;
        saved.quotaFree = account.quotaFree;
        if (saved.mediaPaths.length === 0 && account.mediaPath.trim().length > 0) {
          saved.mediaPaths = MediaScope.normalize([account.mediaPath]);
        }
        saved.mediaPath = saved.mediaPaths.length === 1 ? saved.mediaPaths[0] : '';
        saved.loggedIn = true;
        saved.needsReauth = false;
        if (index >= 0) {
          snapshot.accounts[index] = saved;
        } else {
          snapshot.accounts.push(saved);
        }
        const nextId: string = AccountStore.accountId(saved);
        let currentId: string = snapshot.currentId;
        if (previousId !== '' && currentId === previousId) {
          currentId = nextId;
        }
        // 只写本次登录账号的凭据，避免重写全部账号的安全存储
        if (account.appPassword.length > 0 && !AccountCredentialStore.save(nextId, account.appPassword)) {
          throw new Error('Failed to save credentials');
        }
        await AccountStore.persist(context, snapshot.accounts, currentId);
        // account id 变化（如 userId 由登录名变为服务端真实 id）时迁移旧 id 下的本地数据，再清理旧凭据
        if (previousId !== '' && previousId !== nextId) {
          // 先写标记，保证迁移中途被杀后可在下次启动/前台补跑
          await AccountStore.setPendingMigration(context, previousId, nextId);
          try {
            await AccountDataMigration.migrate(context, previousId, nextId);
            await AccountStore.clearPendingMigration(context);
          } catch (migrateError) {
            // 保留标记，下次补跑
          }
          AccountCredentialStore.remove(previousId);
        }
        return nextId;
      } catch (error) {
        const message: string = error instanceof Error ? error.message : 'Failed to save account';
        throw new Error(message);
      }
    });
  }

  /** 更新账号配额等字段（不改变当前账号） */
  static async update(context: common.Context, account: CloudAccount): Promise<void> {
    await AccountStore.enqueue(async (): Promise<void> => {
      try {
        const snapshot: AccountSnapshot = await AccountStore.loadStrict(context, true);
        const id: string = AccountStore.accountId(account);
        for (let i = 0; i < snapshot.accounts.length; i++) {
          if (AccountStore.accountId(snapshot.accounts[i]) === id) {
            snapshot.accounts[i].displayName = account.displayName;
            snapshot.accounts[i].quotaUsed = account.quotaUsed;
            snapshot.accounts[i].quotaTotal = account.quotaTotal;
            snapshot.accounts[i].quotaFree = account.quotaFree;
            await AccountStore.persist(context, snapshot.accounts, snapshot.currentId);
            AccountStore.notifyMutation(snapshot.accounts[i]);
            return;
          }
        }
      } catch (error) {
        return;
      }
    });
  }

  /** 标记账号需要重新登录 */
  static async markNeedsReauth(context: common.Context, account: CloudAccount): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.needsReauth = true;
    });
  }

  /** 清除账号需要重新登录标记 */
  static async clearNeedsReauth(context: common.Context, account: CloudAccount): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.needsReauth = false;
    });
  }

  /** 保存账号的媒体根目录（空串表示整个账号） */
  static async saveMediaPath(context: common.Context, account: CloudAccount, mediaPath: string): Promise<void> {
    const paths: string[] = mediaPath.trim().length > 0 ? MediaScope.normalize([mediaPath]) : [];
    await AccountStore.saveMediaPaths(context, account, paths);
  }

  /** 保存账号的媒体范围文件夹列表（空数组表示整个账号） */
  static async saveMediaPaths(context: common.Context, account: CloudAccount,
    mediaPaths: string[]): Promise<void> {
    const normalized: string[] = MediaScope.normalize(mediaPaths);
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.mediaPaths = normalized;
      target.mediaPath = normalized.length === 1 ? normalized[0] : '';
    });
  }

  /** 保存媒体范围是否仅个人文件 */
  static async saveMediaOwnerOnly(context: common.Context, account: CloudAccount,
    ownerOnly: boolean): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.mediaOwnerOnly = ownerOnly;
    });
  }

  /** 保存账号的媒体网格列数 */
  static async saveMediaColumns(context: common.Context, account: CloudAccount, columns: number): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.mediaColumns = columns;
    });
  }

  /** 保存账号的媒体布局模式 */
  static async saveMediaLayout(context: common.Context, account: CloudAccount, layout: string): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.mediaLayout = layout;
    });
  }

  /** 保存账号的媒体排序偏好 */
  static async saveMediaSort(context: common.Context, account: CloudAccount,
    sort: string, ascending: boolean): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.mediaSort = sort;
      target.mediaAscending = ascending;
    });
  }

  /** 保存收藏页布局与排序偏好 */
  static async saveFavoritePreferences(context: common.Context, account: CloudAccount,
    layout: string, sort: string, ascending: boolean, directoryOnTop: boolean,
    hiddenFiles: boolean): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.favoriteLayout = layout;
      target.favoriteSort = sort;
      target.favoriteAscending = ascending;
      target.favoriteDirectoryOnTop = directoryOnTop;
      target.favoriteHiddenFiles = hiddenFiles;
    });
  }

  /** 保存文件页布局、排序与显示偏好 */
  static async saveFilesPreferences(context: common.Context, account: CloudAccount,
    layout: string, sort: string, ascending: boolean, directoryOnTop: boolean,
    favoriteOnTop: boolean, hiddenFiles: boolean, columns: number): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.fileLayout = layout;
      target.fileSort = sort;
      target.fileAscending = ascending;
      target.fileDirectoryOnTop = directoryOnTop;
      target.fileFavoriteOnTop = favoriteOnTop;
      target.fileHiddenFiles = hiddenFiles;
      target.fileColumns = columns;
    });
  }

  /** 保存文件页根范围（all / personal） */
  static async saveFileScope(context: common.Context, account: CloudAccount,
    scope: string): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.fileScope = scope === 'personal' ? 'personal' : 'all';
    });
  }

  /** 保存文件页目录范围 */
  static async saveFilePathRoots(context: common.Context, account: CloudAccount,
    paths: string[]): Promise<void> {
    const normalized: string[] = MediaScope.normalize(paths);
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.filePathRoots = normalized;
    });
  }

  /** 保存收藏页目录范围 */
  static async saveFavoritePathRoots(context: common.Context, account: CloudAccount,
    paths: string[]): Promise<void> {
    const normalized: string[] = MediaScope.normalize(paths);
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.favoritePathRoots = normalized;
    });
  }

  /** 保存收藏页粗粒度 owner 范围（all / personal） */
  static async saveFavoriteOwnerScope(context: common.Context, account: CloudAccount,
    scope: string): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.favoriteOwnerScope = scope === 'personal' ? 'personal' : 'all';
    });
  }

  /** 保存共享页范围（我共享的 / 与我共享） */
  static async saveSharesWithMe(context: common.Context, account: CloudAccount,
    sharedWithMe: boolean): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.sharesWithMe = sharedWithMe;
    });
  }

  /** 保存相册页布局与排序偏好 */
  static async saveAlbumPreferences(context: common.Context, account: CloudAccount,
    layout: string, sort: string, ascending: boolean, photoSort: string,
    photoAscending: boolean, photoLayout: string): Promise<void> {
    await AccountStore.mutateAccount(context, account, (target: CloudAccount): void => {
      target.albumLayout = layout;
      target.albumSort = sort;
      target.albumAscending = ascending;
      target.albumPhotoSort = photoSort;
      target.albumPhotoAscending = photoAscending;
      target.albumPhotoLayout = photoLayout;
    });
  }

  /** 设置当前账号；传空串表示退出到游客态 */
  static async setCurrent(context: common.Context, id: string): Promise<void> {
    await AccountStore.enqueue(async (): Promise<void> => {
      try {
        const snapshot: AccountSnapshot = await AccountStore.loadStrict(context, true);
        const validId: string = id !== '' && AccountStore.findById(snapshot.accounts, id) !== null ? id : '';
        await AccountStore.persist(context, snapshot.accounts, validId, false,
          snapshot.accounts.length === 0);
      } catch (error) {
        return;
      }
    });
  }

  /** 快速写当前账号 id：只更新一个键，不读取账号列表、不解密凭据 */
  static async setCurrentFast(context: common.Context, id: string): Promise<boolean> {
    return await AccountStore.enqueue(async (): Promise<boolean> => {
      try {
        const store = await preferences.getPreferences(context, STORE_NAME);
        await store.put(CURRENT_KEY, id);
        await store.flush();
        return true;
      } catch (error) {
        return false;
      }
    });
  }

  /** 从列表移除账号；若移除的是当前账号则清空当前 id。返回是否成功落盘 */
  static async remove(context: common.Context, id: string): Promise<boolean> {
    return await AccountStore.enqueue(async (): Promise<boolean> => {
      try {
        const snapshot: AccountSnapshot = await AccountStore.loadStrict(context, true);
        const remaining: CloudAccount[] = [];
        for (let i = 0; i < snapshot.accounts.length; i++) {
          if (AccountStore.accountId(snapshot.accounts[i]) !== id) {
            remaining.push(snapshot.accounts[i]);
          }
        }
        const nextCurrent: string = snapshot.currentId === id ? '' : snapshot.currentId;
        // 仅当确实删到最后一个账号时才允许写入空列表
        await AccountStore.persist(context, remaining, nextCurrent, false, remaining.length === 0);
        AccountCredentialStore.remove(id);
        try {
          await MetadataRepository.clearAccount(id);
        } catch (cacheError) {
          // 元数据清理失败不阻塞账号删除
        }
        return true;
      } catch (error) {
        return false;
      }
    });
  }

  /** 读取应用级页签配置；缺失时依次回退当前账号值、历史全局键、默认值 */
  static async loadAppTabs(context: common.Context, fallback: string): Promise<string> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const rawValue = await store.get(APP_TABS_KEY, '');
      const raw: string = typeof rawValue === 'string' ? rawValue : '';
      if (raw.length > 0) {
        const normalized: string = AccountStore.normalizeTabs(raw);
        if (normalized !== raw) {
          await store.put(APP_TABS_KEY, normalized);
          await store.flush();
        }
        return normalized;
      }
      let seed: string = fallback.length > 0 ? fallback : '';
      if (seed.length === 0) {
        const legacyValue = await store.get(TABS_KEY, '');
        seed = typeof legacyValue === 'string' ? legacyValue : '';
      }
      const resolved: string = seed.length > 0
        ? AccountStore.normalizeTabs(seed) : DEFAULT_TABS;
      await store.put(APP_TABS_KEY, resolved);
      await store.flush();
      return resolved;
    } catch (error) {
      return DEFAULT_TABS;
    }
  }

  /** 保存应用级页签配置 */
  static async saveAppTabs(context: common.Context, value: string): Promise<void> {
    const normalized: string = AccountStore.normalizeTabs(value);
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(APP_TABS_KEY, normalized);
    await store.flush();
  }

  /** 规范化页签配置：去重、排序并强制包含文件页签 */
  static normalizeTabs(value: string): string {
    return AccountStore.ensureFileTab(value);
  }

  /** 确保页签配置包含固定的文件页签，并去重排序 */
  private static ensureFileTab(value: string): string {
    const parts: string[] = value.split(',');
    const kept: number[] = [];
    for (let index = 0; index < parts.length; index++) {
      const item: number = Number(parts[index].trim());
      // 仅接受合法的页签索引 0..4（0=文件强制保留，1..4=可配置；设置 5 为固定项，不进入配置串）
      if (!isNaN(item) && item >= 0 && item <= 4 && kept.indexOf(item) < 0) {
        kept.push(item);
      }
    }
    if (kept.indexOf(0) < 0) {
      kept.push(0);
    }
    kept.sort((a: number, b: number): number => a - b);
    const joined: string[] = [];
    for (let index = 0; index < kept.length; index++) {
      joined.push(`${kept[index]}`);
    }
    return joined.join(',');
  }

}

