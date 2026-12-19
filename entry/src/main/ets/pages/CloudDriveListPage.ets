/*
 * YunX (云析) 鸿蒙版 - 个人云盘 · 网盘列表（个人云盘入口页）
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 从「我的 → 个人云盘」进入，先展示所有已支持个人云盘的登录状态与容量；
 * 点击某个网盘才进入 `pages/CloudDrivePage` 浏览该网盘的文件。
 */

import { router } from '@kit.ArkUI';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { GlassBackground } from '../common/GlassBackground';
import { LineIcon } from '../common/LineIcon';
import { DownloadEngine } from '../download/DownloadEngine';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { DriveQuota } from '../platform/PersonalDriveApi';
import { PersonalDriveRegistry } from '../platform/PersonalDriveRegistry';
import { LoginSheet } from '../view/LoginSheet';

interface CloudDriveRouteParams {
  platform?: SharePlatform;
}

/** 网盘列表项：登录状态 / 容量 / 是否已尝试读取容量；revision 用于强制刷新 ForEach 行 */
class CloudDriveRow {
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
struct CloudDriveListPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  /** 登录/退出/换号后刷新列表登录态与容量 */
  @StorageLink('accountVersion') @Watch('onAccountChanged') accountVersion: number = 0;
  @State rows: CloudDriveRow[] = [];
  @State loading: boolean = false;
  @State showLogin: boolean = false;
  @State loginPlatform: SharePlatform = SharePlatform.QUARK;
  private loadSeq: number = 0;
  private pageShownOnce: boolean = false;

  aboutToAppear(): void {
    this.refreshRows(false);
  }

  onPageShow(): void {
    // 首次显示由 aboutToAppear 加载；从文件页返回时刷新一次容量
    if (this.pageShownOnce) {
      this.refreshRows(false);
    } else {
      this.pageShownOnce = true;
    }
  }

  onAccountChanged(): void {
    this.refreshRows(true);
  }

  build() {
    Stack() {
      GlassBackground()
      Column({ space: 0 }) {
        this.header()
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.rows, (row: CloudDriveRow) => {
              this.driveRow(row)
            }, (row: CloudDriveRow) => `${row.platform}_${row.revision}_${row.loggedIn}`)
          }
          .width('100%')
          .padding({
            left: 24,
            right: 24,
            top: 8,
            bottom: Math.max(24, this.navBarH + 12)
          })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .bindSheet(this.showLogin, this.sheetBuilder(), {
      height: SheetSize.LARGE,
      showClose: false,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark),
      onDisappear: () => {
        this.showLogin = false;
      }
    })
  }

  @Builder
  sheetBuilder() {
    if (this.showLogin) {
      LoginSheet({
        platform: this.loginPlatform,
        onSaved: (cookie: string) => {
          const target: SharePlatform = this.loginPlatform;
          SettingsStore.get().setCookie(target, cookie);
          this.showLogin = false;
          // 等弹窗收起后再进入该网盘文件页；返回时列表已经通过 accountVersion 刷新
          setTimeout(() => {
            this.enterPlatform(target);
          }, 180);
        },
        onClose: () => {
          this.showLogin = false;
        }
      })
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
          Text('网盘列表')
            .fontSize(Type.title)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('选择网盘查看文件，列表显示登录状态与容量')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.loading) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(AppTheme.brand(this.isDark))
        }
        Button() {
          LineIcon({ name: 'refresh', iconSize: 16, tone: 'muted' })
        }
        .width(34)
        .height(34)
        .padding(0)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(10)
        .accessibilityText('刷新网盘列表')
        .onClick(() => {
          this.refreshRows(true);
        })
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  @Builder
  driveRow(item: CloudDriveRow) {
    Row({ space: 12 }) {
      Image(platformLogo(item.platform))
        .width(40)
        .height(40)
        .borderRadius(11)
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(platformDisplayName(item.platform))
            .fontSize(Type.body)
            .fontWeight(Weight.medium)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.statusText(item))
            .fontSize(Type.cap)
            .fontColor(item.loggedIn ? $r('app.color.success') : AppTheme.textMuted(this.isDark))
        }
        .alignItems(VerticalAlign.Center)

        if (item.loggedIn) {
          if (this.hasQuota(item)) {
            Row({ space: 8 }) {
              Progress({ value: this.quotaPercent(item), total: 100, type: ProgressType.Linear })
                .width(72)
                .height(4)
                .color(this.quotaPercent(item) > 90 ? $r('app.color.danger') : AppTheme.brand(this.isDark))
                .backgroundColor(AppTheme.divider(this.isDark))
              Text(this.quotaText(item))
                .fontSize(Type.cap)
                .fontColor(AppTheme.textSecondary(this.isDark))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          } else {
            Text(this.quotaHint(item))
              .fontSize(Type.cap)
              .fontColor(AppTheme.textMuted(this.isDark))
          }
        } else {
          Text(item.platform === SharePlatform.WEBDAV ? '点击配置 WebDAV 服务器' : '登录后可查看容量与文件')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textMuted(this.isDark))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.actionText(item))
        .fontSize(Type.cap)
        .fontWeight(Weight.medium)
        .fontColor(AppTheme.brand(this.isDark))
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 11, bottom: 11 })
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 10, color: AppTheme.glassShadow(this.isDark), offsetY: 2 })
    .onClick(() => {
      this.onRowTap(item);
    })
  }

  // ---------- 列表数据 ----------

  /** 刷新所有平台登录态，并为已登录平台并发读取容量 */
  private async refreshRows(resetQuota: boolean): Promise<void> {
    const seq: number = ++this.loadSeq;
    const platforms: SharePlatform[] = PersonalDriveRegistry.supportedPlatforms();
    const previous: Map<SharePlatform, CloudDriveRow> = new Map<SharePlatform, CloudDriveRow>();
    if (!resetQuota) {
      for (let i: number = 0; i < this.rows.length; i++) {
        previous.set(this.rows[i].platform, this.rows[i]);
      }
    }
    const next: CloudDriveRow[] = [];
    const jobs: Promise<void>[] = [];
    for (let i: number = 0; i < platforms.length; i++) {
      const p: SharePlatform = platforms[i];
      const cookie: string = SettingsStore.get().getCookie(p);
      const logged: boolean = cookie.length > 0;
      const oldRow: CloudDriveRow | undefined = previous.get(p);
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
      next.push(new CloudDriveRow(p, logged, oldQuota, oldChecked, revision));
      if (logged) {
        const api = PersonalDriveRegistry.apiFor(p);
        if (api !== null) {
          jobs.push(api.getQuota(cookie).then((q: DriveQuota | null) => {
            if (seq === this.loadSeq) {
              this.updateRow(p, q);
            }
          }).catch(() => {
            if (seq === this.loadSeq) {
              this.updateRow(p, null);
            }
          }));
        }
      }
    }
    this.rows = next;
    this.loading = jobs.length > 0;
    if (jobs.length === 0) {
      return;
    }
    await Promise.all(jobs);
    if (seq === this.loadSeq) {
      this.loading = false;
    }
  }

  private updateRow(platform: SharePlatform, quota: DriveQuota | null): void {
    const next: CloudDriveRow[] = [];
    for (let i: number = 0; i < this.rows.length; i++) {
      const row: CloudDriveRow = this.rows[i];
      if (row.platform === platform) {
        next.push(new CloudDriveRow(row.platform, row.loggedIn, quota, true, row.revision + 1));
      } else {
        next.push(row);
      }
    }
    this.rows = next;
  }

  /** 点击行：已登录/已配置进入文件页；未登录先打开登录弹窗，登录成功后自动进入 */
  private onRowTap(item: CloudDriveRow): void {
    const p: SharePlatform = item.platform;
    const loggedNow: boolean = SettingsStore.get().getCookie(p).length > 0;
    if (loggedNow) {
      this.enterPlatform(p);
      return;
    }
    if (p === SharePlatform.WEBDAV) {
      // WebDAV 的配置表单在文件页的「配置 WebDAV 服务器」入口
      this.enterPlatform(p);
      return;
    }
    this.loginPlatform = p;
    this.showLogin = true;
  }

  private enterPlatform(platform: SharePlatform): void {
    const params: CloudDriveRouteParams = { platform: platform };
    router.pushUrl({ url: 'pages/CloudDrivePage', params: params });
  }

  private statusText(item: CloudDriveRow): string {
    if (item.platform === SharePlatform.WEBDAV) {
      return item.loggedIn ? '已配置' : '未配置';
    }
    return item.loggedIn ? '已登录' : '未登录';
  }

  private actionText(item: CloudDriveRow): string {
    if (item.platform === SharePlatform.WEBDAV) {
      return item.loggedIn ? '进入' : '配置';
    }
    return item.loggedIn ? '进入' : '登录';
  }

  private hasQuota(item: CloudDriveRow): boolean {
    return item.loggedIn && item.quota !== null && item.quota !== undefined && item.quota.total > 0;
  }

  private quotaPercent(item: CloudDriveRow): number {
    if (item.quota === null || item.quota === undefined || item.quota.total <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(0, Math.round(item.quota.used / item.quota.total * 100)));
  }

  private quotaText(item: CloudDriveRow): string {
    if (!this.hasQuota(item) || item.quota === null) {
      return '';
    }
    return `${DownloadEngine.formatSize(item.quota.used)} / ${DownloadEngine.formatSize(item.quota.total)}`;
  }

  private quotaHint(item: CloudDriveRow): string {
    if (item.platform === SharePlatform.WEBDAV) {
      return 'WebDAV 不提供容量查询';
    }
    return item.checked ? '容量信息暂不可用' : '正在读取容量…';
  }
}
