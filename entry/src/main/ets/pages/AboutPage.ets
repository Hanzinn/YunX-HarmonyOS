/*
 * YunX (云析) 鸿蒙版 - 关于页（二级）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { promptAction, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { bundleManager, common, Want } from '@kit.AbilityKit';
import { AppTheme, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { GlassBackground } from '../common/GlassBackground';
import { LineIcon } from '../common/LineIcon';

@Entry
@Component
struct AboutPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;

  build() {
    Stack() {
      GlassBackground()
      Column() {
        this.header()
        Scroll() {
          Column({ space: 14 }) {
            Column({ space: 8 }) {
              Image($r('app.media.app_icon'))
                .width(72)
                .height(72)
                .borderRadius(18)
                .shadow({ radius: 16, color: AppTheme.glassShadow(this.isDark), offsetY: 4 })
              Text('云析 YunX · 鸿蒙版')
                .fontSize(Type.title)
                .fontWeight(Weight.strong)
                .fontColor(AppTheme.textPrimary(this.isDark))
                .margin({ top: 4 })
              Text(`v${this.appVersion()} · 移植自 Android 版`)
                .fontSize(Type.cap)
                .fontWeight(Weight.medium)
                .fontColor(AppTheme.brand(this.isDark))
                .padding({ left: 12, right: 12, top: 4, bottom: 4 })
                .backgroundColor(AppTheme.brandTint(this.isDark))
                .borderRadius(12)
            }
            .width('100%')
            .padding({ top: 26, bottom: 24 })
            .backgroundColor(AppTheme.glassBg(this.isDark))
            .borderRadius(18)
            .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
            .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })

            Column() {
              this.infoRow('原项目', 'github.com/CYQawa/YunX', true)
              Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })
              this.infoRow('鸿蒙仓库', 'github.com/hanx591/YunX-HarmonyOS', true)
              Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })
              this.infoRow('开源协议', 'AGPL-3.0', false)
            }
            .width('100%')
            .backgroundColor(AppTheme.glassBg(this.isDark))
            .borderRadius(18)
            .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
            .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
            .clip(true)

            Column() {
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('爱发电赞助')
                    .fontSize(Type.body)
                    .fontWeight(Weight.medium)
                    .fontColor(AppTheme.textPrimary(this.isDark))
                  Text('afdian.com/a/hanx591 · 自愿无偿支持')
                    .fontSize(Type.cap)
                    .fontColor(AppTheme.brand(this.isDark))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Text('前往')
                  .fontSize(Type.cap)
                  .fontWeight(Weight.medium)
                  .fontColor(AppTheme.brand(this.isDark))
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                  .backgroundColor(AppTheme.brandTint(this.isDark))
                  .borderRadius(12)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => {
                this.openSponsorPage();
              })
            }
            .width('100%')
            .backgroundColor(AppTheme.glassBg(this.isDark))
            .borderRadius(18)
            .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
            .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
            .clip(true)
          }
          .width('100%')
          .padding({ left: 24, right: 24, top: 12, bottom: Math.max(32, this.navBarH + 12) })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 10 }) {
        Button() {
          LineIcon({ name: 'back', iconSize: 18, tone: 'muted' })
        }
        .width(34)
        .height(34)
        .padding(0)
        .backgroundColor(AppTheme.glassBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .onClick(() => {
          router.back();
        })
        Text('关于')
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  @Builder
  infoRow(label: string, value: string, copyable: boolean) {
    Row({ space: 10 }) {
      Text(label)
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width(68)
      Text(value)
        .fontSize(Type.sub)
        .fontColor(copyable ? AppTheme.brand(this.isDark) : AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (copyable) {
        LineIcon({ name: 'copy', iconSize: 15, tone: 'muted' })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .onClick(() => {
      if (copyable) {
        const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, `https://${value}`);
        pasteboard.getSystemPasteboard().setData(data).then(() => {
          promptAction.showToast({ message: '链接已复制' });
        }).catch(() => {
        });
      }
    })
  }

  private openSponsorPage(): void {
    const url = 'https://afdian.com/a/hanx591';
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      };
      ctx.startAbility(want).catch(() => {
        this.copyUrl(url, '已复制爱发电链接');
      });
    } catch (_e) {
      this.copyUrl(url, '已复制爱发电链接');
    }
  }

  private copyUrl(url: string, toastText: string): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      promptAction.showToast({ message: toastText });
    }).catch(() => {
    });
  }

  private appVersion(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName;
    } catch (e) {
      return '未知';
    }
  }
}
