/*
 * YunX (云析) 鸿蒙版 - 个人云盘注册表
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { SharePlatform } from '../model/Platform';
import { BaiduApi } from './BaiduApiImpl';
import { C139Api } from './C139ApiImpl';
import { GuangYaApi } from './GuangYaApiImpl';
import { Pan115Api } from './Pan115ApiImpl';
import { Pan123Api } from './Pan123ApiImpl';
import { PersonalDriveApi } from './PersonalDriveApi';
import { QuarkApi } from './QuarkApiImpl';
import { TianyiApi } from './TianyiApiImpl';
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
      case SharePlatform.C139:
        return new C139Api();
      case SharePlatform.PAN115:
        return new Pan115Api();
      case SharePlatform.TIANYI:
        return new TianyiApi();
      case SharePlatform.GUANGYA:
        return new GuangYaApi();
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
      SharePlatform.C139,
      SharePlatform.PAN115,
      SharePlatform.TIANYI,
      SharePlatform.GUANGYA,
      SharePlatform.WEBDAV
    ];
  }
}
