/*
 * YunX (云析) 鸿蒙版 - 底部导航页签单项
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 使用与 HTML 原型同源的线性图标：
 * - 按压内收形变 + 弹簧回弹
 * - 选中态品牌色与轻玻璃胶囊
 */

import { curves } from '@kit.ArkUI';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { LineIcon } from '../common/LineIcon';

/** 弹性曲线（对齐 AuraWidgets 的 AURA_TAB / AURA_PRESS） */
const PRESS_CURVE: ICurve = curves.responsiveSpringMotion(0.18, 0.82, 0.12);

@Component
export struct NavTabItem {
  @Prop title: string = '';
  @Prop icon: string = 'link';
  @Prop selected: boolean = false;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State private pressed: boolean = false;

  onSelect: () => void = () => {
  };

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 选中态使用更实的浅蓝底；只在选中时渲染，避免切换时前一页签淡出闪一下。
      if (this.selected) {
        Row()
          .width('90%')
          .height(46)
          .backgroundColor(this.isDark ? '#334F66' : '#D7EBF8')
          .borderRadius(22)
          .border({ width: 1, color: this.isDark ? '#4D829FB5' : '#B8DCEE' })
          .hitTestBehavior(HitTestMode.None)
      }
      Column({ space: 4 }) {
        LineIcon({ name: this.icon, iconSize: 20, tone: this.selected ? 'brand' : 'muted' })
        Text(this.title)
          .fontSize(Type.cap)
          .fontWeight(Weight.normal)
          .fontColor(this.selected ? AppTheme.brand(this.isDark) : AppTheme.textMuted(this.isDark))
      }
      .justifyContent(FlexAlign.Center)
      .scale({ x: this.pressed ? 0.92 : 1, y: this.pressed ? 0.92 : 1 })
      .animation({ curve: PRESS_CURVE })
      .hitTestBehavior(HitTestMode.None)
    }
    .layoutWeight(1)
    .height(48)
    .borderRadius(22)
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => this.onSelect())
  }
}
