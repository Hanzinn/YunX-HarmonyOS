/*
 * YunX (云析) 鸿蒙版 - 天翼云盘分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 tianyi.dart 实现：
 * - open/share/getShareInfoByCodeV2.action → listShareDir.action → getFileDownloadUrl.action
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface TianyiShareInfoResp {
  res_code?: number;
  res_message?: string;
  shareId?: number | string;
  shareMode?: number;
  needAccessCode?: number;
  fileId?: number | string;
  fileName?: string;
  isFolder?: boolean;
  fileSize?: number;
}

interface TianyiFileItem {
  id?: number | string;
  name?: string;
  size?: number;
}

interface TianyiFileListAO {
  folderList?: TianyiFileItem[];
  fileList?: TianyiFileItem[];
}

interface TianyiListResp {
  res_code?: number;
  res_message?: string;
  fileListAO?: TianyiFileListAO;
}

interface TianyiDownloadResp {
  res_code?: number;
  res_message?: string;
  fileDownloadUrl?: string;
}

export class TianyiApi implements NetdiskApi {
  private static readonly BASE: string = 'https://cloud.189.cn';
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';

  platform(): SharePlatform {
    return SharePlatform.TIANYI;
  }

  loginUrl(): string {
    return 'https://cloud.189.cn/web/login';
  }

  cookieDomain(): string {
    return 'cloud.189.cn';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    return cookie.indexOf('COOKIE_LOGIN_USER') >= 0 || cookie.trim().length > 20;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const code = shareId.trim();
    const infoUrl = `${TianyiApi.BASE}/api/open/share/getShareInfoByCodeV2.action?shareCode=${encodeURIComponent(code)}`;
    const res = await HttpClient.send(HttpRequest.get(infoUrl, this.headers(cookie)));
    const info = JSON.parse(res.text) as TianyiShareInfoResp;
    if ((info.res_code ?? 0) !== 0) {
      throw new Error(`天翼云盘：${info.res_message ?? '获取分享信息失败'}`);
    }
    const realShareId = `${info.shareId ?? ''}`;
    const shareMode = info.shareMode ?? 1;
    const rootFileId = `${info.fileId ?? ''}`;
    const pwdId = `${realShareId}|${shareMode}|${rootFileId}|${pwd.trim()}`;

    const detail = new ShareDetail();
    detail.platform = SharePlatform.TIANYI;
    detail.shareId = code;
    detail.pwdId = pwdId;
    detail.title = info.fileName ?? '天翼云盘分享';

    if (info.isFolder === false && rootFileId.length > 0) {
      const f = new ShareFile();
      f.fid = rootFileId;
      f.name = info.fileName ?? '文件';
      f.isDir = false;
      f.size = info.fileSize ?? 0;
      detail.files = [f];
      return detail;
    }

    detail.files = await this.listDir(code, pwdId, rootFileId, cookie);
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const parts = pwdId.split('|');
    const realShareId = parts.length > 0 ? parts[0] : '';
    const shareMode = parts.length > 1 ? parts[1] : '1';
    const rootFileId = parts.length > 2 ? parts[2] : '';
    const accessCode = parts.length > 3 ? parts[3] : '';
    const fid = dirId.length > 0 ? dirId : rootFileId;

    const url = `${TianyiApi.BASE}/api/open/share/listShareDir.action?pageNum=1&pageSize=100` +
      `&fileId=${encodeURIComponent(fid)}&shareDirFileId=${encodeURIComponent(rootFileId)}` +
      `&isFolder=true&shareId=${encodeURIComponent(realShareId)}&shareMode=${encodeURIComponent(shareMode)}` +
      `&iconOption=5&orderBy=lastOpTime&descending=true` +
      (accessCode.length > 0 ? `&accessCode=${encodeURIComponent(accessCode)}` : '');

    const res = await HttpClient.send(HttpRequest.get(url, this.headers(cookie)));
    const resp = JSON.parse(res.text) as TianyiListResp;
    if ((resp.res_code ?? 0) !== 0) {
      throw new Error(`天翼云盘：${resp.res_message ?? '获取目录失败（如需提取码请一并粘贴）'}`);
    }

    const out: ShareFile[] = [];
    const folders = resp.fileListAO?.folderList ?? [];
    for (let i = 0; i < folders.length; i++) {
      const it = folders[i];
      const f = new ShareFile();
      f.fid = `${it.id ?? ''}`;
      f.name = it.name ?? '';
      f.isDir = true;
      if (f.fid.length > 0 && f.name.length > 0) {
        out.push(f);
      }
    }
    const files = resp.fileListAO?.fileList ?? [];
    for (let i = 0; i < files.length; i++) {
      const it = files[i];
      const f = new ShareFile();
      f.fid = `${it.id ?? ''}`;
      f.name = it.name ?? '';
      f.isDir = false;
      f.size = it.size ?? 0;
      if (f.fid.length > 0 && f.name.length > 0) {
        out.push(f);
      }
    }
    return out;
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const parts = pwdId.split('|');
    const realShareId = parts.length > 0 ? parts[0] : '';
    const url = `${TianyiApi.BASE}/api/open/file/getFileDownloadUrl.action?fileId=${encodeURIComponent(fid)}` +
      `&dt=1&shareId=${encodeURIComponent(realShareId)}`;
    const res = await HttpClient.send(HttpRequest.get(url, this.headers(cookie)));
    const resp = JSON.parse(res.text) as TianyiDownloadResp;
    const dl = resp.fileDownloadUrl ?? '';
    if (dl.length === 0) {
      throw new Error(`天翼云盘：${resp.res_message ?? '获取下载直链失败（可能需要登录）'}`);
    }
    const entry = new DownloadEntry();
    entry.url = dl.startsWith('http://') ? `https://${dl.substring(7)}` : dl;
    entry.headers = {
      'User-Agent': TianyiApi.UA,
      'Referer': 'https://cloud.189.cn/'
    };
    return entry;
  }

  private headers(cookie: string): Record<string, string> {
    const h: Record<string, string> = {
      'User-Agent': TianyiApi.UA,
      'Referer': 'https://cloud.189.cn/',
      'Accept': 'application/json;charset=UTF-8'
    };
    if (cookie.trim().length > 0) {
      h['Cookie'] = cookie;
    }
    return h;
  }
}
