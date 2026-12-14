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
import { GlassBackground } from '../common/GlassBackground';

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
  /** 根容器高度：判断「上滑是不是从底栏区域起手」 */
  @State pageH: number = 0;
  /** 竖向拖动起手的 y（相对根容器），-1 表示还没有起手 */
  private panStartY: number = -1;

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
      GlassBackground()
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
    // 上推 >15 隐藏、下拉 >6 立刻恢复；parallelGesture 不抢子组件（列表）的滚动。
    // **从底栏区域起手的滑动不参与** —— 用户是在点底栏／抓着底栏按，不该把它滑走。
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const h: number = Number(newArea.height);
      if (h > 1 && Math.abs(h - this.pageH) > 0.5) {
        this.pageH = h;
      }
    })
    .parallelGesture(
      PanGesture({ direction: PanDirection.Vertical, distance: 8 })
        .onActionStart((event: GestureEvent) => {
          this.panStartY = event.fingerList.length > 0 ? event.fingerList[0].localY : -1;
        })
        .onActionEnd((event: GestureEvent) => {
          const startY: number = this.panStartY;
          this.panStartY = -1;
          const barTop: number = this.pageH - TAB_BAR_HEIGHT - tabBarMarginBottom(this.navBarHeight);
          if (startY >= 0 && barTop > 0 && startY > barTop - 12) {
            return;
          }
          if (this.activeTab === 1 && (AppStorage.get<boolean>('downloadMultiSelect') ?? false)) {
            return;
          }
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

        // 跟手光晕：**两层**（外层弥散光 + 内层明亮核），对齐 PrefaceAuto 的做法。
        // 上一版只剩一层、中心才 48%，看起来「只有光没有晕」；这里外层收拢、内层给足亮度：
        // 内层中心 0.8+ 的白蓝核心 + 外层 0.6 的品牌蓝在中段铺开，视觉上是「一团亮光」而不是一个圆盘。
        Circle({ width: 260, height: 260 })
          .fill(Color.Transparent)
          .radialGradient({
            center: [130, 130],
            radius: 130,
            colors: this.isDark
              ? [['#998FDFFF', 0.0], ['#5C8FDFFF', 0.30], ['#1F8FDFFF', 0.62], ['#008FDFFF', 1.0]]
              : [['#9958A2CD', 0.0], ['#5258A2CD', 0.30], ['#1758A2CD', 0.62], ['#0058A2CD', 1.0]]
          })
          .position({ x: this.glowCx() - 130, y: this.glowCy() - 130 })
          .opacity(this.barLightOn ? 1 : 0)
          .scale({ x: this.barLightOn ? 1 : 0.88, y: this.barLightOn ? 1 : 0.88 })
          .animation({ duration: this.barLightOn ? 160 : 320, curve: Curve.EaseOut })
          .hitTestBehavior(HitTestMode.None)

        // 内层亮核：中心很亮、边缘平滑归零（这是渐变不是实心圆，所以不会出现「一个圆圈」的硬边）
        Circle({ width: 96, height: 96 })
          .fill(Color.Transparent)
          .radialGradient({
            center: [48, 48],
            radius: 48,
            colors: this.isDark
              ? [['#E6FFFFFF', 0.0], ['#8AFFFFFF', 0.34], ['#26FFFFFF', 0.7], ['#00FFFFFF', 1.0]]
              : [['#E6F3FBFF', 0.0], ['#8AC8E9FA', 0.34], ['#29A8D6ED', 0.7], ['#00A8D6ED', 1.0]]
          })
          .position({ x: this.glowCx() - 48, y: this.glowCy() - 48 })
          .opacity(this.barLightOn ? 1 : 0)
          .scale({ x: this.barLightOn ? 1 : 0.6, y: this.barLightOn ? 1 : 0.6 })
          .animation({ duration: this.barLightOn ? 110 : 300, curve: Curve.EaseOut })
          .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height('100%')
      .borderRadius(TAB_BAR_RADIUS)
      .clip(true)
      .hitTestBehavior(HitTestMode.None)

      Row() {
        NavTabItem({ title: '解析', icon: 'link', selected: this.activeTab === 0, onSelect: () => { this.selectTab(0); } })
        NavTabItem({ title: '下载', icon: 'download', selected: this.activeTab === 1, onSelect: () => { this.selectTab(1); } })
        NavTabItem({ title: '我的', icon: 'person', selected: this.activeTab === 2, onSelect: () => { this.selectTab(2); } })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 0, right: 0, top: 4, bottom: 4 })
      .alignItems(VerticalAlign.Center)
    }
    // 只有 3 个 Tab，条宽收窄，不再拉满屏
    .width('70%')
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

  /** 光晕中心 x：随手指，夹在底栏宽度内 */
  private glowCx(): number {
    const maxX: number = Math.max(12, this.barWidth - 12);
    return Math.min(Math.max(this.barLightX, 12), maxX);
  }

  /** 光晕中心 y：夹在底栏高度内 */
  private glowCy(): number {
    return Math.min(Math.max(this.barLightY, 8), TAB_BAR_HEIGHT - 8);
  }

  /** 底栏内 x 坐标 → Tab 下标（3 个 Tab 等分，无左右内距） */
  private barIndexAt(x: number): number {
    if (this.barWidth <= 0) {
      return -1;
    }
    if (x <= 0) {
      return 0;
    }
    let idx: number = Math.floor(x / (this.barWidth / 3));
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
    if (this.activeTab === 1 && (AppStorage.get<boolean>('downloadMultiSelect') ?? false)) {
      AppStorage.setOrCreate('downloadMultiSelect', false);
      setTabBarVisible(true);
      return true;
    }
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
      if (this.activeTab === 1 && (AppStorage.get<boolean>('downloadMultiSelect') ?? false)) {
        AppStorage.setOrCreate('downloadMultiSelect', false);
      }
      this.activeTab = index;
      // 切 Tab 时底栏一定可见，避免上个页面滚动隐藏后新页面找不到底栏
      setTabBarVisible(true);
    }
  }
}
