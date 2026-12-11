/*
 * YunX (云析) 鸿蒙版 - 抖音 ArkWeb 签名解析弹窗
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端 HeadlessWebView + DouyinParser 签名路线：
 * 当纯 HTTP 路线被 byted_acrawler JS 挑战拦截时，用 ArkWeb 加载真实页面，
 * 待挑战通过后从页面 DOM / _ROUTER_DATA / RENDER_DATA / <video> 提取无水印地址。
 */

import { webview } from '@kit.ArkWeb';
import { promptAction } from '@kit.ArkUI';
import { Log } from '../common/Log';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { VideoMedia, VideoResult } from '../platform/NetdiskApi';

const DOUYIN_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

const HOOK_DOUYIN_XHR_JS: string = `(function(){
  if (window.__yunx_hooked) return;
  window.__yunx_hooked = true;
  window.__yunx_dy_detail = null;
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(m, u) {
    this.__yunx_url = String(u || '');
    return origOpen.apply(this, arguments);
  };
  var origSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function() {
    this.addEventListener('load', function() {
      try {
        if (this.__yunx_url && this.__yunx_url.indexOf('/aweme/detail') >= 0 && this.responseText) {
          var j = JSON.parse(this.responseText);
          if (j && j.aweme_detail) window.__yunx_dy_detail = j.aweme_detail;
        }
      } catch (e) {}
    });
    return origSend.apply(this, arguments);
  };
  if (window.fetch) {
    var origFetch = window.fetch;
    window.fetch = function(input) {
      var u = typeof input === 'string' ? input : (input && input.url ? input.url : '');
      return origFetch.apply(this, arguments).then(function(resp) {
        if (u.indexOf('/aweme/detail') >= 0) {
          resp.clone().json().then(function(j) {
            if (j && j.aweme_detail) window.__yunx_dy_detail = j.aweme_detail;
          }).catch(function(){});
        }
        return resp;
      });
    };
  }
})()`;

const EXTRACT_DOUYIN_JS: string = `(function(){
  try {
    var title = '';
    var videos = [];
    var images = [];
    var cover = '';
    var author = '';
    function pickItem(item) {
      if (!item || item.is_ads) return;
      if (item.desc) title = item.desc;
      if (item.author && item.author.nickname) author = item.author.nickname;
      if (item.video && item.video.cover && item.video.cover.url_list && item.video.cover.url_list[0]) {
        cover = item.video.cover.url_list[0];
      }
      if (item.images && item.images.length > 0) {
        for (var j = 0; j < item.images.length; j++) {
          var u = item.images[j].url_list && item.images[j].url_list[0];
          if (u) images.push(u);
        }
      } else if (item.video && item.video.play_addr && item.video.play_addr.url_list && item.video.play_addr.url_list[0]) {
        var v = item.video.play_addr.url_list[0].replace('playwm', 'play');
        videos.push(v);
      }
    }
    if (window.__yunx_dy_detail) {
      pickItem(window.__yunx_dy_detail);
    }
    if (videos.length === 0 && images.length === 0 && window._ROUTER_DATA && window._ROUTER_DATA.loaderData) {
      var ld = window._ROUTER_DATA.loaderData;
      var keys = Object.keys(ld);
      for (var i = 0; i < keys.length; i++) {
        var k = keys[i];
        if (k.indexOf('video_') >= 0 || k.indexOf('note_') >= 0 || k.indexOf('slides_') >= 0) {
          var res = ld[k] && ld[k].videoInfoRes;
          var item = res && res.item_list && res.item_list[0];
          if (item) pickItem(item);
        }
      }
    }
    if (videos.length === 0 && images.length === 0) {
      var rdEl = document.getElementById('RENDER_DATA');
      if (rdEl && rdEl.textContent) {
        try {
          var rd = JSON.parse(decodeURIComponent(rdEl.textContent));
          var rkeys = Object.keys(rd);
          for (var ri = 0; ri < rkeys.length; ri++) {
            var node = rd[rkeys[ri]];
            if (node && node.aweme && node.aweme.detail) {
              pickItem(node.aweme.detail);
              break;
            }
          }
        } catch (e) {}
      }
    }
    if (videos.length === 0 && images.length === 0) {
      var vids = document.querySelectorAll('video');
      for (var vi = 0; vi < vids.length; vi++) {
        var src = vids[vi].currentSrc || vids[vi].src;
        if (!src) {
          var sEl = vids[vi].querySelector('source');
          if (sEl) src = sEl.src;
        }
        if (src && src.indexOf('http') === 0 &&
          src.indexOf('douyinstatic') < 0 && src.indexOf('splash') < 0 &&
          src.indexOf('loading') < 0 && src.indexOf('lf-cdn') < 0 &&
          (src.indexOf('douyinvod') >= 0 || src.indexOf('bytevcloud') >= 0 || src.indexOf('zjcdn') >= 0 || src.indexOf('play') >= 0)) {
          videos.push(src);
        }
      }
    }
    if (!title) title = (document.title || '抖音作品').replace(/\\s*-\\s*抖音$/, '');
    return JSON.stringify({ title: title, author: author, cover: cover, videos: videos, images: images });
  } catch (e) {
    return JSON.stringify({ error: String(e) });
  }
})()`;

interface ExtractedDouyin {
  title?: string;
  author?: string;
  cover?: string;
  videos?: string[];
  images?: string[];
  error?: string;
}

@Component
export struct DouyinWebSheet {
  @Prop targetUrl: string = '';
  /**
   * 无界面模式：只把 Web 塞进一个极小的透明容器里跑 JS 挑战，不画标题/状态/按钮。
   * 外层（ResolveView）用 2×2 + 透明度 0.01 挂它，成功后直接把结果渲染成卡片，
   * 用户看到的就是「点解析 → 出结果」，不再弹出一个网页页面。
   */
  @Prop headless: boolean = false;
  onResolved: (result: VideoResult) => void = () => {
  };
  onClose: () => void = () => {
  };
  /** 无界面模式下长时间拿不到数据时回调，外层好降级到可见的网页弹窗 */
  onGiveUp: () => void = () => {
  };
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State loading: boolean = true;
  @State extracting: boolean = false;
  @State statusMsg: string = '正在加载抖音页面过 JS 挑战…';
  private controller: webview.WebviewController = new webview.WebviewController();
  /** 是否已经成功提取（无界面模式下用它决定要不要 onGiveUp） */
  private resolved: boolean = false;

  build() {
    if (this.headless) {
      // 无界面：只有 Web，尺寸由外层给（2×2），不显示任何文字
      this.webView()
    } else {
      Column({ space: 0 }) {
        Row({ space: 10 }) {
          Text('抖音网页辅助解析')
            .fontSize(Type.head)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .layoutWeight(1)
          Button() {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(Type.body)
              .fontColor([AppTheme.textSecondary(this.isDark)])
          }
          .width(30)
          .height(30)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(9)
          .onClick(() => {
            try {
              this.controller.refresh();
            } catch (e) {
            }
          })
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
        .padding({ left: 16, right: 16, top: 14, bottom: 10 })

        this.webView()

        Row({ space: 10 }) {
          Text(this.statusMsg)
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
            .layoutWeight(1)
            .maxLines(2)
          Button(this.extracting ? '提取中…' : '立即提取')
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
  }

  /** 真正干活的 Web（两种模式共用） */
  @Builder
  webView() {
    Stack() {
      Web({ src: this.targetUrl, controller: this.controller })
        .width('100%')
        .height('100%')
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .mixedMode(MixedMode.All)
        .onControllerAttached(() => {
          try {
            this.controller.setCustomUserAgent(DOUYIN_UA);
          } catch (e) {
          }
        })
        .onLoadIntercept((event) => {
          if (event && event.data) {
            const reqUrl = event.data.getRequestUrl();
            if (reqUrl.length > 0 && !reqUrl.startsWith('http://') && !reqUrl.startsWith('https://')) {
              return true;
            }
          }
          return false;
        })
        .onPageBegin(() => {
          this.loading = true;
          try {
            this.controller.runJavaScript(HOOK_DOUYIN_XHR_JS);
          } catch (e) {
          }
        })
        .onPageEnd(() => {
          this.loading = false;
          this.statusMsg = '页面已加载，正在自动提取作品…';
          try {
            this.controller.runJavaScript(HOOK_DOUYIN_XHR_JS);
          } catch (e) {
          }
          this.tryExtract(true);
          setTimeout(() => {
            this.tryExtract(true);
          }, 1500);
          setTimeout(() => {
            this.tryExtract(true);
          }, 3500);
          if (this.headless) {
            // 无界面模式多试两次，再不行就通知外层降级
            setTimeout(() => {
              this.tryExtract(true);
            }, 6000);
            setTimeout(() => {
              this.tryExtract(true);
            }, 9000);
            setTimeout(() => {
              if (!this.resolved) {
                Log.warn('[DouyinWeb] 无界面模式 12s 未取到媒体，降级到网页弹窗');
                this.onGiveUp();
              }
            }, 12000);
          }
        })

      if (this.loading && !this.headless) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color($r('app.color.brand_primary'))
      }
    }
    .width('100%')
    .height('100%')
  }

  private async tryExtract(auto: boolean): Promise<void> {
    if (this.extracting) {
      return;
    }
    this.extracting = true;
    try {
      const raw = await this.controller.runJavaScript(EXTRACT_DOUYIN_JS);
      let jsonText = raw;
      if (jsonText.startsWith('"') && jsonText.endsWith('"')) {
        jsonText = JSON.parse(jsonText) as string;
      }
      const data = JSON.parse(jsonText) as ExtractedDouyin;
      const vids = data.videos ?? [];
      const imgs = data.images ?? [];
      if (vids.length === 0 && imgs.length === 0) {
        if (!auto) {
          this.statusMsg = '未检测到视频或图集，请等待页面播放或过完验证后点「立即提取」';
          promptAction.showToast({ message: '暂未提取到媒体，请稍后重试' });
        }
        return;
      }
      const res = new VideoResult();
      res.title = data.title ?? '抖音作品';
      res.author = data.author ?? '';
      res.cover = data.cover ?? '';
      for (let i = 0; i < vids.length; i++) {
        const m = new VideoMedia();
        m.url = vids[i];
        m.kind = 'video';
        m.headers = { 'User-Agent': DOUYIN_UA, 'Referer': 'https://www.douyin.com/' };
        res.medias.push(m);
      }
      for (let i = 0; i < imgs.length; i++) {
        const m = new VideoMedia();
        m.url = imgs[i];
        m.kind = 'image';
        m.headers = { 'User-Agent': DOUYIN_UA, 'Referer': 'https://www.douyin.com/' };
        res.images.push(m);
      }
      this.resolved = true;
      this.onResolved(res);
    } catch (e) {
      if (!auto) {
        this.statusMsg = '提取失败，请等待页面加载完成后重试';
      }
    } finally {
      this.extracting = false;
    }
  }
}
