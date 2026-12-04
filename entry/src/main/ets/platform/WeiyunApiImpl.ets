/*
 * YunX (云析) 鸿蒙版 - 腾讯微云分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 weiyun.dart：
 * - POST https://www.weiyun.com/webapp/json/weiyunShareNoLogin/WeiyunShareView
 * - 取直链：POST WeiyunSharePartDownload / WeiyunShareDownload
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface WeiyunFileItem {
  file_id?: string;
  filename?: string;
  file_size?: number;
  pdir_key?: string;
  dir_key?: string;
}

interface WeiyunDirItem {
  dir_key?: string;
  dir_name?: string;
  pdir_key?: string;
}

interface WeiyunShareBody {
  share_name?: string;
  share_pwd?: string;
  pdir_key?: string;
  dir_list?: WeiyunDirItem[];
  file_list?: WeiyunFileItem[];
  cookie_name?: string;
  cookie_value?: string;
  download_url?: string;
  https_download_url?: string;
}

interface WeiyunRspBody {
  retcode?: number;
  retmsg?: string;
  RspMsg_body?: WeiyunShareBody;
}

interface WeiyunRespData {
  rsp_body?: WeiyunRspBody;
  retcode?: number;
  retmsg?: string;
}

interface WeiyunEnvelope {
  data?: WeiyunRespData;
}

export class WeiyunApi implements NetdiskApi {
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';
  private static readonly VIEW_URL: string =
    'https://www.weiyun.com/webapp/json/weiyunShareNoLogin/WeiyunShareView';
  private static readonly DL_URL: string =
    'https://www.weiyun.com/webapp/json/weiyunShareNoLogin/WeiyunSharePartDownload';

  platform(): SharePlatform {
    return SharePlatform.WEIYUN;
  }

  loginUrl(): string {
    return 'https://www.weiyun.com/';
  }

  cookieDomain(): string {
    return 'weiyun.com';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    return cookie.indexOf('p_skey=') >= 0 || cookie.indexOf('skey=') >= 0 ||
      cookie.indexOf('wy_uin=') >= 0 || cookie.indexOf('wx_openid=') >= 0 ||
      cookie.indexOf('openid=') >= 0 || cookie.indexOf('weiyun_') >= 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid = shareId.trim();
    const pwdId = `${sid}|${pwd.trim()}`;
    const body = this.buildReqJson(
      `{"share_key":"${sid}","share_pwd":"${pwd.trim()}","pdir_key":"","dir_key":"","get_abstract_url":true}`
    );
    const res = await HttpClient.send(HttpRequest.post(WeiyunApi.VIEW_URL, body, this.headers(cookie, sid)));
    const env = JSON.parse(res.text) as WeiyunEnvelope;
    const rsp = env.data?.rsp_body;
    if ((rsp?.retcode ?? -1) !== 0) {
      throw new Error(`微云：${rsp?.retmsg ?? '解析失败（请检查提取码或链接）'}`);
    }
    const sb = rsp?.RspMsg_body;
    const detail = new ShareDetail();
    detail.platform = SharePlatform.WEIYUN;
    detail.shareId = sid;
    detail.pwdId = `${sid}|${pwd.trim()}|${sb?.pdir_key ?? ''}`;
    detail.title = sb?.share_name ?? '腾讯微云分享';
    detail.files = this.mapItems(sb);
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const parts = pwdId.split('|');
    const pwd = parts.length > 1 ? parts[1] : '';
    const pdir = parts.length > 2 ? parts[2] : '';
    const body = this.buildReqJson(
      `{"share_key":"${shareId}","share_pwd":"${pwd}","pdir_key":"${pdir}","dir_key":"${dirId}","get_abstract_url":true}`
    );
    const res = await HttpClient.send(HttpRequest.post(WeiyunApi.VIEW_URL, body, this.headers(cookie, shareId)));
    const env = JSON.parse(res.text) as WeiyunEnvelope;
    const rsp = env.data?.rsp_body;
    if ((rsp?.retcode ?? -1) !== 0) {
      throw new Error(`微云：${rsp?.retmsg ?? '列目录失败'}`);
    }
    return this.mapItems(rsp?.RspMsg_body);
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const parts = pwdId.split('|');
    const pwd = parts.length > 1 ? parts[1] : '';
    const fp = fid.split('|');
    const fileId = fp[0];
    const pdirKey = fp.length > 1 ? fp[1] : (parts.length > 2 ? parts[2] : '');
    const body = this.buildReqJson(
      `{"share_key":"${shareId}","share_pwd":"${pwd}","file_id":"${fileId}","pdir_key":"${pdirKey}"}`
    );
    const res = await HttpClient.send(HttpRequest.post(WeiyunApi.DL_URL, body, this.headers(cookie, shareId)));
    const env = JSON.parse(res.text) as WeiyunEnvelope;
    const rsp = env.data?.rsp_body;
    const sb = rsp?.RspMsg_body;
    const dl = sb?.https_download_url ?? sb?.download_url ?? '';
    if (dl.length === 0) {
      throw new Error(`微云：${rsp?.retmsg ?? '获取下载直链失败（可能需要登录 QQ/微信微云）'}`);
    }
    const entry = new DownloadEntry();
    entry.url = dl;
    const dlCookie = sb?.cookie_name !== undefined && sb?.cookie_value !== undefined
      ? `${sb.cookie_name}=${sb.cookie_value}` : cookie;
    entry.headers = {
      'User-Agent': WeiyunApi.UA,
      'Referer': `https://share.weiyun.com/${shareId}`,
      'Cookie': dlCookie
    };
    return entry;
  }

  private mapItems(sb: WeiyunShareBody | undefined): ShareFile[] {
    const out: ShareFile[] = [];
    if (sb === undefined || sb === null) {
      return out;
    }
    const dirs = sb.dir_list ?? [];
    for (let i = 0; i < dirs.length; i++) {
      const d = dirs[i];
      const f = new ShareFile();
      f.fid = d.dir_key ?? '';
      f.name = d.dir_name ?? '文件夹';
      f.isDir = true;
      if (f.fid.length > 0) {
        out.push(f);
      }
    }
    const files = sb.file_list ?? [];
    for (let i = 0; i < files.length; i++) {
      const it = files[i];
      const f = new ShareFile();
      f.fid = `${it.file_id ?? ''}|${it.pdir_key ?? sb.pdir_key ?? ''}`;
      f.name = it.filename ?? '文件';
      f.isDir = false;
      f.size = it.file_size ?? 0;
      if ((it.file_id ?? '').length > 0) {
        out.push(f);
      }
    }
    return out;
  }

  private buildReqJson(innerBody: string): string {
    return `{"req_header":{"seq":1,"type":1,"cmd":12002,"appid":30013,"version":3},"req_body":{"ReqMsg_body":${innerBody}}}`;
  }

  private headers(cookie: string, shareId: string): Record<string, string> {
    const h: Record<string, string> = {
      'User-Agent': WeiyunApi.UA,
      'Referer': `https://share.weiyun.com/${shareId}`,
      'Origin': 'https://share.weiyun.com',
      'Content-Type': 'application/json;charset=UTF-8'
    };
    if (cookie.trim().length > 0) {
      h['Cookie'] = cookie;
    }
    return h;
  }
}
