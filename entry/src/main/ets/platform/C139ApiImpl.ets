/*
 * YunX (云析) 鸿蒙版 - 139 网盘（中国移动 · 和彩云）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/network/{C139Api,C139Constants,C139DeviceInfo,C139Kouling}.kt 与
 * data/repository/C139ResolveRepository.kt：
 *   resolveShare   → getOutLinkGeneral（取标题 + 明文提取码）+ getOutLinkInfoV6（列根目录）
 *   listDir        → getOutLinkInfoV6（pCaID + 200 条翻页）
 *   getDownloadUrl → dlFromOutLinkV3（data.redrUrl，OBS 预签名直链，约 900s 有效）
 *   个人云盘管理   → PersonalDriveApi（personal-kd-njs 的明文 JSON + Authorization + mcloud-sign）
 *
 * 按任务要求省略（与 NetdiskApi 契约无关）：账号密码/短信登录、上传、转存与临时目录清理、移动、
 * 创建分享、缩略图、口令 XML 链路（AES-192，见文件末尾说明）。
 *
 * 协议要点（照抄原实现，改动前先看 Android 侧注释）：
 *   1. 分享请求体一律 AES-128-CBC（固定密钥 PVGDwmcvfs1uV3d1，随机 IV 前置 16 字节）后 base64；
 *      响应同密钥解密，网关偶尔明文透传，需要兜底解析。
 *   2. 列目录 / 取直链必须带 hcy-cool-flag: 1 与浏览器 UA（缺了业务层拿不到明文 → 9530）。
 *   3. 取直链额外带 mcloud-sign: <ts>,<rand>,<sign>，签名按「明文 body」算（见 C139Codec）。
 *   4. 列目录是匿名端点：不带 Authorization、不带 mcloud-*，body 的 account 固定空串，
 *      根目录 pCaID 必须传 "root"（空串会被判 pCaID 不能为空）；提取码放 passwd，错误回 9188。
 *   5. 139 把子文件夹放 caLst、文件放 coLst，coType == 2 也可能是文件夹 → 两处都要解析。
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { SharePlatform } from '../model/Platform';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

// ---------- 分享接口 JSON 结构（全部用 interface 描述，JSON.parse 后 as 断言） ----------

/** getOutLinkGeneral 的单个分享项：lkName = 标题，passwd = 服务端明文回吐的提取码 */
interface C139GeneralItem {
  lkName?: string;
  passwd?: string;
}

interface C139GeneralRespInner {
  outLinkGeneral?: C139GeneralItem[];
}

interface C139GeneralData {
  getOutLinkGeneralResp?: C139GeneralRespInner;
}

interface C139GeneralResp {
  success?: boolean;
  resultCode?: string | number;
  desc?: string;
  data?: C139GeneralData;
}

/** getOutLinkInfoV6 的 caLst 项：子文件夹 */
interface C139CaItem {
  caID?: string;
  caName?: string;
  udTime?: string | number;
  ctTime?: string | number;
}

/** getOutLinkInfoV6 的 coLst 项：文件，coType == 2 时也是文件夹 */
interface C139CoItem {
  coID?: string;
  coName?: string;
  coSize?: string | number;
  isdir?: boolean;
  coType?: string | number;
  udTime?: string | number;
  ctTime?: string | number;
}

interface C139ListData {
  caLst?: C139CaItem[];
  coLst?: C139CoItem[];
}

interface C139ListResp {
  success?: boolean;
  resultCode?: string | number;
  desc?: string;
  data?: C139ListData;
}

/** dlFromOutLinkV3：redrUrl 即 OBS 签名直链；响应通常不含文件名 */
interface C139DownloadData {
  redrUrl?: string;
  fileName?: string;
  coName?: string;
  coSize?: string | number;
  size?: string | number;
}

interface C139DownloadResp {
  success?: boolean;
  resultCode?: string | number;
  desc?: string;
  data?: C139DownloadData;
}

// ---------- 请求体结构（字段顺序即 JSON.stringify 的键序，签名依赖它，别随手调换） ----------

interface C139GeneralReqBody {
  linkID: string;
  isPasswd: number;
  account: string;
}

interface C139GeneralReqWrap {
  getOutLinkGeneralReq: C139GeneralReqBody;
}

interface C139InfoReqBody {
  account: string;
  linkID: string;
  passwd: string;
  caSrt: number;
  coSrt: number;
  srtDr: number;
  bNum: number;
  pCaID: string;
  eNum: number;
}

interface C139InfoReqWrap {
  getOutLinkInfoReq: C139InfoReqBody;
}

interface C139CoIdLst {
  item: string[];
}

interface C139CommonAccount {
  account: string;
  accountType: number;
}

interface C139DlReqBody {
  account: string;
  linkID: string;
  coIDLst: C139CoIdLst;
  commonAccountInfo: C139CommonAccount;
}

interface C139DlReqWrap {
  dlFromOutLinkReqV3: C139DlReqBody;
}

/** 个人云盘（personal-kd-njs）列表项：type == "folder" 为目录，size / updatedAt 可能是数字或字符串 */
interface C139CloudItem {
  fileId?: string;
  name?: string;
  size?: string | number;
  type?: string;
  updatedAt?: string | number;
}

/** 个人云盘接口 data 节点：列表 / 建目录 / 下载 / 配额共用一个宽松结构 */
interface C139CloudData {
  items?: C139CloudItem[];
  nextPageCursor?: string | null;
  fileId?: string;
  url?: string;
  size?: string | number;
  name?: string;
  diskSize?: string | number;
  freeDiskSize?: string | number;
  quotaList?: C139QuotaItem[];
}

interface C139QuotaItem {
  usedSize?: string | number;
}

interface C139CloudResp {
  success?: boolean;
  code?: string | number;
  message?: string;
  desc?: string;
  data?: C139CloudData;
}

/**
 * 编码工具（纯 ArkTS，无三方库）：
 * UTF-8 / Base64 / hex / Java URLEncoder 等价实现。
 *
 * 为什么自己写而不是用 buffer：mcloud-sign 的输入是「逐字符排序后的 encodeURIComponent 结果」，
 * 必须与 Android 侧 URLEncoder + 手工替换（%21→! 等）产出**逐字节一致**的串，自己实现才好对齐。
 */
class C139Codec {
  private static readonly HEX_LOWER: string = '0123456789abcdef';
  private static readonly HEX_UPPER: string = '0123456789ABCDEF';
  private static readonly B64_TABLE: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  /** Java URLEncoder 不转义的字符（已含 %21/%27/%28/%29/%2A 还原后的 ! ' ( ) *） */
  private static readonly URL_SAFE: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_*!\'()';

  /** 字符串 → UTF-8 字节 */
  static utf8(text: string): Uint8Array {
    const out: number[] = [];
    let i: number = 0;
    while (i < text.length) {
      let code: number = text.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
        const low: number = text.charCodeAt(i + 1);
        if (low >= 0xdc00 && low <= 0xdfff) {
          code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
          i++;
        }
      }
      if (code < 0x80) {
        out.push(code);
      } else if (code < 0x800) {
        out.push(0xc0 | (code >> 6));
        out.push(0x80 | (code & 0x3f));
      } else if (code < 0x10000) {
        out.push(0xe0 | (code >> 12));
        out.push(0x80 | ((code >> 6) & 0x3f));
        out.push(0x80 | (code & 0x3f));
      } else {
        out.push(0xf0 | (code >> 18));
        out.push(0x80 | ((code >> 12) & 0x3f));
        out.push(0x80 | ((code >> 6) & 0x3f));
        out.push(0x80 | (code & 0x3f));
      }
      i++;
    }
    const bytes: Uint8Array = new Uint8Array(out.length);
    for (let k = 0; k < out.length; k++) {
      bytes[k] = out[k];
    }
    return bytes;
  }

  /** UTF-8 字节 → 字符串（非法序列处停止，不抛异常） */
  static text(bytes: Uint8Array): string {
    let out: string = '';
    let i: number = 0;
    while (i < bytes.length) {
      const b0: number = bytes[i];
      let code: number = 0;
      let extra: number = 0;
      if (b0 < 0x80) {
        code = b0;
        extra = 0;
      } else if ((b0 & 0xe0) === 0xc0) {
        code = b0 & 0x1f;
        extra = 1;
      } else if ((b0 & 0xf0) === 0xe0) {
        code = b0 & 0x0f;
        extra = 2;
      } else if ((b0 & 0xf8) === 0xf0) {
        code = b0 & 0x07;
        extra = 3;
      } else {
        return out;
      }
      if (i + extra >= bytes.length) {
        return out;
      }
      for (let k = 1; k <= extra; k++) {
        const b: number = bytes[i + k];
        if ((b & 0xc0) !== 0x80) {
          return out;
        }
        code = (code << 6) | (b & 0x3f);
      }
      if (code > 0xffff) {
        const v: number = code - 0x10000;
        out += String.fromCharCode(0xd800 + (v >> 10));
        out += String.fromCharCode(0xdc00 + (v & 0x3ff));
      } else {
        out += String.fromCharCode(code);
      }
      i += extra + 1;
    }
    return out;
  }

  /** 字节 → Base64（无换行，对齐 Base64.NO_WRAP） */
  static base64(bytes: Uint8Array): string {
    let out: string = '';
    let i: number = 0;
    while (i + 2 < bytes.length) {
      const n: number = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      out += C139Codec.B64_TABLE.charAt((n >> 18) & 63);
      out += C139Codec.B64_TABLE.charAt((n >> 12) & 63);
      out += C139Codec.B64_TABLE.charAt((n >> 6) & 63);
      out += C139Codec.B64_TABLE.charAt(n & 63);
      i += 3;
    }
    const rest: number = bytes.length - i;
    if (rest === 1) {
      const n: number = bytes[i] << 16;
      out += C139Codec.B64_TABLE.charAt((n >> 18) & 63);
      out += C139Codec.B64_TABLE.charAt((n >> 12) & 63);
      out += '==';
    } else if (rest === 2) {
      const n: number = (bytes[i] << 16) | (bytes[i + 1] << 8);
      out += C139Codec.B64_TABLE.charAt((n >> 18) & 63);
      out += C139Codec.B64_TABLE.charAt((n >> 12) & 63);
      out += C139Codec.B64_TABLE.charAt((n >> 6) & 63);
      out += '=';
    }
    return out;
  }

  /** Base64 → 字节；非法字符忽略、遇到 '=' 结束（比 Android 宽松，宁可解出脏数据也不抛） */
  static base64Decode(text: string): Uint8Array {
    const bytes: number[] = [];
    let buffer: number = 0;
    let bits: number = 0;
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (ch === '=') {
        break;
      }
      const value: number = C139Codec.B64_TABLE.indexOf(ch);
      if (value < 0) {
        continue;
      }
      buffer = ((buffer << 6) | value) & 0xffffff;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        bytes.push((buffer >> bits) & 0xff);
      }
    }
    const out: Uint8Array = new Uint8Array(bytes.length);
    for (let i = 0; i < bytes.length; i++) {
      out[i] = bytes[i];
    }
    return out;
  }

  static hexLower(bytes: Uint8Array): string {
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const b: number = bytes[i];
      out += C139Codec.HEX_LOWER.charAt((b >> 4) & 15);
      out += C139Codec.HEX_LOWER.charAt(b & 15);
    }
    return out;
  }

  /**
   * 等价于 Android 端 `URLEncoder.encode(s, "UTF-8")` + 一串 replace：
   * 空格 → %20，! ' ( ) * 还原成字面量，其余非安全字节一律 %XX（大写十六进制）。
   * '~' 按 Java 口径转成 %7E（JS 的 encodeURIComponent 会保留，不能用）。
   */
  static javaEncode(text: string): string {
    const bytes: Uint8Array = C139Codec.utf8(text);
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const b: number = bytes[i];
      if (b < 0x80) {
        const ch: string = String.fromCharCode(b);
        if (C139Codec.URL_SAFE.indexOf(ch) >= 0) {
          out += ch;
          continue;
        }
        if (ch === ' ') {
          out += '%20';
          continue;
        }
        out += '%' + C139Codec.HEX_UPPER.charAt((b >> 4) & 15) + C139Codec.HEX_UPPER.charAt(b & 15);
        continue;
      }
      out += '%' + C139Codec.HEX_UPPER.charAt((b >> 4) & 15) + C139Codec.HEX_UPPER.charAt(b & 15);
    }
    return out;
  }
}

/**
 * 139（和彩云）网盘实现。
 *
 * 登录态：Cookie 字符串（含 authorization / Login_UserNumber / ORCHES-I-ACCOUNT-* 等字段），
 * 与 Android 端一致由 WebView 登录后抓取。分享列目录允许匿名（原实现即匿名端点），
 * 取直链必须能解出账号（account），否则抛中文错误要求登录。
 */
export class C139Api implements NetdiskApi, PersonalDriveApi {
  // ---- 常量（对齐 C139Constants.kt） ----
  private static readonly LOGIN_URL: string = 'https://yun.139.com/m/#/login';
  /** 抓 Cookie 的主域名（fast login 的 Os_SSo_Sid + RMKEY 在此域） */
  private static readonly COOKIE_DOMAIN: string = 'https://mail.10086.cn';
  /** 个人云盘管理 host：明文 JSON + Authorization + mcloud-sign */
  private static readonly CLOUD_BASE: string = 'https://personal-kd-njs.yun.139.com';
  private static readonly FILE_LIST_URL: string = `${C139Api.CLOUD_BASE}/hcy/file/list`;
  private static readonly FILE_CREATE_URL: string = `${C139Api.CLOUD_BASE}/hcy/file/create`;
  private static readonly FILE_UPDATE_URL: string = `${C139Api.CLOUD_BASE}/hcy/file/update`;
  private static readonly BATCH_TRASH_URL: string = `${C139Api.CLOUD_BASE}/hcy/recyclebin/batchTrash`;
  private static readonly DOWNLOAD_URL: string = `${C139Api.CLOUD_BASE}/hcy/file/getDownloadUrl`;
  private static readonly QUOTA_URL: string = 'https://user-njs.yun.139.com/user/disk/quota/detail';
  /** 个人盘根目录约定：与列表 parentFileId 一致，用 "/" 而不是空串 */
  private static readonly ROOT_FILE_ID: string = '/';
  /** 个人盘管理接口渠道/上下文头（缺失 → 04000005 认证失败；值来自成功抓包，别改） */
  private static readonly YUN_CHANNEL_SOURCE: string = '10000034';
  private static readonly MCLOUD_VERSION: string = '7.17.9';
  private static readonly MCLOUD_CLIENT: string = '10701';
  private static readonly MCLOUD_CHANNEL: string = '1000101';
  private static readonly YUN_MODULE_TYPE: string = '100';
  private static readonly M4C_SRC: string = '10002';
  private static readonly M4C_CALLER: string = 'PC';
  private static readonly CLOUD_X_DEVICEINFO: string =
    '||9|7.17.9|chrome|116.0.0.0|2cdaf7ada9e353c70eba99092e177991||windows 10||zh-CN|||';
  private static readonly CLOUD_X_CLIENT_INFO: string =
    '||9|7.17.9|chrome|116.0.0.0|2cdaf7ada9e353c70eba99092e177991||windows 10||zh-CN|||dW5kZWZpbmVk||';
  private static readonly SHARE_LIST_URL: string =
    'https://share-kd-njs.yun.139.com/yun-share/richlifeApp/devapp/IOutLink/getOutLinkInfoV6';
  private static readonly SHARE_LINK_URL: string =
    'https://share-kd-njs.yun.139.com/yun-share/richlifeApp/devapp/IOutLink/dlFromOutLinkV3';
  private static readonly SHARE_GENERAL_URL: string =
    'https://share-kd-njs.yun.139.com/yun-share/richlifeApp/devapp/IOutLink/getOutLinkGeneral';
  /** §14 分享接口 AES-128-CBC 固定密钥（16 字节，所有账号共用） */
  private static readonly SHARE_AES_KEY: string = 'PVGDwmcvfs1uV3d1';
  /** 分享接口设备/渠道头（设备头修复文档 §3：缺任一即 9530） */
  private static readonly SHARE_X_DEVICEINFO: string = '||3|12.27.0|||||chrome 150.0.0.0|360X444|zh-cn|||';
  private static readonly SHARE_X_HUAWEI_CHANNELSRC: string = '10245500';
  private static readonly SHARE_X_MM_SOURCE: string = '0002';
  /** 分享接口 UA：必须是浏览器/WebView UA，不能用默认 okhttp/ArkTS UA */
  private static readonly SHARE_MOBILE_UA: string =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/150.0.0.0 Mobile Safari/537.36';
  /** 下载直链的 CDN 只认 PC 浏览器 UA（对齐 C139Constants.PC_UA） */
  private static readonly PC_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/120.0.0.0 Safari/537.36';
  /** 列目录单页条数（原实现 200） */
  private static readonly PAGE_SIZE: number = 200;
  /** 翻页封顶，防服务端异常死循环 */
  private static readonly MAX_BEGIN: number = 20000;

  platform(): SharePlatform {
    return SharePlatform.C139;
  }

  loginUrl(): string {
    return C139Api.LOGIN_URL;
  }

  cookieDomain(): string {
    return C139Api.COOKIE_DOMAIN;
  }

  /**
   * 登录态校验：纯本地判断（不发起请求）。
   *
   * 网页版（yun.139.com/m/）登录成功后下发的是 `authorization` / `auth_token` /
   * `ORCHES-I-ACCOUNT-ENCRYPT` 这一组；而 Android 端依赖的 `Os_SSo_Sid` + `RMKEY`
   * 是 App 通道的字段，网页版经常一个都没有。旧实现只认后两个，导致真机日志里
   * 「cookie 抓到 1724 字符」却仍判未登录。这里按「任一强标记存在即已登录」处理。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    const text: string = cookie.trim();
    if (text.length === 0) {
      return false;
    }
    // 顺序即优先级：前三个是网页版实际下发的，后两个兼容 App 通道
    const markers: string[] = ['authorization', 'auth_token', 'ORCHES-I-ACCOUNT-ENCRYPT',
      'Os_SSo_Sid', 'RMKEY'];
    for (let i = 0; i < markers.length; i++) {
      if (C139Api.cookieValue(text, markers[i]).length > 0) {
        // 命中是正常路径，不打日志（每次登录探测/校验都会走这里，真机日志会被刷屏）；
        // 只有「一个都没命中」才 warn，见下
        return true;
      }
    }
    Log.warn('139 登录态未识别：authorization / auth_token / ORCHES-I-ACCOUNT-ENCRYPT / Os_SSo_Sid 均为空');
    return false;
  }

  /**
   * 打开分享：getOutLinkGeneral（标题 + 明文提取码）→ getOutLinkInfoV6 列根目录。
   *
   * 提取码优先级与 Android 一致：用户手输 > 服务端明文回吐的 passwd。
   * pwdId 复用提取码：139 分享没有独立会话 token（Android 侧把它塞进 ShareSession.stoken），
   * 而后续 listDir / getDownloadUrl 都要原样回传，这里用 pwdId 承载。
   *
   * 与 Android 的一处差异：原实现为了标题与提取码各发了一次完全相同的 getOutLinkGeneral，
   * 这里只发一次、同时取两个字段（结果等价，少一次网络往返）。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const linkId: string = shareId.trim();
    if (linkId.length === 0) {
      throw new Error('139 分享链接无效：缺少分享标识 linkID');
    }
    const general: C139GeneralItem | null = await this.fetchGeneral(linkId);
    const leakedPwd: string = general === null ? '' : C139Api.text(general.passwd);
    const inputPwd: string = pwd.trim();
    const sharePwd: string = inputPwd.length > 0 ? inputPwd : leakedPwd;
    const rawTitle: string = general === null ? '' : C139Api.text(general.lkName);
    const title: string = rawTitle.length > 0 ? rawTitle : linkId;
    // 根目录列表失败时直接抛出（没有文件列表的「打开分享」对 UI 无意义）
    const files: ShareFile[] = await this.listShareDir(linkId, 'root', sharePwd);
    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.C139;
    detail.shareId = linkId;
    detail.pwdId = sharePwd;
    detail.title = title;
    detail.files = files;
    return detail;
  }

  /**
   * 列目录（匿名端点，按原实现不携带 Cookie / Authorization）。
   *
   * @param pwdId resolveShare 回传的提取码
   * @param dirId 目录 fid；空串或 "0" 表示根目录（必须翻译成 "root"）
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const linkId: string = shareId.trim();
    if (linkId.length === 0) {
      throw new Error('139 分享链接无效：缺少分享标识 linkID');
    }
    const dir: string = dirId.trim();
    const pcaId: string = dir.length === 0 || dir === '0' ? 'root' : dir;
    return await this.listShareDir(linkId, pcaId, pwdId.trim());
  }

  /**
   * 取直链：dlFromOutLinkV3 → data.redrUrl（OBS 预签名，约 900s）。
   *
   * 与 Android 端一致：此接口要求登录（account 从 Cookie 解出），且响应通常不含文件名，
   * 调用方应拿列表里的名字覆盖；直链为签名地址，不需要额外请求头。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const linkId: string = shareId.trim();
    const coId: string = fid.trim();
    if (linkId.length === 0 || coId.length === 0) {
      throw new Error('139 下载参数不完整：缺少分享标识或文件 ID');
    }
    const account: string = C139Api.accountOfCookie(cookie);
    if (account.length === 0) {
      throw new Error('139 网盘下载需要登录：Cookie 中缺少账号信息（authorization / Login_UserNumber）');
    }
    const authorization: string = C139Api.authorizationOfCookie(cookie);

    const coIdLst: C139CoIdLst = { item: [coId] };
    const common: C139CommonAccount = { account: account, accountType: 1 };
    const body: C139DlReqBody = {
      account: account,
      linkID: linkId,
      coIDLst: coIdLst,
      commonAccountInfo: common
    };
    const wrap: C139DlReqWrap = { dlFromOutLinkReqV3: body };
    const plain: string = JSON.stringify(wrap);

    const raw: string =
      await this.sharePostEncrypted(C139Api.SHARE_LINK_URL, plain, authorization, '139 取下载直链');
    const resp: C139DownloadResp | null = C139Api.parseDownloadResponse(raw);
    if (resp === null) {
      throw new Error('139 取直链失败：响应格式异常');
    }
    C139Api.checkShareResult(resp.success, resp.resultCode, resp.desc, '取下载直链', '9188');
    const data: C139DownloadData | undefined = resp.data;
    if (data === undefined || data === null) {
      throw new Error('139 取直链失败：响应缺少 data 节点');
    }
    const url: string = C139Api.text(data.redrUrl);
    if (url.length === 0) {
      throw new Error('139 取直链失败：服务端未返回下载地址（可能已过期或文件已删除）');
    }
    const name: string =
      C139Api.first([C139Api.text(data.fileName), C139Api.text(data.coName), coId]);
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = name;
    entry.url = url;
    entry.size = C139Api.firstNumber([data.coSize, data.size], -1);
    // 139 的 CDN 会按 UA 判客户端：必须带 PC 浏览器 UA，否则 403
    const dlHeaders: Record<string, string> = {};
    dlHeaders['User-Agent'] = C139Api.PC_UA;
    entry.headers = dlHeaders;
    return entry;
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  /** 空间配额：diskSize / freeDiskSize（MB）；优先 quotaList[0].usedSize，失败返回 null */
  async getQuota(cookie: string): Promise<DriveQuota | null> {
    const authorization: string = C139Api.authorizationOfCookie(cookie);
    if (authorization.length === 0) {
      return null;
    }
    const account: string = C139Api.accountOfCookie(cookie);
    if (account.length === 0) {
      return null;
    }
    try {
      const plain: string = `{"userDomainId":"","commonAccountInfo":{"account":${C139Api.quote(account)},` +
        `"accountType":1}}`;
      const raw: string = await this.cloudPost(C139Api.QUOTA_URL, plain, authorization, cookie, true);
      const resp: C139CloudResp = C139Api.parseCloudResponse(raw, '查询空间配额');
      C139Api.checkCloud(resp, '查询空间配额');
      const data: C139CloudData | undefined = resp.data;
      if (data === undefined || data === null) {
        return null;
      }
      const total: number = C139Api.num(data.diskSize, 0) * 1024 * 1024;
      if (total <= 0) {
        return null;
      }
      let used: number = -1;
      const quotaList: C139QuotaItem[] | undefined = data.quotaList;
      if (quotaList !== undefined && quotaList !== null && quotaList.length > 0 &&
        quotaList[0] !== undefined && quotaList[0] !== null) {
        used = C139Api.num(quotaList[0].usedSize, -1) * 1024 * 1024;
      }
      if (used < 0) {
        used = total - C139Api.num(data.freeDiskSize, 0) * 1024 * 1024;
      }
      if (used < 0) {
        used = 0;
      }
      return new DriveQuota(used, total);
    } catch (err) {
      return null;
    }
  }

  /**
   * 列个人盘目录：POST /hcy/file/list（明文 JSON + Authorization + mcloud-sign）。
   * 按 nextPageCursor 翻页并按 fid 去重；根目录与创建目录统一传 "/"。
   */
  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    const authorization: string = C139Api.requireAuthorization(cookie);
    const parent: string = dirId.trim().length > 0 ? dirId.trim() : C139Api.ROOT_FILE_ID;
    const all: ShareFile[] = [];
    const seen: Map<string, boolean> = new Map<string, boolean>();
    let cursor: string = '';
    for (let pages: number = 0; pages < 200; pages++) {
      // pageCursor 必须是 JSON null（不是字符串 "null"），否则服务端当无效游标并反复返回第一页
      const cursorJson: string = cursor.length > 0 ? C139Api.quote(cursor) : 'null';
      const plain: string = `{"pageInfo":{"pageSize":100,"pageCursor":${cursorJson}},` +
        `"orderBy":"updated_at","orderDirection":"DESC",` +
        `"parentFileId":${C139Api.quote(parent)},` +
        `"imageThumbnailStyleList":["Small","Large"]}`;
      const raw: string = await this.cloudPost(C139Api.FILE_LIST_URL, plain, authorization);
      const resp: C139CloudResp = C139Api.parseCloudResponse(raw, '获取文件列表');
      C139Api.checkCloud(resp, '获取文件列表');
      const data: C139CloudData | undefined = resp.data;
      if (data === undefined || data === null) {
        break;
      }
      const items: C139CloudItem[] | undefined = data.items;
      if (items === undefined || items === null || items.length === 0) {
        break;
      }
      for (let i: number = 0; i < items.length; i++) {
        const item: C139CloudItem = items[i];
        if (item === undefined || item === null) {
          continue;
        }
        const fid: string = C139Api.text(item.fileId);
        if (fid.length === 0 || seen.has(fid)) {
          continue;
        }
        seen.set(fid, true);
        const isDir: boolean = C139Api.text(item.type) === 'folder';
        const file: ShareFile = ShareFile.of(fid, C139Api.text(item.name), isDir,
          isDir ? 0 : C139Api.num(item.size, 0));
        file.updatedAt = C139Api.parseTime(item.updatedAt);
        all.push(file);
      }
      const next: string | null | undefined = data.nextPageCursor;
      if (next === undefined || next === null) {
        break;
      }
      const nextText: string = C139Api.text(next);
      if (nextText.length === 0 || nextText === 'null' || nextText === cursor) {
        break;
      }
      cursor = nextText;
    }
    return all;
  }

  /** 下载直链：POST /hcy/file/getDownloadUrl（OBS 预签名约 900s）；下载需 PC UA + 官方 Referer */
  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    const authorization: string = C139Api.requireAuthorization(cookie);
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('139 下载参数不完整：缺少文件 ID');
    }
    const plain: string = `{"fileId":${C139Api.quote(fileId)}}`;
    const raw: string = await this.cloudPost(C139Api.DOWNLOAD_URL, plain, authorization);
    const resp: C139CloudResp = C139Api.parseCloudResponse(raw, '获取下载直链');
    C139Api.checkCloud(resp, '获取下载直链');
    const data: C139CloudData | undefined = resp.data;
    if (data === undefined || data === null) {
      throw new Error('139 取直链失败：响应缺少 data 节点');
    }
    const url: string = C139Api.text(data.url);
    if (url.length === 0) {
      throw new Error('139 取直链失败：服务端未返回下载地址（可能已过期或文件已删除）');
    }
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = C139Api.first([C139Api.text(data.name), fileId]);
    entry.url = url;
    entry.size = C139Api.firstNumber([data.size], -1);
    const headers: Record<string, string> = {};
    headers['User-Agent'] = C139Api.PC_UA;
    headers['Referer'] = 'https://yun.139.com/';
    entry.headers = headers;
    return entry;
  }

  /** 新建文件夹：POST /hcy/file/create（type=folder，重名 force_rename） */
  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    const authorization: string = C139Api.requireAuthorization(cookie);
    const folderName: string = name.trim();
    if (folderName.length === 0) {
      throw new Error('文件夹名称不能为空');
    }
    const parent: string = parentId.trim().length > 0 ? parentId.trim() : C139Api.ROOT_FILE_ID;
    const plain: string = `{"parentFileId":${C139Api.quote(parent)},"name":${C139Api.quote(folderName)},` +
      `"description":"","type":"folder","fileRenameMode":"force_rename"}`;
    const raw: string = await this.cloudPost(C139Api.FILE_CREATE_URL, plain, authorization);
    const resp: C139CloudResp = C139Api.parseCloudResponse(raw, '新建文件夹');
    C139Api.checkCloud(resp, '新建文件夹');
  }

  /** 重命名：POST /hcy/file/update */
  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    const authorization: string = C139Api.requireAuthorization(cookie);
    const fileId: string = fid.trim();
    const name: string = newName.trim();
    if (fileId.length === 0) {
      throw new Error('139 重命名参数不完整：缺少文件 ID');
    }
    if (name.length === 0) {
      throw new Error('新名称不能为空');
    }
    const plain: string = `{"fileId":${C139Api.quote(fileId)},"name":${C139Api.quote(name)},` +
      `"description":""}`;
    const raw: string = await this.cloudPost(C139Api.FILE_UPDATE_URL, plain, authorization);
    const resp: C139CloudResp = C139Api.parseCloudResponse(raw, '重命名');
    C139Api.checkCloud(resp, '重命名');
  }

  /** 删除（移入回收站，异步任务）：POST /hcy/recyclebin/batchTrash */
  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    const authorization: string = C139Api.requireAuthorization(cookie);
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('139 删除参数不完整：缺少文件 ID');
    }
    const plain: string = `{"fileIds":[${C139Api.quote(fileId)}]}`;
    const raw: string = await this.cloudPost(C139Api.BATCH_TRASH_URL, plain, authorization);
    const resp: C139CloudResp = C139Api.parseCloudResponse(raw, '删除文件');
    C139Api.checkCloud(resp, '删除文件');
  }

  // ---------- 分享链路内部实现 ----------

  /** 分页拉完整个目录（每页 200，偏移到 MAX_BEGIN 为止） */
  private async listShareDir(linkId: string, pcaId: string, passwd: string): Promise<ShareFile[]> {
    const all: ShareFile[] = [];
    let begin: number = 1;
    while (begin <= C139Api.MAX_BEGIN) {
      const batch: ShareFile[] =
        await this.fetchSharePage(linkId, pcaId, passwd, begin, begin + C139Api.PAGE_SIZE - 1);
      for (let i = 0; i < batch.length; i++) {
        all.push(batch[i]);
      }
      if (batch.length < C139Api.PAGE_SIZE) {
        break;
      }
      begin += C139Api.PAGE_SIZE;
    }
    return all;
  }

  /**
   * 单页列目录：getOutLinkInfoV6（匿名）。
   * 注意 caLst（子文件夹）与 coLst（文件 / coType==2 的嵌套文件夹）必须合并，
   * 原实现只读 coLst 时，「顶层全是文件夹」的分享会显示为空。
   */
  private async fetchSharePage(linkId: string, pcaId: string, passwd: string, begin: number,
    end: number): Promise<ShareFile[]> {
    const body: C139InfoReqBody = {
      account: '',
      linkID: linkId,
      passwd: passwd,
      caSrt: 1,
      coSrt: 1,
      srtDr: 0,
      bNum: begin,
      pCaID: pcaId,
      eNum: end
    };
    const wrap: C139InfoReqWrap = { getOutLinkInfoReq: body };
    const raw: string =
      await this.sharePostAnonymous(C139Api.SHARE_LIST_URL, JSON.stringify(wrap), '139 分享列表');
    const resp: C139ListResp | null = C139Api.parseListResponse(raw);
    if (resp === null) {
      throw new Error('139 列目录失败：响应格式异常');
    }
    C139Api.checkShareResult(resp.success, resp.resultCode, resp.desc, '列目录', '9188');
    const data: C139ListData | undefined = resp.data;
    if (data === undefined || data === null) {
      return [];
    }
    const files: ShareFile[] = [];
    const dirs: C139CaItem[] | undefined = data.caLst;
    if (dirs !== undefined && dirs !== null) {
      for (let i = 0; i < dirs.length; i++) {
        const item: C139CaItem = dirs[i];
        const fid: string = C139Api.text(item.caID);
        if (fid.length === 0) {
          continue;
        }
        const file: ShareFile = ShareFile.of(fid, C139Api.text(item.caName), true, 0);
        file.updatedAt = C139Api.timeOf(item.udTime, item.ctTime);
        files.push(file);
      }
    }
    const items: C139CoItem[] | undefined = data.coLst;
    if (items !== undefined && items !== null) {
      for (let i = 0; i < items.length; i++) {
        const item: C139CoItem = items[i];
        const fid: string = C139Api.text(item.coID);
        if (fid.length === 0) {
          continue;
        }
        const isDir: boolean = item.isdir !== undefined && item.isdir !== null
          ? item.isdir
          : C139Api.text(item.coType) === '2';
        const size: number = isDir ? 0 : C139Api.num(item.coSize, 0);
        const file: ShareFile = ShareFile.of(fid, C139Api.text(item.coName), isDir, size);
        file.updatedAt = C139Api.timeOf(item.udTime, item.ctTime);
        files.push(file);
      }
    }
    return files;
  }

  /**
   * 取标题与明文提取码。失败返回 null（对齐 Android 端 runCatching 语义：这一路只是加分项，
   * 拿不到也不该阻断列目录与取直链）。
   */
  private async fetchGeneral(linkId: string): Promise<C139GeneralItem | null> {
    const body: C139GeneralReqBody = { linkID: linkId, isPasswd: 1, account: '' };
    const wrap: C139GeneralReqWrap = { getOutLinkGeneralReq: body };
    let raw: string = '';
    try {
      raw = await this.sharePostAnonymous(C139Api.SHARE_GENERAL_URL, JSON.stringify(wrap), '139 分享详情');
    } catch (err) {
      Log.warn(`139 getOutLinkGeneral 失败：${C139Api.errorText(err as Object)}`);
      return null;
    }
    const resp: C139GeneralResp | null = C139Api.parseGeneralResponse(raw);
    if (resp === null) {
      return null;
    }
    if (!C139Api.isShareSuccess(resp.success, resp.resultCode)) {
      return null;
    }
    const data: C139GeneralData | undefined = resp.data;
    if (data === undefined || data === null) {
      return null;
    }
    const inner: C139GeneralRespInner | undefined = data.getOutLinkGeneralResp;
    if (inner === undefined || inner === null) {
      return null;
    }
    const list: C139GeneralItem[] | undefined = inner.outLinkGeneral;
    if (list === undefined || list === null || list.length === 0) {
      return null;
    }
    return list[0];
  }

  // ---------- 个人云盘请求层 ----------

  private static requireAuthorization(cookie: string): string {
    const authorization: string = C139Api.authorizationOfCookie(cookie);
    if (authorization.length === 0) {
      throw new Error('139 网盘登录态缺少 authorization，请重新登录');
    }
    return authorization;
  }

  /** 拼 JSON 字符串字面量（转义交给 JSON.stringify，避免手写引号出错） */
  private static quote(value: string): string {
    return JSON.stringify(value);
  }

  private static parseCloudResponse(raw: string, what: string): C139CloudResp {
    try {
      return JSON.parse(raw) as C139CloudResp;
    } catch (err) {
      throw new Error(`139 ${what}失败：响应格式异常`);
    }
  }

  /** 管理接口成功判定：success 非 false 且 code ∈ {"0000","0"} */
  private static checkCloud(resp: C139CloudResp, what: string): void {
    const code: string = C139Api.text(resp.code);
    if (resp.success !== false && (code === '0000' || code === '0')) {
      return;
    }
    const message: string = C139Api.first([
      C139Api.text(resp.message), C139Api.text(resp.desc), `${what}失败`
    ]);
    const suffix: string = code.length > 0 ? `（错误码 ${code}）` : '';
    throw new Error(`139 ${what}失败：${message}${suffix}`);
  }

  /**
   * 个人网盘管理专用 POST（对齐 Android C139Api.cloudPost）：
   * 明文 JSON，Authorization + mcloud-sign（按明文算），不带 hcy-cool-flag；
   * 必须带全套 x-yun-* / mcloud-* 渠道头，缺一即 04000005 认证失败。
   * cookie 仅用于配额 / 创建分享等需要 Cookie 的接口；needSkey 时追加 Cookie 里的 skey。
   */
  private async cloudPost(url: string, plainBody: string, authorization: string,
    cookie: string = '', needSkey: boolean = false): Promise<string> {
    const headers: Record<string, string> = {};
    headers['Authorization'] = authorization;
    headers['mcloud-sign'] = await C139Api.signHeader(plainBody);
    headers['x-yun-channel-source'] = C139Api.YUN_CHANNEL_SOURCE;
    headers['x-yun-app-channel'] = C139Api.YUN_CHANNEL_SOURCE;
    headers['x-huawei-channelSrc'] = C139Api.YUN_CHANNEL_SOURCE;
    headers['mcloud-version'] = C139Api.MCLOUD_VERSION;
    headers['mcloud-client'] = C139Api.MCLOUD_CLIENT;
    headers['mcloud-channel'] = C139Api.MCLOUD_CHANNEL;
    headers['mcloud-route'] = '001';
    headers['x-yun-module-type'] = C139Api.YUN_MODULE_TYPE;
    headers['x-yun-api-version'] = 'v1';
    headers['x-yun-svc-type'] = '1';
    headers['x-SvcType'] = '1';
    headers['caller'] = 'web';
    headers['x-inner-ntwk'] = '2';
    headers['CMS-DEVICE'] = 'default';
    headers['x-m4c-src'] = C139Api.M4C_SRC;
    headers['x-m4c-caller'] = C139Api.M4C_CALLER;
    headers['X-Deviceinfo'] = C139Api.CLOUD_X_DEVICEINFO;
    headers['x-yun-client-info'] = C139Api.CLOUD_X_CLIENT_INFO;
    headers['INNER-HCY-ROUTER-HTTPS'] = '1';
    headers['Sec-Fetch-Site'] = 'same-site';
    headers['Sec-Fetch-Mode'] = 'cors';
    headers['Sec-Fetch-Dest'] = 'empty';
    headers['X-Requested-With'] = 'mark.via';
    headers['Content-Type'] = 'application/json;charset=UTF-8';
    headers['User-Agent'] = C139Api.PC_UA;
    headers['Origin'] = 'https://yun.139.com';
    headers['Referer'] = 'https://yun.139.com/';
    headers['Accept'] = 'application/json, text/plain, */*';
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie;
      if (needSkey) {
        const skey: string = C139Api.cookieValue(cookie, 'skey');
        if (skey.length > 0) {
          headers['mcloud-skey'] = skey;
        }
      }
    }
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.post(url, plainBody, headers));
    } catch (err) {
      throw new Error(`139 个人云盘请求失败：${C139Api.errorText(err as Object)}`);
    }
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error(`139 个人云盘接口返回空响应（HTTP ${res.status}）`);
    }
    return text;
  }

  // ---------- 请求层 ----------

  /**
   * 匿名 POST（列表 / 详情端点专用）：不带 Authorization、不带 mcloud-sign、不带 mcloud-*，
   * 但必须带 hcy-cool-flag: 1（139 网关选择解密方案的开关，缺它业务层拿不到明文 → 9530）。
   */
  private async sharePostAnonymous(url: string, plain: string, what: string): Promise<string> {
    const headers: Record<string, string> = {};
    headers['hcy-cool-flag'] = '1';
    headers['x-deviceinfo'] = C139Api.SHARE_X_DEVICEINFO;
    headers['x-huawei-channelsrc'] = C139Api.SHARE_X_HUAWEI_CHANNELSRC;
    headers['x-mm-source'] = C139Api.SHARE_X_MM_SOURCE;
    headers['Content-Type'] = 'application/json;charset=UTF-8';
    headers['User-Agent'] = C139Api.SHARE_MOBILE_UA;
    headers['Origin'] = 'https://yun.139.com';
    headers['Referer'] = 'https://yun.139.com/';
    headers['Accept'] = 'application/json, text/plain, */*';
    const encrypted: string = await C139Api.encryptBody(plain);
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.post(url, encrypted, headers));
    } catch (err) {
      // 网络层异常（DNS/连接/证书）原本是英文 BusinessError，统一包成中文提示
      throw new Error(`${what}网络请求失败：${C139Api.errorText(err as Object)}`);
    }
    return await this.readShareResponse(res, what);
  }

  /**
   * 分享专用 POST（取直链）：body 加密传输，mcloud-sign 按明文算；Authorization 仅在已登录时附加。
   * 其余请求头与匿名版一致（hcy-cool-flag + 设备/渠道头 + 浏览器 UA）。
   */
  private async sharePostEncrypted(url: string, plain: string, authorization: string,
    what: string): Promise<string> {
    const headers: Record<string, string> = {};
    headers['hcy-cool-flag'] = '1';
    headers['x-deviceinfo'] = C139Api.SHARE_X_DEVICEINFO;
    headers['x-huawei-channelsrc'] = C139Api.SHARE_X_HUAWEI_CHANNELSRC;
    headers['x-mm-source'] = C139Api.SHARE_X_MM_SOURCE;
    headers['mcloud-sign'] = await C139Api.signHeader(plain);
    headers['Content-Type'] = 'application/json;charset=UTF-8';
    headers['User-Agent'] = C139Api.SHARE_MOBILE_UA;
    headers['Origin'] = 'https://yun.139.com';
    headers['Referer'] = 'https://yun.139.com/';
    headers['Accept'] = 'application/json, text/plain, */*';
    if (authorization.length > 0) {
      headers['Authorization'] = authorization;
    }
    const encrypted: string = await C139Api.encryptBody(plain);
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.post(url, encrypted, headers));
    } catch (err) {
      throw new Error(`${what}网络请求失败：${C139Api.errorText(err as Object)}`);
    }
    return await this.readShareResponse(res, what);
  }

  /** 读响应：空体/HTTP 错误 → 中文异常；正常则解密（网关明文透传时兜底原样返回） */
  private async readShareResponse(res: HttpResponse, what: string): Promise<string> {
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error(`${what}返回空响应（HTTP ${res.status}）`);
    }
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`${what}请求失败：HTTP ${res.status}`);
    }
    try {
      return await C139Api.decryptBody(text);
    } catch (err) {
      // 少数网关配置会直接透传明文 JSON（不解密），与 Android 端同样兜底
      if (text.trim().startsWith('{')) {
        return text;
      }
      throw new Error(`${what}响应解密失败：${C139Api.errorText(err as Object)}`);
    }
  }

  // ---------- 加解密与签名 ----------

  /** 明文 JSON → base64(IV(16B) ‖ AES-128-CBC 密文) */
  private static async encryptBody(plain: string): Promise<string> {
    const iv: Uint8Array = C139Api.randomIv();
    const sealed: Uint8Array = await C139Api.aesCbc(cryptoFramework.CryptoMode.ENCRYPT_MODE,
      C139Api.SHARE_AES_KEY, iv, C139Codec.utf8(plain));
    const joined: Uint8Array = new Uint8Array(iv.length + sealed.length);
    joined.set(iv, 0);
    joined.set(sealed, iv.length);
    return C139Codec.base64(joined);
  }

  /**
   * base64 → 明文；解密后若为 gzip（首 2 字节 0x1f 0x8b）说明服务端换用了压缩形态，
   * 当前实现未接 gzip 解压，抛中文错误说明（而不是把二进制当 JSON 解析失败）。
   */
  private static async decryptBody(text: string): Promise<string> {
    const raw: Uint8Array = C139Codec.base64Decode(text);
    if (raw.length <= 16) {
      throw new Error('密文长度不足（少于 16 字节 IV）');
    }
    const iv: Uint8Array = raw.slice(0, 16);
    const body: Uint8Array = raw.slice(16);
    const plain: Uint8Array = await C139Api.aesCbc(cryptoFramework.CryptoMode.DECRYPT_MODE,
      C139Api.SHARE_AES_KEY, iv, body);
    if (plain.length > 2 && plain[0] === 0x1f && plain[1] === 0x8b) {
      throw new Error('响应为 gzip 压缩体，当前实现未接入解压');
    }
    return C139Codec.text(plain);
  }

  /** AES-128-CBC（PKCS7，等价 Android 侧 PKCS5Padding）加/解密 */
  private static async aesCbc(mode: cryptoFramework.CryptoMode, key: string, iv: Uint8Array,
    input: Uint8Array): Promise<Uint8Array> {
    try {
      const generator: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES128');
      const keyBlob: cryptoFramework.DataBlob = { data: C139Codec.utf8(key) };
      const symKey: cryptoFramework.SymKey = await generator.convertKey(keyBlob);
      const cipher: cryptoFramework.Cipher = C139Api.createCipher();
      const ivBlob: cryptoFramework.DataBlob = { data: iv };
      const spec: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: ivBlob };
      await cipher.init(mode, symKey, spec);
      const inBlob: cryptoFramework.DataBlob = { data: input };
      const out: cryptoFramework.DataBlob = await cipher.doFinal(inBlob);
      return out.data;
    } catch (err) {
      throw new Error(`139 加解密失败：本机 AES-128-CBC 不可用（${C139Api.errorText(err as Object)}）`);
    }
  }

  /** 不同 ROM 的 padding 名称不同，PKCS7 不可用时退回 PKCS5 */
  private static createCipher(): cryptoFramework.Cipher {
    const specs: string[] = ['AES128|CBC|PKCS7', 'AES128|CBC|PKCS5'];
    let last: string = '';
    for (let i = 0; i < specs.length; i++) {
      try {
        return cryptoFramework.createCipher(specs[i]);
      } catch (err) {
        last = C139Api.errorText(err as Object);
      }
    }
    throw new Error(`139 加密组件初始化失败（AES-128-CBC）：${last}`);
  }

  private static randomIv(): Uint8Array {
    const random: cryptoFramework.Random = cryptoFramework.createRandom();
    const blob: cryptoFramework.DataBlob = random.generateRandomSync(16);
    const iv: Uint8Array = new Uint8Array(16);
    for (let i = 0; i < 16; i++) {
      iv[i] = blob.data[i];
    }
    return iv;
  }

  /**
   * §4.2 calSign：body 的 encodeURIComponent 结果按单字符 ASCII 升序排序 → base64 →
   * md5(base64) + md5("ts:rand") → md5 → 大写。
   * 签名必须基于「与实际发送一致的明文 JSON」，因此请求体只用 JSON.stringify 生成（无空格）。
   */
  private static async calSign(bodyJson: string, ts: string, rand: string): Promise<string> {
    const encoded: string = C139Codec.javaEncode(bodyJson);
    const chars: string[] = [];
    for (let i = 0; i < encoded.length; i++) {
      chars.push(encoded.charAt(i));
    }
    chars.sort((a: string, b: string): number => a.charCodeAt(0) - b.charCodeAt(0));
    let sorted: string = '';
    for (let i = 0; i < chars.length; i++) {
      sorted += chars[i];
    }
    const b64: string = C139Codec.base64(C139Codec.utf8(sorted));
    const left: string = await C139Api.md5Hex(b64);
    const right: string = await C139Api.md5Hex(`${ts}:${rand}`);
    const merged: string = await C139Api.md5Hex(left + right);
    return merged.toUpperCase();
  }

  /** mcloud-sign 头值：<ts>,<rand>,<sign>；ts 为 "YYYY-MM-DD HH:mm:ss"，rand 16 位字母数字 */
  private static async signHeader(bodyJson: string): Promise<string> {
    const ts: string = C139Api.timestamp();
    const rand: string = C139Api.randomToken(16);
    const sign: string = await C139Api.calSign(bodyJson, ts, rand);
    return `${ts},${rand},${sign}`;
  }

  private static async md5Hex(text: string): Promise<string> {
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd('MD5');
      const input: cryptoFramework.DataBlob = { data: C139Codec.utf8(text) };
      await md.update(input);
      const digest: cryptoFramework.DataBlob = await md.digest();
      return C139Codec.hexLower(digest.data);
    } catch (err) {
      throw new Error(`139 签名失败：本机无法计算 MD5（${C139Api.errorText(err as Object)}）`);
    }
  }

  private static timestamp(): string {
    const now: Date = new Date();
    return `${C139Api.pad2(now.getFullYear())}-${C139Api.pad2(now.getMonth() + 1)}-` +
      `${C139Api.pad2(now.getDate())} ${C139Api.pad2(now.getHours())}:` +
      `${C139Api.pad2(now.getMinutes())}:${C139Api.pad2(now.getSeconds())}`;
  }

  private static pad2(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private static randomToken(length: number): string {
    const pool: string = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    let out: string = '';
    for (let i = 0; i < length; i++) {
      out += pool.charAt(Math.floor(Math.random() * pool.length));
    }
    return out;
  }

  // ---------- 响应解析与判定 ----------

  private static parseGeneralResponse(raw: string): C139GeneralResp | null {
    let resp: C139GeneralResp | null = null;
    try {
      resp = JSON.parse(raw) as C139GeneralResp;
    } catch (err) {
      Log.warn(`139 getOutLinkGeneral 响应不是合法 JSON：${C139Api.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseListResponse(raw: string): C139ListResp | null {
    let resp: C139ListResp | null = null;
    try {
      resp = JSON.parse(raw) as C139ListResp;
    } catch (err) {
      Log.warn(`139 列目录响应不是合法 JSON：${C139Api.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  private static parseDownloadResponse(raw: string): C139DownloadResp | null {
    let resp: C139DownloadResp | null = null;
    try {
      resp = JSON.parse(raw) as C139DownloadResp;
    } catch (err) {
      Log.warn(`139 取直链响应不是合法 JSON：${C139Api.errorText(err as Object)}`);
      return null;
    }
    return resp;
  }

  /** 分享接口成功判定：success 非 false 且 resultCode 为空或 "0" */
  private static isShareSuccess(success: boolean | undefined, resultCode: string | number | undefined): boolean {
    if (success === false) {
      return false;
    }
    const code: string = C139Api.text(resultCode);
    return code.length === 0 || code === '0';
  }

  /** 分享接口失败判定 + 中文错误（服务端 desc 优先，其次按业务码给出可执行提示） */
  private static checkShareResult(success: boolean | undefined, resultCode: string | number | undefined,
    desc: string | undefined, what: string, pwdErrorCode: string): void {
    if (C139Api.isShareSuccess(success, resultCode)) {
      return;
    }
    const code: string = C139Api.text(resultCode);
    const message: string = C139Api.text(desc);
    if (message.length > 0) {
      throw new Error(`139 ${what}失败：${message}（错误码 ${code}）`);
    }
    if (code === pwdErrorCode) {
      throw new Error('139 分享提取码错误或缺失，请核对提取码后重试（9188）');
    }
    if (code === '9530') {
      throw new Error('139 分享接口拒绝受理（9530）：分享链接可能已失效或被限制访问');
    }
    throw new Error(`139 ${what}失败（错误码 ${code}）`);
  }

  // ---------- Cookie 解析（对齐 C139Constants） ----------

  private static cookieValue(cookie: string, key: string): string {
    if (cookie.length === 0) {
      return '';
    }
    const prefix: string = `${key}=`;
    const parts: string[] = cookie.split(';');
    for (let i = 0; i < parts.length; i++) {
      const kv: string = parts[i].trim();
      if (kv.startsWith(prefix)) {
        const value: string = kv.substring(prefix.length).trim();
        if (value.length > 0) {
          return value;
        }
      }
    }
    return '';
  }

  private static authorizationOfCookie(cookie: string): string {
    return C139Api.cookieValue(cookie, 'authorization');
  }

  /**
   * 解出完整账号（取直链用，必须是完整手机号）：
   * ORCHES-I-ACCOUNT-ENCRYPT（base64）→ authorization（Basic base64("pc:账号:token")）→ Login_UserNumber。
   */
  private static accountOfCookie(cookie: string): string {
    const encrypted: string = C139Api.cookieValue(cookie, 'ORCHES-I-ACCOUNT-ENCRYPT');
    if (encrypted.length > 0) {
      const decoded: string = C139Api.decodeBase64Text(encrypted);
      if (decoded.length > 0) {
        return decoded;
      }
    }
    const authorization: string = C139Api.authorizationOfCookie(cookie);
    if (authorization.length > 0) {
      let b64: string = authorization;
      if (b64.startsWith('Basic')) {
        b64 = b64.substring(5).trim();
      }
      const decoded: string = C139Api.decodeBase64Text(b64);
      const segments: string[] = decoded.split(':');
      if (segments.length > 1 && segments[1].trim().length > 0) {
        return segments[1].trim();
      }
    }
    return C139Api.cookieValue(cookie, 'Login_UserNumber');
  }

  private static decodeBase64Text(text: string): string {
    const decoded: string = C139Codec.text(C139Codec.base64Decode(text));
    return decoded.trim();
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

  /** 取第一个非空值（对齐 Android firstNonBlank） */
  private static first(values: string[]): string {
    for (let i = 0; i < values.length; i++) {
      if (values[i].length > 0) {
        return values[i];
      }
    }
    return '';
  }

  /** 取第一个能解析成数字的值（对齐 optLong("a", optLong("b"))） */
  private static firstNumber(values: (string | number | undefined)[], fallback: number): number {
    for (let i = 0; i < values.length; i++) {
      const parsed: number = C139Api.num(values[i], -1);
      if (parsed >= 0) {
        return parsed;
      }
    }
    return fallback;
  }

  /** 优先 udTime，其次 ctTime；支持 "YYYY-MM-DD HH:mm:ss"、ISO 串与秒/毫秒时间戳 */
  private static timeOf(primary: string | number | undefined, fallback: string | number | undefined): number {
    const first: number = C139Api.parseTime(primary);
    if (first > 0) {
      return first;
    }
    return C139Api.parseTime(fallback);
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
    if (C139Api.isDigits(text)) {
      const epoch: number = Number.parseInt(text, 10);
      return epoch > 100000000000 ? epoch : epoch * 1000;
    }
    const parsed: number = Date.parse(text.replace(' ', 'T'));
    return parsed > 0 ? parsed : 0;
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
 * 未移植说明（诚实记录，避免后来者误以为已覆盖）：
 * - C139Kouling.kt 的口令链路（/IOutLink 与 /saes_CYOutLink.IOutLink，XML + AES-192-CBC，
 *   密钥 2olBaQGYnEKoStYomsd1n7ax）不在 NetdiskApi 契约内，本实现未移植；若后续要在 UI 上支持
 *   个人云盘口令，需要再补 XML 解析（@ohos.xml）与 AES-192 加解密两个前置能力。
 * - C139DeviceInfo.kt 的动态设备信息只服务口令链路，主链路用的是固定设备头（见 SHARE_X_*），
 *   因此这里没有引入 Context / 安装 ID 持久化。
 */
