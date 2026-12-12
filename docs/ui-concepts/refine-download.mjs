import fs from 'node:fs';
const p='entry/src/main/ets/view/DownloadView.ets';let s=fs.readFileSync(p,'utf8').replace(/\r\n/g,'\n');
function section(start,end,value){const a=s.indexOf(start),b=s.indexOf(end,a+start.length);if(a<0||b<0)throw new Error(start);s=s.slice(0,a)+value+s.slice(b);}
s=s.replace("import { Type, Weight } from '../common/Type';","import { Type, Weight } from '../common/Type';\nimport { LineIcon } from '../common/LineIcon';");
s=s.replace("@State totalSpeedText: string = '0 B/s';","@State totalSpeedText: string = '0';\n  @State totalSpeedUnit: string = 'B/s';\n  @State runningCount: number = 0;");
s=s.replace('    this.totalSpeedText = DownloadEngine.formatSpeed(totalSpeed);',`    const speedLabel: string = totalSpeed > 0 ? DownloadEngine.formatSpeed(totalSpeed) : '0 B/s';
    const speedParts: string[] = speedLabel.split(' ');
    this.totalSpeedText = speedParts[0];
    this.totalSpeedUnit = speedParts.length > 1 ? speedParts[1] : 'B/s';
    this.runningCount = list.filter((task: DownloadTask) => task.status === TaskStatus.DOWNLOADING).length;`);
s=s.replace('.padding({ left: 16, right: 16 })','.padding({ left: 24, right: 24 })');
section('  @Builder\n  transferSummary() {','  @Builder\n  filterBar() {',`  @Builder
  transferSummary() {
    Row({ space: 12 }) {
      Column({ space: 8 }) {
        Text()
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
        Row({ space: 4 }) {
          Text(this.totalSpeedText)
            .fontSize(Type.display)
            .fontWeight(Weight.medium)
            .fontColor(AppTheme.brand(this.isDark))
          Text(this.totalSpeedUnit)
            .fontSize(Type.cap)
            .fontColor(AppTheme.brand(this.isDark))
            .padding({ bottom: 2 })
        }
        .alignItems(VerticalAlign.Bottom)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Column() {
        LineIcon({ name: 'download', iconSize: 23, tone: 'brand' })
      }
      .width(50)
      .height(50)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(AppTheme.inputBg(this.isDark))
      .borderRadius(25)
      .border({ width: 1, color: AppTheme.cardBorder(this.isDark) })
    }
    .width('100%')
    .padding(18)
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .margin({ top: 20, bottom: 20 })
  }

`.replace('\u0001','`当前传输速度 · ${this.runningCount} 个任务进行中`'));
s=s.replace('.backgroundColor(this.filterIndex === index ? AppTheme.brandTint(this.isDark) : AppTheme.glassBg(this.isDark))','.backgroundColor(this.filterIndex === index ? AppTheme.brandTint(this.isDark) : Color.Transparent)');
s=s.replace("    .border({\n      width: 1,\n      color: this.filterIndex === index ? Color.Transparent : AppTheme.glassBorder(this.isDark)\n    })",'');
s=s.replace('.padding({ top: 8, bottom: 4 })','.padding({ top: 0, bottom: 20 })').replace('.padding({ left: 4, top: 8, bottom: 4 })','.padding({ top: 16, bottom: 6 })').replace('.padding({ left: 4, right: 2, top: 8, bottom: 4 })','.padding({ top: 16, bottom: 6 })');
s=s.replace(".backgroundColor(AppTheme.chipBg(this.isDark))\n        .fontColor(AppTheme.textSecondary(this.isDark))\n        .borderRadius(12)",".backgroundColor(Color.Transparent)\n        .fontColor(AppTheme.brand(this.isDark))\n        .borderRadius(12)");
s=s.replace("          Text(`${this.tasks.length} 个任务`)\n            .fontSize(Type.sub)\n            .fontColor(AppTheme.textSecondary(this.isDark))\n",'');
s=s.replace("            SymbolGlyph($r('sys.symbol.folder_fill'))\n              .fontSize(15)\n              .fontColor([AppTheme.textPrimary(this.isDark)])","            LineIcon({ name: 'folder', iconSize: 13, tone: 'muted' })");
s=s.replace("Text('下载目录')\n              .fontSize(Type.cap)\n              .fontWeight(Weight.medium)\n              .fontColor(AppTheme.textPrimary(this.isDark))","Text('下载目录')\n              .fontSize(Type.cap)\n              .fontWeight(Weight.normal)\n              .fontColor(AppTheme.textMuted(this.isDark))");
s=s.replace('.padding({ left: 4, right: 4 })','.padding({ left: 0, right: 0 })');
s=s.replace("this.iconAction($r('sys.symbol.play_circle')","this.iconAction('play'").replace("this.iconAction($r('sys.symbol.pause')","this.iconAction('pause'").replace("this.iconAction($r('sys.symbol.play')","this.iconAction('play'").replace("this.iconAction($r('sys.symbol.link')","this.iconAction('link'").replace("this.iconAction($r('sys.symbol.trash')","this.iconAction('trash'");
s=s.replace("          }, false, true)\n        }\n        if (task.status", "          }, false, true)\n        }\n        if (task.status");
s=s.replace("          })\n        }\n        if (task.status === TaskStatus.PAUSED", "          }, false, true)\n        }\n        if (task.status === TaskStatus.PAUSED");
section('  /** 文件类型徽章：','  /** 复制任务直链：',`  /** 文件类型图标沿用原型线条与语义底色。 */
  @Builder
  statusBadge(task: DownloadTask) {
    Column() {
      LineIcon({ name: this.fileTypeName(task.name), iconSize: 18, tone: this.fileTone(task.name) })
    }
    .width(35)
    .height(39)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.fileTone(task.name) === 'amber' ? AppTheme.warningBg(this.isDark)
      : this.fileTone(task.name) === 'green' ? AppTheme.successBg(this.isDark)
        : this.fileTone(task.name) === 'purple' ? (this.isDark ? '#352D49' : '#F1EAFA') : AppTheme.brandTint(this.isDark))
    .borderRadius(9)
  }

  @Builder
  iconAction(icon: string, tip: string, onTap: () => void, danger: boolean = false,
    primary: boolean = false) {
    Column() {
      LineIcon({ name: icon, iconSize: 14, tone: primary ? 'brand' : 'muted' })
    }
    .width(26)
    .height(28)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(primary ? AppTheme.brandTint(this.isDark) : Color.Transparent)
    .borderRadius(8)
    .accessibilityText(tip)
    .onClick(() => { onTap(); })
  }

  private fileTypeName(name: string): string {
    const ext: string = this.extOf(name);
    if ('|jpg|jpeg|png|gif|webp|bmp|svg|heic|'.indexOf() >= 0) { return 'image'; }
    if ('|mp4|mkv|avi|mov|flv|wmv|webm|m3u8|ts|m4v|'.indexOf() >= 0) { return 'video'; }
    if ('|zip|rar|7z|tar|gz|bz2|xz|'.indexOf() >= 0) { return 'archive'; }
    if ('|mp3|flac|wav|aac|ogg|m4a|opus|wma|'.indexOf() >= 0) { return 'waveform'; }
    if ('|apk|hap|exe|msi|dmg|pkg|'.indexOf() >= 0) { return 'grid'; }
    return 'file';
  }

  private fileTone(name: string): string {
    const kind: string = this.fileTypeName(name);
    return kind === 'archive' ? 'amber' : kind === 'image' ? 'green' : kind === 'file' ? 'purple' : 'brand';
  }

`.replaceAll('\u0001','`|${ext}|`'));
s=s.replace('.fontColor(task.status === TaskStatus.FAILED\n              ? $r(\'app.color.danger\') : AppTheme.textSecondary(this.isDark))',".fontColor(task.status === TaskStatus.FAILED\n              ? '#BD7068' : task.status === TaskStatus.DOWNLOADING ? AppTheme.brand(this.isDark) : AppTheme.textMuted(this.isDark))");
s=s.replace('            .layoutWeight(1.5)','            .constraintSize({ maxWidth: \'68%\' })').replace('            .layoutWeight(1)\n        }\n        .width(\'100%\')','            .constraintSize({ maxWidth: \'45%\' })\n        }\n        .width(\'100%\')');
s=s.replace('Column({ space: 4 }) {\n        Text(task.name)','Column({ space: 7 }) {\n        Text(task.name)');
s=s.replace('.padding({ left: 4, right: 2, top: 15, bottom: 15 })','.padding({ top: 20, bottom: 20 })');
s=s.replace("        v.color = '#D97706';","        v.color = this.isDark ? '#52758D' : '#9CC4DC';").replace("        v.color = '#DC2626';","        v.color = '#C28B80';");
fs.writeFileSync(p,s);
