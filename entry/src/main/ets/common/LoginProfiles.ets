/*
 * YunX (云析) 鸿蒙版 - 平台登录参数表
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 为什么需要这张表：
 * 各平台的「登录态」形态并不一致——多数是网页 Cookie，但 123 云盘把登录令牌放在
 * localStorage.authorToken，迅雷把 access_token 放在 localStorage.credentials_<clientId>，
 * 微信登录/扫码后页面还会跳好几个域。只抓 Cookie 就会出现两种情况：
 *   1. 页面刚加载完（甚至没登录）就抓到一堆无关 Cookie（_ga / __bid_n 之类），
 *      误判「登录成功」，实际令牌根本没拿到；
 *   2. 登录成功但令牌不在 Cookie 域里，抓回来的是半份登录态，后续接口全部 401。
 * 所以这里按平台声明：登录页、要抓的域（可多个）、UA、需要额外执行的 JS 取令牌脚本、
 * 以及「怎么算真的登录了」的最小判定。LoginSheet 只按这张表干活。
 */

import { SharePlatform } from '../model/Platform';

/** 通用桌面 UA：登录页都是 PC 页，移动 UA 会被引导到「下载 App」页 */
const DESKTOP_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/130.0.0.0 Safari/537.36';

/** 夸克登录页必须是夸克 PC 客户端 UA，否则只出下载引导 */
const QUARK_LOGIN_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/130.0.0.0 Safari/537.36 QuarkPC/6.0.8.649';

/** 登录参数：一个平台一条 */
export class LoginProfile {
  /** 登录页地址 */
  url: string = '';
  /** 要抓 Cookie 的域（按顺序 fetchCookie，同名取第一个非空值） */
  domains: string[] = [];
  /** 内嵌 Web 的 UA */
  userAgent: string = DESKTOP_UA;
  /**
   * 额外执行的取令牌脚本（返回字符串）。用于登录态不在 Cookie 里的平台：
   * 123 = localStorage.authorToken，迅雷 = localStorage.credentials_<clientId>。
   */
  script: string = '';
  /** 脚本返回值里要取的 JSON 字段（为空表示整串就是令牌） */
  scriptField: string = '';
  /** 存入 SettingsStore 时加的字段名前缀，如 123 的 "authorToken=" */
  scriptPrefix: string = '';
  /** 「看起来像登录了」的 Cookie 字段（缺一即视为未登录；空数组表示只靠接口校验） */
  cookieKeys: string[] = [];
  /** 登录页说明文案 */
  hint: string = '';
}

export class LoginProfiles {
  static of(platform: SharePlatform): LoginProfile {
    switch (platform) {
      case SharePlatform.QUARK:
        return LoginProfiles.build('https://pan.quark.cn/?fr=pc&platform=pc',
          ['https://pan.quark.cn'], QUARK_LOGIN_UA, ['__pus=', '__puus='],
          '', '', '',
          '用夸克账号扫码或手机号登录；登录成功后会自动读取登录态。');
      case SharePlatform.UC:
        return LoginProfiles.build('https://drive.uc.cn/', ['https://drive.uc.cn', 'https://fast.uc.cn'],
          DESKTOP_UA, ['__puus='], '', '', '',
          '用 UC 账号登录；登录成功后会自动读取登录态。');
      case SharePlatform.BAIDU:
        return LoginProfiles.build('https://pan.baidu.com/', ['https://pan.baidu.com', 'https://passport.baidu.com'],
          DESKTOP_UA, ['BDUSS='], '', '', '',
          '扫码或账号登录百度网盘；需要 BDUSS 登录态。');
      case SharePlatform.PAN123:
        return LoginProfiles.build('https://www.123pan.com/', ['https://www.123pan.com', 'https://www.123865.com'],
          DESKTOP_UA, [], LoginProfiles.localStorageScript('authorToken'), '', 'authorToken=',
          '123 云盘的登录令牌存在网页 localStorage（authorToken），不走 Cookie，因此必须等页面完全加载后再点保存。');
      case SharePlatform.PAN115:
        return LoginProfiles.build('https://115.com/', ['https://115.com', 'https://webapi.115.com'],
          DESKTOP_UA, ['UID=', 'CID='], '', '', '',
          '扫码或账号登录 115；需要 UID + CID 登录态。');
      case SharePlatform.XUNLEI:
        return LoginProfiles.build('https://pan.xunlei.com/', ['https://pan.xunlei.com'],
          DESKTOP_UA, [], LoginProfiles.localStorageScript('credentials_Xp6pAdwyJv9sQuoN'), 'access_token', '',
          '迅雷的 access_token 存在网页 localStorage（credentials_*），登录完成后会自动读取。');
      case SharePlatform.C139:
        return LoginProfiles.build('https://yun.139.com/m/#/login',
          ['https://mail.10086.cn', 'https://yun.139.com'], DESKTOP_UA, ['Os_SSo_Sid='],
          '', '', '',
          '用移动账号登录和彩云；令牌分散在 mail.10086.cn 与 yun.139.com 两个域，会合并抓取。');
      case SharePlatform.GUANGYA:
        return LoginProfiles.build('https://www.guangyapan.com/', ['https://www.guangyapan.com'],
          DESKTOP_UA, [], '', '', '',
          '光鸭网盘的登录态是 access token，请在网页登录后手动复制到设置页（暂未做自动抓取）。');
      case SharePlatform.LANZOU:
        return LoginProfiles.build('https://pc.woozooo.com/mydisk.php', ['https://pc.woozooo.com'],
          DESKTOP_UA, [], '', '', '',
          '账号登录蓝奏云；登录后会读取 Cookie。');
      case SharePlatform.ILANZOU:
        return LoginProfiles.build('https://www.ilanzou.com/', ['https://www.ilanzou.com'],
          DESKTOP_UA, [], '', '', '',
          '账号登录蓝奏云优享版；登录后会读取 Cookie。');
      case SharePlatform.GITHUB:
        return LoginProfiles.build('https://github.com/login', ['https://github.com'],
          DESKTOP_UA, ['logged_in='], '', '', '',
          '可选登录 GitHub 账号以提升访问稳定性；公开仓库可免登录直接解析。');
      case SharePlatform.ALIYUN:
        return LoginProfiles.build('https://www.alipan.com/drive', ['https://www.alipan.com'],
          DESKTOP_UA, [], LoginProfiles.localStorageScript('token'), '', '',
          '登录阿里云盘后读取本地令牌（token），用于取分享直链。');
      case SharePlatform.TIANYI:
        return LoginProfiles.build('https://cloud.189.cn/web/login', ['https://cloud.189.cn'],
          DESKTOP_UA, ['COOKIE_LOGIN_USER='], '', '', '',
          '登录天翼云盘；登录后会自动读取 COOKIE_LOGIN_USER 登录态。');
      case SharePlatform.CTFILE:
        return LoginProfiles.build('https://www.ctfile.com/p/login', ['https://www.ctfile.com'],
          DESKTOP_UA, [], '', '', '',
          '可选登录城通网盘账号；多数公开分享可免登录直接解析。');
      default:
        return LoginProfiles.build('', [], DESKTOP_UA, [], '', '', '', '');
    }
  }

  /** 生成取 localStorage 的脚本：返回字符串（取不到返回空串） */
  static localStorageScript(key: string): string {
    return `(function(){try{var v=window.localStorage.getItem('${key}');` +
      `if(v===null||v===undefined){return '';}return String(v);}catch(e){return '';}})()`;
  }

  private static build(url: string, domains: string[], userAgent: string, cookieKeys: string[],
    script: string, scriptField: string, scriptPrefix: string, hint: string): LoginProfile {
    const p = new LoginProfile();
    p.url = url;
    p.domains = domains;
    p.userAgent = userAgent;
    p.cookieKeys = cookieKeys;
    p.script = script;
    p.scriptField = scriptField;
    p.scriptPrefix = scriptPrefix;
    p.hint = hint;
    return p;
  }
}
