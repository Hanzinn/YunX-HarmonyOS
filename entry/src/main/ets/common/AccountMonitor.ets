/*
 * YunX (云析) 鸿蒙版 - 账号登录态自动监测
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 职责：
 * - 启动/回前台/进入账号中心时，对已保存凭据的网盘平台并发调用 checkLogin()；
 * - 记录每个平台的最新校验状态（valid / invalid / checking / unknown），
 *   并将失效数量同步到 AppStorage('accountInvalidCount') 供「我的 / 账号中心」提示。
 */

import { SharePlatform, platformDisplayName } from '../model/Platform';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { SettingsStore } from './SettingsStore';
import { Log } from './Log';

export type AccountCheckState = 'unknown' | 'checking' | 'valid' | 'invalid';

export class AccountCheckSummary {
  total: number = 0;
  invalid: number = 0;
}

/** 自动检测最小间隔：10 分钟，避免频繁打平台接口 */
const AUTO_CHECK_INTERVAL_MS: number = 10 * 60 * 1000;

export class AccountMonitor {
  private static instance: AccountMonitor | null = null;
  private states: Map<SharePlatform, AccountCheckState> = new Map<SharePlatform, AccountCheckState>();
  private lastCheckAt: number = 0;
  private running: boolean = false;

  static get(): AccountMonitor {
    if (AccountMonitor.instance === null) {
      AccountMonitor.instance = new AccountMonitor();
    }
    return AccountMonitor.instance;
  }

  stateOf(platform: SharePlatform): AccountCheckState {
    return this.states.get(platform) ?? 'unknown';
  }

  markValid(platform: SharePlatform): void {
    this.states.set(platform, 'valid');
    this.publish();
  }

  clearStatus(platform: SharePlatform): void {
    this.states.delete(platform);
    this.publish();
  }

  isChecking(): boolean {
    return this.running;
  }

  /** 对所有已保存凭据的网盘平台做一次在线校验 */
  async checkAll(force: boolean = false): Promise<AccountCheckSummary> {
    const summary = new AccountCheckSummary();
    if (this.running) {
      return summary;
    }
    const now: number = Date.now();
    if (!force && this.lastCheckAt > 0 && now - this.lastCheckAt < AUTO_CHECK_INTERVAL_MS) {
      summary.total = this.loggedCount();
      summary.invalid = AppStorage.get<number>('accountInvalidCount') ?? 0;
      return summary;
    }
    const platforms: SharePlatform[] = PlatformRegistry.allPlatforms();
    const targets: SharePlatform[] = [];
    for (let i = 0; i < platforms.length; i++) {
      const p = platforms[i];
      if (SettingsStore.get().getCookie(p).length > 0 && PlatformRegistry.apiFor(p) !== null) {
        targets.push(p);
        this.states.set(p, 'checking');
      }
    }
    if (targets.length === 0) {
      this.lastCheckAt = now;
      this.publish();
      return summary;
    }
    this.running = true;
    this.publish();

    try {
      const jobs: Promise<void>[] = targets.map((p: SharePlatform) => this.checkOne(p));
      await Promise.all(jobs);
      this.lastCheckAt = Date.now();
    } finally {
      this.running = false;
      this.publish();
    }
    summary.total = targets.length;
    summary.invalid = AppStorage.get<number>('accountInvalidCount') ?? 0;
    return summary;
  }

  private loggedCount(): number {
    let count: number = 0;
    const platforms: SharePlatform[] = PlatformRegistry.allPlatforms();
    for (let i = 0; i < platforms.length; i++) {
      const p = platforms[i];
      if (SettingsStore.get().getCookie(p).length > 0 && PlatformRegistry.apiFor(p) !== null) {
        count++;
      }
    }
    return count;
  }

  private async checkOne(platform: SharePlatform): Promise<void> {
    const cookie: string = SettingsStore.get().getCookie(platform);
    if (cookie.length === 0) {
      this.states.delete(platform);
      return;
    }
    const api = PlatformRegistry.apiFor(platform);
    if (api === null) {
      this.states.set(platform, 'valid');
      return;
    }
    try {
      const ok: boolean = await api.checkLogin(cookie);
      if (ok) {
        this.states.set(platform, 'valid');
      } else if (platform === SharePlatform.XUNLEI) {
        // 迅雷 access_token 会被网页端自动刷新：本地保存的快照过期时接口回 401，
        // 但网页仍是登录状态（打开登录页会自动抓到新 token）。这里单列为待验证，
        // 不当作真的失效，也不计入「N 个账号已失效」提示。
        this.states.set(platform, 'unknown');
        Log.warn('迅雷登录态暂时无法确认：本地 token 可能已被网页刷新，打开登录页可自动更新');
      } else {
        this.states.set(platform, 'invalid');
        Log.warn(`${platformDisplayName(platform)} 登录态已失效`);
      }
    } catch (_e) {
      // 网络异常时不误判为失效，保留 unknown 避免打扰用户
      this.states.set(platform, 'unknown');
    }
  }

  private publish(): void {
    let invalidCount: number = 0;
    const platforms: SharePlatform[] = PlatformRegistry.allPlatforms();
    for (let i = 0; i < platforms.length; i++) {
      const p = platforms[i];
      if (SettingsStore.get().getCookie(p).length > 0 && this.states.get(p) === 'invalid') {
        invalidCount++;
      }
    }
    AppStorage.setOrCreate('accountInvalidCount', invalidCount);
    const tick: number = (AppStorage.get<number>('accountStatusTick') ?? 0) + 1;
    AppStorage.setOrCreate('accountStatusTick', tick);
  }
}
