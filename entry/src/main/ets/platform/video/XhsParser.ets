/*
 * YunX (云析) 鸿蒙版 - 小红书笔记解析
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 逐条对齐 Android 端 data/network/video/XhsParser.kt：
 * 不走私有 API，直接 GET 笔记分享页，再从 HTML 内嵌的 `window.__INITIAL_STATE__` 里取数据。
 *
 * ★ **不需要 x-s / x-t 签名**：原实现（以及它移植的 maibot-platform-parser/xhs.py）走的是
 *   「网页 SSR + 登录 Cookie」这条路，从来没有计算过 x-s / x-t，也没有用 WebView 执行混淆 JS。
 *   本移植保持同样口径：带上账号页保存的 Cookie（`web_session` 等）请求分享页即可。
 *   若将来改走 `/api/sns/web/*` 私有接口，那是另一条路（需要 x-s/x-t，只能靠 WebView 跑混淆 JS），
 *   本次**没有**实现，也不伪造。
 *
 * ★ 分享页有两种形态、内嵌 JSON 结构完全不同：
 *   - `/explore/<id>`：`note.noteDetailMap[<id>].note`（图片字段 `urlDefault`，作者名 `nickname`）；
 *   - `/discovery/item/<id>`：`noteData.data.noteData`（图片字段 `url`，作者名 `nickName`），
 *     另有 `noteData.normalNotePreloadData.imagesList`（只有一张，原实现当视频封面用）。
 *   原实现是先 explore、失败再 discovery（两条路径请求头不同），这里保持同样顺序。
 *
 * ★ `xsec_token` 必须原样带上：从小红书链接的查询串里取出，重建两条路径地址时都带上。
 *
 * ★ 与原实现的差异：
 * - **登录墙判断**：原实现靠 OkHttp 的 `response.finalUrl`（最终地址里含 `/login`、
 *   `website-login`、`captcha`）。鸿蒙 HttpClient（@kit.NetworkKit）自动跟随重定向且不暴露最终地址，
 *   所以改成「页面里没有 `__INITIAL_STATE__` + 页面出现登录/验证码特征」判为需要登录；
 *   这比原实现更宽松，可能把「页面改版」误报成需要登录。
 * - **去水印原图探测**：原实现用 HEAD 探 404/410。HttpClient 没有暴露 HEAD 的入口
 *   （HttpRequest.method 需要 @kit.NetworkKit 的 http.RequestMethod，工程又禁止直接 import 它），
 *   改用 `GET + Range: bytes=0-0`，只看状态码，不下载整张图。
 * - 鸿蒙端 VideoResult 没有 notice 字段，回退条数只在日志里留痕（原实现会弹提示）。
 * - 图片与视频分别落在 `images` / `medias`（原实现都塞在 medias 里，靠 kind 区分）。
 */

import { Log } from '../../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

const UA_CHROME: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/131.0.0.0 Safari/537.36';

const UA_IPHONE: string =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 ' +
  '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

const ACCEPT: string =
  'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,' +
  'application/signed-exchange;v=b3;q=0.7';

const XHS_HOME: string = 'https://www.xiaohongshu.com';
/** 原图 CDN：`<CDN>/<图片ID>` 直接返回原始图（不带网页处理规格、无水印） */
const XHS_IMAGE_CDN: string = 'https://sns-img-bd.xhscdn.com';
const REFERER: string = 'https://www.xiaohongshu.com/';

/** 命中这些片段 = 被登录墙/验证码拦下（不是作品被删） */
const LOGIN_MARKERS: string[] = ['website-login', 'captcha', '/login', '请登录'];

const LOGIN_REQUIRED_MSG: string =
  '需要登录小红书：请先在账号页完成网页登录并保存 Cookie（未登录的笔记页会被重定向到登录页或验证码页）';

const URL_RE: RegExp = new RegExp('https?://[^\\s]+');
const SHORT_RE: RegExp = new RegExp('xhslink\\.(?:com|cn)/[A-Za-z0-9._?%&+=/#@\\-]+', 'i');
const NOTE_RE: RegExp = new RegExp(
  'xiaohongshu\\.com/(?:explore|discovery/item|discovery)/([0-9a-zA-Z]{10,})', 'i'
);
/** 落地页里取笔记 id（短链场景没有原始 id） */
const NOTE_ID_RE: RegExp = new RegExp('"noteId"\\s*:\\s*"([0-9a-zA-Z]{10,})"');
/** `window.__INITIAL_STATE__ = {...}</script>`（用 [\s\S] 代替 dotAll 标志） */
const STATE_RE: RegExp = new RegExp('window\\.__INITIAL_STATE__\\s*=\\s*([\\s\\S]*?)<\\/script>');
/** 这段 JSON 里混有裸的 undefined（JS 字面量，不是合法 JSON），先整体换成 null */
const UNDEFINED_RE: RegExp = new RegExp('undefined', 'g');

const TAIL_PUNCT: string = '。，,；;)]}\'"、！？…';

// ---------------------------------------------------------------- JSON 结构

interface XhsUser {
  nickname?: string | null;
  nickName?: string | null;
  avatar?: string | null;
}

interface XhsImage {
  urlDefault?: string | null;
  url?: string | null;
  urlSizeLarge?: string | null;
}

interface XhsStreamItem {
  masterUrl?: string | null;
  master_url?: string | null;
}

interface XhsStream {
  h265?: (XhsStreamItem | null)[] | null;
  h264?: (XhsStreamItem | null)[] | null;
  av1?: (XhsStreamItem | null)[] | null;
  h266?: (XhsStreamItem | null)[] | null;
}

interface XhsVideoBody {
  stream?: XhsStream | null;
}

interface XhsVideo {
  media?: XhsVideoBody | null;
}

interface XhsNote {
  noteId?: string | null;
  title?: string | null;
  desc?: string | null;
  /** 毫秒时间戳 */
  time?: number | null;
  user?: XhsUser | null;
  imageList?: (XhsImage | null)[] | null;
  video?: XhsVideo | null;
}

interface XhsNoteWrap {
  note?: XhsNote | null;
}

interface XhsNoteSection {
  /** key 是笔记 id（ArkTS 只允许用 Record 做动态下标，不能用 obj[key]） */
  noteDetailMap?: Record<string, XhsNoteWrap | null | undefined> | null;
}

interface XhsPreload {
  imagesList?: (XhsImage | null)[] | null;
}

interface XhsDiscoveryData {
  noteData?: XhsNote | null;
}

interface XhsNoteRoot {
  data?: XhsDiscoveryData | null;
  normalNotePreloadData?: XhsPreload | null;
}

interface XhsState {
  note?: XhsNoteSection | null;
  noteData?: XhsNoteRoot | null;
}

// ---------------------------------------------------------------- 内部结构

/** 一次解析尝试的结果（explore / discovery 两条路径共用，避免用异常控制流程） */
class XhsAttempt {
  ok: boolean = false;
  needsLogin: boolean = false;
  /** 是否已经从页面里读到了这条笔记的数据（读到但组装失败时，错误信息比「页面 404」更该透出） */
  noteRead: boolean = false;
  message: string = '';
  result: VideoResult | null = null;
}

/** 视频直链 + 清晰度标签 */
class XhsVideoPick {
  url: string = '';
  quality: string = '';

  constructor(url: string, quality: string) {
    this.url = url;
    this.quality = quality;
  }
}

/** 图集换算结果：最终地址（与入参等长同序）+ 回退条数 */
class ImageResolution {
  urls: string[] = [];
  fallbackCount: number = 0;
}

/** 并行探测时累加回退次数（异步任务共用一个可变的计数器） */
class FallbackCounter {
  count: number = 0;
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

/** 协议相对（//host）与明文 http 统一升到 https：SSR 里的图片直链是明文 http，工程禁止明文 */
function httpsUrl(url: string): string {
  if (url.length === 0) {
    return '';
  }
  if (url.startsWith('//')) {
    return 'https:' + url;
  }
  if (url.startsWith('http://')) {
    return 'https://' + url.substring(7);
  }
  return url;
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

function isShortUrl(url: string): boolean {
  return SHORT_RE.test(url);
}

/** 长链接里的笔记 id */
function noteIdOf(url: string): string {
  const m: RegExpExecArray | null = NOTE_RE.exec(url);
  if (m === null) {
    return '';
  }
  return m[1];
}

/** 落地页（短链重定向之后）里的笔记 id */
function noteIdFromHtml(html: string): string {
  const fromUrl: string = noteIdOf(html);
  if (fromUrl.length > 0) {
    return fromUrl;
  }
  const m: RegExpExecArray | null = NOTE_ID_RE.exec(html);
  if (m === null) {
    return '';
  }
  return m[1];
}

/** 原分享链接的查询串（含 xsec_token）：小红书**必须**带上它，否则笔记页会被登录墙拦下 */
function queryOf(url: string): string {
  const index: number = url.indexOf('?');
  if (index < 0) {
    return '';
  }
  const query: string = url.substring(index + 1);
  if (query.length === 0) {
    return '';
  }
  return `?${query}`;
}

/** 页面里是否出现登录/验证码特征（仅在拿不到 __INITIAL_STATE__ 时用于区分原因） */
function hasLoginMarker(html: string): boolean {
  for (let i = 0; i < LOGIN_MARKERS.length; i++) {
    if (html.indexOf(LOGIN_MARKERS[i]) >= 0) {
      return true;
    }
  }
  return false;
}

/** HTTP 状态码 → 中文可读文案（对齐 Android 端 VideoHttp.requireSuccess 的分类） */
function httpFailure(what: string, status: number): string {
  if (status === 403 || status === 418 || status === 429) {
    return `${what}被小红书风控拦截（HTTP ${status}），请稍后重试或先登录`;
  }
  if (status === 404 || status === 410) {
    return `${what}不存在或已被删除（HTTP ${status}）`;
  }
  return `${what}请求失败（HTTP ${status}）`;
}

/**
 * 从 `window.__INITIAL_STATE__ = ` 之后的那段文本里截出**第一个完整的对象**。
 *
 * 直接拿「到 `</script>` 为止」的整段文本去 JSON.parse 是不安全的：对象后面可能还跟着别的 JS，
 * 而且这段文本里有裸的 undefined。这里按花括号配对（跳过字符串字面量里的花括号与转义）取对象。
 */
function firstObjectOf(text: string): string {
  const start: number = text.indexOf('{');
  if (start < 0) {
    return '';
  }
  let depth: number = 0;
  let inString: boolean = false;
  let escaped: boolean = false;
  for (let i = start; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch === '\\') {
        escaped = true;
        continue;
      }
      if (ch === '"') {
        inString = false;
      }
      continue;
    }
    if (ch === '"') {
      inString = true;
      continue;
    }
    if (ch === '{') {
      depth++;
      continue;
    }
    if (ch === '}') {
      depth--;
      if (depth === 0) {
        return text.substring(start, i + 1);
      }
    }
  }
  return '';
}

/** 清洗内嵌 JS 对象：undefined → null，再截出第一个完整对象 */
function sanitizeState(raw: string): string {
  const replaced: string = raw.replace(UNDEFINED_RE, 'null');
  const object: string = firstObjectOf(replaced);
  if (object.length > 0) {
    return object;
  }
  let text: string = replaced.trim();
  if (text.endsWith(';')) {
    text = text.substring(0, text.length - 1).trim();
  }
  return text;
}

/** 抠出 `window.__INITIAL_STATE__` 并解析；拿不到或解析失败返回 null */
function parseState(html: string): XhsState | null {
  const m: RegExpExecArray | null = STATE_RE.exec(html);
  if (m === null) {
    return null;
  }
  const text: string = sanitizeState(m[1]);
  if (text.length === 0) {
    return null;
  }
  let parsed: XhsState | null = null;
  try {
    parsed = JSON.parse(text) as XhsState;
  } catch (e) {
    Log.err('小红书 __INITIAL_STATE__ 解析失败', e as Error);
  }
  return parsed;
}

function exploreHeaders(cookie: string): Record<string, string> {
  const h: Record<string, string> = {};
  h['User-Agent'] = UA_CHROME;
  h['accept'] = ACCEPT;
  h['Referer'] = REFERER;
  if (cookie.length > 0) {
    h['Cookie'] = cookie;
  }
  return h;
}

function discoveryHeaders(cookie: string): Record<string, string> {
  const h: Record<string, string> = {};
  h['User-Agent'] = UA_IPHONE;
  h['accept'] = ACCEPT;
  h['Referer'] = REFERER;
  h['origin'] = XHS_HOME;
  h['x-requested-with'] = 'XMLHttpRequest';
  h['sec-fetch-site'] = 'same-origin';
  h['sec-fetch-mode'] = 'cors';
  h['sec-fetch-dest'] = 'empty';
  if (cookie.length > 0) {
    h['Cookie'] = cookie;
  }
  return h;
}

function mediaHeaders(cookie: string): Record<string, string> {
  const h: Record<string, string> = {};
  h['User-Agent'] = UA_CHROME;
  h['Referer'] = REFERER;
  if (cookie.length > 0) {
    h['Cookie'] = cookie;
  }
  return h;
}

/** 这条笔记是不是视频笔记：判据是「有没有 video 对象」，不看 type 字段（与原实现一致） */
function isVideoNote(note: XhsNote): boolean {
  const video: XhsVideo | null | undefined = note.video;
  return video !== null && video !== undefined;
}

/** 视频直链：h265 → h264 → av1 → h266 取第一条 masterUrl */
function pickVideo(note: XhsNote): XhsVideoPick | null {
  const video: XhsVideo | null | undefined = note.video;
  if (video === null || video === undefined) {
    return null;
  }
  const media: XhsVideoBody | null | undefined = video.media;
  if (media === null || media === undefined) {
    return null;
  }
  const stream: XhsStream | null | undefined = media.stream;
  if (stream === null || stream === undefined) {
    return null;
  }
  const groups: ((XhsStreamItem | null)[] | null | undefined)[] =
    [stream.h265, stream.h264, stream.av1, stream.h266];
  const labels: string[] = ['H.265', 'H.264', 'AV1', 'H.266'];
  for (let i = 0; i < groups.length; i++) {
    const list: (XhsStreamItem | null)[] | null | undefined = groups[i];
    if (list === null || list === undefined || list.length === 0) {
      continue;
    }
    const first: XhsStreamItem | null = list[0];
    if (first === null) {
      continue;
    }
    const camel: string = txt(first.masterUrl);
    const snake: string = txt(first.master_url);
    const url: string = camel.length > 0 ? camel : snake;
    if (url.length > 0) {
      return new XhsVideoPick(httpsUrl(url), labels[i]);
    }
  }
  return null;
}

/** explore 形态的原始图片地址：urlDefault 优先，回退 url（都带水印，只当换算输入） */
function rawImageUrls(list: (XhsImage | null)[] | null | undefined): string[] {
  const out: string[] = [];
  if (list === null || list === undefined) {
    return out;
  }
  for (let i = 0; i < list.length; i++) {
    const item: XhsImage | null = list[i];
    if (item === null) {
      continue;
    }
    const a: string = txt(item.urlDefault);
    const b: string = txt(item.url);
    const url: string = a.length > 0 ? a : b;
    if (url.length > 0) {
      out.push(url);
    }
  }
  return out;
}

/** discovery 预加载图（`imagesList`）：urlSizeLarge 优先，回退 url */
function preloadImageUrls(list: (XhsImage | null)[] | null | undefined): string[] {
  const out: string[] = [];
  if (list === null || list === undefined) {
    return out;
  }
  for (let i = 0; i < list.length; i++) {
    const item: XhsImage | null = list[i];
    if (item === null) {
      continue;
    }
    const large: string = txt(item.urlSizeLarge);
    const normal: string = txt(item.url);
    const url: string = large.length > 0 ? large : normal;
    if (url.length > 0) {
      out.push(url);
    }
  }
  return out;
}

function noteAuthor(note: XhsNote): string {
  const user: XhsUser | null | undefined = note.user;
  if (user === null || user === undefined) {
    return '';
  }
  const nickname: string = txt(user.nickname);
  if (nickname.length > 0) {
    return nickname;
  }
  return txt(user.nickName);
}

/**
 * 把带处理规格的图片地址换算成去水印原图；取不到图片 ID 时原样返回。
 *
 * `host/202501011200/0f5e/<图片ID>!<处理规格>` → 丢掉前两段路径，再截掉 `!` 之后，
 * 换成 `https://sns-img-bd.xhscdn.com/<图片ID>`（照搬 XHS-Downloader 的 token 提取法）。
 */
function watermarkFreeOrRaw(raw: string): string {
  if (raw.length === 0) {
    return raw;
  }
  const schemeIndex: number = raw.indexOf('://');
  const afterScheme: string = schemeIndex >= 0 ? raw.substring(schemeIndex + 3) : '';
  const slashIndex: number = afterScheme.indexOf('/');
  const afterHost: string = slashIndex >= 0 ? afterScheme.substring(slashIndex + 1) : '';
  const segments: string[] = afterHost.split('/');
  const kept: string[] = [];
  for (let i = 2; i < segments.length; i++) {
    kept.push(segments[i]);
  }
  let id: string = kept.join('/');
  const bangIndex: number = id.indexOf('!');
  if (bangIndex >= 0) {
    id = id.substring(0, bangIndex);
  }
  if (id.length === 0) {
    return raw;
  }
  return `${XHS_IMAGE_CDN}/${id}`;
}

function pushImageMedias(out: VideoMedia[], urls: string[], headers: Record<string, string>): void {
  for (let i = 0; i < urls.length; i++) {
    const media: VideoMedia = new VideoMedia();
    media.url = urls[i];
    media.kind = 'image';
    media.headers = headers;
    media.size = -1;
    out.push(media);
  }
}

// ---------------------------------------------------------------- 解析器

export class XhsParser implements VideoParser {
  platform(): VideoPlatform {
    return VideoPlatform.XHS;
  }

  match(url: string): boolean {
    const text: string = url.trim();
    if (text.length === 0) {
      return false;
    }
    return isShortUrl(text) || NOTE_RE.test(text);
  }

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const rawUrl: string = extractUrl(url);
    if (rawUrl.length === 0) {
      throw new Error('没有在输入里找到小红书链接');
    }
    const noteId: string = noteIdOf(rawUrl);
    if (noteId.length > 0) {
      // 有笔记 id：先 explore（桌面 UA），失败再 discovery（iOS UA + XHR 头），顺序与原实现一致
      const explore: XhsAttempt = await this.attemptExplore(noteId, queryOf(rawUrl), rawUrl, cookie);
      if (explore.ok && explore.result !== null) {
        return explore.result;
      }
      if (explore.needsLogin) {
        throw new Error(explore.message);
      }
      const discovery: XhsAttempt = await this.attemptDiscovery(noteId, queryOf(rawUrl), rawUrl, cookie);
      if (discovery.ok && discovery.result !== null) {
        return discovery.result;
      }
      if (discovery.needsLogin) {
        throw new Error(discovery.message);
      }
      // 报错优先级：explore 已经读到笔记数据（说明笔记是存在的，只是组装失败，比如视频没直链）时，
      // 透出它的信息；否则用 discovery 的信息（原实现优先抛 discovery 的错误）。
      if (explore.noteRead && explore.message.length > 0) {
        throw new Error(explore.message);
      }
      if (discovery.message.length > 0) {
        throw new Error(discovery.message);
      }
      if (explore.message.length > 0) {
        throw new Error(explore.message);
      }
      throw new Error('小红书笔记解析失败');
    }
    if (isShortUrl(rawUrl)) {
      // xhslink 短链：直接跟随重定向拿落地页（落地页可能是 explore 也可能是 discovery，两种结构都试）
      const attempt: XhsAttempt = await this.attemptShort(rawUrl, cookie);
      if (attempt.ok && attempt.result !== null) {
        return attempt.result;
      }
      throw new Error(attempt.message.length > 0 ? attempt.message : '小红书短链展开失败');
    }
    throw new Error('这不是小红书笔记链接（只支持 /explore、/discovery/item 与 xhslink 短链）');
  }

  // -------------------------------------------------------- 两条路径

  private async attemptExplore(
    noteId: string, query: string, rawUrl: string, cookie: string
  ): Promise<XhsAttempt> {
    const attempt: XhsAttempt = new XhsAttempt();
    try {
      const html: string = await this.fetchPage(
        `${XHS_HOME}/explore/${noteId}${query}`, exploreHeaders(cookie), '小红书笔记页'
      );
      const state: XhsState | null = parseState(html);
      if (state === null) {
        this.describeMissingState(attempt, html);
        return attempt;
      }
      const note: XhsNote | null = stateNote(state, noteId);
      if (note === null) {
        attempt.message = '小红书笔记不存在或已被删除（explore 数据里没有这条笔记）';
        return attempt;
      }
      attempt.noteRead = true;
      attempt.result = await this.buildExplore(note, rawUrl, cookie);
      attempt.ok = true;
      return attempt;
    } catch (e) {
      attempt.message = (e as Error).message;
      return attempt;
    }
  }

  private async attemptDiscovery(
    noteId: string, query: string, rawUrl: string, cookie: string
  ): Promise<XhsAttempt> {
    const attempt: XhsAttempt = new XhsAttempt();
    try {
      const html: string = await this.fetchPage(
        `${XHS_HOME}/discovery/item/${noteId}${query}`, discoveryHeaders(cookie), '小红书笔记页'
      );
      const state: XhsState | null = parseState(html);
      if (state === null) {
        this.describeMissingState(attempt, html);
        return attempt;
      }
      const note: XhsNote | null = discoveryNote(state);
      if (note === null) {
        attempt.message = '小红书笔记不存在或已被删除（discovery 数据里没有这条笔记）';
        return attempt;
      }
      attempt.noteRead = true;
      attempt.result = await this.buildDiscovery(state, note, rawUrl, cookie);
      attempt.ok = true;
      return attempt;
    } catch (e) {
      attempt.message = (e as Error).message;
      return attempt;
    }
  }

  private async attemptShort(shortUrl: string, cookie: string): Promise<XhsAttempt> {
    const attempt: XhsAttempt = new XhsAttempt();
    try {
      const url: string = shortUrl.startsWith('http') ? shortUrl : `https://${shortUrl}`;
      const html: string = await this.fetchPage(url, exploreHeaders(cookie), '小红书笔记页');
      const state: XhsState | null = parseState(html);
      if (state === null) {
        this.describeMissingState(attempt, html);
        return attempt;
      }
      const id: string = noteIdFromHtml(html);
      if (id.length > 0) {
        const note: XhsNote | null = stateNote(state, id);
        if (note !== null) {
          attempt.noteRead = true;
          attempt.result = await this.buildExplore(note, url, cookie);
          attempt.ok = true;
          return attempt;
        }
      }
      const discovery: XhsNote | null = discoveryNote(state);
      if (discovery !== null) {
        attempt.noteRead = true;
        attempt.result = await this.buildDiscovery(state, discovery, url, cookie);
        attempt.ok = true;
        return attempt;
      }
      attempt.message = '小红书落地页里没有笔记数据（noteDetailMap / noteData 都为空）';
      return attempt;
    } catch (e) {
      attempt.message = (e as Error).message;
      return attempt;
    }
  }

  /** 拿不到内嵌 JSON 时给出可操作的原因（原实现靠 finalUrl 判断登录墙，见文件头差异说明） */
  private describeMissingState(attempt: XhsAttempt, html: string): void {
    if (hasLoginMarker(html)) {
      attempt.needsLogin = true;
      attempt.message = LOGIN_REQUIRED_MSG;
      return;
    }
    attempt.message = '小红书笔记页里没有 __INITIAL_STATE__（页面可能改版，或被风控拦截）';
  }

  // -------------------------------------------------------- 组装结果

  private async buildExplore(note: XhsNote, rawUrl: string, cookie: string): Promise<VideoResult> {
    const headers: Record<string, string> = mediaHeaders(cookie);
    const rawImages: string[] = rawImageUrls(note.imageList);
    const video: XhsVideoPick | null = pickVideo(note);
    const medias: VideoMedia[] = [];
    const images: VideoMedia[] = [];
    let cover: string = '';
    if (video !== null) {
      // 封面用首图（原实现同口径），只是展示用，不逐张探测可用性
      cover = httpsUrl(watermarkFreeOrRaw(rawImages.length > 0 ? rawImages[0] : ''));
      medias.push(this.videoMedia(video, headers));
      Log.info(`小红书视频笔记：清晰度 ${video.quality}`);
    } else if (isVideoNote(note)) {
      // 是视频笔记却没取到直链：明确报错，不要退回图片（把封面当作品图更误导）
      throw new Error('这条小红书笔记是视频，但没有取到视频直链（可能被登录墙或风控拦截）');
    } else {
      const resolved: ImageResolution = await this.resolveImages(rawImages, headers);
      pushImageMedias(images, resolved.urls, headers);
      if (resolved.fallbackCount > 0) {
        Log.warn(`小红书图集有 ${resolved.fallbackCount} 张去水印原图不可用，已回退到原始地址`);
      }
    }

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.XHS;
    result.title = txt(note.title);
    result.author = noteAuthor(note);
    result.cover = cover;
    result.desc = txt(note.desc);
    result.medias = medias;
    result.images = images;
    Log.info(`小红书笔记解析完成（explore）：${rawUrl}`);
    return result;
  }

  private async buildDiscovery(
    state: XhsState, note: XhsNote, rawUrl: string, cookie: string
  ): Promise<VideoResult> {
    const headers: Record<string, string> = mediaHeaders(cookie);
    const rawImages: string[] = rawImageUrls(note.imageList);
    const root: XhsNoteRoot | null | undefined = state.noteData;
    let preloadImages: string[] = [];
    if (root !== null && root !== undefined) {
      const preload: XhsPreload | null | undefined = root.normalNotePreloadData;
      if (preload !== null && preload !== undefined) {
        preloadImages = preloadImageUrls(preload.imagesList);
      }
    }
    const video: XhsVideoPick | null = pickVideo(note);
    const medias: VideoMedia[] = [];
    const images: VideoMedia[] = [];
    let cover: string = '';
    if (video !== null) {
      const coverSource: string = preloadImages.length > 0 ? preloadImages[0]
        : (rawImages.length > 0 ? rawImages[0] : '');
      cover = httpsUrl(watermarkFreeOrRaw(coverSource));
      medias.push(this.videoMedia(video, headers));
      Log.info(`小红书视频笔记：清晰度 ${video.quality}`);
    } else {
      const resolved: ImageResolution = await this.resolveImages(rawImages, headers);
      pushImageMedias(images, resolved.urls, headers);
      if (resolved.fallbackCount > 0) {
        Log.warn(`小红书图集有 ${resolved.fallbackCount} 张去水印原图不可用，已回退到原始地址`);
      }
    }

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.XHS;
    result.title = txt(note.title);
    result.author = noteAuthor(note);
    result.cover = cover;
    result.desc = txt(note.desc);
    result.medias = medias;
    result.images = images;
    Log.info(`小红书笔记解析完成（discovery）：${rawUrl}`);
    return result;
  }

  private videoMedia(pick: XhsVideoPick, headers: Record<string, string>): VideoMedia {
    const media: VideoMedia = new VideoMedia();
    media.url = pick.url;
    media.kind = 'video';
    media.headers = headers;
    media.size = -1;
    return media;
  }

  // -------------------------------------------------------- 请求

  private async fetchPage(url: string, headers: Record<string, string>, what: string): Promise<string> {
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.get(url, headers));
    } catch (e) {
      HttpClient.logFailure(what, e as Error);
      throw new Error(`${what}请求失败：网络异常`);
    }
    if (res.status < 200 || res.status >= 300) {
      throw new Error(httpFailure(what, res.status));
    }
    return res.text;
  }

  // -------------------------------------------------------- 图集去水印

  /** 逐张换算成去水印原图并探测可用性（并发，避免十几张串行把解析拖慢） */
  private async resolveImages(
    rawItems: string[], headers: Record<string, string>
  ): Promise<ImageResolution> {
    const out: ImageResolution = new ImageResolution();
    if (rawItems.length === 0) {
      return out;
    }
    const counter: FallbackCounter = new FallbackCounter();
    const pending: Promise<string>[] = [];
    for (let i = 0; i < rawItems.length; i++) {
      pending.push(this.resolveOne(rawItems[i], headers, counter));
    }
    out.urls = await Promise.all(pending);
    out.fallbackCount = counter.count;
    return out;
  }

  private async resolveOne(
    raw: string, headers: Record<string, string>, counter: FallbackCounter
  ): Promise<string> {
    const clean: string = watermarkFreeOrRaw(raw);
    if (clean === raw) {
      // 本来就是原图地址：没有换算空间，也无需探测
      return httpsUrl(raw);
    }
    const missing: boolean = await this.probeMissing(clean, headers);
    if (missing) {
      // 去水印原图确实不存在 → 回退原始地址（宁可带水印，也要能看能下）
      counter.count = counter.count + 1;
      return httpsUrl(raw);
    }
    return httpsUrl(clean);
  }

  /**
   * 探测去水印原图是否已不存在。
   *
   * 只认 404/410：探测超时、网络抖动、CDN 不支持 Range 都不是「图没了」。
   * 用 `GET + Range: bytes=0-0` 代替 HEAD（HttpClient 未暴露 HEAD 入口，见文件头差异说明）。
   */
  private async probeMissing(url: string, headers: Record<string, string>): Promise<boolean> {
    const h: Record<string, string> = {};
    const keys: string[] = Object.keys(headers);
    for (let i = 0; i < keys.length; i++) {
      h[keys[i]] = headers[keys[i]];
    }
    h['Range'] = 'bytes=0-0';
    try {
      const res: HttpResponse = await HttpClient.send(HttpRequest.get(url, h));
      return res.status === 404 || res.status === 410;
    } catch (e) {
      Log.warn(`小红书去水印原图探测失败（按可用处理）：${(e as Error).message}`);
      return false;
    }
  }
}

/** explore 形态：`note.noteDetailMap[<id>].note` */
function stateNote(state: XhsState, noteId: string): XhsNote | null {
  const section: XhsNoteSection | null | undefined = state.note;
  if (section === null || section === undefined) {
    return null;
  }
  const map: Record<string, XhsNoteWrap | null | undefined> | null | undefined = section.noteDetailMap;
  if (map === null || map === undefined) {
    return null;
  }
  const wrap: XhsNoteWrap | null | undefined = map[noteId];
  if (wrap === null || wrap === undefined) {
    return null;
  }
  const note: XhsNote | null | undefined = wrap.note;
  if (note === null || note === undefined) {
    return null;
  }
  return note;
}

/** discovery 形态：`noteData.data.noteData` */
function discoveryNote(state: XhsState): XhsNote | null {
  const root: XhsNoteRoot | null | undefined = state.noteData;
  if (root === null || root === undefined) {
    return null;
  }
  const data: XhsDiscoveryData | null | undefined = root.data;
  if (data === null || data === undefined) {
    return null;
  }
  const note: XhsNote | null | undefined = data.noteData;
  if (note === null || note === undefined) {
    return null;
  }
  return note;
}
