/*
 * YunX (云析) 鸿蒙版 - HLS (.m3u8) 下载器
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 data/download/HlsDownloader.kt：
 * - 支持 Master Playlist（自动选最高码率流）与 Media Playlist；
 * - 支持 #EXT-X-MAP（fMP4 初始化段）与 #EXT-X-KEY:METHOD=AES-128（CBC 解密）；
 * - 按分片顺序下载并写入目标文件，支持暂停中断与实时速度/进度回调。
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Log } from '../common/Log';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';

export interface HlsProgressCallback {
  onProgress: (bytesAdded: number, segmentIndex: number, totalSegments: number) => void;
  isAborted: () => boolean;
}

class HlsKeyInfo {
  method: string = 'NONE';
  uri: string = '';
  ivHex: string = '';
  keyBytes: Uint8Array | null = null;
}

class HlsSegment {
  url: string = '';
  key: HlsKeyInfo | null = null;
  seq: number = 0;
}

class HlsMediaPlaylist {
  initUrl: string = '';
  segments: HlsSegment[] = [];
}

export class HlsDownloader {
  static isHlsUrl(url: string): boolean {
    const clean = url.split('?')[0].split('#')[0].toLowerCase();
    return clean.endsWith('.m3u8');
  }

  /**
   * 下载 HLS 流到 savePath。
   * 返回最终写入的总字节数；若被外部中止则返回当前已写字节。
   */
  static async download(
    m3u8Url: string,
    headers: Record<string, string>,
    savePath: string,
    cb: HlsProgressCallback
  ): Promise<number> {
    Log.info(`[HLS] 开始解析播放列表：${m3u8Url}`);
    const firstText = await HlsDownloader.fetchText(m3u8Url, headers);
    let mediaUrl = m3u8Url;
    let mediaText = firstText;

    if (firstText.indexOf('#EXT-X-STREAM-INF') >= 0) {
      const best = HlsDownloader.pickBestVariant(firstText, m3u8Url);
      if (best.length === 0) {
        throw new Error('HLS 主播放列表里没有可用的清晰度流');
      }
      mediaUrl = best;
      Log.info(`[HLS] 选择最高码率流：${mediaUrl}`);
      mediaText = await HlsDownloader.fetchText(mediaUrl, headers);
    }

    const playlist = HlsDownloader.parseMediaPlaylist(mediaText, mediaUrl);
    if (playlist.segments.length === 0) {
      throw new Error('HLS 播放列表里没有媒体分片');
    }
    Log.info(`[HLS] 共 ${playlist.segments.length} 个分片，init=${playlist.initUrl.length > 0 ? '有' : '无'}`);

    const file = fs.openSync(savePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    let written = 0;
    const keyCache: Map<string, Uint8Array> = new Map<string, Uint8Array>();

    try {
      if (playlist.initUrl.length > 0) {
        if (cb.isAborted()) {
          return written;
        }
        const initBuf = await HlsDownloader.fetchBytes(playlist.initUrl, headers);
        fs.writeSync(file.fd, initBuf);
        written += initBuf.byteLength;
        cb.onProgress(initBuf.byteLength, 0, playlist.segments.length);
      }

      for (let i = 0; i < playlist.segments.length; i++) {
        if (cb.isAborted()) {
          Log.info(`[HLS] 已暂停于分片 ${i}/${playlist.segments.length}`);
          return written;
        }
        const seg = playlist.segments[i];
        let segBuf = await HlsDownloader.fetchBytes(seg.url, headers);
        if (seg.key !== null && seg.key.method === 'AES-128' && seg.key.uri.length > 0) {
          let keyBytes = keyCache.get(seg.key.uri);
          if (keyBytes === undefined) {
            const rawKey = await HlsDownloader.fetchBytes(seg.key.uri, headers);
            keyBytes = new Uint8Array(rawKey);
            keyCache.set(seg.key.uri, keyBytes);
          }
          const ivBytes = HlsDownloader.resolveIv(seg.key.ivHex, seg.seq);
          segBuf = await HlsDownloader.decryptAes128Cbc(segBuf, keyBytes, ivBytes);
        }
        fs.writeSync(file.fd, segBuf);
        written += segBuf.byteLength;
        cb.onProgress(segBuf.byteLength, i + 1, playlist.segments.length);
      }
      Log.info(`[HLS] 下载完成，总计 ${written} 字节`);
      return written;
    } finally {
      try {
        fs.closeSync(file);
      } catch (e) {
        // 忽略
      }
    }
  }

  private static async fetchText(url: string, headers: Record<string, string>): Promise<string> {
    const req = HttpRequest.get(url, headers);
    const res: HttpResponse = await HttpClient.send(req);
    if (!res.ok()) {
      throw new Error(`HLS 请求失败 HTTP ${res.status}`);
    }
    return res.text;
  }

  private static async fetchBytes(url: string, headers: Record<string, string>): Promise<ArrayBuffer> {
    const req = HttpRequest.get(url, headers);
    req.expectBuffer = true;
    req.readTimeout = 45000;
    const res: HttpResponse = await HttpClient.send(req);
    if (!res.ok()) {
      throw new Error(`HLS 分片请求失败 HTTP ${res.status}`);
    }
    return res.bytes;
  }

  private static pickBestVariant(m3u8: string, baseUrl: string): string {
    const lines = m3u8.split(/\r?\n/);
    let bestBw = -1;
    let bestUrl = '';
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        const bwMatch = line.match(/BANDWIDTH=(\d+)/i);
        const bw = bwMatch !== null ? Number.parseInt(bwMatch[1], 10) : 0;
        let nextIdx = i + 1;
        while (nextIdx < lines.length) {
          const cand = lines[nextIdx].trim();
          if (cand.length > 0 && !cand.startsWith('#')) {
            if (bw >= bestBw) {
              bestBw = bw;
              bestUrl = HlsDownloader.resolveUrl(baseUrl, cand);
            }
            break;
          }
          nextIdx++;
        }
      }
    }
    return bestUrl;
  }

  private static parseMediaPlaylist(m3u8: string, baseUrl: string): HlsMediaPlaylist {
    const result = new HlsMediaPlaylist();
    const lines = m3u8.split(/\r?\n/);
    let currentKey: HlsKeyInfo | null = null;
    let mediaSeq = 0;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        const val = Number.parseInt(line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim(), 10);
        if (!Number.isNaN(val)) {
          mediaSeq = val;
        }
        continue;
      }
      if (line.startsWith('#EXT-X-MAP:')) {
        const uri = HlsDownloader.extractAttr(line, 'URI');
        if (uri.length > 0) {
          result.initUrl = HlsDownloader.resolveUrl(baseUrl, uri);
        }
        continue;
      }
      if (line.startsWith('#EXT-X-KEY:')) {
        const method = HlsDownloader.extractAttr(line, 'METHOD').toUpperCase();
        if (method === 'NONE' || method.length === 0) {
          currentKey = null;
        } else {
          const k = new HlsKeyInfo();
          k.method = method;
          const uri = HlsDownloader.extractAttr(line, 'URI');
          k.uri = uri.length > 0 ? HlsDownloader.resolveUrl(baseUrl, uri) : '';
          k.ivHex = HlsDownloader.extractAttr(line, 'IV');
          currentKey = k;
        }
        continue;
      }
      if (line.startsWith('#')) {
        continue;
      }
      const seg = new HlsSegment();
      seg.url = HlsDownloader.resolveUrl(baseUrl, line);
      seg.key = currentKey;
      seg.seq = mediaSeq + result.segments.length;
      result.segments.push(seg);
    }
    return result;
  }

  private static extractAttr(line: string, key: string): string {
    const reQuoted = new RegExp(`${key}="([^"]*)"`, 'i');
    const m1 = line.match(reQuoted);
    if (m1 !== null && m1.length > 1) {
      return m1[1];
    }
    const reBare = new RegExp(`${key}=([^,\\s]+)`, 'i');
    const m2 = line.match(reBare);
    if (m2 !== null && m2.length > 1) {
      return m2[1];
    }
    return '';
  }

  static resolveUrl(baseUrl: string, rel: string): string {
    if (rel.startsWith('http://') || rel.startsWith('https://')) {
      return rel;
    }
    const schemeEnd = baseUrl.indexOf('://');
    if (schemeEnd < 0) {
      return rel;
    }
    const hostStart = schemeEnd + 3;
    const pathStart = baseUrl.indexOf('/', hostStart);
    const origin = pathStart >= 0 ? baseUrl.substring(0, pathStart) : baseUrl;
    if (rel.startsWith('//')) {
      return `${baseUrl.substring(0, schemeEnd + 1)}${rel}`;
    }
    if (rel.startsWith('/')) {
      return `${origin}${rel}`;
    }
    const cleanBase = baseUrl.split('?')[0].split('#')[0];
    const lastSlash = cleanBase.lastIndexOf('/');
    const dir = lastSlash >= hostStart ? cleanBase.substring(0, lastSlash + 1) : `${origin}/`;
    return `${dir}${rel}`;
  }

  private static resolveIv(ivHex: string, seq: number): Uint8Array {
    const iv = new Uint8Array(16);
    if (ivHex.length > 0) {
      const hex = ivHex.startsWith('0x') || ivHex.startsWith('0X') ? ivHex.substring(2) : ivHex;
      const padded = hex.padStart(32, '0').slice(-32);
      for (let i = 0; i < 16; i++) {
        iv[i] = Number.parseInt(padded.substring(i * 2, i * 2 + 2), 16) & 0xff;
      }
      return iv;
    }
    // 默认使用分片序号作为大端 16 字节 IV
    let v = seq;
    for (let i = 15; i >= 8 && v > 0; i--) {
      iv[i] = v & 0xff;
      v = Math.floor(v / 256);
    }
    return iv;
  }

  private static async decryptAes128Cbc(
    data: ArrayBuffer,
    keyBytes: Uint8Array,
    ivBytes: Uint8Array
  ): Promise<ArrayBuffer> {
    const symKeyGen = cryptoFramework.createSymKeyGenerator('AES128');
    const symKey = await symKeyGen.convertKey({ data: keyBytes });
    const cipher = cryptoFramework.createCipher('AES128|CBC|PKCS7');
    const params: cryptoFramework.IvParamsSpec = {
      algName: 'IvParamsSpec',
      iv: { data: ivBytes }
    };
    await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, params);
    const out = await cipher.doFinal({ data: new Uint8Array(data) });
    return out.data.buffer.slice(out.data.byteOffset, out.data.byteOffset + out.data.byteLength);
  }
}
