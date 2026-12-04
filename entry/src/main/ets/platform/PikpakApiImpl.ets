/*
 * YunX (云析) 鸿蒙版 - PikPak 分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 pikpak.dart：
 * - GET https://api-drive.mypikpak.com/drive/v1/share
 * - GET https://api-drive.mypikpak.com/drive/v1/share/detail
 * - 取直链需登录 PikPak 账号后转存取链或读取文件详情
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface PikpakFileItem {
  id?: string;
  name?: string;
  kind?: string;
  size?: string | number;
  web_content_link?: string;
}

interface PikpakShareResp {
  share_status?: string;
  title?: string;
  pass_code_token?: string;
  files?: PikpakFileItem[];
  error_description?: string;
  error?: string;
}

interface PikpakRestoreResp {
  restore_task_id?: string;
  file_ids?: string[];
  error_description?: string;
}

interface PikpakFileDetailResp {
  web_content_link?: string;
  size?: string | number;
  name?: string;
  error_description?: string;
}

export class PikpakApi implements NetdiskApi {
  private static readonly BASE: string = 'https://api-drive.mypikpak.com';
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';

  platform(): SharePlatform {
    return SharePlatform.PIKPAK;
  }

  loginUrl(): string {
    return 'https://mypikpak.com/drive/';
  }

  cookieDomain(): string {
    return 'mypikpak.com';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    const c = cookie.trim();
    return c.length > 20 && c.indexOf('access_token') >= 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid = shareId.trim();
    const url = `${PikpakApi.BASE}/drive/v1/share?share_id=${encodeURIComponent(sid)}` +
      `&pass_code=${encodeURIComponent(pwd.trim())}&limit=100`;
    const res = await HttpClient.send(HttpRequest.get(url, this.headers(cookie)));
    const resp = JSON.parse(res.text) as PikpakShareResp;
    if (!res.ok() || resp.error !== undefined) {
      throw new Error(`PikPak：${resp.error_description ?? resp.error ?? `HTTP ${res.status}`}`);
    }
    if (resp.share_status === 'PASS_CODE_EMPTY' || resp.share_status === 'PASS_CODE_NEED') {
      throw new Error('该 PikPak 分享需要提取码');
    }
    if (resp.share_status === 'PASS_CODE_ERROR') {
      throw new Error('PikPak 提取码错误');
    }
    const detail = new ShareDetail();
    detail.platform = SharePlatform.PIKPAK;
    detail.shareId = sid;
    detail.pwdId = resp.pass_code_token ?? '';
    detail.title = resp.title ?? `PikPak (${sid})`;
    detail.files = this.mapFiles(resp.files ?? []);
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const url = `${PikpakApi.BASE}/drive/v1/share/detail?share_id=${encodeURIComponent(shareId)}` +
      `&parent_id=${encodeURIComponent(dirId)}&pass_code_token=${encodeURIComponent(pwdId)}&limit=100`;
    const res = await HttpClient.send(HttpRequest.get(url, this.headers(cookie)));
    const resp = JSON.parse(res.text) as PikpakShareResp;
    if (!res.ok()) {
      throw new Error(`PikPak：${resp.error_description ?? `HTTP ${res.status}`}`);
    }
    return this.mapFiles(resp.files ?? []);
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const token = this.extractToken(cookie);
    if (token.length === 0) {
      throw new Error('请先登录 PikPak 后再获取下载地址');
    }
    const restoreBody = `{"share_id":"${shareId}","pass_code_token":"${pwdId}","file_ids":["${fid}"]}`;
    const res = await HttpClient.send(HttpRequest.post(
      `${PikpakApi.BASE}/drive/v1/share/restore`,
      restoreBody,
      this.headers(cookie)
    ));
    const restore = JSON.parse(res.text) as PikpakRestoreResp;
    const targetId = (restore.file_ids !== undefined && restore.file_ids.length > 0) ? restore.file_ids[0] : fid;
    const fRes = await HttpClient.send(HttpRequest.get(
      `${PikpakApi.BASE}/drive/v1/files/${encodeURIComponent(targetId)}`,
      this.headers(cookie)
    ));
    const fDetail = JSON.parse(fRes.text) as PikpakFileDetailResp;
    const dl = fDetail.web_content_link ?? '';
    if (dl.length === 0) {
      throw new Error(`PikPak：${fDetail.error_description ?? '获取直链失败'}`);
    }
    const entry = new DownloadEntry();
    entry.url = dl;
    entry.headers = { 'User-Agent': PikpakApi.UA };
    return entry;
  }

  private mapFiles(items: PikpakFileItem[]): ShareFile[] {
    const list: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const f = new ShareFile();
      f.fid = it.id ?? '';
      f.name = it.name ?? '';
      f.isDir = it.kind === 'drive#folder';
      const sz = typeof it.size === 'number' ? it.size : Number.parseInt(`${it.size ?? 0}`, 10);
      f.size = f.isDir || Number.isNaN(sz) ? 0 : sz;
      if (f.fid.length > 0 && f.name.length > 0) {
        list.push(f);
      }
    }
    return list;
  }

  private extractToken(cookie: string): string {
    const t = cookie.trim();
    if (t.toLowerCase().startsWith('bearer ')) {
      return t.substring(7).trim();
    }
    const m = /access_token["']?\s*[:=]\s*["']?([^"';,\s}]+)/i.exec(t);
    return m !== null ? m[1] : t;
  }

  private headers(cookie: string): Record<string, string> {
    const h: Record<string, string> = {
      'User-Agent': PikpakApi.UA,
      'Referer': 'https://mypikpak.com/',
      'Content-Type': 'application/json'
    };
    const tok = this.extractToken(cookie);
    if (tok.length > 0) {
      h['Authorization'] = `Bearer ${tok}`;
    }
    return h;
  }
}
