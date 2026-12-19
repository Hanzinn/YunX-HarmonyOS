/*
 * YunX (云析) 鸿蒙版 - 115 网盘
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 逐条对齐 Android 端：
 * - data/network/Pan115Constants.kt     → Pan115Constants
 * - data/network/Pan115Crypto.kt        → Pan115Crypto（电脑端 downurl 的 RSA/XOR 协议，逐行照搬）
 * - data/network/Pan115Api.kt           → Pan115Api 的请求层 / checkState / CDN Cookie 提取
 * - data/repository/Pan115ResolveRepository.kt → resolveShare / listDir / getDownloadUrl
 * - 个人云盘管理                        → PersonalDriveApi（/files 列目录、配额、增删改、个人盘直链）
 *
 * 与其它平台不同的两点（原实现注释里的坑，别改）：
 * - 直链必须带**分享者** user_id（不是自己的 UID），它只出现在 share/snap 的 userinfo 里，
 *   所以 resolveShare 先探一次分享根目录，把「提取码|分享者UID」编码进 pwdId 带走；
 * - 取直链的 UA 必须是客户端 UA（`Mozilla/5.0 115Browser/<版本>`）：浏览器 UA 会被判
 *   `50029 当前版本过低`；版本号从 appversion 接口拉，拉不到才用兜底值。
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

function strOr(value: string | undefined, fallback: string): string {
  return value === undefined || value === null ? fallback : value;
}

function numOr(value: number | string | undefined, fallback: number): number {
  if (value === undefined || value === null) {
    return fallback;
  }
  if (typeof value === 'number') {
    return Number.isNaN(value) ? fallback : value;
  }
  // 115 的 fc / s / coSize 也会下发字符串，直接当数字用会把目录判成文件
  const text: string = `${value}`.trim();
  if (text.length === 0) {
    return fallback;
  }
  const parsed: number = Number.parseInt(text, 10);
  return Number.isNaN(parsed) ? fallback : parsed;
}

/** 115 里 `fs` / `file_size` 有时是字符串有时是数字 */
function readNumber(value: string | number | undefined, fallback: number): number {
  if (value === undefined || value === null) {
    return fallback;
  }
  if (typeof value === 'number') {
    return isNaN(value) ? fallback : value;
  }
  const text: string = (value as string).trim();
  if (text.length === 0) {
    return fallback;
  }
  const parsed: number = parseInt(text, 10);
  return isNaN(parsed) ? fallback : parsed;
}

/** 修改时间（'2026-01-01 00:00:00' 或 ISO）→ 毫秒；失败返回 0 */
function parseTimeMs(value: string | undefined): number {
  const text: string = strOr(value, '').trim();
  if (text.length === 0) {
    return 0;
  }
  const ms: number = Date.parse(text);
  return isNaN(ms) ? 0 : ms;
}

/** UTF-8 编码（加解密协议与摘要都以字节为准，不依赖平台编码器） */
function utf8Encode(text: string): Uint8Array {
  const out: number[] = [];
  let i: number = 0;
  while (i < text.length) {
    let code: number = text.charCodeAt(i);
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const low: number = text.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    if (code < 0x80) {
      out.push(code);
    } else if (code < 0x800) {
      out.push(0xC0 | (code >> 6));
      out.push(0x80 | (code & 0x3F));
    } else if (code < 0x10000) {
      out.push(0xE0 | (code >> 12));
      out.push(0x80 | ((code >> 6) & 0x3F));
      out.push(0x80 | (code & 0x3F));
    } else {
      out.push(0xF0 | (code >> 18));
      out.push(0x80 | ((code >> 12) & 0x3F));
      out.push(0x80 | ((code >> 6) & 0x3F));
      out.push(0x80 | (code & 0x3F));
    }
    i++;
  }
  const bytes: Uint8Array = new Uint8Array(out.length);
  for (let k: number = 0; k < out.length; k++) {
    bytes[k] = out[k];
  }
  return bytes;
}

/** UTF-8 解码 */
function utf8Decode(bytes: Uint8Array): string {
  let out: string = '';
  let i: number = 0;
  while (i < bytes.length) {
    const b0: number = bytes[i];
    let code: number = -1;
    let need: number = 0;
    if (b0 < 0x80) {
      code = b0;
      need = 0;
    } else if (b0 >= 0xC0 && b0 < 0xE0) {
      code = b0 & 0x1F;
      need = 1;
    } else if (b0 >= 0xE0 && b0 < 0xF0) {
      code = b0 & 0x0F;
      need = 2;
    } else if (b0 >= 0xF0) {
      code = b0 & 0x07;
      need = 3;
    } else {
      i++;
      continue;
    }
    i++;
    if (i + need > bytes.length) {
      break;
    }
    for (let k: number = 0; k < need; k++) {
      code = (code << 6) | (bytes[i + k] & 0x3F);
    }
    i += need;
    if (code < 0 || code > 0x10FFFF) {
      code = 0xFFFD;
    }
    if (code >= 0x10000) {
      const v: number = code - 0x10000;
      out += String.fromCharCode(0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF));
    } else {
      out += String.fromCharCode(code);
    }
  }
  return out;
}

function hexToBytes(hex: string): Uint8Array {
  const out: Uint8Array = new Uint8Array(Math.floor(hex.length / 2));
  for (let i: number = 0; i < out.length; i++) {
    out[i] = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

/**
 * 从 `{"key":{...}}` 里取出第一个**值对象**的原文。
 * 115 电脑端 downurl 的响应是「pickcode → 文件信息」的映射，键名不固定；
 * ArkTS 不允许动态取属性，所以这里用一个配对扫描器把内层对象原文切出来再 as 断言。
 */
function firstJsonObjectValue(text: string): string {
  const n: number = text.length;
  let i: number = 0;
  while (i < n && text.charAt(i) !== '{') {
    i++;
  }
  if (i >= n) {
    return '';
  }
  i++;
  while (i < n) {
    const ch: string = text.charAt(i);
    if (ch === '"') {
      // 跳过键名字符串
      i++;
      while (i < n) {
        const c: string = text.charAt(i);
        if (c === '\\') {
          i += 2;
          continue;
        }
        if (c === '"') {
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    if (ch === '{') {
      const start: number = i;
      let depth: number = 0;
      while (i < n) {
        const c: string = text.charAt(i);
        if (c === '"') {
          i++;
          while (i < n) {
            const cc: string = text.charAt(i);
            if (cc === '\\') {
              i += 2;
              continue;
            }
            if (cc === '"') {
              i++;
              break;
            }
            i++;
          }
          continue;
        }
        if (c === '{') {
          depth++;
        } else if (c === '}') {
          depth--;
          if (depth === 0) {
            i++;
            return text.substring(start, i);
          }
        }
        i++;
      }
      return '';
    }
    i++;
  }
  return '';
}

// ---------------------------------------------------------------------------
// 常量（对齐 Pan115Constants.kt）
// ---------------------------------------------------------------------------

export class Pan115Constants {
  /** 业务 API 主域（个人盘 + 分享接口同域） */
  static readonly API_BASE: string = 'https://webapi.115.com';
  /** 网页版登录入口 */
  static readonly WEB_LOGIN_URL: string = 'https://115.com/';
  /** 分享链接域名（新分享默认 115cdn.com） */
  static readonly SHARE_HOST: string = 'https://115cdn.com';
  /** 通用 Referer */
  static readonly REFERER: string = 'https://115.com/';
  /** 直链下载必须携带的 Referer */
  static readonly DOWNLOAD_REFERER: string = 'https://115.com/';

  // ---------- 接口 ----------
  static readonly USER_INFO_URL: string = `${Pan115Constants.API_BASE}/user/info?ct=json`;
  static readonly FILES_URL: string = `${Pan115Constants.API_BASE}/files`;
  static readonly INDEX_INFO_URL: string =
    `${Pan115Constants.API_BASE}/files/index_info?count_space_nums=1`;
  static readonly FILE_ADD_URL: string = `${Pan115Constants.API_BASE}/files/add`;
  static readonly FILE_RENAME_URL: string = `${Pan115Constants.API_BASE}/files/batch_rename`;
  static readonly FILE_DELETE_URL: string = `${Pan115Constants.API_BASE}/rb/delete`;
  static readonly FILE_DOWNLOAD_URL: string = `${Pan115Constants.API_BASE}/files/download`;
  static readonly SHARE_SNAP_URL: string = `${Pan115Constants.API_BASE}/share/snap`;
  static readonly SHARE_DOWNLOAD_URL: string = `${Pan115Constants.API_BASE}/share/downurl`;
  /** 电脑端取链接口（加密协议，见 Pan115Crypto） */
  static readonly APP_DOWNLOAD_URL: string = 'https://proapi.115.com/app/chrome/downurl';
  /** 客户端版本接口（data.win.version_code 即当前 Windows 版版本号，免登录可用） */
  static readonly APP_VERSION_URL: string = 'https://appversion.115.com/1/web/1.0/api/chrome';

  // ---------- 参数 ----------
  static readonly ROOT_CID: string = '0';
  static readonly AID_PERSONAL: string = '1';
  static readonly PAGE_LIMIT: number = 100;
  static readonly SHARE_PAGE_LIMIT: number = 100;

  // ---------- 请求头 ----------
  static readonly WEB_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/127.0.0.0 Safari/537.36';
  static readonly X_REQUESTED_WITH: string = 'XMLHttpRequest';
  /** 下载专用客户端 UA 的版本兜底值（版本过低会被 50029 拒发直链） */
  static readonly CLIENT_UA_VERSION_FALLBACK: string = '36.0.1';

  // ---------- Cookie ----------
  static readonly COOKIE_DOMAIN: string = 'https://115.com';
  static readonly COOKIE_DOMAIN_BACKUP: string = 'https://webapi.115.com';

  // ---------- 错误码 ----------
  static readonly ERRNO_LOGIN_TIMEOUT: number = 990001;
  static readonly ERRNO_NEED_CODE: number = 4100012;
  static readonly ERRNO_WRONG_CODE: number = 4100008;
  static readonly ERRNO_SHARE_GONE: number = 4100026;
  static readonly ERRNO_EMPTY_FOLDER: number = 4100016;
  static readonly ERRNO_BUSY: number = 990009;
  static readonly ERRNO_NEED_CONFIRM: number = 800007;
  static readonly ERRNO_WEB_SIZE_LIMIT: number = 50028;
  static readonly ERRNO_CLIENT_TOO_OLD: number = 50029;

  /** 拼客户端 UA */
  static clientUa(version: string): string {
    return `Mozilla/5.0 115Browser/${version}`;
  }

  /** 分享页 Referer（alist 实践：https://115cdn.com/s/<code>?password=<code>&） */
  static shareReferer(shareCode: string, receiveCode: string): string {
    if (receiveCode.length === 0) {
      return `${Pan115Constants.SHARE_HOST}/s/${shareCode}`;
    }
    return `${Pan115Constants.SHARE_HOST}/s/${shareCode}?password=${receiveCode}&`;
  }

  /** 取 Cookie 中某字段的值（Cookie 形如 `UID=103616022_A1_169; CID=xxx`） */
  static cookieValue(cookie: string, name: string): string {
    const parts: string[] = cookie.split(';');
    for (let i: number = 0; i < parts.length; i++) {
      const pair: string = parts[i].trim();
      if (pair.startsWith(`${name}=`)) {
        const value: string = pair.substring(name.length + 1).trim();
        if (value.length > 0) {
          return value;
        }
      }
    }
    return '';
  }

  /** 登录态 Cookie 是否可用（只校验 UID，SEID/KID 会轮换，交给服务端报 990001） */
  static hasLoginCookie(cookie: string): boolean {
    return Pan115Constants.cookieValue(cookie, 'UID').length > 0;
  }

  /** Cookie 里 UID 的数字部分（形如 103616022_A1_169 → 103616022） */
  static extractUserId(cookie: string): string {
    const uid: string = Pan115Constants.cookieValue(cookie, 'UID');
    const index: number = uid.indexOf('_');
    return index > 0 ? uid.substring(0, index) : uid;
  }

  /** 合并多段 Cookie（登录 Cookie + 直链响应下发的 CDN Cookie） */
  static mergeCookies(first: string, second: string): string {
    if (first.length === 0) {
      return second;
    }
    if (second.length === 0) {
      return first;
    }
    return `${first}; ${second}`;
  }
}

/**
 * 分享会话 token：`<receive_code>|<分享者 user_id>`。
 * NetdiskApi 只给得到 pwdId（pwd 不再单独传），而取直链必需的分享者 UID 只能在 snap 里拿到，
 * 所以两者一起编码进 pwdId（与 Android 端塞进 ShareSession.stoken 完全一致）。
 */
export class Pan115ShareToken {
  static encode(receiveCode: string, userId: string): string {
    return `${receiveCode}|${userId}`;
  }

  /** 反解；格式异常时把整串当提取码、UID 视为空 */
  static decode(token: string): Pan115ShareToken {
    const out: Pan115ShareToken = new Pan115ShareToken();
    const index: number = token.indexOf('|');
    if (index < 0) {
      out.receiveCode = token.trim();
      out.userId = '';
      return out;
    }
    out.receiveCode = token.substring(0, index);
    out.userId = token.substring(index + 1).trim();
    return out;
  }

  receiveCode: string = '';
  userId: string = '';
}

// ---------------------------------------------------------------------------
// 115 电脑端 downurl 的加解密（对齐 Pan115Crypto.kt，算法逐字节照搬）
// ---------------------------------------------------------------------------

/**
 * 协议结构（以 encode/decode 为准）：
 * - 请求：`data = base64( RSA( 16 字节 key || 密文 ) )`，RSA 1024 位、指数 65537、128 字节分块；
 * - 响应：`base64( RSA 密文 )` → 去掉前 16 字节（服务端 salt）后按 12/4 两段 XOR 解出明文 JSON。
 *
 * ★ 这套「RSA」客户端侧只是 modPow(e)：服务端拿私钥做的「加密」（本质是签名），所以公钥就能解回来。
 *   Java 的 BigInteger 在 ArkTS 里没有等价物，这里用字节数组实现 1024 位模幂
 *   （mulMod 走「逐位平方-相加」，17 次模乘，单块毫秒级，够用且不引入任何三方库）。
 */
export class Pan115Crypto {
  /** XOR 密钥表（144 字节，与参考实现的 KEY_TABLE 逐字节一致） */
  private static readonly KEY_TABLE: number[] = [
    0xf0, 0xe5, 0x69, 0xae, 0xbf, 0xdc, 0xbf, 0x8a,
    0x1a, 0x45, 0xe8, 0xbe, 0x7d, 0xa6, 0x73, 0xb8,
    0xde, 0x8f, 0xe7, 0xc4, 0x45, 0xda, 0x86, 0xc4,
    0x9b, 0x64, 0x8b, 0x14, 0x6a, 0xb4, 0xf1, 0xaa,
    0x38, 0x01, 0x35, 0x9e, 0x26, 0x69, 0x2c, 0x86,
    0x00, 0x6b, 0x4f, 0xa5, 0x36, 0x34, 0x62, 0xa6,
    0x2a, 0x96, 0x68, 0x18, 0xf2, 0x4a, 0xfd, 0xbd,
    0x6b, 0x97, 0x8f, 0x4d, 0x8f, 0x89, 0x13, 0xb7,
    0x6c, 0x8e, 0x93, 0xed, 0x0e, 0x0d, 0x48, 0x3e,
    0xd7, 0x2f, 0x88, 0xd8, 0xfe, 0xfe, 0x7e, 0x86,
    0x50, 0x95, 0x4f, 0xd1, 0xeb, 0x83, 0x26, 0x34,
    0xdb, 0x66, 0x7b, 0x9c, 0x7e, 0x9d, 0x7a, 0x81,
    0x32, 0xea, 0xb6, 0x33, 0xde, 0x3a, 0xa9, 0x59,
    0x34, 0x66, 0x3b, 0xaa, 0xba, 0x81, 0x60, 0x48,
    0xb9, 0xd5, 0x81, 0x9c, 0xf8, 0x6c, 0x84, 0x77,
    0xff, 0x54, 0x78, 0x26, 0x5f, 0xbe, 0xe8, 0x1e,
    0x36, 0x9f, 0x34, 0x80, 0x5c, 0x45, 0x2c, 0x9b,
    0x76, 0xd5, 0x1b, 0x8f, 0xcc, 0xc3, 0xb8, 0xf5
  ];

  /** 12 字节长密钥（参考实现的 LONG_KEY） */
  private static readonly LONG_KEY: number[] = [
    0x78, 0x06, 0xad, 0x4c, 0x33, 0x86, 0x5d, 0x18, 0x4c, 0x01, 0x3f, 0x46
  ];

  /** 1024 位 RSA 公钥模数（115 电脑端内置公钥，两份参考实现一致） */
  private static readonly MODULUS_HEX: string =
    '8686980c0f5a24c4b9d43020cd2c22703ff3f450756529058b1cf88f09b86021' +
      '36477198a6e2683149659bd122c33592fdb5ad47944ad1ea4d36c6b172aad633' +
      '8c3bb6ac6227502d010993ac967d1aef00f0c8e038de2e4d3bc2ec368af2e9f1' +
      '0a6f1eda4f7262f136420c07c331b871bf139f74f3010e3c4fe57df3afb71683';

  /** RSA 分块：加密 117 字节（128 - 11） */
  private static readonly RSA_ENCODE_BLOCK: number = 117;
  /** RSA 分块长度 */
  private static readonly RSA_BLOCK: number = 128;

  private static modulusCache: Uint8Array = new Uint8Array(0);

  /** 生成一次请求用的 16 字节 key（响应用同一个 key 解） */
  static newKey(): Uint8Array {
    try {
      const random: cryptoFramework.Random = cryptoFramework.createRandom();
      return random.generateRandomSync(16).data;
    } catch (err) {
      const e = err as Error;
      Log.warn(`115 取链随机数生成失败，改用伪随机：${e.message}`);
      const out: Uint8Array = new Uint8Array(16);
      for (let i: number = 0; i < 16; i++) {
        out[i] = Math.floor(Math.random() * 256) % 256;
      }
      return out;
    }
  }

  /** 明文 payload → 请求体 `data` 参数值（base64） */
  static encode(payload: string, key: Uint8Array): string {
    if (key.length !== 16) {
      throw new Error('115 下载协议要求 16 字节密钥');
    }
    const body: Uint8Array = utf8Encode(payload);
    Pan115Crypto.symmetricEncode(body, key);
    const plain: Uint8Array = new Uint8Array(16 + body.length);
    plain.set(key, 0);
    plain.set(body, 16);
    const helper: util.Base64Helper = new util.Base64Helper();
    return helper.encodeToStringSync(Pan115Crypto.rsaEncrypt(plain));
  }

  /** 响应 `data` 字段（base64）→ 明文 JSON */
  static decode(data: string, key: Uint8Array): string {
    if (key.length !== 16) {
      throw new Error('115 下载协议要求 16 字节密钥');
    }
    const helper: util.Base64Helper = new util.Base64Helper();
    const decrypted: Uint8Array = Pan115Crypto.rsaDecrypt(
      helper.decodeSync(Pan115Crypto.normalizeBase64(data)));
    if (decrypted.length <= 16) {
      throw new Error('115 下载响应长度异常，可能是密钥不匹配');
    }
    const salt: Uint8Array = decrypted.slice(0, 16);
    const body: Uint8Array = decrypted.slice(16, decrypted.length);
    Pan115Crypto.symmetricDecode(body, key, salt);
    return utf8Decode(body);
  }

  /** 去掉 base64 里的空白并补齐 = 号（对齐 Android Base64.DEFAULT 的宽容解析） */
  private static normalizeBase64(text: string): string {
    let out: string = text.replace(/[\r\n\t ]/g, '');
    while (out.length % 4 !== 0) {
      out += '=';
    }
    return out;
  }

  /** 就地反转（等价 Kotlin 的 ByteArray.reverse()） */
  private static reverseInPlace(data: Uint8Array): void {
    let left: number = 0;
    let right: number = data.length - 1;
    while (left < right) {
      const tmp: number = data[left];
      data[left] = data[right];
      data[right] = tmp;
      left++;
      right--;
    }
  }

  /** XOR → 反转 → 用长密钥再 XOR（对上参考实现的 symmetricEncode） */
  private static symmetricEncode(data: Uint8Array, key: Uint8Array): void {
    Pan115Crypto.xorTransform(data, Pan115Crypto.deriveKey(key, 4));
    Pan115Crypto.reverseInPlace(data);
    const longKey: Uint8Array = new Uint8Array(Pan115Crypto.LONG_KEY.length);
    for (let i: number = 0; i < Pan115Crypto.LONG_KEY.length; i++) {
      longKey[i] = Pan115Crypto.LONG_KEY[i];
    }
    Pan115Crypto.xorTransform(data, longKey);
  }

  /** 用服务端 salt 反 XOR → 反转 → 用我们的 key 再 XOR（对上 symmetricDecode） */
  private static symmetricDecode(data: Uint8Array, key: Uint8Array, salt: Uint8Array): void {
    Pan115Crypto.xorTransform(data, Pan115Crypto.deriveKey(salt, 12));
    Pan115Crypto.reverseInPlace(data);
    Pan115Crypto.xorTransform(data, Pan115Crypto.deriveKey(key, 4));
  }

  /** key[i] = ((seed[i] + KEY_TABLE[size*i]) & 0xff) ^ KEY_TABLE[size*(size-1-i)] */
  private static deriveKey(seed: Uint8Array, size: number): Uint8Array {
    const out: Uint8Array = new Uint8Array(size);
    for (let i: number = 0; i < size; i++) {
      const left: number = Pan115Crypto.KEY_TABLE[size * i] & 0xff;
      const right: number = Pan115Crypto.KEY_TABLE[size * (size - 1 - i)] & 0xff;
      const seedByte: number = seed[i % seed.length] & 0xff;
      out[i] = (((seedByte + left) & 0xff) ^ right) & 0xff;
    }
    return out;
  }

  /** 先处理 len%4 的前缀，其余整体平移 */
  private static xorTransform(data: Uint8Array, key: Uint8Array): void {
    const offset: number = data.length % 4;
    for (let i: number = 0; i < offset; i++) {
      data[i] = (data[i] ^ key[i % key.length]) & 0xff;
    }
    for (let i: number = offset; i < data.length; i++) {
      data[i] = (data[i] ^ key[(i - offset) % key.length]) & 0xff;
    }
  }

  // ---------- 1024 位模幂（替代 Java BigInteger） ----------

  private static modulus(): Uint8Array {
    if (Pan115Crypto.modulusCache.length === 0) {
      Pan115Crypto.modulusCache = hexToBytes(Pan115Crypto.MODULUS_HEX);
    }
    return Pan115Crypto.modulusCache;
  }

  /** 无符号大端比较：a > b → 1，a < b → -1，相等 → 0 */
  private static compare(a: Uint8Array, b: Uint8Array): number {
    for (let i: number = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return a[i] > b[i] ? 1 : -1;
      }
    }
    return 0;
  }

  /** (a - b) mod 2^(8*128)，调用方保证只用于 a<b 的借位修正或 a>=b 的减法 */
  private static subtract(a: Uint8Array, b: Uint8Array): Uint8Array {
    const out: Uint8Array = new Uint8Array(a.length);
    let borrow: number = 0;
    for (let i: number = a.length - 1; i >= 0; i--) {
      let diff: number = a[i] - b[i] - borrow;
      if (diff < 0) {
        diff += 256;
        borrow = 1;
      } else {
        borrow = 0;
      }
      out[i] = diff;
    }
    return out;
  }

  /** (a + b) mod m，a、b < m */
  private static addMod(a: Uint8Array, b: Uint8Array, m: Uint8Array): Uint8Array {
    const len: number = a.length;
    const out: Uint8Array = new Uint8Array(len);
    let carry: number = 0;
    for (let i: number = len - 1; i >= 0; i--) {
      const sum: number = a[i] + b[i] + carry;
      out[i] = sum & 0xff;
      carry = sum >> 8;
    }
    if (carry !== 0) {
      // 真值 = 2^(8len) + out，且 < 2m ⇒ 低位相减即为正确结果
      return Pan115Crypto.subtract(out, m);
    }
    if (Pan115Crypto.compare(out, m) >= 0) {
      return Pan115Crypto.subtract(out, m);
    }
    return out;
  }

  /** 2a mod m */
  private static doubleMod(a: Uint8Array, m: Uint8Array): Uint8Array {
    return Pan115Crypto.addMod(a, a, m);
  }

  /** (a * b) mod m：从 b 最高有效位起逐位「平方 + 条件相加」 */
  private static mulMod(a: Uint8Array, b: Uint8Array, m: Uint8Array): Uint8Array {
    let result: Uint8Array = new Uint8Array(a.length);
    let started: boolean = false;
    for (let i: number = 0; i < b.length; i++) {
      const byte: number = b[i];
      if (!started && byte === 0) {
        continue;
      }
      for (let bit: number = 7; bit >= 0; bit--) {
        const isSet: boolean = ((byte >> bit) & 1) === 1;
        if (!started) {
          if (!isSet) {
            continue;
          }
          started = true;
          result = a.slice(0, a.length);
          continue;
        }
        result = Pan115Crypto.doubleMod(result, m);
        if (isSet) {
          result = Pan115Crypto.addMod(result, a, m);
        }
      }
    }
    return result;
  }

  /** base^65537 mod modulus */
  private static modPow(base: Uint8Array): Uint8Array {
    const modulus: Uint8Array = Pan115Crypto.modulus();
    let result: Uint8Array = base.slice(0, base.length);
    // 65537 = 2^16 + 1
    for (let i: number = 0; i < 16; i++) {
      result = Pan115Crypto.mulMod(result, result, modulus);
    }
    return Pan115Crypto.mulMod(result, base, modulus);
  }

  /** PKCS#1 v1.5（0x00 0x02 <0xff 填充> 0x00 <数据>）后按公钥指数做 modPow */
  private static rsaEncrypt(input: Uint8Array): Uint8Array {
    const blockLen: number = Pan115Crypto.RSA_BLOCK;
    const chunks: number = Math.ceil(input.length / Pan115Crypto.RSA_ENCODE_BLOCK);
    const out: Uint8Array = new Uint8Array(chunks * blockLen);
    let offset: number = 0;
    let writeAt: number = 0;
    while (offset < input.length) {
      const size: number = Math.min(Pan115Crypto.RSA_ENCODE_BLOCK, input.length - offset);
      const block: Uint8Array = new Uint8Array(blockLen);
      block.fill(0xff);
      block[0] = 0x00;
      block[1] = 0x02;
      const separator: number = blockLen - size - 1;
      block[separator] = 0x00;
      block.set(input.slice(offset, offset + size), separator + 1);
      const encrypted: Uint8Array = Pan115Crypto.modPow(block);
      out.set(encrypted, writeAt);
      writeAt += blockLen;
      offset += size;
    }
    return out;
  }

  /** 服务端用私钥加密，这里用公钥指数还原，再按 PKCS#1 去掉填充 */
  private static rsaDecrypt(input: Uint8Array): Uint8Array {
    const blockLen: number = Pan115Crypto.RSA_BLOCK;
    const chunks: number = Math.ceil(input.length / blockLen);
    const out: Uint8Array = new Uint8Array(chunks * blockLen);
    let offset: number = 0;
    let writeAt: number = 0;
    while (offset < input.length) {
      const size: number = Math.min(blockLen, input.length - offset);
      const block: Uint8Array = new Uint8Array(blockLen);
      // 末块右对齐：与 Java `BigInteger(1, byteArray)` 的数值语义保持一致
      block.set(input.slice(offset, offset + size), blockLen - size);
      const plain: Uint8Array = Pan115Crypto.modPow(block);
      // 0x00 0x02 <填充> 0x00 <数据>：从第 2 字节起找第一个 0x00
      let start: number = -1;
      for (let i: number = 2; i < plain.length; i++) {
        if (plain[i] === 0) {
          start = i + 1;
          break;
        }
      }
      if (start <= 0 || start >= plain.length) {
        throw new Error('115 下载响应缺少 RSA 分隔符，解密失败');
      }
      const data: Uint8Array = plain.slice(start, plain.length);
      out.set(data, writeAt);
      writeAt += data.length;
      offset += size;
    }
    return out.slice(0, writeAt);
  }
}

// ---------------------------------------------------------------------------
// 接口响应模型
// ---------------------------------------------------------------------------

/** 115 的统一错误信封字段 */
interface Pan115State {
  state?: boolean;
  errno?: number;
  errNo?: number;
  error?: string;
  msg?: string;
}

interface Pan115SnapItem {
  fid?: string;
  cid?: string;
  n?: string;
  s?: number | string;
  fc?: number | string;
  t?: string;
  pid?: string;
}

interface Pan115UserInfo {
  user_id?: string;
}

interface Pan115ShareInfo {
  share_title?: string;
  share_state?: number;
}

interface Pan115SnapData {
  list?: Pan115SnapItem[];
  count?: number;
  userinfo?: Pan115UserInfo;
  shareinfo?: Pan115ShareInfo;
  share_state?: number;
}

interface Pan115SnapEnvelope extends Pan115State {
  data?: Pan115SnapData;
}

interface Pan115UrlObject {
  url?: string;
}

interface Pan115DownData {
  file_url_302?: string;
  file_url?: string;
  url?: Pan115UrlObject;
  fn?: string;
  fs?: string | number;
  file_name?: string;
  file_size?: string | number;
  /** 文件的 pickcode（有它才可能走电脑端加密接口兜底） */
  pc?: string;
  pick_code?: string;
}

interface Pan115DownEnvelope extends Pan115State {
  data?: Pan115DownData;
}

interface Pan115StringEnvelope extends Pan115State {
  data?: string;
}

interface Pan115UserInfoEnvelope extends Pan115State {
  data?: string;
}

interface Pan115WinVersion {
  version_code?: string;
}

interface Pan115VersionData {
  win?: Pan115WinVersion;
}

interface Pan115VersionEnvelope extends Pan115State {
  data?: Pan115VersionData;
}

/** 电脑端 downurl 解密后的文件信息 */
interface Pan115AppFileInfo {
  file_name?: string;
  file_size?: string | number;
  pick_code?: string;
  url?: Pan115UrlObject;
}

/** 电脑端 downurl 的请求体 */
class Pan115PickCodePayload {
  pickcode: string = '';
}

/** 个人盘列表项：文件夹没有 fid（自身 ID 在 cid），文件用 fid；pc = pickcode */
interface Pan115PersonalItem {
  fid?: string;
  cid?: string;
  pid?: string;
  n?: string;
  s?: number | string;
  pc?: string;
  t?: string;
}

interface Pan115PersonalListEnvelope extends Pan115State {
  data?: Pan115PersonalItem[];
  count?: number;
}

interface Pan115QuotaSize {
  size?: number | string;
}

interface Pan115QuotaInfo {
  all_total?: Pan115QuotaSize;
  all_use?: Pan115QuotaSize;
}

interface Pan115QuotaData {
  space_info?: Pan115QuotaInfo;
}

interface Pan115QuotaEnvelope extends Pan115State {
  data?: Pan115QuotaData;
}

/** 个人盘网页端直链响应（data.file_url） */
interface Pan115PersonalWebData {
  file_url?: string;
  file_name?: string;
  file_size?: string | number;
}

interface Pan115PersonalWebEnvelope extends Pan115State {
  data?: Pan115PersonalWebData;
}

/** 一次 share/snap 的结果 */
class Pan115SharePage {
  files: ShareFile[] = [];
  total: number = 0;
  userId: string = '';
  title: string = '';
  shareState: number = 0;
}

// ---------------------------------------------------------------------------
// 115 网盘实现
// ---------------------------------------------------------------------------

export class Pan115Api implements NetdiskApi, PersonalDriveApi {
  /** 客户端 UA（版本号由 appversion 接口刷新；版本过低会被 50029 拒发直链） */
  private static clientUa: string = Pan115Constants.clientUa(Pan115Constants.CLIENT_UA_VERSION_FALLBACK);
  /** 版本号进程内只拉一次 */
  private static clientVersionFetched: boolean = false;
  /** 个人盘列表拿到的 pickcode（fid → pc），取链必需；列表加载时填充 */
  private static pickCodes: Map<string, string> = new Map<string, string>();
  /** 个人盘文件/目录的父目录 ID（fid → pid/cid），删除接口需要 */
  private static parentIds: Map<string, string> = new Map<string, string>();
  /** 个人盘文件名缓存（fid → 名称），取链失败兜底/补全 */
  private static personalNames: Map<string, string> = new Map<string, string>();
  /** 上述缓存所属的 115 账号（切换账号时清空，避免串用旧 fid 的 pickcode / 父目录） */
  private static cacheUid: string = '';

  // ---------- 平台元信息 ----------

  platform(): SharePlatform {
    return SharePlatform.PAN115;
  }

  loginUrl(): string {
    return Pan115Constants.WEB_LOGIN_URL;
  }

  cookieDomain(): string {
    return Pan115Constants.COOKIE_DOMAIN;
  }

  // ---------- 登录态 ----------

  /** 校验登录态：GET /user/info?ct=json（失效时 errno=990001） */
  async checkLogin(cookie: string): Promise<boolean> {
    if (cookie.trim().length === 0) {
      return false;
    }
    try {
      const text: string = await this.getText(
        Pan115Constants.USER_INFO_URL, cookie, Pan115Constants.REFERER);
      const envelope: Pan115UserInfoEnvelope = JSON.parse(text) as Pan115UserInfoEnvelope;
      this.checkState(envelope, '获取 115 用户信息失败');
      // 已登录时 state=true、data 是脱敏手机号；校验逻辑与 Android fetchNickname 一致
      const data: string | undefined = envelope.data;
      return true;
    } catch (err) {
      const e = err as Error;
      Log.warn(`115 登录态校验失败：${e.message}`);
      return false;
    }
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  /** 网盘空间：GET /files/index_info?count_space_nums=1（data.space_info.all_total / all_use） */
  async getQuota(cookie: string): Promise<DriveQuota | null> {
    if (cookie.trim().length === 0) {
      return null;
    }
    try {
      const text: string = await this.getText(
        Pan115Constants.INDEX_INFO_URL, cookie, Pan115Constants.REFERER);
      const envelope: Pan115QuotaEnvelope = JSON.parse(text) as Pan115QuotaEnvelope;
      this.checkState(envelope, '获取 115 空间信息失败');
      const data: Pan115QuotaData | undefined = envelope.data;
      if (data === undefined || data === null) {
        return null;
      }
      const space: Pan115QuotaInfo | undefined = data.space_info;
      if (space === undefined || space === null) {
        return null;
      }
      const total: number = space.all_total === undefined || space.all_total === null
        ? 0 : numOr(space.all_total.size, 0);
      const used: number = space.all_use === undefined || space.all_use === null
        ? 0 : numOr(space.all_use.size, 0);
      return new DriveQuota(used, total);
    } catch (err) {
      return null;
    }
  }

  /**
   * 列个人盘目录：GET /files?aid=1&cid=&o=user_ptime&asc=0&offset=&show_dir=1&limit=100...
   * 目录项没有 fid（自身 ID 在 cid），文件项 fid 是自身 ID、cid 是父目录；
   * 同时缓存 pc（pickcode，取直链必需）与父目录 ID（删除必需）。
   */
  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 115 网盘');
    }
    this.prepareCache(cookie);
    const cid: string = dirId.trim().length > 0 ? dirId.trim() : Pan115Constants.ROOT_CID;
    const all: ShareFile[] = [];
    const seen: Map<string, boolean> = new Map<string, boolean>();
    let offset: number = 0;
    for (let pages: number = 0; pages < 50; pages++) {
      const url: string = `${Pan115Constants.FILES_URL}` +
        `?aid=${Pan115Constants.AID_PERSONAL}` +
        `&cid=${encodeURIComponent(cid)}` +
        `&o=user_ptime&asc=0&offset=${offset}&show_dir=1` +
        `&limit=${Pan115Constants.PAGE_LIMIT}` +
        `&snap=0&natsort=1&record_open_time=1&count_folders=1&format=json`;
      const text: string = await this.getText(url, cookie, Pan115Constants.REFERER);
      let envelope: Pan115PersonalListEnvelope;
      try {
        envelope = JSON.parse(text) as Pan115PersonalListEnvelope;
      } catch (err) {
        throw new Error('115 个人盘目录响应无法解析，接口结构可能已变更');
      }
      this.checkState(envelope, '获取 115 个人盘文件列表失败');
      const items: Pan115PersonalItem[] | undefined = envelope.data;
      if (items === undefined || items === null || items.length === 0) {
        break;
      }
      for (let i: number = 0; i < items.length; i++) {
        const item: Pan115PersonalItem = items[i];
        if (item === undefined || item === null) {
          continue;
        }
        const fidRaw: string = strOr(item.fid, '');
        const isDir: boolean = fidRaw.length === 0;
        const id: string = isDir ? strOr(item.cid, '') : fidRaw;
        if (id.length === 0 || seen.has(id)) {
          continue;
        }
        seen.set(id, true);
        const name: string = strOr(item.n, '');
        const file: ShareFile = ShareFile.of(id, name, isDir, isDir ? 0 : numOr(item.s, 0));
        file.updatedAt = parseTimeMs(item.t);
        all.push(file);
        const parent: string = isDir ? strOr(item.pid, '') : strOr(item.cid, '');
        Pan115Api.parentIds.set(id, parent.length > 0 ? parent : cid);
        const pickCode: string = strOr(item.pc, '');
        if (pickCode.length > 0) {
          Pan115Api.pickCodes.set(id, pickCode);
        }
        if (name.length > 0) {
          Pan115Api.personalNames.set(id, name);
        }
      }
      offset += items.length;
      const total: number = numOr(envelope.count, 0);
      if (items.length < Pan115Constants.PAGE_LIMIT || (total > 0 && all.length >= total)) {
        break;
      }
    }
    return all;
  }

  /**
   * 个人盘直链：优先电脑端加密接口（大文件只有它能取），失败回退网页端 /files/download。
   * 需要列表阶段缓存的 pickcode（pc）；文件太大时网页端会报 50028。
   */
  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 115 网盘');
    }
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('115 下载参数不完整：缺少文件 ID');
    }
    const pickCode: string = Pan115Api.pickCodes.get(fileId) ?? '';
    if (pickCode.length === 0) {
      throw new Error('115 缺少文件 pickcode，请刷新当前目录后重试');
    }
    await this.ensureClientUa();
    const cachedName: string = Pan115Api.personalNames.get(fileId) ?? '';
    try {
      const entry: DownloadEntry = await this.appDownloadUrl(pickCode, cookie);
      if (cachedName.length > 0 && (entry.name.length === 0 || entry.name === pickCode)) {
        entry.name = cachedName;
      }
      return entry;
    } catch (err) {
      const e = err as Error;
      Log.warn(`115 个人盘电脑端取链失败，回退网页端接口：${e.message}`);
    }
    return await this.webPersonalDownloadUrl(pickCode, fileId, cookie, cachedName);
  }

  /** 新建文件夹：POST /files/add（表单 pid + cname） */
  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 115 网盘');
    }
    const folderName: string = name.trim();
    if (folderName.length === 0) {
      throw new Error('文件夹名称不能为空');
    }
    const pid: string = parentId.trim().length > 0 ? parentId.trim() : Pan115Constants.ROOT_CID;
    const body: string = `${this.formField('pid', pid)}&${this.formField('cname', folderName)}`;
    const envelope: Pan115State = await this.postFormPersonal(
      Pan115Constants.FILE_ADD_URL, cookie, body);
    this.checkState(envelope, '创建 115 文件夹失败');
  }

  /** 重命名：POST /files/batch_rename（fid + file_name + files_new_name[fid]） */
  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 115 网盘');
    }
    const fileId: string = fid.trim();
    const name: string = newName.trim();
    if (fileId.length === 0) {
      throw new Error('115 重命名参数不完整：缺少文件 ID');
    }
    if (name.length === 0) {
      throw new Error('新名称不能为空');
    }
    const body: string = `${this.formField('fid', fileId)}` +
      `&${this.formField('file_name', name)}` +
      `&${this.formField(`files_new_name[${fileId}]`, name)}`;
    const envelope: Pan115State = await this.postFormPersonal(
      Pan115Constants.FILE_RENAME_URL, cookie, body);
    this.checkState(envelope, '重命名 115 文件失败');
  }

  /** 删除（移入回收站）：POST /rb/delete；errno=800007 需要再确认一次，带 ignore_warn=1 */
  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录 115 网盘');
    }
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('115 删除参数不完整：缺少文件 ID');
    }
    const parent: string = Pan115Api.parentIds.get(fileId) ?? '';
    if (parent.length === 0) {
      throw new Error('115 缺少文件父目录信息，请刷新当前目录后重试');
    }
    const body: string = `${this.formField('pid', parent)}` +
      `&${this.formField('fid[0]', fileId)}&ignore_warn=1`;
    let envelope: Pan115State = await this.postFormPersonal(
      Pan115Constants.FILE_DELETE_URL, cookie, body);
    if (this.errnoOf(envelope) === Pan115Constants.ERRNO_NEED_CONFIRM) {
      envelope = await this.postFormPersonal(Pan115Constants.FILE_DELETE_URL, cookie, body);
    }
    this.checkState(envelope, '删除 115 文件失败');
  }

  // ---------- 个人盘内部工具 ----------

  /** 缓存按 115 UID 隔离：换号后清空 pickcode / 父目录 / 名称缓存 */
  private prepareCache(cookie: string): void {
    const uid: string = Pan115Constants.extractUserId(cookie);
    if (uid !== Pan115Api.cacheUid) {
      Pan115Api.cacheUid = uid;
      Pan115Api.pickCodes.clear();
      Pan115Api.parentIds.clear();
      Pan115Api.personalNames.clear();
    }
  }

  /** 网页端个人盘直链兜底：GET /files/download?pickcode=（会下发 CDN Cookie） */
  private async webPersonalDownloadUrl(pickCode: string, fileId: string, cookie: string,
    cachedName: string): Promise<DownloadEntry> {
    const url: string = `${Pan115Constants.FILE_DOWNLOAD_URL}?pickcode=${encodeURIComponent(pickCode)}`;
    const headers: Record<string, string> = this.baseHeaders(
      cookie, Pan115Constants.DOWNLOAD_REFERER, Pan115Api.clientUa);
    const res: HttpResponse = await this.sendOnce(HttpRequest.get(url, headers), '个人盘直链');
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error(`115 返回空响应（HTTP ${res.status}）`);
    }
    let envelope: Pan115PersonalWebEnvelope;
    try {
      envelope = JSON.parse(text) as Pan115PersonalWebEnvelope;
    } catch (err) {
      throw new Error(`115 个人盘直链响应无法解析（HTTP ${res.status}）`);
    }
    this.checkState(envelope, '获取 115 个人盘下载直链失败');
    const data: Pan115PersonalWebData | undefined = envelope.data;
    if (data === undefined || data === null) {
      throw new Error('115 未返回个人盘下载直链');
    }
    const fileUrl: string = strOr(data.file_url, '');
    if (fileUrl.length === 0) {
      throw new Error('115 未返回有效下载直链，文件可能超出网页端大小限制');
    }
    const entry: DownloadEntry = new DownloadEntry();
    const fetchedName: string = strOr(data.file_name, '');
    entry.name = fetchedName.length > 0 ? fetchedName : (cachedName.length > 0 ? cachedName : fileId);
    entry.url = fileUrl;
    entry.size = readNumber(data.file_size, -1);
    const cdnCookie: string = Pan115Api.downloadCookie(res.headers);
    entry.headers = this.downloadHeaders(cookie, cdnCookie);
    return entry;
  }

  /** 个人盘表单 POST：application/x-www-form-urlencoded + 桌面 UA + X-Requested-With + Cookie */
  private async postFormPersonal(url: string, cookie: string, body: string): Promise<Pan115State> {
    const headers: Record<string, string> = this.baseHeaders(
      cookie, Pan115Constants.REFERER, Pan115Constants.WEB_UA);
    headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=utf-8';
    const res: HttpResponse = await this.sendOnce(HttpRequest.post(url, body, headers), '个人盘操作');
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error(`115 返回空响应（HTTP ${res.status}）`);
    }
    try {
      return JSON.parse(text) as Pan115State;
    } catch (err) {
      throw new Error(`115 个人盘响应无法解析（HTTP ${res.status}）`);
    }
  }

  /** 表单字段编码（key/value 都走 URL 编码，对齐 URLEncoder + x-www-form-urlencoded） */
  private formField(key: string, value: string): string {
    return `${encodeURIComponent(key)}=${encodeURIComponent(value)}`;
  }

  private errnoOf(envelope: Pan115State): number {
    return numOr(envelope.errno, numOr(envelope.errNo, 0));
  }

  // ---------- 分享解析 ----------

  /**
   * 打开分享：先探一次分享根目录（cid=0）。
   * 这一步同时完成三件事：校验提取码（4100012 / 4100008 转成中文提示）、
   * 拿分享标题、拿分享者 UID（取直链必需）。未登录也能列目录（匿名允许）。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const code: string = shareId.trim();
    if (code.length === 0) {
      throw new Error('缺少 115 分享码（share_code），无法解析该分享');
    }
    const receiveCode: string = pwd.trim();
    const page: Pan115SharePage = await this.fetchSharePage(
      code, receiveCode, Pan115Constants.ROOT_CID, cookie, 0, Pan115Constants.SHARE_PAGE_LIMIT);

    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.PAN115;
    detail.shareId = code;
    // 分享者 UID 只能随 pwdId 带走，见 Pan115ShareToken
    detail.pwdId = Pan115ShareToken.encode(receiveCode, page.userId);
    detail.title = page.title.length > 0 ? page.title : code;
    detail.files = page.files;
    return detail;
  }

  /**
   * 列目录：分享里的目录 ID 就是 cid（文件夹项没有 fid），根目录固定 "0"。
   * 115 的 offset 是索引分页：空页 / 不足一页 / 已取满 count 都说明到底了。
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const code: string = shareId.trim();
    if (code.length === 0) {
      throw new Error('缺少 115 分享码（share_code），无法列出目录');
    }
    const session: Pan115ShareToken = Pan115ShareToken.decode(pwdId);
    const cid: string = dirId.trim().length === 0 ? Pan115Constants.ROOT_CID : dirId.trim();
    const all: ShareFile[] = [];
    let offset: number = 0;
    for (let pages: number = 0; pages < 50; pages++) {
      const page: Pan115SharePage = await this.fetchSharePage(
        code, session.receiveCode, cid, cookie, offset, Pan115Constants.SHARE_PAGE_LIMIT);
      for (let i: number = 0; i < page.files.length; i++) {
        all.push(page.files[i]);
      }
      offset += page.files.length;
      const isEmpty: boolean = page.files.length === 0;
      const shortPage: boolean = page.files.length < Pan115Constants.SHARE_PAGE_LIMIT;
      const reachedTotal: boolean = page.total > 0 && all.length >= page.total;
      if (isEmpty || shortPage || reachedTotal) {
        break;
      }
    }
    return all;
  }

  /**
   * 分享直链：`GET /share/downurl`（user_id 必须是分享者 UID）。
   * 必须用客户端 UA，否则被 50029 拒发直链。
   * 响应若只给了 pickcode（没有 file_url）则退到电脑端加密接口兜底；
   * 「大文件转存后用电脑端接口取链」的那条链路需要转存/清理，按要求未移植（见汇报）。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const code: string = shareId.trim();
    const fileId: string = fid.trim();
    if (code.length === 0) {
      throw new Error('缺少 115 分享码（share_code），无法获取下载地址');
    }
    if (fileId.length === 0) {
      throw new Error('缺少文件 id，无法获取 115 下载地址');
    }
    const session: Pan115ShareToken = Pan115ShareToken.decode(pwdId);
    if (session.userId.length === 0) {
      throw new Error('缺少分享者 ID，请重新解析该 115 分享后再下载');
    }
    await this.ensureClientUa();

    let url: string = `${Pan115Constants.SHARE_DOWNLOAD_URL}?dl=1` +
      `&user_id=${encodeURIComponent(session.userId)}` +
      `&share_code=${encodeURIComponent(code)}` +
      `&file_id=${encodeURIComponent(fileId)}`;
    if (session.receiveCode.length > 0) {
      url += `&receive_code=${encodeURIComponent(session.receiveCode)}`;
    }
    const headers: Record<string, string> = this.baseHeaders(
      cookie, Pan115Constants.shareReferer(code, session.receiveCode), Pan115Api.clientUa);
    const res: HttpResponse = await this.sendOnce(HttpRequest.get(url, headers), '分享直链');
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error('115 返回空响应，请稍后重试');
    }
    let envelope: Pan115DownEnvelope;
    try {
      envelope = JSON.parse(text) as Pan115DownEnvelope;
    } catch (err) {
      throw new Error(`115 分享直链响应无法解析（HTTP ${res.status}）`);
    }
    this.checkState(envelope, '获取 115 下载直链失败');
    const data: Pan115DownData | undefined = envelope.data;
    if (data === undefined || data === null) {
      throw new Error('115 未返回下载直链，该文件可能需要在登录后转存再取链');
    }
    let fileUrl: string = strOr(data.file_url_302, '');
    if (fileUrl.length === 0) {
      fileUrl = strOr(data.file_url, '');
    }
    if (fileUrl.length === 0) {
      const nested: Pan115UrlObject | undefined = data.url;
      if (nested !== undefined && nested !== null) {
        fileUrl = strOr(nested.url, '');
      }
    }
    let name: string = strOr(data.fn, '');
    if (name.length === 0) {
      name = strOr(data.file_name, '');
    }
    let size: number = readNumber(data.fs, -1);
    if (size < 0) {
      size = readNumber(data.file_size, -1);
    }
    const pickCode: string = strOr(data.pc, '').length > 0 ? strOr(data.pc, '') : strOr(data.pick_code, '');
    if (fileUrl.length === 0) {
      if (pickCode.length === 0) {
        throw new Error('115 未返回下载直链，该文件可能需要登录后转存再取链');
      }
      const fallback: DownloadEntry = await this.appDownloadUrl(pickCode, cookie);
      if (name.length > 0) {
        fallback.name = name;
      }
      if (size > 0) {
        fallback.size = size;
      }
      return fallback;
    }

    const entry: DownloadEntry = new DownloadEntry();
    entry.name = name.length > 0 ? name : fileId;
    entry.url = fileUrl;
    entry.size = size;
    const cdnCookie: string = Pan115Api.downloadCookie(res.headers);
    entry.headers = this.downloadHeaders(cookie, cdnCookie);
    return entry;
  }

  // ---------- 电脑端加密接口（Pan115Crypto 的唯一调用点） ----------

  /**
   * `POST https://proapi.115.com/app/chrome/downurl?t=<unix秒>`。
   * 请求体 `data=<Pan115Crypto.encode({"pickcode":…}, key)>`，响应 `data` 是被同一个 key 加密回来的
   * JSON（pickcode → {file_name, file_size, url.url, pick_code}）。
   */
  private async appDownloadUrl(pickCode: string, cookie: string): Promise<DownloadEntry> {
    await this.ensureClientUa();
    const key: Uint8Array = Pan115Crypto.newKey();
    const payload: Pan115PickCodePayload = new Pan115PickCodePayload();
    payload.pickcode = pickCode;
    const body: string = `data=${encodeURIComponent(Pan115Crypto.encode(JSON.stringify(payload), key))}`;
    const url: string = `${Pan115Constants.APP_DOWNLOAD_URL}?t=${Math.floor(Date.now() / 1000)}`;
    const headers: Record<string, string> = this.baseHeaders(
      cookie, Pan115Constants.DOWNLOAD_REFERER, Pan115Api.clientUa);
    headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=utf-8';
    const res: HttpResponse = await this.sendOnce(
      HttpRequest.post(url, body, headers), '电脑端直链');
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error('115 电脑端接口返回空响应，请稍后重试');
    }
    let envelope: Pan115StringEnvelope;
    try {
      envelope = JSON.parse(text) as Pan115StringEnvelope;
    } catch (err) {
      throw new Error(`115 电脑端接口响应无法解析（HTTP ${res.status}）`);
    }
    this.checkState(envelope, '获取 115 电脑端下载直链失败');
    const encrypted: string = strOr(envelope.data, '');
    if (encrypted.length === 0) {
      throw new Error('115 电脑端接口未返回加密数据');
    }
    let decoded: string = '';
    try {
      decoded = Pan115Crypto.decode(encrypted, key);
    } catch (err) {
      const e = err as Error;
      throw new Error(`115 电脑端直链解密失败：${e.message}`);
    }
    const inner: string = firstJsonObjectValue(decoded);
    if (inner.length === 0) {
      throw new Error('115 电脑端直链响应结构异常');
    }
    let info: Pan115AppFileInfo;
    try {
      info = JSON.parse(inner) as Pan115AppFileInfo;
    } catch (err) {
      throw new Error('115 电脑端直链响应结构异常');
    }
    const nested: Pan115UrlObject | undefined = info.url;
    const fileUrl: string = nested === undefined || nested === null ? '' : strOr(nested.url, '');
    if (fileUrl.length === 0) {
      throw new Error('115 电脑端接口未返回可用直链，请稍后重试');
    }
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = strOr(info.file_name, pickCode);
    entry.url = fileUrl;
    entry.size = readNumber(info.file_size, -1);
    const cdnCookie: string = Pan115Api.downloadCookie(res.headers);
    entry.headers = this.downloadHeaders(cookie, cdnCookie);
    return entry;
  }

  // ---------- 分享列目录 ----------

  /** `GET /share/snap?share_code=&receive_code=&cid=&offset=&limit=` */
  private async fetchSharePage(shareCode: string, receiveCode: string, cid: string, cookie: string,
    offset: number, limit: number): Promise<Pan115SharePage> {
    const url: string = `${Pan115Constants.SHARE_SNAP_URL}` +
      `?share_code=${encodeURIComponent(shareCode)}` +
      `&receive_code=${encodeURIComponent(receiveCode)}` +
      `&offset=${offset}&limit=${limit}&asc=0` +
      `&cid=${encodeURIComponent(cid.length === 0 ? Pan115Constants.ROOT_CID : cid)}&format=json`;
    const text: string = await this.getText(
      url, cookie, Pan115Constants.shareReferer(shareCode, receiveCode));
    let envelope: Pan115SnapEnvelope;
    try {
      envelope = JSON.parse(text) as Pan115SnapEnvelope;
    } catch (err) {
      throw new Error('115 分享目录响应无法解析，接口结构可能已变更');
    }
    this.checkState(envelope, '获取 115 分享文件列表失败');
    const page: Pan115SharePage = new Pan115SharePage();
    const data: Pan115SnapData | undefined = envelope.data;
    if (data === undefined || data === null) {
      return page;
    }
    page.files = this.parseShareFiles(data.list);
    page.total = numOr(data.count, 0);
    const userInfo: Pan115UserInfo | undefined = data.userinfo;
    page.userId = userInfo === undefined || userInfo === null ? '' : strOr(userInfo.user_id, '');
    const shareInfo: Pan115ShareInfo | undefined = data.shareinfo;
    page.title = shareInfo === undefined || shareInfo === null ? '' : strOr(shareInfo.share_title, '');
    const stateInShare: number = shareInfo === undefined || shareInfo === null
      ? 0 : numOr(shareInfo.share_state, 0);
    page.shareState = numOr(data.share_state, stateInShare);
    return page;
  }

  /** 分享列表解析：`fc == 0` 为目录，目录 ID 取 `cid`、文件 ID 取 `fid` */
  private parseShareFiles(items: Pan115SnapItem[] | undefined): ShareFile[] {
    const out: ShareFile[] = [];
    if (items === undefined || items === null) {
      return out;
    }
    for (let i: number = 0; i < items.length; i++) {
      const item: Pan115SnapItem = items[i];
      if (item === undefined || item === null) {
        continue;
      }
      const fid: string = strOr(item.fid, '');
      const fc: number = numOr(item.fc, fid.length === 0 ? 0 : 1);
      const isDir: boolean = fc === 0;
      const id: string = isDir ? strOr(item.cid, '') : fid;
      if (id.length === 0) {
        continue;
      }
      const file: ShareFile = new ShareFile();
      file.fid = id;
      file.name = strOr(item.n, '');
      file.isDir = isDir;
      file.size = isDir ? 0 : numOr(item.s, 0);
      file.updatedAt = parseTimeMs(item.t);
      out.push(file);
    }
    return out;
  }

  // ---------- 请求层 ----------

  /** 公共请求头：桌面 UA + X-Requested-With + 对应页面 Referer + Cookie */
  private baseHeaders(cookie: string, referer: string, userAgent: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = userAgent;
    headers['Accept'] = 'application/json, text/plain, */*';
    headers['X-Requested-With'] = Pan115Constants.X_REQUESTED_WITH;
    headers['Referer'] = referer;
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie;
    }
    return headers;
  }

  /** 直链下载头：Cookie（登录 + CDN 令牌）+ 客户端 UA + Referer，缺一个就 403/降速 */
  private downloadHeaders(cookie: string, cdnCookie: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = Pan115Api.clientUa;
    headers['Referer'] = Pan115Constants.DOWNLOAD_REFERER;
    const merged: string = Pan115Constants.mergeCookies(cookie.trim(), cdnCookie);
    if (merged.length > 0) {
      headers['Cookie'] = merged;
    }
    return headers;
  }

  private async getText(url: string, cookie: string, referer: string): Promise<string> {
    const headers: Record<string, string> = this.baseHeaders(cookie, referer, Pan115Constants.WEB_UA);
    const res: HttpResponse = await this.sendOnce(HttpRequest.get(url, headers), '接口请求');
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error(`115 返回空响应（HTTP ${res.status}）`);
    }
    return text;
  }

  private async sendOnce(request: HttpRequest, what: string): Promise<HttpResponse> {
    try {
      return await HttpClient.send(request);
    } catch (err) {
      const e = err as Error;
      Log.warn(`115 请求失败（${what}）：${e.message}`);
      throw new Error(`115 请求失败（${what}）：${e.message}`);
    }
  }

  /**
   * 成功判定：`state == true`；失败按抓包错误码给中文提示（文档 §7），
   * 业务码兜不住时用服务端原文，最后才是调用方的兜底文案。
   */
  private checkState(envelope: Pan115State, fallback: string): void {
    if (envelope.state === true) {
      return;
    }
    const errno: number = numOr(envelope.errno, numOr(envelope.errNo, 0));
    const raw: string = strOr(envelope.error, '').length > 0
      ? strOr(envelope.error, '') : strOr(envelope.msg, '');
    let message: string = '';
    if (errno === Pan115Constants.ERRNO_LOGIN_TIMEOUT) {
      message = '115 登录已失效，请重新登录';
    } else if (errno === Pan115Constants.ERRNO_NEED_CODE) {
      message = '该 115 分享需要访问码，请先输入访问码';
    } else if (errno === Pan115Constants.ERRNO_WRONG_CODE) {
      message = '115 分享访问码错误，请重新输入';
    } else if (errno === Pan115Constants.ERRNO_SHARE_GONE) {
      message = '115 分享不存在或已被删除';
    } else if (errno === Pan115Constants.ERRNO_EMPTY_FOLDER) {
      message = '115 不允许分享空文件夹';
    } else if (errno === Pan115Constants.ERRNO_BUSY) {
      message = '115 上一次操作尚未完成，请稍后重试';
    } else if (errno === Pan115Constants.ERRNO_WEB_SIZE_LIMIT) {
      message = '115 网页端不允许下载该大小的文件，请使用 115 官方客户端';
    } else if (errno === Pan115Constants.ERRNO_CLIENT_TOO_OLD) {
      message = '115 判定客户端版本过低，请稍后重试或升级 115 客户端';
    } else {
      message = raw.length > 0 ? raw : fallback;
    }
    const suffix: string = errno !== 0 && message.indexOf(`${errno}`) < 0 ? `（errno=${errno}）` : '';
    throw new Error(`${message}${suffix}`);
  }

  /** 从 Set-Cookie 里取直链需要的 CDN Cookie（优先 path 绑定那条） */
  private static downloadCookie(headers: Record<string, string>): string {
    const raw: string | undefined = headers['set-cookie'];
    if (raw === undefined || raw === null || raw.length === 0) {
      return '';
    }
    let list: string[] = [];
    if (raw.startsWith('[')) {
      try {
        list = JSON.parse(raw) as string[];
      } catch (err) {
        list = [];
      }
    } else {
      list = [raw];
    }
    let fallback: string = '';
    const pathRe: RegExp = new RegExp('[;\\s]path=([^;]+)', 'i');
    for (let i: number = 0; i < list.length; i++) {
      const line: string = list[i];
      const semi: number = line.indexOf(';');
      const pair: string = (semi >= 0 ? line.substring(0, semi) : line).trim();
      const eq: number = pair.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = pair.substring(0, eq).trim();
      const lower: string = name.toLowerCase();
      if (lower === 'expires' || lower === 'path' || lower === 'domain') {
        continue;
      }
      if (fallback.length === 0) {
        fallback = pair;
      }
      const match: RegExpExecArray | null = pathRe.exec(line);
      if (match !== null) {
        const path: string = match[1].trim();
        if (path.length > 0 && path !== '/') {
          return pair;
        }
      }
    }
    return fallback;
  }

  // ---------- 客户端版本 ----------

  /**
   * 刷新客户端版本号（进程内只拉一次）。
   * 115 会按 UA 判定「网页端 / 客户端」，版本过低直接 50029；拉不到就保留兜底值。
   */
  private async ensureClientUa(): Promise<void> {
    if (Pan115Api.clientVersionFetched) {
      return;
    }
    Pan115Api.clientVersionFetched = true;
    try {
      const text: string = await this.getText(
        Pan115Constants.APP_VERSION_URL, '', Pan115Constants.REFERER);
      let envelope: Pan115VersionEnvelope;
      try {
        envelope = JSON.parse(text) as Pan115VersionEnvelope;
      } catch (err) {
        return;
      }
      const data: Pan115VersionData | undefined = envelope.data;
      if (data === undefined || data === null) {
        return;
      }
      const win: Pan115WinVersion | undefined = data.win;
      if (win === undefined || win === null) {
        return;
      }
      const version: string = strOr(win.version_code, '').trim();
      if (!Pan115Api.isPlausibleVersion(version)) {
        return;
      }
      Pan115Api.clientUa = Pan115Constants.clientUa(version);
    } catch (err) {
      const e = err as Error;
      Log.warn(`115 客户端版本获取失败，沿用兜底 UA：${e.message}`);
    }
  }

  /** 形如 36.0.1 / 36.0.10；过滤接口异常时的空值或垃圾串 */
  private static isPlausibleVersion(version: string): boolean {
    if (version.length === 0 || version.length > 16) {
      return false;
    }
    const first: number = version.charCodeAt(0);
    if (first < 0x30 || first > 0x39) {
      return false;
    }
    for (let i: number = 0; i < version.length; i++) {
      const code: number = version.charCodeAt(i);
      const isDigit: boolean = code >= 0x30 && code <= 0x39;
      if (!isDigit && code !== 0x2E) {
        return false;
      }
    }
    return true;
  }
}
