/*
 * YunX (云析) 鸿蒙版 - 小飞机网盘分享解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 feijipan.dart 实现：
 * - AES-128-ECB（密钥 dingHao-disk-app）加解密 downloadId 与 downUrl
 * - GET /ws/getUuid → POST /ws/recommend/list（根目录）→ POST /ws/share/list（子目录）
 * - GET /ws/file/redirect?downloadId=... 取直链
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface FeijipanUuidData {
  uuid?: string;
}

interface FeijipanUuidResp {
  code?: number;
  msg?: string;
  data?: FeijipanUuidData;
}

interface FeijipanItem {
  fileId?: number | string;
  folderId?: number | string;
  userId?: number | string;
  fileName?: string;
  folderName?: string;
  fileType?: number;
  fileSize?: number;
}

interface FeijipanListResp {
  code?: number;
  msg?: string;
  data?: FeijipanItem[];
  fileList?: FeijipanItem[];
}

interface FeijipanRedirectData {
  downUrl?: string;
}

interface FeijipanRedirectResp {
  code?: number;
  msg?: string;
  data?: FeijipanRedirectData;
}

export class FeijipanApi implements NetdiskApi {
  private static readonly API: string = 'https://api.feijipan.com';
  private static readonly AES_KEY: string = 'dingHao-disk-app';
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';
  private static cachedUuid: string = '';

  platform(): SharePlatform {
    return SharePlatform.FEIJIPAN;
  }

  loginUrl(): string {
    return 'https://www.feijipan.com/';
  }

  cookieDomain(): string {
    return 'feijipan.com';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    return cookie.trim().length > 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const sid = shareId.trim();
    if (sid.length === 0) {
      throw new Error('小飞机网盘分享标识为空');
    }
    const uuid = await this.getUuid();
    const pwdId = `${sid}|${pwd.trim()}|${uuid}`;
    const files = await this.listDir(sid, pwdId, '', cookie);
    const detail = new ShareDetail();
    detail.platform = SharePlatform.FEIJIPAN;
    detail.shareId = sid;
    detail.pwdId = pwdId;
    detail.title = `小飞机网盘 (${sid})`;
    detail.files = files;
    return detail;
  }

  async listDir(shareId: string, pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    const parts = pwdId.split('|');
    const code = parts.length > 1 ? parts[1] : '';
    const uuid = parts.length > 2 && parts[2].length > 0 ? parts[2] : await this.getUuid();
    const isRoot = dirId.length === 0;
    const path = isRoot ? '/ws/recommend/list' : '/ws/share/list';
    const url = `${FeijipanApi.API}${path}?devType=6&devModel=Chrome&uuid=${encodeURIComponent(uuid)}&extra=2`;
    const body = isRoot
      ? `{"shareId":"${shareId}","code":"${code}","offset":1,"limit":60}`
      : `{"shareId":"${shareId}","folderId":"${dirId}","code":"${code}","offset":1,"limit":60}`;

    const res = await HttpClient.send(HttpRequest.post(url, body, this.headers()));
    const resp = JSON.parse(res.text) as FeijipanListResp;
    if ((resp.code ?? -1) !== 200) {
      throw new Error(`小飞机网盘：${resp.msg ?? '获取文件列表失败'}`);
    }
    const items = resp.data ?? resp.fileList ?? [];
    const list: ShareFile[] = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      const isDir = it.folderId !== undefined && it.folderId !== null && `${it.folderId}`.length > 0 &&
        (it.fileId === undefined || it.fileId === null || it.fileType === 1);
      const f = new ShareFile();
      if (isDir) {
        f.fid = `${it.folderId ?? ''}`;
        f.name = it.folderName ?? it.fileName ?? '文件夹';
        f.isDir = true;
      } else {
        const uid = it.userId !== undefined && it.userId !== null ? `${it.userId}` : '0';
        f.fid = `${it.fileId ?? ''}|${uid}`;
        f.name = it.fileName ?? '文件';
        f.isDir = false;
        f.size = it.fileSize ?? 0;
      }
      if (f.fid.length > 0 && f.name.length > 0) {
        list.push(f);
      }
    }
    return list;
  }

  async getDownloadUrl(shareId: string, pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const parts = pwdId.split('|');
    const uuid = parts.length > 2 && parts[2].length > 0 ? parts[2] : await this.getUuid();
    const fp = fid.split('|');
    const fileId = fp[0];
    const userId = fp.length > 1 ? fp[1] : '0';
    const downloadId = await FeijipanApi.aesEncryptHex(`${fileId}|${userId}`);
    const url = `${FeijipanApi.API}/ws/file/redirect?downloadId=${encodeURIComponent(downloadId)}` +
      `&enable=1&devType=6&uuid=${encodeURIComponent(uuid)}`;
    const res = await HttpClient.send(HttpRequest.get(url, this.headers()));
    const resp = JSON.parse(res.text) as FeijipanRedirectResp;
    const rawDown = resp.data?.downUrl ?? '';
    if (rawDown.length === 0) {
      throw new Error(`小飞机网盘：${resp.msg ?? '获取直链失败'}`);
    }
    const finalUrl = rawDown.startsWith('http') ? rawDown : await FeijipanApi.aesDecryptHex(rawDown);
    const entry = new DownloadEntry();
    entry.url = finalUrl;
    entry.headers = this.headers();
    return entry;
  }

  private async getUuid(): Promise<string> {
    if (FeijipanApi.cachedUuid.length >= 8) {
      return FeijipanApi.cachedUuid;
    }
    const url = `${FeijipanApi.API}/ws/getUuid?devType=6&devModel=Chrome&extra=2`;
    const res = await HttpClient.send(HttpRequest.get(url, this.headers()));
    const resp = JSON.parse(res.text) as FeijipanUuidResp;
    const uuid = resp.data?.uuid ?? '';
    if (uuid.length >= 8) {
      FeijipanApi.cachedUuid = uuid;
      return uuid;
    }
    return `yunx_${Date.now()}`;
  }

  private headers(): Record<string, string> {
    return {
      'User-Agent': FeijipanApi.UA,
      'Referer': 'https://www.feijipan.com/',
      'Origin': 'https://www.feijipan.com',
      'Content-Type': 'application/json'
    };
  }

  private static keyBytes(): Uint8Array {
    const arr = new Uint8Array(16);
    for (let i = 0; i < 16; i++) {
      arr[i] = FeijipanApi.AES_KEY.charCodeAt(i) & 0xff;
    }
    return arr;
  }

  private static async aesEncryptHex(plain: string): Promise<string> {
    const symKeyGen = cryptoFramework.createSymKeyGenerator('AES128');
    const symKey = await symKeyGen.convertKey({ data: FeijipanApi.keyBytes() });
    const cipher = cryptoFramework.createCipher('AES128|ECB|PKCS7');
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, null);
    const bytes = new Uint8Array(plain.length);
    for (let i = 0; i < plain.length; i++) {
      bytes[i] = plain.charCodeAt(i) & 0xff;
    }
    const out = await cipher.doFinal({ data: bytes });
    let hex = '';
    for (let i = 0; i < out.data.length; i++) {
      hex += out.data[i].toString(16).padStart(2, '0');
    }
    return hex;
  }

  private static async aesDecryptHex(hex: string): Promise<string> {
    const clean = hex.trim();
    const bytes = new Uint8Array(clean.length / 2);
    for (let i = 0; i < bytes.length; i++) {
      bytes[i] = Number.parseInt(clean.substring(i * 2, i * 2 + 2), 16) & 0xff;
    }
    const symKeyGen = cryptoFramework.createSymKeyGenerator('AES128');
    const symKey = await symKeyGen.convertKey({ data: FeijipanApi.keyBytes() });
    const cipher = cryptoFramework.createCipher('AES128|ECB|PKCS7');
    await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, null);
    const out = await cipher.doFinal({ data: bytes });
    let text = '';
    for (let i = 0; i < out.data.length; i++) {
      text += String.fromCharCode(out.data[i]);
    }
    return text;
  }
}
