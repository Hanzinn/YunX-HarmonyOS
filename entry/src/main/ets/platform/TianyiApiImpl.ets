/*
 * YunX (云析) 鸿蒙版 - 天翼云盘实现
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 参考文析助手 tianyi.dart 实现：
 * - 分享：open/share/getShareInfoByCodeV2.action → listShareDir.action → getFileDownloadUrl.action
 * - 个人云盘：PersonalDriveApi（open/file/listFiles / createFolder / rename* / batch 删除 /
 *   getFileDownloadUrl / portal/getUserSizeInfo）
 *
 * 天翼网页接口使用 Cookie 会话 + Sign-Type: 1；个人盘操作要求已登录。
 * 文析助手还会在登录页捕获浏览器指纹（Browser-Id 头）；本实现当前未保存该值，先不发送，
 * 若真机出现会话绑定失败，需要在登录流程补抓 Browser-Id。
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { HttpClient, HttpRequest, HttpResponse } from '../network/HttpClient';
import { NetdiskApi } from './NetdiskApi';
import { DriveQuota, PersonalDriveApi } from './PersonalDriveApi';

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
  fileId?: number | string;
  name?: string;
  fileName?: string;
  size?: number | string;
  fileSize?: number | string;
  lastOpTime?: string;
  createDate?: string;
}

interface TianyiFileListAO {
  folderList?: TianyiFileItem[];
  fileList?: TianyiFileItem[];
  count?: number | string;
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

interface TianyiCapacityInfo {
  totalSize?: number | string;
  usedSize?: number | string;
}

/** 个人云盘接口 data 节点（有的接口把结果放 data 内层，两层都兜底） */
interface TianyiCloudData {
  fileListAO?: TianyiFileListAO;
  cloudCapacityInfo?: TianyiCapacityInfo;
  fileDownloadUrl?: string;
  taskId?: string;
  taskStatus?: number | string;
  failedCount?: number | string;
  successedCount?: number | string;
  subTaskCount?: number | string;
}

interface TianyiCloudResp {
  res_code?: number | string;
  res_message?: string;
  errorCode?: number | string;
  code?: number | string;
  message?: string;
  msg?: string;
  fileListAO?: TianyiFileListAO;
  cloudCapacityInfo?: TianyiCapacityInfo;
  fileDownloadUrl?: string;
  taskId?: string;
  taskStatus?: number | string;
  failedCount?: number | string;
  successedCount?: number | string;
  subTaskCount?: number | string;
  data?: TianyiCloudData;
}

class TianyiFileMeta {
  name: string = '';
  isDir: boolean = false;
  size: number = 0;

  constructor(name: string = '', isDir: boolean = false, size: number = 0) {
    this.name = name;
    this.isDir = isDir;
    this.size = size;
  }
}

export class TianyiApi implements NetdiskApi, PersonalDriveApi {
  private static readonly BASE: string = 'https://cloud.189.cn';
  private static readonly ROOT_ID: string = '-11';
  private static readonly PAGE_SIZE: number = 60;
  private static readonly MAX_PAGES: number = 200;
  private static readonly MAX_TASK_POLLS: number = 40;
  private static readonly UA: string =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
      'Chrome/124.0.0.0 Safari/537.36';
  /**
   * 列表阶段缓存 fid → 名称/类型/大小：重命名要区分 file/folder 接口，删除任务要带名称与 isFolder。
   * 个人云盘页每次操作前都会重新列当前目录，所以 listPersonalDir 开始时清空即可。
   */
  private static meta: Map<string, TianyiFileMeta> = new Map<string, TianyiFileMeta>();

  platform(): SharePlatform {
    return SharePlatform.TIANYI;
  }

  loginUrl(): string {
    return 'https://cloud.189.cn/web/login.html';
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
      f.size = typeof it.size === 'number' ? it.size : TianyiApi.num(it.size, 0);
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

  // ---------- PersonalDriveApi（个人云盘管理） ----------

  /** 空间容量：GET /api/portal/getUserSizeInfo.action?needClassification=true */
  async getQuota(cookie: string): Promise<DriveQuota | null> {
    if (cookie.trim().length === 0) {
      return null;
    }
    try {
      const url = `${TianyiApi.BASE}/api/portal/getUserSizeInfo.action?needClassification=true` +
        `&noCache=${Date.now()}`;
      const resp: TianyiCloudResp = await this.cloudGet(url, cookie, '查询空间容量');
      if (!TianyiApi.isCloudOk(resp)) {
        return null;
      }
      const info: TianyiCapacityInfo | null = TianyiApi.capacityOf(resp);
      if (info === null) {
        return null;
      }
      const total: number = TianyiApi.num(info.totalSize, 0);
      const used: number = TianyiApi.num(info.usedSize, 0);
      if (total <= 0) {
        return null;
      }
      return new DriveQuota(used, total);
    } catch (err) {
      return null;
    }
  }

  /** 个人盘列目录：GET /api/open/file/listFiles.action（根目录 folderId = -11） */
  async listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录天翼云盘');
    }
    const folderId: string = dirId.trim().length > 0 ? dirId.trim() : TianyiApi.ROOT_ID;
    TianyiApi.meta.clear();
    const all: ShareFile[] = [];
    const seen: Map<string, boolean> = new Map<string, boolean>();
    for (let page: number = 1; page <= TianyiApi.MAX_PAGES; page++) {
      const query: string = TianyiApi.query([
        ['pageNum', `${page}`],
        ['pageSize', `${TianyiApi.PAGE_SIZE}`],
        ['iconOption', '5'],
        ['orderBy', 'lastOpTime'],
        ['descending', 'true'],
        ['folderId', folderId],
        ['mediaType', '0']
      ]);
      const url: string = `${TianyiApi.BASE}/api/open/file/listFiles.action?${query}`;
      const resp: TianyiCloudResp = await this.cloudGet(url, cookie, '获取文件列表');
      TianyiApi.checkCloud(resp, '获取文件列表');
      const ao: TianyiFileListAO | null = TianyiApi.fileListAOOf(resp);
      if (ao === null) {
        break;
      }
      const added: number = TianyiApi.appendItems(ao.folderList, true, all, seen) +
        TianyiApi.appendItems(ao.fileList, false, all, seen);
      const total: number = TianyiApi.num(ao.count, 0);
      if (added === 0 || added < TianyiApi.PAGE_SIZE || (total > 0 && all.length >= total)) {
        break;
      }
    }
    return all;
  }

  /** 个人盘下载直链：GET /api/open/file/getFileDownloadUrl.action */
  async getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录天翼云盘');
    }
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('天翼云盘下载参数不完整：缺少文件 ID');
    }
    const url: string = `${TianyiApi.BASE}/api/open/file/getFileDownloadUrl.action` +
      `?fileId=${encodeURIComponent(fileId)}&noCache=${Date.now()}`;
    const resp: TianyiCloudResp = await this.cloudGet(url, cookie, '获取下载直链');
    TianyiApi.checkCloud(resp, '获取下载直链');
    let dl: string = TianyiApi.text(resp.fileDownloadUrl);
    const data: TianyiCloudData | undefined = resp.data;
    if (dl.length === 0 && data !== undefined && data !== null) {
      dl = TianyiApi.text(data.fileDownloadUrl);
    }
    if (dl.length === 0) {
      throw new Error('天翼云盘未返回有效下载地址（文件可能超出网页端直链限制）');
    }
    const meta: TianyiFileMeta | undefined = TianyiApi.meta.get(fileId);
    const entry: DownloadEntry = new DownloadEntry();
    entry.name = meta !== undefined && meta !== null && meta.name.length > 0 ? meta.name : fileId;
    entry.url = dl.startsWith('http://') ? `https://${dl.substring(7)}` : dl;
    entry.size = meta !== undefined && meta !== null ? meta.size : -1;
    entry.headers = {
      'User-Agent': TianyiApi.UA,
      'Referer': `${TianyiApi.BASE}/`
    };
    return entry;
  }

  /** 新建文件夹：POST /api/open/file/createFolder.action（表单 parentFolderId + folderName） */
  async createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录天翼云盘');
    }
    const folderName: string = name.trim();
    if (folderName.length === 0) {
      throw new Error('文件夹名称不能为空');
    }
    const parent: string = parentId.trim().length > 0 ? parentId.trim() : TianyiApi.ROOT_ID;
    const body: string = TianyiApi.form([
      ['parentFolderId', parent],
      ['folderName', folderName]
    ]);
    const url: string = `${TianyiApi.BASE}/api/open/file/createFolder.action`;
    const resp: TianyiCloudResp = await this.cloudPostForm(url, cookie, body, '新建文件夹');
    TianyiApi.checkCloud(resp, '新建文件夹');
  }

  /** 重命名：文件夹走 renameFolder（folderId/destFolderName），文件走 renameFile（fileId/destFileName） */
  async renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录天翼云盘');
    }
    const fileId: string = fid.trim();
    const name: string = newName.trim();
    if (fileId.length === 0) {
      throw new Error('天翼云盘重命名参数不完整：缺少文件 ID');
    }
    if (name.length === 0) {
      throw new Error('新名称不能为空');
    }
    const meta: TianyiFileMeta | undefined = TianyiApi.meta.get(fileId);
    if (meta === undefined || meta === null) {
      throw new Error('天翼云盘缺少文件类型信息，请刷新当前目录后重试');
    }
    const body: string = meta.isDir
      ? TianyiApi.form([['folderId', fileId], ['destFolderName', name]])
      : TianyiApi.form([['fileId', fileId], ['destFileName', name]]);
    const url: string = `${TianyiApi.BASE}` +
      (meta.isDir ? '/api/open/file/renameFolder.action' : '/api/open/file/renameFile.action');
    const resp: TianyiCloudResp = await this.cloudPostForm(url, cookie, body, '重命名');
    TianyiApi.checkCloud(resp, '重命名');
  }

  /** 删除：POST /api/open/batch/createBatchTask.action（type=DELETE），再轮询 checkBatchTask */
  async deletePersonalFileById(fid: string, cookie: string): Promise<void> {
    if (cookie.trim().length === 0) {
      throw new Error('请先登录天翼云盘');
    }
    const fileId: string = fid.trim();
    if (fileId.length === 0) {
      throw new Error('天翼云盘删除参数不完整：缺少文件 ID');
    }
    const meta: TianyiFileMeta | undefined = TianyiApi.meta.get(fileId);
    if (meta === undefined || meta === null) {
      throw new Error('天翼云盘缺少文件信息，请刷新当前目录后重试');
    }
    const taskInfos: string = `[{"fileId":${JSON.stringify(fileId)},` +
      `"fileName":${JSON.stringify(meta.name)},"isFolder":${meta.isDir ? 1 : 0}}]`;
    const body: string = TianyiApi.form([
      ['type', 'DELETE'],
      ['taskInfos', taskInfos]
    ]);
    const createUrl: string = `${TianyiApi.BASE}/api/open/batch/createBatchTask.action`;
    const created: TianyiCloudResp = await this.cloudPostForm(createUrl, cookie, body, '删除文件');
    TianyiApi.checkCloud(created, '删除文件');
    let taskId: string = TianyiApi.text(created.taskId);
    const createdData: TianyiCloudData | undefined = created.data;
    if (taskId.length === 0 && createdData !== undefined && createdData !== null) {
      taskId = TianyiApi.text(createdData.taskId);
    }
    if (taskId.length === 0) {
      throw new Error('天翼云盘未返回删除任务编号');
    }
    const checkUrl: string = `${TianyiApi.BASE}/api/open/batch/checkBatchTask.action`;
    for (let attempt: number = 0; attempt < TianyiApi.MAX_TASK_POLLS; attempt++) {
      const checkBody: string = TianyiApi.form([['taskId', taskId], ['type', 'DELETE']]);
      const check: TianyiCloudResp = await this.cloudPostForm(checkUrl, cookie, checkBody, '查询删除任务');
      TianyiApi.checkCloud(check, '查询删除任务');
      let status: number = TianyiApi.num(check.taskStatus, -1);
      const checkData: TianyiCloudData | undefined = check.data;
      if (check.taskStatus === undefined || check.taskStatus === null) {
        status = checkData !== undefined && checkData !== null
          ? TianyiApi.num(checkData.taskStatus, -1) : -1;
      }
      if (status === 4) {
        return;
      }
      if (status === 2) {
        throw new Error('天翼云盘删除失败：目标目录存在同名冲突');
      }
      if (status === -1 || status === 5) {
        throw new Error('天翼云盘文件操作失败或已取消，请刷新列表确认');
      }
      if (status !== 1 && status !== 3) {
        throw new Error('天翼云盘返回未知任务状态，请刷新列表确认');
      }
      await TianyiApi.sleep(600);
    }
    throw new Error('天翼云盘删除仍在处理中，请稍后刷新确认');
  }

  // ---------- 个人云盘请求层 ----------

  private cloudHeaders(cookie: string): Record<string, string> {
    const headers: Record<string, string> = {};
    headers['Accept'] = 'application/json;charset=UTF-8';
    headers['Sign-Type'] = '1';
    headers['User-Agent'] = TianyiApi.UA;
    headers['Referer'] = `${TianyiApi.BASE}/web/`;
    headers['Origin'] = TianyiApi.BASE;
    if (cookie.trim().length > 0) {
      headers['Cookie'] = cookie;
    }
    return headers;
  }

  private async cloudGet(url: string, cookie: string, what: string): Promise<TianyiCloudResp> {
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.get(url, this.cloudHeaders(cookie)));
    } catch (err) {
      throw new Error(`天翼云盘${what}网络请求失败：${TianyiApi.errorText(err as Object)}`);
    }
    return TianyiApi.parseCloudResponse(res, what);
  }

  private async cloudPostForm(url: string, cookie: string, body: string,
    what: string): Promise<TianyiCloudResp> {
    const headers: Record<string, string> = this.cloudHeaders(cookie);
    headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=utf-8';
    let res: HttpResponse;
    try {
      res = await HttpClient.send(HttpRequest.post(url, body, headers));
    } catch (err) {
      throw new Error(`天翼云盘${what}网络请求失败：${TianyiApi.errorText(err as Object)}`);
    }
    return TianyiApi.parseCloudResponse(res, what);
  }

  private static parseCloudResponse(res: HttpResponse, what: string): TianyiCloudResp {
    const text: string = res.text;
    if (text.trim().length === 0) {
      throw new Error(`天翼云盘${what}返回空响应（HTTP ${res.status}）`);
    }
    try {
      return JSON.parse(text) as TianyiCloudResp;
    } catch (err) {
      if (res.status === 401 || (res.status >= 300 && res.status < 400)) {
        throw new Error('天翼云盘登录态已过期，请重新登录');
      }
      throw new Error(`天翼云盘${what}响应格式异常（HTTP ${res.status}）`);
    }
  }

  private static isCloudOk(resp: TianyiCloudResp): boolean {
    const codes: (number | string | undefined)[] = [resp.res_code, resp.errorCode, resp.code];
    for (let i: number = 0; i < codes.length; i++) {
      const value: number | string | undefined = codes[i];
      if (value === undefined || value === null) {
        continue;
      }
      const code: string = TianyiApi.text(value);
      if (code.length > 0 && code !== '0' && code !== 'Success' && code !== 'success') {
        return false;
      }
    }
    return true;
  }

  private static checkCloud(resp: TianyiCloudResp, what: string): void {
    if (TianyiApi.isCloudOk(resp)) {
      return;
    }
    let message: string = TianyiApi.text(resp.res_message);
    if (message.length === 0) {
      message = TianyiApi.text(resp.message);
    }
    if (message.length === 0) {
      message = TianyiApi.text(resp.msg);
    }
    if (message.length === 0) {
      message = TianyiApi.first([TianyiApi.text(resp.errorCode), TianyiApi.text(resp.code)]);
    }
    throw new Error(`天翼云盘${what}失败：${message.length > 0 ? message : '服务端返回失败'}`);
  }

  private static capacityOf(resp: TianyiCloudResp): TianyiCapacityInfo | null {
    if (resp.cloudCapacityInfo !== undefined && resp.cloudCapacityInfo !== null) {
      return resp.cloudCapacityInfo;
    }
    const data: TianyiCloudData | undefined = resp.data;
    if (data !== undefined && data !== null && data.cloudCapacityInfo !== undefined &&
      data.cloudCapacityInfo !== null) {
      return data.cloudCapacityInfo;
    }
    return null;
  }

  private static fileListAOOf(resp: TianyiCloudResp): TianyiFileListAO | null {
    if (resp.fileListAO !== undefined && resp.fileListAO !== null) {
      return resp.fileListAO;
    }
    const data: TianyiCloudData | undefined = resp.data;
    if (data !== undefined && data !== null && data.fileListAO !== undefined &&
      data.fileListAO !== null) {
      return data.fileListAO;
    }
    return null;
  }

  private static appendItems(items: TianyiFileItem[] | undefined, isDir: boolean,
    all: ShareFile[], seen: Map<string, boolean>): number {
    if (items === undefined || items === null) {
      return 0;
    }
    let added: number = 0;
    for (let i: number = 0; i < items.length; i++) {
      const item: TianyiFileItem = items[i];
      if (item === undefined || item === null) {
        continue;
      }
      const fid: string = TianyiApi.first([
        TianyiApi.text(item.id), TianyiApi.text(item.fileId)
      ]);
      const name: string = TianyiApi.first([
        TianyiApi.text(item.name), TianyiApi.text(item.fileName)
      ]);
      if (fid.length === 0 || name.length === 0 || seen.has(fid)) {
        continue;
      }
      seen.set(fid, true);
      const size: number = isDir ? 0 : TianyiApi.num(
        item.size !== undefined && item.size !== null ? item.size : item.fileSize, 0);
      const file: ShareFile = ShareFile.of(fid, name, isDir, size);
      file.updatedAt = TianyiApi.parseTime(TianyiApi.first([
        TianyiApi.text(item.lastOpTime), TianyiApi.text(item.createDate)
      ]));
      all.push(file);
      TianyiApi.meta.set(fid, new TianyiFileMeta(name, isDir, size));
      added++;
    }
    return added;
  }

  private static query(params: string[][]): string {
    const parts: string[] = [];
    for (let i: number = 0; i < params.length; i++) {
      parts.push(`${encodeURIComponent(params[i][0])}=${encodeURIComponent(params[i][1])}`);
    }
    return parts.join('&');
  }

  private static form(params: string[][]): string {
    return TianyiApi.query(params);
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => resolve(), ms);
    });
  }

  private static parseTime(value: string): number {
    const text: string = value.trim();
    if (text.length === 0) {
      return 0;
    }
    if (TianyiApi.isDigits(text)) {
      const epoch: number = Number.parseInt(text, 10);
      return epoch > 100000000000 ? epoch : epoch * 1000;
    }
    const parsed: number = Date.parse(text.replace(' ', 'T'));
    return parsed > 0 ? parsed : 0;
  }

  private static isDigits(text: string): boolean {
    if (text.length === 0) {
      return false;
    }
    for (let i: number = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if (code < 0x30 || code > 0x39) {
        return false;
      }
    }
    return true;
  }

  private static text(value: string | number | boolean | undefined | null): string {
    if (value === undefined || value === null) {
      return '';
    }
    if (typeof value === 'string') {
      return value.trim();
    }
    if (typeof value === 'boolean') {
      return value ? 'true' : 'false';
    }
    return `${value}`;
  }

  private static num(value: string | number | undefined | null, fallback: number): number {
    if (value === undefined || value === null) {
      return fallback;
    }
    if (typeof value === 'number') {
      return Number.isNaN(value) ? fallback : value;
    }
    const text: string = value.trim();
    if (text.length === 0) {
      return fallback;
    }
    const parsed: number = Number.parseInt(text, 10);
    return Number.isNaN(parsed) ? fallback : parsed;
  }

  private static first(values: string[]): string {
    for (let i: number = 0; i < values.length; i++) {
      if (values[i].length > 0) {
        return values[i];
      }
    }
    return '';
  }

  private static errorText(err: Object): string {
    if (err instanceof Error) {
      return err.message;
    }
    return JSON.stringify(err);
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
