/*
 * YunX (云析) 鸿蒙版 - 百度网盘实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端（只读参考）：
 * - data/network/BaiduApi.kt         verify / xpan share list / transfer / locatedownload / filemetas / 默认请求头
 * - data/network/BaiduConstants.kt   域名、UA、app_id、临时目录名、登录态判定
 * - data/network/BaiduApiException.kt 业务异常（这里用 throw new Error 代替）
 * - data/repository/BaiduResolveRepository.kt  surl → verify → list → 转存临时目录 → locatedownload → 清理
 *
 * 移植范围：resolveShare / listDir / getDownloadUrl / checkLogin / loginUrl / cookieDomain。
 * 账号密码登录、上传、改名、删除（用户手动删文件）、配额、创建分享、秒传、缩略图不在范围内；
 * 「转存」只保留 getDownloadUrl 内部取直链必需的那一段（临时目录 + share/transfer + 清理）。
 *
 * 链路与协议要点（与 Android 端逐条对齐）：
 * - surl → POST /share/verify（带提取码）拿 randsk，后续作为 sekey 与 BDCLND cookie 使用；
 * - 公共分享（无提取码）跳过 verify，sekey 置空，列表接口不带 sekey 也能列出；
 * - GET /rest/2.0/xpan/share?method=list：顶层 root=1、子目录 root=0（root=1 时百度会忽略 dir），
 *   子目录必须带 BDCLND cookie（= randsk），否则 errno=2；
 * - 取直链主路径：临时目录 /YunX临时转存 → POST /share/transfer → POST method=locatedownload
 *   （失败再按转存后的 fs_id 走 /api/filemetas?dlink=1）→ filemanager?opera=delete 清理；
 * - 所有请求必须带百度要求的 User-Agent / Referer / Cookie；
 * - 成功判定：errno == 0（缺失按 0 处理，与 optInt 行为一致）。
 */

import { Log } from '../common/Log';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { SharePlatform } from '../model/Platform';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

/** 百度网盘常量（对齐 Android BaiduConstants） */
class BaiduConstants {
  /** WebView 登录页（提取 BDUSS / STOKEN） */
  static readonly LOGIN_URL: string = 'https://pan.baidu.com/';

  /** 提取 Cookie 的域名 */
  static readonly COOKIE_DOMAIN: string = 'https://pan.baidu.com';

  /** PC 网页 UA（verify / xpan share list / gettemplatevariable） */
  static readonly UA_WEB: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  /**
   * 百度客户端 UA（create / filemanager / locatedownload 用；verify 与列表走 UA_WEB）。
   */
  static readonly UA_NETDISK: string =
    'netdisk;12.24.6;piano;android-android;16;JSbridge4.4.0;jointBridge;1.1.0';

  /** 百度网盘统一 app_id */
  static readonly APP_ID: string = '250528';

  /** 账号信息 / bdstoken */
  static readonly TEMPLATE_URL: string = 'https://pan.baidu.com/api/gettemplatevariable';

  /** 提取码校验 */
  static readonly SHARE_VERIFY_URL: string = 'https://pan.baidu.com/share/verify';

  /** 分享文件列表（xpan/share?method=list） */
  static readonly XPAN_SHARE_URL: string = 'https://pan.baidu.com/rest/2.0/xpan/share';

  /** 按 fs_id 取直链 */
  static readonly FILEMETAS_URL: string = 'https://pan.baidu.com/api/filemetas';

  /** 分享页 Referer 前缀 */
  static readonly SHARE_REFERER_PREFIX: string = 'https://pan.baidu.com/s/';

  /** 个人网盘列表（检查临时转存目录是否存在） */
  static readonly PERSONAL_LIST_URL: string = 'https://pan.baidu.com/api/list';

  /** 新建文件夹（api/create?a=commit） */
  static readonly CREATE_URL: string = 'https://pan.baidu.com/api/create';

  /** 转存分享文件到个人网盘（sync 返回 extra.list） */
  static readonly TRANSFER_URL: string = 'https://pan.baidu.com/share/transfer';

  /** 个人网盘下载节点：POST method=locatedownload 取 CDN 直链 */
  static readonly LOCATE_DOWNLOAD_URL: string = 'https://d.pcs.baidu.com/rest/2.0/pcs/file';

  /** 文件管理（删除临时转存文件 / 空目录） */
  static readonly FILEMANAGER_URL: string = 'https://pan.baidu.com/api/filemanager';

  /** 个人网盘页 Referer（create / filemanager 用） */
  static readonly YUN_REFERER: string = 'https://yun.baidu.com/disk/main';

  /** 临时转存目录名（对齐抓包；源码没有唯一子目录，靠 ondup=newcopy 避免重名） */
  static readonly TEMP_DIR_NAME: string = 'YunX临时转存';

  /** 检查临时目录是否存在时最多翻几页（一页 100 条，多翻两页只为容错） */
  static readonly PERSONAL_LIST_MAX_PAGES: number = 3;

  /** locatedownload 抓包常量：psign 写死；rand/devuid/cuid/deviceid 直接复用 */
  static readonly LOCATE_RAND: string = '5ed606e9da222cde0474cdf70eda884b';
  static readonly LOCATE_DEVUID: string = '0F1E9FC2E084472DA5A61C4CF4C759AF';
  static readonly LOCATE_DEVICE_ID: string = '348642637967375013';
  static readonly LOCATE_PSIGN: string = '860a071f77c860e8cea06e4e54c518f3';
  static readonly LOCATE_VERSION: string = '2.2.111.34';
  static readonly LOCATE_VERSION_APP: string = '12.24.6';

  /** 单页 100 条（接口上限） */
  static readonly PAGE_SIZE: number = 100;

  /** 翻页硬上限（防服务端忽略页码导致死循环） */
  static readonly MAX_PAGES: number = 100;

  /** 在分享树里找 dlink 时最多列多少个目录（有界搜索，避免无限递归） */
  static readonly DLINK_SEARCH_BUDGET: number = 20;

  /** 关键 Cookie 字段：缺失 BDUSS 即视为未登录 */
  static isValidCookie(cookie: string): boolean {
    return cookie.indexOf('BDUSS=') >= 0;
  }
}

/** 百度接口响应（一个宽松结构覆盖 verify / list / filemetas / templatevariable 的字段） */
interface BaiduItem {
  fs_id?: string | number;
  path?: string;
  server_filename?: string;
  size?: string | number;
  /** xpan 接口回字符串 "1"，api/list 回数字 1，两种都要认 */
  isdir?: string | number;
  server_mtime?: string | number;
  /** 文件下载地址（xpan 列表项可能带；个人盘 filemetas 也用它） */
  dlink?: string;
  thumbs?: BaiduThumbs;
}

interface BaiduThumbs {
  url1?: string;
  url2?: string;
  url3?: string;
}

interface BaiduTemplateResult {
  username?: string;
  bdstoken?: string;
}

/** 转存响应 extra.list 的一项（to_fs_id / to 是转存后的新身份） */
interface BaiduTransferItem {
  to_fs_id?: string | number;
  to?: string;
  from_fs_id?: string | number;
  from?: string;
}

interface BaiduTransferExtra {
  list?: BaiduTransferItem[];
}

/** locatedownload 返回的直链候选（encrypt=1 为加密通道，0 为明文通道） */
interface BaiduDlinkCandidate {
  url?: string;
  encrypt?: number | string;
  rank?: number | string;
}

interface BaiduResp {
  errno?: number;
  err_msg?: string;
  errmsg?: string;
  show_msg?: string;
  /** verify 返回的分享标识（URL 编码形式，直接当 sekey / BDCLND 用） */
  randsk?: string;
  title?: string;
  share_id?: string;
  uk?: string;
  list?: BaiduItem[];
  info?: BaiduItem[];
  dlink?: string;
  /** locatedownload 的候选直链 */
  urls?: BaiduDlinkCandidate[];
  /** share/transfer 的转存结果 */
  extra?: BaiduTransferExtra;
  result?: BaiduTemplateResult;
  used?: number;
  total?: number;
}

/** 分享列表的一页 */
class BaiduSharePage {
  files: ShareFile[] = [];
  /** 分享标题（列表接口返回） */
  title: string = '';
  /** 分享 share_id / uk：转存（share/transfer）必需 */
  shareId: string = '';
  uk: string = '';
}

/** 转存结果：转存后的新 fs_id 与绝对路径（locatedownload 用路径） */
class BaiduTransferResult {
  fsId: string = '';
  path: string = '';
}

/** 一轮「转存 → 取链」的尝试结果：url 非空即成功，error 记录失败原因（供最终报错归因） */
class BaiduDlinkAttempt {
  url: string = '';
  error: string = '';
}

export class BaiduApi implements NetdiskApi, PersonalDriveApi {
  /** bdstoken 缓存：进程内有效，绑定到取到它的 cookie */
  private static bdstoken: string = '';
  private static bdstokenOwner: string = '';

  /** fs_id → dlink（列表接口顺带给的直链，避免重复请求） */
  private dlinks: Record<string, string> = {};
  /** 最近一次列表里是否出现过 dlink 字段（服务端不给就没必要继续翻目录） */
  private listCarriesDlink: boolean = false;

  platform(): SharePlatform {
    return SharePlatform.BAIDU;
  }

  loginUrl(): string {
    return BaiduConstants.LOGIN_URL;
  }

  cookieDomain(): string {
    return BaiduConstants.COOKIE_DOMAIN;
  }

  /**
   * 校验登录态：GET /api/gettemplatevariable 取 username。
   * 没有 BDUSS cookie 直接判未登录（原实现 BaiduConstants.isValidCookie 的口径）；
   * 网络或解析异常一律按未登录处理。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    const trimCookie: string = cookie.trim();
    if (!BaiduConstants.isValidCookie(trimCookie)) {
      return false;
    }
    try {
      const username: string = await this.fetchUsername(trimCookie);
      return username.length > 0;
    } catch (e) {
      const err = e as Error;
      Log.warn(`校验百度网盘登录态失败: ${err.message}`);
      return false;
    }
  }

  /**
   * 打开分享：surl → verify（有提取码才需要）→ xpan/share list（根目录）。
   * pwdId 存 verify 返回的 randsk（= sekey）：列表子目录与取链都要它，UI 只透传 pwdId。
   * 公共分享（无提取码）跳过 verify，匿名也能列出（原实现同样允许）。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const surl: string = shareId.trim();
    if (surl.length === 0) {
      throw new Error('分享标识为空，无法打开百度网盘分享');
    }
    const trimCookie: string = cookie.trim();
    const sharePwd: string = pwd.trim();
    let sekey: string = '';
    if (sharePwd.length > 0) {
      sekey = await this.verifyShare(surl, sharePwd, trimCookie);
    }
    const first: BaiduSharePage = await this.listSharePage(surl, sekey, '/', trimCookie, 1);
    // 根目录也翻页：一份分享根目录可能超过 100 项
    const rootFiles: ShareFile[] = [];
    for (let i = 0; i < first.files.length; i++) {
      rootFiles.push(first.files[i]);
    }
    let rootPage: number = 2;
    let rootMore: boolean = first.files.length >= BaiduConstants.PAGE_SIZE;
    while (rootMore && rootPage <= BaiduConstants.MAX_PAGES) {
      const rest: BaiduSharePage = await this.listSharePage(surl, sekey, '/', trimCookie, rootPage);
      for (let j = 0; j < rest.files.length; j++) {
        rootFiles.push(rest.files[j]);
      }
      rootMore = rest.files.length >= BaiduConstants.PAGE_SIZE;
      rootPage++;
    }

    const detail = new ShareDetail();
    detail.platform = SharePlatform.BAIDU;
    detail.shareId = surl;
    detail.pwdId = sekey;
    let title: string = first.title.trim();
    if (title.length === 0 && rootFiles.length > 0) {
      title = rootFiles[0].name.trim();
    }
    if (title.length === 0) {
      title = surl;
    }
    detail.title = title;
    detail.files = rootFiles;
    return detail;
  }

  /**
   * 列出目录内容：dirId 为空串表示根目录；子目录传列表项里目录的 fid（= 分享内绝对路径，如 /folder）。
   * 翻页策略照搬原实现：page 从 1 递增，本页不足 100 条即视为最后一页。
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const surl: string = shareId.trim();
    if (surl.length === 0) {
      throw new Error('分享标识为空，无法读取百度网盘目录');
    }
    const sekey: string = pwdId.trim();
    const trimCookie: string = cookie.trim();
    const dir: string = dirId.trim().length === 0 ? '/' : dirId.trim();
    const all: ShareFile[] = [];
    let page: number = 1;
    let more: boolean = true;
    while (more && page <= BaiduConstants.MAX_PAGES) {
      const current: BaiduSharePage = await this.listSharePage(surl, sekey, dir, trimCookie, page);
      for (let i = 0; i < current.files.length; i++) {
        all.push(current.files[i]);
      }
      more = current.files.length >= BaiduConstants.PAGE_SIZE;
      page++;
    }
    return all;
  }

  /**
   * 取下载直链（DownloadEntry.headers 带 User-Agent / Cookie / Referer，直链本身依赖登录态）。
   *
   * 取链顺序（对齐 Android BaiduResolveRepository.getShareDownloadLink）：
   * 1. **转存 + locatedownload（首选）**：分享内建临时目录 `/YunX临时转存`（不存在则创建，失败回退根目录）
   *    → `POST /share/transfer` 转存该文件 → 用转存后的新路径 `POST method=locatedownload` 拿 CDN 直链
   *    （失败再按转存后的 fs_id 走 `/api/filemetas?dlink=1`）→ `filemanager?opera=delete` 清理临时文件。
   *    清理任何一步失败都不影响返回直链。
   * 2. 回退一：分享列表项自带的 dlink（在分享树里有界搜索，最多列 20 个目录）；
   * 3. 回退二：按原 fs_id 直接 `/api/filemetas?dlink=1`（文件本身就在自己网盘里时可用）。
   *
   * 三步都失败时抛中文错误，并把转存链路的失败原因带在括号里，便于定位。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const surl: string = shareId.trim();
    const sekey: string = pwdId.trim();
    const fsId: string = fid.trim();
    const trimCookie: string = cookie.trim();
    if (fsId.length === 0) {
      throw new Error('文件标识为空，无法获取百度网盘下载直链');
    }
    if (fsId.startsWith('/')) {
      throw new Error('目录不能直接下载，请先进入目录选择文件');
    }
    if (surl.length === 0) {
      throw new Error('分享标识为空，无法获取百度网盘下载直链');
    }
    if (!BaiduConstants.isValidCookie(trimCookie)) {
      throw new Error('获取百度网盘下载直链需要登录：请先登录百度网盘（缺少 BDUSS）');
    }

    // 首选：转存到临时目录再取链（不抛异常，失败原因记录在 attempt.error 里）
    const attempt: BaiduDlinkAttempt = await this.transferDlink(surl, sekey, trimCookie, fsId);
    let dlink: string = attempt.url;

    if (dlink.length === 0) {
      dlink = this.cachedDlink(fsId);
    }
    if (dlink.length === 0) {
      try {
        dlink = await this.findDlinkInShare(surl, sekey, trimCookie, fsId);
      } catch (e) {
        const err = e as Error;
        Log.warn(`在百度网盘分享列表里查找直链失败: ${err.message}`);
        dlink = '';
      }
    }
    if (dlink.length === 0) {
      try {
        dlink = await this.fileMetasDlink(fsId, trimCookie);
      } catch (e) {
        const err = e as Error;
        let reason: string = attempt.error.length > 0 ? attempt.error : err.message;
        throw new Error(`获取百度网盘下载直链失败：转存后取链与按 fs_id 取链都没成功（${reason}）`);
      }
    }
    if (dlink.length === 0) {
      let reason: string = attempt.error.length > 0 ? `转存链路：${attempt.error}` : '服务端没有返回下载地址';
      throw new Error(`获取百度网盘下载直链失败：${reason}`);
    }

    const entry: DownloadEntry = DownloadEntry.of('', BaiduApi.normalizeDlink(dlink), -1);
    const headers: Record<string, string> = {};
    // 直链走 appall（客户端）通道发链，下载必须用网盘客户端 UA + 同一份 Cookie；
    // 用浏览器 UA 会被判成非预期客户端（403 / 限速），也不需要 Referer
    headers['User-Agent'] = BaiduConstants.UA_NETDISK;
    // 直链校验依赖 BDUSS 登录态：下载时必须带同一份 Cookie
    headers['Cookie'] = trimCookie;
    // 真机上不带宽带 Referer 时 CDN 会「连上但不回包」；Accept-Encoding 关掉 gzip，
    // 否则大包 + Range 会让 netstack 的长度校验报 partial file。
    headers['Referer'] = 'https://pan.baidu.com/';
    headers['Accept'] = '*/*';
    headers['Accept-Encoding'] = 'identity';
    entry.headers = headers;
    return entry;
  }

  // ---------------- 转存 → locatedownload（对齐 BaiduResolveRepository / BaiduApi） ----------------

  /**
   * 一轮完整的「建临时目录 → 转存 → 取链 → 清理」。
   * 任何一步失败都只记录原因并返回空 url（不抛异常），由 getDownloadUrl 决定回退。
   */
  private async transferDlink(surl: string, sekey: string, cookie: string,
    fsId: string): Promise<BaiduDlinkAttempt> {
    const attempt = new BaiduDlinkAttempt();

    // 1) 临时目录：已存在则复用，不存在则创建，创建失败回退根目录（原实现同口径）
    const tempDir: string = await this.ensureTempDir(cookie);

    // 2) 转存必需 share_id / uk：从分享列表拿（substep 失败即放弃转存链路）
    let page: BaiduSharePage;
    try {
      page = await this.listSharePage(surl, sekey, '/', cookie, 1);
    } catch (e) {
      const err = e as Error;
      attempt.error = `读取分享信息失败（${err.message}）`;
      return attempt;
    }
    if (page.shareId.length === 0 || page.uk.length === 0) {
      attempt.error = '分享列表没有返回 share_id / uk，无法转存';
      return attempt;
    }

    // 3) 转存
    let transferred: BaiduTransferResult;
    try {
      transferred = await this.transfer(page.shareId, page.uk, sekey, fsId, tempDir, cookie);
    } catch (e) {
      const err = e as Error;
      attempt.error = `转存失败（${err.message}）`;
      return attempt;
    }

    // 4) 取链：locatedownload 首选，失败再按转存后的 fs_id 用 filemetas
    try {
      attempt.url = await this.locateDownload(transferred.path, cookie);
    } catch (e) {
      const first: Error = e as Error;
      Log.warn(`百度 locatedownload 取链失败，改用 filemetas: ${first.message}`);
      try {
        attempt.url = await this.fileMetasDlink(transferred.fsId, cookie);
      } catch (e2) {
        const second = e2 as Error;
        attempt.error = `locatedownload 失败（${first.message}），filemetas 也失败（${second.message}）`;
        attempt.url = '';
      }
    }

    // 5) 不在取链后立刻删转存文件：真机上「删完再下」会在几百 KB 后停住（partial file / 超时），
    //    说明部分 CDN 节点仍会校验文件是否存在。这里改成保留文件、只记日志；
    //    盘内残留由「YunX临时转存」目录承载，后续可做启动时清理。
    Log.info(`百度转存文件暂不删除：${transferred.path}`);
    return attempt;
  }

  /**
   * 确保临时转存目录存在：`/YunX临时转存`。
   * 已存在直接复用；不存在尝试 `api/create?a=commit` 创建；创建失败（或列目录失败）回退根目录 `/`。
   * 全程 try/catch——目录问题不该让整个取链失败（原实现 ensureTempDir 同样回退 `/`）。
   */
  private async ensureTempDir(cookie: string): Promise<string> {
    const dir: string = `/${BaiduConstants.TEMP_DIR_NAME}`;
    try {
      const paths: string[] = await this.listPersonalPaths('/', cookie,
        BaiduConstants.PERSONAL_LIST_MAX_PAGES);
      for (let i = 0; i < paths.length; i++) {
        if (paths[i] === dir) {
          return dir;
        }
      }
    } catch (e) {
      const err = e as Error;
      Log.warn(`检查百度网盘临时目录失败，将尝试创建: ${err.message}`);
    }
    try {
      const created: boolean = await this.createPersonalDir(dir, cookie);
      if (created) {
        return dir;
      }
      Log.warn('创建百度网盘临时目录失败，回退到根目录转存');
    } catch (e) {
      const err = e as Error;
      Log.warn(`创建百度网盘临时目录异常，回退到根目录转存: ${err.message}`);
    }
    return '/';
  }

  /**
   * 列出个人网盘某目录下的子项绝对路径（网页通道参数）。
   *
   * 与原实现的差异：原实现准备了两条通道（App 通道 clienttype=1 + MD5(BDUSS) 作 bdstoken，
   * 网页通道 channel=chunlei&clienttype=0 兜底）。这里只移植**网页通道**——本方法的唯一用途是
   * 「临时目录是否存在」这一次性检查，网页通道失败会被 ensureTempDir 接住并退回根目录。
   */
  private async listPersonalPaths(dir: string, cookie: string, maxPages: number): Promise<string[]> {
    const out: string[] = [];
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_WEB;
    headers['Cookie'] = cookie;
    headers['Referer'] = BaiduConstants.YUN_REFERER;
    let page: number = 0;
    let more: boolean = true;
    while (more && page < maxPages) {
      const url: string = `${BaiduConstants.PERSONAL_LIST_URL}?channel=chunlei&clienttype=0` +
        `&app_id=${BaiduConstants.APP_ID}&web=1&page=${page + 1}&num=${BaiduConstants.PAGE_SIZE}` +
        `&order=time&desc=1&dir=${HttpClient.enc(dir)}`;
      const resp: BaiduResp =
        await this.requestJson(HttpRequest.get(url, headers), '读取百度网盘个人网盘列表');
      BaiduApi.throwIfErrno(resp, '读取百度网盘个人网盘列表失败');
      const list: BaiduItem[] | null | undefined = resp.list;
      if (list === undefined || list === null) {
        break;
      }
      for (let i = 0; i < list.length; i++) {
        const path: string = BaiduApi.text(list[i].path);
        if (path.length > 0) {
          out.push(path);
        }
      }
      more = list.length >= BaiduConstants.PAGE_SIZE;
      page++;
    }
    return out;
  }

  /** 新建个人网盘目录（api/create?a=commit）；复用 getBdstoken，失败返回 false */
  private async createPersonalDir(path: string, cookie: string): Promise<boolean> {
    const bdstoken: string = await this.getBdstoken(cookie);
    if (bdstoken.length === 0) {
      return false;
    }
    const body: string = `path=${HttpClient.enc(path)}&isdir=1&size&block_list=%5B%5D` +
      `&method=post&dataType=json`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_NETDISK;
    headers['Cookie'] = cookie;
    headers['Referer'] = BaiduConstants.YUN_REFERER;
    headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
    const url: string = `${BaiduConstants.CREATE_URL}?a=commit&channel=chunlei&web=1` +
      `&app_id=${BaiduConstants.APP_ID}&clienttype=0&bdstoken=${bdstoken}`;
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.post(url, body, headers), '创建百度网盘文件夹');
    return BaiduApi.int(resp.errno, -1) === 0;
  }

  /**
   * 把分享中的单个文件转存到 `toDir`，返回转存后的新 fs_id 与新路径。
   * 参数与请求头逐条对齐原实现：shareid / from(uk) / sekey / ondup=newcopy / bdstoken，
   * body 为 `fsidlist=["<fsId>"]&path=<toDir>`，Cookie 需补 BDCLND。
   */
  private async transfer(shareId: string, uk: string, sekey: string, fsId: string,
    toDir: string, cookie: string): Promise<BaiduTransferResult> {
    const bdstoken: string = await this.getBdstoken(cookie);
    if (bdstoken.length === 0) {
      throw new Error('无法获取百度网盘会话令牌（bdstoken）');
    }
    const url: string = `${BaiduConstants.TRANSFER_URL}?shareid=${shareId}&from=${uk}` +
      `&channel=chunlei&sekey=${sekey}&ondup=newcopy&web=1&app_id=${BaiduConstants.APP_ID}` +
      `&bdstoken=${bdstoken}&clienttype=0`;
    const body: string = `fsidlist=${HttpClient.enc(`["${fsId}"]`)}&path=${HttpClient.enc(toDir)}`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_WEB;
    // verify 的 Set-Cookie 是 BDCLND=<randsk>，转存必须带上（分享验证标识），缺失会 errno=2
    headers['Cookie'] = BaiduApi.authCookie(cookie, sekey);
    headers['Origin'] = 'https://pan.baidu.com';
    headers['Referer'] = 'https://pan.baidu.com/s/';
    headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.post(url, body, headers), '转存百度网盘分享文件');
    BaiduApi.throwIfErrno(resp, '转存百度网盘分享文件失败');

    const extra: BaiduTransferExtra | null | undefined = resp.extra;
    const list: BaiduTransferItem[] | null | undefined =
      extra === undefined || extra === null ? undefined : extra.list;
    if (list === undefined || list === null || list.length === 0) {
      throw new Error('转存响应缺少 extra.list');
    }
    const first: BaiduTransferItem | null | undefined = list[0];
    if (first === undefined || first === null) {
      throw new Error('转存响应缺少 extra.list');
    }
    const result = new BaiduTransferResult();
    result.fsId = BaiduApi.text(first.to_fs_id).trim();
    result.path = BaiduApi.text(first.to).trim();
    if (result.fsId.length === 0) {
      throw new Error('转存没有返回新文件的 fs_id');
    }
    if (result.path.length === 0) {
      // 对齐原实现：to 缺失时按「目标目录 + /」兜底（locatedownload 会失败，
      // 但接下来按 fs_id 走 filemetas 仍可拿到直链，清理也仍能尝试删该目录）
      result.path = `${toDir}/`;
    }
    return result;
  }

  /**
   * 取个人网盘文件的 CDN 直链：POST d.pcs.baidu.com/rest/2.0/pcs/file?method=locatedownload&path=...
   * 响应 urls[] 自带 sign/expires。优先 encrypt=0（明文通道 appallNN.baidupcs.com），
   * 排除 rank1 的 d2-ant 加密通道（encrypt=1，需 AES-CTR 解密且部分网络 TLS 握手失败）。
   */
  private async locateDownload(path: string, cookie: string): Promise<string> {
    if (path.length === 0) {
      throw new Error('转存结果缺少文件路径，无法 locatedownload');
    }
    const time: number = Math.floor(Date.now() / 1000);
    const url: string = `${BaiduConstants.LOCATE_DOWNLOAD_URL}?method=locatedownload` +
      `&app_id=${BaiduConstants.APP_ID}&clienttype=17&ver=4.0` +
      `&ant=1&check_blue=1&es=1&esl=1&apn_id=1_-1` +
      `&freeisp=0&queryfree=0&use=1&dtype=1&eck=1&ehps=1` +
      `&err_ver=1.0&network_type=WIFI&channel=0` +
      `&path=${HttpClient.enc(path)}&time=${time}` +
      `&rand=${BaiduConstants.LOCATE_RAND}` +
      `&devuid=${BaiduConstants.LOCATE_DEVUID}&cuid=${BaiduConstants.LOCATE_DEVUID}` +
      `&deviceid=${BaiduConstants.LOCATE_DEVICE_ID}&psign=${BaiduConstants.LOCATE_PSIGN}` +
      `&version=${BaiduConstants.LOCATE_VERSION}&version_app=${BaiduConstants.LOCATE_VERSION_APP}&vip=0`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_NETDISK;
    headers['Cookie'] = cookie;
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.post(url, '0', headers), '获取百度网盘高速下载直链');
    BaiduApi.throwIfErrno(resp, '获取百度网盘高速下载直链失败');

    const urls: BaiduDlinkCandidate[] | null | undefined = resp.urls;
    if (urls === undefined || urls === null || urls.length === 0) {
      throw new Error('locatedownload 没有返回候选直链');
    }
    // 候选筛选：先取 encrypt=0 的 https，再退第一个 https，最后退第一个候选
    let plain: string = '';
    let https: string = '';
    let any: string = '';
    for (let i = 0; i < urls.length; i++) {
      const item: BaiduDlinkCandidate | null | undefined = urls[i];
      if (item === undefined || item === null) {
        continue;
      }
      const candidate: string = BaiduApi.text(item.url).trim();
      if (candidate.length === 0) {
        continue;
      }
      if (any.length === 0) {
        any = candidate;
      }
      const isHttps: boolean = candidate.toLowerCase().startsWith('https://');
      if (isHttps && https.length === 0) {
        https = candidate;
      }
      if (isHttps && plain.length === 0 && BaiduApi.int(item.encrypt, 1) === 0) {
        plain = candidate;
      }
    }
    const chosen: string = plain.length > 0 ? plain : (https.length > 0 ? https : any);
    if (chosen.length === 0) {
      throw new Error('locatedownload 的候选直链都不可用');
    }
    return chosen;
  }

  /** 删除个人网盘文件/目录（filemanager?opera=delete，按完整路径）；失败只返回 false */
  private async deletePersonalFile(path: string, cookie: string): Promise<boolean> {
    const bdstoken: string = await this.getBdstoken(cookie);
    if (bdstoken.length === 0) {
      return false;
    }
    const body: string = `filelist=${HttpClient.enc(`["${path}"]`)}`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_NETDISK;
    headers['Cookie'] = cookie;
    headers['Referer'] = BaiduConstants.YUN_REFERER;
    headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
    const url: string = `${BaiduConstants.FILEMANAGER_URL}?async=2&onnest=fail&opera=delete` +
      `&bdstoken=${bdstoken}&newVerify=1&clienttype=0&app_id=${BaiduConstants.APP_ID}&web=1`;
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.post(url, body, headers), '清理百度网盘临时转存文件');
    return BaiduApi.int(resp.errno, -1) === 0;
  }

  /**
   * 清理临时转存：先删转存出来的文件，若它在临时目录里再尝试删空目录。
   * 全部 try/catch 包住——清理失败只记日志，绝不能影响已经拿到的直链。
   */
  private async cleanupTransferred(path: string, tempDir: string, cookie: string): Promise<void> {
    if (path.length > 0) {
      try {
        const deleted: boolean = await this.deletePersonalFile(path, cookie);
        if (!deleted) {
          Log.warn(`删除百度网盘临时转存文件未成功（忽略）: ${path}`);
        }
      } catch (e) {
        const err = e as Error;
        Log.warn(`删除百度网盘临时转存文件失败（忽略）: ${err.message}`);
      }
    }
    const inTempDir: boolean = tempDir.length > 1 && path.startsWith(`${tempDir}/`);
    if (inTempDir) {
      try {
        // 目录里还有别的残留时删除会失败，属正常情况：忽略即可
        const removed: boolean = await this.deletePersonalFile(tempDir, cookie);
        if (!removed) {
          Log.warn('删除百度网盘临时目录未成功（忽略，可能非空）');
        }
      } catch (e) {
        const err = e as Error;
        Log.warn(`删除百度网盘临时目录失败（忽略）: ${err.message}`);
      }
    }
  }

  // ---------------- 分享验证 / 列表 ----------------

  /**
   * 校验提取码：POST /share/verify，返回 randsk（URL 编码形式，直接当 sekey / BDCLND 用）。
   * 失败抛中文错误（errno + 服务端 err_msg）。
   */
  private async verifyShare(surl: string, pwd: string, cookie: string): Promise<string> {
    const body: string = `pwd=${HttpClient.enc(pwd)}&vcode_str=&vcode=`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_WEB;
    headers['Referer'] = `${BaiduConstants.SHARE_REFERER_PREFIX}${surl}`;
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    const url: string = `${BaiduConstants.SHARE_VERIFY_URL}?surl=${surl}`;
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.post(url, body, headers), '校验百度网盘提取码');
    BaiduApi.throwIfErrno(resp, '提取码校验失败');
    const randsk: string = BaiduApi.text(resp.randsk).trim();
    if (randsk.length === 0) {
      throw new Error('提取码校验通过，但服务端没有返回分享标识（randsk）');
    }
    return randsk;
  }

  /** 读取分享列表的一页（顶层 root=1，子目录 root=0 且必须带 BDCLND cookie） */
  private async listSharePage(surl: string, sekey: string, dir: string, cookie: string,
    page: number): Promise<BaiduSharePage> {
    const isRoot: boolean = dir.length === 0 || dir === '/';
    const root: string = isRoot ? '1' : '0';
    const dirParam: string = dir.length === 0 ? '/' : dir;
    let url: string = `${BaiduConstants.XPAN_SHARE_URL}?method=list&shorturl=${surl}` +
      `&page=${page}&num=${BaiduConstants.PAGE_SIZE}&root=${root}&dir=${HttpClient.enc(dirParam)}`;
    if (sekey.length > 0) {
      // randsk 本身就是 URL 编码形式，原实现不再二次编码
      url += `&sekey=${sekey}`;
    }
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_WEB;
    headers['Referer'] = `${BaiduConstants.SHARE_REFERER_PREFIX}${surl}`;
    const authCookie: string = BaiduApi.authCookie(cookie, sekey);
    if (authCookie.length > 0) {
      headers['Cookie'] = authCookie;
    }

    const resp: BaiduResp =
      await this.requestJson(HttpRequest.get(url, headers), '读取百度网盘分享文件列表');
    const errno: number = BaiduApi.int(resp.errno, 0);
    if (errno !== 0) {
      if (sekey.length === 0) {
        // 无 sekey 却失败：多为加密分享；errno=-6 是未登录/身份校验失败，需要分开提示
        if (errno === -6) {
          throw new Error(`读取分享列表失败：该分享可能需要提取码，或登录态已失效（errno ${errno}）`);
        }
        throw new Error(`读取分享列表失败：该分享需要提取码（errno ${errno}）`);
      }
      BaiduApi.throwIfErrno(resp, '读取百度网盘分享文件列表失败');
    }

    const out = new BaiduSharePage();
    out.title = BaiduApi.text(resp.title);
    out.shareId = BaiduApi.text(resp.share_id);
    out.uk = BaiduApi.text(resp.uk);
    out.files = this.parseShareItems(resp.list);
    return out;
  }

  /** 解析分享列表项；目录用 path 作 fid（导航参数），文件用 fs_id（取链参数） */
  private parseShareItems(items: BaiduItem[] | null | undefined): ShareFile[] {
    const out: ShareFile[] = [];
    if (items === undefined || items === null) {
      return out;
    }
    for (let i = 0; i < items.length; i++) {
      const item: BaiduItem | null | undefined = items[i];
      if (item === undefined || item === null) {
        continue;
      }
      const isDir: boolean = BaiduApi.int(item.isdir, 0) === 1;
      const path: string = BaiduApi.text(item.path);
      const fsId: string = BaiduApi.text(item.fs_id);
      const fid: string = isDir ? path : fsId;
      if (fid.length === 0) {
        continue;
      }
      const dlink: string = BaiduApi.text(item.dlink).trim();
      if (!isDir && dlink.length > 0) {
        // 列表顺带给的直链，按 fs_id 缓存，省掉一次取链请求
        this.dlinks[fid] = dlink;
        this.listCarriesDlink = true;
      }
      const file = new ShareFile();
      file.fid = fid;
      file.name = BaiduApi.text(item.server_filename);
      file.isDir = isDir;
      file.size = isDir ? 0 : BaiduApi.int(item.size, 0);
      file.updatedAt = BaiduApi.secondsToMillis(item.server_mtime);
      // 列表缩略图（thumbs.url3/2/1 + 图床防盗链头）属于缩略图功能，本次省略
      file.thumbnail = '';
      out.push(file);
    }
    return out;
  }

  // ---------------- 直链查找 ----------------

  /** 缓存里取 dlink（没有返回空串） */
  private cachedDlink(fsId: string): string {
    const cached: string | null | undefined = this.dlinks[fsId];
    if (cached === undefined || cached === null || cached.length === 0) {
      return '';
    }
    return cached;
  }

  /**
   * 在分享树里找某个 fs_id 的 dlink：从根目录开始有界广度优先（最多列 DLINK_SEARCH_BUDGET 个目录）。
   * 首页没有任何 dlink 字段时立刻放弃——说明服务端这一版不给，继续翻目录只是白花请求。
   */
  private async findDlinkInShare(surl: string, sekey: string, cookie: string,
    fsId: string): Promise<string> {
    const queue: string[] = ['/'];
    let head: number = 0;
    let visited: number = 0;
    this.listCarriesDlink = false;
    while (head < queue.length && visited < BaiduConstants.DLINK_SEARCH_BUDGET) {
      const dir: string = queue[head];
      head++;
      visited++;
      const current: BaiduSharePage = await this.listSharePage(surl, sekey, dir, cookie, 1);
      const found: string = this.cachedDlink(fsId);
      if (found.length > 0) {
        return found;
      }
      if (!this.listCarriesDlink) {
        // 服务端列表不带 dlink，翻下去也不会有
        return '';
      }
      for (let i = 0; i < current.files.length; i++) {
        const file: ShareFile = current.files[i];
        if (file.isDir && file.fid.startsWith('/')) {
          queue.push(file.fid);
        }
      }
      if (queue.length > BaiduConstants.PAGE_SIZE * 2) {
        // 分享内目录数异常多时收手，避免请求风暴
        break;
      }
    }
    return '';
  }

  /** 按 fs_id 取直链：GET /api/filemetas?dlink=1（文件在自己网盘里时可用） */
  private async fileMetasDlink(fsId: string, cookie: string): Promise<string> {
    const bdstoken: string = await this.getBdstoken(cookie);
    if (bdstoken.length === 0) {
      throw new Error('无法获取百度网盘会话令牌（bdstoken），请重新登录后重试');
    }
    const fsids: string = HttpClient.enc(`["${fsId}"]`);
    const url: string = `${BaiduConstants.FILEMETAS_URL}?dlink=1&fsids=${fsids}&bdstoken=${bdstoken}` +
      `&clienttype=0&app_id=${BaiduConstants.APP_ID}&web=1`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_WEB;
    headers['Cookie'] = cookie;
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.get(url, headers), '按 fs_id 获取百度网盘直链');
    BaiduApi.throwIfErrno(resp, '按 fs_id 获取百度网盘直链失败');
    const info: BaiduItem[] | null | undefined = resp.info;
    if (info === undefined || info === null || info.length === 0) {
      throw new Error('百度网盘没有返回文件信息');
    }
    const first: BaiduItem | null | undefined = info[0];
    if (first === undefined || first === null) {
      throw new Error('百度网盘没有返回文件信息');
    }
    return BaiduApi.text(first.dlink).trim();
  }

  // ---------------- 账号信息 / bdstoken ----------------

  /** 取昵称（登录态校验用） */
  private async fetchUsername(cookie: string): Promise<string> {
    const result: BaiduTemplateResult | null = await this.templateVariable(cookie, '["username"]');
    if (result === null) {
      return '';
    }
    return BaiduApi.text(result.username).trim();
  }

  /** 取 bdstoken（带进程内缓存，绑定 cookie） */
  private async getBdstoken(cookie: string): Promise<string> {
    if (BaiduApi.bdstoken.length > 0 && BaiduApi.bdstokenOwner === cookie) {
      return BaiduApi.bdstoken;
    }
    const result: BaiduTemplateResult | null = await this.templateVariable(cookie, '["bdstoken"]');
    const token: string = result === null ? '' : BaiduApi.text(result.bdstoken).trim();
    if (token.length > 0) {
      BaiduApi.bdstoken = token;
      BaiduApi.bdstokenOwner = cookie;
    }
    return token;
  }

  /** GET /api/gettemplatevariable 的 result 对象；errno 非 0 或没有 result 时返回 null */
  private async templateVariable(cookie: string, fields: string): Promise<BaiduTemplateResult | null> {
    const url: string = `${BaiduConstants.TEMPLATE_URL}?clienttype=0&app_id=${BaiduConstants.APP_ID}` +
      `&web=1&fields=${HttpClient.enc(fields)}`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = BaiduConstants.UA_WEB;
    headers['Cookie'] = cookie;
    const resp: BaiduResp =
      await this.requestJson(HttpRequest.get(url, headers), '读取百度网盘账号信息');
    if (BaiduApi.int(resp.errno, 0) !== 0) {
      return null;
    }
    const result: BaiduTemplateResult | null | undefined = resp.result;
    if (result === undefined || result === null) {
      return null;
    }
    return result;
  }

  // ---------------- 请求 / 响应公共处理 ----------------

  /** 发请求并解析 JSON；网络异常 / 空响应 / 非法 JSON 都转成中文错误（带上 HTTP 状态码） */
  private async requestJson(req: HttpRequest, what: string): Promise<BaiduResp> {
    let res: HttpResponse;
    try {
      res = await HttpClient.send(req);
    } catch (e) {
      const err = e as Error;
      HttpClient.logFailure(what, err);
      throw new Error(`${what}失败：网络请求出错（${err.message}）`);
    }
    const body: string = res.text;
    if (body.trim().length === 0) {
      throw new Error(`${what}失败：服务端返回空响应（HTTP ${res.status}）`);
    }
    const parsed: BaiduResp | null = BaiduApi.parse(body);
    if (parsed === null) {
      throw new Error(`${what}失败：响应解析失败（HTTP ${res.status}）`);
    }
    return parsed;
  }

  /** errno != 0 时抛错（err_msg / show_msg / errmsg 任一有值就带上） */
  private static throwIfErrno(resp: BaiduResp, fallback: string): void {
    const errno: number = BaiduApi.int(resp.errno, 0);
    if (errno === 0) {
      return;
    }
    if (errno === 9013) {
      throw new Error('百度网盘风控拦截：当前账号/IP 转存频率过高（errno 9013），请稍后再试或更换账号/网络');
    }
    if (errno === 8888) {
      throw new Error('百度网盘接口风控拦截（errno 8888），请稍后重试或重新登录百度账号');
    }
    let message: string = BaiduApi.text(resp.err_msg);
    if (message.length === 0) {
      message = BaiduApi.text(resp.show_msg);
    }
    if (message.length === 0) {
      message = BaiduApi.text(resp.errmsg);
    }
    if (message.length === 0) {
      message = fallback;
    }
    throw new Error(`${message}（errno ${errno}）`);
  }

  /** JSON.parse 包一层：非法 JSON 返回 null */
  private static parse(body: string): BaiduResp | null {
    try {
      return JSON.parse(body) as BaiduResp;
    } catch (e) {
      const err = e as Error;
      Log.warn(`百度网盘响应解析失败: ${err.message}`);
      return null;
    }
  }

  /** 登录 Cookie + BDCLND（= randsk）：子目录列表与转存都必须带，缺失会 errno=2 */
  private static authCookie(cookie: string, sekey: string): string {
    if (sekey.length === 0) {
      return cookie;
    }
    if (cookie.indexOf('BDCLND=') >= 0) {
      return cookie;
    }
    return cookie.length > 0 ? `${cookie}; BDCLND=${sekey}` : `BDCLND=${sekey}`;
  }

  /** 直链补全协议头 */
  private static normalizeDlink(dlink: string): string {
    const raw: string = dlink.trim();
    const lower: string = raw.toLowerCase();
    if (lower.startsWith('https://')) {
      return raw;
    }
    // 百度 CDN（d.pcs.baidu.com 等）同时支持 https：升级到 https 可避免明文流量被系统拦截
    if (lower.startsWith('http://')) {
      return `https://${raw.substring('http://'.length)}`;
    }
    if (raw.startsWith('//')) {
      return `https:${raw}`;
    }
    return `https://${raw}`;
  }

  /** 取字符串字段；缺失 / JSON null / "null" 一律当空串（对齐 org.json optString 的坑） */
  private static text(value: string | number | null | undefined): string {
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'number') {
      return `${value}`;
    }
    return value === 'null' ? '' : value;
  }

  /** 取整数字段（兼容字符串数字；解析不了给 fallback） */
  private static int(value: number | string | null | undefined, fallback: number): number {
    if (value === undefined || value === null) {
      return fallback;
    }
    if (typeof value === 'number') {
      return Math.floor(value);
    }
    return BaiduApi.toInt(value, fallback);
  }

  /** 十进制字符串 → 整数（自己解析，不依赖 parseInt） */
  private static toInt(raw: string, fallback: number): number {
    const text: string = raw.trim();
    if (text.length === 0 || text === 'null') {
      return fallback;
    }
    let index: number = 0;
    let negative: boolean = false;
    if (text.charAt(0) === '-') {
      negative = true;
      index = 1;
    } else if (text.charAt(0) === '+') {
      index = 1;
    }
    let value: number = 0;
    let digits: number = 0;
    while (index < text.length) {
      const digit: number = text.charCodeAt(index) - 48;
      if (digit < 0 || digit > 9) {
        break;
      }
      value = value * 10 + digit;
      digits++;
      index++;
    }
    if (digits === 0) {
      return fallback;
    }
    return negative ? -value : value;
  }

  /** 秒级时间戳 → 毫秒（百度 server_mtime 是秒） */
  private static secondsToMillis(value: string | number | null | undefined): number {
    const seconds: number = BaiduApi.int(value, 0);
    return seconds > 0 ? seconds * 1000 : 0;
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  async getQuota(cookie: string): Promise<DriveQuota | null> {
    if (!BaiduConstants.isValidCookie(cookie)) {
      return null;
    }
    try {
      const req = HttpRequest.get('https://pan.baidu.com/api/quota?checkfree=1&checkexpire=1', {
        'User-Agent': BaiduConstants.UA_WEB,
        'Referer': BaiduConstants.YUN_REFERER,
        'Cookie': cookie
      });
      const resp = await this.requestJson(req, '查询容量');
      if (BaiduApi.int(resp.errno, -1) !== 0) {
        return null;
      }
      return new DriveQuota(resp.used ?? 0, resp.total ?? 0);
    } catch (e) {
      return null;
    }
  }

  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    if (!BaiduConstants.isValidCookie(cookie)) {
      throw new Error('请先登录百度网盘');
    }
    const dir = dirId.length > 0 ? dirId : '/';
    const url = `${BaiduConstants.PERSONAL_LIST_URL}?channel=chunlei&clienttype=0` +
      `&app_id=${BaiduConstants.APP_ID}&web=1&page=1&num=100&order=name&desc=0` +
      `&dir=${HttpClient.enc(dir)}`;
    const req = HttpRequest.get(url, {
      'User-Agent': BaiduConstants.UA_WEB,
      'Referer': BaiduConstants.YUN_REFERER,
      'Cookie': cookie
    });
    const resp = await this.requestJson(req, '获取个人文件列表');
    BaiduApi.throwIfErrno(resp, '获取个人目录失败');
    const items = resp.list ?? [];
    const files: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const f = new ShareFile();
      f.fid = BaiduApi.text(it.path);
      f.name = BaiduApi.text(it.server_filename);
      f.isDir = BaiduApi.int(it.isdir, 0) === 1;
      f.size = f.isDir ? 0 : BaiduApi.int(it.size, 0);
      f.updatedAt = BaiduApi.secondsToMillis(it.server_mtime);
      if (f.fid.length > 0 && f.name.length > 0) {
        files.push(f);
      }
    }
    return files;
  }

  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    if (!BaiduConstants.isValidCookie(cookie)) {
      throw new Error('请先登录百度网盘');
    }
    const dlink = await this.locateDownload(fid, cookie);
    if (dlink.length === 0) {
      throw new Error('未能获取百度网盘下载直链');
    }
    const slash = fid.lastIndexOf('/');
    const name = slash >= 0 ? fid.substring(slash + 1) : fid;
    const entry = new DownloadEntry();
    entry.name = name;
    entry.url = dlink.startsWith('http://') ? `https://${dlink.substring(7)}` : dlink;
    entry.headers = {
      'User-Agent': BaiduConstants.UA_NETDISK,
      'Referer': BaiduConstants.YUN_REFERER,
      'Cookie': cookie
    };
    return entry;
  }

  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    if (!BaiduConstants.isValidCookie(cookie)) {
      throw new Error('请先登录百度网盘');
    }
    const base = parentId.length > 0 && parentId !== '/' ? parentId : '';
    const ok = await this.createPersonalDir(`${base}/${name}`, cookie);
    if (!ok) {
      throw new Error('新建文件夹失败');
    }
  }

  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    if (!BaiduConstants.isValidCookie(cookie)) {
      throw new Error('请先登录百度网盘');
    }
    const token = await this.getBdstoken(cookie);
    const url = `${BaiduConstants.FILEMANAGER_URL}?opera=rename&async=2&onnest=fail&bdstoken=${encodeURIComponent(token)}`;
    const safePath = fid.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const safeName = newName.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const filelist = `[{"path":"${safePath}","newname":"${safeName}"}]`;
    const req = HttpRequest.post(url, `filelist=${encodeURIComponent(filelist)}`, {
      'User-Agent': BaiduConstants.UA_WEB,
      'Referer': BaiduConstants.YUN_REFERER,
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      'Cookie': cookie
    });
    const resp = await this.requestJson(req, '重命名');
    if (BaiduApi.int(resp.errno, -1) !== 0) {
      throw new Error('重命名失败');
    }
  }

  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    if (!BaiduConstants.isValidCookie(cookie)) {
      throw new Error('请先登录百度网盘');
    }
    const ok = await this.deletePersonalFile(fid, cookie);
    if (!ok) {
      throw new Error('删除失败');
    }
  }
}
