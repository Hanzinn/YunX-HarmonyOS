/*
 * YunX (云析) 鸿蒙版 - 运行日志缓冲
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 为什么要有它：
 * 真机排查时 hilog 拿不到（用户不方便连 USB），而下载/登录这类问题只看界面根本判断不了
 * 「请求到底发出去没有、服务端回了什么码」。这里在内存里留一份环形日志（默认 800 条），
 * 设置页的「调试日志」可以直接看，也可以一键导出成 txt 交给开发者。
 *
 * 约定：
 * - 只记关键节点（请求方法/主机/状态码/字节数/异常），不记 Cookie、token、直链 query；
 * - 日志本身也走 Log.*，所以 hilog 与页面内容一致；
 * - 环形缓冲，满了丢最旧的，不会吃内存。
 */

export class DebugLog {  private static lines: string[] = [];
  /** 最多保留多少条：800 条大约 100~200KB，够覆盖一次复现 */
  private static readonly MAX_LINES: number = 800;

  /** 追加一条（自动带毫秒时间戳） */
  static add(level: string, tag: string, message: string): void {
    const line = `[${DebugLog.now()}][${level}][${tag}] ${message}`;
    DebugLog.lines.push(line);
    if (DebugLog.lines.length > DebugLog.MAX_LINES) {
      DebugLog.lines.splice(0, DebugLog.lines.length - DebugLog.MAX_LINES);
    }
  }

  static info(tag: string, message: string): void {
    DebugLog.add('I', tag, message);
  }

  static warn(tag: string, message: string): void {
    DebugLog.add('W', tag, message);
  }

  static error(tag: string, message: string): void {
    DebugLog.add('E', tag, message);
  }

  /** 当前全部日志（拷贝一份给 UI，避免边读边写） */
  static snapshot(): string[] {
    return DebugLog.lines.slice(0);
  }

  static text(): string {
    return DebugLog.lines.join('\n');
  }

  static count(): number {
    return DebugLog.lines.length;
  }

  static clear(): void {
    DebugLog.lines = [];
  }

  /**
   * 直链脱敏：只保留 scheme://host/path，去掉 query。
   * 各家直链的 query 里全是签名/token，写进日志等于泄露账号。
   */
  static redactUrl(url: string): string {
    const text: string = url.trim();
    if (text.length === 0) {
      return '(空)';
    }
    const q: number = text.indexOf('?');
    const head: string = q >= 0 ? text.substring(0, q) : text;
    return head.length > 140 ? `${head.substring(0, 140)}…` : head;
  }

  /** 只取主机名，给「请求到哪台机器」这类日志用 */
  static hostOf(url: string): string {
    const m: RegExpExecArray | null = new RegExp('^(?:https?:)?//([^/?#]+)').exec(url.trim());
    return m === null ? '' : m[1];
  }

  private static now(): string {
    const d = new Date();
    const pad = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    const ms = d.getMilliseconds();
    const msText = ms < 10 ? `00${ms}` : (ms < 100 ? `0${ms}` : `${ms}`);
    return `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}.${msText}`;
  }
}
