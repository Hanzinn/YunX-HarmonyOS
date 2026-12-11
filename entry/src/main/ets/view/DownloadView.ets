/*
 * YunX (云析) 鸿蒙版 - 下载管理页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 设计约定：
 * - 一律用 sys.symbol.* 矢量图标，不再用 emoji（各系统渲染差异太大）；
 * - 状态徽章 30×30 圆角底 + 16px 图标，语义色（成功/警告/危险/主色）；
 * - 顶栏无渐变背景；任务按状态分组：进行中（下载中/暂停）→ 已完成 → 失败；
 * - 暂停 / 继续 / 重试全部图标化，放在右侧操作区。
 */

import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { common, Want, wantConstant } from '@kit.AbilityKit';
import { DownloadEngine, DownloadTask, TaskStatus } from '../download/DownloadEngine';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT, onContentScroll, setTabBarVisible } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';

/** 状态 → 图标 / 颜色 / 底色的统一映射，避免散落在各 Builder 里 */
class TaskVisual {
  icon: Resource = $r('sys.symbol.clock');
  color: string = '#4C8BF5';
  bg: string = '#EEF3FC';
}

@Component
export struct DownloadView {
  @StorageProp('downloadTick') @Watch('onTick') tick: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State tasks: DownloadTask[] = [];
  @State appeared: boolean = false;
  /** 筛选页签：0 全部 / 1 进行中 / 2 已完成 / 3 失败 */
  @State filterIndex: number = 0;
  @State showPreview: boolean = false;
  @State previewTaskItem: DownloadTask | null = null;

  aboutToAppear(): void {
    DownloadEngine.get().load();
    this.refresh();
    animateTo({ duration: 260, curve: Curve.EaseOut }, () => {
      this.appeared = true;
    });
  }

  onTick(): void {
    this.refresh();
  }

  private refresh(): void {
    const engine = DownloadEngine.get();
    engine.tasks.forEach((t: DownloadTask) => {
      t.recalc();
    });
    const list = engine.tasks.slice(0);
    list.sort((a: DownloadTask, b: DownloadTask) => this.statusOrder(a.status) - this.statusOrder(b.status));
    this.tasks = list;
  }

  private statusOrder(status: TaskStatus): number {
    if (status === TaskStatus.DONE) {
      return 2;
    }
    if (status === TaskStatus.FAILED) {
      return 1;
    }
    return 0;
  }

  // ---------- 状态分组 ----------

  private activeTasks(): DownloadTask[] {
    return this.tasks.filter((t) => {
      return t.status === TaskStatus.DOWNLOADING || t.status === TaskStatus.QUEUED ||
        t.status === TaskStatus.PAUSED;
    });
  }

  private doneTasks(): DownloadTask[] {
    return this.tasks.filter((t) => {
      return t.status === TaskStatus.DONE;
    });
  }

  private failedTasks(): DownloadTask[] {
    return this.tasks.filter((t) => {
      return t.status === TaskStatus.FAILED;
    });
  }

  build() {
    Column() {
      this.header()

      if (this.tasks.length === 0) {
        this.emptyState()
      } else {
        this.filterBar()

        if (this.filteredTasks().length === 0) {
          this.filteredEmptyState()
        } else {
          List({ space: 6 }) {
            if (this.filterIndex === 0) {
              // 全部：按 进行中 → 失败 → 已完成 分组
              if (this.activeTasks().length > 0) {
                this.activeGroupTitle(this.activeTasks().length)
                ForEach(this.activeTasks(), (task: DownloadTask) => {
                  ListItem() {
                    this.taskCard(task)
                  }
                }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
              }

              if (this.failedTasks().length > 0) {
                this.groupTitle(`失败 (${this.failedTasks().length})`)
                ForEach(this.failedTasks(), (task: DownloadTask) => {
                  ListItem() {
                    this.taskCard(task)
                  }
                }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
              }

              if (this.doneTasks().length > 0) {
                this.groupTitle(`已完成 (${this.doneTasks().length})`)
                ForEach(this.doneTasks(), (task: DownloadTask) => {
                  ListItem() {
                    this.taskCard(task)
                  }
                }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
              }
            } else {
              ForEach(this.filteredTasks(), (task: DownloadTask) => {
                ListItem() {
                  this.taskCard(task)
                }
              }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16, top: 8, bottom: this.bottomPad() })
          .scrollBar(BarState.Off)
          // 底栏显隐：上滑看更多 → 隐藏；下拉 / 滚到顶底 → 立刻恢复
          .onScroll((xOffset: number, yOffset: number) => {
            onContentScroll(yOffset);
          })
          // List 没有 onScrollEdge，用 onReachStart / onReachEnd 对应「滚到顶 / 底」
          .onReachStart(() => {
            setTabBarVisible(true);
          })
          .onReachEnd(() => {
            setTabBarVisible(true);
          })
          // 列表入场：整体淡入
          .opacity(this.appeared ? 1 : 0)
          .animation({ duration: 260, curve: Curve.EaseOut })
        }
      }
    }
    .width('100%')
    .height('100%')
    // 左右滑动页面切换筛选页签（全部 → 进行中 → 已完成 → 失败）；
    // parallelGesture 只认水平方向，不影响列表竖向滚动
    .parallelGesture(
      PanGesture({ direction: PanDirection.Horizontal, distance: 24 })
        .onActionEnd((event: GestureEvent) => {
          this.switchFilterBySwipe(event.offsetX);
        })
    )
    .bindSheet(this.showPreview, this.previewSheet(), {
      height: SheetSize.LARGE,
      showClose: false,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark),
      onDisappear: () => {
        this.showPreview = false;
      }
    })
  }

  /** 左右滑动切换筛选页签：左滑往后、右滑往前，到头不动 */
  private switchFilterBySwipe(dx: number): void {
    if (dx <= -40 && this.filterIndex < 3) {
      this.filterIndex = this.filterIndex + 1;
    } else if (dx >= 40 && this.filterIndex > 0) {
      this.filterIndex = this.filterIndex - 1;
    }
  }

  private filteredTasks(): DownloadTask[] {
    if (this.filterIndex === 1) {
      return this.activeTasks();
    }
    if (this.filterIndex === 2) {
      return this.doneTasks();
    }
    if (this.filterIndex === 3) {
      return this.failedTasks();
    }
    return this.tasks;
  }

  @Builder
  filterBar() {
    Row({ space: 8 }) {
      this.filterChip('全部', 0, this.tasks.length)
      this.filterChip('进行中', 1, this.activeTasks().length)
      this.filterChip('已完成', 2, this.doneTasks().length)
      this.filterChip('失败', 3, this.failedTasks().length)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 4 })
  }

  @Builder
  filterChip(label: string, index: number, count: number) {
    Row({ space: 4 }) {
      Text(label)
        .fontSize(Type.cap)
        .fontWeight(this.filterIndex === index ? Weight.medium : Weight.normal)
        .fontColor(this.filterIndex === index ? Color.White : AppTheme.textSecondary(this.isDark))
      if (count > 0) {
        Text(`${count}`)
          .fontSize(Type.cap)
          .fontWeight(Weight.medium)
          .fontColor(this.filterIndex === index ? Color.White : AppTheme.textSecondary(this.isDark))
      }
    }
    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
    .backgroundColor(this.filterIndex === index ? $r('app.color.brand_primary') : AppTheme.cardBg(this.isDark))
    .borderRadius(14)
    .border({
      width: 1,
      color: this.filterIndex === index ? Color.Transparent : AppTheme.cardBorder(this.isDark)
    })
    .onClick(() => {
      this.filterIndex = index;
    })
  }

  @Builder
  filteredEmptyState() {
    Column({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.archivebox'))
        .fontSize(36)
        .fontColor([AppTheme.textSecondary(this.isDark)])
      Text('该分类暂无任务')
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding({ bottom: this.bottomPad() })
  }

  /** 分组标题：小字 + 分隔线 */
  @Builder
  groupTitle(title: string) {
    Text(title)
      .fontSize(Type.cap)
      .fontWeight(FontWeight.Medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .padding({ left: 4, top: 8, bottom: 4 })
  }

  /** 「进行中 (N)」分组标题：右侧放「全部暂停 / 全部继续」（小字、不加粗、靠右） */
  @Builder
  activeGroupTitle(count: number) {
    Row({ space: 8 }) {
      Text(`进行中 (${count})`)
        .fontSize(Type.cap)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .layoutWeight(1)
      Button(this.allPaused() ? '全部继续' : '全部暂停')
        .fontSize(Type.cap)
        .fontWeight(Weight.normal)
        .height(24)
        .padding({ left: 12, right: 12 })
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .fontColor(AppTheme.textSecondary(this.isDark))
        .borderRadius(12)
        .onClick(() => {
          if (this.allPaused()) {
            DownloadEngine.get().resumeAll();
          } else {
            DownloadEngine.get().pauseAll();
          }
          this.refresh();
        })
    }
    .width('100%')
    .padding({ left: 4, right: 2, top: 8, bottom: 4 })
  }

  /** 进行中的任务是否已全部暂停（有任务、且没有一个在下载/排队） */
  private allPaused(): boolean {
    const active: DownloadTask[] = this.activeTasks();
    if (active.length === 0) {
      return false;
    }
    for (let i = 0; i < active.length; i++) {
      if (active[i].status !== TaskStatus.PAUSED) {
        return false;
      }
    }
    return true;
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row() {
        Column({ space: 2 }) {
          Text('下载')
            .fontSize(Type.display)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text(`${this.tasks.length} 个任务`)
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row({ space: 8 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.folder_fill'))
              .fontSize(15)
              .fontColor([AppTheme.textPrimary(this.isDark)])
            Text('下载目录')
              .fontSize(Type.cap)
              .fontWeight(Weight.medium)
              .fontColor(AppTheme.textPrimary(this.isDark))
          }
          .padding({ left: 11, right: 13, top: 7, bottom: 7 })
          .backgroundColor(AppTheme.cardBg(this.isDark))
          .borderRadius(17)
          .border({ width: 1, color: AppTheme.cardBorder(this.isDark) })
          .onClick(() => {
            this.openDownloadDir();
          })
        }
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
  }

  @Builder
  emptyState() {
    Column({ space: 14 }) {
      Column() {
        SymbolGlyph($r('sys.symbol.arrow_down_circle'))
          .fontSize(40)
          .fontColor([$r('app.color.brand_primary')])
      }
      .width(72)
      .height(72)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(AppTheme.brandTint(this.isDark))
      .borderRadius(36)

      Text('还没有下载任务')
        .fontSize(Type.head)
        .fontWeight(Weight.strong)
        .fontColor(AppTheme.textPrimary(this.isDark))
      Text('去解析页粘贴分享链接，点「下载」直接开始')
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .textAlign(TextAlign.Center)
        .padding({ left: 32, right: 32 })

      Button('去解析链接')
        .fontSize(Type.sub)
        .fontWeight(Weight.medium)
        .height(38)
        .padding({ left: 20, right: 20 })
        .backgroundColor($r('app.color.brand_primary'))
        .fontColor(Color.White)
        .borderRadius(19)
        .margin({ top: 4 })
        .onClick(() => {
          AppStorage.setOrCreate('tabIndex', 0);
        })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding({ bottom: this.bottomPad() })
    .opacity(this.appeared ? 1 : 0)
    .animation({ duration: 260, curve: Curve.EaseOut })
  }

  @Builder
  taskCard(task: DownloadTask) {
    // 对齐百度网盘下载列表：**不要卡片底/描边/阴影**，一行三段
    //   文件徽章 | 文件名 / 中间长条进度 / 「大小 状态(或速度)」 | 右侧图标区
    Row({ space: 8 }) {
      this.statusBadge(task)

      Column({ space: 4 }) {
        Text(task.name)
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        // 中间长条进度：只有「在传 / 有进度」的状态画，已完成不画
        if (task.sizeKnown() && (task.status === TaskStatus.DOWNLOADING ||
          task.status === TaskStatus.PAUSED || task.status === TaskStatus.FAILED)) {
          Progress({ value: task.progress(), total: 100, type: ProgressType.Linear })
            .width('100%')
            .height(3)
            .color(this.visualOf(task).color)
            .backgroundColor(AppTheme.divider(this.isDark))
        }

        // 「大小 [状态|速度]」——状态统一排在大小后面
        Row({ space: 8 }) {
          if (!task.sizeKnown() && (task.status === TaskStatus.DOWNLOADING ||
            task.status === TaskStatus.QUEUED)) {
            LoadingProgress()
              .width(12)
              .height(12)
              .color(this.visualOf(task).color)
          }
          Text(this.sizeText(task))
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
            .maxLines(1)
          Text(this.tailText(task))
            .fontSize(Type.cap)
            .fontColor(task.status === TaskStatus.FAILED
              ? $r('app.color.danger') : AppTheme.textSecondary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => {
        if (task.status === TaskStatus.DONE) {
          this.openWithSystemApp(task);
        }
      })

      // 右侧操作区：预览 / 暂停 / 继续 / 直链 / 删除
      Row({ space: 2 }) {
        // 已完成：支持应用内预览（图片/视频）
        if (task.status === TaskStatus.DONE && this.isPreviewable(task.name)) {
          this.iconAction($r('sys.symbol.play_circle'), '预览', () => {
            this.previewTaskItem = task;
            this.showPreview = true;
          }, false, true)
        }

        if (task.status === TaskStatus.DOWNLOADING || task.status === TaskStatus.QUEUED) {
          this.iconAction($r('sys.symbol.pause'), '暂停', () => {
            DownloadEngine.get().pause(task.id);
            this.refresh();
          })
        }
        if (task.status === TaskStatus.PAUSED || task.status === TaskStatus.FAILED ||
          task.status === TaskStatus.QUEUED) {
          this.iconAction($r('sys.symbol.play'), task.status === TaskStatus.FAILED ? '重试' : '继续', () => {
            DownloadEngine.get().start(task.id);
            this.refresh();
          }, false, true)
        }

        // 复制直链（浏览器下载）
        this.iconAction($r('sys.symbol.link'), '复制直链', () => {
          this.copyLink(task);
        })

        // 删除（二次确认）
        this.iconAction($r('sys.symbol.trash'), '删除', () => {
          this.confirmDelete(task);
        }, true)
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4, right: 2, top: 10, bottom: 10 })
  }

  /** 文件类型徽章：28×28 统一底色 + 统一符号色 */
  @Builder
  statusBadge(task: DownloadTask) {
    Column() {
      SymbolGlyph(this.fileTypeIcon(task.name))
        .fontSize(Type.sub)
        .fontColor([$r('app.color.brand_primary')])
    }
    .width(28)
    .height(28)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(AppTheme.brandTint(this.isDark))
    .borderRadius(8)
  }

  /** 图标化次操作：无按钮背景，仅显示图标 */
  @Builder
  iconAction(icon: Resource, tip: string, onTap: () => void, danger: boolean = false,
    primary: boolean = false) {
    Column() {
      SymbolGlyph(icon)
        .fontSize(Type.sub)
        .fontColor([
          primary ? $r('app.color.brand_primary') : (danger ? $r('app.color.danger') : AppTheme.textSecondary(this.isDark))
        ])
    }
    .width(24)
    .height(24)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Transparent)
    .onClick(() => {
      onTap();
    })
  }

  /** 复制任务直链：用户可用浏览器（ArkWeb 栈，通常不限速）自行下载 */
  private async copyLink(task: DownloadTask): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, task.url);
      await pasteboard.getSystemPasteboard().setData(data);
      promptAction.showToast({ message: '直链已复制，可到浏览器粘贴下载' });
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `复制失败：${err.message}` });
    }
  }

  /** 删除前二次确认，避免手滑重下大文件 */
  private confirmDelete(task: DownloadTask): void {
    promptAction.showDialog({
      title: '删除任务',
      message: `确定要删除「${task.name}」吗？已下载的文件会一并清除。`,
      buttons: [
        { text: '取消', color: AppTheme.textSecondary(this.isDark) },
        { text: '删除', color: $r('app.color.danger') }
      ]
    }).then((data) => {
      if (data.index === 1) {
        DownloadEngine.get().remove(task.id, true);
        this.refresh();
        promptAction.showToast({ message: '任务已删除' });
      }
    }).catch(() => {
      // 用户点外部关闭，不处理
    });
  }

  private visualOf(task: DownloadTask): TaskVisual {
    const v = new TaskVisual();
    switch (task.status) {
      case TaskStatus.DONE:
        v.icon = $r('sys.symbol.checkmark_circle_fill');
        v.color = '#059669';
        break;
      case TaskStatus.DOWNLOADING:
        v.icon = $r('sys.symbol.arrow_down_circle');
        v.color = '#4C8BF5';
        break;
      case TaskStatus.PAUSED:
        v.icon = $r('sys.symbol.pause_circle_fill');
        v.color = '#D97706';
        break;
      case TaskStatus.FAILED:
        v.icon = $r('sys.symbol.exclamationmark_triangle_fill');
        v.color = '#DC2626';
        break;
      default:
        v.icon = $r('sys.symbol.clock_fill');
        v.color = '#8A93A6';
    }
    return v;
  }

  /** 「大小」文案：在传/暂停/失败显示「已下载 / 总大小」，其余只显示总大小（未知大小显示已下载） */
  private sizeText(task: DownloadTask): string {
    const total: string = DownloadEngine.formatSize(task.totalSize);
    const done: string = DownloadEngine.formatSize(task.downloaded);
    const partial: boolean = task.status === TaskStatus.DOWNLOADING ||
      task.status === TaskStatus.PAUSED || task.status === TaskStatus.FAILED;
    if (!task.sizeKnown()) {
      return task.status === TaskStatus.DONE ? done : `已下载 ${done}`;
    }
    return partial ? `${done} / ${total}` : total;
  }

  /**
   * 大小后面的那一段：下载中给速度，其余给状态。
   * 对齐百度网盘：`2.1 MB/155.3 MB   128.2 KB/s`、`140.0 B   已完成`——状态统一放在大小后面。
   */
  private tailText(task: DownloadTask): string {
    switch (task.status) {
      case TaskStatus.DOWNLOADING:
        return DownloadEngine.formatSpeed(DownloadEngine.get().speedOf(task.id));
      case TaskStatus.DONE:
        return '已完成';
      case TaskStatus.PAUSED:
        return '已暂停';
      case TaskStatus.FAILED:
        return task.error.length > 0 ? `失败 · ${task.error}` : '失败';
      default:
        return '等待中';
    }
  }

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }

  private isImageFile(name: string): boolean {
    const dot = name.lastIndexOf('.');
    const ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
    return 'jpg|jpeg|png|gif|webp|bmp|heic'.indexOf(ext) >= 0 && ext.length > 0;
  }

  private isVideoFile(name: string): boolean {
    const dot = name.lastIndexOf('.');
    const ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
    return 'mp4|mkv|mov|webm|ts|m4v'.indexOf(ext) >= 0 && ext.length > 0;
  }

  private isPreviewable(name: string): boolean {
    return this.isImageFile(name) || this.isVideoFile(name);
  }

  @Builder
  previewSheet() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text(this.previewTaskItem === null ? '媒体预览' : this.previewTaskItem.name)
          .fontSize(Type.head)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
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
          this.showPreview = false;
        })
      }
      .width('100%')

      if (this.previewTaskItem !== null) {
        if (this.isImageFile(this.previewTaskItem.name)) {
          Image(this.previewUri(this.previewTaskItem.savePath))
            .width('100%')
            .layoutWeight(1)
            .objectFit(ImageFit.Contain)
            .borderRadius(12)
            .backgroundColor(AppTheme.inputBg(this.isDark))
        } else if (this.isVideoFile(this.previewTaskItem.name)) {
          Video({ src: this.previewUri(this.previewTaskItem.savePath) })
            .width('100%')
            .layoutWeight(1)
            .autoPlay(true)
            .controls(true)
            .objectFit(ImageFit.Contain)
            .borderRadius(12)
        }
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 24 })
  }

  private previewUri(path: string): string {
    try {
      return fileUri.getUriFromPath(path);
    } catch (e) {
      return `file://${path}`;
    }
  }

  /** 根据文件名后缀返回文件类型图标，未知类型显示问号 */
  private fileTypeIcon(name: string): Resource {
    const ext = this.extOf(name);
    if (ext.length === 0) {
      return $r('sys.symbol.questionmark_circle');
    }
    if ('|jpg|jpeg|png|gif|webp|bmp|svg|heic|'.indexOf(`|${ext}|`) >= 0) {
      return $r('sys.symbol.camera');
    }
    if ('|mp4|mkv|avi|mov|flv|wmv|webm|m3u8|ts|m4v|'.indexOf(`|${ext}|`) >= 0) {
      return $r('sys.symbol.play_circle');
    }
    if ('|mp3|flac|wav|aac|ogg|m4a|opus|wma|'.indexOf(`|${ext}|`) >= 0) {
      return $r('sys.symbol.waveform');
    }
    if ('|zip|rar|7z|tar|gz|bz2|xz|'.indexOf(`|${ext}|`) >= 0) {
      return $r('sys.symbol.archivebox');
    }
    if ('|apk|hap|exe|msi|dmg|pkg|'.indexOf(`|${ext}|`) >= 0) {
      return $r('sys.symbol.square_grid_2x2');
    }
    if ('|pdf|doc|docx|xls|xlsx|ppt|pptx|txt|md|rtf|csv|'.indexOf(`|${ext}|`) >= 0) {
      return $r('sys.symbol.doc_text');
    }
    return $r('sys.symbol.questionmark_circle');
  }

  private extOf(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
  }

  private mimeTypeOf(name: string): string {
    const ext = this.extOf(name);
    if (ext === 'apk') {
      return 'application/vnd.android.package-archive';
    }
    if (ext === 'hap') {
      return 'application/vnd.ohos.hap';
    }
    if ('|mp4|mkv|avi|mov|flv|wmv|webm|ts|m4v|'.indexOf(`|${ext}|`) >= 0) {
      return 'video/*';
    }
    if ('|mp3|flac|wav|aac|ogg|m4a|opus|wma|'.indexOf(`|${ext}|`) >= 0) {
      return 'audio/*';
    }
    if ('|jpg|jpeg|png|gif|webp|bmp|svg|heic|'.indexOf(`|${ext}|`) >= 0) {
      return 'image/*';
    }
    if (ext === 'pdf') {
      return 'application/pdf';
    }
    if ('|txt|md|log|csv|json|xml|'.indexOf(`|${ext}|`) >= 0) {
      return 'text/plain';
    }
    if (ext === 'zip') {
      return 'application/zip';
    }
    return '*/*';
  }

  /** 调用系统应用打开已下载文件（APK 调用安装器、视频调用播放器等） */
  private async openWithSystemApp(task: DownloadTask): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const uri = fileUri.getUriFromPath(task.savePath);
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: uri,
        type: this.mimeTypeOf(task.name),
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION | wantConstant.Flags.FLAG_AUTH_WRITE_URI_PERMISSION
      };
      await ctx.startAbility(want);
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `无法打开文件：${err.message}` });
    }
  }

  /** 打开下载保存目录（系统文件管理器直达下载目录） */
  private async openDownloadDir(): Promise<void> {
    const dir = SettingsStore.get().saveDir;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (_e) {
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const uri = fileUri.getUriFromPath(dir);
    try {
      await ctx.startAbility({
        bundleName: 'com.huawei.hmos.filemanager',
        abilityName: 'MainAbility',
        action: 'ohos.want.action.viewData',
        uri: uri,
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION | wantConstant.Flags.FLAG_AUTH_WRITE_URI_PERMISSION,
        parameters: {
          'fileUri': uri
        }
      });
    } catch (_e) {
      try {
        await ctx.startAbility({
          action: 'ohos.want.action.viewData',
          uri: uri,
          flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION | wantConstant.Flags.FLAG_AUTH_WRITE_URI_PERMISSION,
          parameters: {
            'fileUri': uri
          }
        });
      } catch (e2) {
        const err = e2 as Error;
        promptAction.showToast({ message: `无法打开目录：${err.message}` });
      }
    }
  }
}
