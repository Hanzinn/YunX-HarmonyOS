/*
 * YunX (云析) 鸿蒙版 - 快手解析器（视频 + 图集）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/network/video/KuaishouParser.kt（只读参考）：
 * 请求作品页 SSR → 从 HTML 里抠出 `window.INIT_STATE`（一张「作品 id → 作品数据」的映射）
 * → 取第一个带 `photo` 的条目 → 视频取 `mainMvUrls`，图集用 `ext_params.atlas` 的 CDN + 路由拼。
 *
 * ★★ 与 Android 原实现的差异：
 * 1. **快手的签名/WebView 路线本来就没有**：原实现也是纯 HTTP 读 SSR，不涉及 JS 签名，
 *    所以这里没有签名分支缺失的问题 —— 但它**完全依赖 `window.INIT_STATE` 的结构**，
 *    快手改版或对匿名请求返回验证页即失效，与原实现一致。
 * 2. **短链展开方式不同**：原实现用 OkHttp 的 `followRedirects=false` 读 `Location`；
 *    鸿蒙 `http` 没有该开关（也不回传最终 URL），所以这里**直接请求短链、把响应体当终页**，
 *    并把 `/fw/long-video/` 改写为 `/fw/photo/` 这一步只对长链生效（短链拿不到终址就无法改写）。
 *    长视频页返回结构不同时，行为会比原实现退一点（原实现能改写终址，这里不能）。
 * 3. `INIT_STATE` 是「作品 id → 数据」这种动态键结构，ArkTS 不允许 `obj[key]`（只允许
 *    Record<string,string>），所以改为**按文本顺序取第一个能解析成对象的 `"photo"`**，
 *    语义与原实现「遍历所有 value 取第一个 photo 非空的」等价（见 [KuaishouJson.objectAfter]）。
 * 4. 契约差异：`VideoMedia` 没有 fileName / quality 字段，文件名与清晰度标签没有承载处，已省略。
 */

import { Log } from '../../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

/** 链接识别规则（顺序即优先级，逐条照搬 Android VideoLinkParser 的快手段） */
class KuaishouRule {
  kind: string = '';
  pattern: RegExp = new RegExp('');
  constructor(kind: string, pattern: string) {
    this.kind = kind;
    this.pattern = new RegExp(pattern, 'i');
  }
}

/** 平台内识别结果；short 为 true 时 id 为空 */
class KuaishouLink {
  kind: string = '';
  id: string = '';
  url: string = '';
  short: boolean = false;
  constructor(kind: string, id: string, url: string, short: boolean) {
    this.kind = kind;
    this.id = id;
    this.url = url;
    this.short = short;
  }
}

// ---------------------------------------------------------------------------
// `window.INIT_STATE` 的作品结构（JSON.parse 之后用 as 断言）
// ---------------------------------------------------------------------------

interface KsCdnUrl {
  url?: string | null;
}

interface KsCdnEntry {
  cdn?: string | null;
}

interface KsAtlas {
  cdnList?: KsCdnEntry[] | null;
  list?: string[] | null;
}

interface KsExtParams {
  atlas?: KsAtlas | null;
}

interface KsPhoto {
  caption?: string | null;
  mainMvUrls?: KsCdnUrl[] | null;
  coverUrls?: KsCdnUrl[] | null;
  ext_params?: KsExtParams | null;
  extParams?: KsExtParams | null;
  userName?: string | null;
  headUrl?: string | null;
  timestamp?: number | null;
}

/** 极简 JSON 文本读取（不能用 obj[key]，只能按文本定位 `"photo"` 之后的对象原文） */
class KuaishouJson {
  /** 在最外层对象的成员里按候选键取值原文 */
  static memberValue(json: string, keys: string[]): string {
    for (let k = 0; k < keys.length; k++) {
      const found: string = KuaishouJson.objectAfter(json, keys[k]);
      if (found.length > 0) {
        return found;
      }
    }
    return '';
  }

  /**
   * 找到 `"key"` 之后的**对象**原文（跳过 null / 字符串 / 数字 这类值）。
   *
   * 原实现是「遍历 INIT_STATE 的所有 value，取第一个 photo 非空的」；这里按文本顺序取第一个
   * 能解析成对象的 `"photo"`，语义等价（INIT_STATE 的每个 value 就是 `{photo: ...}` 这种形态），
   * 且不依赖「作品 id → 数据」这种动态键。
   */
  static objectAfter(json: string, key: string): string {
    const marker: string = `"${key}"`;
    let from: number = 0;
    while (from < json.length) {
      const at: number = json.indexOf(marker, from);
      if (at < 0) {
        return '';
      }
      let i: number = at + marker.length;
      while (i < json.length && KuaishouJson.isSpace(json.charAt(i))) {
        i++;
      }
      if (i < json.length && json.charAt(i) === ':') {
        i++;
        while (i < json.length && KuaishouJson.isSpace(json.charAt(i))) {
          i++;
        }
        if (i < json.length && json.charAt(i) === '{') {
          const end: number = KuaishouJson.scanBalanced(json, i);
          if (end > i) {
            return json.substring(i, end);
          }
          return '';
        }
      }
      from = at + marker.length;
    }
    return '';
  }

  private static scanBalanced(json: string, start: number): number {
    let depth: number = 0;
    let i: number = start;
    while (i < json.length) {
      const ch: string = json.charAt(i);
      if (ch === '"') {
        const end: number = KuaishouJson.scanString(json, i);
        if (end < 0) {
          return -1;
        }
        i = end + 1;
        continue;
      }
      if (ch === '{' || ch === '[') {
        depth++;
        i++;
        continue;
      }
      if (ch === '}' || ch === ']') {
        depth--;
        i++;
        if (depth === 0) {
          return i;
        }
        continue;
      }
      i++;
    }
    return -1;
  }

  private static scanString(json: string, start: number): number {
    let i: number = start + 1;
    while (i < json.length) {
      const ch: string = json.charAt(i);
      if (ch === '\\') {
        i += 2;
        continue;
      }
      if (ch === '"') {
        return i;
      }
      i++;
    }
    return -1;
  }

  private static isSpace(ch: string): boolean {
    return ch === ' ' || ch === '\n' || ch === '\r' || ch === '\t';
  }
}

export class KuaishouParser implements VideoParser {
  /**
   * ★ UA 与 Referer 必须与参考实现一致（iOS UA + v.kuaishou.com）：拿桌面 UA 去请求时，
   *   快手返回的是「桌面 SPA 页面」，里面**根本没有** window.INIT_STATE。
   */
  private static readonly UA_IPHONE: string =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 ' +
    '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  private static readonly DEFAULT_REFERER: string = 'https://v.kuaishou.com/';

  private static readonly RULES: KuaishouRule[] = [
    new KuaishouRule('short', 'v\\.kuaishou\\.com/[A-Za-z\\d._?%&+\\-=/#]+'),
    new KuaishouRule('photo', '(?:www\\.)?kuaishou\\.com/(?:short-video|fw/photo|fw/long-video)/([A-Za-z\\d]+)'),
    // 分享码形态：https://www.kuaishou.com/f/XxxXxx（入口页，要跟一次重定向）
    new KuaishouRule('photo', '(?:www\\.)?kuaishou\\.com/f/([A-Za-z\\d]+)'),
    new KuaishouRule('photo', '(?:v\\.m\\.)?chenzhongtech\\.com/fw/(?:photo|long-video)/([A-Za-z\\d]+)')
  ];

  /** 昵称里常见的 U+3164 是占位空白字符，参考实现也会先剥掉 */
  private static readonly BLANK_FILLER: string = '\u3164';

  platform(): VideoPlatform {
    return VideoPlatform.KUAISHOU;
  }

  match(url: string): boolean {
    return KuaishouParser.detect(url) !== null;
  }

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const link: KuaishouLink | null = KuaishouParser.detect(url);
    if (link === null) {
      throw new Error('这不是快手链接，无法解析');
    }

    const headers: Record<string, string> = {};
    headers['User-Agent'] = KuaishouParser.UA_IPHONE;
    headers['Referer'] = KuaishouParser.DEFAULT_REFERER;
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie.trim();
    }

    // 长视频页返回结构不同，原实现统一改按 /fw/photo/ 请求（短链拿不到终址，无法改写）
    const pageUrl: string = link.url.replace('/fw/long-video/', '/fw/photo/');
    const res: HttpResponse = await KuaishouParser.fetch(pageUrl, headers);
    const initJson: string = KuaishouParser.extractInlineJson(res.text, 'window.INIT_STATE', '</script>');
    if (initJson.length === 0) {
      // 这类失败几乎都来自「拿到了非作品页」（入口页 / 验证页 / 改版），记下真实请求地址与响应长度
      Log.warn(`快手未找到 window.INIT_STATE：url=${KuaishouParser.redact(pageUrl)} ` +
        `status=${res.status} bodyLen=${res.text.length}`);
      throw new Error('快手页面里没有 window.INIT_STATE（作品可能已删除，或站点改版返回了验证页）');
    }

    const photo: KsPhoto = KuaishouParser.findPhoto(initJson);
    const title: string = KuaishouParser.text(photo.caption);
    const videoUrl: string = KuaishouParser.firstCdnUrl(photo.mainMvUrls);
    const coverUrl: string = KuaishouParser.firstCdnUrl(photo.coverUrls);
    const imageUrls: string[] = KuaishouParser.atlasImageUrls(photo);

    const medias: VideoMedia[] = [];
    const images: VideoMedia[] = [];
    if (videoUrl.length > 0) {
      medias.push(KuaishouParser.media(videoUrl, 'video', headers));
    }
    for (let i = 0; i < imageUrls.length; i++) {
      images.push(KuaishouParser.media(imageUrls[i], 'image', headers));
    }

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.KUAISHOU;
    result.title = title;
    result.author = KuaishouParser.text(photo.userName).split(KuaishouParser.BLANK_FILLER).join('').trim();
    result.cover = KuaishouParser.secureUrl(coverUrl);
    // 快手的「文案」就是 caption（标题也取它），单独落到 desc 供结果页展示/复制
    result.desc = title;
    result.medias = medias;
    result.images = images;
    return result;
  }

  /**
   * 从 `window.INIT_STATE` 里取出作品对象。
   *
   * 结构是 `{"<作品 id>": {"photo": {...}, ...}, ...}`；按文本顺序取第一个能解析成对象的 `photo`
   * （见 [KuaishouJson.objectAfter] 的说明）。
   */
  private static findPhoto(initJson: string): KsPhoto {
    const text: string = KuaishouJson.objectAfter(initJson, 'photo');
    if (text.length === 0) {
      throw new Error('快手页面数据里没有 photo（站点结构可能已改版）');
    }
    let photo: KsPhoto | null = null;
    try {
      photo = JSON.parse(text) as KsPhoto;
    } catch (e) {
      photo = null;
    }
    if (photo === null) {
      throw new Error('快手页面数据里的 photo 不是合法 JSON（站点结构可能已改版）');
    }
    return photo;
  }

  /**
   * 图集直链：由 CDN 域名 + 路由拼出（参考实现 `Atlas.img_urls`）。
   * 原实现对 `cdnList` / `list` 随机取一条，这里固定取第一条以保证结果可复现。
   */
  private static atlasImageUrls(photo: KsPhoto): string[] {
    const ext: KsExtParams | null | undefined =
      photo.ext_params !== undefined && photo.ext_params !== null ? photo.ext_params : photo.extParams;
    if (ext === undefined || ext === null) {
      return [];
    }
    const atlas: KsAtlas | null | undefined = ext.atlas;
    if (atlas === undefined || atlas === null) {
      return [];
    }
    const cdnList: KsCdnEntry[] | null | undefined = atlas.cdnList;
    if (cdnList === undefined || cdnList === null || cdnList.length === 0) {
      return [];
    }
    const cdn: string = KuaishouParser.text(cdnList[0].cdn);
    if (cdn.length === 0) {
      return [];
    }
    const routes: string[] | null | undefined = atlas.list;
    if (routes === undefined || routes === null) {
      return [];
    }
    const out: string[] = [];
    for (let i = 0; i < routes.length; i++) {
      const route: string = routes[i];
      if (typeof route === 'string' && route.length > 0) {
        // 路由偶尔以 `/` 开头，拼出来会变成 `https://cdn//x.jpg`，这里去掉多余的前导斜杠
        out.push(`https://${cdn}/${route.startsWith('/') ? route.substring(1) : route}`);
      }
    }
    return out;
  }

  /** 从 CdnUrl 数组里取第一条有 url 的（原实现随机取一条，这里固定第一条） */
  private static firstCdnUrl(nodes: KsCdnUrl[] | null | undefined): string {
    if (nodes === undefined || nodes === null) {
      return '';
    }
    for (let i = 0; i < nodes.length; i++) {
      const one: string = KuaishouParser.text(nodes[i].url);
      if (one.length > 0) {
        return one;
      }
    }
    return '';
  }

  private static async fetch(url: string, headers: Record<string, string>): Promise<HttpResponse> {
    let res: HttpResponse = new HttpResponse();
    try {
      res = await HttpClient.send(HttpRequest.get(url, headers));
    } catch (e) {
      throw new Error(`快手作品页请求失败：${(e as Error).message}`);
    }
    if (!res.ok()) {
      if (res.status === 403 || res.status === 418 || res.status === 429) {
        throw new Error(`快手作品页被平台风控拦截（HTTP ${res.status}），请稍后重试`);
      }
      if (res.status === 404 || res.status === 410) {
        throw new Error(`快手作品不存在或已删除（HTTP ${res.status}）`);
      }
      throw new Error(`快手作品页请求失败（HTTP ${res.status}）`);
    }
    return res;
  }

  /** 识别链接归属与平台内 id；不匹配返回 null */
  private static detect(url: string): KuaishouLink | null {
    const raw: string = url.trim();
    if (raw.length === 0) {
      return null;
    }
    for (let i = 0; i < KuaishouParser.RULES.length; i++) {
      const rule: KuaishouRule = KuaishouParser.RULES[i];
      const m: RegExpExecArray | null = rule.pattern.exec(raw);
      if (m === null) {
        continue;
      }
      // 最后一个非空分组就是 id（`fw/(photo|long-video)/(\w+)` 的第 1 组是类型，第 2 组才是 id）
      let id: string = '';
      for (let g = m.length - 1; g >= 1; g--) {
        const value: string = m[g];
        if (typeof value === 'string' && value.length > 0) {
          id = value;
          break;
        }
      }
      const isShort: boolean = rule.kind === 'short';
      const absolute: string = raw.startsWith('http') ? raw : `https://${raw}`;
      return new KuaishouLink(isShort ? 'short' : rule.kind, isShort ? '' : id, absolute, isShort);
    }
    return null;
  }

  /** 从 HTML 里抠出形如 `window.XXX = {...}</script>` 的内嵌 JSON 文本（对应原 extractInlineJson） */
  private static extractInlineJson(html: string, key: string, stopAt: string): string {
    if (html.length === 0) {
      return '';
    }
    const pattern: string =
      `${KuaishouParser.escapeRegExp(key)}\\s*=\\s*([\\s\\S]*?)${KuaishouParser.escapeRegExp(stopAt)}`;
    const m: RegExpExecArray | null = new RegExp(pattern).exec(html);
    if (m === null || m.length < 2) {
      return '';
    }
    let out: string = m[1].trim();
    while (out.length > 0 && out.charAt(out.length - 1) === ';') {
      out = out.substring(0, out.length - 1).trim();
    }
    return out;
  }

  private static escapeRegExp(text: string): string {
    let out: string = '';
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if ('\\^$.*+?()[]{}|'.indexOf(ch) >= 0) {
        out += `\\${ch}`;
      } else {
        out += ch;
      }
    }
    return out;
  }

  /** 日志脱敏：去掉 query，避免把分享码/签名写进日志 */
  private static redact(url: string): string {
    const at: number = url.indexOf('?');
    return at < 0 ? url : url.substring(0, at);
  }

  private static secureUrl(url: string): string {
    if (url.length === 0) {
      return '';
    }
    if (url.startsWith('//')) {
      return `https:${url}`;
    }
    if (url.startsWith('http://')) {
      return `https://${url.substring('http://'.length)}`;
    }
    return url;
  }

  private static media(url: string, kind: string, headers: Record<string, string>): VideoMedia {
    const media: VideoMedia = new VideoMedia();
    media.url = KuaishouParser.secureUrl(url);
    media.kind = kind;
    media.headers = KuaishouParser.copyHeaders(headers);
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

  private static text(value: string | null | undefined): string {
    return typeof value === 'string' ? value : '';
  }
}
