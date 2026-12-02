/*
 * YunX (云析) 鸿蒙版 - 主框架
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 PrefaceAuto 的系统栏与底栏处理：
 * - 系统栏全透明，页面 expandSafeArea 铺到系统区；
 * - 顶栏用 Blank().height(statusBarHeight) 避让；
 * - 底部是悬浮圆角导航条：按压跟手光晕 + 按落点切换 + 图标弹跳。
 */

import { curves } from '@kit.ArkUI';
import { DownloadEngine } from '../download/DownloadEngine';
import { DownloadView } from '../view/DownloadView';
import { ResolveView } from '../view/ResolveView';
import { SettingsView } from '../view/SettingsView';
import { SystemBarInfo, AppTheme, TAB_BAR_HEIGHT, TAB_BAR_RADIUS, tabBarMarginBottom, isDarkMode } from '../common/SystemBar';
import { NavTabItem } from '../view/NavTabItem';

/** @Entry 根容器已经把内容铺到系统栏下，这里按实测值做主动避让 */
@Entry
@Component
struct Index {
  @StorageLink('tabIndex') activeTab: number = 0;
  @StorageProp('sys_nav_bar_height') navBarHeight: number = 20;
  @StorageProp('isDarkMode') isDark: boolean = false;

  // 沉浸光感：指尖为光源，整条导航栏任意位置移动都跟随；抬起按落点切换
  @State private barLightOn: boolean = false;
  @State private barLightX: number = 0;
  @State private barLightY: number = 0;
  @State private barWidth: number = 0;

  aboutToAppear(): void {
    DownloadEngine.get().load();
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
          SettingsView()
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
  }

  @Builder
  bottomBar() {
    Stack() {
      // 背景光晕层（常驻渲染，只改透明度/缩放，避免条件挂载闪烁）
      this.barLightLayer()

      Row() {
        NavTabItem({ title: '解析', icon: $r('sys.symbol.magnifyingglass'), selected: this.activeTab === 0, onSelect: () => { this.selectTab(0); } })
        NavTabItem({ title: '下载', icon: $r('sys.symbol.arrow_down_circle'), selected: this.activeTab === 1, onSelect: () => { this.selectTab(1); } })
        NavTabItem({ title: '设置', icon: $r('sys.symbol.gearshape'), selected: this.activeTab === 2, onSelect: () => { this.selectTab(2); } })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 6, right: 6, top: 4, bottom: 4 })
      .alignItems(VerticalAlign.Center)
    }
    .width('92%')
    .height(TAB_BAR_HEIGHT)
    // 底栏抬升：与 PrefaceAuto 一致——小横条高度 + 8 呼吸位，最小 16
    .margin({ bottom: tabBarMarginBottom(this.navBarHeight) })
    // 不用系统 BlurStyle 材质（自带灰蒙版），改用纯模糊保留底色
    .backgroundEffect({
      radius: 22,
      saturation: 1.02,
      brightness: 1.02,
      color: Color.Transparent,
      blurOptions: { grayscale: [0, 0] }
    })
    .backgroundColor(AppTheme.barBg(this.isDark))
    .borderRadius(TAB_BAR_RADIUS)
    .border({ width: 1, color: AppTheme.barBorder(this.isDark) })
    .shadow({ radius: 22, color: AppTheme.barShadow(this.isDark), offsetY: 8 })
    .clip(true)
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const w = Number(newArea.width);
      if (w > 1 && Math.abs(w - this.barWidth) > 0.5) {
        this.barWidth = w;
      }
    })
    .onTouch((event: TouchEvent) => {
      this.onBarTouch(event);
    })
  }

  @Builder
  barLightLayer() {
    // 外层柔光：照亮周围材质，强度随距离衰减
    Circle({ width: 200, height: 200 })
      .fill(Color.Transparent)
      .radialGradient({
        center: [100, 100],
        radius: 100,
        colors: [['#F04C8BF5', 0.0], ['#A64C8BF5', 0.28], ['#4D4C8BF5', 0.58], ['#004C8BF5', 1.0]]
      })
      .position({ x: this.barLightX - 100, y: this.barLightY - 100 })
      .opacity(this.barLightOn ? 1 : 0)
      .scale({ x: this.barLightOn ? 1 : 0.72, y: this.barLightOn ? 1 : 0.72 })
      .animation({ duration: this.barLightOn ? 130 : 340, curve: Curve.EaseOut })
      .hitTestBehavior(HitTestMode.None)

    // 内层高亮核：指尖处最亮的发光点
    Circle({ width: 84, height: 84 })
      .fill(Color.Transparent)
      .radialGradient({
        center: [42, 42],
        radius: 42,
        colors: [['#FFFFFFFF', 0.0], ['#B3FFFFFF', 0.3], ['#00FFFFFF', 1.0]]
      })
      .position({ x: this.barLightX - 42, y: this.barLightY - 42 })
      .opacity(this.barLightOn ? (this.isDark ? 0.9 : 0.75) : 0)
      .scale({ x: this.barLightOn ? 1 : 0.6, y: this.barLightOn ? 1 : 0.6 })
      .animation({ duration: this.barLightOn ? 110 : 300, curve: Curve.EaseOut })
      .hitTestBehavior(HitTestMode.None)
  }

  private onBarTouch(event: TouchEvent): void {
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
      const idx = this.barIndexAt(this.barLightX);
      if (idx >= 0) {
        this.selectTab(idx);
      }
    } else if (event.type === TouchType.Cancel) {
      this.barLightOn = false;
    }
  }

  /** 按落点 x 反算目标 Tab：把整个条宽三等分 */
  private barIndexAt(x: number): number {
    if (this.barWidth <= 1) {
      return -1;
    }
    const third = this.barWidth / 3;
    if (x < third) {
      return 0;
    }
    if (x < third * 2) {
      return 1;
    }
    return 2;
  }

  private selectTab(index: number): void {
    if (this.activeTab !== index) {
      this.activeTab = index;
    }
  }
}
