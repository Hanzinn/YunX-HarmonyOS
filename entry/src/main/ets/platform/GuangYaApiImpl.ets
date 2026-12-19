/*
 * YunX (云析) 鸿蒙版 - 光鸭云盘
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/network/{GuangYaApi,GuangYaConstants}.kt 与
 * data/repository/GuangYaResolveRepository.kt，只保留网盘分享主链路：
 *   resolveShare   → get_share_access_token（提取码换分享访问令牌）+ get_share_summary（标题）
 *                    + get_share_page_files_list（列根目录）
 *   listDir        → 每轮先重取分享令牌，再按 cursor 翻页 get_share_page_files_list
 *   getDownloadUrl → get_share_download_url（业务码 207 = 分享者未开放免登录下载）
 *
 * 按任务要求省略：账号密码/短信登录（signin / verification / signup / refresh）、人机验证、
 * 上传（get_res_center_token + OSS 直传 + 轮询）、转存 restore_share 与受限分享的临时目录
 * 转存/清理、改名/移动/删除、配额、创建分享、个人盘列目录、缩略图。
 *
 * 协议要点（对齐原实现）：
 *   1. 业务 API（assets/userres）统一带 did / dt / traceparent 三个设备头；
 *      未登录时 did 用本地生成的匿名设备 id（原实现的 publicDeviceId），必须有值。
 *   2. 分享相关接口全部匿名可用（不带 Authorization），令牌放在 body 的 accessToken 字段。
 *   3. 分享访问令牌会过期：原实现每次列目录/取链都重新换一枚，失败才退回旧令牌；这里沿用该行为。
 *   4. 翻页判定必须三级回落（hasMore → total 与游标偏移 → 本页满页且有游标），只看 hasMore
 *      会让服务端不返回该字段的大目录永远停在第 1 页。
 *   5. 登录态在本项目里以「账号 access token」形式存在（没有网页 Cookie 会话），
 *      故 cookie 参数按 access token 解释（支持裸 token 或 access_token=... 形式）。
 */

import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { SharePlatform } from '../model/Platform';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

// ---------- 响应/请求 JSON 结构 ----------

/** 各接口共有的业务状态字段 */
interface GyStatus {
  success?: boolean;
  code?: string | number;
  error?: string;
  msg?: string;
  message?: string;
  error_description?: string;
}

/** 分享摘要（标题） */
interface GySummaryData {
  title?: string;
  shareName?: string;
}

interface GySummaryResp extends GyStatus, GySummaryData {
  data?: GySummaryData;
}

/** 提取码换分享访问令牌 */
interface GyTokenData {
  accessToken?: string;
  access_token?: string;
}

interface GyTokenResp extends GyStatus, GyTokenData {
  data?: GyTokenData;
}

/** 列表项：光鸭不同接口/版本字段命名不统一，按出现频率全部列出来兜底 */
interface GyFileItem {
  fileId?: string;
  file_id?: string;
  id?: string;
  resId?: string;
  resourceId?: string;
  fileName?: string;
  name?: string;
  filename?: string;
  dirName?: string;
  title?: string;
  fileSize?: string | number;
  size?: string | number;
  file_size?: string | number;
  resType?: string | number;
  dirType?: string | number;
  isDir?: boolean;
  isdir?: boolean;
  dir?: boolean;
  isFolder?: boolean;
  folder?: boolean;
  type?: string | number;
  fileType?: string | number;
  parentId?: string;
  parentFileId?: string;
  parent_id?: string;
  updatedAt?: string | number;
  updateAt?: string | number;
  updated_at?: string | number;
  updateTime?: string | number;
  mtime?: string | number;
  utime?: string | number;
  createdAt?: string | number;
  createTime?: string | number;
  ctime?: string | number;
}

/** 列表页：数组字段名有 list/items/files/records/content 多种 */
interface GyFileListData {
  list?: GyFileItem[];
  items?: GyFileItem[];
  files?: GyFileItem[];
  records?: GyFileItem[];
  content?: GyFileItem[];
  cursor?: string | number;
  hasMore?: boolean;
  total?: string | number;
  totalCount?: string | number;
}

interface GyFileListResp extends GyStatus, GyFileListData {
  data?: GyFileListData;
}

/** 分享取下载地址 */
interface GyDownloadData {
  signedURL?: string;
  signedUrl?: string;
  downloadUrl?: string;
  download_url?: string;
  url?: string;
  cdnUrl?: string;
  size?: string | number;
  fileName?: string;
  name?: string;
}

interface GyDownloadResp extends GyStatus, GyDownloadData {
  data?: GyDownloadData;
}

/** 账号信息（仅登录态校验用，取 sub/user_id 是否存在） */
interface GyUserMeResp extends GyStatus {
  sub?: string;
  user_id?: string;
  userId?: string;
  nickname?: string;
}

/** 容量信息（POST /assets/v1/get_assets） */
interface GyQuotaData {
  totalSpaceSize?: string | number;
  usedSpaceSize?: string | number;
}

interface GyQuotaResp extends GyStatus, GyQuotaData {
  data?: GyQuotaData;
}

/** 异步任务（重命名/删除）状态：data.status 0/1 处理中，2 成功，3 失败 */
interface GyTaskDetail {
  code?: string | number;
  msg?: string;
}

interface GyActionData {
  taskId?: string;
  status?: string | number;
  detail?: GyTaskDetail;
  fileId?: string;
  id?: string;
  resType?: string | number;
}

interface GyActionResp extends GyStatus, GyActionData {
  data?: GyActionData;
}

// ---------- 请求体结构 ----------

interface GyAccessTokenReq {
  shareId: string;
  code: string;
}

interface GySummaryReq {
  shareId: string;
}

interface GyShareFilesReq {
  parentId: string;
  pageSize: number;
  orderBy: number;
  sortType: number;
  accessToken: string;
  /** 网页端的游标是数值偏移，只有非数字游标才当字符串发 */
  cursor?: number | string;
}

interface GyShareDownloadReq {
  fileId: string;
  accessToken: string;
}

/**
 * pwdId 的语义（NetdiskApi 只回传一个字符串，所以两段信息要打包）：
 *   "<分享访问令牌>|<提取码>"
 * 令牌会过期，listDir / getDownloadUrl 需要提取码重新换取新令牌（对齐 Android freshShareToken），
 * 因此必须把提取码一起带下去；令牌与提取码都不会包含 '|'。
 */
class GySession {
  token: string = '';
  pwd: string = '';
}

/** 分享列目录的一页 */
class GyPage {
  files: ShareFile[] = [];
  /** 下一页游标；空串表示没有更多 */
  next: string = '';
}

/**
 * 光鸭云盘实现。
 *
 * 分享解析与下载列目录均为匿名接口（原实现同样不要求登录），因此 listDir / resolveShare 在
 * 空 Cookie 下也可用；只有「受限分享」（业务码 207）才需要登录后转存，本实现按任务要求省略
 * 转存链路，遇到 207 抛出明确的中文提示。
 */
export class GuangYaApi implements NetdiskApi, PersonalDriveApi {
  // ---- 常量（对齐 GuangYaConstants.kt） ----
  private static readonly CLIENT_ID: string = 'aMe-8VSlkrbQXpUR';
  private static readonly WEB_SITE: string = 'https://www.guangyapan.com';
  private static readonly DOWNLOAD_REFERER: string = 'https://www.guangyapan.com/';
  private static readonly WEB_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/131.0.0.0 Safari/537.36';
  private static readonly CLIENT_VERSION: string = '0.0.1';
  private static readonly SDK_VERSION: string = '9.1.3';
  private static readonly PROTOCOL_VERSION: string = '301';
  private static readonly DEVICE_MODEL: string = 'chrome%2F131.0.0.0';
  private static readonly DEVICE_NAME: string = 'PC-Chrome';
  private static readonly OS_VERSION: string = 'Win32';
  private static readonly PLATFORM_VERSION: string = '1';
  private static readonly SHARE_SUMMARY: string = 'https://api.guangyapan.com/userres/v1/get_share_summary';
  private static readonly SHARE_ACCESS_TOKEN: string =
    'https://api.guangyapan.com/userres/v1/get_share_access_token';
  private static readonly SHARE_FILES: string =
    'https://api.guangyapan.com/userres/v1/get_share_page_files_list';
  private static readonly SHARE_DOWNLOAD: string =
    'https://api.guangyapan.com/userres/v1/get_share_download_url';
  private static readonly GET_ASSETS: string = 'https://api.guangyapan.com/assets/v1/get_assets';
  private static readonly FILE_LIST: string =
    'https://api.guangyapan.com/userres/v1/file/get_file_list';
  private static readonly CREATE_DIR: string =
    'https://api.guangyapan.com/userres/v1/file/create_dir';
  private static readonly FILE_RENAME: string =
    'https://api.guangyapan.com/userres/v1/file/rename';
  private static readonly FILE_DELETE: string =
    'https://api.guangyapan.com/userres/v1/file/delete_file';
  private static readonly RES_DOWNLOAD: string =
    'https://api.guangyapan.com/userres/v1/get_res_download_url';
  private static readonly TASK_STATUS: string =
    'https://api.guangyapan.com/userres/v1/get_task_status';
  private static readonly MAX_TASK_POLLS: number = 40;
  private static readonly USER_ME: string = 'https://account.guangyapan.com/v1/user/me';
  /** 分享页大小（原实现 100） */
  private static readonly PAGE_SIZE: number = 100;
  /** 翻页封顶，防服务端游标异常死循环 */
  private static readonly MAX_PAGES: number = 1000;
  /** 分享标题兜底文案（原实现取 AppStrings.er_guangya_share_title） */
  private static readonly DEFAULT_TITLE: string = '光鸭云盘分享';
  /** 业务码 207：分享者未开启免登录下载 */
  private static readonly CODE_SHARE_RESTRICTED: string = '207';

  /**
   * 业务 API 的 did 设备头。
   * 原实现优先用登录设备的 deviceId，未登录时用进程内生成的 publicDeviceId；这里没有账号仓库，
   * 统一用实例内生成的一个 32 位十六进制设备 id（每次启动变化，仅作匿名设备标识）。
   */
  private deviceId: string = '';
  /** 账号 API 的 X-Device-Sign：wdi10.<deviceId><32 位十六进制> */
  private deviceSign: string = '';

  constructor() {
    this.deviceId = GuangYaApi.newDeviceId();
    this.deviceSign = GuangYaApi.newDeviceSign(this.deviceId);
  }

  platform(): SharePlatform {
    return SharePlatform.GUANGYA;
  }

  /**
   * 光鸭没有「网页登录后抓 Cookie」的流程（原实现是账号密码/短信登录换 token），
   * 登录页给出官网地址，供后续做 Web 登录兜底。
   */
  loginUrl(): string {
    return GuangYaApi.WEB_SITE;
  }

  cookieDomain(): string {
    return GuangYaApi.WEB_SITE;
  }

  /** 登录态校验：cookie 里能取到 access token，且 /v1/user/me 返回成功 */
  async checkLogin(cookie: string): Promise<boolean> {
    const token: string = GuangYaApi.accessTokenOfCookie(cookie);
    if (token.length === 0) {
      return false;
    }
    try {
      const headers: Record<string, string> = this.accountHeaders(token);
      const res: HttpResponse = await HttpClient.send(HttpRequest.get(GuangYaApi.USER_ME, headers));
      const text: string = res.text;
      if (text.trim().length === 0) {
        return false;
      }
      const resp: GyUserMeResp | null = GuangYaApi.parseUserMeResponse(text);
      if (resp === null) {
        return false;
      }
      return GuangYaApi.isSuccess(resp);
    } catch (err) {
      Log.warn(`光鸭登录态校验失败：${GuangYaApi.errorText(err as Object)}`);
      return false;
    }
  }

  /**
   * 打开分享：提取码换分享访问令牌 → 取标题 → 列根目录。
   * 分享链接里的提取码由 ShareLinkParser 解析后作为 pwd 传入；为空表示无提取码分享。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const id: string = shareId.trim();
    if (id.length === 0) {
      throw new Error('光鸭分享链接无效：缺少 shareId');
    }
    const code: string = pwd.trim();
    const token: string = await this.fetchShareAccessToken(id, code);
    const title: string = await this.fetchShareTitle(id);
    const files: ShareFile[] = await this.listShareDir(token, '');
    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.GUANGYA;
    detail.shareId = id;
    detail.pwdId = GuangYaApi.packPwdId(token, code);
    detail.title = title.length > 0 ? title : GuangYaApi.DEFAULT_TITLE;
    detail.files = files;
    return detail;
  }

  /**
   * 列目录。每轮先重取分享令牌（令牌会过期，原实现同样每次重取，失败才退回 pwdId 里那枚），
   * 再按 cursor 翻页。
   *
   * @param pwdId resolveShare 回传的 "<令牌>|<提取码>"
   * @param dirId 目录 fid；空串或 "0" 表示根目录
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const id: string = shareId.trim();
    if (id.length === 0) {
      throw new Error('光鸭分享链接无效：缺少 shareId');
    }
    const session: GySession = GuangYaApi.unpackPwdId(pwdId);
    const token: string = await this.refreshShareToken(id, session.pwd, session.token);
    const dir: string = dirId.trim();
    const parentId: string = dir === '0' ? '' : dir;
    return await this.listShareDir(token, parentId);
  }

  /**
   * 分享取下载地址。分享未开放免登录下载时服务端回业务码 207，原实现会转存到临时目录再取个人盘
   * 直链；按任务要求本实现不含转存链路，遇到 207 直接抛中文错误。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const id: string = shareId.trim();
    const fileId: string = fid.trim();
    if (id.length === 0 || fileId.length === 0) {
      throw new Error('光鸭下载参数不完整：缺少分享 ID 或文件 ID');
    }
    const session: GySession = GuangYaApi.unpackPwdId(pwdId);
    const token: string = await this.refreshShareToken(id, session.pwd, session.token);

    const body: GyShareDownloadReq = { fileId: fileId, accessToken: token };
    const raw: string = await this.postBusiness(GuangYaApi.SHARE_DOWNLOAD, JSON.stringify(body), '',
      '分享下载地址');
    const resp: GyDownloadResp | null = GuangYaApi.parseDownloadResponse(raw);
    if (resp === null) {
      throw new Error('光鸭取下载地址失败：响应格式异常');
    }
    if (GuangYaApi.text(resp.code) === GuangYaApi.CODE_SHARE_RESTRICTED) {
      throw new Error('该分享未开放免登录下载（业务码 207）：需要在光鸭账号下转存后再下载，'
        + '本实现未包含转存链路');
    }
    GuangYaApi.checkBusiness(resp, '获取分享下载地址');
    const data: GyDownloadData = resp.data !== undefined && resp.data !== null ? resp.data : resp;
    const url: string = GuangYaApi.first([
      GuangYaApi.text(data.signedURL), GuangYaApi.text(data.signedUrl),
      GuangYaApi.text(data.downloadUrl), GuangYaApi.text(data.download_url),
      GuangYaApi.text(data.url), GuangYaApi.text(data.cdnUrl)
    ]);
    if (url.length === 0) {
      throw new Error('光鸭未返回可用的下载地址（分享可能已失效）');
    }
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = GuangYaApi.first([GuangYaApi.text(data.fileName), GuangYaApi.text(data.name)]);
    entry.url = url;
    entry.size = GuangYaApi.num(data.size, -1);
    // 光鸭直链有防盗链：缺 Referer / UA 会被拒绝（原实现同一套头）
    entry.headers['User-Agent'] = GuangYaApi.WEB_UA;
    entry.headers['Referer'] = GuangYaApi.DOWNLOAD_REFERER;
    return entry;
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  /** 空间容量：POST /assets/v1/get_assets（data.totalSpaceSize / usedSpaceSize，单位字节） */
  async getQuota(cookie: string): Promise<DriveQuota | null> {
    const token: string = GuangYaApi.accessTokenOfCookie(cookie);
    if (token.length === 0) {
      return null;
    }
    try {
      const raw: string = await this.postBusiness(GuangYaApi.GET_ASSETS, '{}', token, '查询空间容量');
      let resp: GyQuotaResp;
      try {
        resp = JSON.parse(raw) as GyQuotaResp;
      } catch (err) {
        return null;
      }
      if (!GuangYaApi.isSuccess(resp)) {
        return null;
      }
      const data: GyQuotaData = resp.data !== undefined && resp.data !== null ? resp.data : resp;
      const total: number = GuangYaApi.num(data.totalSpaceSize, 0);
      const used: number = GuangYaApi.num(data.usedSpaceSize, 0);
      if (total <= 0) {
        return null;
      }
      return new DriveQuota(used, total);
    } catch (err) {
      return null;
    }
  }

  /**
   * 个人盘列目录：POST /userres/v1/file/get_file_list
   * body { parentId, pageSize:100, orderBy:0, sortType:0, page }；根目录 parentId 传空串。
   */
  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    const token: string = this.requirePersonalToken(cookie);
    const parent: string = GuangYaApi.parentIdOf(dirId);
    const all: ShareFile[] = [];
    const seen: Map<string, boolean> = new Map<string, boolean>();
    for (let page: number = 0; page < GuangYaApi.MAX_PAGES; page++) {
      const body: string = `{"parentId":${JSON.stringify(parent)},"pageSize":100,` +
        `"orderBy":0,"sortType":0,"page":${page}}`;
      const raw: string = await this.postBusiness(GuangYaApi.FILE_LIST, body, token, '个人盘文件列表');
      const resp: GyFileListResp | null = GuangYaApi.parseFileListResponse(raw);
      if (resp === null) {
        throw new Error('光鸭个人盘文件列表响应格式异常');
      }
      GuangYaApi.checkBusiness(resp, '获取个人盘文件列表');
      let data: GyFileListData = resp;
      if (resp.data !== undefined && resp.data !== null) {
        data = resp.data;
      }
      const items: GyFileItem[] = GuangYaApi.listOf(data);
      let added: number = 0;
      for (let i: number = 0; i < items.length; i++) {
        const file: ShareFile = GuangYaApi.mapFile(items[i]);
        if (file.fid.length === 0 || seen.has(file.fid)) {
          continue;
        }
        seen.set(file.fid, true);
        all.push(file);
        added++;
      }
      const totalRaw: string | number | undefined = data.total !== undefined && data.total !== null
        ? data.total : data.totalCount;
      const total: number = GuangYaApi.num(totalRaw, 0);
      if (added === 0 || items.length < 100 || (total > 0 && all.length >= total)) {
        break;
      }
    }
    return all;
  }

  /** 个人盘直链：POST /userres/v1/get_res_download_url（body fileId） */
  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    const token: string = this.requirePersonalToken(cookie);
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('光鸭下载参数不完整：缺少文件 ID');
    }
    const body: string = `{"fileId":${JSON.stringify(fileId)}}`;
    const raw: string = await this.postBusiness(GuangYaApi.RES_DOWNLOAD, body, token, '个人盘下载地址');
    const resp: GyDownloadResp | null = GuangYaApi.parseDownloadResponse(raw);
    if (resp === null) {
      throw new Error('光鸭个人盘下载地址响应格式异常');
    }
    GuangYaApi.checkBusiness(resp, '获取个人盘下载地址');
    const data: GyDownloadData = resp.data !== undefined && resp.data !== null ? resp.data : resp;
    const url: string = GuangYaApi.first([
      GuangYaApi.text(data.signedURL), GuangYaApi.text(data.signedUrl),
      GuangYaApi.text(data.downloadUrl), GuangYaApi.text(data.download_url),
      GuangYaApi.text(data.url), GuangYaApi.text(data.cdnUrl)
    ]);
    if (url.length === 0) {
      throw new Error('光鸭未返回可用的下载地址（请确认文件权限或稍后重试）');
    }
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = GuangYaApi.first([
      GuangYaApi.text(data.fileName), GuangYaApi.text(data.name), fileId
    ]);
    entry.url = url;
    entry.size = GuangYaApi.num(data.size, -1);
    entry.headers['User-Agent'] = GuangYaApi.WEB_UA;
    entry.headers['Referer'] = GuangYaApi.DOWNLOAD_REFERER;
    return entry;
  }

  /** 新建文件夹：POST /userres/v1/file/create_dir（failIfNameExist=true） */
  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    const token: string = this.requirePersonalToken(cookie);
    const folderName: string = name.trim();
    if (folderName.length === 0) {
      throw new Error('文件夹名称不能为空');
    }
    const body: string = `{"parentId":${JSON.stringify(GuangYaApi.parentIdOf(parentId))},` +
      `"dirName":${JSON.stringify(folderName)},"failIfNameExist":true}`;
    const raw: string = await this.postBusiness(GuangYaApi.CREATE_DIR, body, token, '新建文件夹');
    const resp: GyActionResp = GuangYaApi.parseActionResponse(raw);
    GuangYaApi.checkBusiness(resp, '新建文件夹');
  }

  /** 重命名：POST /userres/v1/file/rename（可能返回 taskId，需要轮询） */
  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    const token: string = this.requirePersonalToken(cookie);
    const fileId: string = fid.trim();
    const name: string = newName.trim();
    if (fileId.length === 0) {
      throw new Error('光鸭重命名参数不完整：缺少文件 ID');
    }
    if (name.length === 0) {
      throw new Error('新名称不能为空');
    }
    const body: string = `{"fileId":${JSON.stringify(fileId)},"newName":${JSON.stringify(name)}}`;
    const raw: string = await this.postBusiness(GuangYaApi.FILE_RENAME, body, token, '重命名');
    const resp: GyActionResp = GuangYaApi.parseActionResponse(raw);
    GuangYaApi.checkBusiness(resp, '重命名');
    await this.waitTask(resp, token, '重命名');
  }

  /** 删除：POST /userres/v1/file/delete_file（body fileIds，可能返回 taskId） */
  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    const token: string = this.requirePersonalToken(cookie);
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('光鸭删除参数不完整：缺少文件 ID');
    }
    const body: string = `{"fileIds":[${JSON.stringify(fileId)}]}`;
    const raw: string = await this.postBusiness(GuangYaApi.FILE_DELETE, body, token, '删除文件');
    const resp: GyActionResp = GuangYaApi.parseActionResponse(raw);
    GuangYaApi.checkBusiness(resp, '删除文件');
    await this.waitTask(resp, token, '删除文件');
  }

  private requirePersonalToken(cookie: string): string {
    const token: string = GuangYaApi.accessTokenOfCookie(cookie);
    if (token.length === 0) {
      throw new Error('请先登录光鸭云盘并保存 access token');
    }
    return token;
  }

  /** 等待异步任务完成；无 taskId 视为同步成功 */
  private async waitTask(resp: GyActionResp, token: string, what: string): Promise<void> {
    let taskId: string = GuangYaApi.text(resp.taskId);
    if (taskId.length === 0 && resp.data !== undefined && resp.data !== null) {
      taskId = GuangYaApi.text(resp.data.taskId);
    }
    if (taskId.length === 0) {
      return;
    }
    for (let attempt: number = 0; attempt < GuangYaApi.MAX_TASK_POLLS; attempt++) {
      await GuangYaApi.sleep(600);
      const body: string = `{"taskId":${JSON.stringify(taskId)}}`;
      const raw: string = await this.postBusiness(GuangYaApi.TASK_STATUS, body, token, '查询任务状态');
      const statusResp: GyActionResp = GuangYaApi.parseActionResponse(raw);
      GuangYaApi.checkBusiness(statusResp, '查询任务状态');
      const data: GyActionData = statusResp.data !== undefined && statusResp.data !== null
        ? statusResp.data : statusResp;
      const statusValue: string | number | undefined = data.status !== undefined && data.status !== null
        ? data.status : statusResp.status;
      const status: number = GuangYaApi.num(statusValue, -1);
      if (status === 2) {
        const detail: GyTaskDetail | undefined = data.detail !== undefined && data.detail !== null
          ? data.detail : statusResp.detail;
        if (detail !== undefined && detail !== null) {
          const code: string = GuangYaApi.text(detail.code);
          if (code.length > 0 && code !== '0') {
            const msg: string = GuangYaApi.text(detail.msg);
            throw new Error(`光鸭${what}失败：${msg.length > 0 ? msg : `错误码 ${code}`}`);
          }
        }
        return;
      }
      if (status === 3 || status === -1) {
        const detail: GyTaskDetail | undefined = data.detail !== undefined && data.detail !== null
          ? data.detail : statusResp.detail;
        const msg: string = detail !== undefined && detail !== null ? GuangYaApi.text(detail.msg) : '';
        throw new Error(`光鸭${what}失败：${msg.length > 0 ? msg : '服务端任务失败'}`);
      }
      if (status !== 0 && status !== 1) {
        throw new Error(`光鸭${what}返回未知任务状态，请刷新列表确认`);
      }
    }
    throw new Error(`光鸭${what}仍在处理中，请稍后刷新确认`);
  }

  // ---------- 分享链路内部实现 ----------

  /** 按 cursor 翻完一个目录（每轮沿用同一枚令牌，对齐原实现「翻页途中不换令牌」） */
  private async listShareDir(token: string, parentId: string): Promise<ShareFile[]> {
    const all: ShareFile[] = [];
    // 用 Map 当去重集合：本工程其它实现（DownloadEngine / Quark / UC）已确认 Map 可用
    const seen: Map<string, boolean> = new Map<string, boolean>();
    let cursor: string = '';
    let page: number = 0;
    while (page < GuangYaApi.MAX_PAGES) {
      const result: GyPage = await this.fetchSharePage(token, parentId, cursor);
      for (let i = 0; i < result.files.length; i++) {
        const file: ShareFile = result.files[i];
        if (file.fid.length === 0) {
          continue;
        }
        if (seen.get(file.fid) === undefined) {
          seen.set(file.fid, true);
          all.push(file);
        }
      }
      page++;
      if (result.next.length === 0) {
        break;
      }
      cursor = result.next;
    }
    return all;
  }

  /**
   * 单页列目录：get_share_page_files_list（匿名）。
   * 返回本页文件 + 下一页游标（空串 = 没有更多）。
   */
  private async fetchSharePage(token: string, parentId: string, cursor: string): Promise<GyPage> {
    const body: GyShareFilesReq = {
      parentId: parentId,
      pageSize: GuangYaApi.PAGE_SIZE,
      orderBy: 0,
      sortType: 0,
      accessToken: token
    };
    if (cursor.length > 0) {
      body.cursor = GuangYaApi.isDigits(cursor) ? Number.parseInt(cursor, 10) : cursor;
    }
    const raw: string = await this.postBusiness(GuangYaApi.SHARE_FILES, JSON.stringify(body), '',
      '分享文件列表');
    const resp: GyFileListResp | null = GuangYaApi.parseFileListResponse(raw);
    if (resp === null) {
      throw new Error('光鸭分享文件列表失败：响应格式异常');
    }
    GuangYaApi.checkBusiness(resp, '获取分享文件列表');
    const page: GyPage = new GyPage();
    const data: GyFileListData = resp.data !== undefined && resp.data !== null ? resp.data : resp;
    const items: GyFileItem[] = GuangYaApi.listOf(data);
    for (let i = 0; i < items.length; i++) {
      page.files.push(GuangYaApi.mapFile(items[i]));
    }
    const next: string = GuangYaApi.text(data.cursor);
    page.next = GuangYaApi.hasMore(data, next, page.files.length) ? next : '';
    return page;
  }

  /**
   * 翻页判定三级回落（网页端 more 的口径）：
   *   ① 有 hasMore 就听它的；② 没有 hasMore 但有 total，就用「下一页游标的数值偏移 < total」；
   *   ③ 两者都没有，才退回「本页满 100 条且给了游标」。
   * 只看 hasMore 时，服务端不返回该字段会让大目录永远停在第 1 页。
   */
  private static hasMore(data: GyFileListData, next: string, count: number): boolean {
    if (data.hasMore !== undefined && data.hasMore !== null) {
      return data.hasMore;
    }
    if (data.total !== undefined && data.total !== null) {
      const total: number = GuangYaApi.num(data.total, 0);
      const offset: number = next.length > 0 && GuangYaApi.isDigits(next)
        ? Number.parseInt(next, 10)
        : count;
      return total > 0 && offset < total;
    }
    return count >= GuangYaApi.PAGE_SIZE && next.length > 0;
  }

  /** 提取码换分享访问令牌；业务码 209 = 提取码错误 */
  private async fetchShareAccessToken(shareId: string, code: string): Promise<string> {
    const body: GyAccessTokenReq = { shareId: shareId, code: code };
    const raw: string = await this.postBusiness(GuangYaApi.SHARE_ACCESS_TOKEN, JSON.stringify(body), '',
      '分享访问令牌');
    const resp: GyTokenResp | null = GuangYaApi.parseTokenResponse(raw);
    if (resp === null) {
      throw new Error('光鸭获取分享访问令牌失败：响应格式异常');
    }
    GuangYaApi.checkBusiness(resp, '获取分享访问令牌');
    const data: GyTokenData = resp.data !== undefined && resp.data !== null ? resp.data : resp;
    const token: string = GuangYaApi.first([
      GuangYaApi.text(data.accessToken), GuangYaApi.text(data.access_token)
    ]);
    if (token.length === 0) {
      throw new Error('光鸭分享链接无效或提取码错误：未拿到分享访问令牌');
    }
    return token;
  }

  /** 分享标题；失败返回空串（调用方用兜底文案） */
  private async fetchShareTitle(shareId: string): Promise<string> {
    const body: GySummaryReq = { shareId: shareId };
    try {
      const raw: string = await this.postBusiness(GuangYaApi.SHARE_SUMMARY, JSON.stringify(body), '',
        '分享摘要');
      const resp: GySummaryResp | null = GuangYaApi.parseSummaryResponse(raw);
      if (resp === null || !GuangYaApi.isSuccess(resp)) {
        return '';
      }
      const data: GySummaryData = resp.data !== undefined && resp.data !== null ? resp.data : resp;
      return GuangYaApi.first([
        GuangYaApi.text(data.title), GuangYaApi.text(data.shareName),
        GuangYaApi.text(resp.title), GuangYaApi.text(resp.shareName)
      ]);
    } catch (err) {
      Log.warn(`光鸭分享摘要失败：${GuangYaApi.errorText(err as Object)}`);
      return '';
    }
  }

  /**
   * 重取分享访问令牌；失败时退回 pwdId 里那枚（至少还能再试一次，对齐原实现 freshShareToken）。
   * 旧令牌也没有时把原始错误抛给调用方（提取码错误之类的提示更有用）。
   */
  private async refreshShareToken(shareId: string, pwd: string, fallback: string): Promise<string> {
    try {
      return await this.fetchShareAccessToken(shareId, pwd);
    } catch (err) {
      const message: string = GuangYaApi.errorText(err as Object);
      if (fallback.length > 0) {
        Log.warn(`光鸭重取分享令牌失败，沿用旧令牌：${message}`);
        return fallback;
      }
      throw new Error(message);
    }
  }

  // ---------- 请求层 ----------

  /** 业务 API POST（assets / userres）：带 did / dt / traceparent，令牌只放 body */
  private async postBusiness(url: string, body: string, token: string, what: string): Promise<string> {
    const headers: Record<string, string> = this.businessHeaders(token);
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.post(url, body, headers));
    } catch (err) {
      // 网络层异常（DNS/连接/证书）原是英文 BusinessError，统一包成中文
      throw new Error(`光鸭${what}网络请求失败：${GuangYaApi.errorText(err as Object)}`);
    }
    const text: string = res.text;
    if (text.trim().length === 0) {
      if (res.status < 200 || res.status >= 300) {
        throw new Error(`光鸭${what}请求失败：HTTP ${res.status}`);
      }
      throw new Error(`光鸭${what}返回空响应`);
    }
    return text;
  }

  /** 业务 API 公共头（文档 §1.3）：did/dt/traceparent 三个设备头缺一不可 */
  private businessHeaders(token: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['Accept'] = 'application/json, text/plain, */*';
    headers['Content-Type'] = 'application/json';
    headers['User-Agent'] = GuangYaApi.WEB_UA;
    headers['Origin'] = GuangYaApi.WEB_SITE;
    headers['Referer'] = GuangYaApi.DOWNLOAD_REFERER;
    headers['dt'] = '4';
    headers['traceparent'] = GuangYaApi.newTraceparent();
    if (this.deviceId.length > 0) {
      headers['did'] = this.deviceId;
    }
    if (token.length > 0) {
      headers['Authorization'] = `Bearer ${token}`;
    }
    return headers;
  }

  /** 账号 API 公共头（文档 §1.3）：一整套 X-Device-*，其中 Id / Sign 需要 URL 编码 */
  private accountHeaders(token: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['X-Client-Id'] = GuangYaApi.CLIENT_ID;
    headers['X-Client-Version'] = GuangYaApi.CLIENT_VERSION;
    headers['X-Device-Id'] = HttpClient.enc(GuangYaApi.deviceIdFromSign(this.deviceSign, this.deviceId));
    headers['X-Device-Model'] = GuangYaApi.DEVICE_MODEL;
    headers['X-Device-Name'] = GuangYaApi.DEVICE_NAME;
    headers['X-Device-Sign'] = HttpClient.enc(this.deviceSign);
    headers['X-Os-Version'] = GuangYaApi.OS_VERSION;
    headers['X-Platform-Version'] = GuangYaApi.PLATFORM_VERSION;
    headers['X-Protocol-Version'] = GuangYaApi.PROTOCOL_VERSION;
    headers['X-Sdk-Version'] = GuangYaApi.SDK_VERSION;
    headers['Accept'] = 'application/json, text/plain, */*';
    headers['Origin'] = GuangYaApi.WEB_SITE;
    headers['Referer'] = GuangYaApi.DOWNLOAD_REFERER;
    headers['Accept-Language'] = 'zh-CN';
    headers['User-Agent'] = GuangYaApi.WEB_UA;
    if (token.length > 0) {
      headers['Authorization'] = `Bearer ${token}`;
    }
    return headers;
  }

  // ---------- 响应解析 ----------

  private static parseSummaryResponse(raw: string): GySummaryResp | null {
    let resp: GySummaryResp | null = null;
    try {
      resp = JSON.parse(raw) as GySummaryResp;
    } catch (err) {
      Log.warn(`光鸭分享摘要响应不是合法 JSON：${GuangYaApi.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseTokenResponse(raw: string): GyTokenResp | null {
    let resp: GyTokenResp | null = null;
    try {
      resp = JSON.parse(raw) as GyTokenResp;
    } catch (err) {
      Log.warn(`光鸭分享令牌响应不是合法 JSON：${GuangYaApi.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseFileListResponse(raw: string): GyFileListResp | null {
    let resp: GyFileListResp | null = null;
    try {
      resp = JSON.parse(raw) as GyFileListResp;
    } catch (err) {
      Log.warn(`光鸭文件列表响应不是合法 JSON：${GuangYaApi.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseDownloadResponse(raw: string): GyDownloadResp | null {
    let resp: GyDownloadResp | null = null;
    try {
      resp = JSON.parse(raw) as GyDownloadResp;
    } catch (err) {
      Log.warn(`光鸭下载地址响应不是合法 JSON：${GuangYaApi.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseUserMeResponse(raw: string): GyUserMeResp | null {
    let resp: GyUserMeResp | null = null;
    try {
      resp = JSON.parse(raw) as GyUserMeResp;
    } catch (err) {
      Log.warn(`光鸭账号信息响应不是合法 JSON：${GuangYaApi.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseActionResponse(raw: string): GyActionResp {
    try {
      return JSON.parse(raw) as GyActionResp;
    } catch (err) {
      throw new Error('光鸭个人盘响应格式异常');
    }
  }

  /** 个人盘根目录 parentId 传空串（原有 root / 0 / / 等写法都归一化成空串） */
  private static parentIdOf(dirId: string): string {
    const id: string = dirId.trim();
    if (id.length === 0 || id === '0' || id === '/' || id === 'root' || id === 'guangya_root') {
      return '';
    }
    return id;
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), ms);
    });
  }

  /** 成功判定：success 非 false、error 为空、code 为空或 "0" */
  private static isSuccess(status: GyStatus): boolean {
    if (status.success === false) {
      return false;
    }
    if (GuangYaApi.text(status.error).length > 0) {
      return false;
    }
    const code: string = GuangYaApi.text(status.code);
    return code.length === 0 || code === '0';
  }

  /** 业务失败 → 中文错误（业务码映射照抄原实现，其余用服务端文案） */
  private static checkBusiness(status: GyStatus, what: string): void {
    if (GuangYaApi.isSuccess(status)) {
      return;
    }
    const code: string = GuangYaApi.text(status.code);
    if (code === '209') {
      throw new Error('光鸭分享提取码错误或已失效（209）');
    }
    if (code === '200' || code === '201' || code === '202') {
      throw new Error(`光鸭分享不存在或已失效（${code}）`);
    }
    if (code === '205' || code === '206' || code === GuangYaApi.CODE_SHARE_RESTRICTED || code === '504') {
      throw new Error(`光鸭分享未开放下载（${code}）`);
    }
    if (code === '157') {
      throw new Error('光鸭网盘空间不足（157）');
    }
    const serverMsg: string = GuangYaApi.first([
      GuangYaApi.text(status.msg), GuangYaApi.text(status.message),
      GuangYaApi.text(status.error_description), GuangYaApi.text(status.error)
    ]);
    if (serverMsg.length > 0) {
      throw new Error(`光鸭${what}失败：${serverMsg}（错误码 ${code}）`);
    }
    throw new Error(`光鸭${what}失败（错误码 ${code}）`);
  }

  /** 数组字段名兜底：list / items / files / records / content */
  private static listOf(data: GyFileListData): GyFileItem[] {
    if (data.list !== undefined && data.list !== null) {
      return data.list;
    }
    if (data.items !== undefined && data.items !== null) {
      return data.items;
    }
    if (data.files !== undefined && data.files !== null) {
      return data.files;
    }
    if (data.records !== undefined && data.records !== null) {
      return data.records;
    }
    if (data.content !== undefined && data.content !== null) {
      return data.content;
    }
    return [];
  }

  /**
   * 列表项 → ShareFile。
   * 目录判定照抄原实现：resType 2=目录 / 1=文件优先，否则看 isDir 家族字段、dirName、type、
   * fileType，最后退回「名字里没有点且 dirType == 1」。
   */
  private static mapFile(item: GyFileItem): ShareFile {
    const fid: string = GuangYaApi.first([
      GuangYaApi.text(item.fileId), GuangYaApi.text(item.file_id), GuangYaApi.text(item.id),
      GuangYaApi.text(item.resId), GuangYaApi.text(item.resourceId)
    ]);
    const name: string = GuangYaApi.first([
      GuangYaApi.text(item.fileName), GuangYaApi.text(item.name), GuangYaApi.text(item.filename),
      GuangYaApi.text(item.dirName), GuangYaApi.text(item.title)
    ]);
    const size: number =
      GuangYaApi.num(GuangYaApi.firstNumber([item.fileSize, item.size, item.file_size], 0), 0);
    const isDir: boolean = GuangYaApi.isDirectory(item, name);
    const file: ShareFile = ShareFile.of(fid, name, isDir, isDir ? 0 : size);
    file.updatedAt = GuangYaApi.timeOf(item);
    return file;
  }

  private static isDirectory(item: GyFileItem, name: string): boolean {
    const resType: string = GuangYaApi.text(item.resType);
    if (resType === '2') {
      return true;
    }
    if (resType === '1') {
      return false;
    }
    if (item.isDir === true || item.isdir === true || item.dir === true
      || item.isFolder === true || item.folder === true) {
      return true;
    }
    if (GuangYaApi.text(item.dirName).length > 0) {
      return true;
    }
    if (GuangYaApi.isDirTypeText(GuangYaApi.text(item.type))) {
      return true;
    }
    if (GuangYaApi.isDirTypeText(GuangYaApi.text(item.fileType))) {
      return true;
    }
    return name.indexOf('.') < 0 && GuangYaApi.text(item.dirType) === '1';
  }

  private static isDirTypeText(value: string): boolean {
    if (value.length === 0) {
      return false;
    }
    const lower: string = value.toLowerCase();
    return lower === 'folder' || lower === 'dir' || lower === 'directory' || lower === '0';
  }

  /** 修改时间：逐个别名兜底，第一个能解析出正数就用 */
  private static timeOf(item: GyFileItem): number {
    const fields: (string | number | undefined)[] = [
      item.updatedAt, item.updateAt, item.updated_at, item.updateTime, item.mtime, item.utime,
      item.createdAt, item.createTime, item.ctime
    ];
    for (let i = 0; i < fields.length; i++) {
      const parsed: number = GuangYaApi.parseTime(fields[i]);
      if (parsed > 0) {
        return parsed;
      }
    }
    return 0;
  }

  private static parseTime(value: string | number | undefined): number {
    if (value === undefined || value === null) {
      return 0;
    }
    if (typeof value === 'number') {
      return value > 100000000000 ? value : value * 1000;
    }
    const text: string = value.trim();
    if (text.length === 0) {
      return 0;
    }
    if (GuangYaApi.isDigits(text)) {
      const epoch: number = Number.parseInt(text, 10);
      return epoch > 100000000000 ? epoch : epoch * 1000;
    }
    const parsed: number = Date.parse(text.replace(' ', 'T'));
    return parsed > 0 ? parsed : 0;
  }

  // ---------- pwdId / cookie / 设备工具 ----------

  private static packPwdId(token: string, pwd: string): string {
    return `${token}|${pwd}`;
  }

  private static unpackPwdId(pwdId: string): GySession {
    const session: GySession = new GySession();
    const text: string = pwdId.trim();
    if (text.length === 0) {
      return session;
    }
    const split: number = text.indexOf('|');
    if (split < 0) {
      // 兼容只塞了令牌的旧形态
      session.token = text;
      return session;
    }
    session.token = text.substring(0, split).trim();
    session.pwd = text.substring(split + 1).trim();
    return session;
  }

  /** 从 cookie 取账号 access token：支持裸 token 与 access_token=... / Bearer 前缀 */
  private static accessTokenOfCookie(cookie: string): string {
    const text: string = cookie.trim();
    if (text.length === 0) {
      return '';
    }
    if (text.indexOf('=') < 0) {
      return GuangYaApi.stripBearer(text);
    }
    const keys: string[] = ['access_token=', 'accessToken=', 'token=', 'authorization='];
    const parts: string[] = text.split(';');
    for (let i = 0; i < parts.length; i++) {
      const kv: string = parts[i].trim();
      for (let k = 0; k < keys.length; k++) {
        if (kv.startsWith(keys[k])) {
          const value: string = kv.substring(keys[k].length).trim();
          if (value.length > 0) {
            return GuangYaApi.stripBearer(value);
          }
        }
      }
    }
    return '';
  }

  private static stripBearer(value: string): string {
    if (value.startsWith('Bearer ')) {
      return value.substring(7).trim();
    }
    return value;
  }

  private static newDeviceId(): string {
    return GuangYaApi.randomHex(32);
  }

  private static newDeviceSign(deviceId: string): string {
    return `wdi10.${deviceId}${GuangYaApi.randomHex(32)}`;
  }

  /** X-Device-Id：deviceSign 中第一个 '.' 之后的 32 个字符，不足则回退 deviceId */
  private static deviceIdFromSign(deviceSign: string, fallback: string): string {
    const index: number = deviceSign.indexOf('.');
    if (index < 0) {
      return fallback;
    }
    const rest: string = deviceSign.substring(index + 1);
    return rest.length >= 32 ? rest.substring(0, 32) : fallback;
  }

  private static newTraceparent(): string {
    return `00-${GuangYaApi.randomHex(32)}-${GuangYaApi.randomHex(16)}-01`;
  }

  private static randomHex(length: number): string {
    const pool: string = '0123456789abcdef';
    let out: string = '';
    for (let i = 0; i < length; i++) {
      out += pool.charAt(Math.floor(Math.random() * pool.length));
    }
    return out;
  }

  // ---------- 通用小工具 ----------

  private static text(value: string | number | boolean | undefined | null): string {
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'string') {
      return value.trim();
    }
    if (typeof value === 'boolean') {
      return value ? 'true' : 'false';
    }
    return `${value}`;
  }

  private static num(value: string | number | undefined | null, fallback: number): number {
    if (value === undefined || value === null) {
      return fallback;
    }
    if (typeof value === 'number') {
      return value;
    }
    const text: string = value.trim();
    if (text.length === 0) {
      return fallback;
    }
    const parsed: number = Number.parseInt(text, 10);
    return Number.isNaN(parsed) ? fallback : parsed;
  }

  private static first(values: string[]): string {
    for (let i = 0; i < values.length; i++) {
      if (values[i].length > 0) {
        return values[i];
      }
    }
    return '';
  }

  private static firstNumber(values: (string | number | undefined)[], fallback: number): number {
    for (let i = 0; i < values.length; i++) {
      const parsed: number = GuangYaApi.num(values[i], -1);
      if (parsed >= 0) {
        return parsed;
      }
    }
    return fallback;
  }

  private static isDigits(text: string): boolean {
    if (text.length === 0) {
      return false;
    }
    for (let i = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if (code < 0x30 || code > 0x39) {
        return false;
      }
    }
    return true;
  }

  /** 统一把未知抛出物转成可读文案（ArkTS 的 catch 变量没有静态类型，只能 as 成 Object 再判） */
  private static errorText(err: Object): string {
    if (err instanceof Error) {
      return err.message;
    }
    return JSON.stringify(err);
  }
}

/*
 * 未移植说明（诚实记录）：
 * - 账号密码登录、人机验证（captcha）、短信验证码登录/注册、令牌刷新：无 UI 交互需求，按任务省略。
 * - 分享受限（207）后的「建临时目录 → restore_share 转存 → 轮询目标文件 → 个人盘取链 → 清理」链路
 *   按任务要求省略，getDownloadUrl 直接抛中文提示。
 * - 缩略图：FileThumbnail 的取图头（UA + 官网 Referer）未移植，ShareFile.thumbnail 留空。
 */
