/*
 * YunX (云析) 鸿蒙版 - 设置页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { promptAction, router } from '@kit.ArkUI';
import { bundleManager } from '@kit.AbilityKit';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { VideoPlatform, videoPlatformDisplayName } from '../platform/NetdiskApi';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { LoginSheet } from './LoginSheet';

@Extend(Column)
function cardStyle(isDark: boolean) {
  .width('100%')
  .backgroundColor(AppTheme.cardBg(isDark))
  .borderRadius(18)
  .padding({ left: 16, right: 16, top: 4, bottom: 4 })
}

@Component
export struct SettingsView {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State concurrency: number = 1;
  @State chunkMb: number = 1;
  @State saveDir: string = '';
  @State clipboardDetect: boolean = true;
  @State cookieVersion: number = 0;
  @State showSheet: boolean = false;
  @State sheetKind: string = 'login';
  @State loginPlatform: SharePlatform = SharePlatform.QUARK;
  @State editingVideo: VideoPlatform = VideoPlatform.BILIBILI;
  @State videoCookieText: string = '';
  @State cardAppeared: boolean = false;

  aboutToAppear(): void {
    const s = SettingsStore.get();
    this.concurrency = s.concurrency;
    this.chunkMb = Math.max(1, Math.round(s.chunkSize / (1024 * 1024)));
    this.saveDir = s.saveDir;
    this.clipboardDetect = s.clipboardDetect;
    animateTo({ duration: 300, curve: Curve.EaseOut }, () => {
      this.cardAppeared = true;
    });
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 14 }) {
          this.downloadCard()
          this.platformCard()
          this.videoCard()
          this.aboutCard()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: this.bottomPad() })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      // 入场：内容淡入 + 轻微上浮
      .opacity(this.cardAppeared ? 1 : 0)
      .translate({ y: this.cardAppeared ? 0 : 10 })
      .animation({ duration: 300, curve: Curve.EaseOut })
    }
    .width('100%')
    .height('100%')
    .bindSheet(this.showSheet, this.sheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark)
    })
  }

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 10 }) {
        Column({ space: 1 }) {
          Text('设置')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
          Text('下载参数与平台登录')
            .fontSize(11)
            .fontColor(AppTheme.headerSubText())
        }
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
    .linearGradient({
      angle: 135,
      colors: [[$r('app.color.brand_primary'), 0.0], [AppTheme.gradientEnd(this.isDark), 1.0]]
    })
  }

  private videoPlatforms(): VideoPlatform[] {
    return [
      VideoPlatform.BILIBILI,
      VideoPlatform.XHS,
      VideoPlatform.PIXIV,
      VideoPlatform.DOUYIN,
      VideoPlatform.KUAISHOU,
      VideoPlatform.WEIBO,
      VideoPlatform.ACFUN
    ];
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .width('100%')
      .padding({ left: 4 })
  }

  @Builder
  sheetBuilder() {
    if (this.sheetKind === 'login') {
      this.loginSheetContent()
    } else {
      this.videoCookieContent()
    }
  }

  @Builder
  loginSheetContent() {
    LoginSheet({
      platform: this.loginPlatform,
      onSaved: (cookie: string) => {
        SettingsStore.get().setCookie(this.loginPlatform, cookie);
        this.cookieVersion++;
        this.showSheet = false;
        promptAction.showToast({ message: '登录信息已保存' });
      },
      onClose: () => {
        this.showSheet = false;
      }
    })
  }

  @Builder
  videoCookieContent() {
    Column({ space: 12 }) {
      Row() {
        Text(`${videoPlatformDisplayName(this.editingVideo)} · Cookie`)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Button('关闭')
          .fontSize(14)
          .backgroundColor(Color.Transparent)
          .fontColor($r('app.color.brand_primary'))
          .onClick(() => {
            this.showSheet = false;
          })
      }
      .width('100%')
      .padding({ left: 16, right: 8, top: 10 })

      Text('在浏览器里登录后，把整段 Cookie 粘贴到下面。B 站登录后才能解析 DASH 高画质，小红书与 Pixiv 必须登录。')
        .fontSize(12)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .padding({ left: 16, right: 16 })

      TextArea({ text: this.videoCookieText, placeholder: 'SESSDATA=...; bili_jct=...;' })
        .height(160)
        .margin({ left: 16, right: 16 })
        .fontSize(12)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(12)
        .padding(12)
        .onChange((value: string) => {
          this.videoCookieText = value;
        })

      Row({ space: 10 }) {
        Button('清除')
          .fontSize(13)
          .height(38)
          .backgroundColor(AppTheme.dangerBg(this.isDark))
          .fontColor($r('app.color.danger'))
          .borderRadius(10)
          .onClick(() => {
            SettingsStore.get().setVideoCookie(this.editingVideo, '');
            this.videoCookieText = '';
            this.cookieVersion++;
            this.showSheet = false;
            promptAction.showToast({ message: '已清除该平台 Cookie' });
          })
        Blank()
        Button('保存')
          .fontSize(14)
          .height(38)
          .padding({ left: 24, right: 24 })
          .borderRadius(10)
          .onClick(() => {
            SettingsStore.get().setVideoCookie(this.editingVideo, this.videoCookieText.trim());
            this.cookieVersion++;
            this.showSheet = false;
            promptAction.showToast({ message: '已保存' });
          })
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
  }

  @Builder
  downloadCard() {
    this.sectionTitle('下载')
    Column() {
      Column({ space: 16 }) {
        Column({ space: 4 }) {
          Row() {
            Text('并发分片数')
              .fontSize(14)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Text(`${this.concurrency}`)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.brand_primary'))
          }
          .width('100%')
          .margin({ top: 12 })
          Slider({
            value: this.concurrency,
            min: 1,
            max: 32,
            step: 1,
            style: SliderStyle.OutSet
          })
            .width('100%')
            .onChange((value: number) => {
              this.concurrency = Math.round(value);
              const s = SettingsStore.get();
              s.concurrency = this.concurrency;
              s.save();
            })
        }

        Row() {
          Text('分片大小')
            .fontSize(14)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .layoutWeight(1)
          Row({ space: 6 }) {
            ForEach([1, 2, 4, 8], (mb: number) => {
              Text(`${mb}MB`)
                .fontSize(12)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor(this.chunkMb === mb ? $r('app.color.brand_primary') : AppTheme.chipBg(this.isDark))
                .fontColor(this.chunkMb === mb ? Color.White : AppTheme.textPrimary(this.isDark))
                .borderRadius(16)
                .onClick(() => {
                  this.chunkMb = mb;
                  const s = SettingsStore.get();
                  s.chunkSize = mb * 1024 * 1024;
                  s.save();
                })
            }, (mb: number) => `${mb}`)
          }
        }
        .width('100%')

        Text('修改后：新任务立即生效；已暂停的任务点「继续」时会按新分片大小重排（已完成进度保留）')
          .fontSize(10)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .width('100%')

        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

        Row() {
          Column({ space: 2 }) {
            Text('保存目录')
              .fontSize(14)
              .fontColor(AppTheme.textPrimary(this.isDark))
            Text(this.saveDir)
              .fontSize(10)
              .fontColor(AppTheme.textSecondary(this.isDark))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

        Row() {
          Column({ space: 2 }) {
            Text('复制链接后自动提示解析')
              .fontSize(14)
              .fontColor(AppTheme.textPrimary(this.isDark))
            Text('回到应用时读取剪贴板')
              .fontSize(10)
              .fontColor(AppTheme.textSecondary(this.isDark))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.clipboardDetect })
            .selectedColor($r('app.color.brand_primary'))
            .onChange((isOn: boolean) => {
              this.clipboardDetect = isOn;
              const s = SettingsStore.get();
              s.clipboardDetect = isOn;
              s.save();
            })
        }
        .width('100%')
        .margin({ bottom: 8 })
      }
      .width('100%')
    }
    .cardStyle(this.isDark)
  }

  @Builder
  platformCard() {
    this.sectionTitle('网盘登录')
    Column() {
      Column({ space: 0 }) {
        ForEach(PlatformRegistry.allPlatforms(), (p: SharePlatform, index: number) => {
          Column({ space: 0 }) {
            Row({ space: 12 }) {
              Image(platformLogo(p))
                .width(26)
                .height(26)
                .borderRadius(7)
              Text(platformDisplayName(p))
                .fontSize(14)
                .fontColor(AppTheme.textPrimary(this.isDark))
                .layoutWeight(1)
              Text(SettingsStore.get().getCookie(p).length > 0 ? '已登录' : '未登录')
                .fontSize(11)
                .fontColor(SettingsStore.get().getCookie(p).length > 0 ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))
              Button(SettingsStore.get().getCookie(p).length > 0 ? '重新登录' : '登录')
                .fontSize(12)
                .height(30)
                .backgroundColor(AppTheme.chipBg(this.isDark))
                .fontColor(AppTheme.textPrimary(this.isDark))
                .borderRadius(8)
                .onClick(() => {
                  this.loginPlatform = p;
                  this.sheetKind = 'login';
                  this.showSheet = true;
                })
            }
            .width('100%')
            .padding({ top: 12, bottom: 12 })

            if (index < PlatformRegistry.allPlatforms().length - 1) {
              Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)
            }
          }
          .width('100%')
        }, (p: SharePlatform) => `${p}_${this.cookieVersion}`)
      }
      .width('100%')
    }
    .cardStyle(this.isDark)
  }

  @Builder
  videoCard() {
    this.sectionTitle('视频平台')
    Column() {
      Column({ space: 0 }) {
        Text('粘贴浏览器 Cookie（B 站登录后可解析 DASH 高画质）')
          .fontSize(11)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .width('100%')
          .padding({ top: 12, bottom: 4 })

        ForEach(this.videoPlatforms(), (p: VideoPlatform, index: number) => {
          Column({ space: 0 }) {
            Row({ space: 12 }) {
              Text(videoPlatformDisplayName(p))
                .fontSize(14)
                .fontColor(AppTheme.textPrimary(this.isDark))
                .layoutWeight(1)
              Text(SettingsStore.get().getVideoCookie(p).length > 0 ? '已设置' : '未设置')
                .fontSize(11)
                .fontColor(SettingsStore.get().getVideoCookie(p).length > 0 ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))
              Button('Cookie')
                .fontSize(12)
                .height(30)
                .backgroundColor(AppTheme.chipBg(this.isDark))
                .fontColor(AppTheme.textPrimary(this.isDark))
                .borderRadius(8)
                .onClick(() => {
                  this.editingVideo = p;
                  this.videoCookieText = SettingsStore.get().getVideoCookie(p);
                  this.sheetKind = 'video';
                  this.showSheet = true;
                })
            }
            .width('100%')
            .padding({ top: 10, bottom: 10 })

            if (index < this.videoPlatforms().length - 1) {
              Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)
            }
          }
          .width('100%')
        }, (p: VideoPlatform) => `${p}_${this.cookieVersion}`)
      }
      .width('100%')
    }
    .cardStyle(this.isDark)
  }

  @Builder
  aboutCard() {
    this.sectionTitle('关于')
    Column() {
      Column({ space: 8 }) {
        Row({ space: 10 }) {
          Image($r('app.media.app_icon'))
            .width(40)
            .height(40)
            .borderRadius(10)
          Column({ space: 2 }) {
            Text('云析 YunX · 鸿蒙版')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.textPrimary(this.isDark))
            Text(`${this.appVersion()} · 移植自 Android 版`)
              .fontSize(11)
              .fontColor(AppTheme.textSecondary(this.isDark))
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .margin({ top: 12 })

        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

        Text('原项目：github.com/CYQawa/YunX')
          .fontSize(11)
          .fontColor(AppTheme.textSecondary(this.isDark))
        Text('本移植同样遵循 AGPL-3.0 开源协议')
          .fontSize(11)
          .fontColor(AppTheme.textSecondary(this.isDark))
        Text('BT / 磁力、HLS 分片下载、B 站音视频合轨、上传与转存清理在鸿蒙版尚未移植')
          .fontSize(11)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .margin({ bottom: 8 })

        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('调试日志')
              .fontSize(13)
              .fontColor(AppTheme.textPrimary(this.isDark))
            Text('查看解析 / 下载每一步的请求与状态码，可导出 txt')
              .fontSize(10)
              .fontColor(AppTheme.textSecondary(this.isDark))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Button('打开')
            .fontSize(12)
            .height(30)
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .fontColor(AppTheme.textPrimary(this.isDark))
            .borderRadius(8)
            .onClick(() => {
              router.pushUrl({ url: 'pages/DebugLogPage' });
            })
        }
        .width('100%')
        .margin({ bottom: 4 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .cardStyle(this.isDark)
  }

  /** 读取真实版本号（AppScope/app.json5 里的 versionName），避免关于页写死版本 */
  private appVersion(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName;
    } catch (e) {
      return '未知版本';
    }
  }
}
