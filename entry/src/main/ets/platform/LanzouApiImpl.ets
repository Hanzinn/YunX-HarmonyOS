/*
 * YunX (云析) 鸿蒙版 - 蓝奏云（lanzou*）网盘实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端（只读参考）：
 * - data/network/LanzouApi.kt                 分享页 HTML 解析 / filemoreajax 列目录 / ajaxm 取链 / acw_sc__v2
 * - data/network/LanzouConstants.kt           域名族、UA、个人盘端点、分页上限
 * - data/repository/LanzouResolveRepository.kt 会话缓存与「需要提取码」判定
 *
 * 只移植解析主链路：checkLogin / loginUrl / cookieDomain / resolveShare / listDir / getDownloadUrl。
 * 省略（见各方法注释）：账号密码登录（accounts.woozooo.com 的 uselogin + acw_sc__v2 重试链）、
 * 个人盘 doupload.php 的全部 task（列目录 / 新建 / 改名 / 移动 / 删除 / 分享创建）、
 * 上传（html5up.php）、配额、缩略图、转存（蓝奏云本就不支持转存）、HEAD 探测。
 *
 * 协议要点（与 Android 端逐条对齐，别随手改）：
 * - 匿名分享链路：分享页 HTML → 同源 iframe 下载页 → ajaxm/ajaxfile.php 取 dom+url →
 *   `{dom}/file/{url}` 跳转页（下载节点要求 Cookie down_ip=1、Referer=分享站点根）；
 * - 文件夹分享走 `filemoreajax.php`（参数 lx/fid/t/k/pwd/pg），返回的成员 id 可能是
 *   `iXXXX?...`（带签名），取链前必须二次落地该成员页，否则拿不到 sign；
 * - 是否需要提取码看**页面本身**（`function down_p(` / `请输入密码` 等），不能只看用户填没填；
 * - 域名族 lanzou* / lan[zs]o[ux] / lanzn，后缀 com/net/org/cn。
 */

import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { NetdiskApi } from './NetdiskApi';

/** 蓝奏云常量（对齐 Android 端 LanzouConstants.kt） */
class LanzouConstants {
  /** 网页版 UA：非浏览器 UA 会被直接返回空白页或人机校验页 */
  static readonly WEB_UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/131.0.0.0 Safari/537.36';

  /** 个人盘页面（取 uid/vei 校验登录态、也是 WebView 登录入口） */
  static readonly MYDISK_URL: string = 'https://pc.woozooo.com/mydisk.php';
  static readonly MYDISK_FILES_URL: string = 'https://pc.woozooo.com/mydisk.php?item=files&action=index';
  static readonly ORIGIN: string = 'https://pc.woozooo.com';

  /** 登录页地址（内嵌 Web 组件打开，登录后由页面抓 Cookie） */
  static readonly LOGIN_URL: string = 'https://pc.woozooo.com/mydisk.php';

  /** Cookie 归属域名（pc.woozooo.com / accounts.woozooo.com 都挂在 woozooo.com 下） */
  static readonly COOKIE_DOMAIN: string = 'woozooo.com';

  /**
   * 调用方只给裸 shareId（链接里没带域名）时用的站点。
   * 真实分享链接一律带完整地址，这里只是兜底；域名族判定见 HOST_RE。
   */
  static readonly DEFAULT_SHARE_BASE: string = 'https://pan.lanzoui.com';

  /** 下载节点要求的 Cookie（文档 §A4：不带它会拿到 403/校验页） */
  static readonly DOWN_IP_COOKIE: string = 'down_ip=1';

  /** 文件夹分页上限（原 500，移动端收敛到 100 页仍远大于真实分享，防异常死循环） */
  static readonly MAX_FOLDER_PAGES: number = 100;

  /** 单页最多重试次数（zt=4「太频繁」时只退避重试同一页） */
  static readonly MAX_RETRIES: number = 2;

  /** 翻页间隔：蓝奏对连续分页极敏感（正常翻页 250ms，重试 600ms×(n+1)） */
  static readonly PAGE_DELAY_MS: number = 250;
  static readonly RETRY_DELAY_MS: number = 600;

  /** 「验证并下载」确认页要 2 秒后才认提交（与原实现一致） */
  static readonly VERIFY_DELAY_MS: number = 2000;

  /** 分享页 / 接口响应体长度上限，超过即视为异常页 */
  static readonly MAX_HTML_LENGTH: number = 2000000;

  /** 取链探测最多循环几轮（跳转 / 人机校验 / 确认页各占一轮） */
  static readonly MAX_PROBE_ROUNDS: number = 6;

  /**
   * 域名族：lanzou*、lan[zs]o[ux]、lanzn，后缀 com/net/org/cn。
   * ★ 必须与 network/ShareLinkParser.ets 里 LANZOU_RE 的域名族保持一致。
   */
  static readonly HOST_RE: RegExp =
    new RegExp('^(?:[a-z0-9-]+\\.)*(?:lanzou[a-z]?|lan[zs]o[ux]|lanzn)\\.(?:com|net|org|cn)$', 'i');

  /** 分享页里的同源 iframe（新版下载页在 iframe 里） */
  static readonly IFRAME_RE: RegExp = new RegExp('<iframe[^>]+src=["\']([^"\']+)["\']', 'i');

  /** 页面里直接给出的取链端点（新版模板：`url : '/ajaxm.php?file=123'`） */
  static readonly AJAX_IN_PAGE_RE: RegExp = new RegExp('(?:ajaxm|ajaxfile)\\.php\\?file=(\\d+)');

  /** `<input name="file" value="123">` 形态的文件号 */
  static readonly FILE_INPUT_RE: RegExp = new RegExp('name=["\']file["\'][^>]*value=["\'](\\d+)["\']', 'i');

  /** 兜底的 `file=123` */
  static readonly FILE_ANY_RE: RegExp = new RegExp('file=(\\d+)');

  /**
   * 脚本里显式给出的取链地址（可能跨域到 apifile.woozooo.com）。
   * 取值在**第 1 组**：`url : '/ajaxm.php?file=123'`、`'url':'./ajaxfile.php?file=8&x=1'` 都能命中。
   */
  static readonly SCRIPT_AJAX_RE: RegExp =
    new RegExp('[\'"]?url[\'"]?\\s*:\\s*[\'"]([^\'"]*ajax(?:m|file)\\.php\\?file=\\d+[^\'"]*)[\'"]');

  /** 绝对地址形态的取链端点 */
  static readonly ABS_AJAX_RE: RegExp = new RegExp('https?://[^\'"\\s]+/(?:ajaxm|ajaxfile)\\.php\\?file=\\d+');

  /** 页面标题 */
  static readonly TITLE_RE: RegExp = new RegExp('<title>([^<]*)</title>', 'i');

  /** 旧版单文件页的文件名容器 `<div class="n">名字</div>` */
  static readonly NAME_DIV_RE: RegExp = new RegExp('class=["\']n["\']>([^<]+)<', 'i');

  /** 旧版单文件页的 `var filename = '...'` */
  static readonly FILE_NAME_VAR_RE: RegExp = new RegExp('var\\s+filename\\s*=\\s*[\'"]([^\'"]+)[\'"]');

  /** 页面展示大小（「文件大小：1.5 M」） */
  static readonly DISPLAY_SIZE_RE: RegExp =
    new RegExp('(?:文件大小|大小)\\s*[:：]\\s*([\\d.]+)\\s*([KMGT]?)(?:i?B)?', 'i');

  /** 数字 + 单位的体积串（`1.5 M`），filemoreajax 的 size 字段就是这个格式 */
  static readonly SIZE_UNIT_RE: RegExp = new RegExp('([\\d.]+)\\s*([KMGT]?)', 'i');

  /** Content-Range 里的总长度（`bytes 0-0/12345`） */
  static readonly CONTENT_RANGE_TOTAL_RE: RegExp = new RegExp('/(\\d+)\\s*$');

  /** acw_sc__v2 人机校验页里的 arg1（40 位十六进制） */
  static readonly ARG1_RE: RegExp = new RegExp('\\barg1\\s*=\\s*\'([0-9A-Fa-f]{40})\'');

  /** 个人盘页面里的 uid（`url:'/doupload.php?uid=4133097'`） */
  static readonly UID_RE: RegExp = new RegExp('uid[\'"]?\\s*[=:]\\s*[\'"]?(\\d{1,20})');

  /** 个人盘页面里的 vei（base64，含 + / =） */
  static readonly VEI_RE: RegExp = new RegExp('vei[\'"]?\\s*[=:]\\s*[\'"]?([A-Za-z0-9_\\-+/=]{1,256})');

  /**
   * 「验证并下载」确认页里的 data 对象（可含一层嵌套）。
   * 只用 'g'：`[^{}]` 本身就能跨行匹配，不依赖 dotAll（原实现用 DOT_MATCHES_ALL，效果等价）。
   */
  static readonly VERIFY_DATA_RE: RegExp = new RegExp('data\\s*:\\s*\\{([^{}]*(?:\\{[^{}]*\\}[^{}]*)*)\\}', 'g');

  /** 确认页 data 里的 file / sign */
  static readonly VERIFY_FILE_RE: RegExp = new RegExp('[\'"]?file[\'"]?\\s*:\\s*[\'"]([^\'"]+)[\'"]');
  static readonly VERIFY_SIGN_RE: RegExp = new RegExp('[\'"]?sign[\'"]?\\s*:\\s*[\'"]([^\'"]+)[\'"]');

  /**
   * 确认页里出现的 `ajax.php` 端点（相对或绝对）。
   *
   * ★ 不能写死 `{下载节点}/ajax.php`：新版节点（`developer*.lanrar.com`）把验证接口
   *   放在**另一个域**（如 `apifile2.woozooo.com`），写死会 404
   *   （真机日志：`HTTP 404 POST developer4.lanrar.com` → 「验证服务返回了无法识别的内容」）。
   */
  static readonly AJAX_PHP_RE: RegExp = new RegExp('[\'"]([^\'"\\s]*ajax\\.php[^\'"\\s]*)[\'"]', 'i');

  /** 确认页里可能的 `<form action="…">` 提交地址 */
  static readonly FORM_ACTION_RE: RegExp = new RegExp('<form[^>]*action=["\']([^"\']+)["\']', 'i');

  /** 确认页里 `url : '…php…'` / `var url = '…php…'` 形态的提交地址（不限于 ajax.php 命名） */
  static readonly PAGE_URL_RE: RegExp = new RegExp('[\'"]?url[\'"]?\\s*[:=]\\s*[\'"]([^\'"]+)[\'"]');

  /** 绝对 URL 的前缀（scheme://host[:port]） */
  static readonly ORIGIN_RE: RegExp = new RegExp('^([a-zA-Z][a-zA-Z0-9+.\\-]*)://([^/?#]+)');

  /** 纯数字（拼兜底 fileId 时用） */
  static readonly DIGITS_RE: RegExp = new RegExp('^\\d+$');
}

/** filemoreajax 返回的一行（字段名与站点 JSON 一致） */
interface LanzouFileItem {
  /** 成员 id：可能是纯数字，也可能是 `iXXXX?签名参数` */
  id?: string;
  name?: string;
  /** 完整文件名（带后缀），优先于 name */
  name_all?: string;
  /** 展示体积（`1.5 M`） */
  size?: string;
  time?: string;
}

/** ajaxm.php / ajaxfile.php / filemoreajax.php 的通用响应 */
interface LanzouAjaxResp {
  /** 1=成功 2=没有更多/列表结束 3=提取码错误 4=太频繁 */
  zt?: number | string;
  /** 失败时的提示文案 */
  inf?: string;
  /** 取链成功后的下载节点（`https://xxx.lanzou?.com`） */
  dom?: string;
  /** 取链成功后的文件跳转键（拼成 `{dom}/file/{url}`） */
  url?: string;
  /** 列目录：文件数组；失败时可能是提示字符串 */
  text?: LanzouFileItem[] | string;
}

/** 个人盘登录态参数（文档 §B1），仅用于 checkLogin 校验 Cookie 是否仍可用 */
class LanzouLoginParams {
  uid: string = '';
  vei: string = '';
}

/** 文件夹分页参数（文档 §A7） */
class LanzouFolderParams {
  lx: string = '';
  fid: string = '';
  t: string = '';
  k: string = '';
}

/** 分享内文件引用：fid 是裸 id，token 是成员页地址（文件夹成员取链时必须二次落地） */
class LanzouFileRef {
  fid: string = '';
  name: string = '';
  size: number = 0;
  updatedAt: number = 0;
  /** 成员页绝对地址；空串表示用分享页本身取链 */
  token: string = '';
}

/** 分享页解析结果（对应 Android 端 LanzouSharePage） */
class LanzouSharePage {
  /** 分享页绝对地址（去 fragment、去尾斜杠后的规范化地址） */
  shareUrl: string = '';
  /** 站点根（scheme://host），拼 iframe / filemoreajax 用 */
  baseUrl: string = '';
  /** 分享短码（链接最后一段） */
  shareKey: string = '';
  title: string = '';
  isFolder: boolean = false;
  needsPwd: boolean = false;
  /** 提取码（空串表示无）；也是 pwdId 的一部分 */
  pwd: string = '';
  /** 分享页里能拿到的取链文件号（文件夹分享通常为空） */
  fileId: string = '';
  /** 分享页 HTML（单文件分享取链直接用它） */
  html: string = '';
  folderParams: LanzouFolderParams | null = null;
  files: LanzouFileRef[] = [];

  /**
   * 会话标识：`<分享地址>|<提取码>`。
   * NetdiskApi 的 listDir / getDownloadUrl 不会回传 pwd，所以提取码必须编码进 pwdId，
   * 否则需要提取码的文件夹分享第二次调用就列不出目录（与 Pan123 的 pwdId 约定一致）。
   */
  pwdId(): string {
    return `${this.shareUrl}|${this.pwd}`;
  }
}

/** 某个域下的 Cookie 罐（down_ip / acw_sc__v2 这些必须原样回带） */
class LanzouHostCookie {
  host: string = '';
  values: Record<string, string> = {};
}

/**
 * 按域记录 Cookie。
 * 对齐原实现的 cookieJar：蓝奏下发 down_ip / acw_sc__v2 后，后续同域请求必须带上，
 * 否则下载节点会反复给人机校验页。
 */
class LanzouCookieJar {
  private hosts: LanzouHostCookie[] = [];

  set(host: string, name: string, value: string): void {
    if (host.length === 0 || name.length === 0) {
      return;
    }
    let slot: LanzouHostCookie | null = null;
    for (let i = 0; i < this.hosts.length; i++) {
      if (this.hosts[i].host === host) {
        slot = this.hosts[i];
        break;
      }
    }
    if (slot === null) {
      slot = new LanzouHostCookie();
      slot.host = host;
      this.hosts.push(slot);
    }
    slot.values[name] = value;
  }

  /** 该域下所有 Cookie 拼成的头；没有则空串 */
  header(host: string): string {
    for (let i = 0; i < this.hosts.length; i++) {
      if (this.hosts[i].host !== host) {
        continue;
      }
      const values: Record<string, string> = this.hosts[i].values;
      const keys: string[] = Object.keys(values);
      const parts: string[] = [];
      for (let k = 0; k < keys.length; k++) {
        parts.push(`${keys[k]}=${values[keys[k]]}`);
      }
      return parts.join('; ');
    }
    return '';
  }

  /** 合并「域内 Cookie」与调用方追加的 Cookie 串（如 down_ip=1） */
  merged(host: string, extra: string): string {
    const parts: string[] = [];
    const inJar: string = this.header(host);
    if (inJar.length > 0) {
      parts.push(inJar);
    }
    const trimmed: string = extra.trim();
    if (trimmed.length > 0) {
      parts.push(trimmed);
    }
    return parts.join('; ');
  }
}

/** 取链探测结果 */
class LanzouProbe {
  /** 可下载地址（鸿蒙 http 不回传 302 之后的终址，见 probeDownload 注释） */
  url: string = '';
  size: number = -1;
}

/**
 * 蓝奏云（NetdiskApi 实现）。
 *
 * 分享解析完全是匿名的：cookie 只影响个人盘（本移植未接入），
 * 因此 checkLogin 在 cookie 为空时返回 true（匿名可用），非空时才去个人盘验证。
 */
export class LanzouApi implements NetdiskApi {
  // ---------- 实例状态 ----------

  /** 按域 Cookie 罐（down_ip / acw_sc__v2） */
  private jar: LanzouCookieJar = new LanzouCookieJar();

  /** 分享页缓存（进程内 LRU-ish，最多 PAGE_CACHE_LIMIT 条） */
  private pages: LanzouSharePage[] = [];

  /** 缓存条数上限：一份分享的 HTML 可能几百 KB，别无限攒着 */
  private static readonly PAGE_CACHE_LIMIT: number = 4;

  // ---------- NetdiskApi ----------

  platform(): SharePlatform {
    return SharePlatform.LANZOU;
  }

  loginUrl(): string {
    return LanzouConstants.LOGIN_URL;
  }

  cookieDomain(): string {
    return LanzouConstants.COOKIE_DOMAIN;
  }

  /**
   * 登录态校验。
   * - cookie 为空：蓝奏分享解析是匿名的，返回 true（不强制登录）；
   * - cookie 非空：访问个人盘文件页，页面里取得到 uid/vei 才算登录态可用（对齐 fetchLoginParams）。
   * 网络异常一律按「不可用」返回 false（原实现同样是 runCatching，不把异常抛给 UI）。
   */
  async checkLogin(cookie: string): Promise<boolean> {
    const credential: string = cookie.trim();
    if (credential.length === 0) {
      return true;
    }
    try {
      const params: LanzouLoginParams = await this.fetchLoginParams(credential);
      return params.uid.length > 0 && params.vei.length > 0;
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`蓝奏云登录态校验失败：${e.message}`);
      return false;
    }
  }

  /**
   * 打开分享：落地分享页 → 判提取码 / 文件夹 → 列根目录。
   * pwd 为空但页面要求提取码时直接报错（对齐 LanzouResolveRepository.createSession）。
   */
  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const page: LanzouSharePage = await this.loadPage(shareId, pwd.trim());
    const detail: ShareDetail = new ShareDetail();
    detail.platform = SharePlatform.LANZOU;
    detail.shareId = page.shareKey;
    detail.pwdId = page.pwdId();
    detail.title = page.title;
    detail.files = LanzouApi.toShareFiles(page);
    return detail;
  }

  /**
   * 列出目录内容。
   *
   * 蓝奏的分享页只暴露**一层**文件列表（filemoreajax 只按 pg 翻页，没有子目录参数），
   * 所以 dirId 在协议层没有对应参数——原实现 listShareFolder(page, pwd, dirFid) 的 dirFid
   * 也是完全没用到。这里保持同样行为：传任何 dirId 都返回分享根目录的文件列表。
   */
  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const page: LanzouSharePage = await this.ensurePage(shareId, pwdId);
    if (page.isFolder) {
      if (page.folderParams === null) {
        throw new Error('蓝奏云分享页缺少文件夹分页参数，无法列出目录');
      }
      page.files = await this.listFolderFiles(page);
    }
    return LanzouApi.toShareFiles(page);
  }

  /**
   * 取下载直链（匿名）。
   * 流程对齐 getShareDownloadLink：
   * 成员页二次落地 → 同源 iframe → ajaxm/ajaxfile 取 dom+url → `{dom}/file/{url}` 探测。
   */
  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const page: LanzouSharePage = await this.ensurePage(shareId, pwdId);
    const ref: LanzouFileRef | null = LanzouApi.findRef(page, fid.trim());

    // 文件夹分享的成员页里才有该文件的下载参数（ajaxm?file=N / sign），必须二次落地
    const memberUrl: string = ref === null ? '' : ref.token;
    let referer: string = memberUrl.length > 0 ? memberUrl : page.shareUrl;
    let html: string = page.html;
    if (memberUrl.length > 0) {
      html = await this.fetchShareHtml(memberUrl);
    }

    // A2：同源 iframe 下载页（跨域 iframe 直接判为异常页，原实现同样拒绝）
    const iframeSrc: string = LanzouApi.group(LanzouConstants.IFRAME_RE.exec(html), 1).trim();
    if (iframeSrc.length > 0) {
      const iframeUrl: string = LanzouApi.absolutize(page.baseUrl, iframeSrc);
      const iframeHost: string = LanzouApi.hostOf(iframeUrl);
      if (iframeHost.length === 0) {
        throw new Error('蓝奏云下载页地址无效');
      }
      if (iframeHost.toLowerCase() !== LanzouApi.hostOf(referer).toLowerCase()) {
        throw new Error('蓝奏云下载页与分享页不同源，已中止解析');
      }
      html = await this.fetchText(iframeUrl, referer, '');
      referer = iframeUrl;
    }

    // A3：文件号。优先从当前 HTML 里取（成员页有它自己的 file=N），最后才回退分享页解析结果
    let fileId: string = LanzouApi.group(LanzouConstants.AJAX_IN_PAGE_RE.exec(html), 1);
    if (fileId.length === 0) {
      fileId = LanzouApi.group(LanzouConstants.FILE_ANY_RE.exec(html), 1);
    }
    if (fileId.length === 0) {
      fileId = page.fileId;
    }
    if (fileId.length === 0 && ref !== null && LanzouConstants.DIGITS_RE.test(ref.fid)) {
      fileId = ref.fid;
    }
    if (fileId.length === 0) {
      throw new Error('蓝奏云分享页里没有找到文件参数，无法获取下载地址');
    }

    // 是否需要提取码看页面本身：不需要密码的分享被塞进 p/kd 分支会直接失败
    const passwordRequired: boolean = page.needsPwd || html.indexOf('function down_p(') >= 0;
    const pwd: string = page.pwd.trim();
    if (passwordRequired && pwd.length === 0) {
      throw new Error('该分享需要提取码，请填写提取码后重试');
    }
    const withPwd: boolean = passwordRequired && pwd.length > 0;

    const ajaxUrl: string = LanzouApi.resolveAjaxUrl(html, page.baseUrl, fileId, withPwd);

    // 新版把参数放在 data:{action:'downprocess',sign:…} 里，旧版才是 var sign / wp_sign
    const downData: Record<string, string> = LanzouApi.downProcessData(html);
    let sign: string = LanzouApi.mapGet(downData, 'sign');
    if (sign.length === 0) {
      sign = LanzouApi.jsVar(html, 'wp_sign');
    }
    if (sign.length === 0) {
      sign = LanzouApi.jsVar(html, 'sign');
    }
    if (sign.length === 0) {
      sign = LanzouApi.inputValue(html, 'sign');
    }
    if (sign.length === 0) {
      throw new Error('蓝奏云下载参数缺失（sign），无法获取下载地址');
    }
    const fields: string[][] = [];
    fields.push(['action', 'downprocess']);
    fields.push(['sign', sign]);
    if (withPwd) {
      fields.push(['p', pwd]);
      fields.push(['kd', '1']);
    } else {
      // 无密码协议：signs/websignkey 来自 ajaxdata（或 data 对象），websign 原样透传，kd 固定 1。
      // ★ websignkey 缺失不再本地报错：新版分享页的无密码分支只带 `action/sign/kd`
      //   （页面里根本没有 websignkey），本地凭空判「参数缺失」会把本来能取链的分享挡死；
      //   缺就不传，让服务端判定——真失败会回 zt=0 + inf，照样能翻成中文错误。
      const ajaxData: string = LanzouApi.firstNonBlank2(LanzouApi.jsVar(html, 'ajaxdata'),
        LanzouApi.mapGet(downData, 'signs'));
      let key: string = LanzouApi.mapGet(downData, 'websignkey');
      if (key.length === 0) {
        key = ajaxData;
      }
      if (key.length === 0) {
        key = LanzouApi.jsVar(html, 'websignkey');
      }
      if (key.length === 0) {
        key = LanzouApi.inputValue(html, 'websignkey');
      }
      if (ajaxData.length > 0) {
        fields.push(['signs', ajaxData]);
      }
      if (key.length > 0) {
        fields.push(['websignkey', key]);
      }
      let websign: string = LanzouApi.mapGet(downData, 'websign');
      if (websign.length === 0) {
        websign = LanzouApi.jsVar(html, 'websign');
      }
      fields.push(['websign', websign]);
      fields.push(['kd', '1']);
      fields.push(['ves', '1']);
    }

    const ajaxBody: string = await this.postForm(ajaxUrl, fields, referer, page.baseUrl, '');
    const ajaxJson: LanzouAjaxResp = LanzouApi.parseAjax(ajaxBody);
    LanzouApi.validateAjax(ajaxJson);

    const dom: string = LanzouApi.str(ajaxJson.dom).trim();
    const rel: string = LanzouApi.str(ajaxJson.url).trim();
    if (dom.length === 0 || rel.length === 0 || rel.startsWith('/') || rel.indexOf('://') >= 0) {
      throw new Error('蓝奏云解析失败：未返回有效的下载节点');
    }
    const domOrigin: string = LanzouApi.originOf(dom.indexOf('://') >= 0 ? dom : `https://${dom}`);
    if (domOrigin.length === 0) {
      throw new Error('蓝奏云解析失败：下载节点地址无效');
    }
    const jumpUrl: string = `${domOrigin}/file/${rel}`;
    const probe: LanzouProbe = await this.probeDownload(jumpUrl, page.baseUrl);

    // 真实文件名只有取链接口才会下发：单文件分享的页面标题常常只是占位（实测就是「文件」），
    // 所以 zt=1 时以 inf 为准，其次才是分享页里拿到的名字
    const inf: string = LanzouApi.str(ajaxJson.inf).trim();
    let name: string = inf;
    if (name.length === 0 && ref !== null) {
      name = ref.name;
    }
    if (name.length === 0) {
      name = page.title;
    }

    // 直链落在下载节点域名上：Referer 与 Cookie 都必须按**直链自己的域**算。
    // 写分享页域会被 CDN 判盗链（403 / 二次校验页）；只带 down_ip 会缺 acw_sc__v2。
    const dlHost: string = LanzouApi.hostOf(probe.url);
    const dlOrigin: string = LanzouApi.originOf(probe.url);
    const dlHeaders: Record<string, string> = {};
    dlHeaders['User-Agent'] = LanzouConstants.WEB_UA;
    dlHeaders['Referer'] = dlOrigin.length > 0 ? `${dlOrigin}/` : `${page.baseUrl}/`;
    const mergedCookie: string = this.jar.merged(dlHost, LanzouConstants.DOWN_IP_COOKIE);
    dlHeaders['Cookie'] = mergedCookie.length > 0 ? mergedCookie : LanzouConstants.DOWN_IP_COOKIE;

    const entry: DownloadEntry = new DownloadEntry();
    entry.name = name;
    entry.url = probe.url;
    entry.size = probe.size;
    entry.headers = dlHeaders;
    return entry;
  }

  // ---------- 分享页 ----------

  /** 落地分享页并缓存（pwd 必须在这里就带进 page，后续列目录要用） */
  private async loadPage(shareId: string, pwd: string): Promise<LanzouSharePage> {
    const shareUrl: string = LanzouApi.shareUrlOf(shareId);
    if (shareUrl.length === 0) {
      throw new Error('分享链接无效：未识别到蓝奏云分享地址');
    }
    const html: string = await this.fetchShareHtml(shareUrl);
    const page: LanzouSharePage = LanzouApi.parsePage(shareUrl, html);
    page.shareKey = LanzouApi.firstNonBlank2(page.shareKey, shareId.trim());
    page.pwd = pwd;
    if (page.needsPwd && page.pwd.length === 0) {
      throw new Error('该分享需要提取码，请填写提取码后重试');
    }
    if (page.isFolder) {
      if (page.folderParams === null) {
        throw new Error('蓝奏云分享页缺少文件夹分页参数，无法列出目录');
      }
      page.files = await this.listFolderFiles(page);
    } else {
      // 带提取码的单文件分享：页面标题只是占位「文件」，真实文件名只有取链接口才下发。
      // 取链 ticket 可以重复取（实测同一 sign 连调三次都 zt=1、每次 url 都不同），
      // 所以这里多打一次只为读 inf，不影响后面点下载时再取一次。
      if (page.pwd.length > 0) {
        const realName: string = await this.fetchRealName(page);
        if (realName.length > 0) {
          page.title = realName;
        }
      }
      const ref: LanzouFileRef = new LanzouFileRef();
      ref.fid = LanzouApi.firstNonBlank2(page.fileId, page.shareKey);
      ref.name = page.title;
      // 单文件分享的展示大小：从页面文本「文件大小：1.5 M」里读
      const sizeMatch: RegExpExecArray | null = LanzouConstants.DISPLAY_SIZE_RE.exec(html);
      if (sizeMatch !== null && sizeMatch.length > 2) {
        ref.size = LanzouApi.parseDisplaySize(`${sizeMatch[1]} ${sizeMatch[2]}`);
      } else {
        ref.size = 0;
      }
      ref.updatedAt = 0;
      ref.token = '';
      page.files = [ref];
    }
    this.remember(page);
    return page;
  }

  /**
   * 只为拿真实文件名（`inf`）打一次取链接口。
   *
   * 为什么可以这么干：蓝奏的取链 ticket（页面里的 `sign`）**不是一次性的**——实测同一个 sign
   * 连调三次都返回 `zt=1`，且每次 `url` 都不同（服务端每次现发一张票）。所以解析阶段先取一次
   * 只为读 `inf`，用户点下载时再取一次拿真正的跳转地址，两边互不影响。
   *
   * 任何异常都吞掉并返回空串：取名字失败绝不能挡住解析 / 下载主链路。
   */
  private async fetchRealName(page: LanzouSharePage): Promise<string> {
    try {
      const fileId: string = page.fileId.length > 0 ? page.fileId
        : LanzouApi.group(LanzouConstants.FILE_ANY_RE.exec(page.html), 1);
      if (fileId.length === 0) {
        return '';
      }
      const downData: Record<string, string> = LanzouApi.downProcessData(page.html);
      let sign: string = LanzouApi.mapGet(downData, 'sign');
      if (sign.length === 0) {
        sign = LanzouApi.firstNonBlank2(LanzouApi.jsVar(page.html, 'sign'),
          LanzouApi.inputValue(page.html, 'sign'));
      }
      if (sign.length === 0) {
        return '';
      }
      const ajaxUrl: string = LanzouApi.resolveAjaxUrl(page.html, page.baseUrl, fileId, true);
      const fields: string[][] = [];
      fields.push(['action', 'downprocess']);
      fields.push(['sign', sign]);
      fields.push(['p', page.pwd]);
      fields.push(['kd', '1']);
      const body: string = await this.postForm(ajaxUrl, fields, page.shareUrl, page.baseUrl, '');
      const json: LanzouAjaxResp | null = LanzouApi.parseAjaxOrNull(body);
      if (json === null || LanzouApi.intOf(json.zt, 0) !== 1) {
        return '';
      }
      return LanzouApi.str(json.inf).trim();
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`蓝奏云提前取文件名失败（不影响下载）：${e.message}`);
      return '';
    }
  }

  /** 从缓存里取分享页；缓存没有就用 pwdId 里的地址 + 提取码重新落地 */
  private async ensurePage(shareId: string, pwdId: string): Promise<LanzouSharePage> {
    const key: string = pwdId.trim();
    for (let i = 0; i < this.pages.length; i++) {
      if (this.pages[i].pwdId() === key) {
        return this.pages[i];
      }
    }
    const shareUrl: string = LanzouApi.shareUrlOfPwdId(key, shareId);
    const pwd: string = LanzouApi.pwdOfPwdId(key);
    Log.info(`蓝奏云分享会话未命中缓存，重新落地：${shareUrl}`);
    return await this.loadPage(shareUrl, pwd);
  }

  /** 写入缓存（同一分享地址只留最新一条，超出上限丢最旧的） */
  private remember(page: LanzouSharePage): void {
    for (let i = 0; i < this.pages.length; i++) {
      if (this.pages[i].shareUrl === page.shareUrl) {
        this.pages[i] = page;
        return;
      }
    }
    this.pages.push(page);
    while (this.pages.length > LanzouApi.PAGE_CACHE_LIMIT) {
      this.pages.shift();
    }
  }

  /** 解析分享页 HTML（对应 resolveShare 的解析段） */
  private static parsePage(shareUrl: string, html: string): LanzouSharePage {
    const page: LanzouSharePage = new LanzouSharePage();
    page.shareUrl = shareUrl;
    page.baseUrl = LanzouApi.originOf(shareUrl);
    page.shareKey = LanzouApi.lastSegment(shareUrl);
    page.html = html;
    const title: string = LanzouApi.extractTitle(html);
    page.title = title.length > 0 ? title : '蓝奏分享';
    // 需要提取码的判定：新版模板用 `function down_p(` 标记，页面上不再有中文提示
    page.needsPwd = html.indexOf('请输入密码') >= 0 || html.indexOf('id="pwbox"') >= 0 ||
      html.indexOf('input_password') >= 0 || html.indexOf('密码不正确') >= 0 ||
      html.indexOf('function down_p(') >= 0;
    page.isFolder = html.indexOf('filemoreajax') >= 0 || html.indexOf('class="filemore"') >= 0 ||
      html.indexOf('file_more') >= 0;
    page.fileId = LanzouApi.group(LanzouConstants.AJAX_IN_PAGE_RE.exec(html), 1);
    if (page.fileId.length === 0) {
      page.fileId = LanzouApi.group(LanzouConstants.FILE_INPUT_RE.exec(html), 1);
    }
    if (page.fileId.length === 0) {
      page.fileId = LanzouApi.group(LanzouConstants.FILE_ANY_RE.exec(html), 1);
    }
    if (!page.isFolder) {
      page.folderParams = null;
      return page;
    }
    const lx: string = LanzouApi.jsVar(html, 'lx');
    const t: string = LanzouApi.jsVar(html, 't');
    const k: string = LanzouApi.jsVar(html, 'k');
    if (lx.length > 0 && t.length > 0 && k.length > 0) {
      const params: LanzouFolderParams = new LanzouFolderParams();
      params.lx = lx;
      params.fid = LanzouApi.firstNonBlank2(LanzouApi.jsVar(html, 'fid'), page.shareKey);
      params.t = t;
      params.k = k;
      page.folderParams = params;
    }
    return page;
  }

  /**
   * 文件夹分享列目录（A7）：`{origin}/filemoreajax.php`，参数 lx/fid/t/k/pwd/pg。
   * zt 语义：1=有内容 2=没有更多 3=提取码错误 4=太频繁（同页退避重试，最多 2 次）。
   */
  private async listFolderFiles(page: LanzouSharePage): Promise<LanzouFileRef[]> {
    const params: LanzouFolderParams | null = page.folderParams;
    if (params === null) {
      throw new Error('蓝奏云分享页缺少文件夹分页参数，无法列出目录');
    }
    const all: LanzouFileRef[] = [];
    const seen: string[] = [];
    let pg: number = 1;
    let retries: number = 0;
    while (pg <= LanzouConstants.MAX_FOLDER_PAGES) {
      // 翻页之间必须退避：蓝奏对连续分页很敏感，连打容易触发 zt=4
      if (pg > 1 || retries > 0) {
        await LanzouApi.sleep(retries > 0 ? LanzouConstants.RETRY_DELAY_MS * (retries + 1)
          : LanzouConstants.PAGE_DELAY_MS);
      }
      const fields: string[][] = [];
      fields.push(['lx', params.lx]);
      fields.push(['fid', params.fid]);
      fields.push(['t', params.t]);
      fields.push(['k', params.k]);
      fields.push(['pwd', page.pwd]);
      fields.push(['pg', `${pg}`]);

      let body: string = '';
      try {
        body = await this.postForm(`${page.baseUrl}/filemoreajax.php`, fields, page.shareUrl, page.baseUrl, '');
      } catch (err) {
        const e: Error = err as Error;
        Log.warn(`蓝奏云列目录第 ${pg} 页失败：${e.message}`);
        retries++;
        if (retries > LanzouConstants.MAX_RETRIES) {
          throw new Error('蓝奏云列目录请求过于频繁，请稍后再试');
        }
        continue;
      }

      const resp: LanzouAjaxResp | null = LanzouApi.parseAjaxOrNull(body);
      if (resp === null) {
        retries++;
        if (retries > LanzouConstants.MAX_RETRIES) {
          throw new Error('蓝奏云列目录接口返回了无法识别的内容');
        }
        continue;
      }
      const zt: number = LanzouApi.intOf(resp.zt, 0);
      if (zt === 4) {
        retries++;
        if (retries > LanzouConstants.MAX_RETRIES) {
          throw new Error('蓝奏云提示请求过于频繁，请稍后再试');
        }
        continue;
      }
      if (zt === 2) {
        break;
      }
      if (zt === 3) {
        throw new Error('提取码不正确，请重新输入');
      }
      if (zt !== 1) {
        throw new Error('蓝奏云列目录失败，请稍后重试');
      }
      retries = 0;
      const items: LanzouFileItem[] = LanzouApi.itemsOf(resp.text);
      if (items.length === 0) {
        break;
      }
      let added: number = 0;
      for (let i = 0; i < items.length; i++) {
        const item: LanzouFileItem = items[i];
        // 成员 id 可能是 `iXXXX?签名参数`：裸 id 用于去重，完整地址要留给取链当成员页
        const reference: string = LanzouApi.str(item.id).trim();
        if (reference.length === 0) {
          continue;
        }
        const bare: string = reference.split('?')[0];
        if (bare.length === 0 || seen.indexOf(bare) >= 0) {
          continue;
        }
        seen.push(bare);
        const ref: LanzouFileRef = new LanzouFileRef();
        ref.fid = bare;
        ref.name = LanzouApi.firstNonBlank2(LanzouApi.str(item.name_all), LanzouApi.str(item.name));
        ref.size = LanzouApi.parseDisplaySize(LanzouApi.str(item.size));
        ref.updatedAt = LanzouApi.parseTime(LanzouApi.str(item.time));
        ref.token = reference.indexOf('?') >= 0 ? `${page.baseUrl}/${reference}` : '';
        all.push(ref);
        added++;
      }
      if (added === 0) {
        throw new Error('蓝奏云列目录出现重复分页，已中止解析');
      }
      pg++;
    }
    return all;
  }

  // ---------- 取直链 / 探测 ----------

  /**
   * 探测下载节点是否可用，并取文件总大小。
   *
   * ★ 与原实现的差异（鸿蒙 http 没有「不跟随跳转」的选项，也就拿不到 302 的 Location）：
   *   原实现用 HEAD + noRedirect 逐跳跟随，最终存的是**跳转后的 CDN 地址**；
   *   这里只能用 `Range: bytes=0-0` 的 GET 让 http 模块自己跟随跳转，
   *   因此返回值是 `{dom}/file/{url}` 这个跳转页本身（下载器必须允许跟随跳转），
   *   同时把 down_ip=1 / Referer 放进 DownloadEntry.headers —— 少一个都拿不到文件。
   *   用 0-0 而不是 0-8191，是为了万一 CDN 忽略 Range 时也不会把大文件读进内存。
   */
  private async probeDownload(jumpUrl: string, shareOrigin: string): Promise<LanzouProbe> {
    const probe: LanzouProbe = new LanzouProbe();
    let current: string = jumpUrl;
    this.jar.set(LanzouApi.hostOf(jumpUrl), 'down_ip', '1');
    const challenged: string[] = [];

    for (let round = 0; round < LanzouConstants.MAX_PROBE_ROUNDS; round++) {
      const host: string = LanzouApi.hostOf(current);
      // 每轮都为当前域补上 down_ip=1（跳转后可能换域），再合并该域已有的 acw_sc__v2
      this.jar.set(host, 'down_ip', '1');
      const headers: Record<string, string> = {};
      headers['User-Agent'] = LanzouConstants.WEB_UA;
      headers['Referer'] = `${shareOrigin}/`;
      headers['Range'] = 'bytes=0-0';
      const cookie: string = this.jar.merged(host, '');
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }

      const res: HttpResponse = await this.send(HttpRequest.get(current, headers), '下载节点探测');
      // http 模块一般已自动跟随跳转，这里只兜底处理没被跟随的 3xx
      if (res.status >= 300 && res.status < 400) {
        const location: string = LanzouApi.header(res.headers, 'location').trim();
        if (location.length === 0) {
          throw new Error('蓝奏云下载地址不可用：跳转缺少目标地址');
        }
        current = LanzouApi.absolutize(current, location);
        continue;
      }
      if (res.status === 403 || res.status === 404 || res.status === 410) {
        throw new Error('蓝奏云下载地址已过期或文件不存在');
      }
      if (res.status === 429) {
        throw new Error('蓝奏云下载请求过于频繁，请稍后再试');
      }
      if (res.status !== 200 && res.status !== 206) {
        throw new Error(`蓝奏云下载地址不可用（HTTP ${res.status}）`);
      }

      const contentType: string = LanzouApi.header(res.headers, 'content-type').toLowerCase();
      if (contentType.indexOf('text/html') >= 0) {
        // 节点返回网页：可能是 acw_sc__v2 人机校验页，也可能是「验证并下载」确认页
        const body: string = await this.fetchText(current, `${shareOrigin}/`, '');
        const challenge: string = LanzouApi.challengeCookie(body);
        if (challenge.length > 0) {
          if (challenged.indexOf(host) >= 0) {
            throw new Error('蓝奏云下载节点要求人机校验，暂时无法获取直链');
          }
          challenged.push(host);
          this.jar.set(host, 'acw_sc__v2', challenge);
          continue;
        }
        if (body.indexOf('验证并下载') >= 0) {
          const verified: string = await this.submitVerify(current, body, shareOrigin);
          current = verified;
          continue;
        }
        throw new Error('蓝奏云下载节点返回了无法识别的网页，暂时无法获取直链');
      }

      probe.url = current;
      probe.size = LanzouApi.responseSize(res.headers);
      return probe;
    }
    throw new Error('蓝奏云下载地址多次跳转仍未就绪，请稍后重试');
  }

  /**
   * A6：提交「验证并下载」确认页，返回新的下载地址。
   * 确认页把参数放在 `data : { file:…, el:2, sign:… }` 里，2 秒后才认提交。
   */
  private async submitVerify(nodeUrl: string, html: string, shareOrigin: string): Promise<string> {
    let dataBlock: string = '';
    const re: RegExp = new RegExp(LanzouConstants.VERIFY_DATA_RE.source, 'g');
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      const block: string = m[1];
      if (block.indexOf('file') >= 0) {
        dataBlock = block;
      }
      m = re.exec(html);
    }

    let file: string = '';
    if (dataBlock.length > 0) {
      file = LanzouApi.group(LanzouConstants.VERIFY_FILE_RE.exec(dataBlock), 1);
    }
    if (file.length === 0) {
      // 确认页的 file 值是 base64，不能用只认数字的 FILE_INPUT_RE
      const anyFileRe: RegExp = new RegExp('name=["\']file["\'][^>]*value=["\']([^"\']+)["\']', 'i');
      file = LanzouApi.group(anyFileRe.exec(html), 1);
    }
    if (file.length === 0) {
      throw new Error('蓝奏云下载节点要求验证，但页面里没有找到 file 参数');
    }
    let sign: string = '';
    if (dataBlock.length > 0) {
      sign = LanzouApi.group(LanzouConstants.VERIFY_SIGN_RE.exec(dataBlock), 1);
    }
    if (sign.length === 0) {
      sign = LanzouApi.jsVar(html, 'sign');
    }
    if (sign.length === 0) {
      sign = LanzouApi.inputValue(html, 'sign');
    }
    if (sign.length === 0) {
      throw new Error('蓝奏云下载节点要求验证，但页面里没有找到 sign 参数');
    }

    await LanzouApi.sleep(LanzouConstants.VERIFY_DELAY_MS);

    const nodeOrigin: string = LanzouApi.originOf(nodeUrl);
    if (nodeOrigin.length === 0) {
      throw new Error('蓝奏云下载节点地址无效');
    }
    const fields: string[][] = [];
    fields.push(['file', file]);
    fields.push(['el', '2']);
    fields.push(['sign', sign]);
    // 验证接口按候选逐个试：新版节点把接口放在别的域，写死同源 /ajax.php 会 404
    const endpoints: string[] = LanzouApi.verifyEndpoints(html, nodeUrl, nodeOrigin);
    let lastError: string = '';
    for (let i = 0; i < endpoints.length; i++) {
      const ajaxUrl: string = endpoints[i];
      const host: string = LanzouApi.hostOf(ajaxUrl);
      let body: string = '';
      try {
        body = await this.postForm(ajaxUrl, fields, nodeUrl, nodeOrigin, '');
      } catch (err) {
        const e: Error = err as Error;
        lastError = e.message;
        Log.warn(`蓝奏云验证接口 ${host} 请求失败：${e.message}`);
        continue;
      }
      const json: LanzouAjaxResp | null = LanzouApi.parseAjaxOrNull(body);
      if (json === null) {
        lastError = '蓝奏云验证服务返回了无法识别的内容';
        Log.warn(`蓝奏云验证接口 ${host} 返回了非 JSON 内容（长度 ${body.length}）`);
        continue;
      }
      const zt: number = LanzouApi.intOf(json.zt, 0);
      const next: string = LanzouApi.str(json.url).trim();
      if (zt !== 1 || next.length === 0) {
        lastError = next.length > 0 ? next : '蓝奏云下载节点要求验证，未能通过';
        Log.warn(`蓝奏云验证接口 ${host} 返回 zt=${zt} url=${next.length}位`);
        continue;
      }
      if (next === '?SignError') {
        throw new Error('蓝奏云验证已失效，请重新解析分享链接');
      }
      if (next.startsWith('?')) {
        return `${nodeOrigin}${next}`;
      }
      if (next.startsWith('/')) {
        return `${nodeOrigin}${next}`;
      }
      return next;
    }
    throw new Error(lastError.length > 0 ? lastError : '蓝奏云验证未通过，请稍后重试');
  }

  /**
   * 确认页的验证端点候选（按优先级）：
   * 1. 页面里显式写出的 `ajax.php`（可能是别的域，如 `apifile2.woozooo.com`）；
   * 2. 页面里的 `<form action="…">`；
   * 3. 同源 `/ajax.php`（旧版节点）；
   * 4. 确认页地址本身（少数节点直接认）。
   */
  private static verifyEndpoints(html: string, nodeUrl: string, nodeOrigin: string): string[] {
    const out: string[] = [];
    // 实测（带提取码跑通全链路）：验证接口是**相对确认页目录**的 `ajax.php`，
    // 即 `{origin}/file/ajax.php`；写死 `{origin}/ajax.php` 会 404。放第一个，命中即止。
    LanzouApi.pushUnique(out, LanzouApi.absolutize(nodeUrl, 'ajax.php'));
    const re: RegExp = new RegExp(LanzouConstants.AJAX_PHP_RE.source, 'gi');
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      LanzouApi.pushUnique(out, LanzouApi.absolutize(nodeUrl, m[1]));
      m = re.exec(html);
    }
    // 接口换了命名（不再叫 ajax.php）也能兜住：页面里 `url : '…php'` 的都算候选
    const urlRe: RegExp = new RegExp(LanzouConstants.PAGE_URL_RE.source, 'gi');
    m = urlRe.exec(html);
    while (m !== null) {
      if (m[1].indexOf('.php') >= 0) {
        LanzouApi.pushUnique(out, LanzouApi.absolutize(nodeUrl, m[1]));
      }
      m = urlRe.exec(html);
    }
    const action: string = LanzouApi.group(LanzouConstants.FORM_ACTION_RE.exec(html), 1);
    if (action.length > 0) {
      LanzouApi.pushUnique(out, LanzouApi.absolutize(nodeUrl, action));
    }
    LanzouApi.pushUnique(out, `${nodeOrigin}/ajax.php`);
    LanzouApi.pushUnique(out, nodeUrl);
    return out;
  }

  private static pushUnique(list: string[], value: string): void {
    const v: string = value.trim();
    if (v.length === 0 || list.indexOf(v) >= 0) {
      return;
    }
    list.push(v);
  }

  // ---------- HTTP ----------

  /** 落地分享页：跟随跳转 + acw_sc__v2 人机校验重放（对齐 fetchPageFollowingLanzou） */
  private async fetchShareHtml(url: string): Promise<string> {
    let current: string = url;
    const challenged: string[] = [];
    for (let attempt = 0; attempt < LanzouConstants.MAX_PROBE_ROUNDS; attempt++) {
      const host: string = LanzouApi.hostOf(current);
      const headers: Record<string, string> = {};
      headers['User-Agent'] = LanzouConstants.WEB_UA;
      headers['Referer'] = current;
      const cookie: string = this.jar.merged(host, '');
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const res: HttpResponse = await this.send(HttpRequest.get(current, headers), '分享页');
      if (res.status >= 300 && res.status < 400) {
        const location: string = LanzouApi.header(res.headers, 'location').trim();
        if (location.length === 0) {
          throw new Error('蓝奏云跳转次数过多，无法打开分享页');
        }
        const next: string = LanzouApi.absolutize(current, location);
        if (!LanzouApi.isLanzouHost(LanzouApi.hostOf(next))) {
          throw new Error('分享链接无效：跳转到了非蓝奏云站点');
        }
        current = next;
        continue;
      }
      const body: string = res.text;
      if (body.length > LanzouConstants.MAX_HTML_LENGTH) {
        throw new Error('蓝奏云分享页异常过大，已中止解析');
      }
      const challenge: string = LanzouApi.challengeCookie(body);
      if (challenge.length > 0) {
        if (challenged.indexOf(host) >= 0) {
          throw new Error('蓝奏云要求人机校验，暂时无法解析该分享');
        }
        challenged.push(host);
        this.jar.set(host, 'acw_sc__v2', challenge);
        continue;
      }
      if (body.indexOf('文件已取消') >= 0 || body.indexOf('不存在') >= 0) {
        throw new Error('蓝奏云分享已取消或文件不存在');
      }
      if (body.indexOf('请求过于频繁') >= 0 || body.indexOf('稍后再试') >= 0) {
        throw new Error('蓝奏云提示请求过于频繁，请稍后再试');
      }
      if (!res.ok()) {
        throw new Error(`蓝奏云分享页打开失败（HTTP ${res.status}）`);
      }
      return body;
    }
    throw new Error('蓝奏云跳转次数过多，无法打开分享页');
  }

  /** 普通 GET 文本（iframe 下载页 / 校验页 / 探测页） */
  private async fetchText(url: string, referer: string, extraCookie: string): Promise<string> {
    const host: string = LanzouApi.hostOf(url);
    const headers: Record<string, string> = {};
    headers['User-Agent'] = LanzouConstants.WEB_UA;
    headers['Referer'] = referer.length > 0 ? referer : url;
    const cookie: string = this.jar.merged(host, extraCookie);
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    const res: HttpResponse = await this.send(HttpRequest.get(url, headers), '页面');
    if (!res.ok()) {
      throw new Error(`蓝奏云页面打开失败（HTTP ${res.status}）`);
    }
    return res.text;
  }

  /** 表单 POST（application/x-www-form-urlencoded），返回响应体原文 */
  private async postForm(url: string, fields: string[][], referer: string, origin: string,
    extraCookie: string): Promise<string> {
    const host: string = LanzouApi.hostOf(url);
    const headers: Record<string, string> = {};
    headers['User-Agent'] = LanzouConstants.WEB_UA;
    headers['Referer'] = referer;
    headers['Origin'] = origin;
    headers['X-Requested-With'] = 'XMLHttpRequest';
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    const cookie: string = this.jar.merged(host, extraCookie);
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    const body: string = LanzouApi.formEncode(fields);
    const res: HttpResponse = await this.send(HttpRequest.post(url, body, headers), '接口');
    if (res.status === 429) {
      throw new Error('蓝奏云请求过于频繁，请稍后再试');
    }
    if (res.text.length > LanzouConstants.MAX_HTML_LENGTH) {
      throw new Error('蓝奏云接口返回内容异常过大，已中止解析');
    }
    if (!res.ok() && res.text.trim().length === 0) {
      throw new Error(`蓝奏云接口请求失败（HTTP ${res.status}）`);
    }
    return res.text;
  }

  /** 统一发请求：网络层异常转成中文错误 */
  private async send(req: HttpRequest, what: string): Promise<HttpResponse> {
    try {
      return await HttpClient.send(req);
    } catch (err) {
      const e: Error = err as Error;
      Log.warn(`蓝奏云${what}请求失败：${e.message}`);
      throw new Error(`蓝奏云${what}请求失败，请检查网络后重试`);
    }
  }

  /** 个人盘页面取 uid / vei（只用于 checkLogin，不参与分享解析） */
  private async fetchLoginParams(cookie: string): Promise<LanzouLoginParams> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = LanzouConstants.WEB_UA;
    headers['Referer'] = LanzouConstants.MYDISK_URL;
    headers['Origin'] = LanzouConstants.ORIGIN;
    headers['Cookie'] = cookie;
    const res: HttpResponse = await this.send(HttpRequest.get(LanzouConstants.MYDISK_FILES_URL, headers),
      '个人盘页面');
    if (!res.ok()) {
      throw new Error('蓝奏云登录态无效：个人盘页面无法打开');
    }
    const uid: string = LanzouApi.group(LanzouConstants.UID_RE.exec(res.text), 1);
    const vei: string = LanzouApi.group(LanzouConstants.VEI_RE.exec(res.text), 1);
    if (uid.length === 0 || vei.length === 0) {
      throw new Error('蓝奏云登录态无效：页面里没有找到 uid / vei');
    }
    const params: LanzouLoginParams = new LanzouLoginParams();
    params.uid = uid;
    params.vei = vei;
    return params;
  }

  // ---------- HTML / JS 解析 ----------

  /** 取页面标题，去掉站点后缀；拿到「密码」字样说明是提取码页，不算标题 */
  private static extractTitle(html: string): string {
    const raw: string = LanzouApi.group(LanzouConstants.TITLE_RE.exec(html), 1).trim();
    if (raw.length > 0) {
      const clean: string = raw.split(' - 蓝奏云').join('').split('蓝奏云').join('').trim();
      if (clean.length > 0 && clean.indexOf('密码') < 0) {
        return clean;
      }
    }
    const fromDiv: string = LanzouApi.group(LanzouConstants.NAME_DIV_RE.exec(html), 1).trim();
    if (fromDiv.length > 0) {
      return fromDiv;
    }
    return LanzouApi.group(LanzouConstants.FILE_NAME_VAR_RE.exec(html), 1).trim();
  }

  /**
   * 读 JS 变量值（`var sign = 'abc'` / `sign = 'abc'`），名字前加 \b 避免命中 xxxsign。
   *
   * ★ 必须取**最后一个非空赋值**，不能取第一个匹配：新版分享页（`apifile2.woozooo.com` 模板）
   *   会先写一个空串占位、再赋真实值，且变量名每次随机：
   *   `var isngis = '';` … `var isngis = 'UjRaZA08…';`
   *   只取第一个匹配拿到的是空串 → 取链直接报「下载参数缺失（sign）」（真机日志实证）。
   *   取最后一个**非空**值同时兼容「先真值后清空」的写法，比「取最后一个」更稳。
   */
  private static jsVar(html: string, name: string): string {
    if (name.length === 0) {
      return '';
    }
    const re: RegExp =
      new RegExp('\\b(?:(?:var|let|const)\\s+)?' + name + '\\s*=\\s*[\'"]([^\'"]*)[\'"]', 'g');
    let value: string = '';
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      if (m[1].length > 0) {
        value = m[1];
      }
      m = re.exec(html);
    }
    return value;
  }

  /** 读 `<input name="x" value="y">`（两种属性顺序都兼容） */
  private static inputValue(html: string, name: string): string {
    if (name.length === 0) {
      return '';
    }
    const forward: RegExp = new RegExp('<input[^>]*name=["\']' + name + '["\'][^>]*value=["\']([^"\']*)["\']', 'i');
    const value: string = LanzouApi.group(forward.exec(html), 1);
    if (value.length > 0) {
      return value;
    }
    const backward: RegExp = new RegExp('<input[^>]*value=["\']([^"\']*)["\'][^>]*name=["\']' + name + '["\']', 'i');
    return LanzouApi.group(backward.exec(html), 1);
  }

  /**
   * 解析页面里所有 `data : { … }` 对象，取最后一个 action=downprocess 且带 sign 的。
   * 新版蓝奏把下载参数放进 data 对象，页面里还常有注释掉的诱饵对象，所以必须取「最后一个」。
   */
  private static downProcessData(html: string): Record<string, string> {
    const empty: Record<string, string> = {};
    const objects: Record<string, string>[] = LanzouApi.dataObjects(html);
    let found: Record<string, string> = empty;
    for (let i = 0; i < objects.length; i++) {
      const obj: Record<string, string> = objects[i];
      if (LanzouApi.mapGet(obj, 'action') === 'downprocess' && LanzouApi.mapGet(obj, 'sign').length > 0) {
        found = obj;
      }
    }
    return found;
  }

  /** 页面里 `data : { … }` 形式的 JS 对象列表（按出现顺序） */
  private static dataObjects(html: string): Record<string, string>[] {
    const out: Record<string, string>[] = [];
    const re: RegExp = new RegExp('\\bdata\\s*:\\s*\\{([^{}]*)\\}', 'g');
    let m: RegExpExecArray | null = re.exec(html);
    while (m !== null) {
      out.push(LanzouApi.jsProperties(m[1], html));
      m = re.exec(html);
    }
    return out;
  }

  /** 解析 JS 对象字面量的属性：值可以是带引号字符串、数字，或同一页面里的 var 变量名 */
  private static jsProperties(source: string, page: string): Record<string, string> {
    const result: Record<string, string> = {};
    const re: RegExp = new RegExp('(?:[\'"]([A-Za-z_]\\w*)[\'"]|([A-Za-z_]\\w*))\\s*:\\s*' +
      '(\'(?:\\\\.|[^\'\\\\])*\'|"(?:\\\\.|[^"\\\\])*"|[A-Za-z_]\\w*|\\d+)', 'g');
    let m: RegExpExecArray | null = re.exec(source);
    while (m !== null) {
      const quotedKey: string = m[1];
      const plainKey: string = m[2];
      const name: string = quotedKey.length > 0 ? quotedKey : plainKey;
      const raw: string = m[3];
      let value: string = '';
      let found: boolean = false;
      const head: string = raw.charAt(0);
      if (head === '\'' || head === '"') {
        value = raw.substring(1, raw.length - 1);
        found = true;
      } else if (LanzouConstants.DIGITS_RE.test(raw)) {
        value = raw;
        found = true;
      } else {
        // 变量引用：到同一页面的 var 定义里找（`sign: sign` 这种赋值）
        const resolved: string = LanzouApi.jsVar(page, raw);
        if (resolved.length > 0) {
          value = resolved;
          found = true;
        }
      }
      if (name.length > 0 && found) {
        result[name] = value;
      }
      m = re.exec(source);
    }
    return result;
  }

  /**
   * 取链接口地址。
   * 优先级：脚本里 `url : '…/ajaxm.php?file=N'` → domain1/domain2 → 页面里的绝对地址 → 同源回退。
   * ★ 同源回退是最后手段：按「有没有密码」猜端点（带密码 ajaxfile / 不带 ajaxm）实测会打错接口。
   */
  private static resolveAjaxUrl(html: string, origin: string, fileId: string, withPwd: boolean): string {
    const fromScript: string = LanzouApi.group(LanzouConstants.SCRIPT_AJAX_RE.exec(html), 1).trim();
    if (fromScript.length > 0) {
      return LanzouApi.absolutize(origin, fromScript);
    }
    const domain1: string = LanzouApi.jsVar(html, 'domain1');
    if (domain1.indexOf('/ajax') >= 0) {
      return LanzouApi.absolutize(origin, domain1);
    }
    const domain2: string = LanzouApi.jsVar(html, 'domain2');
    if (domain2.indexOf('/ajax') >= 0) {
      return LanzouApi.absolutize(origin, domain2);
    }
    const absMatch: RegExpExecArray | null = LanzouConstants.ABS_AJAX_RE.exec(html);
    if (absMatch !== null && absMatch[0].length > 0) {
      return absMatch[0];
    }
    return withPwd ? `${origin}/ajaxfile.php?file=${fileId}` : `${origin}/ajaxm.php?file=${fileId}`;
  }

  /** acw_sc__v2 人机校验 Cookie（页面里 40 位十六进制 arg1 → 固定位置重排 + 掩码异或） */
  private static challengeCookie(source: string): string {
    const arg1: string = LanzouApi.group(LanzouConstants.ARG1_RE.exec(source), 1);
    if (arg1.length === 0) {
      return '';
    }
    return LanzouApi.acwScV2(arg1);
  }

  /** 计算 acw_sc__v2：纯字符串运算，不执行页面脚本（算法与原实现一致） */
  private static acwScV2(arg1: string): string {
    const pos: number[] = [
      15, 35, 29, 24, 33, 16, 1, 38, 10, 9, 19, 31, 40, 27, 22, 23, 25, 13, 6, 11,
      39, 18, 20, 8, 14, 21, 32, 26, 2, 30, 7, 4, 17, 5, 3, 28, 34, 37, 12, 36
    ];
    const mask: string = '3000176000856006061501533003690027800375';
    const q: string[] = [];
    for (let i = 0; i < pos.length; i++) {
      q.push('0');
    }
    for (let x = 0; x < arg1.length; x++) {
      for (let z = 0; z < pos.length; z++) {
        if (pos[z] === x + 1) {
          q[z] = arg1.charAt(x);
        }
      }
    }
    const u: string = q.join('');
    let out: string = '';
    let i: number = 0;
    while (i + 2 <= u.length && i + 2 <= mask.length) {
      const a: number = Number.parseInt(u.substring(i, i + 2), 16);
      const b: number = Number.parseInt(mask.substring(i, i + 2), 16);
      if (!Number.isNaN(a) && !Number.isNaN(b)) {
        const v: number = a ^ b;
        out += (v < 16 ? '0' : '') + v.toString(16);
      }
      i += 2;
    }
    return out;
  }

  // ---------- JSON ----------

  /** 严格解析（失败抛中文错误） */
  private static parseAjax(body: string): LanzouAjaxResp {
    const text: string = body.trim();
    if (text.length === 0) {
      throw new Error('蓝奏云接口响应为空');
    }
    if (text.charAt(0) !== '{') {
      throw new Error('蓝奏云下载节点返回了网页（可能需要人机校验），请稍后重试');
    }
    try {
      return JSON.parse(text) as LanzouAjaxResp;
    } catch (err) {
      throw new Error('蓝奏云接口响应解析失败');
    }
  }

  /** 宽松解析（失败返回 null，用于可重试的列目录） */
  private static parseAjaxOrNull(body: string): LanzouAjaxResp | null {
    const text: string = body.trim();
    if (text.length === 0 || text.charAt(0) !== '{') {
      return null;
    }
    try {
      return JSON.parse(text) as LanzouAjaxResp;
    } catch (err) {
      return null;
    }
  }

  private static validateAjax(json: LanzouAjaxResp): void {
    if (LanzouApi.intOf(json.zt, 0) === 1) {
      return;
    }
    const inf: string = LanzouApi.str(json.inf);
    if (inf.indexOf('密码') >= 0 || inf.indexOf('提取码') >= 0) {
      throw new Error('提取码不正确，请重新输入');
    }
    if (inf.indexOf('不存在') >= 0 || inf.indexOf('取消') >= 0 || inf.indexOf('过期') >= 0 ||
      inf.indexOf('删除') >= 0) {
      throw new Error('蓝奏云分享已取消或文件不存在');
    }
    if (inf.indexOf('频繁') >= 0 || inf.indexOf('次数') >= 0 || inf.indexOf('稍后') >= 0) {
      throw new Error('蓝奏云提示请求过于频繁，请稍后再试');
    }
    throw new Error('蓝奏云解析失败，请稍后重试');
  }

  private static itemsOf(text: LanzouFileItem[] | string | undefined): LanzouFileItem[] {
    if (text === undefined) {
      return [];
    }
    if (typeof text === 'string') {
      return [];
    }
    return text as LanzouFileItem[];
  }

  // ---------- 会话编码 ----------

  /** pwdId = `<分享地址>|<提取码>`：拆分出分享地址；拆不出来就用调用方传来的 shareId 兜底 */
  private static shareUrlOfPwdId(pwdId: string, shareId: string): string {
    const raw: string = pwdId.trim();
    const idx: number = raw.lastIndexOf('|');
    const head: string = idx >= 0 ? raw.substring(0, idx).trim() : raw;
    if (head.indexOf('://') >= 0) {
      return LanzouApi.normalizeShareUrl(head);
    }
    if (head.length > 0) {
      return LanzouApi.shareUrlOf(head);
    }
    return LanzouApi.shareUrlOf(shareId);
  }

  /** pwdId 里的提取码（没有分隔符视为无提取码） */
  private static pwdOfPwdId(pwdId: string): string {
    const raw: string = pwdId.trim();
    const idx: number = raw.lastIndexOf('|');
    return idx >= 0 ? raw.substring(idx + 1).trim() : '';
  }

  /** shareId（可能是完整链接，也可能只是路径短码）→ 规范化的分享地址 */
  private static shareUrlOf(shareId: string): string {
    const raw: string = shareId.trim();
    if (raw.length === 0) {
      return '';
    }
    if (raw.indexOf('://') >= 0) {
      return LanzouApi.normalizeShareUrl(raw);
    }
    if (raw.startsWith('//')) {
      return LanzouApi.normalizeShareUrl(`https:${raw}`);
    }
    // 只给了短码：挂到默认站点上（真实链接带域名时不会走到这里）
    return `${LanzouConstants.DEFAULT_SHARE_BASE}/${raw.replace(/^\/+/, '')}`;
  }

  /** 规范为 https、去 fragment、去尾斜杠（对齐 LanzouConstants.normalizeShareUrl） */
  private static normalizeShareUrl(url: string): string {
    let u: string = url.trim();
    if (u.toLowerCase().startsWith('http://')) {
      u = `https://${u.substring('http://'.length)}`;
    }
    const hash: number = u.indexOf('#');
    if (hash >= 0) {
      u = u.substring(0, hash);
    }
    while (u.length > 0 && u.charAt(u.length - 1) === '/') {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  private static isLanzouHost(host: string): boolean {
    return host.length > 0 && LanzouConstants.HOST_RE.test(host);
  }

  // ---------- URL 小工具 ----------

  private static hostOf(url: string): string {
    const m: RegExpExecArray | null = LanzouConstants.ORIGIN_RE.exec(url.trim());
    if (m === null) {
      return '';
    }
    const authority: string = m[2];
    const colon: number = authority.indexOf(':');
    return colon >= 0 ? authority.substring(0, colon) : authority;
  }

  private static schemeOf(url: string): string {
    const m: RegExpExecArray | null = LanzouConstants.ORIGIN_RE.exec(url.trim());
    return m === null ? 'https' : m[1].toLowerCase();
  }

  private static originOf(url: string): string {
    const m: RegExpExecArray | null = LanzouConstants.ORIGIN_RE.exec(url.trim());
    if (m === null) {
      return '';
    }
    return `${m[1].toLowerCase()}://${m[2]}`;
  }

  /** URL 的路径部分（不含 query / fragment）；没有路径时返回 '/' */
  private static pathOf(url: string): string {
    const schemeEnd: number = url.indexOf('://');
    if (schemeEnd < 0) {
      return '/';
    }
    const rest: string = url.substring(schemeEnd + 3);
    const slash: number = rest.indexOf('/');
    if (slash < 0) {
      return '/';
    }
    let path: string = rest.substring(slash);
    const q: number = path.indexOf('?');
    if (q >= 0) {
      path = path.substring(0, q);
    }
    const h: number = path.indexOf('#');
    if (h >= 0) {
      path = path.substring(0, h);
    }
    return path.length > 0 ? path : '/';
  }

  /**
   * 相对地址合并：补全 `//host`、`/path`、`?query`、`./`、`../`。
   * （原实现用 java.net.URI.resolve，ArkTS 没有等价 API，这里手工按段归一化。）
   */
  private static absolutize(base: string, target: string): string {
    const t: string = target.trim();
    if (t.length === 0) {
      return base;
    }
    const lower: string = t.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return t;
    }
    const origin: string = LanzouApi.originOf(base);
    if (origin.length === 0) {
      return t;
    }
    if (t.startsWith('//')) {
      return `${LanzouApi.schemeOf(base)}:${t}`;
    }
    if (t.startsWith('/')) {
      return `${origin}${t}`;
    }
    const basePath: string = LanzouApi.pathOf(base);
    if (t.startsWith('?')) {
      return `${origin}${basePath}${t}`;
    }
    const dirEnd: number = basePath.lastIndexOf('/');
    const dir: string = dirEnd >= 0 ? basePath.substring(0, dirEnd + 1) : '/';
    return `${origin}${LanzouApi.resolvePath(`${dir}${t}`)}`;
  }

  /** 归一化路径里的 `.` / `..` / 重复斜杠（不会越过根） */
  private static resolvePath(path: string): string {
    const segments: string[] = path.split('/');
    const out: string[] = [];
    for (let i = 0; i < segments.length; i++) {
      const seg: string = segments[i];
      if (seg.length === 0 || seg === '.') {
        if (i === 0) {
          out.push('');
        }
        continue;
      }
      if (seg === '..') {
        if (out.length > 1) {
          out.pop();
        }
        continue;
      }
      out.push(seg);
    }
    const joined: string = out.join('/');
    return joined.length === 0 ? '/' : joined;
  }

  /** URL 路径最后一段（分享短码） */
  private static lastSegment(url: string): string {
    const path: string = LanzouApi.pathOf(url);
    const idx: number = path.lastIndexOf('/');
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  // ---------- 其它小工具 ----------

  private static group(m: RegExpExecArray | null, index: number): string {
    if (m === null || m.length <= index) {
      return '';
    }
    const v: string = m[index];
    return typeof v === 'string' ? v : '';
  }

  private static str(v: string | undefined | null): string {
    return v === undefined || v === null ? '' : v;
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

  /** Record 里取一个值（ArkTS 不允许动态属性访问，统一走这里） */
  private static mapGet(map: Record<string, string>, key: string): string {
    const v: string = map[key];
    return typeof v === 'string' ? v : '';
  }

  /** 取第一个非空串 */
  private static firstNonBlank2(a: string, b: string): string {
    const x: string = a.trim();
    if (x.length > 0) {
      return x;
    }
    return b.trim();
  }

  private static header(headers: Record<string, string>, name: string): string {
    const value: string = headers[name];
    return typeof value === 'string' ? value : '';
  }

  /** 响应头里取文件总长（Content-Range 优先，其次 Content-Length）；取不到返回 -1 */
  private static responseSize(headers: Record<string, string>): number {
    const contentRange: string = LanzouApi.header(headers, 'content-range');
    if (contentRange.length > 0) {
      const m: RegExpExecArray | null = LanzouConstants.CONTENT_RANGE_TOTAL_RE.exec(contentRange);
      if (m !== null) {
        const total: number = Number.parseInt(m[1], 10);
        if (!Number.isNaN(total) && total > 0) {
          return total;
        }
      }
    }
    const contentLength: string = LanzouApi.header(headers, 'content-length');
    if (contentLength.length > 0) {
      const total: number = Number.parseInt(contentLength.trim(), 10);
      if (!Number.isNaN(total) && total > 0) {
        return total;
      }
    }
    return -1;
  }

  /** 展示体积（`1.5 M`）→ 字节数；解析不出来给 0 */
  private static parseDisplaySize(text: string): number {
    const t: string = text.trim();
    if (t.length === 0) {
      return 0;
    }
    const m: RegExpExecArray | null = LanzouConstants.SIZE_UNIT_RE.exec(t);
    if (m === null) {
      return 0;
    }
    const value: number = Number.parseFloat(m[1]);
    if (Number.isNaN(value)) {
      return 0;
    }
    const unit: string = m[2].toUpperCase();
    let factor: number = 1;
    if (unit === 'K') {
      factor = 1024;
    } else if (unit === 'M') {
      factor = 1024 * 1024;
    } else if (unit === 'G') {
      factor = 1024 * 1024 * 1024;
    } else if (unit === 'T') {
      factor = 1024 * 1024 * 1024 * 1024;
    }
    return Math.floor(value * factor);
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

  /** 分享页文件引用 → ShareFile（换算成模型字段） */
  private static toShareFiles(page: LanzouSharePage): ShareFile[] {
    const out: ShareFile[] = [];
    for (let i = 0; i < page.files.length; i++) {
      const ref: LanzouFileRef = page.files[i];
      const file: ShareFile = new ShareFile();
      file.fid = ref.fid;
      file.name = ref.name;
      file.isDir = false;
      file.size = ref.size;
      file.updatedAt = ref.updatedAt;
      file.thumbnail = '';
      file.childCount = 0;
      out.push(file);
    }
    return out;
  }

  private static findRef(page: LanzouSharePage, fid: string): LanzouFileRef | null {
    for (let i = 0; i < page.files.length; i++) {
      if (page.files[i].fid === fid) {
        return page.files[i];
      }
    }
    return null;
  }

  /** 表单编码：键值对 → `k=v&k=v`（值按 UTF-8 百分号编码） */
  private static formEncode(fields: string[][]): string {
    const parts: string[] = [];
    for (let i = 0; i < fields.length; i++) {
      const pair: string[] = fields[i];
      if (pair.length < 2) {
        continue;
      }
      parts.push(`${encodeURIComponent(pair[0])}=${encodeURIComponent(pair[1])}`);
    }
    return parts.join('&');
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }
}
