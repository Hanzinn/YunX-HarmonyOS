/*
 * YunX (云析) 鸿蒙版 - 联通云盘（沃盘）分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 wopan.dart 实现：
 * - POST https://panservice.mail.wo.cn/wohome/dispatcher
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface WopanItem {
  fid?: string;
  name?: string;
  type?: number;
  size?: number;
}

interface WopanShareData {
  shareName?: string;
  list?: WopanItem[];
  files?: WopanItem[];
  downloadUrl?: string;
  url?: string;
}

interface WopanResp {
  STATUS?: string;
  MSG?: string;
  RSP?: WopanShareData;
  data?: WopanShareData;
}

export class WopanApi implements NetdiskApi {
  private static readonly DISPATCHER: string = 'https://panservice.mail.wo.cn/wohome/dispatcher';
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';

  platform(): SharePlatform {
    return SharePlatform.WOPAN;
  }

  loginUrl(): string {
    return 'https://pan.wo.cn/';
  }

  cookieDomain(): string {
    return 'pan.wo.cn';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    const c = cookie.trim();
    if (c.length < 20) {
      return false;
    }
    return c.indexOf('accessToken') >= 0 || c.indexOf('access_token') >= 0 ||
      c.indexOf('userToken') >= 0 || c.indexOf('wo_token=') >= 0 ||
      c.indexOf('token=') >= 0 || c.indexOf('uid=') >= 0 ||
      c.indexOf('userInfo') >= 0 || c.indexOf('refreshToken') >= 0 ||
      c.indexOf('eyJ') >= 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid = shareId.trim();
    const body = `{"header":{"key":"ShareDetail","version":"1.0"},"body":{"shareId":"${sid}","extractionCode":"${pwd.trim()}","parentDirectoryId":"0","pageNum":0,"pageSize":100}}`;
    const res = await HttpClient.send(HttpRequest.post(WopanApi.DISPATCHER, body, this.headers(cookie)));
    const resp = JSON.parse(res.text) as WopanResp;
    const data = resp.RSP ?? resp.data;
    if (data === undefined) {
      throw new Error(`联通沃盘：${resp.MSG ?? '解析失败，请确认分享链接或提取码'}`);
    }
    const detail = new ShareDetail();
    detail.platform = SharePlatform.WOPAN;
    detail.shareId = sid;
    detail.pwdId = pwd.trim();
    detail.title = data.shareName ?? '联通云盘分享';
    detail.files = this.mapItems(data.list ?? data.files ?? []);
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const parent = dirId.length > 0 ? dirId : '0';
    const body = `{"header":{"key":"ShareDetail","version":"1.0"},"body":{"shareId":"${shareId}","extractionCode":"${pwdId}","parentDirectoryId":"${parent}","pageNum":0,"pageSize":100}}`;
    const res = await HttpClient.send(HttpRequest.post(WopanApi.DISPATCHER, body, this.headers(cookie)));
    const resp = JSON.parse(res.text) as WopanResp;
    const data = resp.RSP ?? resp.data;
    return this.mapItems(data?.list ?? data?.files ?? []);
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const body = `{"header":{"key":"GetShareDownloadUrl","version":"1.0"},"body":{"shareId":"${shareId}","extractionCode":"${pwdId}","fid":"${fid}"}}`;
    const res = await HttpClient.send(HttpRequest.post(WopanApi.DISPATCHER, body, this.headers(cookie)));
    const resp = JSON.parse(res.text) as WopanResp;
    const data = resp.RSP ?? resp.data;
    const dl = data?.downloadUrl ?? data?.url ?? '';
    if (dl.length === 0) {
      throw new Error(`联通沃盘：${resp.MSG ?? '获取直链失败（可能需要登录联通云盘）'}`);
    }
    const entry = new DownloadEntry();
    entry.url = dl;
    entry.headers = {
      'User-Agent': WopanApi.UA,
      'Referer': 'https://pan.wo.cn/'
    };
    return entry;
  }

  private mapItems(items: WopanItem[]): ShareFile[] {
    const out: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const f = new ShareFile();
      f.fid = it.fid ?? '';
      f.name = it.name ?? '';
      f.isDir = it.type === 0;
      f.size = f.isDir ? 0 : (it.size ?? 0);
      if (f.fid.length > 0 && f.name.length > 0) {
        out.push(f);
      }
    }
    return out;
  }

  private headers(cookie: string): Record<string, string> {
    const h: Record<string, string> = {
      'User-Agent': WopanApi.UA,
      'Referer': 'https://pan.wo.cn/',
      'Origin': 'https://pan.wo.cn',
      'Content-Type': 'application/json;charset=UTF-8'
    };
    if (cookie.trim().length > 0) {
      h['Cookie'] = cookie;
    }
    return h;
  }
}
