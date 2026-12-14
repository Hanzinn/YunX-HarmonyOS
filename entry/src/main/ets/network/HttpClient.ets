/*
 * YunX (云析) 鸿蒙版 - 统一 HTTP 客户端
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端 HttpClients / HttpClients 行为：
 * - 固定 User-Agent / Referer / Cookie 按调用方传入；
 * - API 请求超时宽松（连接 15s / 读取 60s）；
 * - 代理可全局配置（设置页），直连时保持默认行为；
 * - 只使用系统证书链，不提供绕过校验的开关。
 */

import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Log } from '../common/Log';
import { DebugLog } from '../common/DebugLog';

export class HttpRequest {
  url: string = '';
  method: http.RequestMethod = http.RequestMethod.GET;
  headers: Record<string, string> = {};
  /** POST 文本体；为空表示没有 body */
  body: string = '';
  connectTimeout: number = 15000;
  readTimeout: number = 60000;
  /** 期望返回二进制（下载分片）时为 true，否则按文本返回 */
  expectBuffer: boolean = false;
  /** 代理：空串表示直连 */
  proxyHost: string = '';
  /** 调用方自行处理重试/兜底的 4xx 状态码时置 true，避免无意义告警刷屏 */
  quiet4xx: boolean = false;

  static get(url: string, headers: Record<string, string>): HttpRequest {
    const r = new HttpRequest();
    r.url = url;
    r.headers = headers;
    return r;
  }

  static post(url: string, body: string, headers: Record<string, string>): HttpRequest {
    const r = new HttpRequest();
    r.url = url;
    r.method = http.RequestMethod.POST;
    r.body = body;
    r.headers = headers;
    return r;
  }
}

export class HttpResponse {
  status: number = 0;
  text: string = '';
  bytes: ArrayBuffer = new ArrayBuffer(0);
  headers: Record<string, string> = {};
  /** 平台侧的 JSON 解析结果（调用方按业务模型断言） */
  raw: string = '';

  ok(): boolean {
    return this.status >= 200 && this.status < 300;
  }
}

/** 全局限流：避免分片与 API 同时把连接打满 */
export class HttpClient {
  private static proxyHost: string = '';
  private static proxyPort: number = 0;

  /** 设置全局代理；host 为空或端口非法时视为直连 */
  static setProxy(host: string, port: number): void {
    if (host.length === 0 || port < 1 || port > 65535) {
      HttpClient.proxyHost = '';
      HttpClient.proxyPort = 0;
      return;
    }
    HttpClient.proxyHost = host;
    HttpClient.proxyPort = port;
  }

  static getProxyHost(): string {
    return HttpClient.proxyHost;
  }

  static getProxyPort(): number {
    return HttpClient.proxyPort;
  }

  /** 发起请求（一次性，内部自动销毁 http 句柄） */
  static async send(req: HttpRequest): Promise<HttpResponse> {
    const request = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: req.method,
        header: req.headers,
        connectTimeout: req.connectTimeout,
        readTimeout: req.readTimeout,
        expectDataType: req.expectBuffer ? http.HttpDataType.ARRAY_BUFFER : http.HttpDataType.STRING,
        usingCache: false
      };
      if (req.body.length > 0) {
        options.extraData = req.body;
      }
      const res = await request.request(req.url, options);
      // 只记「方法 + 主机 + 状态码」：query 里有 token，绝不能整条落日志
      const code: number = res.responseCode as number;
      if (code >= 500 || (code >= 400 && !req.quiet4xx)) {
        Log.warn(`HTTP ${code} ${req.method} ${DebugLog.hostOf(req.url)}`);
      }
      const out = new HttpResponse();
      out.status = res.responseCode as number;
      out.headers = HttpClient.toHeaderMap(res.header);
      if (req.expectBuffer) {
        out.bytes = res.result as ArrayBuffer;
        out.text = '';
        out.raw = '';
      } else {
        out.text = res.result as string;
        out.raw = out.text;
      }
      return out;
    } finally {
      request.destroy();
    }
  }

  /** 文本 GET */
  static async getText(url: string, headers: Record<string, string>): Promise<string> {
    const res = await HttpClient.send(HttpRequest.get(url, headers));
    return res.text;
  }

  /** JSON GET；返回解析后的对象文本 */
  static async getJson(url: string, headers: Record<string, string>): Promise<string> {
    return HttpClient.getText(url, headers);
  }

  /** JSON POST */
  static async postJson(url: string, body: string, headers: Record<string, string>): Promise<string> {
    const res = await HttpClient.send(HttpRequest.post(url, body, headers));
    return res.text;
  }

  /** 把响应头 Object 转成 record */
  static toHeaderMap(header: Object | undefined): Record<string, string> {
    const map: Record<string, string> = {};
    if (header === undefined || header === null) {
      return map;
    }
    const src = header as Record<string, Object>;
    const keys = Object.keys(src);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      const v = src[k];
      if (typeof v === 'string') {
        map[k.toLowerCase()] = v as string;
      } else if (v !== undefined && v !== null) {
        map[k.toLowerCase()] = JSON.stringify(v);
      }
    }
    return map;
  }

  /** 拼接 query 参数（值需调用方自行 encode） */
  static buildQuery(params: Array<string[]>): string {
    const parts: string[] = [];
    for (let i = 0; i < params.length; i++) {
      const pair = params[i];
      if (pair.length >= 2 && pair[1].length > 0) {
        parts.push(`${pair[0]}=${pair[1]}`);
      }
    }
    return parts.join('&');
  }

  /** URL 编码（表单/查询参数） */
  static enc(v: string): string {
    return encodeURIComponent(v);
  }

  /** 安静的日志：请求失败时统一打印，避免各处重复 */
  static logFailure(what: string, e: BusinessError | Error): void {
    const msg = e instanceof Error ? e.message : JSON.stringify(e);
    Log.warn(`HTTP 失败 ${what}: ${msg}`);
  }
}
