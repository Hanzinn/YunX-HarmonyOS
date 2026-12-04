/*
 * YunX (云析) 鸿蒙版 - 阿里云盘分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 aliyun.dart 实现：
 * - get_share_by_anonymous → v2/share_link/get_share_token → adrive/v2/file/list_by_share
 * - 取直链：v2/file/get_share_link_download_url（需带 x-share-token）
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface AliyunShareInfoResp {
  share_name?: string;
  share_title?: string;
  code?: string;
  message?: string;
}

interface AliyunTokenResp {
  share_token?: string;
  code?: string;
  message?: string;
}

interface AliyunFileItem {
  file_id?: string;
  name?: string;
  type?: string;
  size?: number;
  updated_at?: string;
}

interface AliyunListResp {
  items?: AliyunFileItem[];
  next_marker?: string;
  code?: string;
  message?: string;
}

interface AliyunDownloadResp {
  download_url?: string;
  url?: string;
  code?: string;
  message?: string;
}

export class AliyunApi implements NetdiskApi {
  private static readonly API_BASE: string = 'https://api.aliyundrive.com';
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';
  private static readonly REFERER: string = 'https://www.alipan.com/';

  platform(): SharePlatform {
    return SharePlatform.ALIYUN;
  }

  loginUrl(): string {
    return 'https://www.alipan.com/drive';
  }

  cookieDomain(): string {
    return 'alipan.com';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    const trimmed = cookie.trim();
    return trimmed.length > 20 && trimmed.indexOf('access_token') >= 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid = shareId.trim();
    if (sid.length === 0) {
      throw new Error('阿里云盘分享标识为空');
    }
    const infoRes = await HttpClient.send(HttpRequest.post(
      `${AliyunApi.API_BASE}/adrive/v3/share_link/get_share_by_anonymous?share_id=${encodeURIComponent(sid)}`,
      `{"share_id":"${sid}"}`,
      this.baseHeaders()
    ));
    const info = JSON.parse(infoRes.text) as AliyunShareInfoResp;
    if (!infoRes.ok() && info.code !== undefined) {
      throw new Error(`阿里云盘：${info.message ?? info.code}`);
    }

    const tokRes = await HttpClient.send(HttpRequest.post(
      `${AliyunApi.API_BASE}/v2/share_link/get_share_token`,
      `{"share_id":"${sid}","share_pwd":"${pwd.trim()}"}`,
      this.baseHeaders()
    ));
    const tok = JSON.parse(tokRes.text) as AliyunTokenResp;
    const shareToken = tok.share_token ?? '';
    if (shareToken.length === 0) {
      throw new Error(`阿里云盘：${tok.message ?? '提取码错误或分享已失效'}`);
    }

    const detail = new ShareDetail();
    detail.platform = SharePlatform.ALIYUN;
    detail.shareId = sid;
    detail.pwdId = shareToken;
    detail.title = info.share_name ?? info.share_title ?? '阿里云盘分享';
    detail.files = await this.listDir(sid, shareToken, 'root', cookie);
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const parent = dirId.length > 0 ? dirId : 'root';
    const hdrs = this.baseHeaders();
    hdrs['x-share-token'] = pwdId;
    const body = `{"share_id":"${shareId}","parent_file_id":"${parent}","limit":200,"all":false,"order_by":"name","order_direction":"ASC"}`;
    const res = await HttpClient.send(HttpRequest.post(
      `${AliyunApi.API_BASE}/adrive/v2/file/list_by_share`,
      body,
      hdrs
    ));
    const resp = JSON.parse(res.text) as AliyunListResp;
    if (!res.ok()) {
      throw new Error(`阿里云盘：${resp.message ?? `HTTP ${res.status}`}`);
    }
    const items = resp.items ?? [];
    const list: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const f = new ShareFile();
      f.fid = it.file_id ?? '';
      f.name = it.name ?? '';
      f.isDir = it.type === 'folder';
      f.size = f.isDir ? 0 : (it.size ?? 0);
      if (f.fid.length > 0 && f.name.length > 0) {
        list.push(f);
      }
    }
    return list;
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const hdrs = this.baseHeaders();
    hdrs['x-share-token'] = pwdId;
    const token = this.extractBearer(cookie);
    if (token.length > 0) {
      hdrs['Authorization'] = `Bearer ${token}`;
    }
    const body = `{"share_id":"${shareId}","file_id":"${fid}","expire_sec":600}`;
    const res = await HttpClient.send(HttpRequest.post(
      `${AliyunApi.API_BASE}/v2/file/get_share_link_download_url`,
      body,
      hdrs
    ));
    const resp = JSON.parse(res.text) as AliyunDownloadResp;
    const url = resp.download_url ?? resp.url ?? '';
    if (url.length === 0) {
      throw new Error(`阿里云盘：${resp.message ?? '获取直链失败（可能需要登录账号）'}`);
    }
    const entry = new DownloadEntry();
    entry.url = url;
    entry.headers = {
      'User-Agent': AliyunApi.UA,
      'Referer': AliyunApi.REFERER
    };
    return entry;
  }

  private baseHeaders(): Record<string, string> {
    return {
      'User-Agent': AliyunApi.UA,
      'Referer': AliyunApi.REFERER,
      'Origin': 'https://www.alipan.com',
      'Content-Type': 'application/json'
    };
  }

  private extractBearer(cookie: string): string {
    const trimmed = cookie.trim();
    if (trimmed.length === 0) {
      return '';
    }
    const m = /access_token["']?\s*[:=]\s*["']?([^"';,\s}]+)/i.exec(trimmed);
    return m !== null ? m[1] : '';
  }
}
