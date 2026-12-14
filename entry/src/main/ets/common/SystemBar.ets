/*
 * YunX (云析) 鸿蒙版 - 系统栏管理
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 PrefaceAuto 的处理：
 * - 状态栏 / 导航条恒为全透明，颜色由页面自己的渐变提供；
 * - 窗口底色在 setWindowLayoutFullScreen 之前先设为不透明，避免转场首帧露桌面；
 * - 用 getWindowAvoidArea 实测状态栏与手势小横条高度（vp），页面里用
 *   Blank().height(...) 或 padding 主动避让；
 * - 页面根容器 expandSafeArea([SYSTEM],[TOP,BOTTOM]) 铺满到系统栏下。
 */

import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { display } from '@kit.ArkUI';
import { Log } from './Log';

/** 状态栏 / 小横条避让高度（vp），AppStorage 全局可读 */
export class SystemBarInfo {
  /**
   * 状态栏高度。页面里不要直接调这个（非响应式），
   * 请用 @StorageProp('sys_status_bar_height') 读，才能在高值变化时重排。
   */
  static statusBarHeight(): number {
    return AppStorage.get<number>('sys_status_bar_height') ?? 38;
  }

  static navBarHeight(): number {
    return AppStorage.get<number>('sys_nav_bar_height') ?? 20;
  }
}

/**
 * 悬浮底栏几何（对齐 PrefaceAuto 的 AuraTabBar：56 高、92% 宽、圆角 28、
 * 距底部 max(16, 小横条高度 + 8)）。改这里会同时影响三个页面的内容留白。
 */
export const TAB_BAR_HEIGHT: number = 56;
export const TAB_BAR_RADIUS: number = 28;

/** 底栏距屏幕底部的距离 */
export function tabBarMarginBottom(navBarHeight: number): number {
  return Math.max(16, navBarHeight + 8);
}

/** 页面内容底部留白：只留呼吸位，**内容可以滚到底栏下面**（底栏是半透明 + 模糊，能透出文字） */
export function contentBottomPad(navBarHeight: number): number {
  return 16;
}

/** 顶栏内容区高度（不含状态栏），对齐 PrefaceAuto 的 statusBar + 44 做法 */
export const HEADER_CONTENT_HEIGHT: number = 44;

/**
 * 底栏显隐（对齐 PrefaceAuto 的 is_tab_bar_visible）：
 * 内容**上滑**看更多时隐藏，**下滑**或滚到两端时立刻恢复。
 * 放在 AppStorage 里，三个页面的滚动容器都能驱动它，Index 只负责读。
 */
export const TAB_BAR_VISIBLE_KEY: string = 'tab_bar_visible';

export function setTabBarVisible(visible: boolean): void {
  if (visible && (AppStorage.get<boolean>('downloadMultiSelect') ?? false) &&
    (AppStorage.get<number>('tabIndex') ?? 0) === 1) {
    return;
  }
  if (AppStorage.get<boolean>(TAB_BAR_VISIBLE_KEY) !== visible) {
    AppStorage.setOrCreate<boolean>(TAB_BAR_VISIBLE_KEY, visible);
  }
}

/**
 * 滚动方向 → 底栏显隐。
 * @param deltaY Scroll/List 的 onScroll 给的本帧增量：正数=手指上滑（内容往下走，看更多），负数=手指下拉
 */
export function onContentScroll(deltaY: number): void {
  if (deltaY > 6) {
    setTabBarVisible(false);
  } else if (deltaY < -2) {
    setTabBarVisible(true);
  }
}

/** 冰蓝玻璃主题：环境色与半透明面板分开，弹窗使用不透明底色保证可读性。 */
export class AppTheme {
  static pageBg(isDark: boolean): string {
    return isDark ? '#101923' : '#F3F9FC';
  }
  static ambientTop(isDark: boolean): string {
    return isDark ? '#182D3C' : '#E1F2FB';
  }
  static ambientBottom(isDark: boolean): string {
    return isDark ? '#1B2338' : '#EAF0FC';
  }
  static brand(isDark: boolean): string {
    return isDark ? '#83C4ED' : '#3A80B5';
  }
  /** 白字实心按钮用较深蓝色，与图标强调色分开以保证深色模式对比。 */
  static buttonBg(isDark: boolean): string {
    return isDark ? '#346F9B' : '#58A2CD';
  }
  static textMuted(isDark: boolean): string {
    return isDark ? '#9AAEBF' : '#839BAB';
  }
  static loginBorder(isDark: boolean): string {
    return isDark ? '#588B86' : '#A0C7C4';
  }
  static glassBg(isDark: boolean): string {
    return isDark ? '#B8203040' : '#87FFFFFF';
  }
  static glassBorder(isDark: boolean): string {
    return isDark ? '#3D829FB5' : '#FFFFFFFF';
  }
  static glassShadow(isDark: boolean): string {
    return isDark ? '#24000000' : '#0D537B9C';
  }
  static cardBg(isDark: boolean): string {
    return isDark ? '#1C2A38' : '#F8FCFF';
  }
  static cardBorder(isDark: boolean): string {
    return isDark ? '#304657' : '#DCEAF3';
  }
  static cardShadow(isDark: boolean): string {
    return AppTheme.glassShadow(isDark);
  }
  static inputBg(isDark: boolean): string {
    return isDark ? '#B3142332' : '#82FFFFFF';
  }
  static brandTint(isDark: boolean): string {
    return isDark ? '#253F54' : '#E3F1FA';
  }
  static successBg(isDark: boolean): string {
    return isDark ? '#183C34' : '#E7F5F0';
  }
  static warningBg(isDark: boolean): string {
    return isDark ? '#382E20' : '#FBF2E4';
  }
  static textPrimary(isDark: boolean): string {
    return isDark ? '#E1EEF7' : '#29475A';
  }
  static textSecondary(isDark: boolean): string {
    return isDark ? '#9AAEBF' : '#6C879A';
  }
  static divider(isDark: boolean): string {
    return isDark ? '#304352' : '#DCEAF3';
  }
  static chipBg(isDark: boolean): string {
    return isDark ? '#293E50' : '#A6FFFFFF';
  }
  static chipBgActive(isDark: boolean): string {
    return isDark ? '#30516A' : '#E3F1FA';
  }
  static dangerBg(isDark: boolean): string {
    return isDark ? '#3A2529' : '#FCEFED';
  }
  /** 中透明玻璃底栏，配合背景模糊，保留内容透出与跟手光感。 */
  static barBg(isDark: boolean): string {
    return isDark ? '#66203040' : '#59FFFFFF';
  }
  static barBorder(isDark: boolean): string {
    return isDark ? '#3D829FB5' : '#E6FFFFFF';
  }
  static barShadow(isDark: boolean): string {
    return isDark ? '#48000000' : '#1C537B9C';
  }
  static loginBannerBg(isDark: boolean): string {
    return isDark ? '#3A2C14' : '#FDF3E3';
  }
  static loginBannerText(isDark: boolean): string {
    return isDark ? '#E8B36A' : '#8A4B00';
  }
  static errorBg(isDark: boolean): string {
    return isDark ? '#3A2529' : '#FCEFED';
  }
  static statusDoneBg(isDark: boolean): string {
    return isDark ? '#183C34' : '#E7F5F0';
  }
  static gradientEnd(isDark: boolean): string {
    return isDark ? '#456B9B' : '#5686C7';
  }
  static headerSubText(): string {
    return '#DCEEF8';
  }
}

/** 初始化系统栏样式：透明 + 内容色跟随深浅 */
export function applySystemBars(win: window.Window, isDark: boolean): void {
  try {
    // ⚠️ 顺序关键：必须先设窗口底色，再开全屏布局。
    // 反过来全屏布局生效瞬间窗口底色仍是默认透明，转场首帧会露出桌面。
    win.setWindowBackgroundColor(AppTheme.pageBg(isDark));
    win.setWindowLayoutFullScreen(true);
    win.setWindowSystemBarProperties({
      statusBarColor: '#00000000',
      statusBarContentColor: isDark ? '#FFFFFF' : '#000000',
      navigationBarColor: '#00000000',
      navigationBarContentColor: isDark ? '#FFFFFF' : '#000000'
    });
  } catch (e) {
    const err = e as Error;
    Log.err('setSystemBarProperties 失败', err);
  }
}

/** 避让区监听只订阅一次，避免重复注册 */
let avoidAreaSubscribed: boolean = false;

/**
 * 读取避让区真实高度（px → vp）并写进 AppStorage，供页面避让。
 * 可重复调用：每次都刷新数值，但只订阅一次 avoidAreaChange。
 */
export function measureAvoidAreas(context: common.UIAbilityContext): void {
  window.getLastWindow(context).then((win: window.Window) => {
    try {
      readAndStore(win);
      if (avoidAreaSubscribed) {
        return;
      }
      avoidAreaSubscribed = true;
      win.on('avoidAreaChange', (data) => {
        if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
          storeStatusBar(pxToVp(data.area.topRect.height));
        } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          storeNavBar(pxToVp(data.area.bottomRect.height));
        }
      });
    } catch (e) {
      // 部分模拟器/平板没有避让区，保持默认值
    }
  }).catch(() => {
  });
}

/** 同步读一次避让区：EntryAbility 在 loadContent 之前调用，避免首帧按默认值排版导致顶栏压住状态栏 */
export function applyAvoidAreas(win: window.Window): void {
  readAndStore(win);
}

function readAndStore(win: window.Window): void {
  try {
    const topArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    if (topArea) {
      storeStatusBar(pxToVp(topArea.topRect.height));
    }
    const botArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    if (botArea) {
      storeNavBar(pxToVp(botArea.bottomRect.height));
    }
  } catch (e) {
    // 忽略
  }
}

/** 状态栏高度下限 24vp：全屏布局下部分机型回报 0，按 0 排版会把顶栏顶到系统图标底下 */
function storeStatusBar(vp: number): void {
  const h = vp > 0 ? Math.max(24, vp) : 38;
  AppStorage.setOrCreate<number>('sys_status_bar_height', Math.round(h));
}

function storeNavBar(vp: number): void {
  const h = vp > 0 ? vp : 20;
  AppStorage.setOrCreate<number>('sys_nav_bar_height', Math.round(h));
}

function pxToVp(px: number): number {
  try {
    return px2vp(px);
  } catch (e) {
    try {
      const d = display.getDefaultDisplaySync();
      return px / d.densityPixels;
    } catch (e2) {
      return px / 3;
    }
  }
}

/** 全局深浅色状态：AppStorage 里缓存，页面里用 @StorageProp('isDarkMode') 读 */
export function setDarkMode(isDark: boolean): void {
  AppStorage.setOrCreate('isDarkMode', isDark);
}

export function isDarkMode(): boolean {
  return AppStorage.get<boolean>('isDarkMode') ?? false;
}

/** 根据用户主题偏好（system/light/dark）与系统深浅色计算最终是否深色 */
export function resolveThemeDark(mode: string, systemDark: boolean): boolean {
  if (mode === 'dark') {
    return true;
  }
  if (mode === 'light') {
    return false;
  }
  return systemDark;
}

/** 立即切换并应用主题到全局状态与系统栏 */
export function applyThemeMode(context: common.UIAbilityContext, mode: string): void {
  const sysDark = AppStorage.get<boolean>('sys_color_mode_dark') ?? false;
  const isDark = resolveThemeDark(mode, sysDark);
  setDarkMode(isDark);
  window.getLastWindow(context).then((win: window.Window) => {
    applySystemBars(win, isDark);
  }).catch(() => {
  });
}
