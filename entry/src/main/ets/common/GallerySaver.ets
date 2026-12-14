/*
 * YunX (云析) 鸿蒙版 - 系统图库保存工具
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 配合 ArkUI SaveButton 安全控件使用：
 * 无需申请受限权限 WRITE_IMAGEVIDEO（避免调试签名无法装机），
 * 用户点击 SaveButton 后在系统临时授权窗口期内将图片/视频写入系统图库。
 */

import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Log } from './Log';

export class GallerySaveResult {
  saved: number = 0;
  skipped: number = 0;
  failed: number = 0;
}

export class GallerySaver {
  private static extOf(nameOrPath: string): string {
    const clean = nameOrPath.split('?')[0];
    const dot = clean.lastIndexOf('.');
    return dot >= 0 ? clean.substring(dot + 1).toLowerCase() : '';
  }

  static isImage(nameOrPath: string): boolean {
    const ext = GallerySaver.extOf(nameOrPath);
    return ext.length > 0 && '|jpg|jpeg|png|gif|webp|bmp|heic|'.indexOf(`|${ext}|`) >= 0;
  }

  static isVideo(nameOrPath: string): boolean {
    const ext = GallerySaver.extOf(nameOrPath);
    return ext.length > 0 && '|mp4|mkv|mov|webm|ts|m4v|3gp|'.indexOf(`|${ext}|`) >= 0;
  }

  static isMedia(nameOrPath: string): boolean {
    return GallerySaver.isImage(nameOrPath) || GallerySaver.isVideo(nameOrPath);
  }

  /** 将指定本地图片/视频路径批量写入系统图库（需在 SaveButton onClick SUCCESS 回调内调用） */
  static async saveFiles(context: common.UIAbilityContext, paths: string[]): Promise<GallerySaveResult> {
    const res = new GallerySaveResult();
    const helper = photoAccessHelper.getPhotoAccessHelper(context);
    for (let i = 0; i < paths.length; i++) {
      const path = paths[i];
      if (!GallerySaver.isMedia(path)) {
        res.skipped++;
        continue;
      }
      try {
        const ok = await GallerySaver.saveOne(helper, path);
        if (ok) {
          res.saved++;
        } else {
          res.failed++;
        }
      } catch (e) {
        const err = e as Error;
        Log.err(`保存到图库失败: ${path}`, err);
        res.failed++;
      }
    }
    return res;
  }

  /** 通过系统保存确认框写入图库（用于普通无背景图标按钮，不依赖 SaveButton） */
  static async saveFilesWithDialog(context: common.UIAbilityContext, paths: string[]): Promise<GallerySaveResult> {
    const res = new GallerySaveResult();
    const validPaths: string[] = [];
    const srcUris: string[] = [];
    const configs: Array<photoAccessHelper.PhotoCreationConfig> = [];
    for (let i = 0; i < paths.length; i++) {
      const path = paths[i];
      if (!GallerySaver.isMedia(path)) {
        res.skipped++;
        continue;
      }
      let ext = GallerySaver.extOf(path);
      const isImg = GallerySaver.isImage(path);
      if (ext.length === 0) {
        ext = isImg ? 'jpg' : 'mp4';
      }
      const slash = path.lastIndexOf('/');
      const fileName = slash >= 0 ? path.substring(slash + 1) : path;
      const dot = fileName.lastIndexOf('.');
      const title = dot > 0 ? fileName.substring(0, dot) : fileName;
      validPaths.push(path);
      srcUris.push(fileUri.getUriFromPath(path));
      configs.push({
        title: title,
        fileNameExtension: ext,
        photoType: isImg ? photoAccessHelper.PhotoType.IMAGE : photoAccessHelper.PhotoType.VIDEO,
        subtype: photoAccessHelper.PhotoSubtype.DEFAULT
      });
    }
    if (srcUris.length === 0) {
      return res;
    }
    const helper = photoAccessHelper.getPhotoAccessHelper(context);
    const desUris: Array<string> = await helper.showAssetsCreationDialog(srcUris, configs);
    if (desUris.length === 0) {
      res.skipped += validPaths.length;
      return res;
    }
    for (let i = 0; i < desUris.length && i < validPaths.length; i++) {
      try {
        GallerySaver.copyToUri(validPaths[i], desUris[i]);
        res.saved++;
      } catch (e) {
        const err = e as Error;
        Log.err(`写入图库失败: ${validPaths[i]}`, err);
        res.failed++;
      }
    }
    return res;
  }

  private static async saveOne(helper: photoAccessHelper.PhotoAccessHelper, path: string): Promise<boolean> {
    let ext = GallerySaver.extOf(path);
    const isImg = GallerySaver.isImage(path);
    if (ext.length === 0) {
      ext = isImg ? 'jpg' : 'mp4';
    }
    const photoType = isImg ? photoAccessHelper.PhotoType.IMAGE : photoAccessHelper.PhotoType.VIDEO;
    const dstUri = await helper.createAsset(photoType, ext);
    if (dstUri.length === 0) {
      return false;
    }
    GallerySaver.copyToUri(path, dstUri);
    return true;
  }

  private static copyToUri(srcPath: string, dstUri: string): void {
    const src = fs.openSync(srcPath, fs.OpenMode.READ_ONLY);
    const dst = fs.openSync(dstUri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      const buf = new ArrayBuffer(256 * 1024);
      let readLen = fs.readSync(src.fd, buf);
      while (readLen > 0) {
        fs.writeSync(dst.fd, buf, { length: readLen });
        readLen = fs.readSync(src.fd, buf);
      }
    } finally {
      fs.closeSync(src);
      fs.closeSync(dst);
    }
  }
}
