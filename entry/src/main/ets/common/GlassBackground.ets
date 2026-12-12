/*
 * YunX (云析) 鸿蒙版 - 全页面共享的冰蓝玻璃背景
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 直接使用原型 CSS 渲染的背景纹理，统一主页面与二级页的颜色和光斑位置。
 * 背景只绘制一次，不叠加另一层渐变；不参与点击、焦点或可访问性导航。
 */

@Component
export struct GlassBackground {
  @StorageProp('isDarkMode') isDark: boolean = false;

  build() {
    Image(this.isDark ? $r('app.media.ui_glass_canvas_dark') : $r('app.media.ui_glass_canvas_light'))
      .width('100%')
      .height('100%')
      .objectFit(ImageFit.Fill)
      .hitTestBehavior(HitTestMode.None)
      .focusable(false)
      .accessibilityLevel('no')
  }
}
