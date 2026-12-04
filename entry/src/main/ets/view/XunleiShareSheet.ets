/*
 * YunX (云析) 鸿蒙版 - 迅雷分享页 ArkWeb 兜底
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 背景（真机实证）：迅雷的 pan 接口现在**连匿名访问都要 X-Captcha-Token**，
 * 而网页 token 的 captcha 只能靠网页那套 9 盐签名，迅雷轮换盐/版本后本地算不出来
 * （`invalid captcha_sign`）。也就是说纯 HTTP 路线在客户端已经走不通。
 *
 * 兜底方案：用 ArkWeb 加载真实分享页。该站是 Nuxt SSR，文件列表就在
 * `window.__NUXT__.state.share.list` 里，读出来即可；同时用户也能直接在页面里操作下载。
 */

import { webview } from '@kit.ArkWeb';
import { Log } from '../common/Log';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { ShareDetail, ShareFile } from '../model/ShareModels';
import { SharePlatform } from '../model/Platform';

/** 桌面 UA：分享页在移动 UA 下会被折叠成「打开 APP」落地页 */
const XUNLEI_DESKTOP_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
    'Chrome/131.0.0.0 Safari/537.36';

/** 从 Nuxt SSR 状态里抽文件列表，输出规范化 JSON，省得在 ArkTS 里猜字段名 */
const EXTRACT_XUNLEI_JS: string = `(function(){
  try {
    var st = window.__NUXT__ && window.__NUXT__.state;
    var s = st && st.share;
    if (!s) { return JSON.stringify({ ok: false, reason: 'no-state' }); }
    var list = s.list || [];
    var out = [];
    for (var i = 0; i < list.length; i++) {
      var it = list[i] || {};
      var id = it.id || it.file_id || it.gcid || '';
      var name = it.name || it.file_name || it.title || '';
      var size = it.size || it.file_size || 0;
      var kind = String(it.kind || it.type || it.mime_type || '');
      var isDir = !!(it.is_dir || it.dir) || kind.indexOf('folder') >= 0 || kind.indexOf('dir') >= 0;
      if (id && name) {
        out.push({ id: String(id), name: String(name), size: Number(size) || 0, dir: isDir });
      }
    }
    var info = s.shareInfo || {};
    return JSON.stringify({
      ok: true,
      status: info.shareStatus === undefined ? '' : String(info.shareStatus),
      passCodeToken: info.passCodeToken || '',
      files: out
    });
  } catch (e) {
    return JSON.stringify({ ok: false, reason: String(e) });
  }
})()`;

/** 脚本返回的规范化结构 */
interface XunleiWebFile {
  id: string;
  name: string;
  size: number;
  dir: boolean;
}

interface XunleiWebPayload {
  ok?: boolean;
  reason?: string;
  status?: string;
  passCodeToken?: string;
  files?: XunleiWebFile[];
}

@Component
export struct XunleiShareSheet {
  @Prop targetUrl: string = '';
  @Prop shareId: string = '';
  onFiles: (detail: ShareDetail) => void = () => {
  };
  onClose: () => void = () => {
  };
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State loading: boolean = true;
  @State extracting: boolean = false;
  @State statusMsg: string = '正在加载迅雷分享页…';
  private controller: webview.WebviewController = new webview.WebviewController();

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('迅雷分享（网页模式）')
          .fontSize(Type.head)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Button() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(Type.body)
            .fontColor([AppTheme.textSecondary(this.isDark)])
        }
        .width(30)
        .height(30)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(9)
        .onClick(() => {
          this.onClose();
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 8 })

      Text('迅雷验证码签名已轮换，接口路线不可用；这里直接打开官方分享页，文件列表会自动读取。')
        .fontSize(Type.cap)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 8 })

      Stack() {
        Web({ src: this.targetUrl, controller: this.controller })
          .width('100%')
          .height('100%')
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .mixedMode(MixedMode.All)
          .onControllerAttached(() => {
            try {
              this.controller.setCustomUserAgent(XUNLEI_DESKTOP_UA);
            } catch (e) {
            }
          })
          .onPageBegin(() => {
            this.loading = true;
          })
          .onPageEnd(() => {
            this.loading = false;
            this.statusMsg = '页面已加载，正在读取文件列表…';
            this.tryExtract(true);
          })

        if (this.loading) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color($r('app.color.brand_primary'))
        }
      }
      .width('100%')
      .layoutWeight(1)

      Row({ space: 10 }) {
        Text(this.statusMsg)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
          .maxLines(2)
        Button(this.extracting ? '读取中…' : '读取列表')
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .height(38)
          .padding({ left: 16, right: 16 })
          .enabled(!this.extracting)
          .backgroundColor($r('app.color.brand_primary'))
          .fontColor(Color.White)
          .borderRadius(12)
          .onClick(() => {
            this.tryExtract(false);
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 18 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
  }

  private async tryExtract(auto: boolean): Promise<void> {
    if (this.extracting) {
      return;
    }
    this.extracting = true;
    try {
      const raw: string = await this.controller.runJavaScript(EXTRACT_XUNLEI_JS);
      let jsonText: string = raw;
      if (jsonText.startsWith('"') && jsonText.endsWith('"')) {
        jsonText = JSON.parse(jsonText) as string;
      }
      const payload: XunleiWebPayload = JSON.parse(jsonText) as XunleiWebPayload;
      if (payload.ok !== true) {
        this.statusMsg = `暂未读到文件列表（${payload.reason === undefined ? '未知原因' : payload.reason}）`;
        return;
      }
      const files: XunleiWebFile[] = payload.files === undefined ? [] : payload.files;
      if (files.length === 0) {
        // 常见原因：需要提取码、分享失效、或页面还没渲染完
        this.statusMsg = payload.status === 'PASS_CODE_NEED'
          ? '该分享需要提取码，请在页面上输入后再点「读取列表」'
          : '页面里还没有文件（可能分享已失效或需要提取码），可直接在页面上操作';
        return;
      }

      const detail: ShareDetail = new ShareDetail();
      detail.platform = SharePlatform.XUNLEI;
      detail.shareId = this.shareId;
      detail.pwdId = '';
      detail.title = `迅雷分享 ${this.shareId}`;
      const list: ShareFile[] = [];
      for (let i = 0; i < files.length; i++) {
        const item: XunleiWebFile = files[i];
        const file: ShareFile = new ShareFile();
        file.fid = item.id;
        file.name = item.name;
        file.size = item.size;
        file.isDir = item.dir;
        list.push(file);
      }
      detail.files = list;
      this.statusMsg = `已读取 ${list.length} 项`;
      Log.info(`迅雷网页模式读取到 ${list.length} 项`);
      this.onFiles(detail);
    } catch (err) {
      const e = err as Error;
      Log.warn(`迅雷网页模式读取失败：${e.message}`);
      if (!auto) {
        this.statusMsg = `读取失败：${e.message}`;
      }
    } finally {
      this.extracting = false;
    }
  }
}
