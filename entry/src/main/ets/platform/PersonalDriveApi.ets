/*
 * YunX (云析) 鸿蒙版 - 个人云盘管理契约与分发
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端各 *CloudScreen / DriveQuotaViewModel：
 * 统一列出个人网盘目录、查询容量配额、获取个人文件直链、新建文件夹、重命名、删除。
 */

import { SharePlatform } from '../model/Platform';
import { DownloadEntry, ShareFile } from '../model/ShareModels';

export class DriveQuota {
  used: number = 0;
  total: number = 0;

  constructor(used: number = 0, total: number = 0) {
    this.used = used;
    this.total = total;
  }
}

export interface PersonalDriveApi {
  platform(): SharePlatform;

  /** 查询个人网盘空间配额；不支持或失败返回 null */
  getQuota(cookie: string): Promise<DriveQuota | null>;

  /** 列出个人网盘目录；dirId 为空串表示根目录 */
  listPersonalDir(dirId: string, cookie: string): Promise<ShareFile[]>;

  /** 获取个人网盘文件下载直链 */
  getPersonalDownloadUrl(fid: string, cookie: string): Promise<DownloadEntry>;

  /** 在 parentId 下新建文件夹 */
  createPersonalFolder(parentId: string, name: string, cookie: string): Promise<void>;

  /** 重命名文件或文件夹 */
  renamePersonalFile(fid: string, newName: string, cookie: string): Promise<void>;

  /** 删除文件或文件夹 */
  deletePersonalFileById(fid: string, cookie: string): Promise<void>;
}
