/*
 * YunX (云析) 鸿蒙版 - 个人云盘管理（二级页）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 从「我的 → 个人云盘」进入。
 * 支持夸克 / UC / 百度 / 123 云盘 / 迅雷：
 * - 查看空间配额（已用 / 总容量）
 * - 浏览目录与搜索过滤
 * - 获取直链并一键加入下载队列
 * - 新建文件夹、重命名、删除（二次确认）
 */

import { promptAction, router } from '@kit.ArkUI';
import { Log } from '../common/Log';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { GlassBackground } from '../common/GlassBackground';
import { LineIcon } from '../common/LineIcon';
import { FileVisual } from '../common/FileVisual';
import { DownloadEngine } from '../download/DownloadEngine';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { ShareFile } from '../model/ShareModels';
import { DriveQuota } from '../platform/PersonalDriveApi';
import { PersonalDriveRegistry } from '../platform/PersonalDriveRegistry';
import { WebDavApi } from '../platform/WebDavApiImpl';
import { LoginSheet } from '../view/LoginSheet';

class DriveCrumb {
  id: string = '';
  name: string = '';

  constructor(id: string, name: string) {
    this.id = id;
    this.name = name;
  }
}

@Entry
@Component
struct CloudDrivePage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  /** 登录/退出/换号后 SettingsStore 会递增 accountVersion；用它驱动页面实时刷新 */
  @StorageLink('accountVersion') @Watch('onAccountVersionChanged') accountVersion: number = 0;
  @State activePlatform: SharePlatform = SharePlatform.QUARK;
  @State loggedIn: boolean = false;
  @State files: ShareFile[] = [];
  @State crumbs: DriveCrumb[] = [];
  @State quota: DriveQuota | null = null;
  @State loading: boolean = false;
  @State errorMsg: string = '';
  @State searchKeyword: string = '';

  // 弹窗控制（单 bindSheet 分流）
  @State showLogin: boolean = false;
  @State showNewFolder: boolean = false;
  @State showRename: boolean = false;
  @State showWebDav: boolean = false;
  @State davUrl: string = '';
  @State davUser: string = '';
  @State davPass: string = '';
  @State folderNameInput: string = '';
  @State renameTarget: ShareFile | null = null;
  @State renameInput: string = '';
  @State submitting: boolean = false;
  /** 目录请求代次：切换平台/目录、刷新或登录后，旧请求的回写一律丢弃 */
  private loadSeq: number = 0;

  aboutToAppear(): void {
    // 优先选中第一个已登录的平台
    const list = PersonalDriveRegistry.supportedPlatforms();
    for (let i = 0; i < list.length; i++) {
      if (SettingsStore.get().getCookie(list[i]).length > 0) {
        this.activePlatform = list[i];
        break;
      }
    }
    this.loadCurrentDir();
  }

  build() {
    Stack() {
      GlassBackground()
      Column({ space: 0 }) {
        this.header()
        this.platformTabs()

        if (!this.loggedIn) {
          this.notLoggedInState()
        } else {
          Column({ space: 10 }) {
            if (this.quota !== null && this.quota.total > 0) {
              this.quotaCard()
            }
            this.toolbarRow()

            if (this.loading) {
              Column({ space: 10 }) {
                LoadingProgress()
                  .width(32)
                  .height(32)
                  .color(AppTheme.brand(this.isDark))
                Text('正在加载云盘文件…')
                  .fontSize(Type.sub)
                  .fontColor(AppTheme.textSecondary(this.isDark))
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else if (this.errorMsg.length > 0) {
              Column({ space: 12 }) {
                LineIcon({ name: 'info', iconSize: 36, tone: 'danger' })
                Text(this.errorMsg)
                  .fontSize(Type.sub)
                  .fontColor(AppTheme.textSecondary(this.isDark))
                  .textAlign(TextAlign.Center)
                  .padding({ left: 24, right: 24 })
                Button('重试')
                  .fontSize(Type.sub)
                  .height(34)
                  .padding({ left: 18, right: 18 })
                  .backgroundColor(AppTheme.buttonBg(this.isDark))
                  .fontColor(Color.White)
                  .borderRadius(17)
                  .onClick(() => {
                    this.loadCurrentDir();
                  })
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else if (this.filteredFiles().length === 0) {
              Column({ space: 10 }) {
                LineIcon({ name: 'folder', iconSize: 38, tone: 'muted' })
                Text(this.searchKeyword.length > 0 ? '没有匹配的文件' : '当前目录为空')
                  .fontSize(Type.sub)
                  .fontColor(AppTheme.textSecondary(this.isDark))
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else {
              Column() {
                List({ space: 0 }) {
                  ForEach(this.filteredFiles(), (item: ShareFile, index: number) => {
                    ListItem() {
                      Column() {
                        this.fileRow(item)
                        if (index < this.filteredFiles().length - 1) {
                          Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 60 })
                        }
                      }
                      .width('100%')
                    }
                  }, (item: ShareFile) => `${item.fid}_${item.name}_${item.size}`)
                }
                .width('100%')
                .layoutWeight(1)
                .scrollBar(BarState.Off)
              }
              .width('100%')
              .layoutWeight(1)
              .backgroundColor(AppTheme.glassBg(this.isDark))
              .borderRadius(18)
              .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
              .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
              .clip(true)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 24, right: 24, top: 8, bottom: Math.max(16, this.navBarH + 12) })
        }
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .bindSheet(this.showLogin || this.showNewFolder || this.showRename || this.showWebDav, this.sheetBuilder(), {
      height: this.showLogin ? SheetSize.LARGE : SheetSize.MEDIUM,
      showClose: false,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark),
      onDisappear: () => {
        this.showLogin = false;
        this.showNewFolder = false;
        this.showRename = false;
        this.showWebDav = false;
      }
    })
  }

  @Builder
  sheetBuilder() {
    if (this.showLogin) {
      LoginSheet({
        platform: this.activePlatform,
        onSaved: (cookie: string) => {
          // 先清 UI 状态，再写 SettingsStore：setCookie 会递增 accountVersion，
          // 由 onAccountVersionChanged 统一刷新登录态与当前目录（只发一轮请求）
          this.showLogin = false;
          this.crumbs = [];
          this.quota = null;
          this.searchKeyword = '';
          SettingsStore.get().setCookie(this.activePlatform, cookie);
        },
        onClose: () => {
          this.showLogin = false;
        }
      })
    } else if (this.showWebDav) {
      this.webDavSheet()
    } else if (this.showNewFolder) {
      this.newFolderSheet()
    } else {
      this.renameSheet()
    }
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 10 }) {
        Button() {
          LineIcon({ name: 'back', iconSize: 18, tone: 'muted' })
        }
        .width(34)
        .height(34)
        .padding(0)
        .backgroundColor(AppTheme.glassBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .onClick(() => {
          router.back();
        })

        Text('个人云盘')
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (this.loggedIn) {
          Button() {
            LineIcon({ name: 'folder_add', iconSize: 18, tone: 'brand' })
          }
          .width(34)
          .height(34)
          .padding(0)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(10)
          .accessibilityText('新建文件夹')
          .onClick(() => {
            this.folderNameInput = '';
            this.showNewFolder = true;
          })

          Button() {
            LineIcon({ name: 'refresh', iconSize: 16, tone: 'muted' })
          }
          .width(34)
          .height(34)
          .padding(0)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(10)
          .accessibilityText('刷新目录')
          .onClick(() => {
            this.loadCurrentDir();
          })
        }
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  @Builder
  platformTabs() {
    Scroll() {
      Row({ space: 8 }) {
        // key 带 accountVersion：登录/退出后强制重建平台项，名称后的 ✔ 才会实时出现/消失
        // （ForEach 只按 key 复用子节点，直接读 SettingsStore 的 if 条件不会随账号变化刷新）
        ForEach(PersonalDriveRegistry.supportedPlatforms(), (p: SharePlatform) => {
          Row({ space: 6 }) {
            Image(platformLogo(p))
              .width(18)
              .height(18)
              .borderRadius(5)
            Text(platformDisplayName(p))
              .fontSize(Type.cap)
              .fontWeight(this.activePlatform === p ? Weight.medium : Weight.normal)
              .fontColor(this.activePlatform === p ? Color.White : AppTheme.textPrimary(this.isDark))
            if (SettingsStore.get().getCookie(p).length > 0) {
              // 选中态是蓝底白字，用白色勾；其余平台沿用绿色勾
              LineIcon({ name: 'check', iconSize: 12, tone: this.activePlatform === p ? 'white' : 'green' })
            }
          }
          .padding({ left: 10, right: 12, top: 7, bottom: 7 })
          .backgroundColor(this.activePlatform === p ? AppTheme.buttonBg(this.isDark) : AppTheme.glassBg(this.isDark))
          .borderRadius(16)
          .border({
            width: 1,
            color: this.activePlatform === p ? Color.Transparent : AppTheme.glassBorder(this.isDark)
          })
          .onClick(() => {
            if (this.activePlatform !== p) {
              this.activePlatform = p;
              this.crumbs = [];
              this.searchKeyword = '';
              this.quota = null;
              this.loadCurrentDir();
            }
          })
        }, (p: SharePlatform) => `${p}_${this.accountVersion}`)
      }
      .padding({ left: 24, right: 24, top: 6, bottom: 6 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  quotaCard() {
    Column({ space: 6 }) {
      Row() {
        Text('存储空间')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
        Text(`${DownloadEngine.formatSize(this.quota?.used ?? 0)} / ${DownloadEngine.formatSize(this.quota?.total ?? 0)}`)
          .fontSize(Type.cap)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')

      Progress({
        value: this.quotaPercent(),
        total: 100,
        type: ProgressType.Linear
      })
        .width('100%')
        .height(5)
        .color(this.quotaPercent() > 90 ? $r('app.color.danger') : AppTheme.brand(this.isDark))
        .backgroundColor(AppTheme.divider(this.isDark))
        .borderRadius(3)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
  }

  @Builder
  toolbarRow() {
    Column({ space: 8 }) {
      TextInput({ text: this.searchKeyword, placeholder: '搜索当前目录文件' })
        .height(40)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(14)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .fontSize(Type.sub)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .placeholderColor(AppTheme.textSecondary(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .padding({ left: 12, right: 12 })
        .onChange((v: string) => {
          this.searchKeyword = v;
        })

      if (this.crumbs.length > 0) {
        Row({ space: 8 }) {
          Button() {
            Row({ space: 4 }) {
              LineIcon({ name: 'back', iconSize: 13, tone: 'brand' })
              Text('上一级')
                .fontSize(Type.cap)
                .fontColor(AppTheme.brand(this.isDark))
            }
          }
          .height(28)
          .padding({ left: 10, right: 12 })
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(14)
          .onClick(() => {
            this.goBackDir();
          })

          Text(this.breadcrumbText())
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
      }
    }
    .width('100%')
  }

  @Builder
  fileRow(item: ShareFile) {
    Row({ space: 6 }) {
      Column() {
        LineIcon({ name: item.isDir ? 'folder' : FileVisual.nameOf(item.name), iconSize: 18,
          tone: item.isDir ? 'brand' : FileVisual.toneOf(item.name) })
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(item.isDir ? AppTheme.brandTint(this.isDark) : AppTheme.chipBg(this.isDark))
      .borderRadius(10)

      Column({ space: 2 }) {
        Text(item.name)
          .fontSize(Type.body)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(item.isDir ? '文件夹' : DownloadEngine.formatSize(item.size))
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => {
        if (item.isDir) {
          this.openDir(item);
        }
      })

      if (item.isDir) {
        Button() {
          LineIcon({ name: 'arrow', iconSize: 16, tone: 'brand' })
        }
        .width(30)
        .height(30)
        .padding(0)
        .accessibilityText('打开文件夹')
        .backgroundColor(Color.Transparent)
        .borderRadius(9)
        .onClick(() => {
          this.openDir(item);
        })
      } else {
        Button() {
          LineIcon({ name: 'download', iconSize: 16, tone: 'brand' })
        }
        .width(30)
        .height(30)
        .padding(0)
        .backgroundColor(AppTheme.brandTint(this.isDark))
        .borderRadius(9)
        .accessibilityText('下载文件')
        .onClick(() => {
          this.downloadPersonalFile(item);
        })
      }

      Button() {
        LineIcon({ name: 'edit', iconSize: 15, tone: 'muted' })
      }
      .width(30)
      .height(30)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .borderRadius(9)
      .accessibilityText('重命名')
      .onClick(() => {
        this.renameTarget = item;
        this.renameInput = item.name;
        this.showRename = true;
      })

      Button() {
        LineIcon({ name: 'trash', iconSize: 15, tone: 'danger' })
      }
      .width(30)
      .height(30)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .borderRadius(9)
      .accessibilityText('删除')
      .onClick(() => {
        this.confirmDelete(item);
      })
    }
    .width('100%')
    .padding({ left: 14, right: 8, top: 12, bottom: 12 })
  }

  @Builder
  notLoggedInState() {
    Column({ space: 14 }) {
      Image(platformLogo(this.activePlatform))
        .width(56)
        .height(56)
        .borderRadius(14)
      Text(`尚未登录${platformDisplayName(this.activePlatform)}`)
        .fontSize(Type.head)
        .fontWeight(Weight.strong)
        .fontColor(AppTheme.textPrimary(this.isDark))
      Text('登录后即可浏览个人文件、新建文件夹或高速下载')
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .textAlign(TextAlign.Center)
        .padding({ left: 32, right: 32 })
      Button(this.activePlatform === SharePlatform.WEBDAV
        ? '配置 WebDAV 服务器' : `登录${platformDisplayName(this.activePlatform)}`)
        .fontSize(Type.body)
        .fontWeight(Weight.medium)
        .height(40)
        .padding({ left: 22, right: 22 })
        .backgroundColor(AppTheme.buttonBg(this.isDark))
        .fontColor(Color.White)
        .borderRadius(20)
        .onClick(() => {
          if (this.activePlatform === SharePlatform.WEBDAV) {
            const cfg = WebDavApi.parseConfig(SettingsStore.get().getCookie(SharePlatform.WEBDAV));
            this.davUrl = cfg?.url ?? '';
            this.davUser = cfg?.user ?? '';
            this.davPass = cfg?.pass ?? '';
            this.showWebDav = true;
          } else {
            this.showLogin = true;
          }
        })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  webDavSheet() {
    Column({ space: 12 }) {
      Text('连接 WebDAV 服务器')
        .fontSize(Type.head)
        .fontWeight(Weight.strong)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .width('100%')
      TextInput({ text: this.davUrl, placeholder: '服务器地址，如 https://pan.example.com/dav' })
        .height(42)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .placeholderColor(AppTheme.textMuted(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .fontSize(Type.sub)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .onChange((v: string) => {
          this.davUrl = v;
        })
      TextInput({ text: this.davUser, placeholder: '用户名（可选）' })
        .height(42)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .placeholderColor(AppTheme.textMuted(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .fontSize(Type.sub)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .onChange((v: string) => {
          this.davUser = v;
        })
      TextInput({ text: this.davPass, placeholder: '密码（可选）' })
        .height(42)
        .type(InputType.Password)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .placeholderColor(AppTheme.textMuted(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .fontSize(Type.sub)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .onChange((v: string) => {
          this.davPass = v;
        })
      Button('保存并连接')
        .fontSize(Type.body)
        .fontWeight(Weight.medium)
        .width('100%')
        .height(42)
        .enabled(this.davUrl.trim().length > 0)
        .backgroundColor(AppTheme.buttonBg(this.isDark))
        .fontColor(Color.White)
        .borderRadius(12)
        .onClick(() => {
          const safeUrl = this.davUrl.trim().replace(/\\/g, '\\\\').replace(/"/g, '\\"');
          const safeUser = this.davUser.trim().replace(/\\/g, '\\\\').replace(/"/g, '\\"');
          const safePass = this.davPass.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
          const json = `{"url":"${safeUrl}","user":"${safeUser}","pass":"${safePass}"}`;
          SettingsStore.get().setCookie(SharePlatform.WEBDAV, json);
          this.showWebDav = false;
          this.crumbs = [];
          this.loadCurrentDir();
        })
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 18, bottom: Math.max(24, this.navBarH + 12) })
  }

  @Builder
  newFolderSheet() {
    Column({ space: 14 }) {
      Text('新建文件夹')
        .fontSize(Type.head)
        .fontWeight(Weight.strong)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .width('100%')
      TextInput({ text: this.folderNameInput, placeholder: '输入文件夹名称' })
        .height(42)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .placeholderColor(AppTheme.textMuted(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .fontSize(Type.body)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .onChange((v: string) => {
          this.folderNameInput = v;
        })
      Button(this.submitting ? '创建中…' : '创建')
        .fontSize(Type.body)
        .fontWeight(Weight.medium)
        .width('100%')
        .height(42)
        .enabled(!this.submitting && this.folderNameInput.trim().length > 0)
        .backgroundColor(AppTheme.buttonBg(this.isDark))
        .fontColor(Color.White)
        .borderRadius(12)
        .onClick(() => {
          this.doCreateFolder();
        })
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 18, bottom: Math.max(24, this.navBarH + 12) })
  }

  @Builder
  renameSheet() {
    Column({ space: 14 }) {
      Text('重命名')
        .fontSize(Type.head)
        .fontWeight(Weight.strong)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .width('100%')
      TextInput({ text: this.renameInput, placeholder: '输入新名称' })
        .height(42)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .placeholderColor(AppTheme.textMuted(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .fontSize(Type.body)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .onChange((v: string) => {
          this.renameInput = v;
        })
      Button(this.submitting ? '提交中…' : '确定')
        .fontSize(Type.body)
        .fontWeight(Weight.medium)
        .width('100%')
        .height(42)
        .enabled(!this.submitting && this.renameInput.trim().length > 0)
        .backgroundColor(AppTheme.buttonBg(this.isDark))
        .fontColor(Color.White)
        .borderRadius(12)
        .onClick(() => {
          this.doRename();
        })
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 18, bottom: Math.max(24, this.navBarH + 12) })
  }

  // ---------- 逻辑 ----------

  /**
   * 登录/退出/换号后 accountVersion 会递增（SettingsStore.setCookie 内已自增）。
   * 这里必须把登录态落到 @State 上：ArkUI V1 的 if 分支只跟踪状态变量，
   * 直接读 SettingsStore 的 isLoggedIn() 不会让页面从「未登录」切到文件列表。
   */
  onAccountVersionChanged(): void {
    const logged: boolean = SettingsStore.get().getCookie(this.activePlatform).length > 0;
    if (!logged) {
      this.loadSeq++;
      this.loggedIn = false;
      this.files = [];
      this.crumbs = [];
      this.quota = null;
      this.searchKeyword = '';
      this.loading = false;
      this.errorMsg = '';
      return;
    }
    // 登录/换号后从根目录重新加载，避免保留旧账号的面包屑与配额
    this.crumbs = [];
    this.quota = null;
    this.searchKeyword = '';
    this.loadCurrentDir();
  }

  /** 从其他页面返回时兜底同步一次登录态（账号可能在那里登录或退出） */
  onPageShow(): void {
    const logged: boolean = SettingsStore.get().getCookie(this.activePlatform).length > 0;
    if (logged !== this.loggedIn) {
      this.onAccountVersionChanged();
    }
  }

  private currentDirId(): string {
    return this.crumbs.length > 0 ? this.crumbs[this.crumbs.length - 1].id : '';
  }

  private breadcrumbText(): string {
    const parts: string[] = ['根目录'];
    for (let i = 0; i < this.crumbs.length; i++) {
      parts.push(this.crumbs[i].name);
    }
    return parts.join(' / ');
  }

  private filteredFiles(): ShareFile[] {
    const kw = this.searchKeyword.trim().toLowerCase();
    if (kw.length === 0) {
      return this.files;
    }
    return this.files.filter((f) => f.name.toLowerCase().indexOf(kw) >= 0);
  }

  private quotaPercent(): number {
    if (this.quota === null || this.quota.total <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, Math.round(this.quota.used / this.quota.total * 100)));
  }

  private async loadCurrentDir(): Promise<void> {
    const logged: boolean = SettingsStore.get().getCookie(this.activePlatform).length > 0;
    this.loggedIn = logged;
    if (!logged) {
      this.loadSeq++;
      this.files = [];
      this.loading = false;
      this.errorMsg = '';
      return;
    }
    const seq: number = ++this.loadSeq;
    const platform: SharePlatform = this.activePlatform;
    const dirId: string = this.currentDirId();
    const api = PersonalDriveRegistry.apiFor(platform);
    if (api === null) {
      this.loading = false;
      return;
    }
    const cookie = SettingsStore.get().getCookie(platform);
    this.loading = true;
    this.errorMsg = '';
    try {
      if (this.quota === null) {
        api.getQuota(cookie).then((q) => {
          // 切平台/切目录后旧配额回写丢弃（否则新平台短暂显示旧平台容量）
          if (seq === this.loadSeq) {
            this.quota = q;
          }
        }).catch(() => {
        });
      }
      const loaded: ShareFile[] = await api.listPersonalDir(dirId, cookie);
      if (seq !== this.loadSeq) {
        return;
      }
      this.files = loaded;
    } catch (e) {
      if (seq !== this.loadSeq) {
        return;
      }
      const err = e as Error;
      this.errorMsg = err.message;
      Log.err('加载个人云盘失败', err);
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  private openDir(dir: ShareFile): void {
    this.crumbs.push(new DriveCrumb(dir.fid, dir.name));
    this.searchKeyword = '';
    this.loadCurrentDir();
  }

  private goBackDir(): void {
    if (this.crumbs.length > 0) {
      this.crumbs.pop();
      this.searchKeyword = '';
      this.loadCurrentDir();
    }
  }

  private async downloadPersonalFile(item: ShareFile): Promise<void> {
    const api = PersonalDriveRegistry.apiFor(this.activePlatform);
    if (api === null) {
      return;
    }
    const cookie = SettingsStore.get().getCookie(this.activePlatform);
    try {
      promptAction.showToast({ message: '正在获取直链…' });
      const entry = await api.getPersonalDownloadUrl(item.fid, cookie);
      if (entry.size <= 0 && item.size > 0) {
        entry.size = item.size;
      }
      const task = DownloadEngine.get().create(entry, item.name);
      DownloadEngine.get().start(task.id);
      promptAction.showToast({ message: `已开始下载：${item.name}` });
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `下载失败：${err.message}` });
    }
  }

  private async doCreateFolder(): Promise<void> {
    const name = this.folderNameInput.trim();
    if (name.length === 0 || this.submitting) {
      return;
    }
    const api = PersonalDriveRegistry.apiFor(this.activePlatform);
    if (api === null) {
      return;
    }
    this.submitting = true;
    try {
      await api.createPersonalFolder(this.currentDirId(), name, SettingsStore.get().getCookie(this.activePlatform));
      this.showNewFolder = false;
      promptAction.showToast({ message: '文件夹已创建' });
      this.loadCurrentDir();
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `创建失败：${err.message}` });
    } finally {
      this.submitting = false;
    }
  }

  private async doRename(): Promise<void> {
    const name = this.renameInput.trim();
    if (name.length === 0 || this.renameTarget === null || this.submitting) {
      return;
    }
    const api = PersonalDriveRegistry.apiFor(this.activePlatform);
    if (api === null) {
      return;
    }
    this.submitting = true;
    try {
      await api.renamePersonalFile(this.renameTarget.fid, name, SettingsStore.get().getCookie(this.activePlatform));
      this.showRename = false;
      promptAction.showToast({ message: '重命名成功' });
      this.loadCurrentDir();
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `重命名失败：${err.message}` });
    } finally {
      this.submitting = false;
    }
  }

  private confirmDelete(item: ShareFile): void {
    promptAction.showDialog({
      title: '删除云盘文件',
      message: `确定要删除「${item.name}」吗？`,
      buttons: [
        { text: '取消', color: AppTheme.textSecondary(this.isDark) },
        { text: '删除', color: $r('app.color.danger') }
      ]
    }).then(async (res) => {
      if (res.index !== 1) {
        return;
      }
      const api = PersonalDriveRegistry.apiFor(this.activePlatform);
      if (api === null) {
        return;
      }
      try {
        await api.deletePersonalFileById(item.fid, SettingsStore.get().getCookie(this.activePlatform));
        promptAction.showToast({ message: '已删除' });
        this.loadCurrentDir();
      } catch (e) {
        const err = e as Error;
        promptAction.showToast({ message: `删除失败：${err.message}` });
      }
    }).catch(() => {
    });
  }

}
