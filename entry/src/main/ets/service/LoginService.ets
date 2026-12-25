/**
 * Nextcloud 登录流程（Login Flow v2）服务。
 * 第一步向服务器的 /index.php/login/v2 申请登录地址与轮询端点；
 * 第二步用户浏览器授权后轮询端点获取应用专用密码，完成登录。
 */

import { CloudAccount, createEmptyAccount } from '../model/Models';
import { HttpService, HttpTextResult } from './HttpService';
import { Strings } from '../common/Strings';

/** status.php 原始结构 */
interface StatusRaw {
  installed?: boolean;
  maintenance?: boolean;
  version?: string;
  versionstring?: string;
  productname?: string;
  edition?: string;
}

/** 服务器状态快照（status.php 解析结果，供后续功能使用） */
export interface ServerStatus {
  installed: boolean;
  maintenance: boolean;
  version: string;
  versionstring: string;
  productname: string;
  edition: string;
  rawJson: string;
}

/** 登录初始化响应中的原始结构 */
interface LoginInitRaw {
  poll?: LoginPollEndpointRaw;
  login?: string;
}

/** 轮询端点与令牌的原始结构 */
interface LoginPollEndpointRaw {
  token?: string;
  endpoint?: string;
}

/** 登录凭据原始结构 */
interface LoginCredentialRaw {
  server?: string;
  loginName?: string;
  appPassword?: string;
}

/** 登录初始化结果 */
export interface LoginInitResult {
  ok: boolean;
  loginUrl: string;
  pollEndpoint: string;
  token: string;
  message: string;
}

/** 轮询结果：done 为 true 表示已拿到账号凭据 */
export interface LoginPollResult {
  done: boolean;
  account: CloudAccount;
  message: string;
}

/** 规范化服务器地址：补全协议、去掉末尾斜杠与 index.php 路径 */
export function normalizeServer(input: string): string {
  let url: string = input.trim();
  if (url.length === 0) {
    return '';
  }
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    url = `https://${url}`;
  }
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  const indexPhp: number = url.indexOf('/index.php');
  if (indexPhp > 0) {
    url = url.substring(0, indexPhp);
  }
  return normalizeHostCase(url);
}

/** scheme 与 host 统一小写，path 保持原样（避免同一服务器因大小写被当作不同账号） */
export function normalizeHostCase(url: string): string {
  const schemeEnd: number = url.indexOf('://');
  if (schemeEnd <= 0) {
    return url;
  }
  const scheme: string = url.substring(0, schemeEnd).toLowerCase();
  const rest: string = url.substring(schemeEnd + 3);
  const slash: number = rest.indexOf('/');
  const hostPart: string = slash >= 0 ? rest.substring(0, slash) : rest;
  const pathPart: string = slash >= 0 ? rest.substring(slash) : '';
  return `${scheme}://${hostPart.toLowerCase()}${pathPart}`;
}

/** 登录流程服务 */
export class LoginService {
  /** 最近一次 status.php 探测结果（供展示/适配服务器版本） */
  static lastServerStatus: ServerStatus | null = null;

  /**
   * 通过 status.php 探测服务端状态。
   * 返回非 null 表示应终止登录并展示提示；返回 null 表示继续（含探测不可用的兼容回退）。
   */
  private static async verifyServer(server: string): Promise<LoginInitResult | null> {
    let response: HttpTextResult;
    try {
      response = await HttpService.sendText(`${server}/status.php`, 'GET', HttpService.jsonHeaders());
    } catch (error) {
      return null;
    }
    if (response.code !== 200) {
      return null;
    }
    let parsed: StatusRaw | null = null;
    try {
      parsed = JSON.parse(response.text) as StatusRaw;
    } catch (error) {
      return null;
    }
    if (parsed === null) {
      return null;
    }
    LoginService.lastServerStatus = {
      installed: parsed.installed === true,
      maintenance: parsed.maintenance === true,
      version: parsed.version ?? '',
      versionstring: parsed.versionstring ?? '',
      productname: parsed.productname ?? '',
      edition: parsed.edition ?? '',
      rawJson: JSON.stringify(parsed)
    };
    // 200 但缺少任何服务端身份字段：不是 Nextcloud/ownCloud 端点，避免误判
    if (parsed.installed === undefined && parsed.version === undefined &&
      parsed.versionstring === undefined) {
      return {
        ok: false, loginUrl: '', pollEndpoint: '', token: '',
        message: Strings.text($r('app.string.login_flow_unsupported').id)
      };
    }
    if (parsed.installed === false) {
      return {
        ok: false, loginUrl: '', pollEndpoint: '', token: '',
        message: Strings.text($r('app.string.login_flow_unsupported').id)
      };
    }
    if (parsed.maintenance === true) {
      return {
        ok: false, loginUrl: '', pollEndpoint: '', token: '',
        message: Strings.text($r('app.string.error_maintenance').id)
      };
    }
    return null;
  }

  /** 发起登录：返回浏览器授权地址、轮询端点与令牌 */
  static async start(serverInput: string): Promise<LoginInitResult> {
    const server: string = normalizeServer(serverInput);
    if (server.length === 0) {
      return {
        ok: false, loginUrl: '', pollEndpoint: '', token: '', message: Strings.text($r('app.string.login_need_server').id)
      };
    }
    const blocked: LoginInitResult | null = await LoginService.verifyServer(server);
    if (blocked !== null) {
      return blocked;
    }
    try {
      const response = await HttpService.sendText(`${server}/index.php/login/v2`, 'POST',
        HttpService.jsonHeaders());
      if (response.code !== 200) {
        return {
          ok: false, loginUrl: '', pollEndpoint: '', token: '',
          message: Strings.text($r('app.string.login_flow_unsupported').id)
        };
      }
      const parsed = JSON.parse(response.text) as LoginInitRaw;
      const pollUrl: string = parsed.poll !== undefined && parsed.poll.endpoint !== undefined
        ? parsed.poll.endpoint : '';
      const tokenValue: string = parsed.poll !== undefined && parsed.poll.token !== undefined
        ? parsed.poll.token : '';
      const loginUrl: string = parsed.login ?? '';
      if (loginUrl.length === 0 || pollUrl.length === 0 || tokenValue.length === 0) {
        return {
          ok: false, loginUrl: '', pollEndpoint: '', token: '',
          message: Strings.text($r('app.string.login_info_incomplete').id)
        };
      }
      return { ok: true, loginUrl: loginUrl, pollEndpoint: pollUrl, token: tokenValue, message: '' };
    } catch (error) {
      return {
        ok: false, loginUrl: '', pollEndpoint: '', token: '',
        message: Strings.text($r('app.string.login_network_failed').id)
      };
    }
  }

  /** 轮询授权结果：404 表示用户尚未完成授权 */
  static async poll(endpoint: string, token: string): Promise<LoginPollResult> {
    try {
      const body: string = `token=${encodeURIComponent(token)}`;
      const response = await HttpService.sendText(endpoint, 'POST', HttpService.formHeaders(), body);
      if (response.code === 404) {
        return { done: false, account: createEmptyAccount(), message: '' };
      }
      if (response.code !== 200) {
        return {
          done: false, account: createEmptyAccount(),
          message: Strings.text($r('app.string.login_poll_incomplete').id)
        };
      }
      const parsed = JSON.parse(response.text) as LoginCredentialRaw;
      if (parsed.server === undefined || parsed.loginName === undefined || parsed.appPassword === undefined) {
        return { done: false, account: createEmptyAccount(), message: Strings.text($r('app.string.login_credentials_incomplete').id) };
      }
      const account: CloudAccount = createEmptyAccount();
      account.loggedIn = true;
      account.serverUrl = normalizeServer(parsed.server);
      account.loginName = parsed.loginName;
      account.appPassword = parsed.appPassword;
      account.userId = parsed.loginName;
      account.displayName = parsed.loginName;
      return { done: true, account: account, message: '' };
    } catch (error) {
      return { done: false, account: createEmptyAccount(), message: Strings.text($r('app.string.login_poll_network').id) };
    }
  }
}
