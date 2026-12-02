/*
 * YunX (云析) 鸿蒙版 - 平台枚举
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

/** 网盘平台（对齐 Android 端 SharePlatform） */
export enum SharePlatform {
  QUARK = 'quark',
  UC = 'uc',
  XUNLEI = 'xunlei',
  BAIDU = 'baidu',
  C139 = 'c139',
  PAN123 = 'pan123',
  PAN115 = 'pan115',
  GUANGYA = 'guangya',
  ILANZOU = 'ilanzou',
  LANZOU = 'lanzou',
  GITHUB = 'github',
  ALIYUN = 'aliyun',
  TIANYI = 'tianyi',
  CTFILE = 'ctfile'
}

/** 解析结果：share_id + 提取码 + 平台 */
export class ParsedShare {
  shareId: string = '';
  pwd: string = '';
  platform: SharePlatform = SharePlatform.QUARK;
  /** 原始分享链接：蓝奏云这类多镜像域的平台需要整条链接而不是短码 */
  shareUrl: string = '';

  constructor(shareId: string, pwd: string, platform: SharePlatform, shareUrl: string = '') {
    this.shareId = shareId;
    this.pwd = pwd;
    this.platform = platform;
    this.shareUrl = shareUrl;
  }

  /** 交给平台实现的 id：蓝奏云系列、GitHub 与城通网盘用完整链接，其余平台用短码 */
  effectiveShareId(): string {
    if (this.platform === SharePlatform.LANZOU || this.platform === SharePlatform.ILANZOU ||
      this.platform === SharePlatform.GITHUB || this.platform === SharePlatform.CTFILE) {
      return this.shareUrl.length > 0 ? this.shareUrl : this.shareId;
    }
    return this.shareId;
  }
}

/** 当前语言下的平台展示名（与原 AppStrings 一致，UI 层不要再各写一份 when） */
export function platformDisplayName(platform: SharePlatform): string {
  switch (platform) {
    case SharePlatform.QUARK:
      return '夸克网盘';
    case SharePlatform.UC:
      return 'UC 网盘';
    case SharePlatform.XUNLEI:
      return '迅雷网盘';
    case SharePlatform.BAIDU:
      return '百度网盘';
    case SharePlatform.C139:
      return '139 网盘';
    case SharePlatform.PAN123:
      return '123 云盘';
    case SharePlatform.PAN115:
      return '115 网盘';
    case SharePlatform.GUANGYA:
      return '光鸭云盘';
    case SharePlatform.ILANZOU:
      return '蓝奏云优享版';
    case SharePlatform.LANZOU:
      return '蓝奏云';
    case SharePlatform.GITHUB:
      return 'GitHub';
    case SharePlatform.ALIYUN:
      return '阿里云盘';
    case SharePlatform.TIANYI:
      return '天翼云盘';
    case SharePlatform.CTFILE:
      return '城通网盘';
    default:
      return '未知平台';
  }
}

/** 平台图标资源名（entry/src/main/resources/base/media/ 下） */
export function platformLogo(platform: SharePlatform): Resource {
  switch (platform) {
    case SharePlatform.QUARK:
      return $r('app.media.logo_quark');
    case SharePlatform.UC:
      return $r('app.media.logo_uc');
    case SharePlatform.XUNLEI:
      return $r('app.media.logo_xunlei');
    case SharePlatform.BAIDU:
      return $r('app.media.logo_baidu');
    case SharePlatform.C139:
      return $r('app.media.logo_c139');
    case SharePlatform.PAN123:
      return $r('app.media.logo_123pan');
    case SharePlatform.PAN115:
      return $r('app.media.logo_pan115');
    case SharePlatform.GUANGYA:
      return $r('app.media.logo_guangya');
    case SharePlatform.ILANZOU:
      return $r('app.media.logo_ilanzou');
    case SharePlatform.LANZOU:
      return $r('app.media.logo_lanzou');
    case SharePlatform.GITHUB:
      return $r('app.media.logo_github');
    default:
      return $r('app.media.app_icon');
  }
}
