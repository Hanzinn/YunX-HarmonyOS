/*
 * YunX (云析) 鸿蒙版 - 解析页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { pasteboard } from '@kit.BasicServicesKit';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { Log } from '../common/Log';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { DownloadEngine } from '../download/DownloadEngine';
import { DownloadEntry, ShareDetail, ShareFile } from '../model/ShareModels';
import { ParsedShare, platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { ShareLinkParser } from '../network/ShareLinkParser';
import { VideoMedia, VideoResult } from '../platform/NetdiskApi';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { VideoRegistry } from '../platform/video/VideoRegistry';
import { LoginSheet } from './LoginSheet';

class DirRef {
  id: string = '';
  name: string = '';

  constructor(id: string, name: string) {
    this.id = id;
    this.name = name;
  }
}

const PAD_H: number = 16;

@Component
export struct ResolveView {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State input: string = '';
  @State busy: boolean = false;
  @State statusText: string = '';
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

  aboutToAppear(): void {
    this.autoDetectClipboard();
    animateTo({ duration: 300, curve: Curve.EaseOut }, () => {
      this.cardAppeared = true;
    });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.header()
        Scroll() {
          Column({ space: 12 }) {
            this.inputCard()
            if (this.detail !== null && this.files.length > 0) {
              this.fileListCard()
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
      }
      .width('100%')
      .height('100%')

      // 状态提示：悬浮在底部，不推挤内容
      if (this.busy || this.statusText.length > 0) {
        this.inlineStatus()
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet(this.showLogin, this.loginSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark)
    })
  }

  /** 状态提示：悬浮在底部（半透明底 + 左侧图标），不影响内容布局 */
  @Builder
  inlineStatus() {
    Row({ space: 8 }) {
      if (this.busy) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color($r('app.color.brand_primary'))
      } else {
        SymbolGlyph(this.statusIsError ? $r('sys.symbol.exclamationmark_circle_fill') : $r('sys.symbol.info_circle'))
          .fontSize(16)
          .fontColor([this.statusIsError ? $r('app.color.danger') : $r('app.color.brand_primary')])
      }
      Text(this.statusText)
        .fontSize(12)
        .fontColor(this.statusIsError ? $r('app.color.danger') : AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
        .maxLines(2)
    }
    .width('88%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .margin({ bottom: this.bottomPad() })
    .backgroundColor(this.isDark ? '#E61B2029' : '#E6FFFFFF')
    .borderRadius(10)
    .shadow({ radius: 8, color: this.isDark ? '#40000000' : '#26000000', offsetY: 2 })
  }

  @Builder
  loginSheetBuilder() {
    LoginSheet({
      platform: this.loginPlatform,
      onSaved: (cookie: string) => {
        SettingsStore.get().setCookie(this.loginPlatform, cookie);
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
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text('粘贴链接 · 高速下载')
            .fontSize(11)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 1 }) {
          Text(`${DownloadEngine.get().downloadedCount()}`)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text('已完成')
            .fontSize(9)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
  }

  @Builder
  inputCard() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.link'))
          .fontSize(16)
          .fontColor([$r('app.color.brand_primary')])
        Text('分享链接')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')

      TextArea({ text: this.input, placeholder: '粘贴网盘 / 视频分享链接，或整段分享文案' })
        .height(100)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(12)
        .fontSize(14)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .placeholderColor(AppTheme.textSecondary(this.isDark))
        .padding(12)
        .onChange((value: string) => {
          this.input = value;
          this.detect(value);
        })

      Row({ space: 10 }) {
        Button('粘贴')
          .fontSize(13)
          .height(36)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor(AppTheme.textPrimary(this.isDark))
          .borderRadius(10)
          .onClick(() => {
            this.pasteFromClipboard();
          })
        Button('清空')
          .fontSize(13)
          .height(36)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor(AppTheme.textSecondary(this.isDark))
          .borderRadius(10)
          .onClick(() => {
            this.reset();
          })
        Button(this.busy ? '解析中…' : '解析')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .height(40)
          .enabled(!this.busy && this.input.length > 0)
          .backgroundColor($r('app.color.brand_primary'))
          .fontColor(Color.White)
          .borderRadius(12)
          .layoutWeight(1)
          .onClick(() => {
            this.doParse();
          })
      }
      .width('100%')

      // 识别结果放在解析后的文件卡片里，不单独占一行
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(18)
    .padding(16)
    // 入场：输入卡片淡入 + 轻微上浮
    .opacity(this.cardAppeared ? 1 : 0)
    .translate({ y: this.cardAppeared ? 0 : 12 })
    .animation({ duration: 320, curve: Curve.EaseOut })
  }

  @Builder
  loginBanner() {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.lock_fill'))
        .fontSize(16)
        .fontColor([$r('app.color.warning')])
      Text('该平台需要登录后才能解析下载')
        .fontSize(13)
        .fontColor(AppTheme.loginBannerText(this.isDark))
        .layoutWeight(1)
      Button('去登录')
        .fontSize(13)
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
          .color($r('app.color.brand_primary'))
      }
      Text(this.statusText)
        .fontSize(13)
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
  fileListCard() {
    Column({ space: 0 }) {
      Row({ space: 10 }) {
        if (this.dirStack.length > 0) {
          Button() {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(14)
              .fontColor([AppTheme.textPrimary(this.isDark)])
          }
          .width(28)
          .height(28)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(8)
          .onClick(() => {
            this.goBackDir();
          })
        }
        // 平台与提取码整合到文件卡片头部：与内容一体，不单独占卡片
        if (this.parsed !== null) {
          Image(platformLogo(this.parsed.platform))
            .width(16)
            .height(16)
            .borderRadius(4)
        }
        Text(this.headerText())
          .fontSize(12)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`${this.files.length} 项`)
          .fontSize(11)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

      ForEach(this.files, (item: ShareFile, index: number) => {
        Column({ space: 0 }) {
          Row({ space: 12 }) {
            Column() {
              if (item.isDir) {
                SymbolGlyph($r('sys.symbol.folder_fill'))
                  .fontSize(16)
                  .fontColor([$r('app.color.brand_primary')])
              } else {
                SymbolGlyph(this.fileIcon(item.name))
                  .fontSize(16)
                  .fontColor([AppTheme.textSecondary(this.isDark)])
              }
            }
            .width(36)
            .height(36)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .borderRadius(10)

            Column({ space: 3 }) {
              Text(item.name)
                .fontSize(14)
                .fontColor(AppTheme.textPrimary(this.isDark))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(item.isDir ? '文件夹' : DownloadEngine.formatSize(item.size))
                .fontSize(11)
                .fontColor(AppTheme.textSecondary(this.isDark))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            if (item.isDir) {
              Button('打开')
                .fontSize(12)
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
                .fontSize(12)
                .height(28)
                .padding({ left: 14, right: 14 })
                .backgroundColor($r('app.color.brand_primary'))
                .fontColor(Color.White)
                .borderRadius(8)
                .onClick(() => {
                  this.downloadFile(item);
                })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })

          if (index < this.files.length - 1) {
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 68 })
          }
        }
        .width('100%')
      }, (item: ShareFile) => item.fid)
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(18)
    .clip(true)
  }

  private fileIcon(name: string): Resource {
    const dot = name.lastIndexOf('.');
    const ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
    if ('jpg|jpeg|png|gif|webp|bmp|svg|heic'.indexOf(ext) >= 0) {
      return $r('sys.symbol.camera');
    }
    if ('mp4|mkv|avi|mov|flv|wmv|webm|m3u8|ts'.indexOf(ext) >= 0) {
      return $r('sys.symbol.play_circle');
    }
    if ('mp3|flac|wav|aac|ogg|m4a|opus'.indexOf(ext) >= 0) {
      return $r('sys.symbol.waveform');
    }
    if ('zip|rar|7z|tar|gz|bz2|xz'.indexOf(ext) >= 0) {
      return $r('sys.symbol.archivebox');
    }
    if ('apk|hap|exe|msi|dmg|pkg'.indexOf(ext) >= 0) {
      return $r('sys.symbol.square_grid_2x2');
    }
    if ('pdf'.indexOf(ext) >= 0) {
      return $r('sys.symbol.doc_text');
    }
    if ('doc|docx|txt|md|rtf'.indexOf(ext) >= 0) {
      return $r('sys.symbol.doc');
    }
    return $r('sys.symbol.doc_text');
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
        }
        Column({ space: 4 }) {
          Text(this.video === null ? '' : this.video.title)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.video === null ? '' : this.video.author)
            .fontSize(12)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)

      if (this.video !== null) {
        ForEach(this.video.medias, (media: VideoMedia, index: number) => {
          Row({ space: 10 }) {
            Text(media.kind === 'audio' ? '🎵' : '🎬')
              .fontSize(16)
            Text(media.kind === 'audio' ? '音频轨' : '视频')
              .fontSize(13)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Button('下载')
              .fontSize(12)
              .height(30)
              .backgroundColor($r('app.color.brand_primary'))
              .borderRadius(8)
              .onClick(() => {
                this.downloadMedia(media, index);
              })
          }
          .width('100%')
        }, (media: VideoMedia, index: number) => `${index}_${media.kind}`)

        ForEach(this.video.images, (media: VideoMedia, index: number) => {
          Row({ space: 10 }) {
            Text('🖼')
              .fontSize(16)
            Text(`图 ${index + 1}`)
              .fontSize(13)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Button('下载')
              .fontSize(12)
              .height(30)
              .backgroundColor(AppTheme.chipBg(this.isDark))
              .fontColor(AppTheme.textPrimary(this.isDark))
              .borderRadius(8)
              .onClick(() => {
                this.downloadMedia(media, index);
              })
          }
          .width('100%')
        }, (media: VideoMedia, index: number) => `img_${index}`)
      }
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(18)
    .padding(16)
  }

  @Builder
  platformGrid() {
    Column({ space: 10 }) {
      Text('支持的平台')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width('100%')
        .padding({ left: 4 })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(PlatformRegistry.allPlatforms(), (p: SharePlatform) => {
          Row({ space: 6 }) {
            Image(platformLogo(p))
              .width(18)
              .height(18)
              .borderRadius(5)
            Text(platformDisplayName(p))
              .fontSize(12)
              .fontColor(AppTheme.textPrimary(this.isDark))
          }
          .padding({ left: 10, right: 12, top: 7, bottom: 7 })
          .margin({ right: 6, bottom: 6 })
          .backgroundColor(AppTheme.cardBg(this.isDark))
          .borderRadius(16)
          .onClick(() => {
            this.loginPlatform = p;
            this.showLogin = true;
          })
        }, (p: SharePlatform) => p)
      }
      .width('100%')
    }
    .width('100%')
    .margin({ top: 2 })
  }

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }

  /** 文件卡片头部文案：平台名 + 提取码 + 当前路径 */
  private headerText(): string {
    let text = '';
    if (this.parsed !== null) {
      text = platformDisplayName(this.parsed.platform);
      if (this.parsed.pwd.length > 0) {
        text += ` · 提取码 ${this.parsed.pwd}`;
      }
      if (this.detail !== null && this.detail.title.length > 0) {
        text += ` · ${this.detail.title}`;
      }
    } else if (this.detail !== null) {
      text = this.detail.title;
    }
    if (this.dirStack.length > 0) {
      for (let i = 0; i < this.dirStack.length; i++) {
        text += ` / ${this.dirStack[i].name}`;
      }
    }
    return text;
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
    this.recognized = '';
    this.parsed = null;
    this.detail = null;
    this.files = [];
    this.dirStack = [];
    this.video = null;
    this.statusText = '';
    this.statusIsError = false;
    this.needLogin = false;
  }

  private detect(text: string): void {
    const p = ShareLinkParser.parse(text);
    if (p === null) {
      this.recognized = '';
      this.parsed = null;
      return;
    }
    this.parsed = p;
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

  private async autoDetectClipboard(): Promise<void> {
    if (!SettingsStore.get().clipboardDetect) {
      return;
    }
    try {
      const board = pasteboard.getSystemPasteboard();
      const data = await board.getData();
      const text = data.getPrimaryText();
      if (text === undefined || text.length === 0) {
        return;
      }
      const p = ShareLinkParser.parse(text);
      if (p === null) {
        return;
      }
      this.input = text;
      this.detect(text);
      this.toast(`已从剪贴板识别到${platformDisplayName(p.platform)}链接`);
    } catch (e) {
    }
  }

  private async doParse(): Promise<void> {
    if (this.busy) {
      return;
    }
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
      const cookie = SettingsStore.get().getVideoCookie(parser.platform());
      const result = await parser.parse(videoUrl.length > 0 ? videoUrl : this.input, cookie);
      this.video = result;
      if (result.medias.length + result.images.length === 0) {
        this.statusText = '没有解析到可下载的媒体';
        this.statusIsError = true;
      } else {
        this.statusText = '';
      }
    } catch (e) {
      const err = e as Error;
      Log.err('解析失败', err);
      this.statusText = err.message;
      this.statusIsError = true;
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
      if (detail.files.length === 0) {
        this.statusText = '分享里没有文件';
        this.statusIsError = true;
      } else {
        this.statusText = '';
      }
      this.needLogin = false;
    } catch (e) {
      const err = e as Error;
      const msg = err.message;
      if (msg.indexOf('登录') >= 0) {
        this.loginPlatform = share.platform;
        this.needLogin = true;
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
      this.enqueue(entry, item.name);
      this.statusText = '';
    } catch (e) {
      const err = e as Error;
      this.statusText = `获取下载直链失败：${err.message}`;
      this.statusIsError = true;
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
      this.enqueue(entry, item.name);
      this.statusText = '';
    } catch (e) {
      const err = e as Error;
      this.statusText = `获取下载直链失败：${err.message}`;
      this.statusIsError = true;
    } finally {
      this.busy = false;
    }
  }

  private downloadMedia(media: VideoMedia, index: number): void {
    const entry = new DownloadEntry();
    entry.name = this.video === null ? 'video' : this.video.title;
    entry.url = media.url;
    entry.headers = media.headers;
    entry.size = media.size;
    // 文件名必须带序号与扩展名：图集 N 张图共用标题会互相覆盖，只剩最后一张
    const suffix: string = media.kind === 'audio' ? 'm4a' : (media.kind === 'video' ? 'mp4' : 'jpg');
    this.enqueue(entry, `${entry.name}_${index + 1}.${ResolveView.extOf(media.url, suffix)}`);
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
    Log.info(`[DL] 入队 ${fileName} size=${entry.size} → start(${task.id})`);
    engine.start(task.id);
    this.toast(`已开始下载 ${fileName}`);
  }
}
