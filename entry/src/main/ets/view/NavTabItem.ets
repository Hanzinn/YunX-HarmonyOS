/*
 * YunX (云析) 鸿蒙版 - 底部导航页签单项
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 PrefaceAuto 的 AuraTabItem：
 * - 图标弹跳（BounceSymbolEffect + EffectDirection.DOWN）
 * - 按压内收形变 + 弹簧回弹
 * - 选中态品牌色 + 加粗 + 轻微放大
 */

import { curves } from '@kit.ArkUI';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';

/** 弹性曲线（对齐 AuraWidgets 的 AURA_TAB / AURA_PRESS） */
const TAB_CURVE: ICurve = curves.springMotion(0.36, 0.82, 0.12);
const PRESS_CURVE: ICurve = curves.responsiveSpringMotion(0.18, 0.82, 0.12);

@Component
export struct NavTabItem {
  @Prop title: string = '';
  @Prop icon: Resource = $r('sys.symbol.house');
  @Prop @Watch('onSelectedChanged') selected: boolean = false;
  @StorageProp('isDarkMode') isDark: boolean = false;

  @State private pressed: boolean = false;
  @State private bounceTrigger: number = 0;

  /** 只创建一次，避免每次重渲染生成新实例导致动效被重复触发 */
  private readonly bounceEffect: BounceSymbolEffect =
    new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.DOWN);

  onSelect: () => void = () => {
  };

  private onSelectedChanged(): void {
    if (this.selected) {
      this.bounceTrigger += 1;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 选中态柔和胶囊底色
      Row()
        .width('84%')
        .height(42)
        .borderRadius(21)
        .backgroundColor(this.selected ? AppTheme.brandTint(this.isDark) : Color.Transparent)
        .opacity(this.selected ? 1 : 0)
        .scale({ x: this.selected ? 1 : 0.85, y: this.selected ? 1 : 0.85 })
        .animation({ curve: TAB_CURVE })

      Column({ space: 2 }) {
        SymbolGlyph(this.icon)
          .fontSize(21)
          .fontWeight(this.selected ? Weight.strong : Weight.medium)
          .fontColor(this.selected ? [$r('app.color.brand_primary')] : [AppTheme.textSecondary(this.isDark)])
          .scale({ x: this.selected ? 1.06 : 1, y: this.selected ? 1.06 : 1 })
          .animation({ curve: TAB_CURVE })
          .symbolEffect(this.bounceEffect, this.bounceTrigger)
        Text(this.title)
          .fontSize(Type.cap)
          .fontWeight(this.selected ? Weight.strong : Weight.medium)
          .fontColor(this.selected ? $r('app.color.brand_primary') : AppTheme.textSecondary(this.isDark))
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
