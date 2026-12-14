/*
 * YunX (云析) 鸿蒙版 - 解析页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { pasteboard } from '@kit.BasicServicesKit';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { Log } from '../common/Log';
import { BookmarkItem, BookmarkStore } from '../common/BookmarkStore';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT, onContentScroll, setTabBarVisible } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { LineIcon } from '../common/LineIcon';
import { FileVisual } from '../common/FileVisual';
import { DownloadEngine } from '../download/DownloadEngine';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { ParsedShare, platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { ShareLinkParser } from '../network/ShareLinkParser';
import { VideoMedia, VideoResult } from '../platform/NetdiskApi';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { VideoRegistry } from '../platform/video/VideoRegistry';
import { LoginSheet } from './LoginSheet';
import { DouyinWebSheet } from './DouyinWebSheet';
import { XunleiShareSheet } from './XunleiShareSheet';

class DirRef {
  id: string = '';
  name: string = '';

  constructor(id: string, name: string) {
    this.id = id;
    this.name = name;
  }
}

const PAD_H: number = 24;

@Component
export struct ResolveView {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @StorageProp('downloadTick') downloadTick: number = 0;
  @StorageProp('foregroundTick') @Watch('onForegroundTick') fgTick: number = 0;
  @StorageLink('accountVersion') accountVersion: number = 0;
  private lastAutoClipText: string = '';
  @State input: string = '';
  @State pwdInput: string = '';
  @State busy: boolean = false;
  /** 状态文案只用于内部判断；对外一律走 toast，不再占用页面布局 */
  @State @Watch('onStatusChange') statusText: string = '';
  @State statusIsError: boolean = false;
  @State recognized: string = '';
  @State parsed: ParsedShare | null = null;
  @State detail: ShareDetail | null = null;
  @State files: ShareFile[] = [];
  @State dirStack: DirRef[] = [];
  @State video: VideoResult | null = null;
  @State showLogin: boolean = false;
  @State loginPlatform: SharePlatform = SharePlatform.QUARK;
  @State needLogin: boolean = false;
  @State cardAppeared: boolean = false;
  /** 解析结果弹窗开关 */
  @State showFiles: boolean = false;
  /** 书签与历史记录弹窗开关 */
  @State showBookmarks: boolean = false;
  @State bookmarks: BookmarkItem[] = [];
  private filesSheetClosing: boolean = false;
  private pendingOpenBookmarks: boolean = false;
  private lastFilesDisappearAt: number = 0;
  /** 抖音网页辅助解析弹窗 */
  @State showDouyinWeb: boolean = false;
  @State douyinWebUrl: string = '';
  /** 抖音无界面网页解析进行中（不弹窗，直接等结果） */
  @State douyinHeadless: boolean = false;
  /** 抖音纯 HTTP 本会话已失败过：之后直接走网页解析，不再白试、不再刷错误日志 */
  @State douyinForceWeb: boolean = false;
  /** 上一次解析用的链接：链接区改了内容就清空下面的解析结果，别让旧作品挂着 */
  @State parsedUrl: string = '';
  /** 迅雷网页模式兜底（接口路线被 captcha 签名轮换挡住） */
  @State showXunleiWeb: boolean = false;
  @State xunleiWebUrl: string = '';
  @State xunleiWebShareId: string = '';

  aboutToAppear(): void {
    this.autoDetectClipboard();
    animateTo({ duration: 300, curve: Curve.EaseOut }, () => {
      this.cardAppeared = true;
    });
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 18 }) {
          this.introSection()
          this.inputCard()
          if (this.needLogin) {
            this.loginBanner()
          }
          // 解析结果卡片：**只有拿到结果才插进来**，没解析时不留空槽（避免中间一大片空白）
          if (this.detail !== null && this.files.length > 0) {
            this.resultCard()
          }

          if (this.video !== null) {
            this.videoCard()
          }
          this.platformGrid()
        }
        .width('100%')
        .padding({ left: PAD_H, right: PAD_H, top: 12, bottom: this.bottomPad() })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      // 底栏显隐：上滑看更多 → 隐藏；下拉 / 滚到顶底 → 立刻恢复
      .onScroll((xOffset: number, yOffset: number) => {
        onContentScroll(yOffset);
      })
      .onScrollEdge((side: Edge) => {
        if (side === Edge.Top || side === Edge.Bottom) {
          setTabBarVisible(true);
        }
      })

      // 抖音网页辅助解析（无界面）：2×2 透明容器里跑 ArkWeb 过 JS 挑战，
      // 成功就直接渲染结果卡片，用户不会再看到一个「网页页面」弹出来
      if (this.douyinHeadless) {
        DouyinWebSheet({
          targetUrl: this.douyinWebUrl,
          headless: true,
          onResolved: (res: VideoResult) => {
            this.douyinHeadless = false;
            // 等待期间用户已经把链接改掉了：这份结果作废，别把上一个作品显示出来
            if (this.parsedUrl.length === 0 || this.parsedUrl !== ResolveView.shareKey(this.input)) {
              this.clearInputFocus();
              return;
            }
            this.video = res;
            this.statusText = '';
            BookmarkStore.get().record(this.douyinWebUrl, res.title, '抖音');
            this.toast('抖音作品提取成功');
            // 隐藏的 Web 卸载后焦点会落回输入框、软键盘自己弹出来：这里主动清掉（再补一次兜住重排时机）
            this.clearInputFocus();
            setTimeout(() => {
              this.clearInputFocus();
            }, 80);
          },
          onGiveUp: () => {
            // 12s 还没拿到：降级成可见的网页弹窗，让用户能手动点「立即提取」
            this.douyinHeadless = false;
            this.showDouyinWeb = true;
            this.statusText = '网页辅助解析超时，已打开网页版手动提取';
            this.statusIsError = false;
            this.clearInputFocus();
          },
          onClose: () => {
            this.douyinHeadless = false;
            this.clearInputFocus();
          }
        })
          // 8×8 + 透明度 0.01：肉眼看不到，但给 ArkWeb 一个真实的布局盒，JS 才能正常跑
          .width(8)
          .height(8)
          .opacity(0.01)
      }
      // 历史弹窗挂在独立空节点上，与文件列表/登录弹窗完全隔离，避免切换时互相触发 onDisappear
      Blank().width(0).height(0)
        .bindSheet($$this.showBookmarks, this.bookmarksSheet(), {
          height: SheetSize.MEDIUM,
          showClose: false,
          dragBar: true,
          backgroundColor: AppTheme.cardBg(this.isDark),
          onDisappear: () => {
            this.showBookmarks = false;
            this.clearInputFocus();
          }
        })
    }
    .width('100%')
    .height('100%')
    // 一个组件只能挂一个 bindSheet，弹窗靠 sheetBuilder 内部分流
    .bindSheet(this.showFiles || this.showLogin || this.showDouyinWeb || this.showXunleiWeb, this.sheetBuilder(), {
      height: this.showFiles ? SheetSize.MEDIUM : SheetSize.LARGE,
      showClose: false,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark),
      onDisappear: () => {
        this.showFiles = false;
        this.showLogin = false;
        this.showDouyinWeb = false;
        this.showXunleiWeb = false;
        this.filesSheetClosing = false;
        this.lastFilesDisappearAt = Date.now();
        this.clearInputFocus();
        if (this.pendingOpenBookmarks) {
          this.pendingOpenBookmarks = false;
          setTimeout(() => {
            this.bookmarks = BookmarkStore.get().list();
            this.showBookmarks = true;
          }, 80);
        }
      }
    })
  }

  @Builder
  sheetBuilder() {
    // ★ 切内容时**先置新标志、再清旧标志**（顺序不能反）：
    //   bindSheet 的可见性是所有 showXxx 的「或」，先置新标志时「或」始终为 true，
    //   不会触发关闭动画 → onDisappear 不会来清场；反过来（先清后置）就会出现
    //   「弹一下又自动关闭」的竞态（历史记录点一条、迅雷网页模式读回文件都踩过）。
    //   这里的顺序只是渲染优先级：同时为 true 时谁先渲染。
    if (this.showLogin) {
      this.loginSheetBuilder()
    } else if (this.showFiles) {
      this.filesSheet()
    } else if (this.showDouyinWeb) {
      this.douyinWebSheetBuilder()
    } else {
      this.xunleiWebSheetBuilder()
    }
  }

  @Builder
  douyinWebSheetBuilder() {
    DouyinWebSheet({
      targetUrl: this.douyinWebUrl,
      onResolved: (res: VideoResult) => {
        this.video = res;
        this.showDouyinWeb = false;
        this.statusText = '';
        BookmarkStore.get().record(this.douyinWebUrl, res.title, '抖音');
        this.toast('抖音作品提取成功');
      },
      onClose: () => {
        this.showDouyinWeb = false;
      }
    })
  }

  @Builder
  xunleiWebSheetBuilder() {
    XunleiShareSheet({
      targetUrl: this.xunleiWebUrl,
      shareId: this.xunleiWebShareId,
      onFiles: (detail: ShareDetail) => {
        this.detail = detail;
        this.files = detail.files;
        this.dirStack = [];
        this.parsed = null;
        // 同样「先置新、再清旧」：可见性「或」全程为 true，不会走关闭动画
        this.showFiles = true;
        this.showXunleiWeb = false;
        this.statusText = '';
        this.toast(`迅雷网页模式：读到 ${detail.files.length} 项`);
      },
      onClose: () => {
        this.showXunleiWeb = false;
      }
    })
  }

  /**
   * 解析结果卡片：显示**文件名**（单文件直接用名字，多文件用「第一个 等 N 项」），点整卡进文件弹窗。
   * 有结果时显示在输入区与平台列表之间，未解析时不占位。
   */
  @Builder
  resultCard() {
    Row({ space: 10 }) {
      Image(platformLogo(this.parsed === null ? SharePlatform.QUARK : this.parsed.platform))
        .width(28)
        .height(28)
        .borderRadius(8)
      Column({ space: 2 }) {
        Text(this.resultName())
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(`${this.platformTitle()} · ${this.files.length} 项 · 点击查看`)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      LineIcon({ name: 'arrow', iconSize: 18, tone: 'muted' })
    }
    .width('100%')
    .padding({ left: 12, right: 8, top: 8, bottom: 8 })
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .onClick(() => {
      this.showFiles = true;
    })
  }

  /** 结果卡片上显示的文件名 */
  private resultName(): string {
    if (this.files.length === 0) {
      return '';
    }
    const first: string = this.files[0].name;
    if (this.files.length === 1) {
      return first.length > 0 ? first : this.platformTitle();
    }
    return `${first} 等 ${this.files.length} 项`;
  }

  /** 状态文案一变就弹 toast：进度提示不占布局，也不再遮挡内容 */
  private onStatusChange(): void {
    const text = this.statusText;
    if (text.length === 0) {
      return;
    }
    promptAction.showToast({
      message: text,
      duration: this.statusIsError ? 3000 : 1500
    });
  }

  @Builder
  loginSheetBuilder() {
    LoginSheet({
      platform: this.loginPlatform,
      onSaved: (cookie: string) => {
        SettingsStore.get().setCookie(this.loginPlatform, cookie);
        this.accountVersion = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
        this.needLogin = false;
        this.showLogin = false;
        this.toast('登录信息已保存');
      },
      onClose: () => {
        this.showLogin = false;
      }
    })
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 10 }) {
        Column({ space: 1 }) {
          Text('云析')
            .fontSize(Type.display)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row({ space: 6 }) {
          LineIcon({ name: 'history', iconSize: 13, tone: 'muted' })
          Text('历史')
            .fontSize(Type.cap)
            .fontWeight(Weight.normal)
            .fontColor(AppTheme.textMuted(this.isDark))
        }
        .padding({ left: 11, right: 13, top: 7, bottom: 7 })
        .backgroundColor(AppTheme.glassBg(this.isDark))
        .borderRadius(17)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .onClick(() => {
          this.clearInputFocus();
          this.bookmarks = BookmarkStore.get().list();
          if (this.filesSheetClosing) {
            this.pendingOpenBookmarks = true;
            return;
          }
          const elapsed = Date.now() - this.lastFilesDisappearAt;
          if (elapsed < 150) {
            setTimeout(() => {
              this.showBookmarks = true;
            }, 150 - elapsed);
          } else {
            this.showBookmarks = true;
          }
        })
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  /** 对齐冰蓝玻璃方案的首页引导，输入区仍保持一屏内可操作。 */
  @Builder
  introSection() {
    Column({ space: 6 }) {
      Text('让内容，自由流动。')
        .fontSize(Type.display)
        .fontWeight(Weight.normal)
        .fontColor(AppTheme.textPrimary(this.isDark))
      Text('粘贴链接，连接你喜欢的每一份内容。')
        .fontSize(Type.cap)
        .fontColor(AppTheme.textSecondary(this.isDark))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 6, bottom: 6 })
  }

  @Builder
  inputCard() {
    Column({ space: 12 }) {
      Row({ space: 7 }) {
        LineIcon({ name: 'link', iconSize: 15, tone: 'brand' })
        Text('分享链接')
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text(this.recognized.length > 0 ? this.recognized : '自动识别平台')
          .fontSize(Type.cap)
          .fontColor(AppTheme.brand(this.isDark))
          .padding({ left: 7, right: 7, top: 4, bottom: 4 })
          .backgroundColor(AppTheme.brandTint(this.isDark))
          .borderRadius(6)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '58%' })
          .flexShrink(1)
      }
      .width('100%')

      Stack({ alignContent: Alignment.BottomStart }) {
        TextArea({ text: this.input, placeholder: '粘贴网盘 / 视频分享链接，或包含链接的整段分享文案' })
          .width('100%')
          .height('100%')
          .fontSize(Type.sub)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .placeholderColor(AppTheme.textMuted(this.isDark))
          .placeholderFont({ size: Type.sub, weight: Weight.normal })
          .borderRadius(16)
          .backgroundColor(Color.Transparent)
          .padding({ left: 13, right: 13, top: 15, bottom: 32 })
          .onChange((value: string) => {
            this.input = value;
            this.detect(value);
            this.dropStaleResult(value);
          })
        Row({ space: 5 }) {
          LineIcon({ name: 'spark', iconSize: 11, tone: 'muted' })
          Text('支持自动识别链接与提取码')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textMuted(this.isDark))
        }
        .padding({ left: 13, bottom: 12 })
        .hitTestBehavior(HitTestMode.None)
      }
      .height(105)
      .width('100%')
      .backgroundColor(this.isDark ? AppTheme.inputBg(true) : '#70FFFFFF')
      .borderRadius(16)
      .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })

      Row({ space: 12 }) {
        Text('提取码')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
        TextInput({ text: this.pwdInput, placeholder: '可选，无提取码可留空' })
          .height(34)
          .layoutWeight(1)
          .backgroundColor(AppTheme.inputBg(this.isDark))
          .borderRadius(9)
          .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
          .fontSize(Type.cap)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .placeholderColor(AppTheme.textMuted(this.isDark))
          .placeholderFont({ size: Type.cap, weight: Weight.normal })
          .padding({ left: 11, right: 11 })
          .onChange((v: string) => { this.pwdInput = v; })
      }
      .width('100%')

      Row({ space: 7 }) {
        Button() {
          Row({ space: 5 }) {
            LineIcon({ name: 'paste', iconSize: 14, tone: 'muted' })
            Text('粘贴').fontSize(Type.sub).fontColor(AppTheme.textMuted(this.isDark))
          }
          .justifyContent(FlexAlign.Center)
        }
        .width(70)
        .height(40)
        .padding(0)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(10)
        .onClick(() => { this.pasteFromClipboard(); })
        Button('清空')
          .fontSize(Type.sub)
          .width(54)
          .height(40)
          .padding(0)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor(AppTheme.textMuted(this.isDark))
          .borderRadius(10)
          .onClick(() => {
            if (!this.busy && (this.input.length > 0 || this.pwdInput.length > 0)) { this.reset(); }
          })
        Button() {
          Row({ space: 6 }) {
            if (this.parsing()) {
              LoadingProgress().width(14).height(14).color(Color.White)
            } else {
              LineIcon({ name: 'search', iconSize: 14, tone: 'white' })
            }
            Text(this.parsing() ? '解析中' : '解析链接')
              .fontSize(Type.sub)
              .fontWeight(Weight.medium)
              .fontColor(Color.White)
              .maxLines(1)
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
        }
        .height(40)
        .padding({ left: 8, right: 8 })
        .layoutWeight(1)
        .enabled(!this.parsing())
        .backgroundColor(this.parsing() ? AppTheme.textSecondary(this.isDark) : AppTheme.buttonBg(this.isDark))
        .linearGradient({
          angle: 120,
          colors: this.parsing()
            ? [[AppTheme.textSecondary(this.isDark), 0], [AppTheme.textSecondary(this.isDark), 1]]
            : [[AppTheme.buttonBg(this.isDark), 0], [AppTheme.gradientEnd(this.isDark), 1]]
        })
        .borderRadius(10)
        .animation({ duration: 160, curve: Curve.EaseOut })
        .onClick(() => { this.doParse(); })
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    // 渐变本身已带透明度；下面不能再叠玻璃底色，否则整块会接近纯白。
    .backgroundColor(Color.Transparent)
    .linearGradient({
      angle: 140,
      colors: this.isDark
        ? [['#B3203040', 0], ['#5C203040', 1]]
        : [['#8CFFFFFF', 0], ['#33FFFFFF', 1]]
    })
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 20, color: AppTheme.glassShadow(this.isDark), offsetY: 6 })
    .opacity(this.cardAppeared ? 1 : 0)
    .translate({ y: this.cardAppeared ? 0 : 12 })
    .animation({ duration: 320, curve: Curve.EaseOut })
  }

  @Builder
  loginBanner() {
    Row({ space: 10 }) {
      LineIcon({ name: 'lock', iconSize: Type.head, tone: 'amber' })
      Text('该平台需要登录后才能解析下载')
        .fontSize(Type.sub)
        .fontColor(AppTheme.loginBannerText(this.isDark))
        .layoutWeight(1)
      Button('去登录')
        .fontSize(Type.sub)
        .height(32)
        .backgroundColor('#D97706')
        .borderRadius(9)
        .onClick(() => {
          this.showLogin = true;
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(AppTheme.loginBannerBg(this.isDark))
    .borderRadius(10)
  }

  @Builder
  statusCard() {
    Row({ space: 10 }) {
      if (this.busy) {
        LoadingProgress()
          .width(20)
          .height(20)
          .color(AppTheme.brand(this.isDark))
      }
      Text(this.statusText)
        .fontSize(Type.sub)
        .fontColor(this.statusIsError ? $r('app.color.danger') : AppTheme.textSecondary(this.isDark))
        .layoutWeight(1)
        .maxLines(3)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.statusIsError ? AppTheme.errorBg(this.isDark) : AppTheme.cardBg(this.isDark))
    .borderRadius(10)
  }

  @Builder
  bookmarksSheet() {
    Column({ space: 0 }) {
      Row({ space: 10 }) {
        Text('解析历史与书签')
          .fontSize(Type.head)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        if (this.bookmarks.length > 0) {
          Button('清理未收藏')
            .fontSize(Type.cap)
            .height(28)
            .padding({ left: 10, right: 10 })
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .fontColor(AppTheme.textSecondary(this.isDark))
            .borderRadius(14)
            .onClick(() => {
              BookmarkStore.get().clearUnstarred();
              this.bookmarks = BookmarkStore.get().list();
            })
        }
        Button() {
          LineIcon({ name: 'close', iconSize: Type.body, tone: 'muted' })
        }
        .width(30)
        .height(30)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(9)
        .onClick(() => {
          this.showBookmarks = false;
        })
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 14, bottom: 12 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

      if (this.bookmarks.length === 0) {
        Column({ space: 8 }) {
          LineIcon({ name: 'history', iconSize: 36, tone: 'muted' })
          Text('暂无解析记录')
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 0 }) {
          ForEach(this.bookmarks, (bm: BookmarkItem, idx: number) => {
            ListItem() {
              Column() {
                Row({ space: 10 }) {
                  Column({ space: 3 }) {
                    Row({ space: 6 }) {
                      if (bm.platformName.length > 0) {
                        Text(bm.platformName)
                          .fontSize(Type.cap)
                          .fontWeight(Weight.medium)
                          .fontColor(AppTheme.brand(this.isDark))
                          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                          .backgroundColor(AppTheme.brandTint(this.isDark))
                          .borderRadius(6)
                      }
                      Text(bm.title)
                        .fontSize(Type.body)
                        .fontWeight(Weight.medium)
                        .fontColor(AppTheme.textPrimary(this.isDark))
                        .layoutWeight(1)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%')

                    Text(bm.pwd.length > 0 ? `${bm.url} · 提取码 ${bm.pwd}` : bm.url)
                      .fontSize(Type.cap)
                      .fontColor(AppTheme.textSecondary(this.isDark))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .onClick(() => {
                    this.input = bm.url;
                    this.detect(bm.url);
                    if (bm.pwd.length > 0) {
                      this.pwdInput = bm.pwd;
                    }
                    this.showBookmarks = false;
                    this.doParse();
                  })

                  Button() {
                    LineIcon({ name: 'star', iconSize: Type.body, tone: bm.starred ? 'amber' : 'muted' })
                  }
                  .width(30)
                  .height(30)
                  .backgroundColor(AppTheme.chipBg(this.isDark))
                  .borderRadius(8)
                  .onClick(() => {
                    BookmarkStore.get().toggleStar(bm.id);
                    this.bookmarks = BookmarkStore.get().list();
                  })

                  Button() {
                    LineIcon({ name: 'trash', iconSize: Type.sub, tone: 'danger' })
                  }
                  .width(30)
                  .height(30)
                  .backgroundColor(AppTheme.dangerBg(this.isDark))
                  .borderRadius(8)
                  .onClick(() => {
                    BookmarkStore.get().remove(bm.id);
                    this.bookmarks = BookmarkStore.get().list();
                  })
                }
                .width('100%')
                .padding({ left: 24, right: 24, top: 12, bottom: 12 })

                if (idx < this.bookmarks.length - 1) {
                  Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })
                }
              }
            }
          }, (bm: BookmarkItem) => `${bm.id}_${bm.starred}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 解析结果弹窗：半屏，大号网盘标题 + 拉开间距的目录路径 + 紧凑文件列表 */
  @Builder
  filesSheet() {
    Column({ space: 0 }) {
      // 第一行：大图标 + 大字号网盘名 + 关闭
      Row({ space: 10 }) {
        if (this.dirStack.length > 0) {
          Button() {
            LineIcon({ name: 'back', iconSize: Type.head, tone: 'muted' })
          }
          .width(30)
          .height(30)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(9)
          .onClick(() => {
            this.goBackDir();
          })
        }
        if (this.parsed !== null) {
          Image(platformLogo(this.parsed.platform))
            .width(28)
            .height(28)
            .borderRadius(7)
        }
        Text(this.platformTitle())
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Button() {
          LineIcon({ name: 'close', iconSize: Type.body, tone: 'muted' })
        }
        .width(30)
        .height(30)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(9)
        .onClick(() => {
          this.filesSheetClosing = true;
          this.showFiles = false;
        })
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 16, bottom: 10 })

      // 第二行：文件夹名称与路径（与网盘名拉开间距，字号加大）
      Row({ space: 6 }) {
        Text(this.pathLine().length > 0 ? this.pathLine() : '根目录')
          .fontSize(Type.body)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${this.files.length} 项`)
          .fontSize(Type.sub)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 2, bottom: 14 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

      List({ space: 0 }) {
        ForEach(this.files, (item: ShareFile, index: number) => {
          ListItem() {
            Column({ space: 0 }) {
              Row({ space: 10 }) {
                Column() {
                  if (item.isDir) {
                    LineIcon({ name: 'folder', iconSize: Type.body, tone: 'brand' })
                  } else {
                    LineIcon({ name: FileVisual.nameOf(item.name), iconSize: Type.body, tone: FileVisual.toneOf(item.name) })
                  }
                }
                .width(32)
                .height(32)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(item.isDir ? AppTheme.brandTint(this.isDark) : AppTheme.chipBg(this.isDark))
                .borderRadius(8)

                Column({ space: 2 }) {
                  Text(item.name)
                    .fontSize(Type.sub)
                    .fontColor(AppTheme.textPrimary(this.isDark))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(item.isDir ? '文件夹' : DownloadEngine.formatSize(item.size))
                    .fontSize(Type.cap)
                    .fontColor(AppTheme.textSecondary(this.isDark))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (item.isDir) {
                  Button('打开')
                    .fontSize(Type.cap)
                    .height(28)
                    .padding({ left: 12, right: 12 })
                    .backgroundColor(AppTheme.chipBg(this.isDark))
                    .fontColor(AppTheme.textPrimary(this.isDark))
                    .borderRadius(8)
                    .onClick(() => {
                      this.openDir(item);
                    })
                } else {
                  Button('下载')
                    .fontSize(Type.cap)
                    .height(28)
                    .padding({ left: 14, right: 14 })
                    .backgroundColor(AppTheme.buttonBg(this.isDark))
                    .fontColor(Color.White)
                    .borderRadius(8)
                    .onClick(() => {
                      this.downloadFile(item);
                    })
                }
              }
              .width('100%')
              .padding({ left: 24, right: 24, top: 9, bottom: 9 })

              if (index < this.files.length - 1) {
                Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 58 })
              }
            }
            .width('100%')
          }
        }, (item: ShareFile) => `${item.fid}_${this.files.length}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  videoCard() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        if (this.video !== null && this.video.cover.length > 0) {
          Image(this.video.cover)
            .width(88)
            .height(66)
            .borderRadius(12)
            .objectFit(ImageFit.Cover)
            .backgroundColor(AppTheme.chipBg(this.isDark))
            // 远程图加载失败时留一行日志（只打主机名），便于把「封面空白」和「没给地址」区分开
            .onError(() => {
              Log.warn(`小红书封面加载失败：${ResolveView.hostOf(this.video === null ? '' : this.video.cover)}`);
            })
        }
        Column({ space: 4 }) {
          Text(this.videoHeadline())
            .fontSize(Type.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.video === null ? '' : this.video.author)
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      // 笔记正文：视频/图集笔记的文案往往只有 desc（没有 title），
      // 原来卡片只显示 title，于是整块空白、看着像「取不到笔记文字」
      if (this.videoDesc().length > 0) {
        Text(this.videoDesc())
          .width('100%')
          .fontSize(Type.sub)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .lineHeight(20)
      }

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

      if (this.video !== null) {
        ForEach(this.video.medias, (media: VideoMedia, index: number) => {
          Row({ space: 10 }) {
            Column() {
              LineIcon({ name: media.kind === 'audio' ? 'waveform' : 'video', iconSize: Type.head, tone: 'brand' })
            }
            .width(34)
            .height(34)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(AppTheme.brandTint(this.isDark))
            .borderRadius(9)

            Text(media.kind === 'audio' ? '音频轨' : '视频')
              .fontSize(Type.body)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Button('下载')
              .fontSize(Type.sub)
              .height(32)
              .padding({ left: 24, right: 24 })
              .backgroundColor(AppTheme.buttonBg(this.isDark))
              .fontColor(Color.White)
              .borderRadius(10)
              .onClick(() => {
                this.downloadMedia(media, index);
              })
          }
          .width('100%')
        }, (media: VideoMedia, index: number) => `${index}_${media.kind}`)

        ForEach(this.video.images, (media: VideoMedia, index: number) => {
          Row({ space: 10 }) {
            Column() {
              LineIcon({ name: 'image', iconSize: Type.head, tone: 'green' })
            }
            .width(34)
            .height(34)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(AppTheme.successBg(this.isDark))
            .borderRadius(9)

            Text(`图 ${index + 1}`)
              .fontSize(Type.body)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Button('下载')
              .fontSize(Type.sub)
              .height(32)
              .padding({ left: 24, right: 24 })
              .backgroundColor(AppTheme.chipBg(this.isDark))
              .fontColor(AppTheme.textPrimary(this.isDark))
              .borderRadius(10)
              .onClick(() => {
                this.downloadMedia(media, index);
              })
          }
          .width('100%')
        }, (media: VideoMedia, index: number) => `img_${index}`)
      }
    }
    .width('100%')
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 20, color: AppTheme.glassShadow(this.isDark), offsetY: 5 })
    .padding(16)
  }

  @Builder
  platformGrid() {
    Column({ space: 12 }) {
      Row() {
        Text('支持的网盘')
          .fontSize(Type.cap)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text('点击平台登录')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
      }
      .width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(ResolveView.sortedPlatforms(), (p: SharePlatform) => {
          Row({ space: 4 }) {
            Image(platformLogo(p)).width(12).height(12).borderRadius(3)
            Text(this.chipName(p))
              .fontSize(Type.cap)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .justifyContent(FlexAlign.Center)
          .width(p === SharePlatform.ILANZOU ? '30%' : p === SharePlatform.FEIJIPAN ? '27%' : '23.5%')
          .height(29)
          .margin({ right: '1.5%', bottom: 6 })
          .backgroundColor(this.isDark ? AppTheme.glassBg(true) : '#8CFFFFFF')
          .borderRadius(10)
          .border({
            width: 1,
            color: SettingsStore.get().getCookie(p).length > 0
              ? AppTheme.loginBorder(this.isDark) : AppTheme.glassBorder(this.isDark)
          })
          .onClick(() => {
            this.loginPlatform = p;
            this.showLogin = true;
          })
        }, (p: SharePlatform) => `${p}_${this.accountVersion}`)
      }
      .width('100%')
      Column({ space: 4 }) {
        Text('视频与图集').fontSize(Type.cap).fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
        Text('抖音 · B 站 · 小红书 · 快手 · 微博 · AcFun · Pixiv')
          .fontSize(Type.cap).fontColor(AppTheme.textMuted(this.isDark))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .margin({ top: 8 })
  }

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }

  /** 视觉顺序对齐方案，保留注册平台的真实能力。 */
  private static sortedPlatforms(): SharePlatform[] {
    const order: SharePlatform[] = [SharePlatform.QUARK, SharePlatform.UC, SharePlatform.PAN123,
      SharePlatform.BAIDU, SharePlatform.XUNLEI, SharePlatform.PAN115, SharePlatform.C139,
      SharePlatform.GUANGYA, SharePlatform.LANZOU, SharePlatform.ALIYUN, SharePlatform.TIANYI,
      SharePlatform.CTFILE, SharePlatform.WEIYUN, SharePlatform.WOPAN, SharePlatform.PIKPAK,
      SharePlatform.WEBDAV, SharePlatform.GITHUB, SharePlatform.FEIJIPAN, SharePlatform.ILANZOU];
    const all: SharePlatform[] = PlatformRegistry.allPlatforms();
    return order.filter((p: SharePlatform) => all.indexOf(p) >= 0);
  }

  private chipName(p: SharePlatform): string {
    if (p === SharePlatform.C139) { return '移动云盘'; }
    if (p === SharePlatform.WEIYUN) { return '微云'; }
    if (p === SharePlatform.WOPAN) { return '联通沃盘'; }
    return platformDisplayName(p);
  }

  /** 主标题：只显示网盘名称，简洁大气 */
  private platformTitle(): string {
    if (this.parsed !== null) {
      return platformDisplayName(this.parsed.platform);
    }
    return this.detail === null ? '分享文件' : this.detail.title;
  }

  /** 副标题：分享标题 + 当前目录（提取码不再显示，避免和主标题挤在一起） */
  private pathLine(): string {
    const parts: string[] = [];
    if (this.detail !== null && this.detail.title.length > 0 &&
      this.detail.title !== this.platformTitle()) {
      parts.push(this.detail.title);
    }
    for (let i = 0; i < this.dirStack.length; i++) {
      parts.push(this.dirStack[i].name);
    }
    return parts.join(' / ');
  }

  private currentPath(): string {
    if (this.detail === null) {
      return '';
    }
    let path = this.detail.title;
    for (let i = 0; i < this.dirStack.length; i++) {
      path += ` / ${this.dirStack[i].name}`;
    }
    return path;
  }

  private toast(msg: string): void {
    promptAction.showToast({ message: msg });
  }

  /** 申请剪贴板读权限（ohos.permission.READ_PASTEBOARD 是 user_grant） */
  private async ensurePasteboardPermission(): Promise<boolean> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const manager = abilityAccessCtrl.createAtManager();
      const result = await manager.requestPermissionsFromUser(ctx, ['ohos.permission.READ_PASTEBOARD']);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (e) {
      const err = e as Error;
      Log.warn(`申请剪贴板权限失败：${err.message}`);
      return false;
    }
  }

  private reset(): void {
    this.input = '';
    this.pwdInput = '';
    this.recognized = '';
    this.parsed = null;
    this.detail = null;
    this.files = [];
    this.dirStack = [];
    this.video = null;
    this.statusText = '';
    this.statusIsError = false;
    this.needLogin = false;
    this.showFiles = false;
    this.parsedUrl = '';
    this.douyinHeadless = false;
  }

  /** 比较用的链接指纹：优先取 URL，取不到就用整串 */
  private static shareKey(text: string): string {
    const url: string = ShareLinkParser.extractUrl(text);
    return url.length > 0 ? url : text.trim();
  }

  private static isDouyinUrl(url: string): boolean {
    return url.indexOf('douyin.com') >= 0 || url.indexOf('iesdouyin.com') >= 0;
  }

  /**
   * 切到抖音无界面网页解析（2×2 透明容器里跑 ArkWeb，成功后直接出结果卡片）。
   * @param target 原始分享 / 短链地址（拿不到 itemId 时直接用它）
   * @param errMessage 纯 HTTP 的失败信息：里面有 itemId 就换成规范的作品页地址
   */
  private startDouyinWeb(target: string, errMessage: string): void {
    const idMatch: RegExpExecArray | null = /itemId=(\d{10,})/.exec(errMessage);
    this.douyinWebUrl = (idMatch !== null && idMatch.length > 1)
      ? `https://www.douyin.com/video/${idMatch[1]}` : target;
    this.douyinHeadless = true;
    this.parsedUrl = ResolveView.shareKey(target.length > 0 ? target : this.input);
    this.statusText = '正在用网页辅助解析…';
    this.statusIsError = false;
  }

  /**
   * 链接区被改成**另一条**分享、但还没点解析时，把上一次的解析结果清掉。
   * 否则下面一直挂着上一个作品，很容易看错、点错下载。
   */
  /**
   * 「正在解析」总开关。
   *
   * `busy` 只管到纯 HTTP 那一段：抖音切到**网页辅助解析**时 `doParse()` 的 finally 已经把 busy 置回 false，
   * 但用户眼里还是「正在解析」——按钮必须继续灰着、显示「解析中」。所以这里把 douyinHeadless 也算进来。
   */
  private parsing(): boolean {
    return this.busy || this.douyinHeadless;
  }

  private dropStaleResult(text: string): void {
    if (this.parsedUrl.length === 0) {
      return;
    }
    if (ResolveView.shareKey(text) === this.parsedUrl) {
      return;
    }
    this.parsedUrl = '';
    this.video = null;
    this.detail = null;
    this.files = [];
    this.dirStack = [];
    this.parsed = null;
    this.douyinHeadless = false;
    this.statusText = '';
    this.statusIsError = false;
  }

  private detect(text: string): void {
    const p = ShareLinkParser.parse(text);
    if (p === null) {
      this.recognized = '';
      this.parsed = null;
      this.pwdInput = '';
      return;
    }
    this.parsed = p;
    this.pwdInput = p.pwd;
    const pwd = p.pwd.length > 0 ? `，提取码 ${p.pwd}` : '';
    this.recognized = `已识别：${platformDisplayName(p.platform)}${pwd}`;
  }

  private async pasteFromClipboard(): Promise<void> {
    try {
      // 鸿蒙 API 12 起读剪贴板需要 READ_PASTEBOARD 运行时授权，未授权直接读会失败
      const granted: boolean = await this.ensurePasteboardPermission();
      if (!granted) {
        this.toast('未获得剪贴板权限，请允许后重试');
        return;
      }
      const board = pasteboard.getSystemPasteboard();
      const data = await board.getData();
      const text = data.getPrimaryText();
      if (text === undefined || text.length === 0) {
        this.toast('剪贴板里没有文本');
        return;
      }
      this.input = text;
      this.detect(text);
    } catch (e) {
      const err = e as Error;
      Log.err('读取剪贴板失败', err);
      this.toast('读取剪贴板失败');
    }
  }

  onForegroundTick(): void {
    this.autoDetectClipboard();
  }

  private async autoDetectClipboard(): Promise<void> {
    if (!SettingsStore.get().clipboardDetect) {
      return;
    }
    try {
      const granted: boolean = await this.ensurePasteboardPermission();
      if (!granted) {
        return;
      }
      const board = pasteboard.getSystemPasteboard();
      const data = await board.getData();
      const text = data.getPrimaryText();
      if (text === undefined || text.length === 0) {
        return;
      }
      if (text === this.lastAutoClipText || text === this.input) {
        return;
      }
      // 只对「像一条分享链接」的内容自动识别：复制一整段日志/文档时里面也可能夹着链接，
      // 但那不是用户想解析的东西（真机：复制调试日志 → 打开 App 被识别成蓝奏云链接）
      if (!ResolveView.looksLikeShareText(text)) {
        return;
      }
      const p = ShareLinkParser.parse(text);
      if (p !== null) {
        this.lastAutoClipText = text;
        this.input = text;
        this.detect(text);
        this.toast(`已从剪贴板识别到${platformDisplayName(p.platform)}链接`);
        return;
      }
      const videoUrl: string = ShareLinkParser.extractUrl(text);
      const vp = VideoRegistry.parserFor(videoUrl.length > 0 ? videoUrl : text);
      if (vp !== null) {
        this.lastAutoClipText = text;
        this.input = text;
        this.recognized = '已识别：视频/图集分享';
        this.toast('已从剪贴板识别到视频/图集链接');
      }
    } catch (e) {
    }
  }

  /** 清除输入框焦点，避免弹窗关闭后软键盘重新弹出 */
  private clearInputFocus(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (e) {
      // 忽略
    }
  }

  private async doParse(): Promise<void> {
    if (this.parsing()) {
      return;
    }
    this.clearInputFocus();
    this.busy = true;
    this.statusText = '';
    this.statusIsError = false;
    this.detail = null;
    this.files = [];
    this.dirStack = [];
    this.video = null;
    this.needLogin = false;
    try {
      const share = ShareLinkParser.parse(this.input);
      if (share !== null) {
        share.pwd = this.pwdInput.trim();
        await this.openShare(share);
        return;
      }
      // 视频站必须用**抠出来的 URL**去请求：整段分享文案（含中文、空格）直接当 URL 会请求失败
      const videoUrl: string = ShareLinkParser.extractUrl(this.input);
      const parser = VideoRegistry.parserFor(videoUrl.length > 0 ? videoUrl : this.input);
      if (parser === null) {
        this.statusText = '这条链接还不在支持范围内';
        this.statusIsError = true;
        return;
      }
      this.statusText = '正在解析视频…';
      // 抖音纯 HTTP 基本都会被 byted_acrawler 拦下（每次都是「换 ttwid 重试」+「解析失败」两条日志）。
      // 本会话失败过一次之后就记住，之后直接走无界面网页解析，不再白试一遍、也不再刷错误日志。
      const targetUrl0: string = videoUrl.length > 0 ? videoUrl : this.input;
      if (this.douyinForceWeb && ResolveView.isDouyinUrl(targetUrl0)) {
        this.startDouyinWeb(targetUrl0, '');
        return;
      }
      const cookie = SettingsStore.get().getVideoCookie(parser.platform());
      const result = await parser.parse(videoUrl.length > 0 ? videoUrl : this.input, cookie);
      this.video = result;
      this.parsedUrl = ResolveView.shareKey(videoUrl.length > 0 ? videoUrl : this.input);
      if (result.medias.length + result.images.length === 0) {
        this.statusText = '没有解析到可下载的媒体';
        this.statusIsError = true;
      } else {
        this.statusText = '';
        BookmarkStore.get().record(videoUrl.length > 0 ? videoUrl : this.input, result.title, '视频/图集');
      }
    } catch (e) {
      const err = e as Error;
      const targetUrl = ShareLinkParser.extractUrl(this.input);
      // 抖音「拿不到作品数据」属于**可恢复**：直接切网页解析，不算错误，不写 error 日志
      const douyinRecoverable: boolean = ResolveView.isDouyinUrl(targetUrl) &&
        (err.message.indexOf('_ROUTER_DATA') >= 0 || err.message.indexOf('videoInfoRes') >= 0 ||
          err.message.indexOf('没有返回作品数据') >= 0 || err.message.indexOf('缺少') >= 0);
      if (douyinRecoverable) {
        this.douyinForceWeb = true;
        this.startDouyinWeb(targetUrl.length > 0 ? targetUrl : this.input, err.message);
      } else {
        Log.err('解析失败', err);
        this.statusText = err.message;
        this.statusIsError = true;
      }
    } finally {
      this.busy = false;
    }
  }

  private async openShare(share: ParsedShare): Promise<void> {
    const api = PlatformRegistry.apiFor(share.platform);
    if (api === null) {
      this.statusText = `${platformDisplayName(share.platform)}暂未支持直接解析`;
      this.statusIsError = true;
      return;
    }
    const cookie = SettingsStore.get().getCookie(share.platform);
    this.statusText = `正在打开${platformDisplayName(share.platform)}分享…`;
    try {
      const detail = await api.resolveShare(share.effectiveShareId(), share.pwd, cookie);
      this.detail = detail;
      this.files = detail.files;
      this.dirStack = [];
      if (detail.files.length === 0) {
        this.statusText = '分享里没有文件';
        this.statusIsError = true;
      } else {
        this.statusText = '';
        BookmarkStore.get().record(
          share.shareUrl.length > 0 ? share.shareUrl : this.input,
          detail.title.length > 0 ? detail.title : platformDisplayName(share.platform),
          platformDisplayName(share.platform),
          share.pwd
        );
        // 解析成功直接弹窗展示文件，不再往页面里插卡片
        // ★ 顺序很重要：**先置 showFiles 再清旧标志**。bindSheet 的可见性是所有标志的「或」，
        //   先置新标志时「或」始终为 true → 不会触发关闭动画 → onDisappear 不会来清场；
        //   反过来（先清后置）就会出现「弹一下又自动关闭」的竞态。
        this.showFiles = true;
        this.showXunleiWeb = false;
        this.showDouyinWeb = false;
        this.parsedUrl = ResolveView.shareKey(share.shareUrl.length > 0 ? share.shareUrl : this.input);
      }
      this.needLogin = false;
    } catch (e) {
      const err = e as Error;
      const msg = err.message;
      if (msg.indexOf('登录') >= 0) {
        this.loginPlatform = share.platform;
        this.needLogin = true;
      }
      // 迅雷的验证码签名被服务端轮换后，接口路线（含匿名）一律 captcha_invalid。
      // 这时改用 ArkWeb 打开官方分享页，从 Nuxt SSR 状态里读文件列表。
      if (share.platform === SharePlatform.XUNLEI &&
        (msg.indexOf('验证码') >= 0 || msg.indexOf('captcha') >= 0)) {
        this.xunleiWebShareId = share.effectiveShareId();
        this.xunleiWebUrl = `https://pan.xunlei.com/s/${this.xunleiWebShareId}` +
          (share.pwd.length > 0 ? `?pwd=${encodeURIComponent(share.pwd)}` : '');
        this.showXunleiWeb = true;
      }
      this.statusText = msg;
      this.statusIsError = true;
    }
  }

  private async openDir(item: ShareFile): Promise<void> {
    if (this.detail === null || this.busy) {
      return;
    }
    const api = PlatformRegistry.apiFor(this.detail.platform);
    if (api === null) {
      return;
    }
    this.busy = true;
    this.statusText = '正在读取目录…';
    this.statusIsError = false;
    try {
      const cookie = SettingsStore.get().getCookie(this.detail.platform);
      const children = await api.listDir(this.detail.shareId, this.detail.pwdId, item.fid, cookie);
      this.dirStack.push(new DirRef(item.fid, item.name));
      this.files = children;
      this.statusText = '';
    } catch (e) {
      const err = e as Error;
      this.statusText = `读取目录失败：${err.message}`;
      this.statusIsError = true;
    } finally {
      this.busy = false;
    }
  }

  private async goBackDir(): Promise<void> {
    if (this.detail === null || this.busy || this.dirStack.length === 0) {
      return;
    }
    this.busy = true;
    try {
      this.dirStack.pop();
      const parentId = this.dirStack.length === 0 ? '' : this.dirStack[this.dirStack.length - 1].id;
      const api = PlatformRegistry.apiFor(this.detail.platform);
      if (api !== null) {
        const cookie = SettingsStore.get().getCookie(this.detail.platform);
        this.files = await api.listDir(this.detail.shareId, this.detail.pwdId, parentId, cookie);
      }
    } catch (e) {
      const err = e as Error;
      this.statusText = err.message;
      this.statusIsError = true;
    } finally {
      this.busy = false;
    }
  }

  /** 解析页下载文件：取链 → 入队 → 直接开始（不用再去下载页手动点开始） */
  private async downloadFile(item: ShareFile): Promise<void> {
    if (this.detail === null || this.busy) {
      return;
    }
    const api = PlatformRegistry.apiFor(this.detail.platform);
    if (api === null) {
      return;
    }
    this.busy = true;
    this.statusText = `正在获取 ${item.name} 的下载直链…`;
    this.statusIsError = false;
    try {
      const cookie = SettingsStore.get().getCookie(this.detail.platform);
      const entry = await api.getDownloadUrl(this.detail.shareId, this.detail.pwdId, item.fid, cookie);
      if (entry.size <= 0 && item.size > 0) {
        entry.size = item.size;
      }
      if (entry.name.length === 0) {
        entry.name = item.name;
      }
      // 用取链接口给的文件名：分享页里的名字常常是占位（蓝奏单文件分享就是「文件」，
      // 没有后缀），真实文件名只有取链响应里才有（蓝奏的 inf、CDN 的 Content-Disposition）
      this.enqueue(entry, entry.name);
      this.statusText = '';
    } catch (e) {
      const err = e as Error;
      Log.warn(`取直链失败（${this.detail.platform}）：${err.message}`);
      if (this.detail.platform === SharePlatform.XUNLEI &&
        (err.message.indexOf('400') >= 0 || err.message.indexOf('验证码') >= 0 ||
          err.message.indexOf('captcha') >= 0 || err.message.indexOf('转存') >= 0)) {
        this.xunleiWebShareId = this.detail.shareId;
        this.xunleiWebUrl = `https://pan.xunlei.com/s/${this.detail.shareId}`;
        // 先置 showXunleiWeb 再清 showFiles：可见性「或」全程为 true，不会触发 onDisappear
        this.showXunleiWeb = true;
        this.showFiles = false;
        this.toast('迅雷直链接口受限，已为您打开网页版可直接下载');
      } else {
        this.statusText = `获取下载直链失败：${err.message}`;
        this.statusIsError = true;
      }
    } finally {
      this.busy = false;
    }
  }

  private async downloadShareFile(item: ShareFile): Promise<void> {
    if (this.detail === null || this.busy) {
      return;
    }
    const api = PlatformRegistry.apiFor(this.detail.platform);
    if (api === null) {
      return;
    }
    this.busy = true;
    this.statusText = `正在获取 ${item.name} 的下载直链…`;
    this.statusIsError = false;
    try {
      const cookie = SettingsStore.get().getCookie(this.detail.platform);
      const entry = await api.getDownloadUrl(this.detail.shareId, this.detail.pwdId, item.fid, cookie);
      // 平台取链接口多数不回文件大小；列表里已经有 size，兜底写进任务，
      // 否则下载页只能显示「未知大小」，进度条也永远 0%。
      if (entry.size <= 0 && item.size > 0) {
        entry.size = item.size;
      }
      if (entry.name.length === 0) {
        entry.name = item.name;
      }
      // 同上：优先用取链接口给的真实文件名
      this.enqueue(entry, entry.name);
      this.statusText = '';
    } catch (e) {
      const err = e as Error;
      Log.warn(`取直链失败（${this.detail.platform}）：${err.message}`);
      if (this.detail.platform === SharePlatform.XUNLEI &&
        (err.message.indexOf('400') >= 0 || err.message.indexOf('验证码') >= 0 ||
          err.message.indexOf('captcha') >= 0 || err.message.indexOf('转存') >= 0)) {
        this.xunleiWebShareId = this.detail.shareId;
        this.xunleiWebUrl = `https://pan.xunlei.com/s/${this.detail.shareId}`;
        // 先置 showXunleiWeb 再清 showFiles：可见性「或」全程为 true，不会触发 onDisappear
        this.showXunleiWeb = true;
        this.showFiles = false;
        this.toast('迅雷直链接口受限，已为您打开网页版可直接下载');
      } else {
        this.statusText = `获取下载直链失败：${err.message}`;
        this.statusIsError = true;
      }
    } finally {
      this.busy = false;
    }
  }

  /**
   * 卡片主标题：title → 正文首行 → 作者。
   * 小红书视频笔记经常**只有 desc 没有 title**，直接用 title 会整块空白。
   */
  private videoHeadline(): string {
    const v = this.video;
    if (v === null) {
      return '';
    }
    const title: string = v.title.trim();
    if (title.length > 0) {
      return title;
    }
    const lines: string[] = ResolveView.tidyLines(v.desc);
    if (lines.length > 0) {
      return lines[0];
    }
    return v.author;
  }

  /**
   * 卡片里要显示的笔记正文。
   * 主标题本身就是「正文首行」时，正文要从**第二行**开始，否则开头会重复一遍（用户反馈过）。
   */
  private videoDesc(): string {
    const v = this.video;
    if (v === null) {
      return '';
    }
    const lines: string[] = ResolveView.tidyLines(v.desc);
    if (lines.length === 0) {
      return '';
    }
    const start: number = v.title.trim().length > 0 ? 0 : 1;
    if (start >= lines.length) {
      return '';
    }
    return lines.slice(start).join('\n');
  }

  /** 正文按行清洗：去掉纯空白行（小红书正文里常有 `\n\t\n` 这种空行白占一行高度） */
  private static tidyLines(raw: string): string[] {
    const out: string[] = [];
    const parts: string[] = raw.split('\n');
    for (let i = 0; i < parts.length; i++) {
      const line: string = parts[i].trim();
      if (line.length > 0) {
        out.push(line);
      }
    }
    return out;
  }

  /**
   * 视频/图集任务的基名：主标题（title → 正文首行 → 作者）过一遍清洗与 30 字截断。
   * 之前直接用 `video.title`，标题为空时会下出 `_1.mp4` 这种没有名字的文件。
   */
  private videoBaseName(): string {
    const v = this.video;
    if (v === null) {
      return 'video';
    }
    const fromHeadline: string = ResolveView.cleanName(this.videoHeadline());
    return fromHeadline.length > 0 ? fromHeadline : 'video';
  }

  /** 去掉换行与文件名非法字符、压缩连续空格，**截到 24 字并抹掉断句处的标点**（加 `_1.mp4` 后整体约 30 字） */
  private static cleanName(raw: string): string {
    if (raw.length === 0) {
      return '';
    }
    const bad: string = '\r\n\t/\\:*?"<>|';
    let out: string = '';
    for (let i = 0; i < raw.length; i++) {
      const ch: string = raw.charAt(i);
      out = out + (bad.indexOf(ch) >= 0 ? ' ' : ch);
    }
    let squeezed: string = '';
    let lastSpace: boolean = false;
    for (let i = 0; i < out.length; i++) {
      const ch: string = out.charAt(i);
      const isSpace: boolean = ch === ' ';
      if (isSpace && lastSpace) {
        continue;
      }
      squeezed = squeezed + ch;
      lastSpace = isSpace;
    }
    const squeezedText: string = squeezed.trim();
    const text: string = squeezedText.length > 24 ? squeezedText.substring(0, 24) : squeezedText;
    // 截断处常常正好停在「，」「、」这类标点上，抹掉收尾的标点与空格，名字看着干净
    const tail: string = '，,、。.；;：:！!？?~～—- 　';
    let end: number = text.length;
    while (end > 0 && tail.indexOf(text.charAt(end - 1)) >= 0) {
      end--;
    }
    return end > 0 ? text.substring(0, end) : text.trim();
  }

  /** 只取主机名：日志里不打印完整直链（带签名参数） */
  private static hostOf(url: string): string {
    if (url.length === 0) {
      return 'none';
    }
    const i: number = url.indexOf('://');
    if (i < 0) {
      return 'inline';
    }
    const rest: string = url.substring(i + 3);
    const slash: number = rest.indexOf('/');
    return slash > 0 ? rest.substring(0, slash) : rest;
  }

  private downloadMedia(media: VideoMedia, index: number): void {
    const entry = new DownloadEntry();
    entry.name = this.videoBaseName();
    entry.url = media.url;
    entry.headers = media.headers;
    entry.size = media.size;
    const suffix: string = media.kind === 'audio' ? 'm4a' : (media.kind === 'video' ? 'mp4' : 'jpg');
    // 只有「不止一条」（多图集 / 双轨）才加序号防覆盖；单个视频 / 单张图就叫原名
    const base: string = this.videoTotalCount() > 1 ? `${entry.name}_${index + 1}` : entry.name;
    this.enqueue(entry, `${base}.${ResolveView.extOf(media.url, suffix)}`);
  }

  /** 视频轨 + 图集的总条数：决定要不要加 `_N` 序号 */
  private videoTotalCount(): number {
    const v = this.video;
    if (v === null) {
      return 0;
    }
    return v.medias.length + v.images.length;
  }

  /**
   * 剪贴板内容是否「像一条分享链接」。
   *
   * 自动识别只在 App 回前台时跑一次，条件必须收紧：复制一整段调试日志/文档时，
   * 里面常常夹着一条分享链接（例如「蓝奏云分享会话未命中缓存，重新落地：https://…」），
   * 不该被当成用户想解析的东西。分享文案通常就一行链接，或「标题 + 链接」两行。
   */
  private static looksLikeShareText(text: string): boolean {
    const trimmed: string = text.trim();
    if (trimmed.length === 0 || trimmed.length > 300) {
      return false;
    }
    let lines: number = 1;
    for (let i = 0; i < trimmed.length; i++) {
      if (trimmed.charAt(i) === '\n') {
        lines++;
        if (lines > 3) {
          return false;
        }
      }
    }
    return true;
  }

  /** 从直链里取扩展名，取不到用兜底值 */
  private static extOf(url: string, fallback: string): string {
    const clean: string = url.split('?')[0];
    const dot: number = clean.lastIndexOf('.');
    if (dot < 0 || dot < clean.length - 6) {
      return fallback;
    }
    const ext: string = clean.substring(dot + 1).toLowerCase();
    if (ext.length === 0 || ext.length > 5) {
      return fallback;
    }
    return ext;
  }

  private enqueue(entry: DownloadEntry, fileName: string): void {
    const engine = DownloadEngine.get();
    const task = engine.create(entry, fileName);
    // 打 task.name 而不是 fileName：同名文件会被加 (1)/(2) 后缀，日志要跟落盘名一致
    engine.start(task.id);
    this.toast(`已开始下载 ${task.name}`);
  }
}
