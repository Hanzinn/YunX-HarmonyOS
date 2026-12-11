/*
 * YunX (云析) 鸿蒙版 - 123 云盘实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端（只读参考）：
 * - data/network/Pan123Api.kt          签名 / 分享列表 / 分享下载信息
 * - data/network/Pan123Constants.kt    域名、固定请求头、签名常量
 * - data/network/Pan123DeviceId.kt     loginuuid 设备标识
 * - data/repository/Pan123ResolveRepository.kt  翻页策略与登录态判定
 *
 * 本次只移植解析主链路：resolveShare / listDir / getDownloadUrl / checkLogin / loginUrl / cookieDomain。
 * 账号密码登录、上传、转存、改名、删除、配额、创建分享、秒传、缩略图均不在范围内（见各方法注释）。
 *
 * 协议要点（与 Android 端逐条对齐）：
 * - 分享列表 GET /b/api/share/get：**匿名即可**，只带 Dart UA，无签名；无提取码时**不能**带 SharePwd
 *   参数（传空值会让服务端报 400 “请输入Next”）。
 * - 分享下载信息 POST /b/api/share/download/info：必须登录（Bearer token）+ 请求头签名，
 *   且固定 platform=android / app-version=39（签名内部仍固定 web/3，两者无关）。
 * - 成功判定：除登录接口外一律 code == 0。
 */

import { util } from '@kit.ArkTS';
import { Log } from '../common/Log';
import { SettingsStore } from '../common/SettingsStore';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { SharePlatform } from '../model/Platform';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

/** 123 云盘接口常量（对齐 Android Pan123Constants） */
class Pan123Constants {
  /** 网页登录页：官网个人盘主页，登录后 localStorage 写入 authorToken */
  static readonly WEB_LOGIN_URL: string = 'https://yun.123pan.cn/';

  /** 登录态归属域名（Web 组件抓取 Cookie 后校验用） */
  static readonly COOKIE_DOMAIN: string = 'https://yun.123pan.cn';

  /** 分享文件列表（GET，匿名、无签名） */
  static readonly SHARE_GET_URL: string = 'https://yun.123pan.cn/b/api/share/get';

  /** 分享下载信息（POST，需登录 + 签名） */
  static readonly SHARE_DOWNLOAD_INFO_URL: string = 'https://www.123865.com/b/api/share/download/info';

  /** 用户信息（GET，校验登录态） */
  static readonly USER_INFO_URL: string = 'https://yun.123pan.cn/b/api/user/info';

  /** 浏览器 UA（web 系抓包） */
  static readonly WEB_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/127.0.0.0 Safari/537.36';

  /** Dart UA（分享列表匿名请求、CDN 直链请求） */
  static readonly DART_UA: string = 'Dart/3.12 (dart:io)';

  /** platform：web（个人盘 / 分享列表） */
  static readonly PLATFORM_WEB: string = 'web';

  /** platform：android（分享下载信息） */
  static readonly PLATFORM_ANDROID: string = 'android';

  /** app-version：web 系 */
  static readonly APP_VERSION_WEB: string = '3';

  /** app-version：android 系（仅分享下载） */
  static readonly APP_VERSION_ANDROID: string = '39';

  /** 分享下载真实直链下载时必须携带的 Referer */
  static readonly DOWNLOAD_REFERER: string = 'https://yun.123pan.cn/';

  /** 数字 0-9 的替换表（原实现只用到前 10 位：0→a 1→d 2→e … 9→i） */
  static readonly SIGN_TABLE: string = 'adefghlmyijnopkqrstubcvwsz';

  /** 签名内部固定 OS / VER（与请求头 platform / app-version 无关） */
  static readonly SIGN_OS: string = 'web';
  static readonly SIGN_VER: string = '3';

  /** timeSign 时间基准偏移：ts + 57600 秒（+16h，按 UTC 格式化） */
  static readonly SIGN_OFFSET_SECONDS: number = 57600;

  /** 分享列表单页条数 */
  static readonly PAGE_SIZE: number = 100;

  /** 翻页硬上限（原实现 50 页，防服务端忽略游标导致死循环） */
  static readonly MAX_PAGES: number = 50;

  /** 根目录 / 游标初值 */
  static readonly ROOT_FILE_ID: string = '0';
  static readonly START_CURSOR: string = '0';

  /** 探测 JSON 跳转时的响应体上限：超过即视为真实文件流 */
  static readonly REDIRECT_PROBE_LIMIT: number = 8192;

  /** 最多跟随几跳 redirect_url */
  static readonly REDIRECT_MAX_HOPS: number = 5;
}

/** 123 云盘响应（一个接口族共用的宽松结构：字段全可选，按需读取） */
interface Pan123Item {
  FileId?: string;
  FileName?: string;
  Size?: number | string;
  /** 1 = 目录，0 = 文件 */
  Type?: number | string;
  S3KeyFlag?: string;
  Etag?: string;
  StorageNode?: string;
  DownloadUrl?: string;
  Thumbnail?: string;
  UpdateAt?: string;
  ParentFileId?: string;
}

interface Pan123Data {
  /** 分享是否已过期（仅分享列表根请求会带） */
  Expired?: boolean;
  /** "-1" 表示没有下一页；空串表示还有下一页 */
  Next?: string;
  InfoList?: Pan123Item[];
  /** 分享下载信息里的直链（分享接口拼 DownloadURL，个人盘接口拼 DownloadUrl） */
  DownloadURL?: string;
  DownloadUrl?: string;
  Nickname?: string;
  SpaceUsed?: number;
  SpacePermanent?: number;
  SpaceTemp?: number;
  /** 123 CDN 的 JSON 跳转页：data.redirect_url */
  redirect_url?: string;
}

interface Pan123Resp {
  code?: number;
  message?: string;
  data?: Pan123Data;
}

/** 签名结果：两个签名请求头 */
class Pan123Sign {
  authKey: string = '';
  authValue: string = '';
}

/**
 * 分享会话：pwdId 里保存的 shareKey + 提取码。
 *
 * NetdiskApi 契约里 pwdId 是“平台返回的分享会话标识”，而 123 的 shareId 本身就是 shareKey
 * （链接 /s/<shareKey>，形如 AbCd-xyz）。listDir 真正需要原样回传的是**提取码**（有提取码才能列目录），
 * 因此这里把两者一起塞进 pwdId：`<shareKey>|<提取码>`，既满足契约（含 shareKey），也保证
 * 后续调用只靠 pwdId 就能工作（UI 只把 pwdId 透传回来，拿不到 pwd）。
 */
class Pan123Session {
  shareKey: string = '';
  pwd: string = '';
}

/** 下载所需的文件引用：fid 编码 `FileId|Size|S3KeyFlag|Etag` */
class Pan123FileRef {
  fileId: string = '';
  fileName: string = '';
  size: number = 0;
  s3KeyFlag: string = '';
  etag: string = '';
}

/** 分享列表的一页 */
class Pan123SharePage {
  files: ShareFile[] = [];
  /** 下一页游标；hasMore 为 false 时无意义 */
  next: string = '';
  hasMore: boolean = false;
}

export class Pan123Api implements NetdiskApi, PersonalDriveApi {
  /** 个人文件信息缓存：fileId → Pan123FileRef */
  private static personalRefs: Map<string, Pan123FileRef> = new Map<string, Pan123FileRef>();
  /** 设备标识（loginuuid）：进程内缓存 + preferences 持久化（键 pan123.device_id） */
  private static deviceUuid: string = '';

  /** preferences 里保存设备标识的键名（对齐 Android Pan123DeviceId 的 PREFS/KEY_UUID 职责） */
  private static readonly DEVICE_ID_KEY: string = 'pan123.device_id';

  private static readonly USER_INFO_PATH: string = '/b/api/user/info';
  private static readonly SHARE_DOWNLOAD_PATH: string = '/b/api/share/download/info';

  platform(): SharePlatform {
    return SharePlatform.PAN123;
  }

  loginUrl(): string {
    return Pan123Constants.WEB_LOGIN_URL;
  }

  cookieDomain(): string {
    return Pan123Constants.COOKIE_DOMAIN;
  }

  /**
   * 校验登录态：GET /b/api/user/info（需要签名 + Bearer token）。
   * cookie 参数即登录令牌（authorToken，与网页 localStorage 同源同形）；空串直接判未登录。
   * 任何网络 / 解析异常都按“未登录”处理（校验接口不该把异常抛给 UI）。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    const token: string = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      return false;
    }
    try {
      const resp: Pan123Resp =
        await this.getAuth(Pan123Constants.USER_INFO_URL, Pan123Api.USER_INFO_PATH, token);
      if (Pan123Api.int(resp.code, -1) !== 0) {
        return false;
      }
      const data: Pan123Data | null | undefined = resp.data;
      if (data === undefined || data === null) {
        return false;
      }
      return Pan123Api.text(data.Nickname).length > 0;
    } catch (e) {
      const err = e as Error;
      Log.warn(`校验 123 云盘登录态失败: ${err.message}`);
      return false;
    }
  }

  /**
   * 打开分享：用分享根目录列表校验提取码，并取标题与根目录文件。
   * 123 的分享列表**允许匿名**（原实现也未带 token），所以 cookie 为空也能打开公开分享；
   * 有提取码时由 SharePwd 参数校验，错误由服务端 code/message 报出。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const shareKey: string = shareId.trim();
    if (shareKey.length === 0) {
      throw new Error('分享标识为空，无法打开 123 云盘分享');
    }
    const sharePwd: string = pwd.trim();
    const first: Pan123SharePage = await this.fetchSharePage(shareKey, sharePwd,
      Pan123Constants.ROOT_FILE_ID, Pan123Constants.START_CURSOR, 1);
    // 根目录也翻页：分享根目录超过 100 项时不能只返回第一页（原实现由 repository 逐页拉取）
    const rootFiles: ShareFile[] = [];
    for (let i = 0; i < first.files.length; i++) {
      rootFiles.push(first.files[i]);
    }
    let rootPage: number = 2;
    let rootMore: boolean = first.hasMore && first.files.length > 0;
    while (rootMore && rootPage <= Pan123Constants.MAX_PAGES) {
      const rest: Pan123SharePage = await this.fetchSharePage(shareKey, sharePwd,
        Pan123Constants.ROOT_FILE_ID, Pan123Constants.START_CURSOR, rootPage);
      for (let j = 0; j < rest.files.length; j++) {
        rootFiles.push(rest.files[j]);
      }
      rootMore = rest.hasMore && rest.files.length > 0;
      rootPage++;
    }

    const detail = new ShareDetail();
    detail.platform = SharePlatform.PAN123;
    detail.shareId = shareKey;
    detail.pwdId = `${shareKey}|${sharePwd}`;
    let title: string = rootFiles.length > 0 ? rootFiles[0].name.trim() : '';
    if (title.length === 0) {
      // 标题取不到时用 shareKey 占位（原实现同样用首个文件名 / shareKey 兜底）
      title = shareKey;
    }
    detail.title = title;
    detail.files = rootFiles;
    return detail;
  }

  /**
   * 列出目录内容：GET /b/api/share/get，dirId 为空串表示根目录。
   * 翻页策略直接照搬原实现（alist 实证）：next 参数始终固定 "0"，翻页靠 Page 递增，
   * 结束条件为 Next == "-1" 或本页为空。
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const session: Pan123Session = Pan123Api.decodePwdId(pwdId, shareId);
    const parentId: string = Pan123Api.rawFileId(dirId);
    const all: ShareFile[] = [];
    let page: number = 1;
    let more: boolean = true;
    while (more && page <= Pan123Constants.MAX_PAGES) {
      const current: Pan123SharePage = await this.fetchSharePage(session.shareKey, session.pwd,
        parentId.length > 0 ? parentId : Pan123Constants.ROOT_FILE_ID,
        Pan123Constants.START_CURSOR, page);
      for (let i = 0; i < current.files.length; i++) {
        all.push(current.files[i]);
      }
      more = current.hasMore && current.files.length > 0;
      page++;
    }
    return all;
  }

  /**
   * 取分享文件直链：POST /b/api/share/download/info（**必须登录**，cookie 即 Bearer token）。
   * 请求体固定 ShareKey / FileID / S3KeyFlag / Size / Etag；下载真实直链时需带
   * Referer: https://yun.123pan.cn/ 与 Dart UA，因此写进 DownloadEntry.headers。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const session: Pan123Session = Pan123Api.decodePwdId(pwdId, shareId);
    const token: string = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('下载 123 云盘分享文件需要登录：请先登录 123 云盘后再试');
    }
    const ref: Pan123FileRef = Pan123Api.decodeFid(fid);
    if (ref.fileId.length === 0) {
      throw new Error('文件标识为空，无法获取 123 云盘下载直链');
    }

    // 请求体手工拼 JSON（ArkTS 禁止对象字面量 + 展开，字段顺序与原实现一致，便于抓包比对）
    const body: string = `{"ShareKey":"${Pan123Api.escape(session.shareKey)}",` +
      `"FileID":"${Pan123Api.escape(ref.fileId)}",` +
      `"S3KeyFlag":"${Pan123Api.escape(ref.s3KeyFlag)}",` +
      `"Size":${ref.size},` +
      `"Etag":"${Pan123Api.escape(ref.etag)}"}`;

    const resp: Pan123Resp = await this.postAuth(Pan123Constants.SHARE_DOWNLOAD_INFO_URL,
      Pan123Api.SHARE_DOWNLOAD_PATH, body, token,
      Pan123Constants.PLATFORM_ANDROID, Pan123Constants.APP_VERSION_ANDROID);
    Pan123Api.checkOk(resp, '获取 123 云盘下载直链失败');

    const data: Pan123Data | null | undefined = resp.data;
    if (data === undefined || data === null) {
      throw new Error('获取 123 云盘下载直链失败：服务端没有返回下载信息');
    }
    // 分享接口拼 DownloadURL；个别响应拼 DownloadUrl（个人盘口径），一并认
    let raw: string = Pan123Api.text(data.DownloadURL).trim();
    if (raw.length === 0) {
      raw = Pan123Api.text(data.DownloadUrl).trim();
    }
    if (raw.length === 0) {
      throw new Error('获取 123 云盘下载直链失败：服务端没有返回下载地址');
    }
    // download-v2?params=<base64> 包装 → 解码出真实 CDN 地址；解码失败则按原值使用
    let url: string = Pan123Api.decodeDownloadUrl(raw);
    if (url.length === 0) {
      url = raw;
    }
    // 直链带 auto_redirect=0 时 CDN 会先回一段 JSON 跳转页，需要循环跟随到最终地址
    url = await this.followRedirect(url);

    const entry: DownloadEntry = DownloadEntry.of('', url, ref.size);
    const headers: Record<string, string> = {};
    headers['Referer'] = Pan123Constants.DOWNLOAD_REFERER;
    // 下载用浏览器 UA（Dart UA 只用于内部接口探测，用到 CDN 上会被判非预期客户端）
    headers['User-Agent'] = Pan123Constants.WEB_UA;
    entry.headers = headers;
    return entry;
  }

  // ---------------- 分享列表 ----------------

  /** 读取分享列表的一页；data.Expired 为真时直接抛“分享已过期” */
  private async fetchSharePage(shareKey: string, sharePwd: string, parentFileId: string,
    next: string, page: number): Promise<Pan123SharePage> {
    const params: string[][] = [];
    params.push(['limit', `${Pan123Constants.PAGE_SIZE}`]);
    params.push(['next', next]);
    params.push(['orderBy', 'file_name']);
    params.push(['orderDirection', 'asc']);
    params.push(['shareKey', HttpClient.enc(shareKey)]);
    params.push(['ParentFileId', HttpClient.enc(parentFileId)]);
    params.push(['Page', `${page}`]);
    if (sharePwd.length > 0) {
      // ⚠️ 无提取码时不传 SharePwd（传空值会让服务端报 400）
      params.push(['SharePwd', HttpClient.enc(sharePwd)]);
    }
    const url: string = `${Pan123Constants.SHARE_GET_URL}?${HttpClient.buildQuery(params)}`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = Pan123Constants.DART_UA;

    const resp: Pan123Resp =
      await this.requestJson(HttpRequest.get(url, headers), '读取 123 云盘分享文件列表');
    Pan123Api.checkOk(resp, '读取 123 云盘分享文件列表失败');

    const out = new Pan123SharePage();
    const data: Pan123Data | null | undefined = resp.data;
    if (data === undefined || data === null) {
      return out;
    }
    // Expired 有时下发字符串 "true"（org.json 的 optBoolean 会兼容，这里自己兼容）
    if (data.Expired === true || Pan123Api.text(data.Expired).toLowerCase() === 'true') {
      throw new Error('分享已过期或被分享者取消');
    }
    out.files = Pan123Api.parseInfoList(data.InfoList);
    const cursor: string = Pan123Api.text(data.Next);
    // 文档 §5.2：Next == "-1" 表示没有下一页；空串表示还有下一页
    out.hasMore = cursor !== '-1';
    out.next = cursor;
    return out;
  }

  /** 解析 InfoList（分享与个人盘结构一致） */
  private static parseInfoList(items: Pan123Item[] | null | undefined): ShareFile[] {
    const out: ShareFile[] = [];
    if (items === undefined || items === null) {
      return out;
    }
    for (let i = 0; i < items.length; i++) {
      const item: Pan123Item | null | undefined = items[i];
      if (item === undefined || item === null) {
        continue;
      }
      const fileId: string = Pan123Api.text(item.FileId);
      if (fileId.length === 0) {
        continue;
      }
      const isDir: boolean = Pan123Api.int(item.Type, 0) === 1;
      const size: number = isDir ? 0 : Pan123Api.int(item.Size, 0);
      const file = new ShareFile();
      file.name = Pan123Api.text(item.FileName);
      file.isDir = isDir;
      file.size = size;
      file.updatedAt = Pan123Api.millis(item.UpdateAt);
      // 缩略图只采信平台给的 https 地址（原实现的 w/h + trade_key 拼装属于缩略图优化，本次省略）
      const thumb: string = Pan123Api.text(item.Thumbnail).trim();
      file.thumbnail = thumb.toLowerCase().startsWith('https://') ? thumb : '';
      if (isDir) {
        // 目录只需要数值 FileId 作导航参数，不带下载元信息（目录不可下载）
        file.fid = fileId;
      } else {
        // 文件把下载所需的元信息编码进 fid（ShareFile 没有 fidToken 字段）
        file.fid = `${fileId}|${size}|${Pan123Api.text(item.S3KeyFlag)}|${Pan123Api.text(item.Etag)}`;
      }
      out.push(file);
    }
    return out;
  }

  // ---------------- 鉴权请求 ----------------

  /** 鉴权 GET（带 auth-key / auth-value 签名头） */
  private async getAuth(url: string, path: string, token: string): Promise<Pan123Resp> {
    const sign: Pan123Sign = Pan123Api.makeSign(path, Pan123Api.nowSeconds());
    const headers: Record<string, string> =
      Pan123Api.authHeaders(Pan123Constants.PLATFORM_WEB, Pan123Constants.APP_VERSION_WEB, sign, token);
    headers['Accept'] = 'application/json, text/plain, */*';
    return this.requestJson(HttpRequest.get(url, headers), '读取 123 云盘数据');
  }

  /** 鉴权 POST（带签名头；签名内部固定 web/3，platform/app-version 只影响请求头） */
  private async postAuth(url: string, path: string, body: string, token: string,
    platform: string, appVersion: string): Promise<Pan123Resp> {
    const sign: Pan123Sign = Pan123Api.makeSign(path, Pan123Api.nowSeconds());
    const headers: Record<string, string> =
      Pan123Api.authHeaders(platform, appVersion, sign, token);
    headers['Content-Type'] = 'application/json;charset=UTF-8';
    return this.requestJson(HttpRequest.post(url, body, headers), '请求 123 云盘接口');
  }

  /** 公共请求头（platform / app-version / authorization / loginuuid / 签名 / UA） */
  private static authHeaders(platform: string, appVersion: string, sign: Pan123Sign,
    token: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['platform'] = platform;
    headers['app-version'] = appVersion;
    headers['authorization'] = `Bearer ${token}`;
    headers['loginuuid'] = Pan123Api.loginuuid();
    headers['auth-key'] = sign.authKey;
    headers['auth-value'] = sign.authValue;
    headers['User-Agent'] = Pan123Constants.WEB_UA;
    return headers;
  }

  /** 发请求并把响应体解析成 JSON；网络异常 / 空响应 / 非法 JSON 都转成中文错误 */
  private async requestJson(req: HttpRequest, what: string): Promise<Pan123Resp> {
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
    const parsed: Pan123Resp | null = Pan123Api.parse(body);
    if (parsed === null) {
      throw new Error(`${what}失败：响应不是合法 JSON（HTTP ${res.status}）`);
    }
    return parsed;
  }

  /** 成功判定：code == 0 */
  private static checkOk(resp: Pan123Resp, fallback: string): void {
    const code: number = Pan123Api.int(resp.code, -1);
    if (code === 0) {
      return;
    }
    let message: string = Pan123Api.text(resp.message);
    if (message.length === 0) {
      message = fallback;
    }
    throw new Error(`${message}（错误码 ${code}）`);
  }

  // ---------------- 签名（文档 §6.2，抓包逐字还原） ----------------

  /**
   * 生成签名头：
   * - auth-key = crc32_hex(替换表映射后的 UTC "YYYYMMDDHHmm"，基准 ts + 57600s)；
   * - auth-value = "<ts>-<random>-<crc32_hex(ts|random|path|web|3|auth_key)>"。
   * @param path URL 路径（含 /b 前缀、不含 host、不含 query）
   */
  private static makeSign(path: string, ts: number): Pan123Sign {
    const shifted: Date = new Date((ts + Pan123Constants.SIGN_OFFSET_SECONDS) * 1000);
    const minute: string = `${shifted.getUTCFullYear()}` +
      `${Pan123Api.pad2(shifted.getUTCMonth() + 1)}` +
      `${Pan123Api.pad2(shifted.getUTCDate())}` +
      `${Pan123Api.pad2(shifted.getUTCHours())}` +
      `${Pan123Api.pad2(shifted.getUTCMinutes())}`;
    let substituted: string = '';
    for (let i = 0; i < minute.length; i++) {
      const digit: number = minute.charCodeAt(i) - 48;
      substituted += Pan123Constants.SIGN_TABLE.charAt(digit >= 0 && digit <= 9 ? digit : 0);
    }
    const authKey: string = Pan123Api.crc32Hex(substituted);
    const random: number = Math.floor(Math.random() * 10000000);
    const data: string = `${ts}|${random}|${path}|${Pan123Constants.SIGN_OS}|` +
      `${Pan123Constants.SIGN_VER}|${authKey}`;
    const sign = new Pan123Sign();
    sign.authKey = authKey;
    sign.authValue = `${ts}-${random}-${Pan123Api.crc32Hex(data)}`;
    return sign;
  }

  /** 标准 CRC-32（IEEE 802.3）→ 无前导零的小写十六进制（与 Java Long.toHexString(crc & 0xFFFFFFFF) 一致） */
  private static crc32Hex(text: string): string {
    const bytes: Uint8Array = Pan123Api.encodeUtf8(text);
    let crc: number = 0xFFFFFFFF;
    for (let i = 0; i < bytes.length; i++) {
      crc = (crc ^ bytes[i]) >>> 0;
      for (let bit = 0; bit < 8; bit++) {
        if ((crc & 1) !== 0) {
          crc = ((crc >>> 1) ^ 0xEDB88320) >>> 0;
        } else {
          crc = crc >>> 1;
        }
      }
    }
    const result: number = (crc ^ 0xFFFFFFFF) >>> 0;
    return result.toString(16);
  }

  /** 当前秒级时间戳 */
  private static nowSeconds(): number {
    return Math.floor(Date.now() / 1000);
  }

  private static pad2(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  /**
   * 设备标识（loginuuid，32 位小写十六进制）。
   *
   * 对齐 Android Pan123DeviceId：123 把这个值当设备指纹做风控（账号密码登录也带它），
   * 每次启动都换新值会被当成新设备、更容易被要求过验证。所以首次生成后落盘到
   * SettingsStore（键 pan123.device_id），之后一直复用；已有值会先校验形态（必须 32 位 hex）。
   *
   * 例外：SettingsStore 还没 init 时（getString 返回默认值、putString 空操作），
   * 退化为进程内临时值——只影响风控观感，不影响功能。
   */
  private static loginuuid(): string {
    if (Pan123Api.deviceUuid.length > 0) {
      return Pan123Api.deviceUuid;
    }
    let saved: string = '';
    try {
      saved = SettingsStore.get().getString(Pan123Api.DEVICE_ID_KEY, '');
    } catch (e) {
      const err = e as Error;
      Log.warn(`读取 123 云盘设备标识失败: ${err.message}`);
      saved = '';
    }
    if (Pan123Api.isHex32(saved)) {
      Pan123Api.deviceUuid = saved.toLowerCase();
      return Pan123Api.deviceUuid;
    }
    const raw: string = util.generateRandomUUID(false);
    const generated: string = raw.replace(/-/g, '').toLowerCase();
    Pan123Api.deviceUuid = generated;
    try {
      // 落盘的必须就是以后要用的那个值，否则「换了设备」的判断会跟着一起飘
      SettingsStore.get().putString(Pan123Api.DEVICE_ID_KEY, generated);
    } catch (e) {
      const err = e as Error;
      Log.warn(`保存 123 云盘设备标识失败: ${err.message}`);
    }
    return Pan123Api.deviceUuid;
  }

  /** 32 位十六进制形态校验（对齐原实现 HEX32 正则） */
  private static isHex32(value: string): boolean {
    if (value.length !== 32) {
      return false;
    }
    for (let i = 0; i < value.length; i++) {
      const code: number = value.toLowerCase().charCodeAt(i);
      const isDigit: boolean = code >= 0x30 && code <= 0x39;
      const isLetter: boolean = code >= 0x61 && code <= 0x66;
      if (!isDigit && !isLetter) {
        return false;
      }
    }
    return true;
  }

  // ---------------- 直链解码 / 跳转跟随 ----------------

  /**
   * 解码 123 下载 URL（两种形态）：
   * - 形态 1：整段 base64（不含 "://"）；
   * - 形态 2：download-v2?params=<base64 URL-safe>。
   * @returns 解出的地址；无法解码时返回空串（调用方按原值回退）
   */
  private static decodeDownloadUrl(downloadUrl: string): string {
    const trimmed: string = downloadUrl.trim();
    if (trimmed.length === 0) {
      return '';
    }
    if (trimmed.indexOf('://') < 0) {
      const plain: string = Pan123Api.base64Decode(trimmed);
      return plain.toLowerCase().startsWith('http') ? plain : '';
    }
    const idx: number = trimmed.indexOf('params=');
    if (idx < 0) {
      return '';
    }
    let params: string = trimmed.substring(idx + 'params='.length);
    const amp: number = params.indexOf('&');
    if (amp >= 0) {
      params = params.substring(0, amp);
    }
    const normalized: string = params.replace(/-/g, '+').replace(/_/g, '/');
    return Pan123Api.base64Decode(normalized);
  }

  /** base64 → 文本（失败返回空串） */
  private static base64Decode(value: string): string {
    const cleaned: string = Pan123Api.stripWhitespace(value);
    if (cleaned.length === 0) {
      return '';
    }
    try {
      const helper: util.Base64Helper = new util.Base64Helper();
      const bytes: Uint8Array = helper.decodeSync(cleaned, util.Type.BASIC);
      return Pan123Api.decodeUtf8(bytes);
    } catch (e) {
      const err = e as Error;
      Log.warn(`123 直链 base64 解码失败: ${err.message}`);
      return '';
    }
  }

  private static stripWhitespace(value: string): string {
    let out: string = '';
    for (let i = 0; i < value.length; i++) {
      const ch: string = value.charAt(i);
      if (ch !== ' ' && ch !== '\n' && ch !== '\r' && ch !== '\t') {
        out += ch;
      }
    }
    return out;
  }

  /**
   * 跟随 123 CDN 的 redirect_url（最多 5 跳）。
   *
   * 与原实现的差异：原实现对每一跳都发 GET 再按 Content-Length 决定是否读取；
   * 这里**只在 URL 明确带 auto_redirect=0 时才探测**——那种地址回的是小 JSON 跳转页，
   * 而普通 CDN 直链发 GET 会把整个文件读进内存（鸿蒙 http 没有“只读前 N 字节”的选项）。
   */
  private async followRedirect(initialUrl: string): Promise<string> {
    let url: string = initialUrl;
    for (let hop = 0; hop < Pan123Constants.REDIRECT_MAX_HOPS; hop++) {
      if (url.indexOf('auto_redirect=0') < 0) {
        break;
      }
      const next: string = await this.probeRedirect(url);
      if (next.length === 0) {
        break;
      }
      url = next;
    }
    return url;
  }

  /** 探测单跳：响应为小 JSON 且含 data.redirect_url 时返回新地址，否则返回空串 */
  private async probeRedirect(url: string): Promise<string> {
    const headers: Record<string, string> = {};
    headers['Referer'] = Pan123Constants.DOWNLOAD_REFERER;
    headers['User-Agent'] = Pan123Constants.DART_UA;
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.get(url, headers));
    } catch (e) {
      const err = e as Error;
      HttpClient.logFailure('探测 123 跳转页', err);
      return '';
    }
    if (!res.ok()) {
      return '';
    }
    // 没有 Content-Length 就无法预判响应体大小，直接放弃探测（绝不把文件流读进内存）
    const length: number = Pan123Api.int(res.headers['content-length'], -1);
    if (length < 0 || length > Pan123Constants.REDIRECT_PROBE_LIMIT) {
      return '';
    }
    const body: string = res.text.trim();
    if (!body.startsWith('{')) {
      return '';
    }
    const parsed: Pan123Resp | null = Pan123Api.parse(body);
    if (parsed === null) {
      return '';
    }
    const data: Pan123Data | null | undefined = parsed.data;
    if (data === undefined || data === null) {
      return '';
    }
    return Pan123Api.text(data.redirect_url).trim();
  }

  // ---------------- 通用工具 ----------------

  /** JSON.parse 包一层：非法 JSON 返回 null（不把 SyntaxError 抛给 UI） */
  private static parse(body: string): Pan123Resp | null {
    try {
      return JSON.parse(body) as Pan123Resp;
    } catch (e) {
      const err = e as Error;
      Log.warn(`123 云盘响应解析失败: ${err.message}`);
      return null;
    }
  }

  /**
   * cookie 参数 → Bearer token。
   * 123 的登录态实际是 localStorage 里的 authorToken（不是真正的 Cookie），
   * 但登录页可能把整串 Cookie 存下来，所以两种形态都认：含 authorToken= 时取该值，否则按原值当 token。
   */
  private static tokenOf(cookie: string): string {
    const raw: string = cookie.trim();
    const key: string = 'authorToken=';
    const idx: number = raw.indexOf(key);
    if (idx < 0) {
      return raw;
    }
    let value: string = raw.substring(idx + key.length);
    const semi: number = value.indexOf(';');
    if (semi >= 0) {
      value = value.substring(0, semi);
    }
    return value.trim();
  }

  /** pwdId → 会话（`<shareKey>|<提取码>`；没有分隔符时按只传了提取码兼容） */
  private static decodePwdId(pwdId: string, shareId: string): Pan123Session {
    const raw: string = `${pwdId}`.trim();
    const session = new Pan123Session();
    const idx: number = raw.indexOf('|');
    if (idx >= 0) {
      session.shareKey = raw.substring(0, idx).trim();
      session.pwd = raw.substring(idx + 1).trim();
    } else {
      session.pwd = raw;
    }
    if (session.shareKey.length === 0) {
      session.shareKey = `${shareId}`.trim();
    }
    return session;
  }

  /** 目录导航参数 → 数值 FileId（去掉编码在 fid 里的下载元信息） */
  private static rawFileId(fid: string): string {
    const raw: string = `${fid}`.trim();
    const idx: number = raw.indexOf('|');
    return idx >= 0 ? raw.substring(0, idx) : raw;
  }

  /** 文件 fid → 下载引用（`FileId|Size|S3KeyFlag|Etag`） */
  private static decodeFid(fid: string): Pan123FileRef {
    const parts: string[] = `${fid}`.trim().split('|');
    const ref = new Pan123FileRef();
    ref.fileId = parts.length > 0 ? parts[0].trim() : '';
    ref.size = parts.length > 1 ? Pan123Api.int(parts[1], 0) : 0;
    ref.s3KeyFlag = parts.length > 2 ? parts[2] : '';
    ref.etag = parts.length > 3 ? parts[3] : '';
    return ref;
  }

  /** JSON 字符串转义（手工拼请求体用） */
  private static escape(value: string): string {
    let out: string = '';
    for (let i = 0; i < value.length; i++) {
      const ch: string = value.charAt(i);
      if (ch === '"') {
        out += '\\"';
      } else if (ch === '\\') {
        out += '\\\\';
      } else if (ch.charCodeAt(0) < 0x20) {
        out += ' ';
      } else {
        out += ch;
      }
    }
    return out;
  }

  /**
   * 取字符串字段；缺失 / JSON null / "null" 一律当空串（对齐 org.json optString 的坑）。
   *
   * ⚠️ 必须把 number / boolean 也转成字符串：123 的 `FileId`、`Size` 在响应里是**数字**，
   * ArkTS 的 `as` 断言不会做运行时转换，直接把 number 当 string 用，后面一调
   * `.trim()` / `.split()` 就会抛 `undefined is not callable`（真机点「打开」目录时崩的就是这里）。
   */
  private static text(value: string | number | boolean | null | undefined): string {
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'number') {
      return Number.isNaN(value) ? '' : `${value}`;
    }
    if (typeof value === 'boolean') {
      return value ? 'true' : 'false';
    }
    const s: string = value;
    return s === 'null' || s === 'undefined' ? '' : s;
  }

  /** 取整数字段（兼容字符串数字；解析不了给 fallback） */
  private static int(value: number | string | null | undefined, fallback: number): number {
    if (value === undefined || value === null) {
      return fallback;
    }
    if (typeof value === 'number') {
      return Math.floor(value);
    }
    return Pan123Api.toInt(value, fallback);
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

  /** 时间字段 → 毫秒；解析不了给 0（123 的 UpdateAt 是 ISO 字符串） */
  private static millis(value: string | null | undefined): number {
    const raw: string = Pan123Api.text(value).trim();
    if (raw.length === 0) {
      return 0;
    }
    const parsed: number = Date.parse(raw);
    // 非法日期得到 NaN，NaN > 0 为 false，直接落到 0
    return parsed > 0 ? parsed : 0;
  }

  /** UTF-8 编码（CRC-32 需要字节序列；不依赖 TextEncoder，避免平台差异） */
  private static encodeUtf8(text: string): Uint8Array {
    const out: number[] = [];
    for (let i = 0; i < text.length; i++) {
      let cp: number = text.charCodeAt(i);
      if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.length) {
        const low: number = text.charCodeAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
          i++;
        }
      }
      if (cp < 0x80) {
        out.push(cp);
      } else if (cp < 0x800) {
        out.push(0xC0 | (cp >> 6));
        out.push(0x80 | (cp & 0x3F));
      } else if (cp < 0x10000) {
        out.push(0xE0 | (cp >> 12));
        out.push(0x80 | ((cp >> 6) & 0x3F));
        out.push(0x80 | (cp & 0x3F));
      } else {
        out.push(0xF0 | (cp >> 18));
        out.push(0x80 | ((cp >> 12) & 0x3F));
        out.push(0x80 | ((cp >> 6) & 0x3F));
        out.push(0x80 | (cp & 0x3F));
      }
    }
    const bytes: Uint8Array = new Uint8Array(out.length);
    for (let i = 0; i < out.length; i++) {
      bytes[i] = out[i];
    }
    return bytes;
  }

  /** UTF-8 解码（只用于解码直链，失败字节直接跳过） */
  private static decodeUtf8(bytes: Uint8Array): string {
    let out: string = '';
    let i: number = 0;
    while (i < bytes.length) {
      const b0: number = bytes[i];
      if (b0 < 0x80) {
        out += String.fromCharCode(b0);
        i++;
      } else if (b0 >= 0xC0 && b0 < 0xE0 && i + 1 < bytes.length) {
        out += String.fromCharCode(((b0 & 0x1F) << 6) | (bytes[i + 1] & 0x3F));
        i += 2;
      } else if (b0 >= 0xE0 && b0 < 0xF0 && i + 2 < bytes.length) {
        out += String.fromCharCode(((b0 & 0x0F) << 12) | ((bytes[i + 1] & 0x3F) << 6) |
          (bytes[i + 2] & 0x3F));
        i += 3;
      } else if (b0 >= 0xF0 && i + 3 < bytes.length) {
        const cp: number = ((b0 & 0x07) << 18) | ((bytes[i + 1] & 0x3F) << 12) |
          ((bytes[i + 2] & 0x3F) << 6) | (bytes[i + 3] & 0x3F);
        const offset: number = cp - 0x10000;
        out += String.fromCharCode(0xD800 + (offset >> 10));
        out += String.fromCharCode(0xDC00 + (offset & 0x3FF));
        i += 4;
      } else {
        i++;
      }
    }
    return out;
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  async getQuota(cookie: string): Promise<DriveQuota | null> {
    const token = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      return null;
    }
    try {
      const resp = await this.getAuth(Pan123Constants.USER_INFO_URL, Pan123Api.USER_INFO_PATH, token);
      if (Pan123Api.int(resp.code, -1) !== 0 || resp.data === undefined || resp.data === null) {
        return null;
      }
      return new DriveQuota(resp.data.SpaceUsed ?? 0, resp.data.SpacePermanent ?? 0);
    } catch (e) {
      return null;
    }
  }

  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    const token = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录 123 云盘');
    }
    const parentId = dirId.length > 0 ? dirId : '0';
    const path = '/b/api/file/list/new';
    const url = `https://yun.123pan.cn${path}?driveId=0&limit=100&next=0` +
      `&orderBy=file_name&orderDirection=asc&parentFileId=${encodeURIComponent(parentId)}&trashed=false&Page=1`;
    const resp = await this.getAuth(url, path, token);
    if (Pan123Api.int(resp.code, -1) !== 0) {
      throw new Error(`123 云盘：${Pan123Api.text(resp.message) || '获取目录失败'}`);
    }
    const items = resp.data?.InfoList ?? [];
    const files: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const fid = Pan123Api.text(it.FileId);
      const name = Pan123Api.text(it.FileName);
      const isDir = Pan123Api.int(it.Type, 0) === 1;
      const size = isDir ? 0 : Pan123Api.int(it.Size, 0);
      if (!isDir && fid.length > 0) {
        const ref = new Pan123FileRef();
        ref.fileId = fid;
        ref.fileName = name;
        ref.size = size;
        ref.s3KeyFlag = Pan123Api.text(it.S3KeyFlag);
        ref.etag = Pan123Api.text(it.Etag);
        Pan123Api.personalRefs.set(fid, ref);
      }
      const f = new ShareFile();
      f.fid = fid;
      f.name = name;
      f.isDir = isDir;
      f.size = size;
      files.push(f);
    }
    return files;
  }

  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    const token = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录 123 云盘');
    }
    const ref = Pan123Api.personalRefs.get(fid);
    const path = '/b/api/file/download_info';
    const url = `https://yun.123pan.cn${path}`;
    const safeName = (ref?.fileName ?? '').replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const body = `{"driveId":0,"etag":"${ref?.etag ?? ''}","fileId":${fid},"s3keyFlag":"${ref?.s3KeyFlag ?? ''}","type":0,"fileName":"${safeName}","size":${ref?.size ?? 0}}`;
    const resp = await this.postAuth(url, path, body, token,
      Pan123Constants.PLATFORM_WEB, Pan123Constants.APP_VERSION_WEB);
    if (Pan123Api.int(resp.code, -1) !== 0) {
      throw new Error(`123 云盘：${Pan123Api.text(resp.message) || '取直链失败'}`);
    }
    const rawUrl = Pan123Api.text(resp.data?.DownloadUrl);
    if (rawUrl.length === 0) {
      throw new Error('123 云盘未返回下载链接');
    }
    const finalUrl = await this.followRedirect(rawUrl);
    const entry = new DownloadEntry();
    entry.name = ref?.fileName ?? '';
    entry.url = finalUrl;
    entry.size = ref?.size ?? 0;
    entry.headers = { 'User-Agent': Pan123Constants.WEB_UA };
    return entry;
  }

  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    const token = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录 123 云盘');
    }
    const pdir = parentId.length > 0 ? parentId : '0';
    const path = '/b/api/file/upload_request';
    const url = `https://yun.123pan.cn${path}`;
    const safeName = name.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const body = `{"driveId":0,"etag":"","fileName":"${safeName}","parentFileId":${pdir},"size":0,"type":1,"duplicate":1}`;
    const resp = await this.postAuth(url, path, body, token,
      Pan123Constants.PLATFORM_WEB, Pan123Constants.APP_VERSION_WEB);
    if (Pan123Api.int(resp.code, -1) !== 0) {
      throw new Error(`123 云盘：${Pan123Api.text(resp.message) || '新建文件夹失败'}`);
    }
  }

  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    const token = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录 123 云盘');
    }
    const path = '/b/api/file/rename';
    const url = `https://yun.123pan.cn${path}`;
    const safeName = newName.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const body = `{"driveId":0,"fileId":${fid},"fileName":"${safeName}"}`;
    const resp = await this.postAuth(url, path, body, token,
      Pan123Constants.PLATFORM_WEB, Pan123Constants.APP_VERSION_WEB);
    if (Pan123Api.int(resp.code, -1) !== 0) {
      throw new Error(`123 云盘：${Pan123Api.text(resp.message) || '重命名失败'}`);
    }
  }

  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    const token = Pan123Api.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录 123 云盘');
    }
    const path = '/b/api/file/trash';
    const url = `https://yun.123pan.cn${path}`;
    const body = `{"driveId":0,"fileTrashInfoList":[{"fileId":${fid}}],"operation":true}`;
    const resp = await this.postAuth(url, path, body, token,
      Pan123Constants.PLATFORM_WEB, Pan123Constants.APP_VERSION_WEB);
    if (Pan123Api.int(resp.code, -1) !== 0) {
      throw new Error(`123 云盘：${Pan123Api.text(resp.message) || '删除失败'}`);
    }
  }
}
