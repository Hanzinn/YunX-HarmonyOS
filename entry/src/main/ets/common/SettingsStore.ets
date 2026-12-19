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
import { fileUri, picker } from '@kit.CoreFileKit';
import { Log } from '../common/Log';
import { SharePlatform } from '../model/Platform';
import { VideoPlatform } from '../platform/NetdiskApi';

const STORE_NAME = 'yunx_settings';

export class SettingsStore {
  private static instance: SettingsStore | null = null;
  private store: preferences.Preferences | null = null;

  /** 下载分片并发上限（对齐 Android 端 32 上限，默认 16 并发） */
  concurrency: number = 16;
  /** 单分片大小（字节），默认 1MB，兼顾高吞吐与进度刷新 */
  chunkSize: number = 1024 * 1024;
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
  private publicDirPrompted: boolean = false;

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
    } else if (this.saveDir.indexOf('com.yunx.app/YunX') >= 0) {
      this.saveDir = this.saveDir.replace(/\/YunX$/, '');
      this.store.putSync('save_dir', this.saveDir);
      this.store.flush();
    }
    this.concurrency = this.store.getSync('concurrency_v3', 16) as number;
    this.chunkSize = this.store.getSync('chunk_size_v4', 1024 * 1024) as number;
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
    s.putSync('concurrency_v3', this.concurrency);
    s.putSync('chunk_size_v4', this.chunkSize);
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
    const v = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
    AppStorage.setOrCreate('accountVersion', v);
  }

  /**
   * 静默更新凭据（自动刷新 token 用）：持久化但不递增 accountVersion，
   * 避免刷新 token 反过来触发页面重载/再次请求形成循环。
   */
  updateCookieQuiet(platform: SharePlatform, cookie: string): void {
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
    const v = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
    AppStorage.setOrCreate('accountVersion', v);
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

  /** 当前保存目录是否已指向系统公共 Download/com.yunx.app 目录 */
  isPublicDownloadDir(): boolean {
    return this.saveDir.indexOf('/data/storage/') < 0 && this.saveDir.indexOf('Download') >= 0;
  }

  /**
   * 首次进入自动授权系统公共 `Download/com.yunx.app` 目录（若尚未授权）。
   */
  async ensurePublicDownloadDir(context: common.UIAbilityContext): Promise<void> {
    if (this.isPublicDownloadDir() || this.publicDirPrompted) {
      return;
    }
    this.publicDirPrompted = true;
    try {
      await this.authorizePublicDownloadDir(context);
    } catch (e) {
      const err = e as Error;
      Log.warn(`自动授权公共下载目录失败，继续使用沙箱目录：${err.message}`);
    }
  }

  /**
   * 打开系统文件管理器让用户自定义选择保存目录；
   * 若当前设备不支持文件夹选择能力，则回退为系统公共 Download/com.yunx.app 目录授权。
   */
  async pickCustomDownloadDir(context: common.UIAbilityContext): Promise<string> {
    try {
      const opts = new picker.DocumentSelectOptions();
      opts.selectMode = picker.DocumentSelectMode.FOLDER;
      opts.maxSelectNumber = 1;
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris: string[] = await documentPicker.select(opts);
      if (uris.length === 0) {
        return '';
      }
      const chosen = new fileUri.FileUri(uris[0]).path.replace(/\/+$/, '');
      if (chosen.length > 0) {
        this.saveDir = chosen;
        this.save();
      }
      return chosen;
    } catch (e) {
      const err = e as Error;
      Log.warn(`文件夹选择器不可用，回退公共 Download 目录授权：${err.message}`);
      return await this.authorizePublicDownloadDir(context);
    }
  }

  /**
   * 通过系统 DocumentPickerMode.DOWNLOAD 授权访问用户公共 `Download/com.yunx.app` 目录。
   */
  async authorizePublicDownloadDir(context: common.UIAbilityContext): Promise<string> {
    const opts = new picker.DocumentSaveOptions();
    opts.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const documentPicker = new picker.DocumentViewPicker(context);
    const uris: string[] = await documentPicker.save(opts);
    if (uris.length === 0) {
      return '';
    }
    const basePath = new fileUri.FileUri(uris[0]).path.replace(/\/+$/, '');
    this.saveDir = basePath;
    this.save();
    return basePath;
  }
}
