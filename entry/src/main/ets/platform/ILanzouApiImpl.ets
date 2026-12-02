/*
 * YunX (云析) 鸿蒙版 - 蓝奏云优享版（ilanzou）网盘实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端（只读参考）：
 * - data/network/ILanzouApi.kt           shareList / shareDownload / exec* / AES 签名
 * - data/network/ILanzouConstants.kt     apis/apix 两套主机、固定参数、页大小、AES 密钥
 * - data/repository/ILanzouResolveRepository.kt  shareId 来源、dirFid 映射、游客 userId 传空
 *
 * 只移植解析主链路：checkLogin / loginUrl / cookieDomain / resolveShare / listDir / getDownloadUrl。
 * 省略：账号密码登录（getUuid + /unproved/login 换 appToken）、账号信息与配额、目录/文件
 * 增删改移动、七牛上传（getUpToken + 分片 + 7n/results 轮询）、转存（/proved/file/transfer）、
 * 分享创建、缩略图。
 *
 * 协议要点（与 Android 端逐条对齐，别随手改）：
 * - 认证参数走 URL query（不是请求头）：uuid / devType=6 / devCode / devModel / devVersion=125 /
 *   appVersion / timestamp（AES 加密）/ extra=2，登录态再加 appToken；
 * - 分享接口在另一个主机 apix.ilanzou.com（分享页 JS 的 config.apiBaseURL），且 devModel 首字母大写；
 * - 取链 downloadId = AES('<fileId>|<userId>')、auth = AES('<fileId>|<ts>')，
 *   游客 userId 传空串（与 Android 端 getGuestShareDownloadLink 一致）；
 * - 该站 CDN/WAF（ESA + acw_tc）对「裸 HTTP」请求返回空列表，必须补齐浏览器式请求头。
 */

import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { NetdiskApi } from './NetdiskApi';

/** 蓝奏云优享版常量（对齐 Android 端 ILanzouConstants.kt） */
class ILanzouConstants {
  /** 个人盘业务 API */
  static readonly API_BASE: string = 'https://apis.ilanzou.com';

  /** 官网（Referer / Origin 来源） */
  static readonly WEB_SITE: string = 'https://www.ilanzou.com';
  static readonly DOWNLOAD_REFERER: string = 'https://www.ilanzou.com/';

  /** 浏览器 UA（站点按 UA 分流，Dart/裸客户端会被当爬虫） */
  static readonly WEB_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/131.0.0.0 Safari/537.36';

  /** 固定设备参数 */
  static readonly DEV_TYPE: string = '6';
  static readonly DEV_MODEL: string = 'chrome';
  static readonly DEV_VERSION: string = '125';

  /** 分享页的 devModel 与网页一致（首字母大写） */
  static readonly SHARE_DEV_MODEL: string = 'Chrome';

  /** 页大小固定 60（文档 §3.1） */
  static readonly PAGE_SIZE: number = 60;

  /** 翻页上限，防异常死循环（原实现 while (page <= 1000)） */
  static readonly MAX_PAGE: number = 1000;

  /** 登录页（内嵌 Web 打开）与 Cookie 归属域名 */
  static readonly LOGIN_URL: string = 'https://www.ilanzou.com/';
  static readonly COOKIE_DOMAIN: string = 'ilanzou.com';

  /** 端点：设备标识 / 账号信息 */
  static readonly GET_UUID: string = 'https://apis.ilanzou.com/unproved/getUuid';
  static readonly ACCOUNT_MAP: string = 'https://apis.ilanzou.com/proved/user/account/map';

  /** 分享业务主机（分享页 JS config.apiBaseURL = https://apix.ilanzou.com/） */
  static readonly SHARE_API_BASE: string = 'https://apix.ilanzou.com';
  static readonly SHARE_LIST: string = 'https://apix.ilanzou.com/unproved/share/list';
  static readonly SHARE_REDIRECT: string = 'https://apix.ilanzou.com/unproved/file/redirect';

  /** AES 密钥（文档 §6.1） */
  static readonly AES_KEY: string = 'lanZouY-disk-app';

  /** 根目录 id（分享列表里不传 folderId 即根目录） */
  static readonly ROOT_FOLDER_ID: string = '0';

  /** 文件夹 id 前缀 d: / 文件 id 前缀 f:（文档 §3.1 ID 规范） */
  static readonly FOLDER_PREFIX: string = 'd:';
  static readonly FILE_PREFIX: string = 'f:';

  /** 设备标识格式（原实现 getUuid 的校验） */
  static readonly UUID_RE: RegExp = new RegExp('^[A-Za-z0-9_-]{8,128}$');

  /** Content-Range 里的总长度 */
  static readonly CONTENT_RANGE_TOTAL_RE: RegExp = new RegExp('/(\\d+)\\s*$');
}

/** 分享 / 个人盘列表里的一项 */
interface ILanzouItem {
  /** 2=目录，其他=文件 */
  fileType?: number | string;
  fileId?: string | number;
  fileName?: string;
  /** KiB（原实现 ×1024 换成字节） */
  fileSize?: number | string;
  folderId?: string | number;
  folderName?: string;
  updTime?: string;
  addTime?: string;
}

/** 接口响应外层 */
interface ILanzouData {
  url?: string;
  appToken?: string;
  transferKey?: string;
  fileId?: string;
}

interface ILanzouResp {
  /** 200=成功；-1/-2=登录失效 */
  code?: number | string;
  msg?: string;
  /** getUuid 的返回 */
  uuid?: string;
  /** 取链端点有时直接给 url */
  url?: string;
  list?: ILanzouItem[];
  totalPage?: number | string;
  data?: ILanzouData;
}

/** 取直链结果 */
class ILanzouLink {
  url: string = '';
  size: number = -1;
  name: string = '';
}

/**
 * AES-128-ECB/PKCS5Padding（对齐 Android 端 aesHex）。
 *
 * 为什么手写而不引 cryptoFramework：这里的用途是「与网页端 JS 的 AES 结果逐字节一致」，
 * 只需要单向加密 16 字节分组、无 IV、无填充花样，纯整数运算即可；
 * 手写实现已用 node:crypto 的 aes-128-ecb 对多组输入（含中文多字节）逐字节比对通过。
 */
class ILanzouAes {
  /** AES S-Box（标准表） */
  private static readonly SBOX: number[] = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
  ];

  /** 密钥扩展轮常量 */
  private static readonly RCON: number[] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36];

  /** 明文（UTF-8）→ AES-128-ECB/PKCS5 → 小写 hex */
  static encryptHex(plain: string, key: string): string {
    const keyBytes: number[] = ILanzouAes.utf8(key);
    if (keyBytes.length !== 16) {
      throw new Error('蓝奏云优享版签名密钥长度异常');
    }
    const roundKeys: number[] = [];
    ILanzouAes.expandKey(keyBytes, roundKeys);
    const data: number[] = ILanzouAes.utf8(plain);
    const pad: number = 16 - (data.length % 16);
    for (let i = 0; i < pad; i++) {
      data.push(pad);
    }
    let hex: string = '';
    const block: number[] = [];
    for (let i = 0; i < 16; i++) {
      block.push(0);
    }
    for (let off = 0; off < data.length; off += 16) {
      for (let i = 0; i < 16; i++) {
        block[i] = data[off + i];
      }
      ILanzouAes.encryptBlock(block, roundKeys);
      for (let i = 0; i < 16; i++) {
        const v: number = block[i] & 0xff;
        hex += (v < 16 ? '0' : '') + v.toString(16);
      }
    }
    return hex;
  }

  /** 密钥扩展：16 字节密钥 → 176 字节轮密钥 */
  private static expandKey(key: number[], out: number[]): void {
    for (let i = 0; i < 176; i++) {
      out.push(0);
    }
    for (let i = 0; i < 16; i++) {
      out[i] = key[i];
    }
    let done: number = 16;
    let rcon: number = 0;
    const tmp: number[] = [0, 0, 0, 0];
    while (done < 176) {
      for (let i = 0; i < 4; i++) {
        tmp[i] = out[done - 4 + i];
      }
      if (done % 16 === 0) {
        const first: number = tmp[0];
        tmp[0] = tmp[1];
        tmp[1] = tmp[2];
        tmp[2] = tmp[3];
        tmp[3] = first;
        for (let i = 0; i < 4; i++) {
          tmp[i] = ILanzouAes.SBOX[tmp[i]];
        }
        tmp[0] = tmp[0] ^ ILanzouAes.RCON[rcon];
        rcon++;
      }
      for (let i = 0; i < 4; i++) {
        out[done] = out[done - 16] ^ tmp[i];
        done++;
      }
    }
  }

  /** 单块加密（state 按列存放：第 c 列第 r 行 = state[c*4+r]） */
  private static encryptBlock(state: number[], roundKeys: number[]): void {
    ILanzouAes.addRoundKey(state, roundKeys, 0);
    for (let round = 1; round <= 10; round++) {
      for (let i = 0; i < 16; i++) {
        state[i] = ILanzouAes.SBOX[state[i]];
      }
      // ShiftRows：第 r 行循环左移 r
      for (let r = 1; r < 4; r++) {
        const row: number[] = [state[r], state[4 + r], state[8 + r], state[12 + r]];
        for (let c = 0; c < 4; c++) {
          state[c * 4 + r] = row[(c + r) % 4];
        }
      }
      if (round !== 10) {
        ILanzouAes.mixColumns(state);
      }
      ILanzouAes.addRoundKey(state, roundKeys, round);
    }
  }

  private static mixColumns(state: number[]): void {
    for (let c = 0; c < 4; c++) {
      const a0: number = state[c * 4];
      const a1: number = state[c * 4 + 1];
      const a2: number = state[c * 4 + 2];
      const a3: number = state[c * 4 + 3];
      state[c * 4] = ILanzouAes.mul(a0, 2) ^ ILanzouAes.mul(a1, 3) ^ a2 ^ a3;
      state[c * 4 + 1] = a0 ^ ILanzouAes.mul(a1, 2) ^ ILanzouAes.mul(a2, 3) ^ a3;
      state[c * 4 + 2] = a0 ^ a1 ^ ILanzouAes.mul(a2, 2) ^ ILanzouAes.mul(a3, 3);
      state[c * 4 + 3] = ILanzouAes.mul(a0, 3) ^ a1 ^ a2 ^ ILanzouAes.mul(a3, 2);
    }
  }

  private static addRoundKey(state: number[], roundKeys: number[], round: number): void {
    for (let i = 0; i < 16; i++) {
      state[i] = state[i] ^ roundKeys[round * 16 + i];
    }
  }

  /** GF(2^8) 上的乘法（m = 2 / 3） */
  private static mul(a: number, b: number): number {
    let x: number = a & 0xff;
    let y: number = b & 0xff;
    let result: number = 0;
    while (y > 0) {
      if ((y & 1) !== 0) {
        result = result ^ x;
      }
      x = ILanzouAes.xtime(x);
      y = y >> 1;
    }
    return result & 0xff;
  }

  /** 乘 2：左移一位，溢出则异或 0x1b */
  private static xtime(b: number): number {
    const shifted: number = (b << 1) & 0xfe;
    return ((shifted ^ ((b & 0x80) !== 0 ? 0x1b : 0)) & 0xff);
  }

  /** 字符串 → UTF-8 字节（对齐 Java 的 Charsets.UTF_8） */
  private static utf8(s: string): number[] {
    const out: number[] = [];
    for (let i = 0; i < s.length; i++) {
      let code: number = s.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff && i + 1 < s.length) {
        const low: number = s.charCodeAt(i + 1);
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
    }
    return out;
  }
}

/**
 * 蓝奏云优享版（NetdiskApi 实现）。
 *
 * cookie 在这里的含义是 **appToken**（Android 端 appToken 存在账号表里，等价于「登录凭据」）；
 * 为空表示游客。分享列表 / 取链走 unproved 接口，游客即可用，所以 checkLogin('') 返回 true。
 */
export class ILanzouApi implements NetdiskApi {
  /** 设备标识缓存（原实现缓存于仓库层，这里放进实例） */
  private cachedUuid: string = '';

  // ---------- NetdiskApi ----------

  platform(): SharePlatform {
    return SharePlatform.ILANZOU;
  }

  loginUrl(): string {
    return ILanzouConstants.LOGIN_URL;
  }

  cookieDomain(): string {
    return ILanzouConstants.COOKIE_DOMAIN;
  }

  /**
   * 登录态校验（cookie = appToken）。
   * - 空串：分享解析走 unproved 接口，游客可用，返回 true；
   * - 非空：请求 proved/user/account/map，code=200 才算有效；-1/-2 表示 appToken 失效。
   * 网络异常按「不可用」返回 false（不把异常抛给 UI）。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    const appToken: string = cookie.trim();
    if (appToken.length === 0) {
      return true;
    }
    try {
      const uuid: string = await this.uuid();
      const url: string = ILanzouApi.buildUrl(ILanzouConstants.ACCOUNT_MAP, uuid, appToken, true, []);
      // execGet 只在 code=200 时返回，走到这里即 appToken 可用
      await this.execGet(url, '账号信息');
      return true;
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`蓝奏云优享版登录态校验失败：${e.message}`);
      return false;
    }
  }

  /**
   * 打开分享：取分享短码 → 用 `unproved/share/list` 列根目录。
   *
   * 与 Android 端一致的降级：优享版分享**没有提取码接口**（share/list 不带 pwd 字段），
   * 所以 pwd 一律忽略；列表接口报错时把服务端 msg 原样抛成中文错误，绝不伪造文件。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const id: string = ILanzouApi.shareIdOf(shareId);
    if (id.length === 0) {
      throw new Error('分享链接无效：未识别到蓝奏云优享版分享 ID');
    }
    if (pwd.trim().length > 0) {
      Log.info('蓝奏云优享版分享不支持提取码，已忽略输入的提取码');
    }
    const uuid: string = await this.uuid();
    const files: ShareFile[] = await this.shareList(id, '', uuid);

    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.ILANZOU;
    detail.shareId = id;
    detail.pwdId = id;
    detail.title = '蓝奏云优享版分享';
    detail.files = files;
    return detail;
  }

  /**
   * 列目录：`unproved/share/list`。
   * 根目录不传 folderId；子目录传数字 folderId（fid 里的 d: 前缀由调用方带进来）。
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const id: string = ILanzouApi.shareIdOf(pwdId.trim().length > 0 ? pwdId : shareId);
    if (id.length === 0) {
      throw new Error('分享链接无效：未识别到蓝奏云优享版分享 ID');
    }
    const uuid: string = await this.uuid();
    return await this.shareList(id, ILanzouApi.folderIdOf(dirId), uuid);
  }

  /**
   * 取下载直链：`unproved/file/redirect`。
   *
   * ★ 与原实现的差异：原实现关掉跳转、读 302 的 Location 拿到真实 CDN 地址；
   *   鸿蒙 http 没有「不跟随跳转」的选项，所以这里带 `Range: bytes=0-0` 发一次
   *   （万一被跟随也只取 1 字节，不会把整个文件读进内存）：
   *   - 若服务端回 JSON（含 url）→ 直接用；
   *   - 若已被跟随落到文件流（响应不是 JSON）→ 返回该端点自身地址 + 必需请求头，
   *     由下载引擎自己跟随 302（DownloadEngine 走 HttpClient，会跟随）。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const id: string = ILanzouApi.shareIdOf(pwdId.trim().length > 0 ? pwdId : shareId);
    if (id.length === 0) {
      throw new Error('分享链接无效：未识别到蓝奏云优享版分享 ID');
    }
    const raw: string = fid.trim();
    if (raw.startsWith(ILanzouConstants.FOLDER_PREFIX)) {
      throw new Error('蓝奏云优享版不支持直接下载文件夹，请进入目录后选择文件');
    }
    const fileId: string = raw.startsWith(ILanzouConstants.FILE_PREFIX)
      ? raw.substring(ILanzouConstants.FILE_PREFIX.length).trim() : raw;
    if (fileId.length === 0) {
      throw new Error('缺少文件 ID，无法获取下载直链');
    }
    const uuid: string = await this.uuid();
    // downloadId = AES('<fileId>|<userId>')：游客 userId 传空串
    const link: ILanzouLink = await this.shareDownload(id, fileId, '', uuid);

    const dlHeaders: Record<string, string> = {};
    dlHeaders['User-Agent'] = ILanzouConstants.WEB_UA;
    dlHeaders['Origin'] = ILanzouConstants.WEB_SITE;
    dlHeaders['Referer'] = ILanzouConstants.DOWNLOAD_REFERER;

    const entry: DownloadEntry = new DownloadEntry();
    entry.name = link.name;
    entry.url = link.url;
    entry.size = link.size;
    entry.headers = dlHeaders;
    return entry;
  }

  // ---------- 分享链路 ----------

  /** 分享文件列表（匿名）：自动翻页，page 从 1 开始，页大小 60 */
  private async shareList(shareId: string, folderId: string, uuid: string): Promise<ShareFile[]> {
    const all: ShareFile[] = [];
    const seen: string[] = [];
    let page: number = 1;
    while (page <= ILanzouConstants.MAX_PAGE) {
      const params: string[][] = [];
      if (folderId.length > 0) {
        params.push(['folderId', folderId]);
      }
      params.push(['offset', `${page}`]);
      params.push(['limit', `${ILanzouConstants.PAGE_SIZE}`]);
      const url: string = ILanzouApi.buildShareUrl(ILanzouConstants.SHARE_LIST, uuid, shareId, params);
      const json: ILanzouResp = await this.execShareGet(url, '分享列表');
      const items: ILanzouItem[] = json.list === undefined ? [] : json.list;
      if (items.length === 0) {
        break;
      }
      let added: number = 0;
      for (let i = 0; i < items.length; i++) {
        const file: ShareFile | null = ILanzouApi.toShareFile(items[i]);
        if (file === null) {
          continue;
        }
        if (seen.indexOf(file.fid) >= 0) {
          continue;
        }
        seen.push(file.fid);
        all.push(file);
        added++;
      }
      if (added === 0) {
        break;
      }
      const totalPage: number = ILanzouApi.intOf(json.totalPage, 0);
      if (totalPage > 0 && page >= totalPage) {
        break;
      }
      if (totalPage <= 0 && items.length < ILanzouConstants.PAGE_SIZE) {
        break;
      }
      page++;
    }
    return all;
  }

  /**
   * 分享取链（匿名）：`/unproved/file/redirect`。
   * downloadId = AES('<fileId>|<userId>')、auth = AES('<fileId>|<ts>')、timestamp = AES('<ts>')。
   */
  private async shareDownload(shareId: string, fileId: string, userId: string, uuid: string): Promise<ILanzouLink> {
    const ts: number = Date.now();
    const params: string[][] = [];
    params.push(['downloadId', ILanzouAes.encryptHex(`${fileId}|${userId}`, ILanzouConstants.AES_KEY)]);
    params.push(['enable', '1']);
    params.push(['devType', ILanzouConstants.DEV_TYPE]);
    params.push(['uuid', uuid]);
    params.push(['timestamp', ILanzouAes.encryptHex(`${ts}`, ILanzouConstants.AES_KEY)]);
    params.push(['auth', ILanzouAes.encryptHex(`${fileId}|${ts}`, ILanzouConstants.AES_KEY)]);
    params.push(['shareId', shareId]);

    const parts: string[] = [];
    for (let i = 0; i < params.length; i++) {
      parts.push(`${ILanzouApi.encodeToken(params[i][0])}=${ILanzouApi.encodeToken(params[i][1])}`);
    }
    const redirectUrl: string = `${ILanzouConstants.SHARE_REDIRECT}?${parts.join('&')}`;

    const headers: Record<string, string> = ILanzouApi.commonHeaders(false);
    // 只探测 1 字节，避免「跳转被 http 模块跟随」时把整个文件读进内存
    headers['Range'] = 'bytes=0-0';
    const res: HttpResponse = await this.send(HttpRequest.get(redirectUrl, headers), '分享直链');

    const link: ILanzouLink = new ILanzouLink();
    // 3xx：跳转没被跟随（少数情况下 http 会把 3xx 透出来），按 API 基址解析成绝对地址
    if (res.status >= 300 && res.status < 400) {
      const location: string = ILanzouApi.header(res.headers, 'location').trim();
      if (location.length > 0) {
        link.url = ILanzouApi.absoluteUrl(ILanzouConstants.SHARE_API_BASE, location);
        link.size = ILanzouApi.responseSize(res.headers);
        return link;
      }
    }
    if (res.status === 401 || res.status === 403) {
      throw new Error('蓝奏云优享版登录已过期，请重新登录后再试');
    }
    if (!res.ok()) {
      throw new Error(`蓝奏云优享版取链请求失败（HTTP ${res.status}）`);
    }

    const text: string = res.text.trim();
    if (text.startsWith('{')) {
      const json: ILanzouResp | null = ILanzouApi.parse(text);
      if (json === null) {
        throw new Error('蓝奏云优享版取链失败：响应无法解析');
      }
      let url: string = ILanzouApi.text(json.url).trim();
      if (url.length === 0 && json.data !== undefined && json.data !== null) {
        url = ILanzouApi.text(json.data.url).trim();
      }
      if (url.length === 0) {
        const msg: string = ILanzouApi.text(json.msg).trim();
        throw new Error(msg.length > 0 ? `蓝奏云优享版：${msg}` : '蓝奏云优享版未返回下载地址（可能没有下载权限）');
      }
      link.url = url;
      link.size = -1;
      return link;
    }

    // 非 JSON：响应已经是文件流（302 被自动跟随）。只能把签名端点本身交给下载引擎
    Log.info('蓝奏云优享版取链被自动跟随到文件流，回退为返回签名端点地址');
    link.url = redirectUrl;
    link.size = ILanzouApi.responseSize(res.headers);
    return link;
  }

  // ---------- HTTP ----------

  /**
   * 个人盘类接口执行：401/403 → 登录失效；409 + text/html → 访问验证后重放一次；
   * code 不是 200 一律报错（-1/-2 视为登录失效）。
   */
  private async execGet(url: string, what: string): Promise<ILanzouResp> {
    let res: HttpResponse = await this.send(HttpRequest.get(url, ILanzouApi.commonHeaders(false)), what);
    if (res.status === 409 && ILanzouApi.header(res.headers, 'content-type').indexOf('text/html') >= 0) {
      res = await this.send(HttpRequest.get(url, ILanzouApi.commonHeaders(false)), what);
    }
    if (res.status === 401 || res.status === 403) {
      throw new Error('蓝奏云优享版登录已过期，请重新登录');
    }
    if (!res.ok()) {
      if (res.status === 409 && ILanzouApi.header(res.headers, 'content-type').indexOf('text/html') >= 0) {
        throw new Error('蓝奏云优享版访问验证未通过，请稍后重试');
      }
      throw new Error(`蓝奏云优享版${what}请求失败（HTTP ${res.status}）`);
    }
    const json: ILanzouResp | null = ILanzouApi.parse(res.text);
    if (json === null) {
      if (ILanzouApi.header(res.headers, 'content-type').indexOf('text/html') >= 0) {
        throw new Error('蓝奏云优享版访问验证未通过，请稍后重试');
      }
      throw new Error(`蓝奏云优享版${what}失败：响应无法解析`);
    }
    const code: number = ILanzouApi.intOf(json.code, -1);
    if (code === 200) {
      return json;
    }
    if (code === -1 || code === -2) {
      throw new Error('蓝奏云优享版登录已过期，请重新登录');
    }
    const msg: string = ILanzouApi.text(json.msg).trim();
    throw new Error(msg.length > 0 ? `蓝奏云优享版：${msg}` : `蓝奏云优享版${what}失败（错误码 ${code}）`);
  }

  /** 分享接口执行：失败时用服务端 msg（「分享id不能为空」「分享不存在」等），不当成登录失效 */
  private async execShareGet(url: string, what: string): Promise<ILanzouResp> {
    const res: HttpResponse = await this.send(HttpRequest.get(url, ILanzouApi.commonHeaders(false)), what);
    const json: ILanzouResp | null = ILanzouApi.parse(res.text);
    if (json === null) {
      throw new Error(`蓝奏云优享版${what}请求失败（HTTP ${res.status}）`);
    }
    const code: number = ILanzouApi.intOf(json.code, -1);
    if (code !== 200) {
      const msg: string = ILanzouApi.text(json.msg).trim();
      throw new Error(msg.length > 0 ? `蓝奏云优享版：${msg}` : `蓝奏云优享版${what}失败（错误码 ${code}）`);
    }
    return json;
  }

  /** 统一发请求：网络层异常转成中文错误 */
  private async send(req: HttpRequest, what: string): Promise<HttpResponse> {
    try {
      return await HttpClient.send(req);
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`蓝奏云优享版${what}请求失败：${e.message}`);
      throw new Error(`蓝奏云优享版${what}请求失败，请检查网络后重试`);
    }
  }

  /** 设备标识（unproved/getUuid）；失败直接报错，不编造 uuid */
  private async uuid(): Promise<string> {
    if (this.cachedUuid.length > 0) {
      return this.cachedUuid;
    }
    const url: string = ILanzouApi.buildUrl(ILanzouConstants.GET_UUID, '', '', true, []);
    const res: HttpResponse = await this.send(HttpRequest.get(url, ILanzouApi.commonHeaders(false)), '设备标识');
    const json: ILanzouResp | null = ILanzouApi.parse(res.text);
    if (json === null) {
      throw new Error('蓝奏云优享版设备标识获取失败：响应无法解析');
    }
    const value: string = ILanzouApi.text(json.uuid).trim();
    if (!ILanzouConstants.UUID_RE.test(value)) {
      throw new Error('蓝奏云优享版设备标识获取失败，请稍后重试');
    }
    this.cachedUuid = value;
    return value;
  }

  // ---------- URL / 请求头 ----------

  /** 个人盘接口 URL：公共参数 + appToken + extra=2 + 业务参数 */
  private static buildUrl(path: string, uuid: string, appToken: string, extra: boolean,
    params: string[][]): string {
    const parts: string[][] = [];
    parts.push(['uuid', uuid]);
    parts.push(['devType', ILanzouConstants.DEV_TYPE]);
    parts.push(['devCode', uuid]);
    parts.push(['devModel', ILanzouConstants.DEV_MODEL]);
    parts.push(['devVersion', ILanzouConstants.DEV_VERSION]);
    parts.push(['appVersion', '']);
    parts.push(['timestamp', ILanzouAes.encryptHex(`${Date.now()}`, ILanzouConstants.AES_KEY)]);
    if (appToken.length > 0) {
      parts.push(['appToken', appToken]);
    }
    if (extra) {
      parts.push(['extra', '2']);
    }
    for (let i = 0; i < params.length; i++) {
      parts.push(params[i]);
    }
    return `${path}?${ILanzouApi.query(parts)}`;
  }

  /** 分享接口 URL：公共参数（devModel=Chrome）+ extra=2 + shareId + 业务参数，不带 appToken */
  private static buildShareUrl(path: string, uuid: string, shareId: string, params: string[][]): string {
    const parts: string[][] = [];
    parts.push(['uuid', uuid]);
    parts.push(['devType', ILanzouConstants.DEV_TYPE]);
    parts.push(['devCode', uuid]);
    parts.push(['devModel', ILanzouConstants.SHARE_DEV_MODEL]);
    parts.push(['devVersion', ILanzouConstants.DEV_VERSION]);
    parts.push(['appVersion', '']);
    parts.push(['timestamp', ILanzouAes.encryptHex(`${Date.now()}`, ILanzouConstants.AES_KEY)]);
    parts.push(['extra', '2']);
    parts.push(['shareId', shareId]);
    for (let i = 0; i < params.length; i++) {
      parts.push(params[i]);
    }
    return `${path}?${ILanzouApi.query(parts)}`;
  }

  private static query(parts: string[][]): string {
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const pair: string[] = parts[i];
      if (pair.length < 2) {
        continue;
      }
      out.push(`${ILanzouApi.encodeToken(pair[0])}=${ILanzouApi.encodeToken(pair[1])}`);
    }
    return out.join('&');
  }

  /** appToken 的冒号必须保持字面量（原实现：URLEncoder 后把 %3A 还原成 ':'） */
  private static encodeToken(value: string): string {
    return encodeURIComponent(value).split('%3A').join(':');
  }

  /** 公共请求头：补齐浏览器式客户端提示头，否则该站 WAF 会返回空列表 */
  private static commonHeaders(jsonBody: boolean): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = ILanzouConstants.WEB_UA;
    headers['Origin'] = ILanzouConstants.WEB_SITE;
    headers['Referer'] = ILanzouConstants.DOWNLOAD_REFERER;
    headers['Accept'] = 'application/json, text/plain, */*';
    headers['Accept-Language'] = 'zh-CN,zh;q=0.9';
    headers['sec-ch-ua'] = '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"';
    headers['sec-ch-ua-mobile'] = '?0';
    headers['sec-ch-ua-platform'] = '"Windows"';
    headers['sec-fetch-dest'] = 'empty';
    headers['sec-fetch-mode'] = 'cors';
    headers['sec-fetch-site'] = 'same-site';
    if (jsonBody) {
      headers['Content-Type'] = 'application/json; charset=utf-8';
    }
    return headers;
  }

  // ---------- 解析 ----------

  /** 文件项 → ShareFile（目录 d:<folderId>、文件 f:<fileId>） */
  private static toShareFile(item: ILanzouItem): ShareFile | null {
    const fileType: number = ILanzouApi.intOf(item.fileType, 0);
    const file: ShareFile = new ShareFile();
    if (fileType === 2) {
      const id: string = ILanzouApi.text(item.folderId).trim();
      if (id.length === 0 || id === ILanzouConstants.ROOT_FOLDER_ID) {
        return null;
      }
      file.fid = `${ILanzouConstants.FOLDER_PREFIX}${id}`;
      file.name = ILanzouApi.text(item.folderName).trim();
      file.isDir = true;
      file.size = 0;
    } else {
      const id: string = ILanzouApi.text(item.fileId).trim();
      if (id.length === 0 || id === ILanzouConstants.ROOT_FOLDER_ID) {
        return null;
      }
      file.fid = `${ILanzouConstants.FILE_PREFIX}${id}`;
      file.name = ILanzouApi.text(item.fileName).trim();
      file.isDir = false;
      // 该接口的 fileSize 单位是 KiB
      file.size = ILanzouApi.intOf(item.fileSize, 0) * 1024;
    }
    let time: string = ILanzouApi.text(item.updTime).trim();
    if (time.length === 0) {
      time = ILanzouApi.text(item.addTime).trim();
    }
    file.updatedAt = ILanzouApi.parseTime(time);
    file.thumbnail = '';
    file.childCount = 0;
    return file;
  }

  /** 分享 id：可能是完整链接（.../s/<id>），也可能只是短码 */
  private static shareIdOf(raw: string): string {
    let value: string = raw.trim();
    if (value.length === 0) {
      return '';
    }
    const sIdx: number = value.indexOf('/s/');
    if (sIdx >= 0) {
      value = value.substring(sIdx + 3);
    } else {
      const slash: number = value.lastIndexOf('/');
      if (slash >= 0) {
        value = value.substring(slash + 1);
      }
    }
    const query: number = value.indexOf('?');
    if (query >= 0) {
      value = value.substring(0, query);
    }
    const hash: number = value.indexOf('#');
    if (hash >= 0) {
      value = value.substring(0, hash);
    }
    while (value.length > 0 && value.charAt(value.length - 1) === '/') {
      value = value.substring(0, value.length - 1);
    }
    return value.trim();
  }

  /** dirFid → 数字 folderId；根目录返回空串（列表接口不传该参数） */
  private static folderIdOf(dirFid: string): string {
    const raw: string = dirFid.trim();
    if (raw.length === 0) {
      return '';
    }
    if (raw.startsWith(ILanzouConstants.FOLDER_PREFIX)) {
      const id: string = raw.substring(ILanzouConstants.FOLDER_PREFIX.length).trim();
      return id === ILanzouConstants.ROOT_FOLDER_ID ? '' : id;
    }
    if (raw === ILanzouConstants.ROOT_FOLDER_ID) {
      return '';
    }
    return raw;
  }

  /** JSON 解析（失败返回 null） */
  private static parse(body: string): ILanzouResp | null {
    const text: string = body.trim();
    if (text.length === 0 || text.charAt(0) !== '{') {
      return null;
    }
    try {
      return JSON.parse(text) as ILanzouResp;
    } catch (err) {
      return null;
    }
  }

  // ---------- 小工具 ----------

  private static text(v: string | number | undefined | null): string {
    if (v === undefined || v === null) {
      return '';
    }
    if (typeof v === 'number') {
      return Number.isNaN(v) ? '' : `${v}`;
    }
    return v;
  }

  private static intOf(v: number | string | undefined | null, fallback: number): number {
    if (v === undefined || v === null) {
      return fallback;
    }
    if (typeof v === 'number') {
      return Number.isNaN(v) ? fallback : v;
    }
    const parsed: number = Number.parseInt(v.trim(), 10);
    return Number.isNaN(parsed) ? fallback : parsed;
  }

  private static header(headers: Record<string, string>, name: string): string {
    const value: string = headers[name];
    return typeof value === 'string' ? value : '';
  }

  /** 响应头里取文件总长（Content-Range 优先，其次 Content-Length）；取不到返回 -1 */
  private static responseSize(headers: Record<string, string>): number {
    const contentRange: string = ILanzouApi.header(headers, 'content-range');
    if (contentRange.length > 0) {
      const m: RegExpExecArray | null = ILanzouConstants.CONTENT_RANGE_TOTAL_RE.exec(contentRange);
      if (m !== null) {
        const total: number = Number.parseInt(m[1], 10);
        if (!Number.isNaN(total) && total > 0) {
          return total;
        }
      }
    }
    const contentLength: string = ILanzouApi.header(headers, 'content-length');
    if (contentLength.length > 0) {
      const total: number = Number.parseInt(contentLength.trim(), 10);
      if (!Number.isNaN(total) && total > 0) {
        return total;
      }
    }
    return -1;
  }

  /** 以 base 为基准把相对地址补成绝对地址 */
  private static absoluteUrl(base: string, target: string): string {
    const t: string = target.trim();
    const lower: string = t.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return t;
    }
    const schemeEnd: number = base.indexOf('://');
    if (schemeEnd < 0) {
      return t;
    }
    const authorityEnd: number = base.indexOf('/', schemeEnd + 3);
    const origin: string = authorityEnd < 0 ? base : base.substring(0, authorityEnd);
    if (t.startsWith('//')) {
      return `${base.substring(0, schemeEnd)}:${t}`;
    }
    if (t.startsWith('/')) {
      return `${origin}${t}`;
    }
    return `${origin}/${t}`;
  }

  /** `2024-01-02 03:04:05` → 毫秒时间戳；解析不出来给 0 */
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
}
