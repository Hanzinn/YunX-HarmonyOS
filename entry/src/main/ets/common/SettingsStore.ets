/*
 * YunX (云析) 鸿蒙版 - 设置与账号存储
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端 SettingsRepository + 各平台账号 DAO 的职责：
 * - 设置项（并发、保存目录、代理、主题）保存在 preferences；
 * - 平台 Cookie 保存在 preferences 的独立键，键名为 account.<platform>.cookie；
 * - 只落在应用私有沙箱，不进云备份。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Log } from '../common/Log';
import { SharePlatform } from '../model/Platform';
import { VideoPlatform } from '../platform/NetdiskApi';

const STORE_NAME = 'yunx_settings';

export class SettingsStore {
  private static instance: SettingsStore | null = null;
  private store: preferences.Preferences | null = null;

  /** 下载分片并发上限（对齐 Android 端 32 上限） */
  concurrency: number = 1;
  /** 单分片大小（字节），默认 2MB */
  chunkSize: number = 1 * 1024 * 1024;
  /** 保存目录（应用沙箱内绝对路径） */
  saveDir: string = '';
  proxyHost: string = '';
  proxyPort: number = 0;
  /** 复制分享链接回调提示 */
  clipboardDetect: boolean = true;
  /** 外观主题：system / light / dark */
  themeMode: string = 'system';
  /** GitHub 下载加速前缀（空串表示直连） */
  githubMirror: string = '';

  static get(): SettingsStore {
    if (SettingsStore.instance === null) {
      SettingsStore.instance = new SettingsStore();
    }
    return SettingsStore.instance;
  }

  init(context: common.UIAbilityContext): void {
    if (this.store !== null) {
      return;
    }
    const options: preferences.Options = { name: STORE_NAME };
    this.store = preferences.getPreferencesSync(context, options);
    const defaultDir = `${context.filesDir}/Download`;
    this.saveDir = this.store.getSync('save_dir', defaultDir) as string;
    if (this.saveDir.length === 0) {
      this.saveDir = defaultDir;
    }
    this.concurrency = this.store.getSync('concurrency', 1) as number;
    this.chunkSize = this.store.getSync('chunk_size_v2', 1 * 1024 * 1024) as number;
    this.proxyHost = this.store.getSync('proxy_host', '') as string;
    this.proxyPort = this.store.getSync('proxy_port', 0) as number;
    this.clipboardDetect = this.store.getSync('clipboard_detect', true) as boolean;
    this.themeMode = this.store.getSync('theme_mode', 'system') as string;
    if (this.themeMode !== 'light' && this.themeMode !== 'dark' && this.themeMode !== 'system') {
      this.themeMode = 'system';
    }
    this.githubMirror = this.store.getSync('github_mirror', '') as string;
    if (this.concurrency < 1) {
      this.concurrency = 1;
    }
    if (this.concurrency > 32) {
      this.concurrency = 32;
    }
  }

  save(): void {
    const s = this.store;
    if (s === null) {
      return;
    }
    s.putSync('save_dir', this.saveDir);
    s.putSync('concurrency', this.concurrency);
    s.putSync('chunk_size_v2', this.chunkSize);
    s.putSync('proxy_host', this.proxyHost);
    s.putSync('proxy_port', this.proxyPort);
    s.putSync('clipboard_detect', this.clipboardDetect);
    s.putSync('theme_mode', this.themeMode);
    s.putSync('github_mirror', this.githubMirror);
    s.flush();
  }

  /** 读取某平台 Cookie；未登录返回空串 */
  getCookie(platform: SharePlatform): string {
    if (this.store === null) {
      return '';
    }
    return this.store.getSync(`account.${platform}.cookie`, '') as string;
  }

  setCookie(platform: SharePlatform, cookie: string): void {
    if (this.store === null) {
      return;
    }
    this.store.putSync(`account.${platform}.cookie`, cookie);
    this.store.flush();
  }

  clearCookie(platform: SharePlatform): void {
    this.setCookie(platform, '');
  }

  /** 视频平台 Cookie（B 站 / 小红书 / Pixiv 等） */
  getVideoCookie(platform: VideoPlatform): string {
    if (this.store === null) {
      return '';
    }
    return this.store.getSync(`video.${platform}.cookie`, '') as string;
  }

  setVideoCookie(platform: VideoPlatform, cookie: string): void {
    if (this.store === null) {
      return;
    }
    this.store.putSync(`video.${platform}.cookie`, cookie);
    this.store.flush();
  }

  /** 通用字符串读写，供下载任务表等模块使用 */
  getString(key: string, def: string): string {
    if (this.store === null) {
      return def;
    }
    try {
      return this.store.getSync(key, def) as string;
    } catch (e) {
      Log.warn(`读取 ${key} 失败`);
      return def;
    }
  }

  putString(key: string, value: string): void {
    if (this.store === null) {
      return;
    }
    this.store.putSync(key, value);
    this.store.flush();
  }
}
