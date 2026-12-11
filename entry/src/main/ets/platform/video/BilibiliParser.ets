/*
 * YunX (云析) 鸿蒙版 - 哔哩哔哩视频解析
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 逐条对齐 Android 端 data/network/video/BilibiliParser.kt：
 * 1. `x/web-interface/view` 取 bvid/cid/标题/作者/封面/简介（cid 优先取 pages[0].cid）；
 * 2. 已登录时先试 DASH 分轨（`fnval=4048&qn=120`），把视频轨与音频轨**分别**放进 medias
 *    （kind 为 'video' / 'audio'，两条共用同一个 trackId，供合轨时配对）；
 * 3. 拿不到 DASH（或未登录）时退回单文件 `durl[0]`（`fnval=1&platform=html5`）。
 *
 * ★ 与原实现的差异（务必如实理解）：
 * - 原实现**没有** WBI 签名，只调未签名的 `x/player/playurl`，并在注释里留了
 *   「若 B 站改成必须 WBI 签名，需要换带签名的版本」的 TODO。本移植按需求把 WBI 签名补上了，
 *   但**顺序保持原语义**：先发未签名请求，失败（无 dash / 无 durl）才用
 *   `x/player/wbi/playurl` 带 `wts`+`w_rid` 重试一次。签名是纯计算（MD5 + 混淆表），
 *   不依赖任何网页/JS 执行，已在本地用官方文档给出的向量核对通过。
 * - 原实现把音轨放在同一条 VideoMedia 的 `audioUrl/audioHeaders` 里；鸿蒙端契约
 *   （NetdiskApi.VideoMedia）没有这两个字段，改成一视频轨 + 一音频轨两条 media，
 *   用 `trackId` 关联。
 * - 鸿蒙端 VideoMedia 没有 fileName / quality / notice 字段，故原实现里的
 *   文件名主干、清晰度文案（1080P/4K…）、降级提示不再产出，只在日志里留痕。
 */

import { Log } from '../../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../../network/HttpClient';
import { VideoMedia, VideoParser, VideoPlatform, VideoResult } from '../NetdiskApi';

/** 桌面 Chrome UA（B 站 web 接口按它下发完整字段） */
const UA_CHROME: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/131.0.0.0 Safari/537.36';

/** 固定 Referer：接口与 CDN 直链都校验它，缺了直接 403 */
const REFERER: string = 'https://www.bilibili.com/';

const VIEW_URL: string = 'https://api.bilibili.com/x/web-interface/view';
const PLAY_URL: string = 'https://api.bilibili.com/x/player/playurl';
/** 带 WBI 签名的播放接口（原实现未使用，见文件头差异说明） */
const WBI_PLAY_URL: string = 'https://api.bilibili.com/x/player/wbi/playurl';
const NAV_URL: string = 'https://api.bilibili.com/x/web-interface/nav';

const URL_RE: RegExp = new RegExp('https?://[^\\s]+');
/** 短链：b23.tv / bili2233.cn（落地页里再取 BV 号） */
const SHORT_RE: RegExp = new RegExp('(?:b23\\.tv|bili2233\\.cn)/[A-Za-z0-9]+', 'i');
/**
 * 短链里**直接带 id** 的形态：`b23.tv/BV1XsC6z8ECR`、`b23.tv/av12345`。
 *
 * 2026-12-11 用户分享的就是 `https://b23.tv/BV1XsC6z8ECR` —— BV 号原样躺在短链里，
 * 之前只认 `bilibili.com/video/…`，于是白白去请求 b23.tv，卡在 DNS 上算「展开失败」。
 */
const SHORT_ID_RE: RegExp = new RegExp('(?:b23\\.tv|bili2233\\.cn)/(BV[0-9a-zA-Z]{10}|av\\d+)', 'i');
const VIDEO_RE: RegExp = new RegExp('bilibili\\.com/video/(BV[0-9a-zA-Z]{10}|av\\d+)', 'i');
const BV_RE: RegExp = new RegExp('BV[0-9a-zA-Z]{10}');
/** WBI 计算前要剔除的字符（官方文档口径） */
const WBI_STRIP_RE: RegExp = new RegExp("[!'()*]", 'g');

/** 分享文案里链接尾巴常带的标点 */
const TAIL_PUNCT: string = '。，,；;)]}\'"、！？…';

/** MD5 位移表（4 轮 × 4 个偏移，按 i 循环使用） */
const MD5_S: number[] = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];

/** MD5 常量表：floor(abs(sin(i+1)) * 2^32) 的有符号 32 位值（预先算好，避免运行时依赖 Math.sin） */
const MD5_K: number[] = [
  -680876936, -389564586, 606105819, -1044525330, -176418897, 1200080426, -1473231341, -45705983,
  1770035416, -1958414417, -42063, -1990404162, 1804603682, -40341101, -1502002290, 1236535329,
  -165796510, -1069501632, 643717713, -373897302, -701558691, 38016083, -660478335, -405537848,
  568446438, -1019803690, -187363961, 1163531501, -1444681467, -51403784, 1735328473, -1926607734,
  -378558, -2022574463, 1839030562, -35309556, -1530992060, 1272893353, -155497632, -1094730640,
  681279174, -358537222, -722521979, 76029189, -640364487, -421815835, 530742520, -995338651,
  -198630844, 1126891415, -1416354905, -57434055, 1700485571, -1894986606, -1051523, -2054922799,
  1873313359, -30611744, -1560198380, 1309151649, -145523070, -1120210379, 718787259, -343485551
];

/** WBI 混淆表（64 项，官方文档固定值） */
const MIXIN_TAB: number[] = [
  46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
  33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40,
  61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11,
  36, 20, 34, 44, 52
];

/** WBI 密钥缓存有效期（毫秒）：nav 每天换密钥，10 分钟内复用足够 */
const WBI_KEY_TTL: number = 600000;

// ---------------------------------------------------------------- JSON 结构

interface BiliOwner {
  name?: string | null;
  face?: string | null;
}

interface BiliPageItem {
  cid?: number | null;
  page?: number | null;
  part?: string | null;
}

interface BiliData {
  bvid?: string | null;
  aid?: number | null;
  cid?: number | null;
  title?: string | null;
  pic?: string | null;
  desc?: string | null;
  pubdate?: number | null;
  owner?: BiliOwner | null;
  pages?: (BiliPageItem | null)[] | null;
}

interface BiliView {
  code?: number | null;
  message?: string | null;
  data?: BiliData | null;
}

interface BiliDashItem {
  id?: number | null;
  /** 直链字段名两种写法都见过，且可能下发 JSON null */
  baseUrl?: string | null;
  base_url?: string | null;
  bandwidth?: number | null;
  codecid?: number | null;
}

interface BiliDash {
  duration?: number | null;
  video?: (BiliDashItem | null)[] | null;
  audio?: (BiliDashItem | null)[] | null;
}

interface BiliDurlItem {
  order?: number | null;
  url?: string | null;
  size?: number | null;
}

interface BiliPlayData {
  quality?: number | null;
  dash?: BiliDash | null;
  durl?: (BiliDurlItem | null)[] | null;
}

interface BiliPlay {
  code?: number | null;
  message?: string | null;
  data?: BiliPlayData | null;
}

interface BiliWbiImg {
  img_url?: string | null;
  sub_url?: string | null;
}

interface BiliNavData {
  isLogin?: boolean | null;
  uname?: string | null;
  wbi_img?: BiliWbiImg | null;
}

interface BiliNav {
  code?: number | null;
  data?: BiliNavData | null;
}

// ---------------------------------------------------------------- 内部结构

/** 一条 query 参数（WBI 签名需要按 key 排序后再拼接） */
class QueryPair {
  key: string = '';
  value: string = '';

  constructor(key: string, value: string) {
    this.key = key;
    this.value = value;
  }
}

/** DASH 分轨结果：视频轨 + 音频轨 + 清晰度编号 */
class DashStream {
  videoUrl: string = '';
  audioUrl: string = '';
  quality: number = 0;
}

/** 单文件 durl 结果 */
class DurlStream {
  url: string = '';
  size: number = -1;
}

/** WBI 密钥（由 nav 接口的 wbi_img 得到） */
class WbiKeyPair {
  imgKey: string = '';
  subKey: string = '';
}

// ---------------------------------------------------------------- 纯函数

/** 取字符串字段：非字符串（含缺失、JSON null）一律当空串；字面 "null" 也过滤（对齐原实现 str()） */
function txt(v: string | null | undefined): string {
  if (typeof v !== 'string') {
    return '';
  }
  if (v.length === 0 || v === 'null') {
    return '';
  }
  return v;
}

/** 取数字字段：缺失/非数字用兜底值 */
function int(v: number | null | undefined, fallback: number): number {
  if (typeof v !== 'number') {
    return fallback;
  }
  return v;
}

/** 协议相对（//host）与明文 http 统一升到 https：工程禁止明文，且 B 站 CDN 同域都支持 https */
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

function headersWith(cookie: string): Record<string, string> {
  const h: Record<string, string> = {};
  h['User-Agent'] = UA_CHROME;
  h['Referer'] = REFERER;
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

/** 从整段分享文案里抠出第一个链接（与 Android 端 VideoLinkParser 同口径） */
function extractUrl(text: string): string {
  const m: RegExpExecArray | null = URL_RE.exec(text.trim());
  if (m === null) {
    return '';
  }
  return trimTail(m[0]);
}

/** 链接里的 BV 号 / av 号；不是视频链接返回空串 */
function idOfUrl(url: string): string {
  const m: RegExpExecArray | null = VIDEO_RE.exec(url);
  if (m === null) {
    return '';
  }
  return m[1];
}

/**
 * 短链形态里**直接带的 id**：`b23.tv/BV1XsC6z8ECR` / `b23.tv/av12345`；
 * 再退一步，整段文案里出现 `BVxxxxxxxxxx` 也直接认（分享文案里经常带）。
 * 命中就完全不发网络请求 —— b23.tv 在某些网络里被解析到错误 IP，这一跳能省就省。
 */
function idFromShortForm(text: string): string {
  const m: RegExpExecArray | null = SHORT_ID_RE.exec(text);
  if (m !== null) {
    return m[1];
  }
  const bv: RegExpExecArray | null = BV_RE.exec(text);
  return bv !== null ? bv[0] : '';
}

function isBvId(id: string): boolean {
  return id.toUpperCase().startsWith('BV');
}

function isShortUrl(url: string): boolean {
  return SHORT_RE.test(url);
}

/** 视频信息里取 cid：多 P 视频取第一 P，取不到再退回 data.cid（与原实现一致） */
function pickCid(data: BiliData): number {
  const pages: (BiliPageItem | null)[] | null | undefined = data.pages;
  if (pages !== null && pages !== undefined && pages.length > 0) {
    const first: BiliPageItem | null = pages[0];
    if (first !== null) {
      const cid: number = int(first.cid, 0);
      if (cid > 0) {
        return cid;
      }
    }
  }
  return int(data.cid, 0);
}

function ownerName(data: BiliData): string {
  const owner: BiliOwner | null | undefined = data.owner;
  if (owner === null || owner === undefined) {
    return '';
  }
  return txt(owner.name);
}

/** 生成一条 media（视频轨/音频轨）；size 未知填 -1（与 DownloadEntry 口径一致） */
function trackMedia(url: string, kind: string, cookie: string, trackId: string): VideoMedia {
  const m: VideoMedia = new VideoMedia();
  m.url = url;
  m.kind = kind;
  m.headers = headersWith(cookie);
  m.size = -1;
  m.trackId = trackId;
  return m;
}

/** 直链字段：baseUrl 优先，回退 base_url，再过滤字面 "null" */
function dashUrlOf(item: BiliDashItem): string {
  const camel: string = txt(item.baseUrl);
  const snake: string = txt(item.base_url);
  const raw: string = camel.length > 0 ? camel : snake;
  if (raw.length === 0) {
    return '';
  }
  return httpsUrl(raw);
}

/** 数组里按 id 取最大的一路（清晰度/码率降序不保证，显式比较更稳） */
function pickBest(items: (BiliDashItem | null)[] | null | undefined): BiliDashItem | null {
  if (items === null || items === undefined) {
    return null;
  }
  let best: BiliDashItem | null = null;
  let bestId: number = -2147483648;
  for (let i = 0; i < items.length; i++) {
    const item: BiliDashItem | null = items[i];
    if (item === null) {
      continue;
    }
    const id: number = int(item.id, 0);
    if (best === null || id > bestId) {
      best = item;
      bestId = id;
    }
  }
  return best;
}

/** 从 playurl 响应里取 DASH 两轨；任一轨缺失都返回 null（交给调用方退回单文件） */
function pickDash(play: BiliPlay | null): DashStream | null {
  if (play === null) {
    return null;
  }
  const data: BiliPlayData | null | undefined = play.data;
  if (data === null || data === undefined) {
    return null;
  }
  const dash: BiliDash | null | undefined = data.dash;
  if (dash === null || dash === undefined) {
    return null;
  }
  const bestVideo: BiliDashItem | null = pickBest(dash.video);
  const bestAudio: BiliDashItem | null = pickBest(dash.audio);
  if (bestVideo === null || bestAudio === null) {
    return null;
  }
  const videoUrl: string = dashUrlOf(bestVideo);
  const audioUrl: string = dashUrlOf(bestAudio);
  if (videoUrl.length === 0 || audioUrl.length === 0) {
    return null;
  }
  const out: DashStream = new DashStream();
  out.videoUrl = videoUrl;
  out.audioUrl = audioUrl;
  out.quality = int(bestVideo.id, 0);
  return out;
}

/** 从 playurl 响应里取 durl[0] */
function pickDurl(play: BiliPlay | null): DurlStream | null {
  if (play === null) {
    return null;
  }
  const data: BiliPlayData | null | undefined = play.data;
  if (data === null || data === undefined) {
    return null;
  }
  const list: (BiliDurlItem | null)[] | null | undefined = data.durl;
  if (list === null || list === undefined || list.length === 0) {
    return null;
  }
  const first: BiliDurlItem | null = list[0];
  if (first === null) {
    return null;
  }
  const url: string = httpsUrl(txt(first.url));
  if (url.length === 0) {
    return null;
  }
  const out: DurlStream = new DurlStream();
  out.url = url;
  out.size = int(first.size, -1);
  return out;
}

/** HTTP 状态码 → 中文可读文案（对齐 Android 端 VideoHttp.requireSuccess 的分类） */
function httpFailure(what: string, status: number): string {
  if (status === 403 || status === 418 || status === 429) {
    return `${what}被哔哩哔哩风控拦截（HTTP ${status}），请稍后重试或先在账号页登录`;
  }
  if (status === 404 || status === 410) {
    return `${what}不存在或已被删除（HTTP ${status}）`;
  }
  return `${what}请求失败（HTTP ${status}）`;
}

// ---------------------------------------------------------------- WBI 签名（纯计算）

/** 十进制不到两位补 0 的十六进制（MD5 输出用小端字节序） */
function leHex(v: number): string {
  let out: string = '';
  for (let i = 0; i < 4; i++) {
    const byte: number = (v >>> (8 * i)) & 0xff;
    out += (byte < 16 ? '0' : '') + byte.toString(16);
  }
  return out;
}

/**
 * MD5 → 小写十六进制。
 *
 * WBI 的输入只有 URL 编码后的 ASCII（非 ASCII 全被 %XX 取代），所以按 charCodeAt 取字节即可，
 * 不需要 UTF-8 编码器。实现已用 "abc"/空串/长串等标准向量核对过。
 */
function md5Hex(input: string): string {
  const bytes: number[] = [];
  for (let i = 0; i < input.length; i++) {
    bytes.push(input.charCodeAt(i) & 0xff);
  }
  const bitLen: number = input.length * 8;
  bytes.push(0x80);
  while (bytes.length % 64 !== 56) {
    bytes.push(0);
  }
  const lo: number = bitLen >>> 0;
  const hi: number = Math.floor(bitLen / 4294967296) >>> 0;
  for (let i = 0; i < 4; i++) {
    bytes.push((lo >>> (8 * i)) & 0xff);
  }
  for (let i = 0; i < 4; i++) {
    bytes.push((hi >>> (8 * i)) & 0xff);
  }

  let a0: number = 0x67452301;
  let b0: number = 0xefcdab89 | 0;
  let c0: number = 0x98badcfe | 0;
  let d0: number = 0x10325476;

  for (let off = 0; off < bytes.length; off += 64) {
    const w: number[] = [];
    for (let i = 0; i < 16; i++) {
      const j: number = off + i * 4;
      w.push(bytes[j] | (bytes[j + 1] << 8) | (bytes[j + 2] << 16) | (bytes[j + 3] << 24));
    }
    let a: number = a0;
    let b: number = b0;
    let c: number = c0;
    let d: number = d0;
    for (let i = 0; i < 64; i++) {
      let f: number = 0;
      let g: number = 0;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }
      const sum: number = f + a + MD5_K[i] + w[g];
      const s: number = MD5_S[(i >> 4) * 4 + (i % 4)];
      a = d;
      d = c;
      c = b;
      b = (b + ((sum << s) | (sum >>> (32 - s)))) | 0;
    }
    a0 = (a0 + a) | 0;
    b0 = (b0 + b) | 0;
    c0 = (c0 + c) | 0;
    d0 = (d0 + d) | 0;
  }
  return leHex(a0) + leHex(b0) + leHex(c0) + leHex(d0);
}

/** 从 wbi 图片地址里取文件名主体（去掉目录与扩展名） */
function keyNameOf(url: string): string {
  const slash: number = url.lastIndexOf('/');
  const name: string = slash >= 0 ? url.substring(slash + 1) : url;
  const dot: number = name.lastIndexOf('.');
  if (dot > 0) {
    return name.substring(0, dot);
  }
  return name;
}

/** mixin key = 混淆表重排 (imgKey + subKey) 后取前 32 位 */
function mixinKeyOf(imgUrl: string, subUrl: string): string {
  const raw: string = keyNameOf(imgUrl) + keyNameOf(subUrl);
  let out: string = '';
  for (let i = 0; i < MIXIN_TAB.length; i++) {
    out += raw.charAt(MIXIN_TAB[i]);
  }
  return out.substring(0, 32);
}

/** 拼 「按 key 排序 + URL 编码 + wts + w_rid」 的 query（含 w_rid） */
function buildWbiQuery(pairs: QueryPair[], mixinKey: string): string {
  const sorted: QueryPair[] = [];
  for (let i = 0; i < pairs.length; i++) {
    sorted.push(pairs[i]);
  }
  sorted.sort((x: QueryPair, y: QueryPair): number => {
    if (x.key < y.key) {
      return -1;
    }
    if (x.key > y.key) {
      return 1;
    }
    return 0;
  });
  const parts: string[] = [];
  for (let i = 0; i < sorted.length; i++) {
    const pair: QueryPair = sorted[i];
    const value: string = pair.value.replace(WBI_STRIP_RE, '');
    parts.push(`${encodeURIComponent(pair.key)}=${encodeURIComponent(value)}`);
  }
  const query: string = parts.join('&');
  return `${query}&w_rid=${md5Hex(query + mixinKey)}`;
}

// ---------------------------------------------------------------- 解析器

export class BilibiliParser implements VideoParser {
  /** WBI 密钥缓存（nav 接口每天轮换，没必要每次请求都取） */
  private wbiImgUrl: string = '';
  private wbiSubUrl: string = '';
  private wbiFetchedAt: number = 0;

  platform(): VideoPlatform {
    return VideoPlatform.BILIBILI;
  }

  match(url: string): boolean {
    const text: string = url.trim();
    if (text.length === 0) {
      return false;
    }
    return isShortUrl(text) || VIDEO_RE.test(text);
  }

  async parse(url: string, cookie: string): Promise<VideoResult> {
    const rawUrl: string = extractUrl(url);
    if (rawUrl.length === 0) {
      throw new Error('没有在输入里找到哔哩哔哩链接');
    }
    let id: string = idOfUrl(rawUrl);
    if (id.length === 0) {
      // 短链里直接带 BV/av（如 `b23.tv/BV1XsC6z8ECR`）：不联网就能拿到 id，不必去碰 b23.tv 的 DNS
      id = idFromShortForm(rawUrl);
    }
    if (id.length === 0) {
      // 真·短码（`b23.tv/xxxxx`）：只能跟随重定向，从落地页里取 BV 号 / av 号
      id = await this.resolveShortId(rawUrl, cookie);
    }
    if (id.length === 0) {
      throw new Error('哔哩哔哩链接里没有识别到 BV 号 / av 号（短链展开失败）');
    }

    const viewUrl: string = isBvId(id) ? `${VIEW_URL}?bvid=${id}` : `${VIEW_URL}?aid=${id.substring(2)}`;
    const view: BiliView = await this.getView(viewUrl, cookie);
    const viewCode: number = int(view.code, 0);
    if (viewCode !== 0) {
      throw new Error(`哔哩哔哩接口返回错误（code=${viewCode}）：${txt(view.message)}`);
    }
    const data: BiliData | null | undefined = view.data;
    if (data === null || data === undefined) {
      throw new Error('哔哩哔哩接口没有返回视频信息');
    }
    const bvid: string = txt(data.bvid);
    const cid: number = pickCid(data);
    if (bvid.length === 0 || cid <= 0) {
      throw new Error('哔哩哔哩接口没有返回 bvid / cid，无法取播放地址');
    }

    const medias: VideoMedia[] = [];
    // ① 已登录才试 DASH 高清（原实现的取舍：未登录拿到的 DASH 也常是最低清，不值得走分轨）
    let dash: DashStream | null = null;
    if (cookie.length > 0) {
      dash = await this.tryDash(bvid, cid, cookie);
    }
    if (dash !== null) {
      medias.push(trackMedia(dash.videoUrl, 'video', cookie, bvid));
      medias.push(trackMedia(dash.audioUrl, 'audio', cookie, bvid));
    } else {
      // ② 退回单文件 durl（未登录 / DASH 不可用），能直接下载播放但清晰度偏低
      const durl: DurlStream = await this.fetchDurl(bvid, cid, cookie);
      const media: VideoMedia = trackMedia(durl.url, 'video', cookie, bvid);
      media.size = durl.size;
      medias.push(media);
    }

    const result: VideoResult = new VideoResult();
    result.platform = VideoPlatform.BILIBILI;
    result.title = txt(data.title);
    result.author = ownerName(data);
    result.cover = httpsUrl(txt(data.pic));
    result.desc = txt(data.desc);
    result.medias = medias;
    return result;
  }

  // -------------------------------------------------------- 短链

  /**
   * 短链展开：b23.tv / bili2233.cn。
   *
   * 鸿蒙的 HttpClient（@kit.NetworkKit）会自动跟随重定向且不暴露 Location，所以这里退一步：
   * 请求一次短链，能读到 Location 头就用它，读不到就从落地页 HTML 里取
   * `bilibili.com/video/<BV|av>` 的 canonical 链接，再不行就取页面上第一个 BV 号。
   */
  private async resolveShortId(shortUrl: string, cookie: string): Promise<string> {
    const url: string = shortUrl.startsWith('http') ? shortUrl : `https://${shortUrl}`;
    let res: HttpResponse | null = null;
    let lastMessage: string = '';
    // 短链主机偶尔抽风，重试一次再判死刑（DNS 被污染那种重试也没用，所以只重试一次）
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        res = await HttpClient.send(HttpRequest.get(url, headersWith(cookie)));
        break;
      } catch (e) {
        const err = e as Error;
        lastMessage = err.message;
        if (attempt === 0) {
          Log.warn('哔哩哔哩短链首次展开失败，重试一次');
        }
      }
    }
    if (res === null) {
      HttpClient.logFailure('哔哩哔哩短链展开', new Error(lastMessage));
      throw new Error(BilibiliParser.shortFailureText(url, lastMessage));
    }
    let location: string = res.headers['location'];
    if (typeof location !== 'string') {
      location = '';
    }
    if (location.length > 0) {
      const fromLocation: string = idOfUrl(location);
      if (fromLocation.length > 0) {
        return fromLocation;
      }
    }
    const fromHtml: string = idOfUrl(res.text);
    if (fromHtml.length > 0) {
      return fromHtml;
    }
    const bv: RegExpExecArray | null = BV_RE.exec(res.text);
    if (bv !== null) {
      return bv[0];
    }
    return '';
  }

  /** 从底层网络错误里抠出它实际连的 IP（鸿蒙 http 的错误 JSON 里有 `tryConnIp`） */
  private static connIpOf(message: string): string {
    const key: string = '"tryConnIp":"';
    const i: number = message.indexOf(key);
    if (i < 0) {
      return '';
    }
    const start: number = i + key.length;
    const end: number = message.indexOf('"', start);
    return end > start ? message.substring(start, end) : '';
  }

  /** 短链 URL 的主机名（报错文案用） */
  private static shortHost(url: string): string {
    const i: number = url.indexOf('://');
    const rest: string = i >= 0 ? url.substring(i + 3) : url;
    const slash: number = rest.indexOf('/');
    return slash > 0 ? rest.substring(0, slash) : rest;
  }

  /**
   * 短链展开失败的说明。
   *
   * 2026-12-11 真机日志：`code 2300028 Operation timeout` + `tryConnIp=31.13.**.**` +
   * `tcpDur=0` —— b23.tv 被解析到 Facebook 的地址段，TCP 压根没连上（DNS / 网络层拦截），
   * 跟解析逻辑无关。这种必须给出能照做的出路，而不是「网络异常」四个字。
   */
  private static shortFailureText(url: string, message: string): string {
    const host: string = BilibiliParser.shortHost(url);
    const ip: string = BilibiliParser.connIpOf(message);
    const timeout: boolean = message.indexOf('timeout') >= 0 || message.indexOf('2300028') >= 0;
    if (timeout && ip.length > 0) {
      return `哔哩哔哩短链 ${host} 连接超时（被解析到 ${ip}，不是 B 站地址，属于网络/DNS 拦截）。` +
        '请在浏览器里打开这条短链，把展开后的 bilibili.com/video/BV… 链接或 BV 号粘进来解析。';
    }
    return `哔哩哔哩短链 ${host} 展开失败（网络异常）。` +
      '可在浏览器里打开短链，改用展开后的 bilibili.com/video/BV… 链接或 BV 号解析。';
  }

  // -------------------------------------------------------- 接口

  private async getText(url: string, headers: Record<string, string>, what: string): Promise<string> {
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

  private async getView(url: string, cookie: string): Promise<BiliView> {
    const text: string = await this.getText(url, headersWith(cookie), '哔哩哔哩视频信息');
    let parsed: BiliView | null = null;
    try {
      parsed = JSON.parse(text) as BiliView;
    } catch (e) {
      Log.err('哔哩哔哩视频信息响应解析失败', e as Error);
    }
    if (parsed === null) {
      throw new Error('哔哩哔哩视频信息接口返回的不是合法 JSON');
    }
    return parsed;
  }

  /** 发一次 playurl 请求；任何失败都返回 null（对齐原实现的 runCatching{}.getOrNull()） */
  private async playSafe(
    bvid: string, cid: number, extra: QueryPair[], cookie: string, signed: boolean
  ): Promise<BiliPlay | null> {
    try {
      return await this.play(bvid, cid, extra, cookie, signed);
    } catch (e) {
      Log.warn(`哔哩哔哩播放地址接口调用失败（signed=${signed}）：${(e as Error).message}`);
      return null;
    }
  }

  private async play(
    bvid: string, cid: number, extra: QueryPair[], cookie: string, signed: boolean
  ): Promise<BiliPlay> {
    const pairs: QueryPair[] = [];
    pairs.push(new QueryPair('bvid', bvid));
    pairs.push(new QueryPair('cid', `${cid}`));
    for (let i = 0; i < extra.length; i++) {
      pairs.push(extra[i]);
    }
    let url: string = '';
    if (signed) {
      const keys: WbiKeyPair = await this.wbiKeys(cookie);
      if (keys.imgKey.length === 0 || keys.subKey.length === 0) {
        // 拿不到 wbi 密钥：退回未签名接口（与原实现完全一致的路径）
        return await this.play(bvid, cid, extra, cookie, false);
      }
      pairs.push(new QueryPair('wts', `${Math.floor(Date.now() / 1000)}`));
      url = `${WBI_PLAY_URL}?` + buildWbiQuery(pairs, mixinKeyOf(keys.imgKey, keys.subKey));
    } else {
      const parts: string[] = [];
      for (let i = 0; i < pairs.length; i++) {
        parts.push(`${encodeURIComponent(pairs[i].key)}=${encodeURIComponent(pairs[i].value)}`);
      }
      url = `${PLAY_URL}?` + parts.join('&');
    }
    const text: string = await this.getText(url, headersWith(cookie), '哔哩哔哩播放地址');
    let parsed: BiliPlay | null = null;
    try {
      parsed = JSON.parse(text) as BiliPlay;
    } catch (e) {
      Log.err('哔哩哔哩播放地址响应解析失败', e as Error);
    }
    if (parsed === null) {
      throw new Error('哔哩哔哩播放地址接口返回的不是合法 JSON');
    }
    return parsed;
  }

  /** 取 WBI 密钥（nav 接口的 wbi_img），带 10 分钟缓存 */
  private async wbiKeys(cookie: string): Promise<WbiKeyPair> {
    const keys: WbiKeyPair = new WbiKeyPair();
    const now: number = Date.now();
    if (this.wbiFetchedAt > 0 && now - this.wbiFetchedAt < WBI_KEY_TTL) {
      keys.imgKey = this.wbiImgUrl;
      keys.subKey = this.wbiSubUrl;
      return keys;
    }
    try {
      const text: string = await this.getText(NAV_URL, headersWith(cookie), '哔哩哔哩 WBI 密钥');
      let nav: BiliNav | null = null;
      try {
        nav = JSON.parse(text) as BiliNav;
      } catch (e) {
        nav = null;
      }
      if (nav !== null) {
        const data: BiliNavData | null | undefined = nav.data;
        if (data !== null && data !== undefined) {
          const img: BiliWbiImg | null | undefined = data.wbi_img;
          if (img !== null && img !== undefined) {
            keys.imgKey = txt(img.img_url);
            keys.subKey = txt(img.sub_url);
          }
        }
      }
    } catch (e) {
      Log.warn(`哔哩哔哩 WBI 密钥获取失败，将退回未签名接口：${(e as Error).message}`);
    }
    if (keys.imgKey.length > 0 && keys.subKey.length > 0) {
      this.wbiImgUrl = keys.imgKey;
      this.wbiSubUrl = keys.subKey;
      this.wbiFetchedAt = now;
    }
    return keys;
  }

  // -------------------------------------------------------- 播放地址

  /**
   * 取 DASH 分轨：先未签名（原实现路径），拿不到再用 WBI 签名重试一次。
   * 两轨缺任一路都返回 null，由调用方退回单文件，不在这里抛错（宁可低清可用）。
   */
  private async tryDash(bvid: string, cid: number, cookie: string): Promise<DashStream | null> {
    const extra: QueryPair[] = [
      new QueryPair('qn', '120'),
      new QueryPair('fnval', '4048'),
      new QueryPair('fnver', '0'),
      new QueryPair('fourk', '1')
    ];
    const plain: BiliPlay | null = await this.playSafe(bvid, cid, extra, cookie, false);
    const fromPlain: DashStream | null = pickDash(plain);
    if (fromPlain !== null) {
      return fromPlain;
    }
    const signedPlay: BiliPlay | null = await this.playSafe(bvid, cid, extra, cookie, true);
    const fromSigned: DashStream | null = pickDash(signedPlay);
    if (fromSigned !== null) {
    }
    return fromSigned;
  }

  /** 取单文件 durl（`fnval=1`）；未签名的取不到时再用 WBI 签名重试一次 */
  private async fetchDurl(bvid: string, cid: number, cookie: string): Promise<DurlStream> {
    const extra: QueryPair[] = [
      new QueryPair('qn', '80'),
      new QueryPair('fnval', '1'),
      new QueryPair('fnver', '0'),
      new QueryPair('fourk', '1'),
      new QueryPair('platform', 'html5'),
      new QueryPair('high_quality', '1')
    ];
    let play: BiliPlay | null = await this.playSafe(bvid, cid, extra, cookie, false);
    const plain: DurlStream | null = pickDurl(play);
    if (plain !== null) {
      return plain;
    }
    play = await this.playSafe(bvid, cid, extra, cookie, true);
    const signed: DurlStream | null = pickDurl(play);
    if (signed !== null) {
      return signed;
    }
    const code: number = play === null ? -1 : int(play.code, -1);
    const message: string = play === null ? '' : txt(play.message);
    throw new Error(`哔哩哔哩没有返回可用的视频流（code=${code}）：${message}`);
  }
}
