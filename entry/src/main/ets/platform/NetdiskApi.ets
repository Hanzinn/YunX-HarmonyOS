/*
 * YunX (云析) 鸿蒙版 - 网盘 / 视频分享链接解析与高速下载
 * Copyright (C) 2026 CYQawa
 *
 * 本程序为自由软件：你可以依据 GNU Affero 通用公共许可证（AGPL-3.0）的条款
 * 再分发和/或修改它。本程序按“原样”提供，不附带任何担保。
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';

/**
 * 网盘平台接口（对齐 Android 端各 PlatformApi + ResolveRepository 的职责）。
 *
 * 实现约定：
 * - 所有方法失败时抛出 Error，message 使用中文可读文案（直接展示给用户）；
 * - cookie 为空串表示未登录，实现必须先判断是否需要登录；
 * - pwdId 是平台返回的分享会话标识（夸克/UC 的 stoken、123 的 shareKey 等），
 *   由 resolveShare 返回，后续调用原样传回；
 * - 不要在任何实现里做 UI 交互，也不要在内部重试到无限，最多有限次重试。
 */
export interface NetdiskApi {
  /** 该实现对应的平台 */
  platform(): SharePlatform;

  /** 登录页地址（内嵌 Web 组件打开，登录后抓 Cookie） */
  loginUrl(): string;

  /** Cookie 归属域名，用于抓取后校验 */
  cookieDomain(): string;

  /** 校验登录态：cookie 是否需要登录；true 表示可用 */
  checkLogin(cookie: string): Promise<boolean>;

  /**
   * 打开分享：校验提取码、拿到分享标题与根目录文件列表。
   * 返回值里的 pwdId 必须填好，供 listDir / getDownloadUrl 使用。
   */
  resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail>;

  /** 列出目录内容；dirId 为空串时表示根目录 */
  listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]>;

  /** 取下载直链（含必需请求头） */
  getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry>;
}

/** 视频/图集平台 */
export enum VideoPlatform {
  DOUYIN = 'douyin',
  KUAISHOU = 'kuaishou',
  WEIBO = 'weibo',
  ACFUN = 'acfun',
  BILIBILI = 'bilibili',
  XHS = 'xhs',
  PIXIV = 'pixiv'
}

/** 视频解析器接口（对齐 Android 端 VideoParser） */
export interface VideoParser {
  platform(): VideoPlatform;

  /** 该链接是否归属本解析器 */
  match(url: string): boolean;

  /** 解析；cookie 为空表示未登录，实现可降级返回公开内容 */
  parse(url: string, cookie: string): Promise<VideoResult>;
}

/** 视频平台展示名 */
export function videoPlatformDisplayName(platform: VideoPlatform): string {
  switch (platform) {
    case VideoPlatform.DOUYIN:
      return '抖音';
    case VideoPlatform.KUAISHOU:
      return '快手';
    case VideoPlatform.WEIBO:
      return '微博';
    case VideoPlatform.ACFUN:
      return 'AcFun';
    case VideoPlatform.BILIBILI:
      return '哔哩哔哩';
    case VideoPlatform.XHS:
      return '小红书';
    case VideoPlatform.PIXIV:
      return 'Pixiv';
    default:
      return '未知平台';
  }
}

/** 视频平台登录页（Cookie 用浏览器 Cookie 串粘贴，或内嵌 Web 登录） */
export function videoPlatformLoginUrl(platform: VideoPlatform): string {
  switch (platform) {
    case VideoPlatform.BILIBILI:
      return 'https://passport.bilibili.com/login';
    case VideoPlatform.XHS:
      return 'https://www.xiaohongshu.com/';
    case VideoPlatform.PIXIV:
      return 'https://www.pixiv.net/';
    case VideoPlatform.DOUYIN:
      return 'https://www.douyin.com/';
    case VideoPlatform.KUAISHOU:
      return 'https://www.kuaishou.com/';
    case VideoPlatform.WEIBO:
      return 'https://weibo.com/';
    case VideoPlatform.ACFUN:
      return 'https://www.acfun.cn/';
    default:
      return '';
  }
}

/** 单个媒体资源（视频轨/音频轨/图片） */
export class VideoMedia {
  url: string = '';
  /** 'video' | 'audio' | 'image' */
  kind: string = 'video';
  /** 直链要求的请求头（Referer / User-Agent / Cookie） */
  headers: Record<string, string> = {};
  size: number = 0;
  /** 音视频分轨合轨用：同一作品的轨序 */
  trackId: string = '';
}

/** 视频解析结果 */
export class VideoResult {
  platform: VideoPlatform = VideoPlatform.DOUYIN;
  title: string = '';
  author: string = '';
  cover: string = '';
  desc: string = '';
  medias: VideoMedia[] = [];
  /** 图集图片 */
  images: VideoMedia[] = [];
}
