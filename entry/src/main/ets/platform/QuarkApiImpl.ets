/*
 * YunX (云析) 鸿蒙版 - 夸克网盘接口实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端：
 * - data/network/QuarkApi.kt         （sharepage/token → sharepage/detail → file/download）
 * - data/network/QuarkConstants.kt   （UA / Referer / pr=ucpro&fr=pc 等固定参数）
 * - data/repository/QuarkResolveRepository.kt（会话创建 → 列目录 → 取直链）
 *
 * 只移植主链路：checkLogin / loginUrl / cookieDomain / resolveShare / listDir / getDownloadUrl。
 * 省略：账号密码登录与昵称、CookieSink 回写、refreshSession（__puus 定时刷新）、
 *       转存与唯一临时子目录（tr_<时间戳>_<随机>）、转存任务轮询、删除/改名/移动、
 *       上传、配额、创建/查询分享、缩略图签名刷新、游客 __pugs 进程内复用缓存。
 */

import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

/** sharepage/token 响应里的 data */
interface QuarkTokenData {
  stoken?: string;
  title?: string;
  first_fid?: string;
}

/**
 * 分享列表里的一个文件项。
 * 官方字段以抓包为准：file_name / size / dir(boolean) / share_fid_token，
 * 与部分文档里的 fname / fsize / isdir 不同，这里同时兼容两种写法。
 */
interface QuarkFileItem {
  fid?: string;
  file_name?: string;
  fname?: string;
  size?: number;
  dir?: boolean;
  isdir?: number;
  pdir_fid?: string;
  share_fid_token?: string;
  updated_at?: string;
  modify_time?: string;
  thumbnail?: string;
}

/** sharepage/detail 的 data */
interface QuarkListData {
  list?: QuarkFileItem[];
}

interface QuarkListResp {
  status?: number;
  code?: number;
  message?: string;
  data?: QuarkListData;
}

interface QuarkTokenResp {
  status?: number;
  code?: number;
  message?: string;
  data?: QuarkTokenData;
}

/** file/download 响应 data 数组里的一项 */
interface QuarkDownloadItem {
  fid?: string;
  file_name?: string;
  filename?: string;
  download_url?: string;
  size?: number;
}

interface QuarkDownloadResp {
  status?: number;
  code?: number;
  message?: string;
  data?: QuarkDownloadItem[];
}

/** account/info 的 data（该接口没有 status 字段，成功标志为 success:true） */
interface QuarkAccountData {
  nickname?: string;
}

interface QuarkAccountResp {
  success?: boolean;
  code?: string;
  data?: QuarkAccountData;
}

interface QuarkMemberData {
  use_capacity?: number;
  total_capacity?: number;
}

interface QuarkMemberResp {
  status?: number;
  message?: string;
  data?: QuarkMemberData;
}

/**
 * 夸克网盘（NetdiskApi 实现）。
 *
 * 协议要点（与原实现一致，勿随手改）：
 * - 所有业务接口都带 `pr=ucpro&fr=pc`，列表接口还必须带 Origin / Referer，否则 400；
 * - 列表接口参数名是 `pwd_id`（值 = 分享短码）+ `stoken`（分享会话凭证），不是 `share_id`；
 * - 取直链走「免转存」通道：file/download 的 body 直接带 pwd_id / stoken / fids / fids_token，
 *   登录态用账号 Cookie，游客态不带 Cookie 并回带响应下发的 `__pugs`。
 */
export class QuarkApi implements NetdiskApi, PersonalDriveApi {
  // ---------- 常量（全部对齐 QuarkConstants.kt） ----------

  /** 夸克网盘客户端 UA：所有解析/下载请求必须携带 */
  private static readonly API_USER_AGENT: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 Electron/18.3.5.12-a038f7b798 Safari/537.36 ' +
      'Channel/pckk_other_ch';

  /** 网页端 Origin（列表接口必须带） */
  private static readonly WEB_ORIGIN: string = 'https://pan.quark.cn';

  /** 下载直链防盗链必须的 Referer（对齐 AList quark_uc meta.go） */
  private static readonly DOWNLOAD_REFERER: string = 'https://pan.quark.cn/';

  /** WebView 登录页（PC 环境） */
  private static readonly LOGIN_URL: string = 'https://pan.quark.cn/?fr=pc&platform=pc';

  /** 抓 Cookie 的域名 */
  private static readonly COOKIE_DOMAIN: string = 'https://pan.quark.cn';

  /** 登录态校验接口 */
  private static readonly ACCOUNT_INFO_URL: string = 'https://pan.quark.cn/account/info';

  /** 业务 API：4.1 获取分享 Token（body 带 pwd_id / passcode） */
  private static readonly SHARE_TOKEN_URL: string =
    'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/token?pr=ucpro&fr=pc';

  /** 业务 API：4.2 获取分享文件列表 */
  private static readonly SHARE_DETAIL_URL: string =
    'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/detail?pr=ucpro&fr=pc';

  /** 业务 API：6.1 获取下载直链（登录态与游客态同一个端点） */
  private static readonly DOWNLOAD_URL: string =
    'https://drive-pc.quark.cn/1/clouddrive/file/download?pr=ucpro&fr=pc&sys=win32&ve=3.23.2';

  /** 分享根目录 fid */
  private static readonly ROOT_FID: string = '0';

  /** 单页条数（sharepage/detail 支持 100） */
  private static readonly PAGE_SIZE: number = 100;

  /** 分页上限，防异常死循环（与原实现一致） */
  private static readonly MAX_PAGE: number = 100;

  /** 从 Set-Cookie 里抠游客态 __pugs / __puus（多份 Set-Cookie 被拼成一段时也能命中） */
  private static readonly PUGS_RE: RegExp = new RegExp('__pugs=([^;,\\s"\\]]+)');
  private static readonly PUUS_RE: RegExp = new RegExp('__puus=([^;,\\s"\\]]+)');

  // ---------- 实例状态 ----------

  /**
   * 「分享短码|fid」→ share_fid_token 缓存。
   *
   * 鸿蒙版 ShareFile 没有 fidToken 字段（见 model/ShareModels.ets），而 file/download 的 body
   * 必须带 fids_token，所以 listDir / resolveShare 时顺手记下来，getDownloadUrl 再取。
   * 取不到就按空串处理（与原实现游客链路传空 token 的语义相同）。
   *
   * 用 static 而非实例字段：PlatformRegistry.apiFor() 每次都 new 一个新实例，
   * 列表与取链很可能不是同一个对象，实例级缓存会直接命中不到。
   */
  private static fidTokens: Map<string, string> = new Map<string, string>();

  // ---------- NetdiskApi ----------

  platform(): SharePlatform {
    return SharePlatform.QUARK;
  }

  loginUrl(): string {
    return QuarkApi.LOGIN_URL;
  }

  cookieDomain(): string {
    return QuarkApi.COOKIE_DOMAIN;
  }

  /**
   * 校验登录态：account/info 的 success:true 才算有效。
   * 网络异常按「未登录」返回 false（原实现 runCatching 后返回 null，同样不抛错）。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    const credential: string = cookie.trim();
    if (credential.length === 0) {
      return false;
    }
    const headers: Record<string, string> = {};
    headers['Cookie'] = credential;
    headers['User-Agent'] = QuarkApi.API_USER_AGENT;
    try {
      const res: HttpResponse = await HttpClient.send(HttpRequest.get(QuarkApi.ACCOUNT_INFO_URL, headers));
      if (res.text.length === 0) {
        return false;
      }
      const json: QuarkAccountResp = JSON.parse(res.text) as QuarkAccountResp;
      return json.success === true;
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`夸克登录态校验失败：${e.message}`);
      return false;
    }
  }

  /**
   * 打开分享：sharepage/token 校验提取码并拿 stoken → sharepage/detail 列根目录。
   * cookie 为空表示游客，原实现的分享页链路匿名可用，这里同样允许（不强制登录）。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid: string = shareId.trim();
    if (sid.length === 0) {
      throw new Error('分享链接无效：未识别到分享 ID');
    }
    const credential: string = cookie.trim();
    const passcode: string = pwd.trim();

    // 4.1：提取码随请求体提交，服务端在此校验，错误时 status≠200 且带 message（「提取码错误」等）
    const tokenBody: string = '{"pwd_id":' + QuarkApi.jstr(sid) + ',"passcode":' +
      QuarkApi.jstr(passcode) + ',"support_visit_limit_private_share":true}';
    const tokenReq: HttpRequest =
      HttpRequest.post(QuarkApi.SHARE_TOKEN_URL, tokenBody, QuarkApi.headers(credential, true));
    const tokenRes: HttpResponse = await QuarkApi.send(tokenReq, '分享凭证');
    const tokenJson: QuarkTokenResp = QuarkApi.parseTokenResp(tokenRes);
    QuarkApi.ensureStatusOk(tokenJson.status, tokenJson.message);
    const tokenData: QuarkTokenData | undefined = tokenJson.data;
    if (tokenData === undefined) {
      throw new Error('响应缺少 data');
    }
    const stoken: string = QuarkApi.str(tokenData.stoken);
    if (stoken.length === 0) {
      throw new Error('未获取到分享凭证（stoken）');
    }

    const files: ShareFile[] = await this.listAll(sid, stoken, QuarkApi.ROOT_FID, credential);

    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.QUARK;
    detail.shareId = sid;
    detail.pwdId = stoken;
    detail.title = QuarkApi.str(tokenData.title);
    detail.files = files;
    return detail;
  }

  /** 列分享内目录；dirId 为空串表示根目录（pdir_fid=0） */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const sid: string = shareId.trim();
    const stoken: string = pwdId.trim();
    if (sid.length === 0) {
      throw new Error('分享链接无效：未识别到分享 ID');
    }
    if (stoken.length === 0) {
      throw new Error('分享凭证已失效，请重新解析分享链接');
    }
    let pdirFid: string = dirId.trim();
    if (pdirFid.length === 0) {
      pdirFid = QuarkApi.ROOT_FID;
    }
    return this.listAll(sid, stoken, pdirFid, cookie.trim());
  }

  /**
   * 取下载直链（免转存）。
   * - 登录态：body 带分享凭证，Cookie 用账号 Cookie（不受游客大小限制）；
   * - 游客态：不带 Cookie，回带响应下发的 __pugs（缺了 CDN 直接 412）。
   * headers 里带上 Referer / UA / Cookie —— 少一个都会被防盗链拒绝。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const sid: string = shareId.trim();
    const stoken: string = pwdId.trim();
    const fileId: string = fid.trim();
    if (sid.length === 0) {
      throw new Error('分享链接无效：未识别到分享 ID');
    }
    if (stoken.length === 0) {
      throw new Error('分享凭证已失效，请重新解析分享链接');
    }
    if (fileId.length === 0) {
      throw new Error('缺少文件 ID，无法获取下载直链');
    }

    const credential: string = cookie.trim();
    const isGuest: boolean = credential.length === 0;
    const cached: string | undefined = QuarkApi.fidTokens.get(QuarkApi.cacheKey(sid, fileId));
    const fidToken: string = cached === undefined ? '' : cached;

    const body: string = '{"fids":[' + QuarkApi.jstr(fileId) + '],"fids_token":[' + QuarkApi.jstr(fidToken) +
      '],"pwd_id":' + QuarkApi.jstr(sid) + ',"stoken":' + QuarkApi.jstr(stoken) +
      ',"speedup_session":"","token":""}';

    // 游客首次取链手上没有任何令牌：原实现干脆不发 Cookie 头
    const dlReq: HttpRequest =
      HttpRequest.post(QuarkApi.DOWNLOAD_URL, body, QuarkApi.headers(credential, true));
    const res: HttpResponse = await QuarkApi.send(dlReq, '下载直链');
    const json: QuarkDownloadResp = QuarkApi.parseDownloadResp(res);
    const status: number = QuarkApi.num(json.status);
    const code: number = QuarkApi.num(json.code);
    if (status !== 200 && code !== 0) {
      throw new Error(QuarkApi.downloadError(isGuest, code, QuarkApi.str(json.message)));
    }
    let list: QuarkDownloadItem[] = [];
    if (json.data !== undefined) {
      list = json.data;
    }
    if (list.length === 0) {
      throw new Error('未返回下载链接');
    }
    const item: QuarkDownloadItem = list[0];
    const url: string = QuarkApi.str(item.download_url);
    if (url.length === 0) {
      throw new Error('未返回下载链接');
    }
    let name: string = QuarkApi.str(item.file_name);
    if (name.length === 0) {
      name = QuarkApi.str(item.filename);
    }

    const dlHeaders: Record<string, string> = {};
    dlHeaders['User-Agent'] = QuarkApi.API_USER_AGENT;
    dlHeaders['Referer'] = QuarkApi.DOWNLOAD_REFERER;
    const setCookieRaw: string = QuarkApi.str(res.headers['set-cookie']);
    const mergedCookie: string = QuarkApi.mergeDownloadCookie(credential, setCookieRaw);
    if (mergedCookie.length > 0) {
      dlHeaders['Cookie'] = mergedCookie;
    }

    const size: number = item.size === undefined ? -1 : item.size;
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = name;
    entry.url = url;
    entry.size = size;
    entry.headers = dlHeaders;
    return entry;
  }

  // ---------- 内部实现 ----------

  /** 逐页拉完一个目录（单页满 PAGE_SIZE 继续，封顶 MAX_PAGE 页） */
  private async listAll(shareId: string, stoken: string, pdirFid: string, cookie: string): Promise<ShareFile[]> {
    const all: ShareFile[] = [];
    let page: number = 1;
    while (page <= QuarkApi.MAX_PAGE) {
      const batch: ShareFile[] = await this.listPage(shareId, stoken, pdirFid, cookie, page);
      for (let i: number = 0; i < batch.length; i++) {
        all.push(batch[i]);
      }
      if (batch.length < QuarkApi.PAGE_SIZE) {
        break;
      }
      page++;
    }
    return all;
  }

  /** 4.2 分享文件列表（参数名必须 pwd_id，并追加 ver=2 / _page / _size 等固定参数） */
  private async listPage(shareId: string, stoken: string, pdirFid: string, cookie: string,
    page: number): Promise<ShareFile[]> {
    const url: string = QuarkApi.SHARE_DETAIL_URL +
      '&pwd_id=' + encodeURIComponent(shareId) +
      '&stoken=' + encodeURIComponent(stoken) +
      '&pdir_fid=' + encodeURIComponent(pdirFid) +
      '&ver=2&force=0' +
      '&_page=' + page +
      '&_size=' + QuarkApi.PAGE_SIZE +
      '&_fetch_banner=0&_fetch_share=0&fetch_relate_conversation=0&_fetch_total=1' +
      '&_sort=file_type:asc,file_name:asc';

    const headers: Record<string, string> = QuarkApi.headers(cookie, false);
    // 该接口不带 Origin / Referer 会返回 400
    headers['Origin'] = QuarkApi.WEB_ORIGIN;
    headers['Referer'] = QuarkApi.DOWNLOAD_REFERER;

    const res: HttpResponse = await QuarkApi.send(HttpRequest.get(url, headers), '分享列表');
    const json: QuarkListResp = QuarkApi.parseListResp(res);
    QuarkApi.ensureStatusOk(json.status, json.message);
    const data: QuarkListData | undefined = json.data;
    if (data === undefined) {
      throw new Error('响应缺少 data');
    }
    let items: QuarkFileItem[] = [];
    if (data.list !== undefined) {
      items = data.list;
    }

    const out: ShareFile[] = [];
    for (let i: number = 0; i < items.length; i++) {
      const item: QuarkFileItem = items[i];
      const file: ShareFile = QuarkApi.toShareFile(item);
      if (file.fid.length === 0) {
        continue;
      }
      const token: string = QuarkApi.str(item.share_fid_token);
      if (token.length > 0) {
        QuarkApi.fidTokens.set(QuarkApi.cacheKey(shareId, file.fid), token);
      }
      out.push(file);
    }
    return out;
  }

  /** 文件项 → ShareFile（官方字段 file_name / size / dir / share_fid_token） */
  private static toShareFile(item: QuarkFileItem): ShareFile {
    const file: ShareFile = new ShareFile();
    file.fid = QuarkApi.str(item.fid);
    let name: string = QuarkApi.str(item.file_name);
    if (name.length === 0) {
      name = QuarkApi.str(item.fname);
    }
    file.name = name;
    file.isDir = QuarkApi.bool(item.dir) || QuarkApi.num(item.isdir) === 1;
    file.size = QuarkApi.num(item.size);
    let modified: string = QuarkApi.str(item.updated_at);
    if (modified.length === 0) {
      modified = QuarkApi.str(item.modify_time);
    }
    file.updatedAt = QuarkApi.parseTime(modified);
    file.thumbnail = QuarkApi.str(item.thumbnail);
    file.childCount = 0;
    return file;
  }

  /** 通用请求头；Cookie 为空时不发该头（游客链路与原实现一致） */
  private static headers(cookie: string, jsonBody: boolean): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = QuarkApi.API_USER_AGENT;
    if (jsonBody) {
      headers['Content-Type'] = 'application/json';
    }
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    return headers;
  }

  /** 统一发请求：网络层异常转成中文错误（服务端 message 由调用方透传） */
  private static async send(req: HttpRequest, what: string): Promise<HttpResponse> {
    try {
      return await HttpClient.send(req);
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`夸克${what}请求失败：${e.message}`);
      throw new Error(`夸克${what}请求失败，请检查网络后重试`);
    }
  }

  private static parseTokenResp(res: HttpResponse): QuarkTokenResp {
    if (res.text.length === 0) {
      throw new Error('请求失败：响应为空');
    }
    try {
      return JSON.parse(res.text) as QuarkTokenResp;
    } catch (err) {
      throw new Error(`响应解析失败（HTTP ${res.status}）`);
    }
  }

  private static parseListResp(res: HttpResponse): QuarkListResp {
    if (res.text.length === 0) {
      throw new Error('请求失败：响应为空');
    }
    try {
      return JSON.parse(res.text) as QuarkListResp;
    } catch (err) {
      throw new Error(`响应解析失败（HTTP ${res.status}）`);
    }
  }

  private static parseDownloadResp(res: HttpResponse): QuarkDownloadResp {
    if (res.text.length === 0) {
      throw new Error('获取下载链接失败：响应为空');
    }
    try {
      return JSON.parse(res.text) as QuarkDownloadResp;
    } catch (err) {
      throw new Error(`响应解析失败（HTTP ${res.status}）`);
    }
  }

  /** status≠200 即失败，透传服务端 message（「提取码错误」「分享已失效」等） */
  private static ensureStatusOk(status: number | undefined, message: string | undefined): void {
    if (QuarkApi.num(status) === 200) {
      return;
    }
    const msg: string = QuarkApi.str(message);
    throw new Error(msg.length > 0 ? `夸克网盘：${msg}` : '请求失败');
  }

  /** 取链失败的服务端错误码 → 中文提示（23018=超出游客大小上限、31001=需要登录） */
  private static downloadError(isGuest: boolean, code: number, message: string): string {
    if (code === 23018) {
      return isGuest ? '该文件超出游客可获取的大小上限（夸克实测约 50MB），请先登录夸克网盘再下载'
        : '服务端按游客限制拒绝了该文件（夸克约 50MB 上限）';
    }
    if (code === 31001) {
      return isGuest ? '该分享需要登录夸克网盘后才能下载' : '夸克登录态已失效，请重新登录后再试';
    }
    return message.length > 0 ? `夸克网盘：${message}` : '获取下载链接失败';
  }

  /** 合并账号 Cookie 与下载接口下发的 __pugs / __puus（Set-Cookie 优先级更高） */
  private static mergeDownloadCookie(baseCookie: string, setCookie: string): string {
    const parts: string[] = [];
    const trimmedBase: string = baseCookie.trim();
    if (trimmedBase.length > 0) {
      parts.push(trimmedBase);
    }
    if (setCookie.length > 0) {
      const pugsM: RegExpExecArray | null = QuarkApi.PUGS_RE.exec(setCookie);
      if (pugsM !== null && trimmedBase.indexOf(`__pugs=${pugsM[1]}`) < 0) {
        parts.push(`__pugs=${pugsM[1]}`);
      }
      const puusM: RegExpExecArray | null = QuarkApi.PUUS_RE.exec(setCookie);
      if (puusM !== null && trimmedBase.indexOf(`__puus=${puusM[1]}`) < 0) {
        parts.push(`__puus=${puusM[1]}`);
      }
    }
    return parts.join('; ');
  }

  /** 从响应 Set-Cookie 里取出游客态令牌，返回可直接当 Cookie 头用的 `__pugs=值`；没有则空串 */
  private static pugsFromSetCookie(setCookie: string): string {
    if (setCookie.length === 0) {
      return '';
    }
    const m: RegExpExecArray | null = QuarkApi.PUGS_RE.exec(setCookie);
    if (m === null) {
      return '';
    }
    return `__pugs=${m[1]}`;
  }

  /** updated_at（如 2023-08-01T12:00:00）→ 毫秒时间戳；解析不出来给 0 */
  private static parseTime(raw: string): number {
    const text: string = raw.trim();
    if (text.length === 0) {
      return 0;
    }
    let normalized: string = text;
    const space: number = normalized.indexOf(' ');
    if (normalized.indexOf('T') < 0 && space > 0) {
      normalized = normalized.substring(0, space) + 'T' + normalized.substring(space + 1);
    }
    const ms: number = Date.parse(normalized);
    return ms > 0 ? ms : 0;
  }

  private static cacheKey(shareId: string, fid: string): string {
    return `${shareId}|${fid}`;
  }

  private static str(v: string | undefined): string {
    if (v === undefined || v === null) {
      return '';
    }
    // 响应里的 fid / size 可能是数字，ArkTS 的 as 断言不做运行时转换，这里统一兜底
    return typeof v === 'string' ? v : `${v}`;
  }

  private static num(v: number | undefined): number {
    return v === undefined ? 0 : v;
  }

  private static bool(v: boolean | undefined): boolean {
    return v === undefined ? false : v;
  }

  /** 拼 JSON 字符串字面量（ArkTS 下不把对象字面量直接交给 JSON.stringify） */
  private static jstr(v: string): string {
    let out: string = '';
    for (let i: number = 0; i < v.length; i++) {
      const ch: string = v.charAt(i);
      if (ch === '"' || ch === '\\') {
        out += '\\' + ch;
      } else if (ch === '\n') {
        out += '\\n';
      } else if (ch === '\r') {
        out += '\\r';
      } else if (ch === '\t') {
        out += '\\t';
      } else {
        out += ch;
      }
    }
    return '"' + out + '"';
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  async getQuota(cookie: string): Promise<DriveQuota | null> {
    if (cookie.trim().length === 0) {
      return null;
    }
    try {
      const url = 'https://drive-pc.quark.cn/1/clouddrive/member?pr=ucpro&fr=pc&fetch_subscribe=true&fetch_identity=true';
      const req = HttpRequest.get(url, QuarkApi.headers(cookie, false));
      const res = await HttpClient.send(req);
      if (!res.ok() || res.text.length === 0) {
        return null;
      }
      const resp = JSON.parse(res.text) as QuarkMemberResp;
      if (QuarkApi.num(resp.status) !== 200 || resp.data === undefined) {
        return null;
      }
      return new DriveQuota(QuarkApi.num(resp.data.use_capacity), QuarkApi.num(resp.data.total_capacity));
    } catch (e) {
      return null;
    }
  }

  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录夸克网盘');
    }
    const pdir = dirId.length > 0 ? dirId : QuarkApi.ROOT_FID;
    const url = `https://drive-pc.quark.cn/1/clouddrive/file/sort?pr=ucpro&fr=pc` +
      `&pdir_fid=${encodeURIComponent(pdir)}&_page=1&_size=100&_fetch_total=1&_sort=file_type:asc,updated_at:desc`;
    const req = HttpRequest.get(url, QuarkApi.headers(cookie, false));
    const res = await HttpClient.send(req);
    const resp = QuarkApi.parseListResp(res);
    QuarkApi.ensureStatusOk(resp.status, resp.message);
    const items = resp.data?.list ?? [];
    const files: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const f = new ShareFile();
      f.fid = QuarkApi.str(it.fid);
      f.name = QuarkApi.str(it.file_name);
      f.isDir = QuarkApi.bool(it.dir);
      f.size = f.isDir ? 0 : QuarkApi.num(it.size);
      f.updatedAt = QuarkApi.parseTime(QuarkApi.str(it.updated_at));
      files.push(f);
    }
    return files;
  }

  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录夸克网盘');
    }
    const body = `{"fids":[${QuarkApi.jstr(fid)}]}`;
    const req = HttpRequest.post(QuarkApi.DOWNLOAD_URL, body, QuarkApi.headers(cookie, true));
    const res = await HttpClient.send(req);
    const resp = QuarkApi.parseDownloadResp(res);
    if (QuarkApi.num(resp.status) !== 200) {
      throw new Error(QuarkApi.downloadError(false, QuarkApi.num(resp.code), QuarkApi.str(resp.message)));
    }
    const items = resp.data ?? [];
    if (items.length === 0) {
      throw new Error('夸克未返回下载链接');
    }
    const item = items[0];
    const url = QuarkApi.str(item.download_url);
    if (url.length === 0) {
      throw new Error('夸克未返回有效下载链接');
    }
    const entry = new DownloadEntry();
    entry.name = QuarkApi.str(item.file_name);
    entry.url = url;
    entry.size = QuarkApi.num(item.size);
    const mergedCookie = QuarkApi.mergeDownloadCookie(cookie, QuarkApi.str(res.headers['set-cookie']));
    entry.headers = {
      'User-Agent': QuarkApi.API_USER_AGENT,
      'Referer': QuarkApi.DOWNLOAD_REFERER,
      'Cookie': mergedCookie
    };
    return entry;
  }

  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录夸克网盘');
    }
    const pdir = parentId.length > 0 ? parentId : QuarkApi.ROOT_FID;
    const url = 'https://drive-pc.quark.cn/1/clouddrive/file?pr=ucpro&fr=pc';
    const body = `{"pdir_fid":${QuarkApi.jstr(pdir)},"file_name":${QuarkApi.jstr(name)},"dir_path":"","dir_init_lock":false}`;
    const res = await HttpClient.send(HttpRequest.post(url, body, QuarkApi.headers(cookie, true)));
    const resp = QuarkApi.parseTokenResp(res);
    QuarkApi.ensureStatusOk(resp.status, resp.message);
  }

  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录夸克网盘');
    }
    const url = 'https://drive-pc.quark.cn/1/clouddrive/file/rename?pr=ucpro&fr=pc';
    const body = `{"fid":${QuarkApi.jstr(fid)},"file_name":${QuarkApi.jstr(newName)}}`;
    const res = await HttpClient.send(HttpRequest.post(url, body, QuarkApi.headers(cookie, true)));
    const resp = QuarkApi.parseTokenResp(res);
    QuarkApi.ensureStatusOk(resp.status, resp.message);
  }

  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录夸克网盘');
    }
    const url = 'https://drive-pc.quark.cn/1/clouddrive/file/delete?pr=ucpro&fr=pc';
    const body = `{"action_type":2,"filelist":[${QuarkApi.jstr(fid)}],"exclude_fids":[]}`;
    const res = await HttpClient.send(HttpRequest.post(url, body, QuarkApi.headers(cookie, true)));
    const resp = QuarkApi.parseTokenResp(res);
    QuarkApi.ensureStatusOk(resp.status, resp.message);
  }
}
