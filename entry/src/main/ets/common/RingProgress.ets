/*
 * YunX (云析) 鸿蒙版 - 环形进度
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 外圈加粗进度环：0% 从 12 点开始，顺时针递增，圆心显示百分比。
 * 只读取传入的比例，不参与下载计算。
 */

import { AppTheme } from './SystemBar';
import { Type, Weight } from './Type';

const STROKE_WIDTH: number = 5;

@Component
export struct RingProgress {
  /** 0~100 */
  @Prop progress: number = 0;
  @Prop diameter: number = 50;
  @StorageProp('isDarkMode') isDark: boolean = false;

  /** 底环与进度弧都用同一条 Path 几何，避免 Circle 与 Path 的描边半径约定不同造成空隙。 */
  private ringRadius(): number {
    return vp2px(this.diameter) / 2 - vp2px(STROKE_WIDTH) / 2;
  }

  private fullPath(): string {
    const c: number = vp2px(this.diameter) / 2;
    const r: number = this.ringRadius();
    return `M ${c} ${c - r} A ${r} ${r} 0 1 1 ${c} ${c + r} A ${r} ${r} 0 1 1 ${c} ${c - r}`;
  }

  /** Path.commands 使用 px 坐标，而组件宽高是 vp；必须换算，否则圆弧会缩成一小段。 */
  private arcPath(): string {
    const c: number = vp2px(this.diameter) / 2;
    const r: number = this.ringRadius();
    const p: number = Math.min(100, Math.max(0, this.progress));
    if (p <= 0) {
      return '';
    }
    if (p >= 99.9) {
      // 整圆用两段半弧，避免起终点重合被画成空
      return `M ${c} ${c - r} A ${r} ${r} 0 1 1 ${c} ${c + r} A ${r} ${r} 0 1 1 ${c} ${c - r}`;
    }
    const endAngle: number = (-90 + p * 3.6) * Math.PI / 180;
    const ex: number = c + r * Math.cos(endAngle);
    const ey: number = c + r * Math.sin(endAngle);
    const largeArc: number = p > 50 ? 1 : 0;
    return `M ${c} ${c - r} A ${r} ${r} 0 ${largeArc} 1 ${ex} ${ey}`;
  }

  private percent(): string {
    return `${Math.round(Math.min(100, Math.max(0, this.progress)))}%`;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Path()
        .commands(this.fullPath())
        .width(this.diameter)
        .height(this.diameter)
        .fill(Color.Transparent)
        .stroke(AppTheme.divider(this.isDark))
        .strokeWidth(STROKE_WIDTH)

      Path()
        .commands(this.arcPath())
        .width(this.diameter)
        .height(this.diameter)
        .fill(Color.Transparent)
        .stroke(AppTheme.brand(this.isDark))
        .strokeWidth(STROKE_WIDTH)
        .strokeLineCap(LineCapStyle.Round)

      Text(this.percent())
        .fontSize(Type.cap)
        .fontWeight(Weight.medium)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .maxLines(1)
        .hitTestBehavior(HitTestMode.None)
    }
    .width(this.diameter)
    .height(this.diameter)
  }
}
