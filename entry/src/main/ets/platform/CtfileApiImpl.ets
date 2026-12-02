/*
 * YunX (云析) 鸿蒙版 - 城通网盘分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 ctfile.dart 实现：
 * - 单文件：webapi.ctfile.com/getfile.php
 * - 目录：webapi.ctfile.com/getdir.php + webapi.ctfile.com/get_file_url.php
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface CtFileInfo {
  file_name?: string;
  file_size?: string;
  downurl?: string;
  download_url?: string;
  userid?: number | string;
  file_id?: number | string;
  file_chk?: string;
  folder_name?: string;
  url?: string;
}

interface CtGetFileResp {
  code?: number;
  message?: string;
  msg?: string;
  file?: CtFileInfo;
}

interface CtGetDirResp {
  code?: number;
  message?: string;
  aaData?: string[][];
}

interface CtFileUrlResp {
  code?: number;
  message?: string;
  downurl?: string;
  download_url?: string;
}

export class CtfileApi implements NetdiskApi {
  private static readonly WEB_API: string = 'https://webapi.ctfile.com';
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';
  private static urlCache: Map<string, string> = new Map<string, string>();

  platform(): SharePlatform {
    return SharePlatform.CTFILE;
  }

  loginUrl(): string {
    return 'https://www.ctfile.com/p/login';
  }

  cookieDomain(): string {
    return 'ctfile.com';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    return cookie.trim().length > 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const rawUrl = shareId.trim();
    const isDir = /\/(?:d|dir)\//i.test(rawUrl);
    const idMatch = /\/(?:f|d|dir)\/([A-Za-z0-9_-]+)/i.exec(rawUrl);
    if (idMatch === null) {
      throw new Error('无法识别城通网盘分享链接');
    }
    const itemId = idMatch[1];
    const r = `${Math.random()}`;
    const passcode = encodeURIComponent(pwd.trim());

    if (!isDir) {
      const apiUrl = `${CtfileApi.WEB_API}/getfile.php?path=f&f=${encodeURIComponent(itemId)}&passcode=${passcode}&token=false&r=${r}`;
      const res = await HttpClient.send(HttpRequest.get(apiUrl, this.headers()));
      const resp = JSON.parse(res.text) as CtGetFileResp;
      if ((resp.code ?? -1) !== 200 || resp.file === undefined) {
        throw new Error(`城通网盘：${resp.message ?? resp.msg ?? '解析失败（请检查访问密码）'}`);
      }
      const dl = resp.file.downurl ?? resp.file.download_url ?? '';
      if (dl.length > 0) {
        CtfileApi.urlCache.set(itemId, dl);
      } else if (resp.file.userid !== undefined && resp.file.file_id !== undefined && resp.file.file_chk !== undefined) {
        const subUrl = `${CtfileApi.WEB_API}/get_file_url.php?uid=${resp.file.userid}&fid=${resp.file.file_id}&file_chk=${resp.file.file_chk}&app=0&acheck=2&rd=${r}`;
        const subRes = await HttpClient.send(HttpRequest.get(subUrl, this.headers()));
        const sub = JSON.parse(subRes.text) as CtFileUrlResp;
        const subDl = sub.downurl ?? sub.download_url ?? '';
        if (subDl.length > 0) {
          CtfileApi.urlCache.set(itemId, subDl);
        }
      }
      const f = new ShareFile();
      f.fid = itemId;
      f.name = resp.file.file_name ?? '城通文件';
      f.isDir = false;
      const d = new ShareDetail();
      d.platform = SharePlatform.CTFILE;
      d.shareId = rawUrl;
      d.pwdId = `${itemId}|${pwd.trim()}`;
      d.title = f.name;
      d.files = [f];
      return d;
    }

    const dirUrl = `${CtfileApi.WEB_API}/getdir.php?path=d&d=${encodeURIComponent(itemId)}&folder_id=&passcode=${passcode}&token=false&r=${r}`;
    const res = await HttpClient.send(HttpRequest.get(dirUrl, this.headers()));
    const resp = JSON.parse(res.text) as CtGetFileResp;
    if ((resp.code ?? -1) !== 200 || resp.file === undefined) {
      throw new Error(`城通网盘：${resp.message ?? resp.msg ?? '目录解析失败'}`);
    }
    const listEndpoint = resp.file.url ?? '';
    const d = new ShareDetail();
    d.platform = SharePlatform.CTFILE;
    d.shareId = rawUrl;
    d.pwdId = `${itemId}|${pwd.trim()}|${listEndpoint}`;
    d.title = resp.file.folder_name ?? '城通文件夹';
    d.files = listEndpoint.length > 0 ? await this.fetchDirJson(listEndpoint) : [];
    return d;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const parts = pwdId.split('|');
    const rootId = parts.length > 0 ? parts[0] : '';
    const pwd = parts.length > 1 ? parts[1] : '';
    if (dirId.length === 0 && parts.length > 2 && parts[2].length > 0) {
      return await this.fetchDirJson(parts[2]);
    }
    const dirUrl = `${CtfileApi.WEB_API}/getdir.php?path=d&d=${encodeURIComponent(rootId)}&folder_id=${encodeURIComponent(dirId)}&passcode=${encodeURIComponent(pwd)}&token=false&r=${Math.random()}`;
    const res = await HttpClient.send(HttpRequest.get(dirUrl, this.headers()));
    const resp = JSON.parse(res.text) as CtGetFileResp;
    const ep = resp.file?.url ?? '';
    return ep.length > 0 ? await this.fetchDirJson(ep) : [];
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    let url = CtfileApi.urlCache.get(fid) ?? '';
    if (url.length === 0) {
      const parts = pwdId.split('|');
      const pwd = parts.length > 1 ? parts[1] : '';
      const apiUrl = `${CtfileApi.WEB_API}/getfile.php?path=f&f=${encodeURIComponent(fid)}&passcode=${encodeURIComponent(pwd)}&token=false&r=${Math.random()}`;
      const res = await HttpClient.send(HttpRequest.get(apiUrl, this.headers()));
      const resp = JSON.parse(res.text) as CtGetFileResp;
      url = resp.file?.downurl ?? resp.file?.download_url ?? '';
    }
    if (url.length === 0) {
      throw new Error('城通网盘未返回有效下载地址（可能需要安全验证或登录）');
    }
    const entry = new DownloadEntry();
    entry.url = url;
    entry.headers = this.headers();
    return entry;
  }

  private async fetchDirJson(endpoint: string): Promise<ShareFile[]> {
    const fullUrl = endpoint.startsWith('http') ? endpoint : `${CtfileApi.WEB_API}${endpoint}`;
    const res = await HttpClient.send(HttpRequest.get(fullUrl, this.headers()));
    const data = JSON.parse(res.text) as CtGetDirResp;
    const rows = data.aaData ?? [];
    const list: ShareFile[] = [];
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      if (!Array.isArray(row) || row.length < 2) {
        continue;
      }
      const htmlCol = `${row[1] ?? ''}`;
      const name = htmlCol.replace(/<[^>]+>/g, '').trim();
      const hrefMatch = /href="([^"]+)"/i.exec(htmlCol);
      const href = hrefMatch !== null ? hrefMatch[1] : '';
      const isDir = href.indexOf('folder') >= 0 || htmlCol.indexOf('folder') >= 0;
      const idMatch = /(?:f=|d=|\/f\/|\/d\/)([A-Za-z0-9_-]+)/i.exec(href);
      const fid = idMatch !== null ? idMatch[1] : '';
      if (fid.length > 0 && name.length > 0) {
        const f = new ShareFile();
        f.fid = fid;
        f.name = name;
        f.isDir = isDir;
        list.push(f);
      }
    }
    return list;
  }

  private headers(): Record<string, string> {
    return {
      'User-Agent': CtfileApi.UA,
      'Referer': 'https://www.ctfile.com/'
    };
  }
}
