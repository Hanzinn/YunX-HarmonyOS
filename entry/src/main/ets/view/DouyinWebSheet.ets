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

const DOUYIN_MOBILE_UA: string =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 ' +
  '(KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';

const EXTRACT_DOUYIN_JS: string = `(function(){
  try {
    var title = document.title || '抖音作品';
    var videos = [];
    var images = [];
    var cover = '';
    var author = '';
    if (window._ROUTER_DATA && window._ROUTER_DATA.loaderData) {
      var ld = window._ROUTER_DATA.loaderData;
      var keys = Object.keys(ld);
      for (var i = 0; i < keys.length; i++) {
        var k = keys[i];
        if (k.indexOf('video_') >= 0 || k.indexOf('note_') >= 0) {
          var res = ld[k] && ld[k].videoInfoRes;
          var item = res && res.item_list && res.item_list[0];
          if (item) {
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
        }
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
        if (src && src.indexOf('http') === 0) videos.push(src);
      }
    }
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
  onResolved: (result: VideoResult) => void = () => {
  };
  onClose: () => void = () => {
  };
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State loading: boolean = true;
  @State extracting: boolean = false;
  @State statusMsg: string = '正在加载抖音页面过 JS 挑战…';
  private controller: webview.WebviewController = new webview.WebviewController();

  build() {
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

      Stack() {
        Web({ src: this.targetUrl, controller: this.controller })
          .width('100%')
          .height('100%')
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .mixedMode(MixedMode.All)
          .onControllerAttached(() => {
            try {
              this.controller.setCustomUserAgent(DOUYIN_MOBILE_UA);
            } catch (e) {
            }
          })
          .onPageBegin(() => {
            this.loading = true;
          })
          .onPageEnd(() => {
            this.loading = false;
            this.statusMsg = '页面已加载，正在尝试提取作品…';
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
        m.headers = { 'User-Agent': DOUYIN_MOBILE_UA, 'Referer': 'https://www.douyin.com/' };
        res.medias.push(m);
      }
      for (let i = 0; i < imgs.length; i++) {
        const m = new VideoMedia();
        m.url = imgs[i];
        m.kind = 'image';
        m.headers = { 'User-Agent': DOUYIN_MOBILE_UA, 'Referer': 'https://www.douyin.com/' };
        res.images.push(m);
      }
      Log.info(`[DouyinWeb] 提取成功：videos=${vids.length}, images=${imgs.length}`);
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
