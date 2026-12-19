/*
 * YunX (云析) 鸿蒙版 - 迅雷网盘
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 逐条对齐 Android 端（只保留分享解析主链路）：
 * - data/network/XunleiConstants.kt      → XunleiConstants
 * - data/network/XunleiKouling.kt        → XunleiKouling（口令判定 / 拼 jump URL / 解 location）
 * - data/network/XunleiDeviceFingerprint.kt → XunleiDeviceFingerprint（deviceId / devicesign）
 * - data/network/XunleiApi.kt            → XunleiApi 的 pan 请求层 + captcha/init
 * - data/repository/XunleiResolveRepository.kt → resolveShare / listDir / getDownloadUrl
 *
 * 协议要点（与原实现一致，改动前先看原注释）：
 * - pan 请求只认 Bearer + X-Device-Id + X-Client-Version + X-Captcha-Token，没有 x-signature；
 * - 游客（无 access_token）列目录必须**不带** Authorization：迅雷分享接口允许匿名，
 *   而带上失效的 `Bearer ` 会被判成 unauthenticated（Android 侧 Agent.md §3.19）；
 * - 直链只能通过「转存到自己的网盘 → 取文件详情 links.application/octet-stream.url」取得，
 *   所以取直链要求登录；转存后的临时文件在拿到直链后尽力删除（直链自带签名，删除不影响下载）；
 * - 直链下载必须用官方 app UA，浏览器 UA 会被 CDN 降级（Android ResolveViewModel 的下载头）。
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { Log } from '../common/Log';
import { SettingsStore } from '../common/SettingsStore';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

// ---------------------------------------------------------------------------
// 小工具（JSON 字段可能缺失，统一走这三个函数，避免 any／undefined 判断散落各处）
// ---------------------------------------------------------------------------

function strOr(value: string | undefined, fallback: string): string {
  return value === undefined || value === null ? fallback : value;
}

function numOr(value: number | undefined, fallback: number): number {
  return value === undefined || value === null ? fallback : value;
}

/** 平台时间串（ISO / 'yyyy-MM-dd HH:mm:ss'）→ 毫秒；解析失败返回 0 */
function parseTimeMs(value: string | undefined): number {
  const text: string = strOr(value, '').trim();
  if (text.length === 0) {
    return 0;
  }
  const ms: number = Date.parse(text);
  return isNaN(ms) ? 0 : ms;
}

/** UTF-8 编码（不依赖 util.TextEncoder，签名/摘要输入全部走这里） */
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

/** UTF-8 解码（JWT payload / 接口文本） */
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

const HEX_CHARS: string = '0123456789abcdef';

/** 摘要（MD5 / SHA1）——迅雷 devicesign 与 captcha_sign 都依赖它 */
class Digest {
  static md5Hex(text: string): string {
    return Digest.hexOf(Digest.digest('MD5', text));
  }

  static sha1Hex(text: string): string {
    return Digest.hexOf(Digest.digest('SHA1', text));
  }

  private static digest(algorithm: string, text: string): Uint8Array {
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd(algorithm);
      const input: cryptoFramework.DataBlob = { data: utf8Encode(text) };
      md.updateSync(input);
      const out: cryptoFramework.DataBlob = md.digestSync();
      return out.data;
    } catch (err) {
      const e = err as Error;
      throw new Error(`本机无法计算 ${algorithm} 摘要（${e.message}），迅雷签名不可用`);
    }
  }

  private static hexOf(bytes: Uint8Array): string {
    let out: string = '';
    for (let i: number = 0; i < bytes.length; i++) {
      out += HEX_CHARS.charAt((bytes[i] >> 4) & 0xF);
      out += HEX_CHARS.charAt(bytes[i] & 0xF);
    }
    return out;
  }
}

/** 随机字节（设备指纹 / 无 crypto 时退化为伪随机） */
class RandomSource {
  static bytes(length: number): Uint8Array {
    try {
      const random: cryptoFramework.Random = cryptoFramework.createRandom();
      return random.generateRandomSync(length).data;
    } catch (err) {
      const out: Uint8Array = new Uint8Array(length);
      for (let i: number = 0; i < length; i++) {
        out[i] = Math.floor(Math.random() * 256) % 256;
      }
      return out;
    }
  }

  /** len 位小写十六进制串 */
  static hex(length: number): string {
    const bytes: Uint8Array = RandomSource.bytes(Math.ceil(length / 2));
    let out: string = '';
    for (let i: number = 0; i < bytes.length; i++) {
      out += HEX_CHARS.charAt((bytes[i] >> 4) & 0xF);
      out += HEX_CHARS.charAt(bytes[i] & 0xF);
    }
    return out.substring(0, length);
  }
}

// ---------------------------------------------------------------------------
// 常量（对齐 XunleiConstants.kt）
// ---------------------------------------------------------------------------

export class XunleiConstants {
  /** 登录 / 验证码 / Token 主机 */
  static readonly AUTH_BASE: string = 'https://xluser-ssl.xunlei.com';
  /** 文件 / 分享 / 下载主机 */
  static readonly PAN_BASE: string = 'https://api-pan.xunlei.com';

  /** Web 端公开凭据 */
  static readonly CLIENT_ID: string = 'Xp6pAdwyJv9sQuoN';
  static readonly CLIENT_SECRET: string = 'standard_a@api#';
  /** App 端凭据（captcha/init 用） */
  static readonly APP_CLIENT_ID: string = 'Xp6vsxz_7IYVw2BB';
  static readonly APP_CLIENT_SECRET: string = 'Xp6vsy4tN9toTVdMSpomVdXpRmES';

  /** Android 端身份（captcha_sign 计算用） */
  static readonly APP_CLIENT_VERSION: string = '8.31.0.9726';
  static readonly APP_PACKAGE_NAME: string = 'com.xunlei.downloadprovider';

  /** Android 端 captcha 盐（10 个，alist 源码确认，顺序不可改） */
  static readonly CAPTCHA_SALTS: string[] = [
    '9uJNVj/wLmdwKrJaVj/omlQ',
    'Oz64Lp0GigmChHMf/6TNfxx7O9PyopcczMsnf',
    'Eb+L7Ce+Ej48u',
    'jKY0',
    'ASr0zCl6v8W4aidjPK5KHd1Lq3t+vBFf41dqv5+fnOd',
    'wQlozdg6r1qxh0eRmt3QgNXOvSZO6q/GXK',
    'gmirk+ciAvIgA/cxUUCema47jr/YToixTT+Q6O',
    '5IiCoM9B1/788ntB',
    'P07JH0h6qoM6TSUAK2aL9T5s2QBVeY9JWvalf',
    '+oK0AN'
  ];

  // ---------- 网页通道 captcha（与 App 通道不是一套！） ----------
  //
  // 网页版（pan.xunlei.com）登录拿到的 access_token 只能配网页 client_id + 网页签名用，
  // 用 App 通道的 10 盐签名去 captcha/init 会拿到降级 token，pan 接口直接回 captcha_invalid。
  // 实测报错「接口错误 验证码无效」就是这条路径。
  //
  // 与 App 通道的差异：网页是 9 盐、raw 里放 host 而不是 package_name、
  // client_version 随网页 bundle 更新（这里是 1.93.10）。

  /** 网页版 OAuth client_id（抓包自 pan.xunlei.com，与 App 的 Xp6vsxz_7IYVw2BB 不同） */
  static readonly WEB_CLIENT_ID: string = 'Xqp0kJBXWhwaTpB6';
  /**
   * ★ 不要跟着网页版本号乱升：`captcha_sign` 的盐链与这个版本号**成对**绑定。
   * 实测（直连 captcha/init）：1.93.10 → 200 拿到 captcha_token；改成网页当前的 1.93.50
   * → 400 `invalid captcha_sign`。要升级必须同时重新逆出那一版的新盐链。
   */
  static readonly WEB_CLIENT_VERSION: string = '1.93.10';
  static readonly WEB_PACKAGE_NAME: string = 'pan.xunlei.com';
  static readonly WEB_SIGN_HOST: string = 'pan.xunlei.com';

  /** 网页版 captcha 盐（9 个，顺序敏感，来自网页 public-key 链） */
  static readonly WEB_CAPTCHA_SALTS: string[] = [
    'DVM8BRQfJWDsIE0JbH5GCUM0z0jU1yGymBTj4Eyloazv1F+w0G7ig',
    'T',
    'a1fUxfjOO1/dW++DpGupRgw9P93L',
    'aktKbp+/lQc3MvlMHIupt65LjAgJOL6ttMFvTKK+7+WKubSf9rT',
    'SB/ne9FQUnQmWz4Wuv9KqKfGOBOCUubpHpECxOHfD4hNoMclYA2Yq',
    'sOZFBQ8IMFy3OFjAIf/eA65iqFvS9TIKzLyrhiT6',
    'ZhJdLgL7MGh2GanboB0yk',
    'Osf',
    'v'
  ];

  /** 网页桌面 UA：网页 token 的 captcha/init 必须带，否则被风控拒绝 */
  static readonly WEB_DESKTOP_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/131.0.0.0 Safari/537.36';

  /** App UA（官方 app 抓包；直链下载也必须用它） */
  static readonly APP_UA: string =
    'ANDROID-com.xunlei.downloadprovider/8.31.0.9726 netWorkType/5G appid/40 ' +
      'deviceName/Xiaomi_M2004j7ac deviceModel/M2004J7AC OSVersion/12 protocolVersion/301 ' +
      'platformVersion/10 sdkVersion/512000 Oauth2Client/0.9 (Linux 4_14_186-perf-gddfs8vbb238b) (JAVA 0)';

  /** 浏览器 UA（pan 请求） */
  static readonly WEB_UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';

  // ---------- 设备标识兜底（指纹未初始化时的官方抓包值） ----------
  static readonly DEVICE_ID: string = '78a70629a2b17d0b4302317ffa94807a';
  static readonly PEER_ID: string = '92df4c42e0926ff55f1c605ebe4c3754';
  static readonly DEVICE_SIGN: string = 'div101.78a70629a2b17d0b4302317ffa94807a31491e163e795b39e798ed33ae58858b';

  // ---------- 端点 ----------
  static readonly CAPTCHA_INIT_URL: string = `${XunleiConstants.AUTH_BASE}/v1/shield/captcha/init`;
  static readonly FILES_URL: string = `${XunleiConstants.PAN_BASE}/drive/v1/files`;
  static readonly SHARE_URL: string = `${XunleiConstants.PAN_BASE}/drive/v1/share`;
  static readonly SHARE_DETAIL_URL: string = `${XunleiConstants.PAN_BASE}/drive/v1/share/detail`;
  static readonly RESTORE_URL: string = `${XunleiConstants.PAN_BASE}/drive/v1/share/restore`;

  /** 转存临时目录名（取直链用的中继目录） */
  static readonly TEMP_DIR_NAME: string = 'YunX临时转存';

  /** 登录页（Web 组件打开后取登录态）与 Cookie 归属域 */
  static readonly WEB_LOGIN_URL: string = 'https://pan.xunlei.com/';
  static readonly COOKIE_DOMAIN: string = 'https://pan.xunlei.com';

  /** captcha_sign 用的 appid / appkey（devicesign 公式，见 §8） */
  static readonly FINGERPRINT_APPID: string = '40';
  static readonly FINGERPRINT_APP_KEY: string = '34a062aaa22f906fca4fefe9fb3a3021';
}

// ---------------------------------------------------------------------------
// 中文口令（对齐 XunleiKouling.kt）
// ---------------------------------------------------------------------------

/** 口令解出的分享链接：shareId + 提取码（提取码可能为空） */
export class XunleiKoulingLink {
  shareId: string = '';
  pwd: string = '';
}

export class XunleiKouling {
  /** 口令 → 分享链接的跳转接口 */
  static readonly JUMP_API: string = 'https://api-shoulei-ssl.xunlei.com/xlppc.searcher.api/jump';
  /** 接口来源标识：服务端按渠道校验，缺了拿不到 share_page */
  static readonly ORIGIN: string = 'https://sl-m-ssl.xunlei.com';
  static readonly REFERER: string = 'https://sl-m-ssl.xunlei.com/';
  static readonly USER_AGENT: string =
    'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/108.0.5359.215 Safari/537.36 TBC/1.3.3.999 Thunder/12.4.4.3740';

  /** 渠道参数（前端固定值，抓包所得） */
  private static readonly TN: string = '15007414_5_dg';
  private static readonly SRC: string = 'lm';
  private static readonly LS: string = 'sm3016480';
  private static readonly LM_EXTEND: string = 'ctype:31';

  /** 口令长度上限：过长说明贴的是整段文案，不该当口令打接口 */
  private static readonly MAX_LENGTH: number = 64;
  /** 口令两侧常见装饰符号 */
  private static readonly DECORATIONS: string =
    '「」『』【】《》〈〉“”‘’"\'`()（）[]{}<>.,，。;；:：!！?？、|';

  private static readonly SHARE_ID_RE: RegExp = new RegExp('pan\\.xunlei\\.com/s/([A-Za-z0-9_-]+)', 'i');
  private static readonly PWD_RE: RegExp = new RegExp('[?&]pwd=([A-Za-z0-9]+)');
  private static readonly SHARE_ID_ONLY_RE: RegExp = new RegExp('^[A-Za-z0-9_-]{4,128}$');

  /** 去掉两侧空白与装饰符号 */
  static normalize(text: string): string {
    let out: string = text.trim();
    let start: number = 0;
    let end: number = out.length;
    while (start < end && XunleiKouling.DECORATIONS.indexOf(out.charAt(start)) >= 0) {
      start++;
    }
    while (end > start && XunleiKouling.DECORATIONS.indexOf(out.charAt(end - 1)) >= 0) {
      end--;
    }
    out = out.substring(start, end);
    return out.trim();
  }

  /** 是否值得按口令去解析：非空、不太长、只含汉字/字母/数字且至少有一个汉字 */
  static looksLikeKouling(text: string): boolean {
    const t: string = XunleiKouling.normalize(text);
    if (t.length === 0 || t.length > XunleiKouling.MAX_LENGTH) {
      return false;
    }
    let hasCjk: boolean = false;
    for (let i: number = 0; i < t.length; i++) {
      const code: number = t.charCodeAt(i);
      if (code >= 0x4E00 && code <= 0x9FFF) {
        hasCjk = true;
        continue;
      }
      const isDigit: boolean = code >= 0x30 && code <= 0x39;
      const isUpper: boolean = code >= 0x41 && code <= 0x5A;
      const isLower: boolean = code >= 0x61 && code <= 0x7A;
      if (!isDigit && !isUpper && !isLower) {
        return false;
      }
    }
    return hasCjk;
  }

  /** 看起来已经是分享 id（UUID 形态）时不必再走口令接口 */
  static looksLikeShareId(text: string): boolean {
    return XunleiKouling.SHARE_ID_ONLY_RE.test(text.trim()) && !XunleiKouling.looksLikeKouling(text);
  }

  /** 文本里是否含迅雷分享链接 */
  static containsShareLink(text: string): boolean {
    return XunleiKouling.SHARE_ID_RE.test(text);
  }

  /** 拼 jump 请求 URL（wd 必须 URL 编码） */
  static buildJumpUrl(keyword: string): string {
    const wd: string = encodeURIComponent(keyword);
    return `${XunleiKouling.JUMP_API}?noredirect=1&t=20&wd=${wd}` +
      `&tn=${XunleiKouling.TN}&src=${XunleiKouling.SRC}&ls=${XunleiKouling.LS}` +
      `&lm_extend=${XunleiKouling.LM_EXTEND}`;
  }

  /**
   * 从响应 location 里取干净的分享链接（丢掉 channel/content/from 等业务参数）。
   * 不是迅雷分享页（如口令无资源时的搜索引擎地址）返回空串。
   */
  static shareUrlFromLocation(location: string): string {
    const m: RegExpExecArray | null = XunleiKouling.SHARE_ID_RE.exec(location);
    if (m === null) {
      return '';
    }
    const shareId: string = m[1];
    const pwdMatch: RegExpExecArray | null = XunleiKouling.PWD_RE.exec(location);
    const pwd: string = pwdMatch === null ? '' : pwdMatch[1];
    if (pwd.length === 0) {
      return `https://pan.xunlei.com/s/${shareId}`;
    }
    return `https://pan.xunlei.com/s/${shareId}?pwd=${pwd}`;
  }

  /** 分享链接（或裸 shareId）→ shareId + 提取码 */
  static parseShareLink(text: string): XunleiKoulingLink {
    const link: XunleiKoulingLink = new XunleiKoulingLink();
    const m: RegExpExecArray | null = XunleiKouling.SHARE_ID_RE.exec(text);
    if (m !== null) {
      link.shareId = m[1];
    } else {
      link.shareId = text.trim();
    }
    const pwdMatch: RegExpExecArray | null = XunleiKouling.PWD_RE.exec(text);
    link.pwd = pwdMatch === null ? '' : pwdMatch[1];
    return link;
  }
}

// ---------------------------------------------------------------------------
// 设备指纹（对齐 XunleiDeviceFingerprint.kt）
// ---------------------------------------------------------------------------

/**
 * 每台设备独立的 deviceId / peerId / devicesign：
 * devicesign = div101.{deviceId}{md5(sha1(deviceId + package + appid + appkey))}。
 * 持久化交给 SettingsStore（应用私有 preferences）；读写不可用时退化为进程内随机值。
 */
export class XunleiDeviceFingerprint {
  private static readonly KEY_ID: string = 'xunlei.device_id';
  private static readonly KEY_PEER: string = 'xunlei.peer_id';
  private static readonly KEY_SIGN: string = 'xunlei.device_sign';

  private static initialized: boolean = false;
  private static idValue: string = XunleiConstants.DEVICE_ID;
  private static peerValue: string = XunleiConstants.PEER_ID;
  private static signValue: string = XunleiConstants.DEVICE_SIGN;

  /** 进程内调用一次即可（幂等） */
  static ensure(): void {
    if (XunleiDeviceFingerprint.initialized) {
      return;
    }
    XunleiDeviceFingerprint.initialized = true;
    try {
      const store: SettingsStore = SettingsStore.get();
      const savedId: string = store.getString(XunleiDeviceFingerprint.KEY_ID, '');
      if (savedId.length > 0) {
        XunleiDeviceFingerprint.idValue = savedId;
        XunleiDeviceFingerprint.peerValue =
          store.getString(XunleiDeviceFingerprint.KEY_PEER, XunleiConstants.PEER_ID);
        XunleiDeviceFingerprint.signValue =
          store.getString(XunleiDeviceFingerprint.KEY_SIGN, XunleiConstants.DEVICE_SIGN);
        return;
      }
      const newId: string = RandomSource.hex(32);
      const newPeer: string = RandomSource.hex(32);
      const newSign: string = XunleiDeviceFingerprint.buildDeviceSign(newId);
      store.putString(XunleiDeviceFingerprint.KEY_ID, newId);
      store.putString(XunleiDeviceFingerprint.KEY_PEER, newPeer);
      store.putString(XunleiDeviceFingerprint.KEY_SIGN, newSign);
      XunleiDeviceFingerprint.idValue = newId;
      XunleiDeviceFingerprint.peerValue = newPeer;
      XunleiDeviceFingerprint.signValue = newSign;
    } catch (err) {
      const e = err as Error;
      Log.warn(`迅雷设备指纹初始化失败，使用兜底指纹：${e.message}`);
    }
  }

  static deviceId(): string {
    XunleiDeviceFingerprint.ensure();
    return XunleiDeviceFingerprint.idValue;
  }

  static peerId(): string {
    XunleiDeviceFingerprint.ensure();
    return XunleiDeviceFingerprint.peerValue;
  }

  static deviceSign(): string {
    XunleiDeviceFingerprint.ensure();
    return XunleiDeviceFingerprint.signValue;
  }

  /** div101.{deviceId}{md5(sha1(deviceId + package + appid + app_key))} */
  private static buildDeviceSign(id: string): string {
    const base: string = id + XunleiConstants.APP_PACKAGE_NAME +
      XunleiConstants.FINGERPRINT_APPID + XunleiConstants.FINGERPRINT_APP_KEY;
    const sha1: string = Digest.sha1Hex(base);
    const md5: string = Digest.md5Hex(sha1);
    return `div101.${id}${md5}`;
  }
}

// ---------------------------------------------------------------------------
// 分享会话 token：迅雷的 pwdId 需要同时带回提取码
// ---------------------------------------------------------------------------

/**
 * NetdiskApi 的 listDir / getDownloadUrl 只拿得到 pwdId（pwd 不再传入），
 * 而迅雷列根目录与转存都要提取码，所以 pwdId 里塞「提取码|pass_code_token」
 * （与 115 的 encodeShareToken 同一思路）。没有分隔符时整串当 pass_code_token，
 * 兼容「只有 token」的旧调用。
 */
export class XunleiShareToken {
  private static readonly SEP: string = '|';

  static encode(pwd: string, passCodeToken: string): string {
    return `${pwd}${XunleiShareToken.SEP}${passCodeToken}`;
  }

  static decode(token: string): XunleiShareToken {
    const out: XunleiShareToken = new XunleiShareToken();
    const index: number = token.indexOf(XunleiShareToken.SEP);
    if (index < 0) {
      out.pwd = '';
      out.passCodeToken = token.trim();
      return out;
    }
    out.pwd = token.substring(0, index);
    out.passCodeToken = token.substring(index + 1).trim();
    return out;
  }

  pwd: string = '';
  passCodeToken: string = '';
}

// ---------------------------------------------------------------------------
// 接口响应模型（JSON.parse 后 as 断言到这些 interface）
// ---------------------------------------------------------------------------

interface XunleiErrorEnvelope {
  error?: string;
  error_description?: string;
  message?: string;
}

interface XunleiCaptchaResponse {
  captcha_token?: string;
  expires_in?: number;
}

/** /v1/auth/token 刷新响应（OAuth refresh_token 换新 access_token / refresh_token） */
interface XunleiTokenRefreshResp {
  access_token?: string;
  refresh_token?: string;
  accessToken?: string;
  refreshToken?: string;
  expires_in?: number | string;
  error?: string;
  error_description?: string;
  message?: string;
}

interface XunleiFileItem {
  id?: string;
  name?: string;
  size?: number;
  kind?: string;
  parent_id?: string;
  modified_time?: string;
  thumbnail_link?: string;
}

interface XunleiShareData {
  title?: string;
  files?: XunleiFileItem[];
  pass_code_token?: string;
  next_page_token?: string;
  share_status?: string;
}

interface XunleiShareEnvelope {
  data?: XunleiShareData;
  title?: string;
  files?: XunleiFileItem[];
  pass_code_token?: string;
  next_page_token?: string;
  share_status?: string;
}

interface XunleiDetailData {
  files?: XunleiFileItem[];
  next_page_token?: string;
}

interface XunleiDetailEnvelope {
  data?: XunleiDetailData;
  files?: XunleiFileItem[];
  next_page_token?: string;
}

interface XunleiQuotaInfo {
  limit?: number | string;
  usage?: number | string;
}

interface XunleiAboutData {
  kind?: string;
  quota?: XunleiQuotaInfo;
}

interface XunleiAboutEnvelope {
  kind?: string;
  quota?: XunleiQuotaInfo;
  data?: XunleiAboutData;
}

interface XunleiFilesResp {
  files?: XunleiFileItem[];
  data?: XunleiDetailData;
}

interface XunleiDirectLink {
  url?: string;
}

/** 直链字段名带斜杠，ArkTS 不允许对已声明字段做下标访问，故用 Record 承载 */
type XunleiFileLinks = Record<string, XunleiDirectLink>;

interface XunleiFileDetailData {
  id?: string;
  name?: string;
  size?: number;
  links?: XunleiFileLinks;
  web_content_link?: string;
}

interface XunleiFileDetailEnvelope {
  data?: XunleiFileDetailData;
  id?: string;
  name?: string;
  size?: number;
  links?: XunleiFileLinks;
  web_content_link?: string;
}

interface XunleiRestoreParams {
  trace_file_ids?: string;
}

interface XunleiRestoreData {
  params?: XunleiRestoreParams;
  file_id?: string;
}

interface XunleiRestoreEnvelope {
  data?: XunleiRestoreData;
  params?: XunleiRestoreParams;
  file_id?: string;
}

interface XunleiCreateFolderData {
  id?: string;
}

interface XunleiCreateFolderEnvelope {
  data?: XunleiCreateFolderData;
  file?: XunleiCreateFolderData;
  id?: string;
}

interface XunleiKoulingExt {
  kouling_type?: string;
}

interface XunleiKoulingEnvelope {
  location?: string;
  ext?: XunleiKoulingExt;
}

/** captcha/init 的 meta */
class XunleiCaptchaMeta {
  client_version: string = '';
  package_name: string = '';
  timestamp: string = '';
  captcha_sign: string = '';
  user_id: string = '';
}

/** captcha/init 请求体（对齐 initPanCaptcha） */
class XunleiCaptchaBody {
  client_id: string = '';
  action: string = '';
  device_id: string = '';
  redirect_uri: string = '';
  meta: XunleiCaptchaMeta = new XunleiCaptchaMeta();
  captcha_token: string = '';
}

/** 新建目录请求体 */
class XunleiCreateFolderBody {
  kind: string = 'drive#folder';
  name: string = '';
  parent_id: string = '';
  /** 官方 proto 要求字符串，数字会 400 */
  space: string = '';
}

/** 转存请求体 */
class XunleiRestoreBody {
  share_id: string = '';
  pass_code_token: string = '';
  parent_id: string = '';
  ancestor_ids: string[] = [];
  file_ids: string[] = [];
  specify_parent_id: boolean = true;
}

/** 批量删除（清理临时转存文件） */
class XunleiBatchDeleteBody {
  ids: string[] = [];
  space: string = '';
}

/** 一次分享根目录/子目录请求的结果 */
class XunleiPage {
  files: ShareFile[] = [];
  nextPageToken: string = '';
  passCodeToken: string = '';
  title: string = '';
}

// ---------------------------------------------------------------------------
// 迅雷网盘实现
// ---------------------------------------------------------------------------

export class XunleiApi implements NetdiskApi, PersonalDriveApi {
  /** captcha 缓存（按设备号 + 过期时间，过期的绝不再用：网页 token 只有 300s） */
  private static captchaToken: string = '';
  private static captchaDeviceId: string = '';
  private static captchaAction: string = '';
  private static captchaExpiresAt: number = 0;
  /** 当前 token 里的用户 ID（captcha/init 的 meta 需要，空会拿到降级 token） */
  private static currentUserId: string = '';

  /**
   * 网页通道凭据（随登录时一起抓到，`tokenOf()` 解析后填进来）。
   *
   * `webDeviceId` 非空即表示这是**网页 token**：captcha/init 必须走网页通道
   * （网页 client_id + 网页 deviceId + 9 盐签名），否则服务端回 captcha_invalid。
   */
  private static webDeviceId: string = '';
  private static webCaptchaToken: string = '';
  /** 是否网页通道凭据（即使 deviceId 为空也算，签名算法与 client_id 必须跟着变） */
  private static webChannel: boolean = false;
  /** 网页 token 的 refresh_token（登录脚本第 4 段）；用于 401 / 临过期时自动换新 token */
  private static webRefreshToken: string = '';
  /** 进程内最新的 access_token：刷新后旧调用方仍拿着旧 token，panCall 会优先用更新的一枚 */
  private static webAccessToken: string = '';
  /** 并发请求同时 401 时共用一次刷新 */
  private static refreshTask: Promise<string> | null = null;

  /** 凭据里分隔 token / 网页 deviceId / 网页 captcha 的分隔符（JWT 是 base64url+点，不会出现 `|`） */
  static readonly WEB_META_SEPARATOR: string = '|x|';

  // ---------- 平台元信息 ----------

  platform(): SharePlatform {
    return SharePlatform.XUNLEI;
  }

  loginUrl(): string {
    return XunleiConstants.WEB_LOGIN_URL;
  }

  cookieDomain(): string {
    return XunleiConstants.COOKIE_DOMAIN;
  }

  // ---------- 登录态 ----------

  /**
   * 校验 access_token：GET /drive/v1/about（App 通道包 data，网页通道是顶层 kind）
   *
   * 兜底：这个接口要带设备指纹 + 签名，偶发 403/超时很常见。若网络层失败但 token
   * 本身是合法形态的 JWT（两段点号、长度足够），按「已登录」处理并记警告——
   * 否则用户明明登录成功，却因为一次接口抖动被判定为未登录、凭据根本存不进去。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    let token: string = this.tokenOf(cookie);
    if (token.length === 0) {
      return false;
    }
    // JWT 快过期就先静默换新（网页登录的 refresh_token），避免每次启动都先撞一次 401
    if (XunleiApi.webChannel && XunleiApi.webRefreshToken.length > 0 &&
      this.webTokenNearExpiry(token)) {
      try {
        token = await this.refreshWebToken();
      } catch (err) {
        Log.warn(`迅雷登录态预刷新失败，继续用旧 token 校验：${(err as Error).message}`);
      }
    }
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    try {
      const text: string = await this.panCall(
        `${XunleiConstants.PAN_BASE}/drive/v1/about`, token, deviceId, 'GET:/drive/v1/about', '', false);
      const envelope: XunleiAboutEnvelope = JSON.parse(text) as XunleiAboutEnvelope;
      if (envelope.data !== undefined && envelope.data !== null) {
        return true;
      }
      return strOr(envelope.kind, '') === 'drive#about';
    } catch (err) {
      const e = err as Error;
      const msg: string = e.message;
      // 服务端明确返回 401 / 认证失败 / 登录态失效时，必须判定为已失效
      if (msg.indexOf('失效') >= 0 || msg.indexOf('重新登录') >= 0 ||
        msg.indexOf('认证失败') >= 0 || msg.indexOf('401') >= 0 ||
        msg.indexOf('unauthenticated') >= 0) {
        Log.warn(`迅雷登录态已失效：${msg}`);
        return false;
      }
      const looksJwt: boolean = token.split('.').length === 3 && token.length > 40;
      Log.warn(`迅雷登录态校验请求失败：${msg}；token 形态${looksJwt ? '合法' : '可疑'}，` +
        `按${looksJwt ? '已登录' : '未登录'}处理`);
      return looksJwt;
    }
  }

  // ---------- 分享解析 ----------

  /**
   * 打开分享：拿到标题与根目录列表。
   * - 未登录（cookie 为空）走匿名分享接口（不带 Authorization）；
   * - shareId 位置也接受中文口令或整条分享链接（口令先经 shoulei 跳转接口换成链接）。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    let rawId: string = shareId.trim();
    let effectivePwd: string = pwd.trim();
    if (rawId.length === 0) {
      throw new Error('缺少迅雷分享 id，无法解析该分享');
    }
    if (XunleiKouling.containsShareLink(rawId)) {
      const link: XunleiKoulingLink = XunleiKouling.parseShareLink(rawId);
      rawId = link.shareId;
      if (effectivePwd.length === 0) {
        effectivePwd = link.pwd;
      }
    } else if (XunleiKouling.looksLikeKouling(rawId)) {
      // 中文口令：先换分享链接（免登录，接口不校验账号）
      const url: string = await this.parseKouling(rawId);
      const link: XunleiKoulingLink = XunleiKouling.parseShareLink(url);
      rawId = link.shareId;
      if (effectivePwd.length === 0) {
        effectivePwd = link.pwd;
      }
    }
    if (rawId.length === 0 || rawId.indexOf('/') >= 0) {
      throw new Error('无法识别的迅雷分享链接，请检查链接是否完整');
    }

    const token: string = this.tokenOf(cookie);
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    const page: XunleiPage = await this.fetchSharePage(rawId, effectivePwd, token, deviceId, '');

    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.XUNLEI;
    detail.shareId = rawId;
    // pwdId 必须带回提取码，见 XunleiShareToken
    detail.pwdId = XunleiShareToken.encode(effectivePwd, page.passCodeToken);
    detail.title = page.title.length > 0 ? page.title : rawId;
    detail.files = page.files;
    return detail;
  }

  /**
   * 列目录：根目录用 share（带提取码），子目录用 share/detail（parent_id + pass_code_token）。
   * 两个接口都分页（next_page_token），最多翻 100 页防异常死循环。
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const id: string = shareId.trim();
    if (id.length === 0) {
      throw new Error('缺少迅雷分享 id，无法列出目录');
    }
    const session: XunleiShareToken = XunleiShareToken.decode(pwdId);
    const token: string = this.tokenOf(cookie);
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    const parentId: string = dirId.trim();
    const isRoot: boolean = parentId.length === 0 || parentId === '0';
    const all: ShareFile[] = [];
    let pageToken: string = '';
    for (let pages: number = 0; pages < 100; pages++) {
      let page: XunleiPage;
      if (isRoot) {
        page = await this.fetchSharePage(id, session.pwd, token, deviceId, pageToken);
      } else {
        page = await this.fetchShareDetail(id, parentId, session.passCodeToken, token, deviceId, pageToken);
      }
      for (let i: number = 0; i < page.files.length; i++) {
        all.push(page.files[i]);
      }
      if (page.nextPageToken.length === 0) {
        break;
      }
      pageToken = page.nextPageToken;
    }
    return all;
  }

  /**
   * 取直链：迅雷分享文件没有匿名直链，必须「转存到自己的网盘 → 取文件详情」。
   * 流程对齐 XunleiResolveRepository.getShareDownloadLink：
   * 建临时目录 → 转存 → 文件详情取 links.application/octet-stream.url → 尽力删掉转存文件。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('缺少文件 id，无法获取迅雷下载地址');
    }
    const token: string = this.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录迅雷网盘后再获取下载地址');
    }
    const session: XunleiShareToken = XunleiShareToken.decode(pwdId);
    const deviceId: string = XunleiDeviceFingerprint.deviceId();

    // 取直链必须走「转存到我的云盘 → 取文件详情」，全是需要鉴权 + X-Captcha-Token 的接口。
    // 网页 token 的 captcha 只能靠网页 9 盐签名，迅雷轮换盐/版本后会一直 invalid captcha_sign
    // （真机实测）。这里先探一次，拿不到就明确告诉用户原因，别让他等到转存时才看到莫名其妙的报错。
    if (XunleiApi.webChannel) {
      const probe: string = await this.ensureCaptcha(deviceId, 'GET:/drive/v1/share');
      if (probe.length === 0) {
        throw new Error('迅雷网页版验证码签名已失效（服务端轮换了签名盐），' +
          '转存下载暂时不可用。可以先在网页版打开该分享，用浏览器直接下载。');
      }
    }

    const tempDirId: string = await this.ensureTempDir(token, deviceId);
    let savedId: string = '';
    let restored: boolean = false;
    try {
      savedId = await this.restoreToDir(
        shareId.trim(), session.passCodeToken, tempDirId, fileId, token, deviceId);
      restored = true;
    } catch (err) {
      const msg: string = (err as Error).message;
      if (msg.indexOf('不允许转存自己的') >= 0 || msg.indexOf('file_restore_own') >= 0) {
        // 自己分享的文件已在自己网盘中，直接取原文件详情直链，且不能删除原文件
        savedId = fileId;
      } else {
        throw err as Error;
      }
    }
    const entry: DownloadEntry = await this.getFileDetail(savedId, token, deviceId);
    // 直链自带签名，仅清理本次转存的临时副本；自己的原文件绝不删除
    if (restored) {
      try {
        await this.batchDelete(savedId, token, deviceId);
      } catch (err) {
        const e = err as Error;
        Log.warn(`迅雷临时转存文件清理失败：${e.message}`);
      }
    }
    return entry;
  }

  // ---------- 分享口令（Android XunleiApi.parseKouling） ----------

  /**
   * 中文口令（如「张三丰资源」）→ 带提取码的分享链接。
   * location 里是明文 pwd，不再二次解密；kongling_type 不是 share_page 视为无对应资源。
   */
  async parseKouling(keyword: string): Promise<string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = XunleiKouling.USER_AGENT;
    headers['Accept'] = '*/*';
    headers['Origin'] = XunleiKouling.ORIGIN;
    headers['Referer'] = XunleiKouling.REFERER;
    headers['Accept-Language'] = 'zh-CN';
    const res: HttpResponse = await this.sendOnce(
      HttpRequest.get(XunleiKouling.buildJumpUrl(keyword), headers), '口令跳转');
    if (!res.ok()) {
      throw new Error(`迅雷口令接口返回异常状态（HTTP ${res.status}），请稍后重试`);
    }
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error('迅雷口令接口返回空响应，请稍后重试');
    }
    let envelope: XunleiKoulingEnvelope;
    try {
      envelope = JSON.parse(text) as XunleiKoulingEnvelope;
    } catch (err) {
      throw new Error('迅雷口令接口返回内容无法解析');
    }
    const ext: XunleiKoulingExt | undefined = envelope.ext;
    const type: string = ext === undefined || ext === null ? '' : strOr(ext.kouling_type, '');
    if (type !== 'share_page') {
      throw new Error(`未找到与「${keyword}」对应的迅雷分享资源`);
    }
    const url: string = XunleiKouling.shareUrlFromLocation(strOr(envelope.location, ''));
    if (url.length === 0) {
      throw new Error(`未找到与「${keyword}」对应的迅雷分享资源`);
    }
    return url;
  }

  // ---------- pan 接口 ----------

  /** 分享根目录（share_id + pass_code） */
  private async fetchSharePage(shareId: string, pwd: string, token: string, deviceId: string,
    pageToken: string): Promise<XunleiPage> {
    const url: string = `${XunleiConstants.SHARE_URL}?share_id=${encodeURIComponent(shareId)}` +
      `&pass_code=${encodeURIComponent(pwd)}&limit=100` +
      `&page_token=${encodeURIComponent(pageToken)}&thumbnail_size=SIZE_SMALL`;
    // 先匿名、后登录态。
    //
    // 原因：网页 token 需要的 captcha 只能靠网页那套 9 盐签名，而迅雷会轮换盐/版本
    // （真机实测 `invalid captcha_sign`），本地签不出来 → 带 token 的请求必然 400。
    // 上游 `getShare` 明确支持游客模式（不写 Authorization 也能列公开分享），
    // 所以优先走匿名，成功率高且不依赖 captcha；匿名拿不到（需要账号权限）再退回登录态。
    let text: string = '';
    let anonymousError: string = '';
    try {
      text = await this.panCall(url, '', deviceId, 'GET:/drive/v1/share', '', true);
    } catch (err) {
      anonymousError = (err as Error).message;
      if (token.length === 0) {
        throw err as Error;
      }
      Log.warn(`迅雷匿名列目录失败（${anonymousError}），改用登录态重试`);
      text = await this.panCall(url, token, deviceId, 'GET:/drive/v1/share', '', false);
    }
    const envelope: XunleiShareEnvelope = JSON.parse(text) as XunleiShareEnvelope;
    const data: XunleiShareData = envelope.data !== undefined && envelope.data !== null
      ? envelope.data
      : {
          title: envelope.title,
          files: envelope.files,
          pass_code_token: envelope.pass_code_token,
          next_page_token: envelope.next_page_token,
          share_status: envelope.share_status
        };
    const page: XunleiPage = new XunleiPage();
    if (data.files === undefined && data.share_status === undefined && data.title === undefined) {
      throw new Error('迅雷分享信息缺失，请确认分享链接是否有效');
    }
    // 提取码状态：HTTP 200 但 files 为空，必须显式识别，否则会被当成「空目录」
    const status: string = strOr(data.share_status, '');
    if (status === 'PASS_CODE_EMPTY') {
      throw new Error('该迅雷分享需要提取码，请先输入提取码');
    }
    if (status === 'PASS_CODE_ERROR') {
      throw new Error('迅雷分享提取码错误，请重新输入');
    }
    if (status === 'PASS_CODE_NEED') {
      throw new Error('该迅雷分享必须填写提取码才能访问');
    }
    page.files = this.parseFiles(data.files);
    page.passCodeToken = strOr(data.pass_code_token, '');
    page.title = strOr(data.title, '');
    page.nextPageToken = strOr(data.next_page_token, '');
    return page;
  }

  /** 分享子目录（parent_id + pass_code_token） */
  private async fetchShareDetail(shareId: string, parentId: string, passCodeToken: string,
    token: string, deviceId: string, pageToken: string): Promise<XunleiPage> {
    const url: string = `${XunleiConstants.SHARE_DETAIL_URL}?share_id=${encodeURIComponent(shareId)}` +
      `&parent_id=${encodeURIComponent(parentId)}` +
      `&pass_code_token=${encodeURIComponent(passCodeToken)}&limit=100` +
      `&page_token=${encodeURIComponent(pageToken)}&thumbnail_size=SIZE_SMALL`;
    // 同 fetchSharePage：先匿名、后登录态（原因见那里的注释）
    let text: string = '';
    try {
      text = await this.panCall(url, '', deviceId, 'GET:/drive/v1/share/detail', '', true);
    } catch (err) {
      const anonymousError: string = (err as Error).message;
      if (token.length === 0) {
        throw err as Error;
      }
      Log.warn(`迅雷匿名列子目录失败（${anonymousError}），改用登录态重试`);
      text = await this.panCall(url, token, deviceId, 'GET:/drive/v1/share/detail', '', false);
    }
    const envelope: XunleiDetailEnvelope = JSON.parse(text) as XunleiDetailEnvelope;
    const page: XunleiPage = new XunleiPage();
    const data: XunleiDetailData = envelope.data !== undefined && envelope.data !== null
      ? envelope.data
      : { files: envelope.files, next_page_token: envelope.next_page_token };
    if (data.files === undefined && envelope.data === undefined) {
      throw new Error('获取迅雷分享目录失败，请稍后重试');
    }
    page.files = this.parseFiles(data.files);
    page.nextPageToken = strOr(data.next_page_token, '');
    return page;
  }

  /** 文件详情直链（share 转存后的文件，或自己网盘里的文件） */
  private async getFileDetail(fileId: string, token: string, deviceId: string): Promise<DownloadEntry> {
    const url: string = `${XunleiConstants.FILES_URL}/${encodeURIComponent(fileId)}` +
      '?_magic=2021&usage=PLAY&thumbnail_size=SIZE_LARGE' +
      '&with=hdr10&with=subtitle_files&with=task&with=public_share_tag';
    const text: string = await this.panCall(
      url, token, deviceId, `GET:/drive/v1/files/${fileId}`, '', false);
    const envelope: XunleiFileDetailEnvelope = JSON.parse(text) as XunleiFileDetailEnvelope;
    const data: XunleiFileDetailData = envelope.data !== undefined && envelope.data !== null
      ? envelope.data
      : {
          id: envelope.id,
          name: envelope.name,
          size: envelope.size,
          links: envelope.links,
          web_content_link: envelope.web_content_link
        };
    if (data.links === undefined && data.web_content_link === undefined && data.id === undefined) {
      throw new Error('获取迅雷文件详情失败，请稍后重试');
    }
    let link: string = '';
    const links: XunleiFileLinks | undefined = data.links;
    if (links !== undefined && links !== null) {
      const octet: XunleiDirectLink | undefined = links['application/octet-stream'];
      if (octet !== undefined && octet !== null) {
        link = strOr(octet.url, '');
      }
    }
    if (link.length === 0) {
      link = strOr(data.web_content_link, '');
    }
    if (link.length === 0) {
      throw new Error('迅雷未返回下载直链，该文件可能暂不支持下载');
    }
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = strOr(data.name, '');
    entry.url = link;
    entry.size = numOr(data.size, -1);
    // 直链必须用官方 app UA：浏览器 UA 会被 CDN 降级（与 Android ResolveViewModel 的下载头一致）
    const headers: Record<string, string> = {};
    headers['User-Agent'] = XunleiConstants.APP_UA;
    entry.headers = headers;
    return entry;
  }

  /** 确保「YunX临时转存」目录存在，返回其 id */
  private async ensureTempDir(token: string, deviceId: string): Promise<string> {
    const root: ShareFile[] = await this.listOwnRoot(token, deviceId);
    for (let i: number = 0; i < root.length; i++) {
      const item: ShareFile = root[i];
      if (item.isDir && item.name === XunleiConstants.TEMP_DIR_NAME && item.fid.length > 0) {
        return item.fid;
      }
    }
    const body: XunleiCreateFolderBody = new XunleiCreateFolderBody();
    body.name = XunleiConstants.TEMP_DIR_NAME;
    body.parent_id = '';
    try {
      const text: string = await this.panCall(
        XunleiConstants.FILES_URL, token, deviceId, 'POST:/drive/v1/files', JSON.stringify(body), false);
      const envelope: XunleiCreateFolderEnvelope = JSON.parse(text) as XunleiCreateFolderEnvelope;
      const data: XunleiCreateFolderData | undefined = envelope.data !== undefined && envelope.data !== null
        ? envelope.data
        : envelope.file;
      const id: string = data !== undefined && data !== null
        ? strOr(data.id, '')
        : strOr(envelope.id, '');
      if (id.length === 0) {
        throw new Error('迅雷网盘创建临时转存目录失败，请稍后重试');
      }
      return id;
    } catch (err) {
      const msg: string = (err as Error).message;
      // 若提示名称重复，说明目录已存在（可能刚创建或分页未扫到），再查一次根目录兜底
      if (msg.indexOf('重复') >= 0 || msg.indexOf('already') >= 0 || msg.indexOf('exists') >= 0) {
        const retryRoot: ShareFile[] = await this.listOwnRoot(token, deviceId);
        for (let i: number = 0; i < retryRoot.length; i++) {
          const item: ShareFile = retryRoot[i];
          if (item.isDir && item.name === XunleiConstants.TEMP_DIR_NAME && item.fid.length > 0) {
            return item.fid;
          }
        }
      }
      throw err as Error;
    }
  }

  /** 个人网盘根目录（只用于找临时目录，最多翻 10 页） */
  private async listOwnRoot(token: string, deviceId: string): Promise<ShareFile[]> {
    const filters: string = encodeURIComponent('{"trashed":{"eq":false}}');
    const all: ShareFile[] = [];
    let pageToken: string = '';
    for (let pages: number = 0; pages < 10; pages++) {
      const url: string = `${XunleiConstants.FILES_URL}?parent_id=&page_token=${encodeURIComponent(pageToken)}` +
        `&limit=100&with_audit=true&filters=${filters}&thumbnail_size=SIZE_SMALL`;
      const text: string = await this.panCall(
        url, token, deviceId, 'GET:/drive/v1/files', '', false);
      const envelope: XunleiDetailEnvelope = JSON.parse(text) as XunleiDetailEnvelope;
      const data: XunleiDetailData = envelope.data !== undefined && envelope.data !== null
        ? envelope.data
        : { files: envelope.files, next_page_token: envelope.next_page_token };
      const files: ShareFile[] = this.parseFiles(data.files);
      for (let i: number = 0; i < files.length; i++) {
        all.push(files[i]);
      }
      const next: string = strOr(data.next_page_token, '');
      if (next.length === 0) {
        break;
      }
      pageToken = next;
    }
    return all;
  }

  /** 转存单个文件到 parentId，返回转存后的新文件 id（trace_file_ids 映射） */
  private async restoreToDir(shareId: string, passCodeToken: string, parentId: string, fileId: string,
    token: string, deviceId: string): Promise<string> {
    if (shareId.length === 0) {
      throw new Error('缺少迅雷分享 id，无法转存后取直链');
    }
    const body: XunleiRestoreBody = new XunleiRestoreBody();
    body.share_id = shareId;
    body.pass_code_token = passCodeToken;
    body.parent_id = parentId;
    body.file_ids = [fileId];
    const text: string = await this.panCall(
      XunleiConstants.RESTORE_URL, token, deviceId, 'POST:/drive/v1/share/restore', JSON.stringify(body), false);
    const envelope: XunleiRestoreEnvelope = JSON.parse(text) as XunleiRestoreEnvelope;
    const data: XunleiRestoreData = envelope.data !== undefined && envelope.data !== null
      ? envelope.data
      : { params: envelope.params, file_id: envelope.file_id };
    let savedId: string = '';
    const params: XunleiRestoreParams | undefined = data.params;
    const trace: string = params === undefined || params === null ? '' : strOr(params.trace_file_ids, '');
    if (trace.length > 0) {
      try {
        // trace_file_ids 是 JSON 字符串：{"分享文件id":"转存后新id"}
        const mapping: Record<string, string> = JSON.parse(trace) as Record<string, string>;
        const mapped: string | undefined = mapping[fileId];
        if (mapped !== undefined && mapped !== null && mapped.length > 0) {
          savedId = mapped;
        }
      } catch (err) {
        Log.warn('迅雷转存返回的 trace_file_ids 无法解析');
      }
    }
    if (savedId.length === 0) {
      savedId = strOr(data.file_id, '');
    }
    if (savedId.length === 0) {
      throw new Error('迅雷转存失败：未能取得转存后的文件 id，请确认提取码是否正确');
    }
    return savedId;
  }

  /** 批量删除（清理临时转存文件；直链已签名，删除不影响下载） */
  private async batchDelete(fileId: string, token: string, deviceId: string): Promise<void> {
    const body: XunleiBatchDeleteBody = new XunleiBatchDeleteBody();
    body.ids = [fileId];
    await this.panCall(
      `${XunleiConstants.FILES_URL}:batchDelete`, token, deviceId,
      'POST:/drive/v1/files:batchDelete', JSON.stringify(body), false);
  }

  // ---------- 请求层 ----------

  /** pan 请求头：Bearer + 设备 + 版本 + captcha（与原实现逐项一致） */
  private panHeaders(token: string, deviceId: string, captchaToken: string, anonymous: boolean = false): Record<string, string> {
    const isWeb = !anonymous && XunleiApi.webChannel;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = isWeb ? XunleiConstants.WEB_DESKTOP_UA : XunleiConstants.WEB_UA;
    headers['X-Device-Id'] = deviceId;
    headers['X-Client-Id'] = isWeb ? XunleiConstants.WEB_CLIENT_ID : XunleiConstants.APP_CLIENT_ID;
    headers['X-Client-Version'] = isWeb ? XunleiConstants.WEB_CLIENT_VERSION : XunleiConstants.APP_CLIENT_VERSION;
    headers['Content-Type'] = 'application/json';
    headers['Origin'] = 'https://pan.xunlei.com';
    headers['Referer'] = 'https://pan.xunlei.com/';
    headers['Accept'] = 'application/json, text/plain, */*';
    if (token.length > 0) {
      headers['Authorization'] = `Bearer ${token}`;
    }
    if (captchaToken.length > 0) {
      headers['X-Captcha-Token'] = captchaToken;
    }
    return headers;
  }

  /**
   * 发一次 pan 请求并返回成功的响应文本：
   * - anonymous=true：不取 captcha、不重试、也不刷新 token（游客列目录）；
   * - access_token 过期（401 / unauthenticated）：直接报「重新登录」（刷新 token 的完整分支按要求省略）；
   * - captcha_invalid：换一次 captcha 后重试一次（最小实现，不做无限重试）。
   */
  private async panCall(url: string, token: string, deviceId: string, action: string,
    body: string, anonymous: boolean): Promise<string> {
    const isPost: boolean = body.length > 0;
    // 网页 token 与网页 deviceId 是绑定的：拿 App 指纹去配网页 token，服务端会判 captcha_invalid。
    // 但**匿名**请求不能带网页那个 70 字符的 deviceid —— 迅雷的 X-Device-Id 只认 32 位，
    // 上游匿名走的是 `guestDeviceId = newDeviceId()`（现生成的 32 位）。混用会让匿名也 400。
    const effectiveDeviceId: string = (!anonymous && XunleiApi.webDeviceId.length > 0)
      ? XunleiApi.webDeviceId : deviceId;
    // 同一流程里前面已经刷新过 token 时，调用方手里的旧 token 换成进程内最新的一枚
    let accessToken: string = token;
    if (!anonymous && XunleiApi.webChannel && XunleiApi.webAccessToken.length > 0 &&
      accessToken !== XunleiApi.webAccessToken) {
      if (this.jwtExp(accessToken) <= this.jwtExp(XunleiApi.webAccessToken)) {
        accessToken = XunleiApi.webAccessToken;
      }
    }
    let captchaToken: string = anonymous ? '' : await this.ensureCaptcha(effectiveDeviceId, action, false);
    let refreshed: boolean = false;
    let captchaRetried: boolean = false;
    let attempts: number = 0;
    while (attempts < 3) {
      attempts++;
      const headers: Record<string, string> = this.panHeaders(
        accessToken, effectiveDeviceId, captchaToken, anonymous);
      const request: HttpRequest = isPost ? HttpRequest.post(url, body, headers) : HttpRequest.get(url, headers);
      request.quiet4xx = true;
      const res: HttpResponse = await this.sendOnce(request, action);
      const text: string = res.text;
      if (text.length === 0) {
        throw new Error('迅雷接口返回空响应，请稍后重试');
      }
      let envelope: XunleiErrorEnvelope;
      try {
        envelope = JSON.parse(text) as XunleiErrorEnvelope;
      } catch (err) {
        throw new Error(`迅雷接口返回内容无法解析（HTTP ${res.status}）`);
      }
      const errorText: string = strOr(envelope.error, '');
      if (res.ok() && errorText.length === 0) {
        return text;
      }
      if (!anonymous && (res.status === 401 || errorText === 'unauthenticated')) {
        if (!refreshed && XunleiApi.webChannel) {
          refreshed = true;
          Log.warn(`迅雷 pan 响应 401，尝试用 refresh_token 自动续期 ${action} HTTP=${res.status} err=${errorText}`);
          try {
            accessToken = await this.refreshWebToken();
          } catch (err) {
            const e = err as Error;
            throw new Error(`迅雷登录态已失效，请重新登录迅雷网盘（${e.message}）`);
          }
          // refreshWebToken 已清空 captcha 缓存；换新 token 后重新取一枚
          captchaToken = await this.ensureCaptcha(effectiveDeviceId, action, false);
          continue;
        }
        Log.warn(`迅雷 pan 响应异常 ${action} HTTP=${res.status} err=${errorText} ` +
          `desc=${strOr(envelope.error_description, '')} msg=${strOr(envelope.message, '')}`);
        throw new Error('迅雷登录态已失效，请重新登录迅雷网盘');
      }
      if ((errorText === 'captcha_invalid' || errorText === 'captcha_required') && !captchaRetried) {
        captchaRetried = true;
        XunleiApi.captchaToken = '';
        XunleiApi.captchaExpiresAt = 0;
        XunleiApi.captchaDeviceId = '';
        XunleiApi.captchaAction = '';
        captchaToken = await this.ensureCaptcha(effectiveDeviceId, action, anonymous);
        continue;
      }
      // 自己的分享不允许转存属于预期分支（上层会直接跳过转存改取详情），不打告警
      if (errorText !== 'file_restore_own') {
        Log.warn(`迅雷 pan 响应异常 ${action} HTTP=${res.status} err=${errorText} ` +
          `desc=${strOr(envelope.error_description, '')} msg=${strOr(envelope.message, '')}`);
      }
      throw new Error(this.describeError(envelope, res.status));
    }
    throw new Error('迅雷请求重试次数用尽，请稍后重试');
  }

  /** 统一把网络层异常包成中文错误 */
  private async sendOnce(request: HttpRequest, what: string): Promise<HttpResponse> {
    try {
      return await HttpClient.send(request);
    } catch (err) {
      const e = err as Error;
      Log.warn(`迅雷请求失败（${what}）：${e.message}`);
      throw new Error(`迅雷请求失败（${what}）：${e.message}`);
    }
  }

  private describeError(envelope: XunleiErrorEnvelope, status: number): string {
    const description: string = strOr(envelope.error_description, '');
    if (description.length > 0) {
      return `迅雷接口错误：${description}`;
    }
    const message: string = strOr(envelope.message, '');
    if (message.length > 0) {
      return `迅雷接口错误：${message}`;
    }
    const error: string = strOr(envelope.error, '');
    if (error.length > 0) {
      return `迅雷接口错误：${error}`;
    }
    return `迅雷请求失败（HTTP ${status}），请稍后重试`;
  }

  // ---------- captcha ----------

  /**
   * 取（带缓存的）captcha_token。
   *
   * 两条通道，凭据决定走哪条：
   * - **网页通道**（登录时抓到了网页 deviceId）：网页 client_id + 网页 deviceId + 9 盐签名，
   *   头部带 Origin/Referer/桌面 UA，body 不带 redirect_uri；
   * - **App 通道**：App client_id + 设备指纹 + 10 盐签名。
   *
   * 混用会拿到降级 token，pan 接口回 `captcha_invalid`（真机报「接口错误 验证码无效」）。
   * 网页 localStorage 里那条 captcha **不再复用**（它绑定网页自己的 action，见下方注释），
   * 一律本地现签。
   * 失败时返回空串：GET 分享接口允许不带 captcha，不能因为初始化失败就挡住整条链路。
   */
  private async ensureCaptcha(deviceId: string, action: string, anonymous: boolean = false): Promise<string> {
    const now: number = Date.now();
    const isWeb: boolean = !anonymous && XunleiApi.webChannel;
    // 网页 deviceId 缺失时退回设备指纹，但签名算法仍必须是网页那套
    const effectiveDeviceId: string = (!anonymous && XunleiApi.webDeviceId.length > 0)
      ? XunleiApi.webDeviceId : deviceId;

    // ★ 不再借用「网页 localStorage 里那条 captcha」：
    //   它由网页按**它自己的 action** 签发，服务端会校验 action / 设备与签发时一致，
    //   拿去给 `GET:/drive/v1/about` 用必回 `captcha_invalid`。
    //   真机实证（同一账号、同一 deviceId、同一时刻）：
    //     网页 token（765 位）→ HTTP 400 captcha_invalid；
    //     紧接着本地 9 盐自签（701 位）→ HTTP 200。
    //   本地签名直连 captcha/init 同样返回 200（盐链没过期），所以没必要借网页的。

    if (XunleiApi.captchaToken.length > 0 && XunleiApi.captchaDeviceId === effectiveDeviceId &&
      XunleiApi.captchaAction === action && XunleiApi.captchaExpiresAt > now) {
      return XunleiApi.captchaToken;
    }

    const ts: string = `${now}`;
    const meta: XunleiCaptchaMeta = new XunleiCaptchaMeta();
    const body: XunleiCaptchaBody = new XunleiCaptchaBody();
    const headers: Record<string, string> = {};

    if (isWeb) {
      meta.client_version = XunleiConstants.WEB_CLIENT_VERSION;
      meta.package_name = XunleiConstants.WEB_PACKAGE_NAME;
      meta.timestamp = ts;
      meta.captcha_sign = this.buildWebCaptchaSign(effectiveDeviceId, ts);
      meta.user_id = XunleiApi.currentUserId;
      body.client_id = XunleiConstants.WEB_CLIENT_ID;
      body.action = action;
      body.device_id = effectiveDeviceId;
      body.meta = meta;
      body.captcha_token = '';
      // 网页通道不带 redirect_uri（带了会被当作 App 通道请求）
      headers['Accept'] = '*/*';
      headers['Content-Type'] = 'text/plain;charset=UTF-8';
      headers['Origin'] = 'https://pan.xunlei.com';
      headers['Referer'] = 'https://pan.xunlei.com/';
      headers['User-Agent'] = XunleiConstants.WEB_DESKTOP_UA;
    } else {
      meta.client_version = XunleiConstants.APP_CLIENT_VERSION;
      meta.package_name = XunleiConstants.APP_PACKAGE_NAME;
      meta.timestamp = ts;
      meta.captcha_sign = this.buildCaptchaSign(effectiveDeviceId, ts);
      meta.user_id = XunleiApi.currentUserId;
      body.client_id = XunleiConstants.APP_CLIENT_ID;
      body.action = action;
      body.device_id = effectiveDeviceId;
      body.redirect_uri = 'xlaccsdk01://xunlei.com/callback?state=harbor';
      body.meta = meta;
      body.captcha_token = '';
      headers['User-Agent'] = XunleiConstants.APP_UA;
      headers['Accept'] = 'application/json;charset=UTF-8';
      headers['Content-Type'] = 'application/json';
      headers['X-Client-Id'] = XunleiConstants.APP_CLIENT_ID;
      headers['X-Device-Id'] = effectiveDeviceId;
      headers['X-Client-Version'] = XunleiConstants.APP_CLIENT_VERSION;
    }

    try {
      const res: HttpResponse = await HttpClient.send(
        HttpRequest.post(XunleiConstants.CAPTCHA_INIT_URL, JSON.stringify(body), headers));
      const parsed: XunleiCaptchaResponse = JSON.parse(res.text) as XunleiCaptchaResponse;
      const captcha: string = strOr(parsed.captcha_token, '');
      if (captcha.length === 0) {
        Log.warn(`迅雷验证码初始化未拿到 token（通道=${isWeb ? 'web' : 'app'}）：${res.text}`);
        return '';
      }
      // 与网页一致：提前 30s 视为过期，避免踩在边界上刚好失效
      const ttl: number = numOr(parsed.expires_in, 300);
      const margin: number = isWeb ? 30 : 5;
      XunleiApi.captchaToken = captcha;
      XunleiApi.captchaDeviceId = effectiveDeviceId;
      XunleiApi.captchaAction = action;
      XunleiApi.captchaExpiresAt = now + Math.max(1, ttl - margin) * 1000;
      return captcha;
    } catch (err) {
      const e = err as Error;
      Log.warn(`迅雷验证码初始化失败（通道=${isWeb ? 'web' : 'app'}）：${e.message}`);
      return '';
    }
  }

  /** captcha_sign：raw = client_id + client_version + package + device_id + ts，10 层 md5(raw+salt)，前缀 "1." */
  private buildCaptchaSign(deviceId: string, tsMs: string): string {
    let hash: string = XunleiConstants.APP_CLIENT_ID + XunleiConstants.APP_CLIENT_VERSION +
      XunleiConstants.APP_PACKAGE_NAME + deviceId + tsMs;
    for (let i: number = 0; i < XunleiConstants.CAPTCHA_SALTS.length; i++) {
      hash = Digest.md5Hex(hash + XunleiConstants.CAPTCHA_SALTS[i]);
    }
    return `1.${hash}`;
  }

  /** 网页 captcha_sign：raw = client_id + version + host + device_id + ts，9 层 md5(raw+salt)，前缀 "1." */
  private buildWebCaptchaSign(deviceId: string, tsMs: string): string {
    let hash: string = XunleiConstants.WEB_CLIENT_ID + XunleiConstants.WEB_CLIENT_VERSION +
      XunleiConstants.WEB_SIGN_HOST + deviceId + tsMs;
    for (let i: number = 0; i < XunleiConstants.WEB_CAPTCHA_SALTS.length; i++) {
      hash = Digest.md5Hex(hash + XunleiConstants.WEB_CAPTCHA_SALTS[i]);
    }
    return `1.${hash}`;
  }

  // ---------- 凭据 / token 解析 ----------

  /**
   * 迅雷的登录凭据。
   *
   * 两种形态：
   * - `access_token`（App 通道，老数据）；
   * - `access_token|x|webDeviceId|webCaptchaToken`（网页登录抓到的，见 LoginProfiles.xunleiScript）。
   *
   * 网页 token 必须配网页 deviceId 走网页 captcha 通道，否则 pan 接口回 captcha_invalid，
   * 所以这里解析后把网页信息写进静态字段，供 ensureCaptcha / panCall 使用。
   */
  private tokenOf(cookie: string): string {
    let text: string = cookie.trim();
    if (text.toLowerCase().startsWith('bearer ')) {
      text = text.substring(7).trim();
    }

    // 拆网页附加信息（第 4 段 refresh_token 为 2026-12 新增，老 3 段凭据仍兼容）
    const parts: string[] = text.split(XunleiApi.WEB_META_SEPARATOR);
    if (parts.length >= 2) {
      let incomingAccess: string = parts[0].trim();
      XunleiApi.webChannel = true;
      const rawDeviceId: string = parts.length > 1 ? parts[1].trim() : '';
      XunleiApi.webDeviceId = XunleiApi.normalizeWebDeviceId(rawDeviceId);
      XunleiApi.webCaptchaToken = parts.length > 2 ? parts[2].trim() : '';
      const incomingRefresh: string = parts.length > 3 ? parts[3].trim() : '';
      if (incomingRefresh.length > 0) {
        // 同一账号：cookie 可能是自动刷新前读出的旧凭据，静态里的新 token 若 exp 更大则优先
        if (incomingRefresh === XunleiApi.webRefreshToken && XunleiApi.webAccessToken.length > 0 &&
          this.jwtExp(incomingAccess) <= this.jwtExp(XunleiApi.webAccessToken)) {
          incomingAccess = XunleiApi.webAccessToken;
        }
        XunleiApi.webRefreshToken = incomingRefresh;
        XunleiApi.webAccessToken = incomingAccess;
      }
      text = incomingAccess;
      // 换账号时清掉旧 captcha 缓存，避免拿上一个账号的 token
      XunleiApi.captchaToken = '';
      XunleiApi.captchaExpiresAt = 0;
      XunleiApi.captchaDeviceId = '';
      XunleiApi.captchaAction = '';
    } else {
      XunleiApi.webChannel = false;
      XunleiApi.webDeviceId = '';
      XunleiApi.webCaptchaToken = '';
    }
    if (XunleiApi.webChannel && XunleiApi.webDeviceId.length !== 32) {
      // 正常登录不打日志（tokenOf 每次调用都会走这里）；只有 deviceId 长度不对才值得看一眼：
      // 按网页规则它恒为 32 位（deviceSign 点号后前 32 位），不是 32 位说明抓取又跑偏了
      Log.warn(`迅雷网页 deviceId 异常：${XunleiApi.webDeviceId.length}位（应为 32 位），` +
        `token=${text.length}位 captcha=${XunleiApi.webCaptchaToken.length}位`);
    }

    if (text.length > 0 && XunleiApi.currentUserId.length === 0) {
      const sub: string = this.jwtSub(text);
      if (sub.length > 0) {
        XunleiApi.currentUserId = sub;
      }
    }
    return text;
  }

  /** JWT 是否临近/已经过期（提前 60s 视为过期，与 Wenxi 的刷新阈值一致） */
  private webTokenNearExpiry(token: string): boolean {
    const exp: number = this.jwtExp(token);
    if (exp <= 0) {
      return false;
    }
    return exp <= Math.floor(Date.now() / 1000) + 60;
  }

  /** JWT exp（秒）；解析失败返回 0 */
  private jwtExp(token: string): number {
    const payload: string = this.jwtPayload(token);
    if (payload.length === 0) {
      return 0;
    }
    try {
      const claims: XunleiJwtClaims = JSON.parse(payload) as XunleiJwtClaims;
      return claims.exp ?? 0;
    } catch (err) {
      return 0;
    }
  }

  /**
   * 用网页登录的 refresh_token 静默换新 access_token（参考 Wenxi xunlei.dart `_refresh`）：
   * POST https://xluser-ssl.xunlei.com/v1/auth/token
   * body: { grant_type: refresh_token, client_id: 网页 client_id, refresh_token }
   * 网页通道没有 client_secret；带 X-Device-Id / X-Client-Id / Origin / Referer / 桌面 UA。
   * 成功后写回静态缓存与 SettingsStore（静默更新，不触发页面重载循环）。
   */
  private async refreshWebToken(): Promise<string> {
    const pending: Promise<string> | null = XunleiApi.refreshTask;
    if (pending !== null) {
      return await pending;
    }
    const task: Promise<string> = this.performRefreshWebToken();
    XunleiApi.refreshTask = task;
    try {
      return await task;
    } finally {
      XunleiApi.refreshTask = null;
    }
  }

  private async performRefreshWebToken(): Promise<string> {
    const refresh: string = XunleiApi.webRefreshToken;
    if (refresh.length === 0) {
      throw new Error('凭据中没有 refresh_token，请重新打开迅雷登录页保存一次登录态');
    }
    const device: string = XunleiApi.webDeviceId.length > 0
      ? XunleiApi.webDeviceId : XunleiDeviceFingerprint.deviceId();
    const payload: string = `{"grant_type":"refresh_token",` +
      `"client_id":${JSON.stringify(XunleiConstants.WEB_CLIENT_ID)},` +
      `"refresh_token":${JSON.stringify(refresh)}}`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = XunleiConstants.WEB_DESKTOP_UA;
    headers['Content-Type'] = 'application/json';
    headers['Accept'] = 'application/json, text/plain, */*';
    headers['X-Device-Id'] = device;
    headers['X-Client-Id'] = XunleiConstants.WEB_CLIENT_ID;
    headers['Origin'] = 'https://pan.xunlei.com';
    headers['Referer'] = 'https://pan.xunlei.com/';
    let res: HttpResponse;
    try {
      const req: HttpRequest = HttpRequest.post(
        `${XunleiConstants.AUTH_BASE}/v1/auth/token`, payload, headers);
      req.quiet4xx = true;
      res = await HttpClient.send(req);
    } catch (err) {
      const e = err as Error;
      throw new Error(`自动续期请求失败：${e.message}`);
    }
    const text: string = res.text;
    if (text.length === 0) {
      throw new Error(`自动续期返回空响应（HTTP ${res.status}）`);
    }
    let resp: XunleiTokenRefreshResp;
    try {
      resp = JSON.parse(text) as XunleiTokenRefreshResp;
    } catch (err) {
      throw new Error(`自动续期响应无法解析（HTTP ${res.status}）`);
    }
    const accessA: string = strOr(resp.access_token, '');
    const accessB: string = strOr(resp.accessToken, '');
    const newAccess: string = accessA.length > 0 ? accessA : accessB;
    if (newAccess.length === 0) {
      const desc: string = strOr(resp.error_description, '');
      const message: string = strOr(resp.message, '');
      const error: string = strOr(resp.error, '');
      const detail: string = desc.length > 0 ? desc : (message.length > 0 ? message : error);
      throw new Error(`服务端拒绝自动续期（HTTP ${res.status}${detail.length > 0 ? `：${detail}` : ''}）`);
    }
    const refreshA: string = strOr(resp.refresh_token, '');
    const refreshB: string = strOr(resp.refreshToken, '');
    const newRefresh: string = refreshA.length > 0 ? refreshA : (refreshB.length > 0 ? refreshB : refresh);
    XunleiApi.webAccessToken = newAccess;
    XunleiApi.webRefreshToken = newRefresh;
    // 旧 captcha 可能与会话绑定，清缓存让下一次 ensureCaptcha 重新签发
    XunleiApi.captchaToken = '';
    XunleiApi.captchaExpiresAt = 0;
    XunleiApi.captchaDeviceId = '';
    XunleiApi.captchaAction = '';
    if (XunleiApi.currentUserId.length === 0) {
      const sub: string = this.jwtSub(newAccess);
      if (sub.length > 0) {
        XunleiApi.currentUserId = sub;
      }
    }
    // 保持 LoginProfiles.xunleiScript 的 4 段格式；静默写盘，不递增 accountVersion
    const cookie: string = `${newAccess}${XunleiApi.WEB_META_SEPARATOR}${device}` +
      `${XunleiApi.WEB_META_SEPARATOR}${XunleiApi.webCaptchaToken}` +
      `${XunleiApi.WEB_META_SEPARATOR}${newRefresh}`;
    SettingsStore.get().updateCookieQuiet(SharePlatform.XUNLEI, cookie);
    return newAccess;
  }

  /**
   * 网页 deviceId 归一化——与 pan.xunlei.com 自己的算法逐字一致。
   *
   * 来源（static-pan.xunlei.com 打包产物里的 `$()`）：
   * ```js
   * var e = M("deviceid") || <随机 32 位>;      // M() 读 document.cookie
   * return /\./.test(e) && e.length > 32 ? e.split(".")[1].slice(0,32) : e;
   * ```
   * 即 `deviceid` Cookie / `credentials_*.device_id` 形如 `div101.<32位设备号><哈希>`
   * （真机实测 70 字符）时，设备号是**点后前 32 位**。
   *
   * 不归一化会怎样：把 70 字符整串或换成的 XLA_CI 当设备号发给服务端，
   * token 与 captcha 都对不上 → `HTTP 401 unauthenticated` / `HTTP 400 captcha_invalid`。
   * 这个函数对已经是 32 位、不含点号的值是**幂等**的（老凭据不会因此变坏）。
   */
  private static normalizeWebDeviceId(raw: string): string {
    const text: string = raw.trim();
    if (text.indexOf('.') >= 0 && text.length > 32) {
      const segments: string[] = text.split('.');
      if (segments.length > 1 && segments[1].length > 0) {
        return segments[1].substring(0, 32);
      }
    }
    return text;
  }

  /** JWT 的 sub（用户 ID）；解析失败返回空串 */
  private jwtSub(token: string): string {
    const payload: string = this.jwtPayload(token);
    if (payload.length === 0) {
      return '';
    }
    try {
      const claims: XunleiJwtClaims = JSON.parse(payload) as XunleiJwtClaims;
      return strOr(claims.sub, '');
    } catch (err) {
      return '';
    }
  }

  /** JWT payload 文本（base64url，可能缺 padding） */
  private jwtPayload(token: string): string {
    const parts: string[] = token.split('.');
    if (parts.length < 2) {
      return '';
    }
    try {
      let encoded: string = parts[1].replace(/-/g, '+').replace(/_/g, '/');
      while (encoded.length % 4 !== 0) {
        encoded += '=';
      }
      const helper: util.Base64Helper = new util.Base64Helper();
      return utf8Decode(helper.decodeSync(encoded));
    } catch (err) {
      return '';
    }
  }

  // ---------- 解析工具 ----------

  private parseFiles(items: XunleiFileItem[] | undefined): ShareFile[] {
    const out: ShareFile[] = [];
    if (items === undefined || items === null) {
      return out;
    }
    for (let i: number = 0; i < items.length; i++) {
      const item: XunleiFileItem = items[i];
      if (item === undefined || item === null) {
        continue;
      }
      const fid: string = strOr(item.id, '');
      if (fid.length === 0) {
        continue;
      }
      const file: ShareFile = new ShareFile();
      file.fid = fid;
      file.name = strOr(item.name, '');
      file.isDir = strOr(item.kind, '') === 'drive#folder';
      file.size = file.isDir ? 0 : numOr(item.size, 0);
      file.updatedAt = parseTimeMs(item.modified_time);
      // 迅雷缩略图落在自家 CDN，只认客户端 UA（浏览器 UA 会 403）；
      // 本模型的 ShareFile 只存地址，取图时由调用方补 User-Agent: APP_UA
      file.thumbnail = strOr(item.thumbnail_link, '');
      out.push(file);
    }
    return out;
  }

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  async getQuota(cookie: string): Promise<DriveQuota | null> {
    const token = this.tokenOf(cookie);
    if (token.length === 0) {
      return null;
    }
    try {
      const deviceId: string = XunleiDeviceFingerprint.deviceId();
      const text = await this.panCall(
        `${XunleiConstants.PAN_BASE}/drive/v1/about`, token, deviceId, 'GET:/drive/v1/about', '', false);
      const env = JSON.parse(text) as XunleiAboutEnvelope;
      const q = env.data?.quota ?? env.quota;
      if (q === undefined) {
        return null;
      }
      const usedVal = typeof q.usage === 'number' ? q.usage : Number.parseInt(`${q.usage ?? 0}`, 10);
      const totalVal = typeof q.limit === 'number' ? q.limit : Number.parseInt(`${q.limit ?? 0}`, 10);
      return new DriveQuota(Number.isNaN(usedVal) ? 0 : usedVal, Number.isNaN(totalVal) ? 0 : totalVal);
    } catch (e) {
      return null;
    }
  }

  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    const token = this.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录迅雷网盘');
    }
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    const filters = encodeURIComponent('{"phase":{"eq":"PHASE_TYPE_COMPLETE"},"trashed":{"eq":false}}');
    const parentParam = dirId.length > 0 ? `&parent_id=${encodeURIComponent(dirId)}` : '';
    const url = `${XunleiConstants.FILES_URL}?limit=100${parentParam}&filters=${filters}`;
    const text = await this.panCall(url, token, deviceId, 'GET:/drive/v1/files', '', false);
    const resp = JSON.parse(text) as XunleiFilesResp;
    const files = resp.files ?? resp.data?.files;
    return this.parseFiles(files);
  }

  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    const token = this.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录迅雷网盘');
    }
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    return await this.getFileDetail(fid, token, deviceId);
  }

  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    const token = this.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录迅雷网盘');
    }
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    const safeName = name.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const body = `{"kind":"drive#folder","name":"${safeName}","parent_id":"${parentId}"}`;
    await this.panCall(XunleiConstants.FILES_URL, token, deviceId, 'POST:/drive/v1/files', body, false);
  }

  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    const token = this.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录迅雷网盘');
    }
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    const safeName = newName.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    const body = `{"name":"${safeName}"}`;
    await this.panCall(`${XunleiConstants.FILES_URL}/${encodeURIComponent(fid)}`, token, deviceId,
      `PATCH:/drive/v1/files/${fid}`, body, false);
  }

  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    const token = this.tokenOf(cookie);
    if (token.length === 0) {
      throw new Error('请先登录迅雷网盘');
    }
    const deviceId: string = XunleiDeviceFingerprint.deviceId();
    await this.batchDelete(fid, token, deviceId);
  }
}

/** access_token 里的 JWT 声明（只用到 sub） */
interface XunleiJwtClaims {
  sub?: string;
  exp?: number;
}
