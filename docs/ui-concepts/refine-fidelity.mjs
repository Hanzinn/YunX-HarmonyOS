import fs from 'node:fs';
const root='entry/src/main/ets/';
function change(file,fn){const p=root+file,s=fs.readFileSync(p,'utf8').replace(/\r\n/g,'\n');fs.writeFileSync(p,fn(s));}
function section(s,start,end,value){const a=s.indexOf(start),b=s.indexOf(end,a+start.length);if(a<0||b<0)throw new Error(start);return s.slice(0,a)+value+s.slice(b);}
change('common/Type.ets',s=>s.replace('display 24','display 22').replace('display: number = 24','display: number = 22').replace('head: number = 17','head: number = 16').replace('body: number = 16','body: number = 15').replace('sub: number = 14','sub: number = 13').replace('cap: number = 12','cap: number = 11'));
change('common/SystemBar.ets',s=>s.replace("  static glassBg(isDark: boolean): string {",`  static textMuted(isDark: boolean): string {
    return isDark ? '#9AAEBF' : '#839BAB';
  }
  static loginBorder(isDark: boolean): string {
    return isDark ? '#588B86' : '#A0C7C4';
  }
  static glassBg(isDark: boolean): string {`).replace("return isDark ? '#346F9B' : '#3A80B5';","return isDark ? '#346F9B' : '#58A2CD';"));
change('view/NavTabItem.ets',s=>{
s=s.replace("import { Type, Weight } from '../common/Type';","import { Type, Weight } from '../common/Type';\nimport { LineIcon } from '../common/LineIcon';");
s=s.replace("@Prop icon: Resource = $r('sys.symbol.house');","@Prop icon: string = 'link';");
s=section(s,'  @Prop @Watch(\'onSelectedChanged\')','  onSelect:',`  @Prop selected: boolean = false;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State private pressed: boolean = false;

`);
s=section(s,'  private onSelectedChanged(): void {','  build() {','');
s=section(s,'        SymbolGlyph(this.icon)','        Text(this.title)',`        LineIcon({ name: this.icon, iconSize: 20, tone: this.selected ? 'brand' : 'muted' })
`);
s=s.replace('.fontWeight(this.selected ? Weight.strong : Weight.medium)','.fontWeight(Weight.normal)').replace('AppTheme.textSecondary(this.isDark)','AppTheme.textMuted(this.isDark)').replace('Column({ space: 2 })','Column({ space: 4 })');
return s;});
change('pages/Index.ets',s=>s.replace("icon: $r('sys.symbol.link')","icon: 'link'").replace("icon: $r('sys.symbol.arrow_down_circle')","icon: 'download'").replace("icon: $r('sys.symbol.person')","icon: 'person'").replace('      Tabs({ barPosition:',`      Image(this.isDark ? $r('app.media.ui_glass_background_dark') : $r('app.media.ui_glass_background_light'))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Fill)
        .hitTestBehavior(HitTestMode.None)
      Tabs({ barPosition:`));
change('view/ResolveView.ets',s=>{
s=s.replace("import { Type, Weight } from '../common/Type';","import { Type, Weight } from '../common/Type';\nimport { LineIcon } from '../common/LineIcon';").replace('const PAD_H: number = 16;','const PAD_H: number = 24;');
s=s.replace('.padding({ left: 20, right: 20 })','.padding({ left: 24, right: 24 })');
s=s.replace("          SymbolGlyph($r('sys.symbol.clock_fill'))\n            .fontSize(15)\n            .fontColor([AppTheme.textPrimary(this.isDark)])","          LineIcon({ name: 'history', iconSize: 13, tone: 'muted' })");
s=s.replace("Text('历史')\n            .fontSize(Type.cap)\n            .fontWeight(Weight.medium)\n            .fontColor(AppTheme.textPrimary(this.isDark))","Text('历史')\n            .fontSize(Type.cap)\n            .fontWeight(Weight.normal)\n            .fontColor(AppTheme.textMuted(this.isDark))");
s=s.replace("Text('让内容，自由流动。')\n        .fontSize(Type.display)\n        .fontWeight(Weight.medium)","Text('让内容，自由流动。')\n        .fontSize(Type.display)\n        .fontWeight(Weight.normal)");
s=s.replace("Text('网盘、视频与图集，一处轻松解析。')","Text('粘贴链接，连接你喜欢的每一份内容。')").replace('.padding({ left: 4, top: 4, bottom: 4 })','.padding({ top: 6, bottom: 6 })');
s=section(s,'  @Builder\n  inputCard() {','  @Builder\n  loginBanner() {',`  @Builder
  inputCard() {
    Column({ space: 12 }) {
      Row({ space: 7 }) {
        LineIcon({ name: 'link', iconSize: 15, tone: 'brand' })
        Text('分享链接')
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text(this.recognized.length > 0 ? this.recognized : '自动识别平台')
          .fontSize(Type.cap)
          .fontColor(AppTheme.brand(this.isDark))
          .padding({ left: 7, right: 7, top: 4, bottom: 4 })
          .backgroundColor(AppTheme.brandTint(this.isDark))
          .borderRadius(6)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')

      Stack({ alignContent: Alignment.BottomStart }) {
        TextArea({ text: this.input, placeholder: '粘贴网盘 / 视频分享链接\\n或包含链接的整段分享文案' })
          .width('100%')
          .height('100%')
          .fontSize(Type.sub)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .placeholderColor(AppTheme.textMuted(this.isDark))
          .backgroundColor(Color.Transparent)
          .padding({ left: 13, right: 13, top: 15, bottom: 32 })
          .onChange((value: string) => {
            this.input = value;
            this.detect(value);
            this.dropStaleResult(value);
          })
        Row({ space: 5 }) {
          LineIcon({ name: 'spark', iconSize: 11, tone: 'muted' })
          Text('支持自动识别链接与提取码')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textMuted(this.isDark))
        }
        .padding({ left: 13, bottom: 12 })
        .hitTestBehavior(HitTestMode.None)
      }
      .height(126)
      .width('100%')
      .backgroundColor(this.isDark ? AppTheme.inputBg(true) : '#70FFFFFF')
      .borderRadius(16)
      .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })

      Row({ space: 12 }) {
        Text('提取码')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
        TextInput({ text: this.pwdInput, placeholder: '可选，无提取码可留空' })
          .height(34)
          .layoutWeight(1)
          .backgroundColor(AppTheme.inputBg(this.isDark))
          .borderRadius(9)
          .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
          .fontSize(Type.cap)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .placeholderColor(AppTheme.textMuted(this.isDark))
          .padding({ left: 11, right: 11 })
          .onChange((v: string) => { this.pwdInput = v; })
      }
      .width('100%')

      Row({ space: 7 }) {
        Button() {
          Row({ space: 5 }) {
            LineIcon({ name: 'paste', iconSize: 14, tone: 'muted' })
            Text('粘贴').fontSize(Type.sub).fontColor(AppTheme.textMuted(this.isDark))
          }
          .justifyContent(FlexAlign.Center)
        }
        .width(70)
        .height(40)
        .padding(0)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(10)
        .onClick(() => { this.pasteFromClipboard(); })
        Button('清空')
          .fontSize(Type.sub)
          .width(54)
          .height(40)
          .padding(0)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor(AppTheme.textMuted(this.isDark))
          .borderRadius(10)
          .onClick(() => {
            if (!this.busy && (this.input.length > 0 || this.pwdInput.length > 0)) { this.reset(); }
          })
        Button() {
          Row({ space: 6 }) {
            if (this.parsing()) {
              LoadingProgress().width(14).height(14).color(Color.White)
            } else {
              LineIcon({ name: 'search', iconSize: 14, tone: 'white' })
            }
            Text(this.parsing() ? '解析中' : '解析链接')
              .fontSize(Type.sub)
              .fontWeight(Weight.medium)
              .fontColor(Color.White)
              .maxLines(1)
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
        }
        .height(40)
        .padding({ left: 8, right: 8 })
        .layoutWeight(1)
        .enabled(!this.parsing())
        .backgroundColor(this.parsing() ? AppTheme.textSecondary(this.isDark) : AppTheme.buttonBg(this.isDark))
        .linearGradient({
          angle: 120,
          colors: this.parsing()
            ? [[AppTheme.textSecondary(this.isDark), 0], [AppTheme.textSecondary(this.isDark), 1]]
            : [[AppTheme.buttonBg(this.isDark), 0], [AppTheme.gradientEnd(this.isDark), 1]]
        })
        .borderRadius(10)
        .animation({ duration: 160, curve: Curve.EaseOut })
        .onClick(() => { this.doParse(); })
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(22)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 20, color: AppTheme.glassShadow(this.isDark), offsetY: 6 })
    .opacity(this.cardAppeared ? 1 : 0)
    .translate({ y: this.cardAppeared ? 0 : 12 })
    .animation({ duration: 320, curve: Curve.EaseOut })
  }

`);
s=section(s,'  @Builder\n  platformGrid() {','  /** 主标题：只显示网盘名称',`  @Builder
  platformGrid() {
    Column({ space: 12 }) {
      Row() {
        Text('支持的网盘')
          .fontSize(Type.cap)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text('点击平台登录')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
      }
      .width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(ResolveView.sortedPlatforms(), (p: SharePlatform) => {
          Row({ space: 4 }) {
            Image(platformLogo(p)).width(12).height(12).borderRadius(3)
            Text(this.chipName(p))
              .fontSize(Type.cap)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .justifyContent(FlexAlign.Center)
          .width(p === SharePlatform.ILANZOU ? '30%' : p === SharePlatform.FEIJIPAN ? '27%' : '23.5%')
          .height(29)
          .margin({ right: '1.5%', bottom: 6 })
          .backgroundColor(AppTheme.glassBg(this.isDark))
          .borderRadius(10)
          .border({
            width: 1,
            color: SettingsStore.get().getCookie(p).length > 0
              ? AppTheme.loginBorder(this.isDark) : AppTheme.glassBorder(this.isDark)
          })
          .onClick(() => {
            this.loginPlatform = p;
            this.showLogin = true;
          })
        }, (p: SharePlatform) => )
      }
      .width('100%')
      Column({ space: 4 }) {
        Text('视频与图集').fontSize(Type.cap).fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
        Text('抖音 · B 站 · 小红书 · 快手 · 微博 · AcFun · Pixiv')
          .fontSize(Type.cap).fontColor(AppTheme.textMuted(this.isDark))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .margin({ top: 8 })
  }

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }

  /** 视觉顺序对齐方案，保留注册平台的真实能力。 */
  private static sortedPlatforms(): SharePlatform[] {
    const order: SharePlatform[] = [SharePlatform.QUARK, SharePlatform.UC, SharePlatform.PAN123,
      SharePlatform.BAIDU, SharePlatform.XUNLEI, SharePlatform.PAN115, SharePlatform.C139,
      SharePlatform.GUANGYA, SharePlatform.LANZOU, SharePlatform.ALIYUN, SharePlatform.TIANYI,
      SharePlatform.CTFILE, SharePlatform.WEIYUN, SharePlatform.WOPAN, SharePlatform.PIKPAK,
      SharePlatform.WEBDAV, SharePlatform.GITHUB, SharePlatform.FEIJIPAN, SharePlatform.ILANZOU];
    const all: SharePlatform[] = PlatformRegistry.allPlatforms();
    return order.filter((p: SharePlatform) => all.indexOf(p) >= 0);
  }

  private chipName(p: SharePlatform): string {
    if (p === SharePlatform.C139) { return '移动云盘'; }
    if (p === SharePlatform.WEIYUN) { return '微云'; }
    if (p === SharePlatform.WOPAN) { return '联通沃盘'; }
    return platformDisplayName(p);
  }

`.replace('\u0001','`${p}_${this.accountVersion}`'));
return s;});
