/*
 * YunX (云析) 鸿蒙版 - UC 网盘接口实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端：
 * - data/network/UCApi.kt          （sharepage/token → transfer_share/detail → file/download）
 * - data/network/UCConstants.kt    （UA / Referer / pr=UCBrowser&fr=pc / entry=ft 等固定参数）
 * - data/repository/UCResolveRepository.kt（会话创建 → 列目录 → 取直链）
 *
 * UC 与夸克接口结构一致，差别只在域名、UA 与 `pr` 参数：
 * - 列表用 transfer_share/detail（GET + query 带 stoken），返回的 share_fid_token 与 stoken 绑定，
 *   download 才能通过 token 校验（v2/detail 的 POST 通道不返回绑定 token，故不采用）；
 * - 取直链用 entry=ft 通道，body 直接带分享凭证，无需先转存。
 *
 * 只移植主链路：checkLogin / loginUrl / cookieDomain / resolveShare / listDir / getDownloadUrl。
 * 省略：账号密码登录与昵称、CookieSink 回写、refreshSession、转存与临时目录、任务轮询、
 *       删除/改名/移动、上传、配额、创建/查询分享、video_preview 原画直链、play 转码流、
 *       云盘（个人盘）列表与缩略图签名。
 */

import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

/** sharepage/token 响应里的 data */
interface UcTokenData {
  stoken?: string;
  title?: string;
  first_fid?: string;
}

/** 分享列表文件项（transfer_share/detail：file_name / size / dir / share_fid_token） */
interface UcFileItem {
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

/** transfer_share/detail 的 data：list 或 detail_info.list 两种结构都出现过 */
interface UcListData {
  list?: UcFileItem[];
  detail_info?: UcListData;
}

interface UcListResp {
  status?: number;
  code?: number;
  message?: string;
  data?: UcListData;
}

interface UcTokenResp {
  status?: number;
  code?: number;
  message?: string;
  data?: UcTokenData;
}

/** file/download 响应 data 数组里的一项 */
interface UcDownloadItem {
  fid?: string;
  file_name?: string;
  filename?: string;
  download_url?: string;
  size?: number;
}

interface UcDownloadResp {
  status?: number;
  code?: number;
  message?: string;
  data?: UcDownloadItem[];
}

/** account/info 的 data（该接口没有 status 字段，成功标志为 success:true） */
interface UcAccountData {
  nickname?: string;
}

interface UcAccountResp {
  success?: boolean;
  code?: string;
  data?: UcAccountData;
}

interface UcMemberData {
  use_capacity?: number;
  total_capacity?: number;
}

interface UcMemberResp {
  status?: number;
  message?: string;
  data?: UcMemberData;
}

/**
 * UC 网盘（NetdiskApi 实现）。
 *
 * 协议要点（与原实现一致，勿随手改）：
 * - 业务接口都带 `pr=UCBrowser&fr=pc`；取直链是 `entry=ft&fr=pc&pr=UCBrowser`；
 * - 列表接口的 Origin / Referer 落在 `https://fast.uc.cn`，下载相关头落在 `https://drive.uc.cn`；
 * - UC 的 OSS 直链按 Referer 档位限速：下载头缺 Referer 会被压到 ~100KB/s，
 *   游客态缺 `__pugs` 则直接 403（RequestDeniedByCallback）。
 */
export class UcApi implements NetdiskApi, PersonalDriveApi {
  // ---------- 常量（全部对齐 UCConstants.kt） ----------

  /** 登录态 UA（UC 网盘客户端） */
  private static readonly USER_AGENT: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/120.0.0.0 Safari/537.36';

  /** 游客链路专用 UA：uc-cloud-drive Electron（游客风控比登录态严，不能沿用登录态 UA） */
  private static readonly GUEST_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'uc-cloud-drive/2.5.20 Chrome/100.0.4896.160 Electron/18.3.5.4-b478491100 Safari/537.36 ' +
      'Channel/pckk_other_ch';

  /** 与 GUEST_UA 配套的 Sec-Ch-Ua（LinkSwift 分享页匿名链路同款头） */
  private static readonly GUEST_SEC_CH_UA: string =
    '"Not=A?Brand";v="99", "Chromium";v="100", "Google Chrome";v="100"';

  /** 官方 Web 客户端 Origin（下载头必须带，OSS 按它定速） */
  private static readonly WEB_ORIGIN: string = 'https://drive.uc.cn';

  /** 下载 OSS 直链必须携带的 Referer（缺它被 Callback 限速 ~100KB/s） */
  private static readonly DOWNLOAD_REFERER: string = 'https://drive.uc.cn/';

  /** 分享列表链路自己的 Origin / Referer 基准 */
  private static readonly SHARE_ORIGIN: string = 'https://fast.uc.cn';

  /** WebView 登录页 */
  private static readonly LOGIN_URL: string = 'https://drive.uc.cn/';

  /** 抓 Cookie 的域名 */
  private static readonly COOKIE_DOMAIN: string = 'https://drive.uc.cn';

  /** 登录态校验接口 */
  private static readonly ACCOUNT_INFO_URL: string = 'https://drive.uc.cn/account/info';

  /** 业务 API：4.1 获取分享 Token */
  private static readonly SHARE_TOKEN_URL: string =
    'https://pc-api.uc.cn/1/clouddrive/share/sharepage/token?pr=UCBrowser&fr=pc';

  /** 业务 API：转存分享详情（官方下载流程实际使用的列表接口，GET + query 带 stoken） */
  private static readonly SHARE_DETAIL_URL: string =
    'https://pc-api.uc.cn/1/clouddrive/transfer_share/detail?entry=ft&fr=pc&pr=UCBrowser';

  /** 业务 API：6.1 获取下载直链（官方抓包：entry=ft，登录态与游客态同一个端点） */
  private static readonly DOWNLOAD_URL: string =
    'https://pc-api.uc.cn/1/clouddrive/file/download?entry=ft&fr=pc&pr=UCBrowser';

  /** 分享根目录 fid */
  private static readonly ROOT_FID: string = '0';

  /** 单页条数（UC 列表接口默认 50） */
  private static readonly PAGE_SIZE: number = 50;

  /** 分页上限，防异常死循环 */
  private static readonly MAX_PAGE: number = 100;

  /** 从 Set-Cookie 里抠游客态 __pugs */
  private static readonly PUGS_RE: RegExp = new RegExp('__pugs=([^;,\\s"\\]]+)');

  // ---------- 实例状态 ----------

  /**
   * 「分享短码|fid」→ share_fid_token 缓存。
   *
   * 鸿蒙版 ShareFile 没有 fidToken 字段（见 model/ShareModels.ets），而 download 的 body 必须带
   * fids_token（且该 token 与 stoken 绑定），所以列表阶段记下来，getDownloadUrl 再取。
   *
   * 用 static 而非实例字段：PlatformRegistry.apiFor() 每次都 new 一个新实例，
   * 列表与取链很可能不是同一个对象，实例级缓存会直接命中不到。
   */
  private static fidTokens: Map<string, string> = new Map<string, string>();

  // ---------- NetdiskApi ----------

  platform(): SharePlatform {
    return SharePlatform.UC;
  }

  loginUrl(): string {
    return UcApi.LOGIN_URL;
  }

  cookieDomain(): string {
    return UcApi.COOKIE_DOMAIN;
  }

  /** 校验登录态：account/info 的 success:true 才算有效；网络异常按未登录处理 */
  async checkLogin(cookie: string): Promise<boolean> {
    const credential: string = cookie.trim();
    if (credential.length === 0) {
      return false;
    }
    const headers: Record<string, string> = {};
    headers['Cookie'] = credential;
    headers['User-Agent'] = UcApi.USER_AGENT;
    try {
      const res: HttpResponse = await HttpClient.send(HttpRequest.get(UcApi.ACCOUNT_INFO_URL, headers));
      if (res.text.length === 0) {
        return false;
      }
      const json: UcAccountResp = JSON.parse(res.text) as UcAccountResp;
      return json.success === true;
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`UC 登录态校验失败：${e.message}`);
      return false;
    }
  }

  /**
   * 打开分享：sharepage/token 校验提取码并拿 stoken → transfer_share/detail 列根目录。
   * cookie 为空表示游客，分享页链路匿名可用，这里允许匿名。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid: string = shareId.trim();
    if (sid.length === 0) {
      throw new Error('分享链接无效：未识别到分享 ID');
    }
    const credential: string = cookie.trim();
    const passcode: string = pwd.trim();

    // 官方抓包：body 为 pwd_id / passcode / share_for_transfer（用于转存/下载场景）
    const tokenBody: string = '{"pwd_id":' + UcApi.jstr(sid) + ',"passcode":' +
      UcApi.jstr(passcode) + ',"share_for_transfer":true}';
    const tokenReq: HttpRequest =
      HttpRequest.post(UcApi.SHARE_TOKEN_URL, tokenBody, UcApi.headers(credential, true));
    const tokenRes: HttpResponse = await UcApi.send(tokenReq, '分享凭证');
    const tokenJson: UcTokenResp = UcApi.parseTokenResp(tokenRes);
    UcApi.ensureStatusOk(tokenJson.status, tokenJson.message);
    const tokenData: UcTokenData | undefined = tokenJson.data;
    if (tokenData === undefined) {
      throw new Error('响应缺少 data');
    }
    const stoken: string = UcApi.str(tokenData.stoken);
    if (stoken.length === 0) {
      throw new Error('未获取到分享凭证（stoken）');
    }

    const files: ShareFile[] = await this.listAll(sid, stoken, UcApi.ROOT_FID, credential);

    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.UC;
    detail.shareId = sid;
    detail.pwdId = stoken;
    detail.title = UcApi.str(tokenData.title);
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
      pdirFid = UcApi.ROOT_FID;
    }
    return this.listAll(sid, stoken, pdirFid, cookie.trim());
  }

  /**
   * 取下载直链（无需先转存）。
   * body: {"fids":[分享fid],"pwd_id":短码,"stoken":token接口返回,"fids_token":[分享fid_token]}
   * - 登录态：账号 Cookie + 登录态 UA；
   * - 游客态：不带 Cookie，回带响应下发的 __pugs，UA 换 uc-cloud-drive 客户端（并带 Sec-Ch-Ua）。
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
    const cached: string | undefined = UcApi.fidTokens.get(UcApi.cacheKey(sid, fileId));
    const fidToken: string = cached === undefined ? '' : cached;

    const body: string = '{"fids":[' + UcApi.jstr(fileId) + '],"pwd_id":' + UcApi.jstr(sid) +
      ',"stoken":' + UcApi.jstr(stoken) + ',"fids_token":[' + UcApi.jstr(fidToken) + ']}';

    const dlReq: HttpRequest =
      HttpRequest.post(UcApi.DOWNLOAD_URL, body, UcApi.requestHeaders(credential, isGuest));
    const res: HttpResponse = await UcApi.send(dlReq, '下载直链');
    const json: UcDownloadResp = UcApi.parseDownloadResp(res);
    const status: number = UcApi.num(json.status);
    const code: number = UcApi.num(json.code);
    if (status !== 200 && code !== 0) {
      throw new Error(UcApi.downloadError(isGuest, code, UcApi.str(json.message)));
    }
    let list: UcDownloadItem[] = [];
    if (json.data !== undefined) {
      list = json.data;
    }
    if (list.length === 0) {
      throw new Error('未返回下载链接');
    }
    const item: UcDownloadItem = list[0];
    const url: string = UcApi.str(item.download_url);
    if (url.length === 0) {
      throw new Error('未返回下载链接');
    }
    let name: string = UcApi.str(item.file_name);
    if (name.length === 0) {
      name = UcApi.str(item.filename);
    }

    const dlHeaders: Record<string, string> = {};
    if (isGuest) {
      // 游客链路：uc-cloud-drive 客户端 UA + Sec-Ch-Ua，Referer / Origin 仍不可少
      dlHeaders['User-Agent'] = UcApi.GUEST_UA;
      dlHeaders['Sec-Ch-Ua'] = UcApi.GUEST_SEC_CH_UA;
      dlHeaders['Referer'] = UcApi.DOWNLOAD_REFERER;
      dlHeaders['Origin'] = UcApi.WEB_ORIGIN;
      const pugs: string = UcApi.pugsFromSetCookie(UcApi.str(res.headers['set-cookie']));
      if (pugs.length > 0) {
        dlHeaders['Cookie'] = pugs;
      }
    } else {
      dlHeaders['User-Agent'] = UcApi.USER_AGENT;
      dlHeaders['Referer'] = UcApi.DOWNLOAD_REFERER;
      dlHeaders['Origin'] = UcApi.WEB_ORIGIN;
      dlHeaders['Cookie'] = credential;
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
    while (page <= UcApi.MAX_PAGE) {
      const batch: ShareFile[] = await this.listPage(shareId, stoken, pdirFid, cookie, page);
      for (let i: number = 0; i < batch.length; i++) {
        all.push(batch[i]);
      }
      if (batch.length < UcApi.PAGE_SIZE) {
        break;
      }
      page++;
    }
    return all;
  }

  /**
   * 转存分享详情（官方下载流程的列表接口）：GET + query 带 stoken，
   * 返回的 share_fid_token 与 stoken 绑定，download 才能通过校验。
   * 参数顺序与空值（passcode= / _sort=）保持与抓包一致。
   */
  private async listPage(shareId: string, stoken: string, pdirFid: string, cookie: string,
    page: number): Promise<ShareFile[]> {
    const url: string = UcApi.SHARE_DETAIL_URL +
      '&pwd_id=' + encodeURIComponent(shareId) +
      '&pdir_fid=' + encodeURIComponent(pdirFid) +
      '&fetch_file_list=1&passcode=' +
      '&_page=' + page +
      '&_size=' + UcApi.PAGE_SIZE +
      '&_fetch_total=1&_fetch_task=1&_fetch_share=1&_sort=' +
      '&stoken=' + encodeURIComponent(stoken);

    const headers: Record<string, string> = {};
    headers['User-Agent'] = UcApi.USER_AGENT;
    headers['Origin'] = UcApi.SHARE_ORIGIN;
    headers['Referer'] = UcApi.SHARE_ORIGIN + '/';
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }

    const res: HttpResponse = await UcApi.send(HttpRequest.get(url, headers), '分享列表');
    const json: UcListResp = UcApi.parseListResp(res);
    UcApi.ensureStatusOk(json.status, json.message);
    const data: UcListData | undefined = json.data;
    if (data === undefined) {
      throw new Error('响应缺少 data');
    }
    // 兼容 data.list 与 data.detail_info.list 两种结构
    let items: UcFileItem[] = [];
    if (data.list !== undefined) {
      items = data.list;
    } else if (data.detail_info !== undefined && data.detail_info.list !== undefined) {
      items = data.detail_info.list;
    }

    const out: ShareFile[] = [];
    for (let i: number = 0; i < items.length; i++) {
      const item: UcFileItem = items[i];
      const file: ShareFile = UcApi.toShareFile(item);
      if (file.fid.length === 0) {
        continue;
      }
      const token: string = UcApi.str(item.share_fid_token);
      if (token.length > 0) {
        UcApi.fidTokens.set(UcApi.cacheKey(shareId, file.fid), token);
      }
      out.push(file);
    }
    return out;
  }

  /** 文件项 → ShareFile */
  private static toShareFile(item: UcFileItem): ShareFile {
    const file: ShareFile = new ShareFile();
    file.fid = UcApi.str(item.fid);
    let name: string = UcApi.str(item.file_name);
    if (name.length === 0) {
      name = UcApi.str(item.fname);
    }
    file.name = name;
    file.isDir = UcApi.bool(item.dir) || UcApi.num(item.isdir) === 1;
    file.size = UcApi.num(item.size);
    let modified: string = UcApi.str(item.updated_at);
    if (modified.length === 0) {
      modified = UcApi.str(item.modify_time);
    }
    file.updatedAt = UcApi.parseTime(modified);
    file.thumbnail = UcApi.str(item.thumbnail);
    file.childCount = 0;
    return file;
  }

  /** 通用请求头（分享 token / 列表用） */
  private static headers(cookie: string, jsonBody: boolean): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = UcApi.USER_AGENT;
    if (jsonBody) {
      headers['Content-Type'] = 'application/json';
    }
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    return headers;
  }

  /** 取链请求头：游客态换 uc-cloud-drive 客户端 UA + Sec-Ch-Ua，且不带 Cookie */
  private static requestHeaders(cookie: string, isGuest: boolean): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['Content-Type'] = 'application/json';
    if (isGuest) {
      headers['User-Agent'] = UcApi.GUEST_UA;
      headers['Sec-Ch-Ua'] = UcApi.GUEST_SEC_CH_UA;
      return headers;
    }
    headers['User-Agent'] = UcApi.USER_AGENT;
    headers['Cookie'] = cookie;
    return headers;
  }

  /** 统一发请求：网络层异常转成中文错误 */
  private static async send(req: HttpRequest, what: string): Promise<HttpResponse> {
    try {
      return await HttpClient.send(req);
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`UC ${what}请求失败：${e.message}`);
      throw new Error(`UC 网盘${what}请求失败，请检查网络后重试`);
    }
  }

  private static parseTokenResp(res: HttpResponse): UcTokenResp {
    if (res.text.length === 0) {
      throw new Error('请求失败：响应为空');
    }
    try {
      return JSON.parse(res.text) as UcTokenResp;
    } catch (err) {
      throw new Error(`响应解析失败（HTTP ${res.status}）`);
    }
  }

  private static parseListResp(res: HttpResponse): UcListResp {
    if (res.text.length === 0) {
      throw new Error('请求失败：响应为空');
    }
    try {
      return JSON.parse(res.text) as UcListResp;
    } catch (err) {
      throw new Error(`响应解析失败（HTTP ${res.status}）`);
    }
  }

  private static parseDownloadResp(res: HttpResponse): UcDownloadResp {
    if (res.text.length === 0) {
      throw new Error('获取下载链接失败：响应为空');
    }
    try {
      return JSON.parse(res.text) as UcDownloadResp;
    } catch (err) {
      throw new Error(`响应解析失败（HTTP ${res.status}）`);
    }
  }

  /** status≠200 即失败，透传服务端 message */
  private static ensureStatusOk(status: number | undefined, message: string | undefined): void {
    if (UcApi.num(status) === 200) {
      return;
    }
    const msg: string = UcApi.str(message);
    throw new Error(msg.length > 0 ? `UC 网盘：${msg}` : '请求失败');
  }

  /** 取链失败的服务端错误码 → 中文提示（错误码表对齐 panweb-parser 的 UC 适配器） */
  private static downloadError(isGuest: boolean, code: number, message: string): string {
    if (code === 31001) {
      return isGuest ? '该分享需要登录 UC 网盘后才能下载' : 'UC 网盘登录态已失效，请重新登录后再试';
    }
    if (code === 23018) {
      return '该文件超出游客可获取的大小上限，请先登录 UC 网盘再下载';
    }
    if (code === 14001) {
      return '分享已失效或提取码有误，请重新解析';
    }
    if (code === 41020) {
      return '文件令牌已过期，请重新解析分享';
    }
    return message.length > 0 ? `UC 网盘：${message}` : '获取下载链接失败';
  }

  /** 从响应 Set-Cookie 里取出游客态令牌，返回可直接当 Cookie 头用的 `__pugs=值`；没有则空串 */
  private static pugsFromSetCookie(setCookie: string): string {
    if (setCookie.length === 0) {
      return '';
    }
    const m: RegExpExecArray | null = UcApi.PUGS_RE.exec(setCookie);
    if (m === null) {
      return '';
    }
    return `__pugs=${m[1]}`;
  }

  /** updated_at → 毫秒时间戳；解析不出来给 0 */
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
    // 响应字段可能是数字，as 断言不做运行时转换，这里统一兜底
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
      const url = 'https://pc-api.uc.cn/1/clouddrive/member?pr=UCBrowser&fr=pc&fetch_subscribe=true&fetch_identity=true';
      const req = HttpRequest.get(url, UcApi.headers(cookie, false));
      const res = await HttpClient.send(req);
      if (!res.ok() || res.text.length === 0) {
        return null;
      }
      const resp = JSON.parse(res.text) as UcMemberResp;
      if (UcApi.num(resp.status) !== 200 || resp.data === undefined) {
        return null;
      }
      return new DriveQuota(UcApi.num(resp.data.use_capacity), UcApi.num(resp.data.total_capacity));
    } catch (e) {
      return null;
    }
  }

  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 UC 网盘');
    }
    const pdir = dirId.length > 0 ? dirId : UcApi.ROOT_FID;
    const url = `https://pc-api.uc.cn/1/clouddrive/file/sort?pr=UCBrowser&fr=pc` +
      `&pdir_fid=${encodeURIComponent(pdir)}&_page=1&_size=100&_fetch_total=1&_sort=file_type:asc,updated_at:desc`;
    const res = await HttpClient.send(HttpRequest.get(url, UcApi.headers(cookie, false)));
    const resp = UcApi.parseListResp(res);
    UcApi.ensureStatusOk(resp.status, resp.message);
    const items = resp.data?.list ?? [];
    const files: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const f = new ShareFile();
      f.fid = UcApi.str(it.fid);
      f.name = UcApi.str(it.file_name);
      f.isDir = UcApi.bool(it.dir);
      f.size = f.isDir ? 0 : UcApi.num(it.size);
      f.updatedAt = UcApi.parseTime(UcApi.str(it.updated_at));
      files.push(f);
    }
    return files;
  }

  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 UC 网盘');
    }
    const body = `{"fids":[${UcApi.jstr(fid)}]}`;
    const res = await HttpClient.send(
      HttpRequest.post(UcApi.DOWNLOAD_URL, body, UcApi.requestHeaders(cookie, false)));
    const resp = UcApi.parseDownloadResp(res);
    if (UcApi.num(resp.status) !== 200) {
      throw new Error(UcApi.downloadError(false, UcApi.num(resp.code), UcApi.str(resp.message)));
    }
    const items = resp.data ?? [];
    if (items.length === 0) {
      throw new Error('UC 网盘未返回下载链接');
    }
    const item = items[0];
    const url = UcApi.str(item.download_url);
    if (url.length === 0) {
      throw new Error('UC 网盘未返回有效下载链接');
    }
    const entry = new DownloadEntry();
    entry.name = UcApi.str(item.file_name);
    entry.url = url;
    entry.size = UcApi.num(item.size);
    entry.headers = {
      'User-Agent': UcApi.USER_AGENT,
      'Referer': UcApi.DOWNLOAD_REFERER,
      'Origin': UcApi.WEB_ORIGIN,
      'Cookie': cookie
    };
    return entry;
  }

  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 UC 网盘');
    }
    const pdir = parentId.length > 0 ? parentId : UcApi.ROOT_FID;
    const url = 'https://pc-api.uc.cn/1/clouddrive/file?pr=UCBrowser&fr=pc';
    const body = `{"pdir_fid":${UcApi.jstr(pdir)},"file_name":${UcApi.jstr(name)},"dir_path":"","dir_init_lock":false}`;
    const res = await HttpClient.send(HttpRequest.post(url, body, UcApi.headers(cookie, true)));
    const resp = UcApi.parseTokenResp(res);
    UcApi.ensureStatusOk(resp.status, resp.message);
  }

  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 UC 网盘');
    }
    const url = 'https://pc-api.uc.cn/1/clouddrive/file/rename?pr=UCBrowser&fr=pc';
    const body = `{"fid":${UcApi.jstr(fid)},"file_name":${UcApi.jstr(newName)}}`;
    const res = await HttpClient.send(HttpRequest.post(url, body, UcApi.headers(cookie, true)));
    const resp = UcApi.parseTokenResp(res);
    UcApi.ensureStatusOk(resp.status, resp.message);
  }

  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 UC 网盘');
    }
    const url = 'https://pc-api.uc.cn/1/clouddrive/file/delete?pr=UCBrowser&fr=pc';
    const body = `{"action_type":2,"filelist":[${UcApi.jstr(fid)}],"exclude_fids":[]}`;
    const res = await HttpClient.send(HttpRequest.post(url, body, UcApi.headers(cookie, true)));
    const resp = UcApi.parseTokenResp(res);
    UcApi.ensureStatusOk(resp.status, resp.message);
  }
}
