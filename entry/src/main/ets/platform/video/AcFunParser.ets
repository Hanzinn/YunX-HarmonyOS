/*
 * YunX (云析) 鸿蒙版 - AcFun 解析器
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/network/video/AcFunParser.kt（只读参考）：
 * 作品页带 `ajaxpipe=1` 时会把 `window.videoInfo` 内嵌在 HTML 里，从中取
 * `currentVideoInfo.ksPlayJson`（一段**再嵌一层的 JSON 字符串**），其
 * `adaptationSet[0].representation` 是各清晰度的 m3u8 直链数组。
 *
 * ★★ 与 Android 原实现的差异（契约限制，不是没做）：
 * 1. **m3u8 标记没有承载处**：原实现产 `isHls = true` 的 VideoMedia，交给 HLS 下载路径；
 *    鸿蒙契约的 `VideoMedia` 只有 url/kind/headers/size/trackId，没有 isHls。所以这里只保证
 *    `url` 是 m3u8 地址、`kind = 'video'`，**下载端必须自己按 `.m3u8` 后缀识别成 HLS**。
 * 2. 清晰度标签（原实现写死 `720P`）与发布时间戳都没有字段可放，已省略。
 * 3. 本平台不需要 JS 签名、也不依赖 WebView，没有签名分支缺失。
 * 4. 页面内嵌 JSON 的转义层数原实现是**写死两层**；这里改成「原样 / 还原一层 / 还原两层」
 *    依次尝试，行为与原实现兼容但更抗改版（见 [parseVideoInfo]）。
 */

import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

/** 链接识别规则（照搬 Android VideoLinkParser 的 AcFun 段） */
class AcFunRule {
  kind: string = '';
  pattern: RegExp = new RegExp('');
  constructor(kind: string, pattern: string) {
    this.kind = kind;
    this.pattern = new RegExp(pattern, 'i');
  }
}

/** 平台内识别结果 */
class AcFunLink {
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
// `window.videoInfo` 的结构（JSON.parse + as 断言）
// ---------------------------------------------------------------------------

interface AcUser {
  name?: string | null;
}

interface AcRepresentation {
  url?: string | null;
}

interface AcAdaptationSet {
  representation?: AcRepresentation[] | null;
}

interface AcKsPlay {
  adaptationSet?: AcAdaptationSet[] | null;
}

interface AcCurrentVideoInfo {
  /** 正常是字符串（要再解析一次），个别版本直接给对象，两种都兜住 */
  ksPlayJson?: AcKsPlay | string | null;
}

interface AcVideoInfo {
  title?: string | null;
  description?: string | null;
  coverUrl?: string | null;
  createTime?: string | null;
  user?: AcUser | null;
  currentVideoInfo?: AcCurrentVideoInfo | null;
}

export class AcFunParser implements VideoParser {
  private static readonly UA_CHROME: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/131.0.0.0 Safari/537.36';

  private static readonly REFERER: string = 'https://www.acfun.cn/';

  private static readonly RULES: AcFunRule[] = [
    new AcFunRule('ac', 'acfun\\.cn/.*(?:ac=|/ac)(\\d+)')
  ];

  platform(): VideoPlatform {
    return VideoPlatform.ACFUN;
  }

  match(url: string): boolean {
    return AcFunParser.detect(url) !== null;
  }

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const link: AcFunLink | null = AcFunParser.detect(url);
    if (link === null) {
      throw new Error('这不是 AcFun 链接，无法解析');
    }

    const reqUrl: string = `https://www.acfun.cn/v/ac${link.id}?quickViewId=videoInfo_new&ajaxpipe=1`;
    const headers: Record<string, string> = {};
    headers['User-Agent'] = AcFunParser.UA_CHROME;
    headers['Referer'] = AcFunParser.REFERER;
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie.trim();
    }

    let res: HttpResponse = new HttpResponse();
    try {
      res = await HttpClient.send(HttpRequest.get(reqUrl, headers));
    } catch (e) {
      throw new Error(`AcFun 作品页请求失败：${(e as Error).message}`);
    }
    if (!res.ok()) {
      if (res.status === 403 || res.status === 418 || res.status === 429) {
        throw new Error(`AcFun 作品页被平台风控拦截（HTTP ${res.status}），请稍后重试`);
      }
      if (res.status === 404 || res.status === 410) {
        throw new Error(`AcFun 作品不存在或已删除（HTTP ${res.status}）`);
      }
      throw new Error(`AcFun 作品页请求失败（HTTP ${res.status}）`);
    }

    const raw: string = AcFunParser.extractInlineJson(res.text, 'window.videoInfo', '</script>');
    if (raw.length === 0) {
      throw new Error('AcFun 页面里没有 window.videoInfo（作品可能已删除，或站点改版返回了别的页面）');
    }
    const info: AcVideoInfo | null = AcFunParser.parseVideoInfo(raw);
    if (info === null) {
      throw new Error('AcFun 的 videoInfo 不是合法 JSON（页面转义格式可能已变）');
    }

    const title: string = AcFunParser.text(info.title);
    const description: string = AcFunParser.text(info.description);
    const m3u8Url: string = AcFunParser.pickM3u8(info);
    if (m3u8Url.length === 0) {
      throw new Error('AcFun 没有返回可用的 m3u8 直链（可能需要登录或站点结构已改版）');
    }

    const media: VideoMedia = new VideoMedia();
    media.url = m3u8Url;
    media.kind = 'video';
    media.headers = AcFunParser.copyHeaders(headers);
    media.size = 0;

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.ACFUN;
    result.title = title;
    result.author = info.user === undefined || info.user === null ? '' : AcFunParser.text(info.user.name);
    // 参考实现没取封面，这里顺带带上 videoInfo 里的 coverUrl（取不到则为空）
    result.cover = AcFunParser.secureUrl(AcFunParser.text(info.coverUrl));
    result.desc = description;
    result.medias = [media];
    return result;
  }

  /**
   * 解析内嵌的 `videoInfo`。
   *
   * 原实现写死了「还原两层转义」（先 `\\"` → `\"`，再 `\"` → `"`）；不同返回形态下
   * 层数会不一样（一层 / 两层 / 干脆没转义），所以这里依次尝试三种候选，取第一个能解析的。
   */
  private static parseVideoInfo(raw: string): AcVideoInfo | null {
    const candidates: string[] = [
      raw,
      AcFunParser.unescapeQuotes(raw),
      AcFunParser.unescapeQuotes(raw.split('\\\\"').join('\\"'))
    ];
    for (let i = 0; i < candidates.length; i++) {
      const text: string = candidates[i];
      let parsed: AcVideoInfo | null = null;
      try {
        parsed = JSON.parse(text) as AcVideoInfo;
      } catch (e) {
        parsed = null;
      }
      if (parsed !== null) {
        return parsed;
      }
    }
    return null;
  }

  /**
   * 取某一档 m3u8 地址。
   *
   * 参考实现读 `currentVideoInfo.ksPlayJson.adaptationSet[0].representation`，直链数组按
   * 4K → 360P 降序排列，固定取第 4 档（≈720P）；档位不足 4 个时退回首档（画质最高），避免直接抛错。
   */
  private static pickM3u8(info: AcVideoInfo): string {
    const current: AcCurrentVideoInfo | null | undefined = info.currentVideoInfo;
    if (current === undefined || current === null) {
      return '';
    }
    const rawKsPlay: AcKsPlay | string | null | undefined = current.ksPlayJson;
    if (rawKsPlay === undefined || rawKsPlay === null) {
      return '';
    }
    let ksPlay: AcKsPlay | null = null;
    if (typeof rawKsPlay === 'string') {
      ksPlay = AcFunParser.parseKsPlay(rawKsPlay);
    } else {
      ksPlay = rawKsPlay;
    }
    if (ksPlay === null) {
      return '';
    }
    const adaptationSet: AcAdaptationSet[] | null | undefined = ksPlay.adaptationSet;
    if (adaptationSet === undefined || adaptationSet === null || adaptationSet.length === 0) {
      return '';
    }
    const first: AcAdaptationSet = adaptationSet[0];
    const representations: AcRepresentation[] | null | undefined = first.representation;
    if (representations === undefined || representations === null) {
      return '';
    }
    const urls: string[] = [];
    for (let i = 0; i < representations.length; i++) {
      const one: string = AcFunParser.text(representations[i].url);
      if (one.length > 0) {
        urls.push(one);
      }
    }
    if (urls.length === 0) {
      return '';
    }
    return urls.length > 3 ? urls[3] : urls[0];
  }

  /** `ksPlayJson` 本身也是 JSON 字符串；转义层数不对时补一次还原再试 */
  private static parseKsPlay(text: string): AcKsPlay | null {
    let parsed: AcKsPlay | null = null;
    try {
      parsed = JSON.parse(text) as AcKsPlay;
    } catch (e) {
      parsed = null;
    }
    if (parsed !== null) {
      return parsed;
    }
    try {
      return JSON.parse(AcFunParser.unescapeQuotes(text)) as AcKsPlay;
    } catch (e) {
      return null;
    }
  }

  /** 识别链接归属与平台内 id（`acfun.cn/... ac=123` 与 `acfun.cn/v/ac123` 都认） */
  private static detect(url: string): AcFunLink | null {
    const raw: string = url.trim();
    if (raw.length === 0) {
      return null;
    }
    for (let i = 0; i < AcFunParser.RULES.length; i++) {
      const rule: AcFunRule = AcFunParser.RULES[i];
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
      return new AcFunLink(rule.kind, id, absolute);
    }
    return null;
  }

  /** 从 HTML 里抠出形如 `window.XXX = {...}</script>` 的内嵌 JSON 文本（对应原 extractInlineJson） */
  private static extractInlineJson(html: string, key: string, stopAt: string): string {
    if (html.length === 0) {
      return '';
    }
    const pattern: string =
      `${AcFunParser.escapeRegExp(key)}\\s*=\\s*([\\s\\S]*?)${AcFunParser.escapeRegExp(stopAt)}`;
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

  /** 把 `\"` 还原成 `"`、`\\/` 还原成 `/`（AcFun 的内嵌 JSON 会被转义一层，参考实现也是手工还原） */
  private static unescapeQuotes(text: string): string {
    return text.split('\\"').join('"').split('\\\\/').join('/');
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

  private static copyHeaders(src: Record<string, string>): Record<string, string> {
    const out: Record<string, string> = {};
    const keys: string[] = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      out[keys[i]] = src[keys[i]];
    }
    return out;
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

  private static text(value: string | null | undefined): string {
    return typeof value === 'string' ? value : '';
  }
}
