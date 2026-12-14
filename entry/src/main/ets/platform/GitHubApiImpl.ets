/*
 * YunX (云析) 鸿蒙版 - GitHub 链接解析实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 移植自 Android 端 GitHubLinkParser.kt + GitHubApi.kt：
 * - 支持文件直链（raw.githubusercontent.com / releases/download / github raw）；
 * - 支持仓库链接（展示 Releases + 仓库根目录文件 + 源码 ZIP，支持逐级进入目录）；
 * - 支持用户/组织主页（列出公开仓库，点击进入）。
 */

import { SettingsStore } from '../common/SettingsStore';
import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';

interface GhRepoInfo {
  name?: string;
  full_name?: string;
  description?: string | null;
  default_branch?: string;
}

interface GhContentItem {
  name?: string;
  path?: string;
  type?: string;
  size?: number;
  download_url?: string | null;
}

interface GhAsset {
  name?: string;
  size?: number;
  browser_download_url?: string;
}

interface GhRelease {
  tag_name?: string;
  name?: string | null;
  assets?: GhAsset[];
}

export class GitHubApi implements NetdiskApi {
  private static readonly API_BASE: string = 'https://api.github.com';
  private static readonly UA: string = 'YunX-HarmonyOS/1.0';
  private static readonly SPECIAL_PATHS: string[] = [
    'features', 'topics', 'trending', 'collections', 'events', 'sponsors',
    'about', 'pricing', 'login', 'signup', 'join', 'marketplace', 'explore',
    'notifications', 'settings', 'new', 'orgs', 'sites', 'customer-stories',
    'team', 'enterprise', 'readme', 'contact', 'security', 'resources'
  ];

  /** fid → 直链 URL 缓存，供 getDownloadUrl 复用 */
  private static urlCache: Map<string, string> = new Map<string, string>();
  private static sizeCache: Map<string, number> = new Map<string, number>();
  private static nameCache: Map<string, string> = new Map<string, string>();

  platform(): SharePlatform {
    return SharePlatform.GITHUB;
  }

  loginUrl(): string {
    return 'https://github.com/login';
  }

  cookieDomain(): string {
    return 'github.com';
  }

  async checkLogin(cookie: string): Promise<boolean> {
    if (cookie.trim().length === 0) {
      return false;
    }
    if (cookie.startsWith('ghp_') || cookie.startsWith('github_pat_')) {
      try {
        const res = await this.apiGet(`${GitHubApi.API_BASE}/user`, cookie);
        return res.ok();
      } catch (e) {
        return false;
      }
    }
    return cookie.indexOf('logged_in=yes') >= 0 || cookie.indexOf('user_session=') >= 0;
  }

  async resolveShare(shareId: string, pwd: string, cookie: string): Promise<ShareDetail> {
    const url = shareId.trim();

    // 1) 直链：raw.githubusercontent.com/{owner}/{repo}/{branch}/{path}
    let m = /raw\.githubusercontent\.com\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)\/[^/]+\/(.+)/i.exec(url);
    if (m !== null) {
      const name = this.fileNameOf(m[3]);
      if (name.length > 0) {
        return this.singleFileDetail(url, name, `${m[1]}/${m[2]}`);
      }
    }

    // 2) Releases 下载直链
    m = /github\.com\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)\/releases\/download\/[^/]+\/(.+)/i.exec(url);
    if (m !== null) {
      const name = this.fileNameOf(m[3]);
      if (name.length > 0) {
        return this.singleFileDetail(url, name, `${m[1]}/${m[2]}`);
      }
    }

    // 3) github.com/{owner}/{repo}/raw/{branch}/{path}
    m = /github\.com\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)\/raw\/[^/]+\/(.+)/i.exec(url);
    if (m !== null) {
      const name = this.fileNameOf(m[3]);
      if (name.length > 0) {
        return this.singleFileDetail(url, name, `${m[1]}/${m[2]}`);
      }
    }

    // 4) 仓库链接：github.com/{owner}/{repo}[/subPath]
    m = /github\.com\/([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)(?:\/(.*))?/i.exec(url);
    if (m !== null) {
      const owner = m[1];
      if (GitHubApi.SPECIAL_PATHS.indexOf(owner.toLowerCase()) >= 0) {
        throw new Error('这不是一个有效的 GitHub 仓库或用户链接');
      }
      const repo = m[2].replace(/\.git$/i, '');
      const rawSub = m[3] !== undefined ? m[3].split('?')[0].split('#')[0] : '';

      if (rawSub === 'releases' || rawSub.startsWith('releases/')) {
        const files = await this.fetchReleases(owner, repo, cookie);
        const d = new ShareDetail();
        d.platform = SharePlatform.GITHUB;
        d.shareId = shareId;
        d.title = `${owner}/${repo} · Releases`;
        d.files = files;
        return d;
      }

      let branch = '';
      let subDir = '';
      if (rawSub.startsWith('tree/')) {
        const rest = rawSub.substring(5);
        const slash = rest.indexOf('/');
        if (slash >= 0) {
          branch = rest.substring(0, slash);
          subDir = rest.substring(slash + 1);
        } else {
          branch = rest;
        }
      } else if (rawSub.startsWith('blob/')) {
        const rest = rawSub.substring(5);
        const slash = rest.indexOf('/');
        if (slash >= 0) {
          branch = rest.substring(0, slash);
          const filePath = rest.substring(slash + 1);
          const rawUrl = `https://raw.githubusercontent.com/${owner}/${repo}/${branch}/${filePath}`;
          return this.singleFileDetail(rawUrl, this.fileNameOf(filePath), `${owner}/${repo}`);
        }
      }

      const detail = await this.fetchRepoRoot(owner, repo, branch, subDir, cookie);
      if (detail.shareId.length === 0) {
        detail.shareId = shareId;
      }
      return detail;
    }

    // 5) 用户 / 组织主页
    m = /github\.com\/([A-Za-z0-9_.-]+)\/?(?:[?#]|$)/i.exec(url);
    if (m !== null) {
      const owner = m[1];
      if (GitHubApi.SPECIAL_PATHS.indexOf(owner.toLowerCase()) >= 0) {
        throw new Error('不支持的 GitHub 功能页链接');
      }
      const files = await this.fetchUserRepos(owner, cookie);
      const d = new ShareDetail();
      d.platform = SharePlatform.GITHUB;
      d.shareId = shareId;
      d.title = `${owner} 的公开仓库`;
      d.files = files;
      return d;
    }

    throw new Error('无法识别该 GitHub 链接');
  }

  async listDir(shareId: string, _pwdId: string, dirId: string, cookie: string): Promise<ShareFile[]> {
    if (dirId.length === 0) {
      const root = await this.resolveShare(shareId, '', cookie);
      return root.files;
    }
    if (dirId.startsWith('__releases__:')) {
      const parts = dirId.substring('__releases__:'.length).split('/');
      if (parts.length >= 2) {
        return await this.fetchReleases(parts[0], parts[1], cookie);
      }
    }
    if (dirId.startsWith('__repo__:')) {
      const parts = dirId.substring('__repo__:'.length).split('/');
      if (parts.length >= 2) {
        const detail = await this.fetchRepoRoot(parts[0], parts[1], '', '', cookie);
        return detail.files;
      }
    }
    if (dirId.startsWith('__dir__:')) {
      const rest = dirId.substring('__dir__:'.length);
      const sep = rest.indexOf('|');
      if (sep > 0) {
        const repoPart = rest.substring(0, sep);
        const branchAndPath = rest.substring(sep + 1);
        const sep2 = branchAndPath.indexOf('|');
        const branch = sep2 >= 0 ? branchAndPath.substring(0, sep2) : branchAndPath;
        const path = sep2 >= 0 ? branchAndPath.substring(sep2 + 1) : '';
        const rr = repoPart.split('/');
        if (rr.length >= 2) {
          return await this.fetchContents(rr[0], rr[1], branch, path, cookie);
        }
      }
    }
    return [];
  }

  async getDownloadUrl(shareId: string, _pwdId: string, fid: string, cookie: string): Promise<DownloadEntry> {
    const entry = new DownloadEntry();
    const cachedUrl = GitHubApi.urlCache.get(fid);
    const rawUrl = cachedUrl !== undefined ? cachedUrl : fid;
    const mirror = SettingsStore.get().githubMirror.trim();
    if (mirror.length > 0 && (rawUrl.startsWith('https://github.com/') ||
      rawUrl.startsWith('https://raw.githubusercontent.com/') ||
      rawUrl.startsWith('https://codeload.github.com/'))) {
      const prefix = mirror.endsWith('/') ? mirror : `${mirror}/`;
      entry.url = `${prefix}${rawUrl}`;
    } else {
      entry.url = rawUrl;
    }
    entry.name = GitHubApi.nameCache.get(fid) ?? this.fileNameOf(rawUrl);
    entry.size = GitHubApi.sizeCache.get(fid) ?? 0;
    const hdrs: Record<string, string> = {
      'User-Agent': GitHubApi.UA
    };
    if (cookie.startsWith('ghp_') || cookie.startsWith('github_pat_')) {
      hdrs['Authorization'] = `Bearer ${cookie}`;
    }
    entry.headers = hdrs;
    return entry;
  }

  // ---------- 内部接口 ----------

  private singleFileDetail(url: string, name: string, title: string): ShareDetail {
    const fid = `gh_direct_${url}`;
    GitHubApi.urlCache.set(fid, url);
    GitHubApi.nameCache.set(fid, name);
    const f = new ShareFile();
    f.fid = fid;
    f.name = name;
    f.isDir = false;
    const d = new ShareDetail();
    d.platform = SharePlatform.GITHUB;
    d.title = title;
    d.files = [f];
    return d;
  }

  private async fetchRepoRoot(
    owner: string,
    repo: string,
    branchOverride: string,
    subDir: string,
    cookie: string
  ): Promise<ShareDetail> {
    let branch = branchOverride;
    let title = `${owner}/${repo}`;
    if (branch.length === 0) {
      const repoRes = await this.apiGet(`${GitHubApi.API_BASE}/repos/${owner}/${repo}`, cookie);
      this.checkApiOk(repoRes, '获取仓库信息');
      const info = JSON.parse(repoRes.text) as GhRepoInfo;
      branch = info.default_branch !== undefined && info.default_branch.length > 0 ? info.default_branch : 'main';
      if (info.full_name !== undefined && info.full_name.length > 0) {
        title = info.full_name;
      }
    }

    const items = await this.fetchContents(owner, repo, branch, subDir, cookie);
    const result: ShareFile[] = [];

    if (subDir.length === 0) {
      const relFolder = new ShareFile();
      relFolder.fid = `__releases__:${owner}/${repo}`;
      relFolder.name = 'Releases 发布包';
      relFolder.isDir = true;
      result.push(relFolder);

      const zipFid = `gh_zip_${owner}/${repo}_${branch}`;
      const zipUrl = `https://codeload.github.com/${owner}/${repo}/zip/refs/heads/${branch}`;
      const zipName = `${repo}-${branch}.zip`;
      GitHubApi.urlCache.set(zipFid, zipUrl);
      GitHubApi.nameCache.set(zipFid, zipName);
      const zipFile = new ShareFile();
      zipFile.fid = zipFid;
      zipFile.name = `源码打包 (${zipName})`;
      zipFile.isDir = false;
      result.push(zipFile);
    }

    for (let i = 0; i < items.length; i++) {
      result.push(items[i]);
    }

    const d = new ShareDetail();
    d.platform = SharePlatform.GITHUB;
    d.shareId = `https://github.com/${owner}/${repo}`;
    d.title = title;
    d.files = result;
    return d;
  }

  private async fetchContents(
    owner: string,
    repo: string,
    branch: string,
    path: string,
    cookie: string
  ): Promise<ShareFile[]> {
    const encodedPath = path.length > 0 ? `/${path}` : '';
    const refQuery = branch.length > 0 ? `?ref=${encodeURIComponent(branch)}` : '';
    const res = await this.apiGet(`${GitHubApi.API_BASE}/repos/${owner}/${repo}/contents${encodedPath}${refQuery}`, cookie);
    this.checkApiOk(res, '获取目录内容');
    const arr = JSON.parse(res.text) as GhContentItem[];
    if (!Array.isArray(arr)) {
      return [];
    }
    const dirs: ShareFile[] = [];
    const files: ShareFile[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i];
      const name = item.name ?? '';
      const itemPath = item.path ?? name;
      if (item.type === 'dir') {
        const f = new ShareFile();
        f.fid = `__dir__:${owner}/${repo}|${branch}|${itemPath}`;
        f.name = name;
        f.isDir = true;
        dirs.push(f);
      } else {
        const dl = item.download_url ?? `https://raw.githubusercontent.com/${owner}/${repo}/${branch}/${itemPath}`;
        const fid = `gh_file_${owner}/${repo}_${branch}_${itemPath}`;
        GitHubApi.urlCache.set(fid, dl);
        GitHubApi.nameCache.set(fid, name);
        const size = typeof item.size === 'number' ? item.size : 0;
        GitHubApi.sizeCache.set(fid, size);
        const f = new ShareFile();
        f.fid = fid;
        f.name = name;
        f.size = size;
        f.isDir = false;
        files.push(f);
      }
    }
    return dirs.concat(files);
  }

  private async fetchReleases(owner: string, repo: string, cookie: string): Promise<ShareFile[]> {
    const res = await this.apiGet(`${GitHubApi.API_BASE}/repos/${owner}/${repo}/releases?per_page=15`, cookie);
    this.checkApiOk(res, '获取 Releases');
    const releases = JSON.parse(res.text) as GhRelease[];
    if (!Array.isArray(releases)) {
      return [];
    }
    const files: ShareFile[] = [];
    for (let i = 0; i < releases.length; i++) {
      const rel = releases[i];
      const tag = rel.tag_name ?? `release-${i + 1}`;
      const assets = rel.assets ?? [];
      for (let j = 0; j < assets.length; j++) {
        const asset = assets[j];
        const url = asset.browser_download_url ?? '';
        const name = asset.name ?? 'asset';
        if (url.length === 0) {
          continue;
        }
        const fid = `gh_rel_${tag}_${name}`;
        const size = typeof asset.size === 'number' ? asset.size : 0;
        GitHubApi.urlCache.set(fid, url);
        GitHubApi.nameCache.set(fid, name);
        GitHubApi.sizeCache.set(fid, size);
        const f = new ShareFile();
        f.fid = fid;
        f.name = `[${tag}] ${name}`;
        f.size = size;
        f.isDir = false;
        files.push(f);
      }
    }
    return files;
  }

  private async fetchUserRepos(owner: string, cookie: string): Promise<ShareFile[]> {
    const res = await this.apiGet(`${GitHubApi.API_BASE}/users/${owner}/repos?sort=updated&per_page=30`, cookie);
    this.checkApiOk(res, '获取仓库列表');
    const repos = JSON.parse(res.text) as GhRepoInfo[];
    if (!Array.isArray(repos)) {
      return [];
    }
    const list: ShareFile[] = [];
    for (let i = 0; i < repos.length; i++) {
      const r = repos[i];
      const name = r.name ?? '';
      if (name.length === 0) {
        continue;
      }
      const f = new ShareFile();
      f.fid = `__repo__:${owner}/${name}`;
      f.name = name;
      f.isDir = true;
      list.push(f);
    }
    return list;
  }

  private async apiGet(url: string, cookie: string): Promise<HttpResponse> {
    const hdrs: Record<string, string> = {
      'User-Agent': GitHubApi.UA,
      'Accept': 'application/vnd.github+json'
    };
    if (cookie.startsWith('ghp_') || cookie.startsWith('github_pat_')) {
      hdrs['Authorization'] = `Bearer ${cookie}`;
    }
    return await HttpClient.send(HttpRequest.get(url, hdrs));
  }

  private checkApiOk(res: HttpResponse, action: string): void {
    if (res.status === 403 || res.status === 429) {
      throw new Error(`${action}被 GitHub API 限流（403/429），可稍后再试或使用直链`);
    }
    if (res.status === 404) {
      throw new Error(`${action}失败：仓库或文件不存在（404）`);
    }
    if (!res.ok()) {
      throw new Error(`${action}失败 HTTP ${res.status}`);
    }
  }

  private fileNameOf(path: string): string {
    const clean = path.split('?')[0].split('#')[0];
    const idx = clean.lastIndexOf('/');
    return idx >= 0 ? clean.substring(idx + 1) : clean;
  }
}
