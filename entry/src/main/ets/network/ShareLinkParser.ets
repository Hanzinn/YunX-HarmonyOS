/*
 * YunX (云析) 鸿蒙版 - 分享链接解析
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 逐条对齐 Android 端 data/network/ShareLinkParser.kt 的规则：
 * 从一段分享文案里抠出 URL、识别平台、提取 shareId 与提取码。
 * 改这里之前先看原实现的注释（域名族/边界/口令形式都有踩坑记录）。
 */

import { ParsedShare, SharePlatform } from '../model/Platform';

const URL_RE = new RegExp('https?://[^\\s]+');
const QUARK_RE = new RegExp('pan\\.quark\\.cn/s/([A-Za-z0-9]+)', 'i');
const UC_RE = new RegExp('drive\\.uc\\.cn/s/([A-Za-z0-9]+)', 'i');
const XUNLEI_RE = new RegExp('pan\\.xunlei\\.com/s/([A-Za-z0-9_-]+)', 'i');
const BAIDU_RE = new RegExp('pan\\.baidu\\.com/s/(1[A-Za-z0-9_-]+)', 'i');
const C139_RE = new RegExp('yun\\.139\\.com/shareweb/.*?/w/i/([A-Za-z0-9_-]+)', 'i');
// 123 云盘三种链接形态
const PAN123_RE = new RegExp('123(?:865|pan)\\.(?:com|cn)/s/([A-Za-z0-9]+-[A-Za-z0-9]+)', 'i');
const PAN123_SUB_RE = new RegExp('share\\.123pan\\.cn/123pan/([A-Za-z0-9-]+)', 'i');
const PAN123_SRR_RE = new RegExp('api/srr\\?sk=([A-Za-z0-9-]+)', 'i');
// 115：/s/swXXXX 与口令形式 /swXXXX-pwd/
const PAN115_RE = new RegExp('115(?:cdn|rc)?\\.com/s/(sw[A-Za-z0-9]+)', 'i');
const PAN115_CMD_RE = new RegExp('115(?:cdn|rc)?\\.com/(sw[A-Za-z0-9]{8,})-([A-Za-z0-9]{4,8})', 'i');
const PWD_115_URL_RE = new RegExp('[?&]password=([A-Za-z0-9]+)');
const GUANGYA_RE = new RegExp('guangyapan\\.com/s/([A-Za-z0-9_-]+)', 'i');
const ILANZOU_RE = new RegExp('(?:^|[/.])ilanzou\\.(?:com|net|org|cn)/s/([A-Za-z0-9_-]+)', 'i');
// 蓝奏云域名族：lanzou* / lan[zs]o[ux] / lanzn（2026-10 起在用）
const LANZOU_RE = new RegExp('(?:^|[/.])(?:lanzou[a-z0-9-]*|lan[zs]o[ux]|lanzn)\\.(?:com|net|org|cn)/([A-Za-z0-9]+)', 'i');
const PWD_LANZOU_URL_RE = new RegExp('[?&](?:pwd|pass|passcode|password)=([A-Za-z0-9]+)', 'i');
const PWD_URL_RE = new RegExp('[?&]pwd=([A-Za-z0-9]+)');
const PWD_TEXT_RE = new RegExp('(?:提取码|访问码|密码)[：:]\\s*([A-Za-z0-9]{4,8})');

export class ShareLinkParser {
  /** 从链接或整段分享文案里解析 shareId / 提取码 / 平台；不识别时返回 null */
  static parse(text: string): ParsedShare | null {
    const input = text.trim();
    const urlMatch = URL_RE.exec(input);
    if (urlMatch === null) {
      return null;
    }
    const url = ShareLinkParser.trimUrlTail(urlMatch[0]);

    let m = QUARK_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.QUARK, url);
    }
    m = UC_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.UC, url);
    }
    m = XUNLEI_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.XUNLEI, url);
    }
    m = BAIDU_RE.exec(url);
    if (m !== null) {
      // 百度 surl 不含开头那个 "1"（verify/list 接口用去掉 1 之后的部分）
      return new ParsedShare(ShareLinkParser.removePrefix(m[1], '1'), ShareLinkParser.pwdOf(url, input),
        SharePlatform.BAIDU, url);
    }
    m = C139_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.C139, url);
    }
    m = PAN123_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.PAN123, url);
    }
    m = PAN123_SUB_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.PAN123, url);
    }
    m = PAN123_SRR_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.PAN123, url);
    }
    m = PAN115_RE.exec(url);
    if (m !== null) {
      let pwd = ShareLinkParser.group(PWD_115_URL_RE.exec(url), 1);
      if (pwd.length === 0) {
        pwd = ShareLinkParser.group(PWD_TEXT_RE.exec(input), 1);
      }
      return new ParsedShare(m[1], pwd, SharePlatform.PAN115, url);
    }
    const cmd = PAN115_CMD_RE.exec(url);
    if (cmd !== null) {
      return new ParsedShare(cmd[1], cmd[2], SharePlatform.PAN115, url);
    }
    m = GUANGYA_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.GUANGYA, url);
    }
    m = ILANZOU_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.lanzouPwdOf(url, input), SharePlatform.ILANZOU, url);
    }
    m = LANZOU_RE.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.lanzouPwdOf(url, input), SharePlatform.LANZOU, url);
    }
    if (/^(?:https?:\/\/)?(?:raw\.githubusercontent\.com|github\.com)\/[A-Za-z0-9_.-]+/i.test(url)) {
      return new ParsedShare(url, '', SharePlatform.GITHUB, url);
    }
    m = /(?:alipan\.com|aliyundrive\.com)\/s\/([A-Za-z0-9]+)/i.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.ALIYUN, url);
    }
    m = /cloud\.189\.cn\/(?:web\/share\?code=|t\/)([A-Za-z0-9]+)/i.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.TIANYI, url);
    }
    if (/(?:ctfile\.(?:com|net)|pipipan\.com)\/(?:f|d|dir)\/[A-Za-z0-9_-]+/i.test(url)) {
      return new ParsedShare(url, ShareLinkParser.pwdOf(url, input), SharePlatform.CTFILE, url);
    }
    m = /(?:feijipan\.com|feijix\.com)\/s\/([A-Za-z0-9_-]+)/i.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.FEIJIPAN, url);
    }
    m = /share\.weiyun\.com\/([A-Za-z0-9_-]+)/i.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.WEIYUN, url);
    }
    m = /pan\.wo\.cn\/s\/([A-Za-z0-9_-]+)/i.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.WOPAN, url);
    }
    m = /mypikpak\.(?:com|net)\/s\/([A-Za-z0-9_-]+)/i.exec(url);
    if (m !== null) {
      return new ParsedShare(m[1], ShareLinkParser.pwdOf(url, input), SharePlatform.PIKPAK, url);
    }
    if (/^(?:webdav|dav):\/\//i.test(url)) {
      const httpUrl = url.replace(/^webdav:\/\//i, 'https://').replace(/^dav:\/\//i, 'http://');
      return new ParsedShare(httpUrl, '', SharePlatform.WEBDAV, httpUrl);
    }
    if (/迅雷/.test(input) && /#[A-Za-z0-9_=-]{6,}#|口令|提取码/.test(input)) {
      return new ParsedShare(input.trim(), ShareLinkParser.pwdOf('', input), SharePlatform.XUNLEI, '');
    }
    return null;
  }

  /** 输入串里是否看得到任何受支持的链接（用于输入框即时提示） */
  static recognize(text: string): SharePlatform | null {
    const parsed = ShareLinkParser.parse(text);
    return parsed === null ? null : parsed.platform;
  }

  /**
   * 从整段分享文案里抠出第一条 URL（去掉结尾的中文标点）。
   * 视频站必须用纯 URL 发请求：整段文案带上中文/空格会被平台判成非法地址。
   */
  static extractUrl(text: string): string {
    const m = URL_RE.exec(text.trim());
    if (m === null) {
      return '';
    }
    return ShareLinkParser.trimUrlTail(m[0]);
  }

  private static trimUrlTail(url: string): string {
    const tail = '。，,；;)]}\'"';
    let end = url.length;
    while (end > 0 && tail.indexOf(url.charAt(end - 1)) >= 0) {
      end--;
    }
    return url.substring(0, end);
  }

  private static group(m: RegExpExecArray | null, index: number): string {
    if (m === null || m.length <= index) {
      return '';
    }
    return m[index];
  }

  private static pwdOf(url: string, text: string): string {
    const inUrl = ShareLinkParser.group(PWD_URL_RE.exec(url), 1);
    if (inUrl.length > 0) {
      return inUrl;
    }
    return ShareLinkParser.group(PWD_TEXT_RE.exec(text), 1);
  }

  private static lanzouPwdOf(url: string, text: string): string {
    const inUrl = ShareLinkParser.group(PWD_LANZOU_URL_RE.exec(url), 1);
    if (inUrl.length > 0) {
      return inUrl;
    }
    return ShareLinkParser.group(PWD_TEXT_RE.exec(text), 1);
  }

  private static removePrefix(s: string, prefix: string): string {
    return s.startsWith(prefix) ? s.substring(prefix.length) : s;
  }
}
