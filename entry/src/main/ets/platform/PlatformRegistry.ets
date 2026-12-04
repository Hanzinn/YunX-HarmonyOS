/*
 * YunX (云析) 鸿蒙版 - 网盘平台注册表
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端「一个平台一个 Api/Repository」的组织方式：
 * 这里只做平台 → 实现的分发，UI 不直接依赖具体实现类。
 * 新增平台时在 apiFor / allPlatforms 里登记即可。
 */

import { SharePlatform } from '../model/Platform';
import { NetdiskApi } from './NetdiskApi';
import { QuarkApi } from './QuarkApiImpl';
import { UcApi } from './UcApiImpl';
import { Pan123Api } from './Pan123ApiImpl';
import { BaiduApi } from './BaiduApiImpl';
import { XunleiApi } from './XunleiApiImpl';
import { Pan115Api } from './Pan115ApiImpl';
import { C139Api } from './C139ApiImpl';
import { GuangYaApi } from './GuangYaApiImpl';
import { LanzouApi } from './LanzouApiImpl';
import { ILanzouApi } from './ILanzouApiImpl';
import { GitHubApi } from './GitHubApiImpl';
import { AliyunApi } from './AliyunApiImpl';
import { TianyiApi } from './TianyiApiImpl';
import { CtfileApi } from './CtfileApiImpl';
import { FeijipanApi } from './FeijipanApiImpl';
import { WeiyunApi } from './WeiyunApiImpl';
import { WopanApi } from './WopanApiImpl';
import { PikpakApi } from './PikpakApiImpl';
import { WebDavApi } from './WebDavApiImpl';

export class PlatformRegistry {
  /** 取平台实现；未移植的平台返回 null，由 UI 给出「暂未支持」提示 */
  static apiFor(platform: SharePlatform): NetdiskApi | null {
    switch (platform) {
      case SharePlatform.QUARK:
        return new QuarkApi();
      case SharePlatform.UC:
        return new UcApi();
      case SharePlatform.PAN123:
        return new Pan123Api();
      case SharePlatform.BAIDU:
        return new BaiduApi();
      case SharePlatform.XUNLEI:
        return new XunleiApi();
      case SharePlatform.PAN115:
        return new Pan115Api();
      case SharePlatform.C139:
        return new C139Api();
      case SharePlatform.GUANGYA:
        return new GuangYaApi();
      case SharePlatform.LANZOU:
        return new LanzouApi();
      case SharePlatform.ILANZOU:
        return new ILanzouApi();
      case SharePlatform.GITHUB:
        return new GitHubApi();
      case SharePlatform.ALIYUN:
        return new AliyunApi();
      case SharePlatform.TIANYI:
        return new TianyiApi();
      case SharePlatform.CTFILE:
        return new CtfileApi();
      case SharePlatform.FEIJIPAN:
        return new FeijipanApi();
      case SharePlatform.WEIYUN:
        return new WeiyunApi();
      case SharePlatform.WOPAN:
        return new WopanApi();
      case SharePlatform.PIKPAK:
        return new PikpakApi();
      case SharePlatform.WEBDAV:
        return new WebDavApi();
      default:
        return null;
    }
  }

  /** 解析页「支持的平台」列表 */
  static allPlatforms(): SharePlatform[] {
    return [
      SharePlatform.QUARK,
      SharePlatform.UC,
      SharePlatform.XUNLEI,
      SharePlatform.BAIDU,
      SharePlatform.C139,
      SharePlatform.PAN123,
      SharePlatform.PAN115,
      SharePlatform.GUANGYA,
      SharePlatform.ILANZOU,
      SharePlatform.LANZOU,
      SharePlatform.GITHUB,
      SharePlatform.ALIYUN,
      SharePlatform.TIANYI,
      SharePlatform.CTFILE,
      SharePlatform.FEIJIPAN,
      SharePlatform.WEIYUN,
      SharePlatform.WOPAN,
      SharePlatform.PIKPAK
    ];
  }

  static loginUrlOf(platform: SharePlatform): string {
    const api = PlatformRegistry.apiFor(platform);
    return api === null ? '' : api.loginUrl();
  }

  static cookieDomainOf(platform: SharePlatform): string {
    const api = PlatformRegistry.apiFor(platform);
    return api === null ? '' : api.cookieDomain();
  }
}
