/*
 * YunX (云析) 鸿蒙版 - 视频解析器注册表
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { VideoParser } from '../NetdiskApi';
import { DouyinParser } from './DouyinParser';
import { KuaishouParser } from './KuaishouParser';
import { WeiboParser } from './WeiboParser';
import { AcFunParser } from './AcFunParser';
import { BilibiliParser } from './BilibiliParser';
import { XhsParser } from './XhsParser';
import { PixivParser } from './PixivParser';

export class VideoRegistry {
  /** 按顺序探测，命中即返回 */
  static parserFor(url: string): VideoParser | null {
    const parsers = VideoRegistry.all();
    for (let i = 0; i < parsers.length; i++) {
      if (parsers[i].match(url)) {
        return parsers[i];
      }
    }
    return null;
  }

  static all(): VideoParser[] {
    const list: VideoParser[] = [];
    list.push(new DouyinParser());
    list.push(new KuaishouParser());
    list.push(new WeiboParser());
    list.push(new AcFunParser());
    list.push(new BilibiliParser());
    list.push(new XhsParser());
    list.push(new PixivParser());
    return list;
  }
}
