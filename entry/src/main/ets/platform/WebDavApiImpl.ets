/*
 * YunX (云析) 鸿蒙版 - WebDAV 个人网盘协议实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 webdav.dart：
 * - 支持在「个人云盘 → WebDAV」连接任意标准 WebDAV 服务器（PROPFIND / MKCOL / MOVE / DELETE / GET）
 * - 凭据格式保存在 SettingsStore.getCookie(SharePlatform.WEBDAV)：
 *   `{"url":"https://...","user":"...","pass":"..."}`
 */

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';
import { NetdiskApi } from './NetdiskApi';

export interface WebDavConfig {
  url?: string;
  user?: string;
  pass?: string;
}

export class WebDavApi implements NetdiskApi, PersonalDriveApi {
  platform(): SharePlatform {
    return SharePlatform.WEBDAV;
  }

  loginUrl(): string {
    return '';
  }

  cookieDomain(): string {
    return '';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    const cfg = WebDavApi.parseConfig(cookie);
    return cfg !== null && (cfg.url ?? '').length > 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const url = shareId.trim();
    const detail = new ShareDetail();
    detail.platform = SharePlatform.WEBDAV;
    detail.shareId = url;
    detail.title = 'WebDAV 目录';
    detail.files = await this.listUrl(url, cookie);
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const target = dirId.length > 0 ? dirId : shareId;
    return await this.listUrl(target, cookie);
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    return await this.getPersonalDownloadUrl(fid, cookie);
  }

  // ---------- PersonalDriveApi ----------

  async getQuota(cookie: string): Promise<DriveQuota | null> {
    return null;
  }

  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    const cfg = WebDavApi.parseConfig(cookie);
    if (cfg === null || (cfg.url ?? '').length === 0) {
      throw new Error('请先配置 WebDAV 服务器地址');
    }
    const base = cfg.url!.endsWith('/') ? cfg.url! : `${cfg.url!}/`;
    const target = dirId.length > 0 ? dirId : base;
    return await this.listUrl(target, cookie);
  }

  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    const entry = new DownloadEntry();
    entry.url = fid;
    const hdrs: Record<string, string> = {};
    const auth = WebDavApi.authHeader(cookie);
    if (auth.length > 0) {
      hdrs['Authorization'] = auth;
    }
    entry.headers = hdrs;
    return entry;
  }

  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    const cfg = WebDavApi.parseConfig(cookie);
    if (cfg === null || (cfg.url ?? '').length === 0) {
      throw new Error('请先配置 WebDAV 服务器地址');
    }
    const base = parentId.length > 0 ? parentId : cfg.url!;
    const slashBase = base.endsWith('/') ? base : `${base}/`;
    const target = `${slashBase}${encodeURIComponent(name)}/`;
    const res = await this.sendDav(target, 'MKCOL', '', cookie, {});
    if (res.responseCode < 200 || res.responseCode >= 300) {
      throw new Error(`WebDAV 新建文件夹失败 HTTP ${res.responseCode}`);
    }
  }

  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    const clean = fid.endsWith('/') ? fid.substring(0, fid.length - 1) : fid;
    const lastSlash = clean.lastIndexOf('/');
    if (lastSlash < 0) {
      throw new Error('无效的 WebDAV 路径');
    }
    const parent = clean.substring(0, lastSlash + 1);
    const dest = `${parent}${encodeURIComponent(newName)}${fid.endsWith('/') ? '/' : ''}`;
    const res = await this.sendDav(fid, 'MOVE', '', cookie, { 'Destination': dest, 'Overwrite': 'F' });
    if (res.responseCode < 200 || res.responseCode >= 300) {
      throw new Error(`WebDAV 重命名失败 HTTP ${res.responseCode}`);
    }
  }

  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    const res = await this.sendDav(fid, 'DELETE', '', cookie, {});
    if (res.responseCode < 200 || res.responseCode >= 300) {
      throw new Error(`WebDAV 删除失败 HTTP ${res.responseCode}`);
    }
  }

  // ---------- 内部 ----------

  private async listUrl(targetUrl: string, cookie: string): Promise<ShareFile[]> {
    const body = '<?xml version="1.0" encoding="utf-8" ?>' +
      '<D:propfind xmlns:D="DAV:"><D:prop><D:displayname/><D:getcontentlength/><D:resourcetype/></D:prop></D:propfind>';
    const res = await this.sendDav(targetUrl, 'PROPFIND', body, cookie, {
      'Depth': '1',
      'Content-Type': 'application/xml; charset=utf-8'
    });
    if (res.responseCode < 200 || res.responseCode >= 300) {
      throw new Error(`WebDAV 请求失败 HTTP ${res.responseCode}`);
    }
    const xml = typeof res.result === 'string' ? res.result : '';
    return WebDavApi.parsePropfindXml(xml, targetUrl);
  }

  private async sendDav(
    url: string,
    methodName: string,
    body: string,
    cookie: string,
    extraHeaders: Record<string, string>
  ): Promise<http.HttpResponse> {
    const req = http.createHttp();
    try {
      const hdrs: Record<string, string> = {};
      const auth = WebDavApi.authHeader(cookie);
      if (auth.length > 0) {
        hdrs['Authorization'] = auth;
      }
      const keys = Object.keys(extraHeaders);
      for (let i = 0; i < keys.length; i++) {
        hdrs[keys[i]] = extraHeaders[keys[i]];
      }
      const opts: http.HttpRequestOptions = {
        method: methodName as http.RequestMethod,
        header: hdrs,
        connectTimeout: 15000,
        readTimeout: 30000,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false
      };
      if (body.length > 0) {
        opts.extraData = body;
      }
      return await req.request(url, opts);
    } finally {
      req.destroy();
    }
  }

  static parsePropfindXml(xml: string, baseUrl: string): ShareFile[] {
    const list: ShareFile[] = [];
    const normBase = baseUrl.replace(/\/+$/, '');
    const respRe = /<(?:[a-zA-Z0-9_-]+:)?response[^>]*>([\s\S]*?)<\/(?:[a-zA-Z0-9_-]+:)?response>/gi;
    let m: RegExpExecArray | null = respRe.exec(xml);
    while (m !== null) {
      const block = m[1];
      const hrefM = /<(?:[a-zA-Z0-9_-]+:)?href[^>]*>([\s\S]*?)<\/(?:[a-zA-Z0-9_-]+:)?href>/i.exec(block);
      if (hrefM !== null) {
        const href = hrefM[1].trim();
        const fullUrl = WebDavApi.resolveHref(baseUrl, href);
        if (fullUrl.replace(/\/+$/, '') !== normBase) {
          const isDir = /<(?:[a-zA-Z0-9_-]+:)?collection\b/i.test(block) || href.endsWith('/');
          const sizeM = /<(?:[a-zA-Z0-9_-]+:)?getcontentlength[^>]*>(\d+)<\/(?:[a-zA-Z0-9_-]+:)?getcontentlength>/i.exec(block);
          const size = sizeM !== null ? Number.parseInt(sizeM[1], 10) : 0;
          const cleanHref = href.replace(/\/+$/, '');
          const seg = cleanHref.substring(cleanHref.lastIndexOf('/') + 1);
          let name = seg;
          try {
            name = decodeURIComponent(seg);
          } catch (e) {
          }
          if (name.length > 0) {
            const f = new ShareFile();
            f.fid = fullUrl;
            f.name = name;
            f.isDir = isDir;
            f.size = isDir || Number.isNaN(size) ? 0 : size;
            list.push(f);
          }
        }
      }
      m = respRe.exec(xml);
    }
    return list;
  }

  private static resolveHref(baseUrl: string, href: string): string {
    if (href.startsWith('http://') || href.startsWith('https://')) {
      return href;
    }
    const schemeEnd = baseUrl.indexOf('://');
    if (schemeEnd < 0) {
      return href;
    }
    const pathStart = baseUrl.indexOf('/', schemeEnd + 3);
    const origin = pathStart >= 0 ? baseUrl.substring(0, pathStart) : baseUrl;
    if (href.startsWith('/')) {
      return `${origin}${href}`;
    }
    const dir = baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`;
    return `${dir}${href}`;
  }

  static parseConfig(raw: string): WebDavConfig | null {
    if (raw.trim().length === 0) {
      return null;
    }
    try {
      return JSON.parse(raw) as WebDavConfig;
    } catch (e) {
      if (raw.startsWith('http://') || raw.startsWith('https://')) {
        return { url: raw.trim(), user: '', pass: '' };
      }
      return null;
    }
  }

  private static authHeader(cookie: string): string {
    const cfg = WebDavApi.parseConfig(cookie);
    if (cfg === null) {
      return '';
    }
    const user = cfg.user ?? '';
    const pass = cfg.pass ?? '';
    if (user.length === 0 && pass.length === 0) {
      return '';
    }
    const raw = `${user}:${pass}`;
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) {
      bytes[i] = raw.charCodeAt(i) & 0xff;
    }
    const b64 = new util.Base64Helper().encodeToStringSync(bytes);
    return `Basic ${b64}`;
  }
}
