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

/** 网盘列表项：登录状态 / 容量 / 是否已尝试读取容量；revision 用于强制刷新 ForEach 行 */
class DriveListItem {
  platform: SharePlatform = SharePlatform.QUARK;
  loggedIn: boolean = false;
  quota: DriveQuota | null = null;
  checked: boolean = false;
  revision: number = 0;

  constructor(platform: SharePlatform, loggedIn: boolean, quota: DriveQuota | null = null,
    checked: boolean = false, revision: number = 0) {
    this.platform = platform;
    this.loggedIn = loggedIn;
    this.quota = quota;
    this.checked = checked;
    this.revision = revision;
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
  /** 网盘列表半屏弹窗：显示各网盘登录态与容量，点击切换当前网盘 */
  @State showDriveList: boolean = false;
  @State driveItems: DriveListItem[] = [];
  @State driveListLoading: boolean = false;
  private driveListSeq: number = 0;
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
        // 平台切换改为标题栏「网盘列表」入口，页面顶部不再放横向平台标签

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
    .bindSheet(this.showLogin || this.showDriveList || this.showNewFolder || this.showRename ||
      this.showWebDav, this.sheetBuilder(), {
      height: this.showLogin || this.showDriveList ? SheetSize.LARGE : SheetSize.MEDIUM,
      showClose: false,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark),
      onDisappear: () => {
        this.showLogin = false;
        this.showDriveList = false;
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
    } else if (this.showDriveList) {
      this.driveListSheet()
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

        Column({ space: 0 }) {
          Text('个人云盘')
            .fontSize(Type.title)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 4 }) {
            Image(platformLogo(this.activePlatform))
              .width(12)
              .height(12)
              .borderRadius(3)
            Text(platformDisplayName(this.activePlatform))
              .fontSize(Type.cap)
              .fontColor(AppTheme.textSecondary(this.isDark))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button('网盘列表')
          .fontSize(Type.cap)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .height(32)
          .padding({ left: 10, right: 10 })
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(10)
          .onClick(() => {
            this.openDriveList();
          })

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

  /** 网盘列表：显示所有个人云盘平台的登录状态与容量；点击行切换/进入或去登录 */
  @Builder
  driveListSheet() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('网盘列表')
            .fontSize(Type.head)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text('点击已登录网盘进入文件，未登录网盘可在此登录')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.driveListLoading) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(AppTheme.brand(this.isDark))
        }
        Button() {
          LineIcon({ name: 'refresh', iconSize: Type.body, tone: 'muted' })
        }
        .width(34)
        .height(34)
        .padding(0)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(10)
        .accessibilityText('刷新网盘列表')
        .onClick(() => {
          this.refreshDriveList(true);
        })
      }
      .width('100%')

      Scroll() {
        Column({ space: 8 }) {
          ForEach(this.driveItems, (item: DriveListItem) => {
            Row({ space: 12 }) {
              Image(platformLogo(item.platform))
                .width(36)
                .height(36)
                .borderRadius(10)
              Column({ space: 4 }) {
                Row({ space: 6 }) {
                  Text(platformDisplayName(item.platform))
                    .fontSize(Type.body)
                    .fontWeight(Weight.medium)
                    .fontColor(AppTheme.textPrimary(this.isDark))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(this.driveStatusText(item))
                    .fontSize(Type.cap)
                    .fontColor(item.loggedIn ? $r('app.color.success') : AppTheme.textMuted(this.isDark))
                }
                .alignItems(VerticalAlign.Center)

                if (item.loggedIn) {
                  if (this.driveHasQuota(item)) {
                    Row({ space: 8 }) {
                      Progress({ value: this.drivePercent(item), total: 100, type: ProgressType.Linear })
                        .width(64)
                        .height(4)
                        .color(this.drivePercent(item) > 90 ? $r('app.color.danger') : AppTheme.brand(this.isDark))
                        .backgroundColor(AppTheme.divider(this.isDark))
                      Text(this.driveQuotaText(item))
                        .fontSize(Type.cap)
                        .fontColor(AppTheme.textSecondary(this.isDark))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                    }
                    .width('100%')
                    .alignItems(VerticalAlign.Center)
                  } else {
                    Text(this.driveQuotaHint(item))
                      .fontSize(Type.cap)
                      .fontColor(AppTheme.textMuted(this.isDark))
                  }
                } else {
                  Text(item.platform === SharePlatform.WEBDAV ? '配置后可浏览文件' : '登录后可浏览文件与容量')
                    .fontSize(Type.cap)
                    .fontColor(AppTheme.textMuted(this.isDark))
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(this.driveActionText(item))
                .fontSize(Type.cap)
                .fontWeight(Weight.medium)
                .fontColor(AppTheme.brand(this.isDark))
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .backgroundColor(AppTheme.glassBg(this.isDark))
            .borderRadius(16)
            .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
            .onClick(() => {
              this.onDriveItemTap(item);
            })
          }, (item: DriveListItem) => `${item.platform}_${item.revision}_${item.loggedIn}`)
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 24, right: 24, top: 18, bottom: Math.max(24, this.navBarH + 12) })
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

  // ---------- 网盘列表（入口） ----------

  private openDriveList(): void {
    this.showDriveList = true;
    this.refreshDriveList(false);
  }

  /** 刷新所有平台登录态，并为已登录平台并发读取容量 */
  private async refreshDriveList(resetQuota: boolean): Promise<void> {
    const seq: number = ++this.driveListSeq;
    const platforms: SharePlatform[] = PersonalDriveRegistry.supportedPlatforms();
    const previous: Map<SharePlatform, DriveListItem> = new Map<SharePlatform, DriveListItem>();
    if (!resetQuota) {
      for (let i: number = 0; i < this.driveItems.length; i++) {
        previous.set(this.driveItems[i].platform, this.driveItems[i]);
      }
    }
    const next: DriveListItem[] = [];
    const jobs: Promise<void>[] = [];
    for (let i: number = 0; i < platforms.length; i++) {
      const p: SharePlatform = platforms[i];
      const cookie: string = SettingsStore.get().getCookie(p);
      const logged: boolean = cookie.length > 0;
      const oldRow: DriveListItem | undefined = previous.get(p);
      let oldQuota: DriveQuota | null = null;
      let oldChecked: boolean = false;
      let revision: number = 0;
      if (oldRow !== undefined && oldRow !== null) {
        revision = oldRow.revision;
        if (oldRow.loggedIn === logged) {
          oldQuota = oldRow.quota;
          oldChecked = oldRow.checked;
        }
      }
      next.push(new DriveListItem(p, logged, oldQuota, oldChecked, revision));
      if (logged) {
        const api = PersonalDriveRegistry.apiFor(p);
        if (api !== null) {
          jobs.push(api.getQuota(cookie).then((q: DriveQuota | null) => {
            if (seq === this.driveListSeq) {
              this.updateDriveRow(p, q);
            }
          }).catch(() => {
            if (seq === this.driveListSeq) {
              this.updateDriveRow(p, null);
            }
          }));
        }
      }
    }
    this.driveItems = next;
    this.driveListLoading = jobs.length > 0;
    if (jobs.length === 0) {
      return;
    }
    await Promise.all(jobs);
    if (seq === this.driveListSeq) {
      this.driveListLoading = false;
    }
  }

  private updateDriveRow(platform: SharePlatform, quota: DriveQuota | null): void {
    const next: DriveListItem[] = [];
    for (let i: number = 0; i < this.driveItems.length; i++) {
      const row: DriveListItem = this.driveItems[i];
      if (row.platform === platform) {
        next.push(new DriveListItem(row.platform, row.loggedIn, quota, true, row.revision + 1));
      } else {
        next.push(row);
      }
    }
    this.driveItems = next;
  }

  /** 点击网盘列表项：已登录直接进入该平台文件列表；未登录／未配置则转到对应登录/配置弹窗 */
  private onDriveItemTap(item: DriveListItem): void {
    const p: SharePlatform = item.platform;
    const loggedNow: boolean = SettingsStore.get().getCookie(p).length > 0;
    this.activePlatform = p;
    this.crumbs = [];
    this.searchKeyword = '';
    this.quota = null;
    this.errorMsg = '';
    this.showDriveList = false;
    if (p === SharePlatform.WEBDAV) {
      if (loggedNow) {
        this.loadCurrentDir();
      } else {
        const cfg = WebDavApi.parseConfig(SettingsStore.get().getCookie(SharePlatform.WEBDAV));
        this.davUrl = cfg?.url ?? '';
        this.davUser = cfg?.user ?? '';
        this.davPass = cfg?.pass ?? '';
        this.showWebDav = true;
      }
      return;
    }
    if (loggedNow) {
      this.loadCurrentDir();
    } else {
      this.showLogin = true;
    }
  }

  private driveStatusText(item: DriveListItem): string {
    if (item.platform === SharePlatform.WEBDAV) {
      return item.loggedIn ? '已配置' : '未配置';
    }
    return item.loggedIn ? '已登录' : '未登录';
  }

  private driveActionText(item: DriveListItem): string {
    if (item.platform === SharePlatform.WEBDAV) {
      return item.loggedIn ? '进入' : '配置';
    }
    return item.loggedIn ? '进入' : '登录';
  }

  private driveHasQuota(item: DriveListItem): boolean {
    return item.loggedIn && item.quota !== null && item.quota !== undefined && item.quota.total > 0;
  }

  private drivePercent(item: DriveListItem): number {
    if (item.quota === null || item.quota === undefined || item.quota.total <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, Math.round(item.quota.used / item.quota.total * 100)));
  }

  private driveQuotaText(item: DriveListItem): string {
    if (!this.driveHasQuota(item) || item.quota === null) {
      return '';
    }
    return `${DownloadEngine.formatSize(item.quota.used)} / ${DownloadEngine.formatSize(item.quota.total)}`;
  }

  private driveQuotaHint(item: DriveListItem): string {
    if (item.platform === SharePlatform.WEBDAV) {
      return 'WebDAV 不提供容量查询';
    }
    return item.checked ? '容量信息暂不可用' : '正在读取容量…';
  }

  // ---------- 逻辑 ----------

  /**
   * 登录/退出/换号后 accountVersion 会递增（SettingsStore.setCookie 内已自增）。
   * 这里必须把登录态落到 @State 上：ArkUI V1 的 if 分支只跟踪状态变量，
   * 直接读 SettingsStore 的 isLoggedIn() 不会让页面从「未登录」切到文件列表。
   */
  onAccountVersionChanged(): void {
    if (this.showDriveList) {
      this.refreshDriveList(true);
    }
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
