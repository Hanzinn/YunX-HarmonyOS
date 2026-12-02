/*
 * YunX (云析) 鸿蒙版 - 微博解析器
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/network/video/WeiboParser.kt（只读参考），三种入参对应三条路径：
 * - `status`：wid（如 `P5kWdcfDe`）→ 手机站 JSON 接口 `m.weibo.cn/statuses/show`；
 * - `fid`（如 `1034:5145615399845897`）→ 视频组件接口 `h5.video.weibo.com/api/component`（POST 表单）；
 * - `tv`：链接里的 `mid`（纯数字）先 mid→id 转换，再走 `status` 那条接口。
 *
 * ★★ 与 Android 原实现的差异：
 * 1. **无法禁止跟随 302**：原实现靠 OkHttp 的 `followRedirects=false` 稳定拿到接口响应
 *    （跟随跳转会被带到登录/验证页，还会把 Cookie 发给二跳域名）；鸿蒙 `http` 没有这个开关。
 *    因此这里改成「照常请求 + 校验 Content-Type 必须是 application/json」——被风控换成验证页时
 *    会命中该检查并报「被风控拦截」，**不会**把 HTML 当 JSON 解析。安全性等价，跳转行为不同。
 * 2. 契约差异：`VideoMedia` 没有 fileName / quality / motionUrl 字段，所以微博的
 *    文件名、清晰度标签、以及 Live Photo 的 `videoSrc`（动图那一半）都没有承载处，已省略。
 * 3. 原实现会把 `created_at` / `real_date` 解析成发布时间戳，但契约里的 `VideoResult`
 *    **没有时间戳字段**，这部分（SimpleDateFormat 的等价实现）没有移植。
 * 4. 微博接口本身**不需要 JS 签名**（不涉及 a_bogus 之类），也没有 WebView 依赖，无签名分支缺失。
 */

import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

/** 链接识别规则（顺序即优先级，逐条照搬 Android VideoLinkParser 的微博段） */
class WeiboRule {
  kind: string = '';
  pattern: RegExp = new RegExp('');
  constructor(kind: string, pattern: string) {
    this.kind = kind;
    this.pattern = new RegExp(pattern, 'i');
  }
}

/** 平台内识别结果 */
class WeiboLink {
  kind: string = '';
  id: string = '';
  url: string = '';
  constructor(kind: string, id: string, url: string) {
    this.kind = kind;
    this.id = id;
    this.url = url;
  }
}

// ---------------------------------------------------------------------------
// m.weibo.cn/statuses/show 与 h5.video.weibo.com 的响应结构（JSON.parse + as 断言）
// ---------------------------------------------------------------------------

interface WbLarge {
  url?: string | null;
}

interface WbPic {
  large?: WbLarge | null;
  videoSrc?: string | null;
  type?: string | null;
}

interface WbPagePic {
  url?: string | null;
}

interface WbPageInfo {
  title?: string | null;
  urls?: Record<string, string> | null;
  page_pic?: WbPagePic | null;
}

interface WbUser {
  id?: number | null;
  screen_name?: string | null;
  name?: string | null;
  profile_image_url?: string | null;
}

interface WbStatus {
  page_info?: WbPageInfo | null;
  pics?: WbPic[] | null;
  retweeted_status?: WbStatus | null;
  user?: WbUser | null;
  bid?: string | null;
  text?: string | null;
  created_at?: string | null;
}

interface WbStatusRoot {
  data?: WbStatus | null;
}

interface WbReward {
  user?: WbUser | null;
}

interface WbPlayInfo {
  title?: string | null;
  cover_image?: string | null;
  text?: string | null;
  real_date?: string | null;
  stream_url?: string | null;
  urls?: Record<string, string> | null;
  reward?: WbReward | null;
}

interface WbComponent {
  Component_Play_Playinfo?: WbPlayInfo | null;
}

interface WbComponentRoot {
  data?: WbComponent | null;
}

export class WeiboParser implements VideoParser {
  private static readonly UA_CHROME: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/131.0.0.0 Safari/537.36';

  private static readonly REFERER: string = 'https://weibo.com/';

  private static readonly RULES: WeiboRule[] = [
    new WeiboRule('tv', 'weibo\\.com/tv/show/\\d{4}:\\d+\\?mid=(\\d+)'),
    new WeiboRule('fid', 'video\\.weibo\\.com/show\\?fid=(\\d+:\\d+)'),
    new WeiboRule('status', 'weibo\\.cn/(?:status|statuses|detail)/([0-9a-zA-Z]+)'),
    new WeiboRule('status', 'weibo\\.com/\\d+/([0-9a-zA-Z]{6,})')
  ];

  /** base62 字母表（与原实现一致：0-9 a-z A-Z） */
  private static readonly BASE62: string = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

  platform(): VideoPlatform {
    return VideoPlatform.WEIBO;
  }

  match(url: string): boolean {
    return WeiboParser.detect(url) !== null;
  }

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const link: WeiboLink | null = WeiboParser.detect(url);
    if (link === null) {
      throw new Error('这不是微博链接，无法解析');
    }
    if (link.kind === 'status') {
      return await this.parseStatus(link.id, cookie);
    }
    if (link.kind === 'tv') {
      // tv 链接的 id 是 mid：先 mid → id，再按 status 处理
      const id: string = WeiboParser.mid2id(link.id);
      if (id.length === 0) {
        throw new Error('微博 mid 转换失败，无法解析该链接');
      }
      return await this.parseStatus(id, cookie);
    }
    if (link.kind === 'fid') {
      return await this.parseFid(link.id, cookie);
    }
    throw new Error(`不支持的微博链接类型：${link.kind}`);
  }

  // ------------------------------------------------------------------ status

  /** 按 wid 拉手机站 JSON（伪装 XHR；被风控换成验证页时靠 Content-Type 识别） */
  private async parseStatus(weiboId: string, cookie: string): Promise<VideoResult> {
    const headers: Record<string, string> = {};
    headers['accept'] = 'application/json, text/plain, */*';
    headers['referer'] = `https://m.weibo.cn/detail/${weiboId}`;
    headers['origin'] = 'https://m.weibo.cn';
    headers['x-requested-with'] = 'XMLHttpRequest';
    headers['mweibo-pwa'] = '1';
    headers['sec-fetch-site'] = 'same-origin';
    headers['sec-fetch-mode'] = 'cors';
    headers['sec-fetch-dest'] = 'empty';
    headers['User-Agent'] = WeiboParser.UA_CHROME;
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie.trim();
    }
    // 加一个时间戳参数，减少被缓存/规则命中的概率（参考实现同款）
    const url: string = `https://m.weibo.cn/statuses/show?id=${weiboId}&_=${Date.now()}`;

    let res: HttpResponse = new HttpResponse();
    try {
      res = await HttpClient.send(HttpRequest.get(url, headers));
    } catch (e) {
      throw new Error(`微博接口请求失败：${(e as Error).message}`);
    }
    if (res.status !== 200) {
      if (res.status === 403 || res.status === 418 || res.status === 429) {
        throw new Error(`微博接口被风控拦截（HTTP ${res.status}），请稍后重试`);
      }
      if (res.status === 404 || res.status === 410) {
        throw new Error(`微博内容不存在或已删除（HTTP ${res.status}）`);
      }
      throw new Error(`微博接口请求失败（HTTP ${res.status}）`);
    }
    const contentType: string = WeiboParser.header(res.headers, 'content-type');
    // 状态 200 但 content-type 不是 JSON：说明被风控换成了验证页/网关页（或跟随跳转到了登录页）
    if (contentType.indexOf('application/json') < 0) {
      throw new Error(`微博接口返回的不是 JSON（Content-Type=${contentType.length > 0 ? contentType : '空'}），` +
        '多半被风控拦截或被跳转到登录页，请稍后重试');
    }

    let root: WbStatusRoot | null = null;
    try {
      root = JSON.parse(res.text) as WbStatusRoot;
    } catch (e) {
      root = null;
    }
    if (root === null) {
      throw new Error('微博接口返回的 JSON 解析失败（站点结构可能已改版）');
    }
    const data: WbStatus | null | undefined = root.data;
    if (data === undefined || data === null) {
      throw new Error('微博内容不存在（接口没有返回 data，可能是私密或已删除）');
    }
    return this.buildStatus(data, cookie, true);
  }

  /**
   * 按参考实现 `build_weibo_data` 组装结果。
   *
   * 转发微博：契约里的 `VideoResult` 没有嵌套字段（参考实现是构造成 `repost` 递归嵌套），
   * 这里退化成「外层**没有任何媒体**时，直接用一层被转发内容作为结果」，只取一层以避免无限递归。
   */
  private buildStatus(data: WbStatus, cookie: string, allowRetweet: boolean): VideoResult {
    const mediaHeaders: Record<string, string> = WeiboParser.mediaHeaders(cookie);
    const pageInfo: WbPageInfo | null | undefined = data.page_info;
    const title: string = pageInfo === undefined || pageInfo === null ? '' : WeiboParser.text(pageInfo.title);

    const medias: VideoMedia[] = [];
    const images: VideoMedia[] = [];

    const videoUrl: string = WeiboParser.pageInfoVideoUrl(pageInfo);
    if (videoUrl.length > 0) {
      medias.push(WeiboParser.media(videoUrl, 'video', mediaHeaders));
    }

    // 图片取九宫格原图：pics[].large.url
    const pics: WbPic[] | null | undefined = data.pics;
    if (pics !== undefined && pics !== null) {
      for (let i = 0; i < pics.length; i++) {
        const pic: WbPic = pics[i];
        const large: WbLarge | null | undefined = pic.large;
        if (large === undefined || large === null) {
          continue;
        }
        const one: string = WeiboParser.httpsUrl(WeiboParser.text(large.url));
        if (one.length === 0) {
          continue;
        }
        images.push(WeiboParser.media(one, 'image', mediaHeaders));
      }
    }

    if (medias.length === 0 && images.length === 0 && allowRetweet) {
      const retweeted: WbStatus | null | undefined = data.retweeted_status;
      if (retweeted !== undefined && retweeted !== null) {
        return this.buildStatus(retweeted, cookie, false);
      }
    }

    const user: WbUser | null | undefined = data.user;
    const pagePic: WbPagePic | null | undefined =
      pageInfo === undefined || pageInfo === null ? undefined : pageInfo.page_pic;

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.WEIBO;
    result.title = title;
    result.author = user === undefined || user === null ? '' : WeiboParser.text(user.screen_name);
    result.cover = pagePic === undefined || pagePic === null
      ? '' : WeiboParser.httpsUrl(WeiboParser.text(pagePic.url));
    result.desc = WeiboParser.cleanStatusText(WeiboParser.text(data.text));
    result.medias = medias;
    result.images = images;
    return result;
  }

  /** `page_info.urls` 里 mp4_720p → 高清 → 低清取第一个非空（视频是单文件 mp4 直链） */
  private static pageInfoVideoUrl(pageInfo: WbPageInfo | null | undefined): string {
    if (pageInfo === undefined || pageInfo === null) {
      return '';
    }
    const urls: Record<string, string> | null | undefined = pageInfo.urls;
    if (urls === undefined || urls === null) {
      return '';
    }
    let value: string = WeiboParser.mapString(urls, 'mp4_720p_mp4');
    if (value.length === 0) {
      value = WeiboParser.mapString(urls, 'mp4_hd_mp4');
    }
    if (value.length === 0) {
      value = WeiboParser.mapString(urls, 'mp4_ld_mp4');
    }
    return WeiboParser.httpsUrl(value);
  }

  // ------------------------------------------------------------------ fid

  /** 按 fid 拉视频组件接口（POST 表单，整段 JSON 放在名为 data 的字段里） */
  private async parseFid(fid: string, cookie: string): Promise<VideoResult> {
    const reqUrl: string = `https://h5.video.weibo.com/api/component?page=/show/${fid}`;
    const headers: Record<string, string> = {};
    headers['Referer'] = `https://h5.video.weibo.com/show/${fid}`;
    headers['User-Agent'] = WeiboParser.UA_CHROME;
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie.trim();
    }
    // 参考实现把整段 JSON 塞在名为 data 的表单字段里：`data={"Component_Play_Playinfo":{"oid":"..."}}`；
    // OkHttp 的 FormBody 会做百分号编码，这里同样必须 encode
    const payload: string = `{"Component_Play_Playinfo":{"oid":"${fid}"}}`;
    const body: string = `data=${HttpClient.enc(payload)}`;

    let res: HttpResponse = new HttpResponse();
    try {
      res = await HttpClient.send(HttpRequest.post(reqUrl, body, headers));
    } catch (e) {
      throw new Error(`微博视频接口请求失败：${(e as Error).message}`);
    }
    if (!res.ok()) {
      if (res.status === 403 || res.status === 418 || res.status === 429) {
        throw new Error(`微博视频接口被风控拦截（HTTP ${res.status}），请稍后重试`);
      }
      throw new Error(`微博视频接口请求失败（HTTP ${res.status}）`);
    }

    let root: WbComponentRoot | null = null;
    try {
      root = JSON.parse(res.text) as WbComponentRoot;
    } catch (e) {
      root = null;
    }
    if (root === null) {
      throw new Error('微博视频接口返回的 JSON 解析失败（站点结构可能已改版）');
    }
    const component: WbComponent | null | undefined = root.data;
    const data: WbPlayInfo | null | undefined = component === undefined || component === null
      ? undefined : component.Component_Play_Playinfo;
    if (data === undefined || data === null) {
      throw new Error('微博视频接口没有返回视频信息（可能已删除或需要登录）');
    }

    const mediaHeaders: Record<string, string> = WeiboParser.mediaHeaders(cookie);
    const title: string = WeiboParser.text(data.title);

    // urls 是「码率 → 直链」的字典，第一条码率最高（stream_url 才是最低码率兜底）
    let videoUrl: string = '';
    const urls: Record<string, string> | null | undefined = data.urls;
    if (urls !== undefined && urls !== null) {
      const keys: string[] = Object.keys(urls);
      if (keys.length > 0) {
        videoUrl = WeiboParser.httpsUrl(WeiboParser.mapString(urls, keys[0]));
      }
    }
    if (videoUrl.length === 0) {
      videoUrl = WeiboParser.httpsUrl(WeiboParser.text(data.stream_url));
    }

    const medias: VideoMedia[] = [];
    if (videoUrl.length > 0) {
      medias.push(WeiboParser.media(videoUrl, 'video', mediaHeaders));
    }

    const reward: WbReward | null | undefined = data.reward;
    const rewardUser: WbUser | null | undefined = reward === undefined || reward === null ? undefined : reward.user;

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.WEIBO;
    result.title = title;
    result.author = rewardUser === undefined || rewardUser === null ? '' : WeiboParser.text(rewardUser.name);
    result.cover = WeiboParser.httpsUrl(WeiboParser.text(data.cover_image));
    result.desc = WeiboParser.cleanFidText(WeiboParser.text(data.text));
    result.medias = medias;
    return result;
  }

  // ------------------------------------------------------------------ 文本/编码

  /** 微博正文里的 `<br />` 换成换行，再去掉其余 HTML 标签（参考实现 text_content 原样移植） */
  private static cleanStatusText(raw: string): string {
    return raw.split('<br />').join('\n').replace(new RegExp('<[^>]*>', 'g'), '');
  }

  /** fid 接口的正文：先去标签，再去掉多余空行（参考实现 parse_fid 原样移植） */
  private static cleanFidText(raw: string): string {
    return raw.replace(new RegExp('<[^>]*>', 'g'), '').split('\n\n').join('').trim();
  }

  /** 微博直链常写成 `//f.video.weibocdn.com/...`，补上协议（参考实现手工加 `https:`） */
  private static httpsUrl(value: string): string {
    if (value.length === 0) {
      return '';
    }
    if (value.startsWith('http')) {
      return value;
    }
    return `https:${value}`;
  }

  /** base62 编码（字母表与参考实现一致：0-9 a-z A-Z） */
  private static base62Encode(number: number): string {
    if (number === 0) {
      return '0';
    }
    let value: number = number;
    let out: string = '';
    while (value > 0) {
      out = WeiboParser.BASE62.charAt(value % 62) + out;
      value = Math.floor(value / 62);
    }
    return out;
  }

  /**
   * 微博 mid → id（参考实现 `_mid2id` 原样移植）：先整体反转，每 7 位切一段、段内再反转，
   * 每段按 base62 编码，非尾段不足 4 位左侧补零，最后把段序反转后拼接。
   */
  private static mid2id(mid: string): string {
    const head: string[] = mid.split('');
    head.reverse();
    const reversed: string = head.join('');
    if (reversed.length === 0) {
      return '';
    }
    const size: number = Math.ceil(reversed.length / 7);
    const chunks: string[] = [];
    for (let i = 0; i < size; i++) {
      const start: number = i * 7;
      const end: number = Math.min((i + 1) * 7, reversed.length);
      const pieceChars: string[] = reversed.substring(start, end).split('');
      pieceChars.reverse();
      const piece: string = pieceChars.join('');
      const parsed: number = Number.parseInt(piece, 10);
      if (Number.isNaN(parsed)) {
        return '';
      }
      let encoded: string = WeiboParser.base62Encode(parsed);
      if (i < size - 1 && encoded.length < 4) {
        encoded = '0'.repeat(4 - encoded.length) + encoded;
      }
      chunks.push(encoded);
    }
    chunks.reverse();
    return chunks.join('');
  }

  // ------------------------------------------------------------------ 工具

  /** 识别链接归属与平台内 id；不匹配返回 null */
  private static detect(url: string): WeiboLink | null {
    const raw: string = url.trim();
    if (raw.length === 0) {
      return null;
    }
    for (let i = 0; i < WeiboParser.RULES.length; i++) {
      const rule: WeiboRule = WeiboParser.RULES[i];
      const m: RegExpExecArray | null = rule.pattern.exec(raw);
      if (m === null) {
        continue;
      }
      let id: string = '';
      for (let g = m.length - 1; g >= 1; g--) {
        const value: string = m[g];
        if (typeof value === 'string' && value.length > 0) {
          id = value;
          break;
        }
      }
      if (id.length === 0) {
        return null;
      }
      const absolute: string = raw.startsWith('http') ? raw : `https://${raw}`;
      return new WeiboLink(rule.kind, id, absolute);
    }
    return null;
  }

  private static mediaHeaders(cookie: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = WeiboParser.UA_CHROME;
    headers['Referer'] = WeiboParser.REFERER;
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie.trim();
    }
    return headers;
  }

  private static media(url: string, kind: string, headers: Record<string, string>): VideoMedia {
    const media: VideoMedia = new VideoMedia();
    media.url = url;
    media.kind = kind;
    media.headers = WeiboParser.copyHeaders(headers);
    media.size = 0;
    return media;
  }

  private static copyHeaders(src: Record<string, string>): Record<string, string> {
    const out: Record<string, string> = {};
    const keys: string[] = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      out[keys[i]] = src[keys[i]];
    }
    return out;
  }

  /** 从 Record<string,string> 里取一个可能不存在的键（JSON 里的 null 也当空串） */
  private static mapString(map: Record<string, string>, key: string): string {
    const raw: string = map[key];
    return typeof raw === 'string' ? raw : '';
  }

  private static header(headers: Record<string, string>, name: string): string {
    const value: string = headers[name];
    return typeof value === 'string' ? value : '';
  }

  private static text(value: string | null | undefined): string {
    return typeof value === 'string' ? value : '';
  }
}
