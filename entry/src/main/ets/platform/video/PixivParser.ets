/*
 * YunX (云析) 鸿蒙版 - Pixiv 插画 / 漫画解析
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 逐条对齐 Android 端 data/network/video/PixivParser.kt，产出每页的**原图直链**：
 * 1. `ajax/illust/{id}` 取标题/作者/简介/作品类型；
 * 2. `ajax/illust/{id}/pages` 取每一页的 `urls.original`（原图）。
 *
 * ★ cookie 是**浏览器 Cookie 串**（手动填写）：Pixiv 的登录页背后是 reCAPTCHA Enterprise 风控，
 *   在 App 内嵌 WebView 里走不完（原实现的 VideoPlatform.PIXIV 就标了 manualCookieOnly），
 *   所以这里不提供网页登录，只消费调用方传进来的 Cookie 串。
 *
 * ★ 匿名也能解析一部分公开作品（游客请求上面两个接口，公开作品的 `urls.original` 就是完整原图直链）；
 *   R18 / 受限作品以及其余部分作品**必须登录**才拿得到 —— 服务端会用同一个 `error` 字段表达
 *   「作品不存在」「登录态失效」「受限作品」，所以这里按**文案 + 这次有没有带 Cookie** 粗分，
 *   给出可操作的提示（与原实现的 VideoParseErrorKind 映射一致）。
 *   原实现还明确写了两点，这里照搬：**不做任何内容过滤**（能不能看 R18 取决于账号在 Pixiv 侧的设置），
 *   **不支持动图 ugoira**（`illustType == 2`，它是 zip 包 + 帧时长表，需要图像处理/合帧能力）。
 *
 * ★ `i.pximg.net` 有防盗链：直链请求**必须**带 `Referer: https://www.pixiv.net/`，否则一律 403。
 *
 * ★ 与原实现的差异：
 * - 鸿蒙端 VideoResult 没有 timestampSeconds / avatar / url 字段，故 `createDate`（ISO 时间）、
 *   作者头像、作品原始地址不再产出（原实现用 SimpleDateFormat 解析 createDate 的那段代码因此没有移植）。
 * - 鸿蒙端 VideoMedia 没有 fileName / quality 字段，故 `文件名主干_页码.扩展名` 与「原图」标签不再产出；
 *   图片统一放进 `images`（原实现放在 medias 里靠 kind 区分）。
 */

import { Log } from '../../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

/** 桌面 Chrome UA：Pixiv 的 ajax 接口按桌面会话下发完整字段 */
const UA_CHROME: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/131.0.0.0 Safari/537.36';

/** 原图 CDN（i.pximg.net）只校验 Referer，缺了直接 403 */
const REFERER: string = 'https://www.pixiv.net/';

const INFO_URL: string = 'https://www.pixiv.net/ajax/illust/';
const PAGES_SUFFIX: string = '/pages';

const URL_RE: RegExp = new RegExp('https?://[^\\s]+');
const ARTWORK_RE: RegExp = new RegExp('pixiv\\.net/(?:[a-z]{2}/)?artworks/(\\d+)', 'i');
const MEMBER_ILLUST_RE: RegExp = new RegExp('pixiv\\.net/member_illust\\.php\\?[^\\s]*illust_id=(\\d+)', 'i');

const TAIL_PUNCT: string = '。，,；;)]}\'"、！？…';

/** illustType：0 插画 / 1 漫画 / 2 动图（ugoira，本期不支持） */
const ILLUST_TYPE_UGOIRA: number = 2;

// ---------------------------------------------------------------- JSON 结构

interface PixivUrls {
  original?: string | null;
  regular?: string | null;
  small?: string | null;
  thumb?: string | null;
}

interface PixivBody {
  illustId?: string | null;
  illustType?: number | null;
  title?: string | null;
  description?: string | null;
  userId?: string | null;
  userName?: string | null;
  createDate?: string | null;
  urls?: PixivUrls | null;
  pageCount?: number | null;
  xRestrict?: number | null;
  sl?: number | null;
  isLogin?: boolean | null;
}

/** `ajax/illust/{id}` */
interface PixivInfo {
  error?: boolean | null;
  message?: string | null;
  body?: PixivBody | null;
}

interface PixivPage {
  urls?: PixivUrls | null;
  width?: number | null;
  height?: number | null;
}

/** `ajax/illust/{id}/pages` */
interface PixivPages {
  error?: boolean | null;
  message?: string | null;
  body?: (PixivPage | null)[] | null;
}

// ---------------------------------------------------------------- 纯函数

/** 取字符串字段：非字符串（含缺失、JSON null）与字面 "null" 一律当空串 */
function txt(v: string | null | undefined): string {
  if (typeof v !== 'string') {
    return '';
  }
  if (v.length === 0 || v === 'null') {
    return '';
  }
  return v;
}

function headersWith(cookie: string): Record<string, string> {
  const h: Record<string, string> = {};
  h['User-Agent'] = UA_CHROME;
  h['Referer'] = REFERER;
  h['Accept'] = 'application/json';
  if (cookie.length > 0) {
    h['Cookie'] = cookie;
  }
  return h;
}

function trimTail(url: string): string {
  let end: number = url.length;
  while (end > 0 && TAIL_PUNCT.indexOf(url.charAt(end - 1)) >= 0) {
    end--;
  }
  return url.substring(0, end);
}

function extractUrl(text: string): string {
  const m: RegExpExecArray | null = URL_RE.exec(text.trim());
  if (m === null) {
    return '';
  }
  return trimTail(m[0]);
}

/** 作品 id：/artworks/<id> 与 member_illust.php?...illust_id=<id> 两种链接都认 */
function artworkIdOf(url: string): string {
  const m: RegExpExecArray | null = ARTWORK_RE.exec(url);
  if (m !== null) {
    return m[1];
  }
  const legacy: RegExpExecArray | null = MEMBER_ILLUST_RE.exec(url);
  if (legacy !== null) {
    return legacy[1];
  }
  return '';
}

/** HTTP 状态码 → 中文可读文案（对齐 Android 端 VideoHttp.requireSuccess 的分类） */
function httpFailure(what: string, status: number): string {
  if (status === 403 || status === 418 || status === 429) {
    return `${what}被 Pixiv 风控拦截（HTTP ${status}），请稍后重试或重新填写 Cookie`;
  }
  if (status === 404 || status === 410) {
    return `${what}不存在或已被删除（HTTP ${status}）`;
  }
  return `${what}请求失败（HTTP ${status}）`;
}

/** 一页的 `urls.original` */
function originalOf(urls: PixivUrls | null | undefined): string {
  if (urls === null || urls === undefined) {
    return '';
  }
  return txt(urls.original);
}

// ---------------------------------------------------------------- 解析器

export class PixivParser implements VideoParser {
  platform(): VideoPlatform {
    return VideoPlatform.PIXIV;
  }

  match(url: string): boolean {
    const text: string = url.trim();
    if (text.length === 0) {
      return false;
    }
    return ARTWORK_RE.test(text) || MEMBER_ILLUST_RE.test(text);
  }

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const rawUrl: string = extractUrl(url);
    if (rawUrl.length === 0) {
      throw new Error('没有在输入里找到 Pixiv 作品链接');
    }
    const id: string = artworkIdOf(rawUrl);
    if (id.length === 0) {
      throw new Error('Pixiv 链接里没有识别到作品 id');
    }

    const info: PixivInfo = await this.getInfo(`${INFO_URL}${id}`, cookie, 'Pixiv 作品信息');
    if (info.error === true) {
      throw new Error(PixivParser.describeError(txt(info.message), cookie));
    }
    const body: PixivBody | null | undefined = info.body;
    if (body === null || body === undefined) {
      throw new Error('Pixiv 接口没有返回作品信息');
    }
    const illustType: number = typeof body.illustType === 'number' ? body.illustType : -1;
    if (illustType === ILLUST_TYPE_UGOIRA) {
      throw new Error('不支持 Pixiv 动图（ugoira）作品：它需要把帧合成为 GIF/视频，本版本不做');
    }

    const images: VideoMedia[] = [];
    const pages: PixivPages = await this.getPages(`${INFO_URL}${id}${PAGES_SUFFIX}`, cookie, 'Pixiv 作品分页');
    const pageList: (PixivPage | null)[] | null | undefined = pages.body;
    if (pageList !== null && pageList !== undefined) {
      for (let i = 0; i < pageList.length; i++) {
        const page: PixivPage | null = pageList[i];
        if (page === null) {
          continue;
        }
        const original: string = originalOf(page.urls);
        if (original.length === 0) {
          continue;
        }
        images.push(this.imageMedia(original, cookie));
      }
    }
    // 兜底：pages 拿不到时用作品信息里的首图（至少能下一张，而不是整条失败）
    if (images.length === 0) {
      const fallback: string = originalOf(body.urls);
      if (fallback.length > 0) {
        images.push(this.imageMedia(fallback, cookie));
      }
    }
    if (images.length === 0) {
      throw new Error('这个 Pixiv 作品没有取到任何原图（可能是受限作品，或需要登录后重试）');
    }

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.PIXIV;
    result.title = txt(body.title);
    result.author = txt(body.userName);
    result.cover = images[0].url;
    result.desc = txt(body.description);
    result.images = images;
    Log.info(`Pixiv 作品解析完成：${id}，共 ${images.length} 张原图`);
    return result;
  }

  // -------------------------------------------------------- 内部

  private imageMedia(url: string, cookie: string): VideoMedia {
    const media: VideoMedia = new VideoMedia();
    media.url = url;
    media.kind = 'image';
    media.headers = headersWith(cookie);
    media.size = -1;
    return media;
  }

  /**
   * `error` 字段的文案 → 可操作的中文提示（对齐原实现的 kind 映射）：
   * - 含 "not found" → 作品不存在；
   * - 含 "login" / "session" → 登录态失效；
   * - 没带 Cookie → 该作品需要登录（R18/受限作品走这一支）；
   * - 其余 → 平台侧错误（风控/改版）。
   */
  private static describeError(message: string, cookie: string): string {
    const lower: string = message.toLowerCase();
    if (lower.indexOf('not found') >= 0) {
      return `Pixiv 作品不存在或已被删除（${message}）`;
    }
    const needsLogin: boolean = lower.indexOf('login') >= 0 || lower.indexOf('session') >= 0;
    if (needsLogin) {
      return 'Pixiv 登录态已失效：请在账号页重新填写浏览器 Cookie';
    }
    if (cookie.length === 0) {
      return '这个 Pixiv 作品需要登录才能解析（R18 / 受限作品常见）：请在账号页填写浏览器 Cookie 后重试';
    }
    return `Pixiv 接口返回错误：${message}`;
  }

  /** 作品信息（`ajax/illust/{id}`）：body 是单个对象 */
  private async getInfo(url: string, cookie: string, what: string): Promise<PixivInfo> {
    const text: string = await this.getText(url, cookie, what);
    let parsed: PixivInfo | null = null;
    try {
      parsed = JSON.parse(text) as PixivInfo;
    } catch (e) {
      Log.err('Pixiv 作品信息响应解析失败', e as Error);
    }
    if (parsed === null) {
      throw new Error(`${what}返回的不是合法 JSON`);
    }
    return parsed;
  }

  /** 作品分页（`ajax/illust/{id}/pages`）：body 是数组，故单独一个解析入口 */
  private async getPages(url: string, cookie: string, what: string): Promise<PixivPages> {
    const text: string = await this.getText(url, cookie, what);
    let parsed: PixivPages | null = null;
    try {
      parsed = JSON.parse(text) as PixivPages;
    } catch (e) {
      Log.err('Pixiv 分页响应解析失败', e as Error);
    }
    if (parsed === null) {
      throw new Error(`${what}返回的不是合法 JSON`);
    }
    return parsed;
  }

  private async getText(url: string, cookie: string, what: string): Promise<string> {
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.get(url, headersWith(cookie)));
    } catch (e) {
      HttpClient.logFailure(what, e as Error);
      throw new Error(`${what}请求失败：网络异常`);
    }
    if (res.status < 200 || res.status >= 300) {
      throw new Error(httpFailure(what, res.status));
    }
    return res.text;
  }
}
