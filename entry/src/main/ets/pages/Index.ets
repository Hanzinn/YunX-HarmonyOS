/*
 * YunX (云析) 鸿蒙版 - 主框架
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * Tabs：解析 / 下载 / 我的。
 * 底栏对齐 PrefaceAuto 的 AuraTabBar：56 高、92% 宽、圆角 28、
 * 距底部 max(16, 小横条高度 + 8)。
 */

import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { DownloadEngine } from '../download/DownloadEngine';
import { SettingsStore } from '../common/SettingsStore';
import { AccountMonitor } from '../common/AccountMonitor';
import { DownloadView } from '../view/DownloadView';
import { ResolveView } from '../view/ResolveView';
import { ProfileView } from '../view/ProfileView';
import { AppTheme, TAB_BAR_HEIGHT, TAB_BAR_RADIUS, tabBarMarginBottom } from '../common/SystemBar';
import { NavTabItem } from '../view/NavTabItem';

@Entry
@Component
struct Index {
  @StorageLink('tabIndex') activeTab: number = 0;
  @StorageProp('sys_nav_bar_height') navBarHeight: number = 20;
  @StorageProp('isDarkMode') isDark: boolean = false;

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
  }

  @Builder
  bottomBar() {
    Row() {
      NavTabItem({ title: '解析', icon: $r('sys.symbol.magnifyingglass'), selected: this.activeTab === 0, onSelect: () => { this.selectTab(0); } })
      NavTabItem({ title: '下载', icon: $r('sys.symbol.arrow_down_circle'), selected: this.activeTab === 1, onSelect: () => { this.selectTab(1); } })
      NavTabItem({ title: '我的', icon: $r('sys.symbol.person'), selected: this.activeTab === 2, onSelect: () => { this.selectTab(2); } })
    }
    // 只有 3 个 Tab，条宽收窄，不再拉满屏
    .width('76%')
    .height(TAB_BAR_HEIGHT)
    .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: tabBarMarginBottom(this.navBarHeight) })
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
  }

  private selectTab(index: number): void {
    if (this.activeTab !== index) {
      this.activeTab = index;
    }
  }
}
