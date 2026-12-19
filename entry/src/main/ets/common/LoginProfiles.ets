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

/** 通用移动 UA：适配手机屏幕，避免 PC 登录页缩放过小找不到输入框 */
const MOBILE_UA: string =
  'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/130.0.0.0 Mobile Safari/537.36';

/** 通用桌面 UA：仅少数强依赖桌面版写 localStorage 的平台使用 */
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
          ['https://pan.quark.cn', 'https://drive-pc.quark.cn', 'https://quark.cn'], QUARK_LOGIN_UA, ['__pus=', '__puus='],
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
          DESKTOP_UA, ['UID=', 'SEID='], '', '', '',
          '扫码或账号登录 115；需要 UID + SEID 登录态。');
      case SharePlatform.XUNLEI:
        // 迅雷要额外带「网页 deviceId + 网页 captcha」，否则 pan 接口回 captcha_invalid
        // （表现为「接口错误 验证码无效」）。脚本返回 `token|x|deviceId|captcha`。
        return LoginProfiles.build('https://pan.xunlei.com/', ['https://pan.xunlei.com'],
          DESKTOP_UA, [], LoginProfiles.xunleiScript(), '', '',
          '迅雷的 access_token 存在网页 localStorage（credentials_*），登录完成后会自动读取。');
      case SharePlatform.C139:
        // 不在这里声明必需 Cookie：139 网页版登录后下发的是
        // authorization / auth_token / ORCHES-I-ACCOUNT-ENCRYPT 这一组，
        // 而 Android 端依赖的 Os_SSo_Sid + RMKEY 在网页版经常一个都没有。
        // 声明成必需会让「明明抓到了 1724 字符登录态」被判成未登录，
        // 所以这里交给 C139ApiImpl.checkLogin() 按实际字段判定。
        return LoginProfiles.build('https://yun.139.com/m/#/login',
          ['https://mail.10086.cn', 'https://yun.139.com'], DESKTOP_UA, [],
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
          DESKTOP_UA, ['logged_in=yes'], '', '', '',
          '可选登录 GitHub 账号以提升访问稳定性；公开仓库可免登录直接解析。');
      case SharePlatform.ALIYUN:
        return LoginProfiles.build('https://www.alipan.com/drive', ['https://www.alipan.com'],
          DESKTOP_UA, ['access_token'], LoginProfiles.localStorageScript('token'), '', '',
          '登录阿里云盘后读取本地令牌（token），用于取分享直链。');
      case SharePlatform.TIANYI:
        return LoginProfiles.build('https://cloud.189.cn/web/login.html', ['https://cloud.189.cn'],
          DESKTOP_UA, ['COOKIE_LOGIN_USER='], '', '', '',
          '登录天翼云盘；登录后会自动读取 COOKIE_LOGIN_USER 登录态。');
      case SharePlatform.CTFILE:
        return LoginProfiles.build('https://www.ctfile.com/p/login', ['https://www.ctfile.com'],
          DESKTOP_UA, [], '', '', '',
          '可选登录城通网盘账号；多数公开分享可免登录直接解析。');
      case SharePlatform.FEIJIPAN:
        return LoginProfiles.build('https://www.feijipan.com/', ['https://www.feijipan.com'],
          DESKTOP_UA, [], '', '', '',
          '小飞机网盘公开分享可免登录直接解析。');
      case SharePlatform.WEIYUN:
        return LoginProfiles.build('https://www.weiyun.com/',
          ['https://www.weiyun.com', 'https://weiyun.com', 'https://user.weiyun.com', 'https://share.weiyun.com'],
          DESKTOP_UA, [], '', '', '',
          '使用 QQ / 微信登录腾讯微云，用于取分享直链。');
      case SharePlatform.WOPAN:
        return LoginProfiles.build('https://pan.wo.cn/',
          ['https://pan.wo.cn', 'https://panservice.mail.wo.cn', 'https://wo.cn', 'https://mail.wo.cn',
            'https://id.mail.wo.cn', 'https://uac.10010.com'],
          DESKTOP_UA, [], LoginProfiles.wopanScript(), '', '',
          '登录联通云盘（沃盘）账号。');
      case SharePlatform.PIKPAK:
        return LoginProfiles.build('https://mypikpak.com/drive/', ['https://mypikpak.com'],
          DESKTOP_UA, ['access_token'], LoginProfiles.localStorageScanScript('credentials_'), '', '',
          '登录 PikPak 账号后可转存并获取分享直链。');
      default:
        return LoginProfiles.build('', [], DESKTOP_UA, [], '', '', '', '');
    }
  }

  /**
   * 迅雷专用脚本：返回 `access_token|x|deviceId|x|captchaToken|x|refreshToken`。
   *
   * 为什么不能只取 access_token：网页版 token 必须配**网页** client_id + 网页 deviceId
   * 走网页 captcha 通道，否则 pan 接口回 `captcha_invalid`（真机表现为「接口错误 验证码无效」）。
   * 第 4 段 refreshToken 用于 401 / token 过期后的静默续期（XunleiApi.refreshWebToken），
   * 老凭据只有前 3 段，仍可解析，只是过期后需要重新打开登录页抓一次 refreshToken。
   *
   * deviceId 的取法与 pan.xunlei.com 自己的算法**必须逐字一致**（来源：网页打包产物里的 `$()`）：
   * ```js
   * var e = M("deviceid") || <随机 32 位>;           // M() 读 document.cookie
   * return /\./.test(e) && e.length > 32 ? e.split(".")[1].slice(0,32) : e;
   * ```
   * 即 `deviceid` Cookie 形如 `div101.<32位设备号><哈希>`（实测 70 字符）时取**点后前 32 位**。
   * 老实现是「不是 32 位就换成 XLA_CI」，把设备号换成了另一个 id，真机日志实证：
   * `HTTP 401 unauthenticated`（旧 token）/ `HTTP 400 captcha_invalid`（重登后）。
   *
   * captcha 取自 `captcha_*`（网页自己维护，可能为空，空了就由客户端现签）。
   */
  static xunleiScript(): string {
    return `(function(){try{` +
      `var tok='',dev='',cap='',rtk='',bestExp=-1;` +
      // 多个 credentials_* 并存时取 exp 最大的那个：老实现取「第一个」，
      // 页面里留着一个过期 token 就会一直 401（真机：页面显示已登录、App 判未登录）
      `var expOf=function(t){try{var p=t.split('.')[1];if(!p){return 0;}` +
      `p=p.replace(/-/g,'+').replace(/_/g,'/');while(p.length%4){p=p+'=';}` +
      `var o=JSON.parse(atob(p));return o&&o.exp?Number(o.exp):0;}catch(e){return 0;}};` +
      `for(var i=0;i<window.localStorage.length;i++){` +
      `var k=window.localStorage.key(i);if(!k){continue;}` +
      `if(k.indexOf('credentials_')===0){` +
      `var v=window.localStorage.getItem(k)||'';` +
      `try{var o=JSON.parse(v);` +
      `if(o&&o.access_token){var t=String(o.access_token);var ex=expOf(t);` +
      `if(!tok||ex>bestExp){bestExp=ex;tok=t;dev=String(o.device_id||o.deviceId||'');` +
      `cap=String(o.captcha_token||'');rtk=String(o.refresh_token||o.refreshToken||'');}}}` +
      `catch(e){if(v.length>40&&!tok){tok=v;}}}}` +
      `for(var j=0;j<window.localStorage.length;j++){` +
      `var ck=window.localStorage.key(j);if(!ck){continue;}` +
      `if(ck.indexOf('captcha_')===0){` +
      `var cv=window.localStorage.getItem(ck)||'';` +
      // 网页 SDK 存的是 {token, expires_at}（expires_at = now + (expires_in-30)s）。
      // 老实现不看过期时间，把早已失效的 token 当有效值交出去，服务端必回 captcha_invalid
      // （真机日志：第一次 pan 请求 400 验证码无效，重试自签才通）。
      `try{var co=JSON.parse(cv);var ct=String(co.captcha_token||co.token||'');` +
      `var cx=co.expires_at?Date.parse(co.expires_at):0;` +
      `if(ct&&cx>Date.now()+5000){cap=ct;}}catch(e){}` +
      `if(cap){break;}}}` +
      `if(!dev){var m=document.cookie.match(/(?:^|;\\s*)deviceid=([^;]+)/);` +
      `if(m){dev=decodeURIComponent(m[1]);}}` +
      // ★ 网页规则：div101.「设备号」「哈希」→ 取点后前 32 位（见上方注释里的 $()）
      `if(dev.indexOf('.')>=0&&dev.length>32){var sp=dev.split('.');` +
      `if(sp.length>1&&sp[1].length>0){dev=sp[1].slice(0,32);}}` +
      // 仍不是 32 位才退回 XLA_CI（网页 client 实例 id，只是兜底，不能当主选）
      `if(dev.length!==32){` +
      `var c=document.cookie.match(/(?:^|;\\s*)XLA_CI=([^;]+)/);` +
      `if(c){var cid=decodeURIComponent(c[1]);if(cid.length===32){dev=cid;}}}` +
      `if(!tok){return '';}` +
      `return tok+'|x|'+dev+'|x|'+cap+'|x|'+rtk;` +
      `}catch(e){return '';}})()`;
  }

  /** 联通云盘登录态扫描：兼容 localStorage / sessionStorage / JWT / document.cookie */
  static wopanScript(): string {
    return `(function(){try{` +
      `var storages=[window.localStorage,window.sessionStorage];` +
      `var exact=['accessToken','access_token','wo_token','userToken','Authorization','token','userInfo'];` +
      `for(var s=0;s<storages.length;s++){var st=storages[s];if(!st)continue;` +
      `for(var e=0;e<exact.length;e++){var ev=st.getItem(exact[e]);` +
      `if(ev&&String(ev).length>16&&String(ev)!=='null'&&String(ev)!=='undefined'){` +
      `return 'accessToken='+String(ev);}}` +
      `for(var i=0;i<st.length;i++){var k=st.key(i);if(!k)continue;` +
      `var v=st.getItem(k)||'';` +
      `if(v.length>20&&(v.indexOf('accessToken')>=0||v.indexOf('access_token')>=0||v.indexOf('userToken')>=0||v.indexOf('refreshToken')>=0||v.indexOf('eyJ')>=0)){` +
      `return 'accessToken='+v;}}}` +
      `if(document.cookie&&document.cookie.length>10){return document.cookie;}` +
      `return '';}catch(e){return '';}})()`;
  }

  /** 生成取 localStorage 的脚本：返回字符串（取不到返回空串） */
  static localStorageScript(key: string): string {
    return `(function(){try{var v=window.localStorage.getItem('${key}');` +
      `if(v===null||v===undefined){return '';}return String(v);}catch(e){return '';}})()`;
  }

  /**
   * 按前缀扫描 localStorage，返回第一个匹配键的值。
   *
   * 为什么不用固定 key：迅雷的 `credentials_<clientId>` 里的 clientId 会随网页版本变化
   * （Android 端写死 `credentials_Xp6pAdwyJv9sQuoN`，网页一升级就抓不到，表现为
   * 「明明登录了却显示未登录」）。这里改为扫全量键名，兼容任何 clientId。
   */
  static localStorageScanScript(prefix: string): string {
    return `(function(){try{var p='${prefix}';var out='';` +
      `for(var i=0;i<window.localStorage.length;i++){` +
      `var k=window.localStorage.key(i);` +
      `if(k&&k.indexOf(p)===0){var v=window.localStorage.getItem(k);` +
      `if(v){out=String(v);break;}}}}catch(e){}return out;})()`;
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
