/*
 * YunX (云析) 鸿蒙版 - 字号层级
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 全 App 只用这 6 级字号，避免"有的太大有的太小、没有层次"：
 *
 *   display 24  页面主标题（解析 / 下载 / 我的）
 *   title   20  二级页标题（设置 / 关于 / 账号管理）
 *   head    16  卡片主标题、平台名、文件名（比正文大一档，形成层次）
 *   body    15  列表项主文字、按钮文字
 *   sub     13  次要信息（大小、进度、状态）
 *   cap     11  辅助说明、标签、计数
 *
 * 用法：`.fontSize(Type.head)`。
 * 新增字号前先想清楚能不能用现有 6 级——层级越多越乱。
 */

export class Type {
  static readonly display: number = 24;
  static readonly title: number = 20;
  static readonly head: number = 17;
  static readonly body: number = 16;
  static readonly sub: number = 14;
  static readonly cap: number = 12;
}

/** 常用字重：标题用 Bold，正文用 Normal，强调用 Medium */
export class Weight {
  static readonly strong: FontWeight = FontWeight.Bold;
  static readonly medium: FontWeight = FontWeight.Medium;
  static readonly normal: FontWeight = FontWeight.Normal;
}
