/*
 * YunX (云析) 鸿蒙版 - 解析历史与书签存储
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端 BookmarkDao + BookmarkScreen：
 * 自动记录成功解析的网盘/视频链接，支持收藏（星标）与删除。
 */

import { SettingsStore } from './SettingsStore';

const BOOKMARKS_KEY = 'yunx_bookmarks_v1';
const MAX_BOOKMARKS = 50;

export class BookmarkItem {
  id: string = '';
  url: string = '';
  pwd: string = '';
  title: string = '';
  platformName: string = '';
  starred: boolean = false;
  updatedAt: number = 0;
}

interface RawBookmark {
  id?: string;
  url?: string;
  pwd?: string;
  title?: string;
  platformName?: string;
  starred?: boolean;
  updatedAt?: number;
}

export class BookmarkStore {
  private static instance: BookmarkStore | null = null;
  private items: BookmarkItem[] = [];
  private loaded: boolean = false;

  static get(): BookmarkStore {
    if (BookmarkStore.instance === null) {
      BookmarkStore.instance = new BookmarkStore();
    }
    return BookmarkStore.instance;
  }

  load(): BookmarkItem[] {
    if (this.loaded) {
      return this.items.slice(0);
    }
    this.loaded = true;
    const raw = SettingsStore.get().getString(BOOKMARKS_KEY, '[]');
    try {
      const parsed = JSON.parse(raw) as RawBookmark[];
      if (Array.isArray(parsed)) {
        const list: BookmarkItem[] = [];
        for (let i = 0; i < parsed.length; i++) {
          const r = parsed[i];
          if (r.url !== undefined && r.url.length > 0) {
            const item = new BookmarkItem();
            item.id = r.id ?? `${Date.now()}_${i}`;
            item.url = r.url;
            item.pwd = r.pwd ?? '';
            item.title = r.title ?? r.url;
            item.platformName = r.platformName ?? '';
            item.starred = r.starred === true;
            item.updatedAt = typeof r.updatedAt === 'number' ? r.updatedAt : 0;
            list.push(item);
          }
        }
        this.items = list;
      }
    } catch (e) {
      this.items = [];
    }
    return this.items.slice(0);
  }

  list(): BookmarkItem[] {
    return this.load();
  }

  record(url: string, title: string, platformName: string, pwd: string = ''): void {
    const cleanUrl = url.trim();
    if (cleanUrl.length === 0) {
      return;
    }
    this.load();
    let existingStarred = false;
    let existingPwd = '';
    const next: BookmarkItem[] = [];
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].url === cleanUrl) {
        existingStarred = this.items[i].starred;
        existingPwd = this.items[i].pwd;
      } else {
        next.push(this.items[i]);
      }
    }
    const item = new BookmarkItem();
    item.id = `bm_${Date.now()}`;
    item.url = cleanUrl;
    item.pwd = pwd.trim().length > 0 ? pwd.trim() : existingPwd;
    item.title = title.length > 0 ? title : cleanUrl;
    item.platformName = platformName;
    item.starred = existingStarred;
    item.updatedAt = Date.now();
    next.unshift(item);

    // 保留全部星标 + 最新未星标，上限 MAX_BOOKMARKS
    if (next.length > MAX_BOOKMARKS) {
      const trimmed: BookmarkItem[] = [];
      for (let i = 0; i < next.length; i++) {
        if (next[i].starred || trimmed.length < MAX_BOOKMARKS) {
          trimmed.push(next[i]);
        }
      }
      this.items = trimmed;
    } else {
      this.items = next;
    }
    this.save();
  }

  toggleStar(id: string): void {
    this.load();
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].id === id) {
        this.items[i].starred = !this.items[i].starred;
        break;
      }
    }
    this.save();
  }

  remove(id: string): void {
    this.load();
    this.items = this.items.filter((item) => item.id !== id);
    this.save();
  }

  clearUnstarred(): void {
    this.load();
    this.items = this.items.filter((item) => item.starred);
    this.save();
  }

  private save(): void {
    SettingsStore.get().putString(BOOKMARKS_KEY, JSON.stringify(this.items));
  }
}
