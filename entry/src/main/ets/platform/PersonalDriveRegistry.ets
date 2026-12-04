/*
 * YunX (云析) 鸿蒙版 - 个人云盘注册表
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { SharePlatform } from '../model/Platform';
import { BaiduApi } from './BaiduApiImpl';
import { Pan123Api } from './Pan123ApiImpl';
import { PersonalDriveApi } from './PersonalDriveApi';
import { QuarkApi } from './QuarkApiImpl';
import { UcApi } from './UcApiImpl';
import { XunleiApi } from './XunleiApiImpl';
import { WebDavApi } from './WebDavApiImpl';

export class PersonalDriveRegistry {
  static apiFor(platform: SharePlatform): PersonalDriveApi | null {
    switch (platform) {
      case SharePlatform.QUARK:
        return new QuarkApi();
      case SharePlatform.UC:
        return new UcApi();
      case SharePlatform.BAIDU:
        return new BaiduApi();
      case SharePlatform.PAN123:
        return new Pan123Api();
      case SharePlatform.XUNLEI:
        return new XunleiApi();
      case SharePlatform.WEBDAV:
        return new WebDavApi();
      default:
        return null;
    }
  }

  static supportedPlatforms(): SharePlatform[] {
    return [
      SharePlatform.QUARK,
      SharePlatform.UC,
      SharePlatform.BAIDU,
      SharePlatform.PAN123,
      SharePlatform.XUNLEI,
      SharePlatform.WEBDAV
    ];
  }
}
