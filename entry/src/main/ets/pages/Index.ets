/*
 * YunX (云析) 鸿蒙版 - 主框架
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * Tabs：解析 / 下载 / 我的。
 * 底栏对齐 PrefaceAuto 的 AuraTabBar：56 高、92% 宽、圆角 28、
 * 距底部 max(16, 小横条高度 + 8)。
 */

import { common } from '@kit.AbilityKit';
import { curves, promptAction } from '@kit.ArkUI';
import { DownloadEngine } from '../download/DownloadEngine';
import { SettingsStore } from '../common/SettingsStore';
import { AccountMonitor } from '../common/AccountMonitor';
import { DownloadView } from '../view/DownloadView';
import { ResolveView } from '../view/ResolveView';
import { ProfileView } from '../view/ProfileView';
import { AppTheme, TAB_BAR_HEIGHT, TAB_BAR_RADIUS, tabBarMarginBottom, setTabBarVisible } from '../common/SystemBar';
import { NavTabItem } from '../view/NavTabItem';

@Entry
@Component
struct Index {
  @StorageLink('tabIndex') activeTab: number = 0;
  @StorageProp('sys_nav_bar_height') navBarHeight: number = 20;
  @StorageProp('isDarkMode') isDark: boolean = false;
  /** 底栏显隐：由各页面滚动驱动（AppStorage 共享，对齐 PrefaceAuto 的 is_tab_bar_visible） */
  @StorageLink('tab_bar_visible') barVisible: boolean = true;
  /** 上次返回键的时间戳：2 秒内再返回才真正退出 */
  private lastBackPressAt: number = 0;
  /** 沉浸光感：手指按下时光晕跟随的位置（组件内坐标）与开关 */
  @State barLightOn: boolean = false;
  @State barLightX: number = 0;
  @State barLightY: number = 0;
  /** 底栏实宽：用于把落点 x 反算成 Tab 下标 */
  @State barWidth: number = 0;

  aboutToAppear(): void {
    DownloadEngine.get().load();
    SettingsStore.get().ensurePublicDownloadDir(getContext(this) as common.UIAbilityContext);
    AccountMonitor.get().checkAll(false).then((summary) => {
      if (summary.invalid > 0) {
        promptAction.showToast({ message: `检测到 ${summary.invalid} 个网盘账号已失效，请到「我的 → 账号管理」重新登录` });
      }
    }).catch(() => {
    });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Tabs({ barPosition: BarPosition.End, index: this.activeTab }) {
        TabContent() {
          ResolveView()
        }
        .tabBar('')

        TabContent() {
          DownloadView()
        }
        .tabBar('')

        TabContent() {
          ProfileView()
        }
        .tabBar('')
      }
      .barHeight(0)
      .scrollable(false)
      .width('100%')
      .height('100%')
      .onChange((index: number) => {
        this.activeTab = index;
      })

      this.bottomBar()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    // 手指在页面上的竖向拖动也能显隐底栏（对齐 PrefaceAuto 页面容器的 PanGesture）：
    // 上推 >15 隐藏、下拉 >6 立刻恢复；parallelGesture 不抢子组件（列表）的滚动
    .parallelGesture(
      PanGesture({ direction: PanDirection.Vertical, distance: 8 })
        .onActionEnd((event: GestureEvent) => {
          if (event.offsetY < -15) {
            setTabBarVisible(false);
          } else if (event.offsetY > 6) {
            setTabBarVisible(true);
          }
        })
    )
  }

  @Builder
  bottomBar() {
    Stack({ alignContent: Alignment.Center }) {
      // ── 沉浸光感层（裁剪在胶囊内，不溢出到内容）──
      // 1) 斜向玻璃高光 + 顶部 1.2vp 亮边  2) 跟手光晕：外层柔光 + 内层高亮核
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 135,
            colors: this.isDark
              ? [['#1AFFFFFF', 0.0], ['#05FFFFFF', 0.45], ['#0DFFFFFF', 1.0]]
              : [['#1FFFFFFF', 0.0], ['#08FFFFFF', 0.45], ['#14FFFFFF', 1.0]]
          })
          .hitTestBehavior(HitTestMode.None)

        Column()
          .width('100%')
          .height(1.2)
          .position({ x: 0, y: 0 })
          .linearGradient({
            angle: 90,
            colors: this.isDark
              ? [['#00FFFFFF', 0.0], ['#8CFFFFFF', 0.5], ['#00FFFFFF', 1.0]]
              : [['#00FFFFFF', 0.0], ['#FFFFFFFF', 0.5], ['#00FFFFFF', 1.0]]
          })
          .hitTestBehavior(HitTestMode.None)

        // 跟手柔光：**只留一层大范围径向渐变**。
        // 之前还有一颗 84×84 的白色高亮核，浅色底上看起来就是「点一下冒出个圆圈」，
        // 现在去掉内核、外层也压淡，做成真正的弥散光晕（中心夹在底栏范围内）
        Circle({ width: 240, height: 240 })
          .fill(Color.Transparent)
          .radialGradient({
            center: [120, 120],
            radius: 120,
            colors: this.isDark
              ? [['#478FDFFF', 0.0], ['#218FDFFF', 0.34], ['#098FDFFF', 0.68], ['#008FDFFF', 1.0]]
              : [['#383564E8', 0.0], ['#1C3564E8', 0.34], ['#073564E8', 0.68], ['#003564E8', 1.0]]
          })
          .position({ x: this.glowLeft(), y: this.glowTop() })
          .opacity(this.barLightOn ? 1 : 0)
          .scale({ x: this.barLightOn ? 1 : 0.82, y: this.barLightOn ? 1 : 0.82 })
          .animation({ duration: this.barLightOn ? 160 : 320, curve: Curve.EaseOut })
          .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height('100%')
      .borderRadius(TAB_BAR_RADIUS)
      .clip(true)
      .hitTestBehavior(HitTestMode.None)

      Row() {
        NavTabItem({ title: '解析', icon: $r('sys.symbol.magnifyingglass'), selected: this.activeTab === 0, onSelect: () => { this.selectTab(0); } })
        NavTabItem({ title: '下载', icon: $r('sys.symbol.arrow_down_circle'), selected: this.activeTab === 1, onSelect: () => { this.selectTab(1); } })
        NavTabItem({ title: '我的', icon: $r('sys.symbol.person'), selected: this.activeTab === 2, onSelect: () => { this.selectTab(2); } })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 6, right: 6, top: 4, bottom: 4 })
      .alignItems(VerticalAlign.Center)
    }
    // 只有 3 个 Tab，条宽收窄，不再拉满屏
    .width('76%')
    .height(TAB_BAR_HEIGHT)
    .margin({ bottom: tabBarMarginBottom(this.navBarHeight) })
    // 纯模糊玻璃：color 透明、grayscale 置 0，保留背景真实色彩（对齐参考项目）
    .backgroundEffect({
      radius: 16,
      saturation: 1.4,
      brightness: 1.02,
      color: Color.Transparent,
      blurOptions: { grayscale: [0, 0] }
    })
    .backgroundColor(AppTheme.barBg(this.isDark))
    .borderRadius(TAB_BAR_RADIUS)
    .border({ width: 1, color: AppTheme.barBorder(this.isDark) })
    .shadow({ radius: 22, color: AppTheme.barShadow(this.isDark), offsetX: 0, offsetY: 10 })
    .clip(true)
    // 隐藏：整条往下滑出 + 淡出（对齐 PrefaceAuto：位移 90vp + 弹簧动画）
    .translate({ x: 0, y: this.barVisible ? 0 : 90 })
    .opacity(this.barVisible ? 1 : 0)
    .hitTestBehavior(this.barVisible ? HitTestMode.Default : HitTestMode.None)
    .animation({ curve: curves.responsiveSpringMotion(0.26, 0.86, 0.12) })
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const w: number = Number(newArea.width);
      if (w > 1 && Math.abs(w - this.barWidth) > 0.5) {
        this.barWidth = w;
      }
    })
    // 光晕跟随手指：按下出现、移动跟随、抬起淡出；
    // 抬手指时按**落点所在的位置**切 Tab（对齐参考项目：滑到别的页签松手即切换）
    .onTouch((event: TouchEvent) => {
      const touches = event.touches;
      const t = (touches && touches.length > 0) ? touches[0] : null;
      if (event.type === TouchType.Down) {
        if (t) {
          this.barLightX = t.x;
          this.barLightY = t.y;
        }
        this.barLightOn = true;
      } else if (event.type === TouchType.Move) {
        if (t) {
          this.barLightX = t.x;
          this.barLightY = t.y;
        }
      } else if (event.type === TouchType.Up) {
        this.barLightOn = false;
        const idx: number = this.barIndexAt(this.barLightX);
        if (idx >= 0) {
          this.selectTab(idx);
        }
      } else if (event.type === TouchType.Cancel) {
        this.barLightOn = false;
      }
    })
  }

  /** 光晕左上角 x：中心随手指，并夹在底栏宽度内（半径 120） */
  private glowLeft(): number {
    const maxX: number = Math.max(12, this.barWidth - 12);
    const cx: number = Math.min(Math.max(this.barLightX, 12), maxX);
    return cx - 120;
  }

  /** 光晕左上角 y：中心夹在底栏高度内（半径 120） */
  private glowTop(): number {
    const cy: number = Math.min(Math.max(this.barLightY, 8), TAB_BAR_HEIGHT - 8);
    return cy - 120;
  }

  /** 底栏内 x 坐标 → Tab 下标（3 个 Tab 等分，左右各留 6vp 内边距） */
  private barIndexAt(x: number): number {
    const inner: number = this.barWidth - 12;
    if (inner <= 0) {
      return -1;
    }
    const rel: number = x - 6;
    if (rel <= 0) {
      return 0;
    }
    let idx: number = Math.floor(rel / (inner / 3));
    if (idx < 0) {
      idx = 0;
    }
    if (idx > 2) {
      idx = 2;
    }
    return idx;
  }

  /**
   * 返回键（对齐 PrefaceAuto 的 DashboardPage.onBackPress）：
   * - 底栏隐藏时，第一次返回**只恢复底栏**；
   * - 底栏已显示时，2 秒内连按两次才交给系统（回桌面），否则只提示一次。
   */
  onBackPress(): boolean {
    if (!this.barVisible) {
      setTabBarVisible(true);
      return true;
    }
    const now: number = Date.now();
    if (now - this.lastBackPressAt < 2000) {
      return false;
    }
    this.lastBackPressAt = now;
    promptAction.showToast({ message: '再返回一次退出应用', duration: 1800 });
    return true;
  }

  private selectTab(index: number): void {
    if (this.activeTab !== index) {
      this.activeTab = index;
      // 切 Tab 时底栏一定可见，避免上个页面滚动隐藏后新页面找不到底栏
      setTabBarVisible(true);
    }
  }
}
