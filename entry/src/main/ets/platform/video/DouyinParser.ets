/*
 * YunX (云析) 鸿蒙版 - 抖音解析器（视频 + 图文/图集）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/network/video/DouyinParser.kt（只读参考），行为逐条对齐：
 * 短链/长链识别 → 注册匿名 ttwid → 请求 iesdouyin 分享页 → 从 HTML 里抠出
 * `window._ROUTER_DATA` → 取 `loaderData['video_(id)/page'].videoInfoRes.item_list[0]` →
 * 视频走 `aweme/v1/play` 端点探测无水印直链，图集则逐张取原图。
 *
 * ★★ 与 Android 原实现的**能力差异**（必须如实告知上层，不要当成已可用）：
 * 1. **抖音主路线（隐藏 WebView）没有移植**。原实现的分享页 HTTP 路线自 2026-10 起已经拿不到数据：
 *    `iesdouyin.com/share/...` 会 302 到 `www.douyin.com/...`，而纯 HTTP 拿到的是 `byted_acrawler`
 *    JS 挑战页（页面里没有作品数据）；页面里的 JSON 接口（`aweme/v1/web/aweme/detail` 等）要求
 *    `a_bogus` / `X-Bogus` / `x-secsdk-web-signature` 等**每请求不同的 JS 计算签名**。
 *    本文件只移植了「无签名 HTTP 路线」，因此**大概率会返回「分享页里没有 window._ROUTER_DATA」**。
 *    要真正可用必须补：用鸿蒙 `Web` 组件打开 `https://www.douyin.com/{video|note}/{id}`，等挑战过完
 *    再执行取数脚本（原实现的 `EXTRACT_JS` / `XHR_DETAIL_HOOK_JS` 可原样复用）——属于 UI 层工作，
 *    本次不写 UI，故未实现。
 * 2. **拿不到 302 之后的终址**：鸿蒙 `http` 会自动跟随跳转且**不回传最终 URL**（`HttpResponse` 里
 *    没有该字段，也没有 `followRedirects` 开关）。所以：
 *    - 短链展开靠「直接请求短链、响应体即终页」，id 从终页 HTML 反查；
 *    - `probePlay` 只能拿到文件体积，直链保留 `aweme/v1/play` 端点本身（下载时由系统再跳一次），
 *      而 Android 端存的是跳转后的 CDN 终址；
 *    - ttwid 注册时无法禁止跳转，`Set-Cookie` 也只能读拍平后的字符串（可能丢掉第二条 Cookie）。
 * 3. `_ROUTER_DATA` 里的键 `video_(id)/page` 带括号斜杠，声明不成接口字段；ArkTS 不允许
 *    `obj[key]`（只允许 Record<string,string>），所以改用文本扫描切出该成员的值原文（[DouyinJsonReader]）。
 * 4. 契约差异：`VideoMedia` 没有 fileName / quality / motionUrl / isHls 字段，所以
 *    文件名、清晰度标签、（图文里的）动图资源这三样**没有承载处**，已省略（动图只能当静图取）。
 */

import { Log } from '../../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

/** 页面数据形态不对 —— 只有这一类才值得换一枚 ttwid 重试（网络失败重试是白搭） */
class DouyinDataError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'DouyinDataError';
  }
}

/** 链接识别规则（顺序即优先级，逐条照搬 Android VideoLinkParser 的抖音段） */
class DouyinRule {
  kind: string = '';
  pattern: RegExp = new RegExp('');
  constructor(kind: string, pattern: string) {
    this.kind = kind;
    this.pattern = new RegExp(pattern, 'i');
  }
}

/** 平台内识别结果；short 为 true 时 id 为空（要等跳转之后才有） */
class DouyinLink {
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

/** 一次抓到的分享页 */
class DouyinPage {
  url: string = '';
  html: string = '';
  id: string = '';
  constructor(url: string, html: string, id: string) {
    this.url = url;
    this.html = html;
    this.id = id;
  }
}

/** 探到的无水印直链 */
class DouyinResolved {
  url: string = '';
  size: number = 0;
  headers: Record<string, string> = {};
  constructor(url: string, size: number, headers: Record<string, string>) {
    this.url = url;
    this.size = size;
    this.headers = headers;
  }
}

/** JSON 文本里的一个顶层成员（不能用 obj[key] 取动态键，只能按文本切） */
class DouyinJsonMember {
  key: string = '';
  value: string = '';
  constructor(key: string, value: string) {
    this.key = key;
    this.value = value;
  }
}

// ---------------------------------------------------------------------------
// 分享页结构（JSON.parse 之后用 as 断言；字段名与原实现一致，snake_case / camelCase 都开）
// ---------------------------------------------------------------------------

interface DyUrlNode {
  url_list?: string[] | null;
  urlList?: string[] | null;
  uri?: string | null;
}

interface DyImageItem extends DyUrlNode {
  video?: DyUrlNode | null;
}

interface DyVideoNode {
  play_addr?: DyUrlNode | null;
  playAddr?: DyUrlNode | null;
  cover?: DyUrlNode | null;
  origin_cover?: DyUrlNode | null;
  bit_rate?: DyVideoNode[] | null;
  bitRate?: DyVideoNode[] | null;
}

interface DyAuthorNode {
  nickname?: string | null;
  unique_id?: string | null;
  avatar_thumb?: DyUrlNode | null;
  avatar_medium?: DyUrlNode | null;
}

interface DyAwemeItem {
  desc?: string | null;
  images?: DyImageItem[] | null;
  video?: DyVideoNode | null;
  author?: DyAuthorNode | null;
  create_time?: number | null;
  createTime?: number | null;
}

interface DyVideoInfoRes {
  item_list?: DyAwemeItem[] | null;
  itemList?: DyAwemeItem[] | null;
}

interface DyLoaderPage {
  videoInfoRes?: DyVideoInfoRes | null;
  video_info_res?: DyVideoInfoRes | null;
  itemId?: string | null;
  item_id?: string | null;
  isSpider?: boolean | null;
}

export class DouyinParser implements VideoParser {
  private static readonly UA_IPHONE: string =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 ' +
    '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  private static readonly IESDOUYIN_REFERER: string = 'https://www.iesdouyin.com/';

  private static readonly TTWID_REGISTER_URL: string = 'https://ttwid.bytedance.com/ttwid/union/register/';

  /** 探测无水印直链时依次尝试的清晰度（顺序与原实现一致，最终取体积最大的一路） */
  private static readonly PLAY_RATIOS: string[] = ['1080p', '720p', '540p', '360p'];

  /** 识别规则：短链优先于长链（与原 VideoLinkParser 的顺序一致） */
  private static readonly RULES: DouyinRule[] = [
    new DouyinRule('short', 'v\\.douyin\\.com/[A-Za-z0-9_\\-]+'),
    new DouyinRule('short', 'jx\\.douyin\\.com/[A-Za-z0-9_\\-]+'),
    new DouyinRule('video', '(?:www\\.)?douyin\\.com/(video|note)/(\\d{10,})'),
    new DouyinRule('video', 'douyin\\.com/[^\\s]*[?&]modal_id=(\\d{10,})'),
    new DouyinRule('video', 'iesdouyin\\.com/share/(?:slides|video|note)/(\\d{10,})'),
    new DouyinRule('video', 'm\\.douyin\\.com/share/(?:slides|video|note)/(\\d{10,})'),
    new DouyinRule('video', 'jingxuan\\.douyin\\.com/m/(?:slides|video|note)/(\\d{10,})')
  ];

  /** 内容区间 `bytes 0-1/12345` 里的总长度 */
  private static readonly CONTENT_RANGE_TOTAL: RegExp = new RegExp('/(\\d+)\\s*$');

  /** 从 play_addr 直链里反查 video_id 查询参数 */
  private static readonly VIDEO_ID_RE: RegExp = new RegExp('[?&]video_id=([^&\\s]+)');

  /** 从原始链接里还原分享页类型（识别层把 video/note/slides 都压成了 kind=video） */
  private static readonly TYPE_RE: RegExp = new RegExp('/(?:share/)?(video|note|slides)/');

  private static readonly TTWID_RE: RegExp = new RegExp('ttwid=([^;\\s]+)');

  /**
   * 进程内缓存的匿名 ttwid（与原实现的 `@Volatile private var` 一致，用静态字段做进程级缓存；
   * 解析器每次由 VideoRegistry `new` 出来，实例字段会导致每次解析都重新注册）。
   * 原实现并发下最坏是两个解析同时注册并互相覆盖，结果等价、无副作用，故同样不加锁。
   */
  private static cachedTtwid: string = '';

  platform(): VideoPlatform {
    return VideoPlatform.DOUYIN;
  }

  match(url: string): boolean {
    return DouyinParser.detect(url) !== null;
  }

  // ------------------------------------------------------------------ 主流程

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const link: DouyinLink | null = DouyinParser.detect(url);
    if (link === null) {
      throw new Error('这不是抖音链接，无法解析');
    }

    const item: DyAwemeItem = await this.fetchWork(link, cookie);
    const mediaHeaders: Record<string, string> = this.buildMediaHeaders(cookie);

    const title: string = DouyinParser.text(item.desc);
    const medias: VideoMedia[] = [];
    const images: VideoMedia[] = [];
    let cover: string = '';

    const imageList: DyImageItem[] | null | undefined = item.images;
    const video: DyVideoNode | null | undefined = item.video;
    if (imageList !== undefined && imageList !== null && imageList.length > 0) {
      // 图文：原实现对每张图随机取一条 url_list，这里固定取第一条以保证结果可复现
      for (let i = 0; i < imageList.length; i++) {
        const one: string = DouyinParser.firstUrl(imageList[i]);
        if (one.length === 0) {
          continue;
        }
        if (cover.length === 0) {
          cover = one;
        }
        images.push(DouyinParser.imageMedia(one, mediaHeaders));
      }
    } else if (video !== undefined && video !== null) {
      const resolved: DouyinResolved | null = await this.resolveVideo(video, mediaHeaders);
      if (resolved !== null) {
        cover = DouyinParser.firstUrl(video.cover);
        if (cover.length === 0) {
          cover = DouyinParser.firstUrl(video.origin_cover);
        }
        medias.push(DouyinParser.videoMedia(resolved));
      }
    }

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.DOUYIN;
    result.title = title;
    result.author = DouyinParser.authorName(item.author);
    result.cover = cover;
    // 抖音的「文案」就是 desc（标题也取它），单独落到 desc 供结果页展示/复制
    result.desc = title;
    result.medias = medias;
    result.images = images;
    return result;
  }

  // ------------------------------------------------------------------ 分享页

  /**
   * 拉分享页并取出作品对象；**服务端没给作品数据时，换一枚新的匿名 ttwid 再试一次**。
   *
   * 抖音按匿名 Cookie（ttwid）决定要不要在 SSR 里塞作品数据：缓存那枚被风控标记后，
   * 后续每次都只会返回「有元数据、没有 videoInfoRes」的页面。原实现靠重新注册自愈，这里照搬。
   */
  private async fetchWork(link: DouyinLink, cookie: string): Promise<DyAwemeItem> {
    let lastError: Error = new Error('抖音解析失败');
    for (let attempt = 0; attempt < 2; attempt++) {
      const ttwid: string = attempt === 0 ? await this.ensureTtwid() : await this.renewTtwid();
      // 抖音无需登录，cookie 正常为空；带上只是兼容上层塞了账号 Cookie 的情况
      const cookieHeader: string = cookie.length === 0 ? ttwid : `${ttwid}; ${cookie}`;
      const headers: Record<string, string> = {};
      headers['User-Agent'] = DouyinParser.UA_IPHONE;
      headers['Referer'] = DouyinParser.IESDOUYIN_REFERER;
      headers['Cookie'] = cookieHeader;

      try {
        const page: DouyinPage = await this.fetchPage(link, headers);
        const routerJson: string = DouyinParser.extractInlineJson(page.html, 'window._ROUTER_DATA', '</script>');
        if (routerJson.length === 0) {
          throw new DouyinDataError('抖音分享页里没有 window._ROUTER_DATA：' +
            '纯 HTTP 拿到的是 byted_acrawler 挑战页（需要 Web 组件跑 JS 才能出数据），' +
            '请改用带 Web 组件的解析路径');
        }
        try {
          return DouyinParser.extractItem(routerJson, page.id);
        } catch (extractErr) {
          // 若 _ROUTER_DATA 缺 videoInfoRes 但带出了 itemId，尝试用 iteminfo 接口兜底一次
          const emsg: string = (extractErr as Error).message;
          const idMatch: RegExpExecArray | null = /itemId=(\d{10,})/.exec(emsg);
          const resolvedId: string = idMatch !== null && idMatch.length > 1 ? idMatch[1] : page.id;
          if (resolvedId.length > 0) {
            const fallbackItem: DyAwemeItem | null = await this.fetchItemInfo(resolvedId, headers);
            if (fallbackItem !== null) {
              return fallbackItem;
            }
          }
          throw extractErr as Error;
        }
      } catch (e) {
        const err: Error = e as Error;
        lastError = err;
        if (!(err instanceof DouyinDataError) || attempt === 1) {
          throw err;
        }
        Log.warn(`抖音分享页数据不对，换一枚 ttwid 重试：${err.message}`);
      }
    }
    throw lastError;
  }

  /**
   * 取分享页 HTML。
   *
   * 长链：按 id 拼 `iesdouyin.com/share/{type}/{id}/`（与原实现一致）。
   * 短链：鸿蒙 http 自动跟随 302 且不回传终址，所以**直接请求短链、响应体就是终页**；
   *       终页里若没有 `_ROUTER_DATA`，再从 HTML 反查作品 id 走一次长链。
   */
  private async fetchPage(link: DouyinLink, headers: Record<string, string>): Promise<DouyinPage> {
    if (!link.short) {
      const pageUrl: string = DouyinParser.shareUrl(link);
      const html: string = await DouyinParser.getText(pageUrl, headers, '抖音分享页');
      return new DouyinPage(pageUrl, html, link.id);
    }
    const html: string = await DouyinParser.getText(link.url, headers, '抖音短链页面');
    if (DouyinParser.extractInlineJson(html, 'window._ROUTER_DATA', '</script>').length > 0) {
      return new DouyinPage(link.url, html, '');
    }
    const found: DouyinLink | null = DouyinParser.detect(html);
    if (found !== null && !found.short && found.id.length > 0) {
      const pageUrl: string = DouyinParser.shareUrl(found);
      const pageHtml: string = await DouyinParser.getText(pageUrl, headers, '抖音分享页');
      return new DouyinPage(pageUrl, pageHtml, found.id);
    }
    return new DouyinPage(link.url, html, '');
  }

  /** 用 iesdouyin iteminfo 接口兜底获取作品详情 */
  private async fetchItemInfo(itemId: string, headers: Record<string, string>): Promise<DyAwemeItem | null> {
    try {
      const url: string = `https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids=${encodeURIComponent(itemId)}`;
      const res: HttpResponse = await HttpClient.send(HttpRequest.get(url, headers));
      if (!res.ok() || res.text.length === 0) {
        return null;
      }
      const parsed: DyVideoInfoRes = JSON.parse(res.text) as DyVideoInfoRes;
      const list: DyAwemeItem[] | null | undefined = parsed.item_list !== undefined && parsed.item_list !== null
        ? parsed.item_list : parsed.itemList;
      if (list !== undefined && list !== null && list.length > 0) {
        return list[0];
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  /**
   * 从 `window._ROUTER_DATA` 里取出作品对象。
   *
   * 字段名按原实现走：`loaderData` 下的 `video_(id)/page` 或 `note_(id)/page`，
   * 里面是 `videoInfoRes.item_list`。这两个键带括号和斜杠，不能声明成接口字段，
   * 所以先用文本扫描把它们的值原文切出来，再 `JSON.parse`。
   */
  private static extractItem(routerJson: string, expectedId: string): DyAwemeItem {
    const loaderText: string = DouyinJsonReader.memberValue(routerJson, ['loaderData']);
    if (loaderText.length === 0) {
      throw new DouyinDataError('抖音分享页缺少 loaderData');
    }
    let pageText: string = DouyinJsonReader.memberValue(
      loaderText, ['video_(id)/page', 'note_(id)/page', 'slides_(id)/page']);
    if (pageText.length === 0) {
      // 兜底：遍历 loaderData 下所有成员，找包含 videoInfoRes / video_info_res 的页面对象
      const members: DouyinJsonMember[] = DouyinJsonReader.members(loaderText);
      const keys: string[] = [];
      for (let i = 0; i < members.length; i++) {
        const m: DouyinJsonMember = members[i];
        keys.push(m.key);
        if (m.value.indexOf('"videoInfoRes"') >= 0 || m.value.indexOf('"video_info_res"') >= 0) {
          pageText = m.value;
          break;
        }
      }
      if (pageText.length === 0) {
        throw new DouyinDataError(`抖音分享页缺少 video_(id)/page / note_(id)/page（keys=[${keys.join(',')}]）`);
      }
    }
    const page: DyLoaderPage | null = DouyinParser.asLoaderPage(pageText);
    if (page === null) {
      throw new DouyinDataError('抖音分享页里的作品页数据不是合法 JSON');
    }
    const videoInfoRes: DyVideoInfoRes | null | undefined =
      page.videoInfoRes !== undefined && page.videoInfoRes !== null ? page.videoInfoRes : page.video_info_res;
    const itemList: DyAwemeItem[] | null | undefined = videoInfoRes === undefined || videoInfoRes === null
      ? undefined
      : (videoInfoRes.item_list !== undefined && videoInfoRes.item_list !== null
        ? videoInfoRes.item_list : videoInfoRes.itemList);
    // 原实现是 choice(item_list) 随机取一条，这里固定取第一条（通常也只有一条）
    if (itemList !== undefined && itemList !== null && itemList.length > 0) {
      return itemList[0];
    }

    // 走到这里说明**服务端没给作品数据**（HTTP 200 但没有 videoInfoRes）：
    // 把实测到的事实带进报错里，让「哪一层缺了 / id 对不对 / 是否被判成爬虫」一眼可辨
    const hasInfoRes: string = videoInfoRes === undefined || videoInfoRes === null ? '缺少' : '存在';
    const itemCount: string = itemList === undefined || itemList === null
      ? '缺少' : `长度=${itemList.length}`;
    const echoedId: string = DouyinParser.text(page.itemId).length > 0
      ? DouyinParser.text(page.itemId) : DouyinParser.text(page.item_id);
    const spider: string = page.isSpider === true ? 'true' : 'false';
    throw new DouyinDataError(`抖音没有返回作品数据（videoInfoRes=${hasInfoRes}, item_list=${itemCount}, ` +
      `itemId=${echoedId.length > 0 ? echoedId : '缺少'}, 请求 id=${expectedId}, isSpider=${spider}）`);
  }

  private static asLoaderPage(text: string): DyLoaderPage | null {
    try {
      return JSON.parse(DouyinParser.stripJsonTail(text)) as DyLoaderPage;
    } catch (e) {
      return null;
    }
  }

  // ------------------------------------------------------------------ 直链

  private async resolveVideo(video: DyVideoNode,
    mediaHeaders: Record<string, string>): Promise<DouyinResolved | null> {
    const playAddr: DyUrlNode | null | undefined =
      video.play_addr !== undefined && video.play_addr !== null ? video.play_addr : video.playAddr;
    const token: string = DouyinParser.playToken(playAddr);
    if (token.length > 0) {
      // 优先走 play 端点：能同时拿到无水印直链与真实文件大小
      const probed: DouyinResolved | null = await this.probePlay(token, mediaHeaders);
      if (probed !== null) {
        return probed;
      }
    }
    // 回退：直接用 play_addr 直链，把 playwm 换成 play 去水印（参考实现的关键一步）
    const fallback: string = DouyinParser.firstUrl(playAddr);
    if (fallback.length === 0) {
      return null;
    }
    return new DouyinResolved(fallback.replace('playwm', 'play'), 0, mediaHeaders);
  }

  /** 有 `uri` 用 `uri`，否则遍历 play_addr 直链从 `video_id` 查询参数里取（与原实现一致） */
  private static playToken(playAddr: DyUrlNode | null | undefined): string {
    if (playAddr === undefined || playAddr === null) {
      return '';
    }
    const uri: string = DouyinParser.text(playAddr.uri);
    if (uri.length > 0) {
      return uri;
    }
    const list: string[] | null | undefined =
      playAddr.url_list !== undefined && playAddr.url_list !== null ? playAddr.url_list : playAddr.urlList;
    if (list === undefined || list === null) {
      return '';
    }
    for (let i = 0; i < list.length; i++) {
      const one: string = list[i];
      if (typeof one !== 'string') {
        continue;
      }
      const m: RegExpExecArray | null = DouyinParser.VIDEO_ID_RE.exec(one);
      if (m !== null && m.length > 1 && m[1].length > 0) {
        return m[1];
      }
    }
    return '';
  }

  /**
   * 逐个清晰度探测 play 端点，取**总文件体积最大**的一路（体积大即更清晰）。
   * 用 `Range: bytes=0-1` 只取 1 字节，从 `Content-Range`/`Content-Length` 拿到总长；
   * 单路失败（超时/被拒）不影响其它清晰度。
   *
   * ★ 与原实现的差异：鸿蒙 http 不回传 302 之后的终址，所以这里保留 play 端点本身作为直链
   *   （下载器必须允许跳转），而 Android 端存的是跳转后的 CDN 地址。
   */
  private async probePlay(videoId: string, mediaHeaders: Record<string, string>): Promise<DouyinResolved | null> {
    let best: DouyinResolved | null = null;
    for (let i = 0; i < DouyinParser.PLAY_RATIOS.length; i++) {
      const ratio: string = DouyinParser.PLAY_RATIOS[i];
      const url: string = `https://aweme.snssdk.com/aweme/v1/play/?video_id=${videoId}&ratio=${ratio}`;
      const probeHeaders: Record<string, string> = DouyinParser.copyHeaders(mediaHeaders);
      probeHeaders['Range'] = 'bytes=0-1';
      let res: HttpResponse = new HttpResponse();
      try {
        res = await HttpClient.send(HttpRequest.get(url, probeHeaders));
      } catch (e) {
        continue;
      }
      if (!res.ok()) {
        continue;
      }
      const size: number = DouyinParser.responseSize(res.headers);
      if (size <= 0) {
        continue;
      }
      const candidate: DouyinResolved = new DouyinResolved(url, size, mediaHeaders);
      if (best === null || candidate.size > best.size) {
        best = candidate;
      }
    }
    return best;
  }

  private static responseSize(headers: Record<string, string>): number {
    const contentRange: string = DouyinParser.header(headers, 'content-range');
    if (contentRange.length > 0) {
      const m: RegExpExecArray | null = DouyinParser.CONTENT_RANGE_TOTAL.exec(contentRange);
      if (m !== null && m.length > 1) {
        const total: number = Number.parseInt(m[1], 10);
        if (!Number.isNaN(total) && total > 0) {
          return total;
        }
      }
    }
    const contentLength: string = DouyinParser.header(headers, 'content-length');
    if (contentLength.length > 0) {
      const total: number = Number.parseInt(contentLength.trim(), 10);
      if (!Number.isNaN(total) && total > 0) {
        return total;
      }
    }
    return 0;
  }

  // ------------------------------------------------------------------ ttwid

  private async ensureTtwid(): Promise<string> {
    if (DouyinParser.cachedTtwid.length > 0) {
      return DouyinParser.cachedTtwid;
    }
    DouyinParser.cachedTtwid = await this.registerTtwid();
    return DouyinParser.cachedTtwid;
  }

  /** 丢掉缓存里的 ttwid 并重新注册一枚（缓存那枚可能已被风控标记） */
  private async renewTtwid(): Promise<string> {
    DouyinParser.cachedTtwid = '';
    DouyinParser.cachedTtwid = await this.registerTtwid();
    return DouyinParser.cachedTtwid;
  }

  /**
   * 注册匿名 ttwid。
   *
   * ★ 原实现这里直接读 OkHttp 的 `headers.values("Set-Cookie")`，因为 ttwid 藏在多条
   *   `Set-Cookie` 里；鸿蒙的 `HttpResponse.header` 是拍平成 Record 的（同名只留一条），
   *   所以这里退化成「从 set-cookie 字符串里正则取第一枚 ttwid」，偶尔会少取一次，
   *   但注册接口通常只发一条。
   */
  private async registerTtwid(): Promise<string> {
    const body: string =
      '{"region":"cn","aid":1768,"needFid":false,"service":"www.iesdouyin.com","union":true,"fid":""}';
    const headers: Record<string, string> = {};
    headers['User-Agent'] = DouyinParser.UA_IPHONE;
    headers['Referer'] = DouyinParser.IESDOUYIN_REFERER;
    headers['Content-Type'] = 'application/json';

    let res: HttpResponse = new HttpResponse();
    try {
      res = await HttpClient.send(HttpRequest.post(DouyinParser.TTWID_REGISTER_URL, body, headers));
    } catch (e) {
      throw new Error(`抖音 ttwid 注册请求失败：${(e as Error).message}`);
    }
    if (!res.ok()) {
      throw new Error(`抖音 ttwid 注册失败（HTTP ${res.status}）`);
    }
    const registered: string = DouyinParser.extractTtwid(DouyinParser.header(res.headers, 'set-cookie'));
    if (registered.length > 0) {
      return registered;
    }
    // 原实现还会再请求一次 redirect_url 补全 union 注册；这里尽力而为，失败不影响本次解析
    const redirectUrl: string = DouyinParser.jsonStringField(res.text, 'redirect_url');
    if (redirectUrl.length > 0) {
      const second: Record<string, string> = {};
      second['User-Agent'] = DouyinParser.UA_IPHONE;
      second['Referer'] = DouyinParser.IESDOUYIN_REFERER;
      try {
        const cb: HttpResponse = await HttpClient.send(HttpRequest.get(redirectUrl, second));
        const fromCallback: string = DouyinParser.extractTtwid(DouyinParser.header(cb.headers, 'set-cookie'));
        if (fromCallback.length > 0) {
          return fromCallback;
        }
      } catch (e) {
        Log.warn(`抖音 ttwid 回调请求失败，忽略：${(e as Error).message}`);
      }
    }
    throw new Error('抖音 ttwid 注册后没有拿到 Cookie，分享页会被挡在验证页');
  }

  private static extractTtwid(setCookie: string): string {
    if (setCookie.length === 0) {
      return '';
    }
    const m: RegExpExecArray | null = DouyinParser.TTWID_RE.exec(setCookie);
    if (m === null || m.length < 2) {
      return '';
    }
    return `ttwid=${m[1].trim()}`;
  }

  // ------------------------------------------------------------------ 工具

  /** 识别链接归属与平台内 id / 类型；不匹配返回 null */
  private static detect(url: string): DouyinLink | null {
    const raw: string = url.trim();
    if (raw.length === 0) {
      return null;
    }
    for (let i = 0; i < DouyinParser.RULES.length; i++) {
      const rule: DouyinRule = DouyinParser.RULES[i];
      const m: RegExpExecArray | null = rule.pattern.exec(raw);
      if (m === null) {
        continue;
      }
      // 最后一个非空分组就是 id（`douyin.com/(video|note)/(\d+)` 的第 1 组是类型，第 2 组才是 id）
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
      return new DouyinLink(isShort ? 'short' : rule.kind, isShort ? '' : id, absolute, isShort);
    }
    return null;
  }

  /** 作品页类型：`note` = 图文，其它（slides / 弹层 id / 短链）都先按 `video` 打开 */
  private static pathType(link: DouyinLink): string {
    const m: RegExpExecArray | null = DouyinParser.TYPE_RE.exec(link.url);
    if (m !== null && m.length > 1 && m[1] === 'note') {
      return 'note';
    }
    return 'video';
  }

  private static shareUrl(link: DouyinLink): string {
    return `https://www.iesdouyin.com/share/${DouyinParser.pathType(link)}/${link.id}/`;
  }

  /** 媒体直链请求头；原实现只带 iOS UA + Referer，这里在有 Cookie 时一并带上（更抗 403） */
  private buildMediaHeaders(cookie: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['User-Agent'] = DouyinParser.UA_IPHONE;
    headers['Referer'] = DouyinParser.IESDOUYIN_REFERER;
    const ttwid: string = DouyinParser.cachedTtwid;
    const cookieHeader: string = cookie.length === 0 ? ttwid : `${ttwid}; ${cookie}`;
    if (cookieHeader.trim().length > 0) {
      headers['Cookie'] = cookieHeader.trim();
    }
    return headers;
  }

  private static imageMedia(url: string, headers: Record<string, string>): VideoMedia {
    const media: VideoMedia = new VideoMedia();
    media.url = DouyinParser.secureUrl(url);
    media.kind = 'image';
    media.headers = DouyinParser.copyHeaders(headers);
    media.size = 0;
    return media;
  }

  private static videoMedia(resolved: DouyinResolved): VideoMedia {
    const media: VideoMedia = new VideoMedia();
    media.url = DouyinParser.secureUrl(resolved.url);
    media.kind = 'video';
    media.headers = DouyinParser.copyHeaders(resolved.headers);
    media.size = resolved.size;
    return media;
  }

  private static firstUrl(node: DyUrlNode | null | undefined): string {
    if (node === undefined || node === null) {
      return '';
    }
    const list: string[] | null | undefined =
      node.url_list !== undefined && node.url_list !== null ? node.url_list : node.urlList;
    if (list === undefined || list === null) {
      return '';
    }
    for (let i = 0; i < list.length; i++) {
      const one: string = list[i];
      if (typeof one === 'string' && one.length > 0) {
        return one;
      }
    }
    return '';
  }

  private static authorName(author: DyAuthorNode | null | undefined): string {
    if (author === undefined || author === null) {
      return '';
    }
    const nickname: string = DouyinParser.text(author.nickname);
    return nickname.length > 0 ? nickname : DouyinParser.text(author.unique_id);
  }

  private static async getText(url: string, headers: Record<string, string>, what: string): Promise<string> {
    let res: HttpResponse = new HttpResponse();
    try {
      res = await HttpClient.send(HttpRequest.get(url, headers));
    } catch (e) {
      throw new Error(`${what}请求失败：${(e as Error).message}`);
    }
    if (!res.ok()) {
      if (res.status === 403 || res.status === 418 || res.status === 429) {
        throw new Error(`${what}被平台风控拦截（HTTP ${res.status}），请稍后重试`);
      }
      if (res.status === 404 || res.status === 410) {
        throw new Error(`${what}不存在或已删除（HTTP ${res.status}）`);
      }
      throw new Error(`${what}请求失败（HTTP ${res.status}）`);
    }
    return res.text;
  }

  /** 从 HTML 里抠出形如 `window.XXX = {...}</script>` 的内嵌 JSON 文本（对应原 extractInlineJson） */
  private static extractInlineJson(html: string, key: string, stopAt: string): string {
    if (html.length === 0) {
      return '';
    }
    // JS 没有 DOTALL 的等价写法，用 [\s\S] 代替原实现的 DOT_MATCHES_ALL
    const pattern: string =
      `${DouyinParser.escapeRegExp(key)}\\s*=\\s*([\\s\\S]*?)${DouyinParser.escapeRegExp(stopAt)}`;
    const m: RegExpExecArray | null = new RegExp(pattern).exec(html);
    if (m === null || m.length < 2) {
      return '';
    }
    return DouyinParser.stripJsonTail(m[1].trim());
  }

  /** 去掉内嵌 JSON 尾巴上的 `;`（原实现直接 JSONObject(...)，遇到分号会失败） */
  private static stripJsonTail(text: string): string {
    let out: string = text.trim();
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

  /** 把解析出的直链归一化成 https（原实现 secureUrl：协议相对地址与明文 http 都升级） */
  private static secureUrl(url: string): string {
    if (url.startsWith('//')) {
      return `https:${url}`;
    }
    if (url.startsWith('http://')) {
      return `https://${url.substring('http://'.length)}`;
    }
    return url;
  }

  private static copyHeaders(src: Record<string, string>): Record<string, string> {
    const out: Record<string, string> = {};
    const keys: string[] = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      out[keys[i]] = src[keys[i]];
    }
    return out;
  }

  /** 取响应头（HttpClient.toHeaderMap 已经把键转小写） */
  private static header(headers: Record<string, string>, name: string): string {
    const value: string = headers[name];
    return typeof value === 'string' ? value : '';
  }

  /** JSON 里的一个字符串成员（值被引号包着） */
  private static jsonStringField(json: string, key: string): string {
    const raw: string = DouyinJsonReader.memberValue(json, [key]);
    if (raw.length >= 2 && raw.charAt(0) === '"' && raw.charAt(raw.length - 1) === '"') {
      return raw.substring(1, raw.length - 1);
    }
    return '';
  }

  private static text(value: string | null | undefined): string {
    return typeof value === 'string' ? value : '';
  }
}

// ---------------------------------------------------------------------------
// 极简 JSON 文本读取
//
// ArkTS 不允许 `obj[key]` 这种动态属性访问（只允许 Record<string,string>），而抖音的
// `loaderData` 下偏偏有 `video_(id)/page` 这种带括号斜杠的键，声明不成接口字段。
// 所以这里只做一件事：把**最外层对象**的每个成员按「键 → 值原文」切出来，
// 值再交给 JSON.parse + as 断言。只处理 JSON 子集，够用且完全确定。
// （建议后续抽到 common/ 下做成共享工具，KuaishouParser 里有一份同构实现。）
// ---------------------------------------------------------------------------
class DouyinJsonReader {
  /** 按候选键取第一个非空值原文 */
  static memberValue(json: string, keys: string[]): string {
    const members: DouyinJsonMember[] = DouyinJsonReader.members(json);
    for (let k = 0; k < keys.length; k++) {
      for (let i = 0; i < members.length; i++) {
        if (members[i].key === keys[k] && members[i].value.length > 0) {
          return members[i].value;
        }
      }
    }
    return '';
  }

  /** 把最外层对象的每个成员拆成「键 + 值原文」 */
  static members(json: string): DouyinJsonMember[] {
    const out: DouyinJsonMember[] = [];
    const text: string = json.trim();
    if (text.length === 0 || text.charAt(0) !== '{') {
      return out;
    }
    let i: number = 1;
    while (i < text.length) {
      while (i < text.length && (DouyinJsonReader.isSpace(text.charAt(i)) || text.charAt(i) === ',')) {
        i++;
      }
      if (i >= text.length || text.charAt(i) === '}') {
        break;
      }
      if (text.charAt(i) !== '"') {
        break;
      }
      const keyEnd: number = DouyinJsonReader.scanString(text, i);
      if (keyEnd < 0) {
        break;
      }
      const key: string = DouyinJsonReader.decodeKey(text.substring(i + 1, keyEnd));
      i = keyEnd + 1;
      while (i < text.length && text.charAt(i) !== ':') {
        i++;
      }
      i++;
      while (i < text.length && DouyinJsonReader.isSpace(text.charAt(i))) {
        i++;
      }
      const valueEnd: number = DouyinJsonReader.scanValue(text, i);
      if (valueEnd <= i) {
        break;
      }
      out.push(new DouyinJsonMember(key, text.substring(i, valueEnd).trim()));
      i = valueEnd;
    }
    return out;
  }

  /** 从 start（`"`）开始找字符串结束位置，返回结束引号的下标 */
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

  /** 从 start 开始扫一个值，返回值结束后的下标 */
  private static scanValue(json: string, start: number): number {
    if (start >= json.length) {
      return -1;
    }
    const first: string = json.charAt(start);
    if (first === '{' || first === '[') {
      return DouyinJsonReader.scanBalanced(json, start);
    }
    if (first === '"') {
      const end: number = DouyinJsonReader.scanString(json, start);
      return end < 0 ? -1 : end + 1;
    }
    let i: number = start;
    while (i < json.length) {
      const ch: string = json.charAt(i);
      if (ch === ',' || ch === '}' || ch === ']') {
        return i;
      }
      i++;
    }
    return i;
  }

  /** 括号配对扫描（跳过字符串内容） */
  private static scanBalanced(json: string, start: number): number {
    let depth: number = 0;
    let i: number = start;
    while (i < json.length) {
      const ch: string = json.charAt(i);
      if (ch === '"') {
        const end: number = DouyinJsonReader.scanString(json, i);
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

  private static decodeKey(raw: string): string {
    return raw
      .split('\\"').join('"')
      .split('\\/').join('/')
      .split('\\u002F').join('/')
      .split('\\u002f').join('/');
  }

  private static isSpace(ch: string): boolean {
    return ch === ' ' || ch === '\n' || ch === '\r' || ch === '\t';
  }
}
