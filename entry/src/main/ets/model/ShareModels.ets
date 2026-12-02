/*
 * YunX (云析) 鸿蒙版 - 分享与下载数据模型
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { SharePlatform } from '../model/Platform';

/** 分享内的一个文件 / 目录（对齐 Android 端 ShareFile） */
export class ShareFile {
  fid: string = '';
  name: string = '';
  isDir: boolean = false;
  /** 字节数；目录为 0 */
  size: number = 0;
  /** 修改时间（毫秒） */
  updatedAt: number = 0;
  /** 缩略图地址，可能为空 */
  thumbnail: string = '';
  /** 子项数量（目录） */
  childCount: number = 0;

  static of(fid: string, name: string, isDir: boolean, size: number): ShareFile {
    const f = new ShareFile();
    f.fid = fid;
    f.name = name;
    f.isDir = isDir;
    f.size = size;
    return f;
  }
}

/** 分享详情：打开分享后的结果 */
export class ShareDetail {
  platform: SharePlatform = SharePlatform.QUARK;
  shareId: string = '';
  /** 平台返回的分享会话标识，后续 listDir / getDownloadUrl 原样回传 */
  pwdId: string = '';
  title: string = '';
  /** 根目录文件列表 */
  files: ShareFile[] = [];
}

/** 可下载资源：直链 + 必需请求头 */
export class DownloadEntry {
  name: string = '';
  url: string = '';
  size: number = -1;
  headers: Record<string, string> = {};

  static of(name: string, url: string, size: number): DownloadEntry {
    const e = new DownloadEntry();
    e.name = name;
    e.url = url;
    e.size = size;
    return e;
  }
}
