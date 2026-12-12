/*
 * YunX (云析) 鸿蒙版 - HTML 同源线性图标资源生成器
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 在仓库根目录运行：node docs/ui-concepts/generate-icons.mjs
 * 只读校验：node docs/ui-concepts/generate-icons.mjs --check
 * 图形从 preview.template.html 的 icons 对象逐字提取，不执行模板代码。
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const mediaDir = path.join(root, 'entry/src/main/resources/base/media');
const componentPath = path.join(root, 'entry/src/main/ets/common/LineIcon.ets');
const template = fs.readFileSync(path.join(here, 'preview.template.html'), 'utf8');
const objectMatch = template.match(/const icons=(\{[^\r\n]+\});\r?\nconst svg=/);
if (!objectMatch) {
  throw new Error('没有找到 preview.template.html 的单行 icons 对象；请核对模板格式。');
}
const templateIcons = new Map();
for (const match of objectMatch[1].matchAll(/([a-z][a-z0-9_]*):'([^']*)'/g)) {
  if (templateIcons.has(match[1])) {
    throw new Error(`HTML 图标名称重复：${match[1]}`);
  }
  templateIcons.set(match[1], match[2]);
}

// 排除 signal / wifi / battery：原生状态栏继续由系统绘制。
const htmlNames = [
  'cloud', 'link', 'download', 'person', 'history', 'folder', 'arrow', 'paste',
  'search', 'close', 'shield', 'video', 'file', 'archive', 'image', 'pause',
  'play', 'trash', 'check', 'gear', 'info', 'spark', 'leaf', 'lock', 'external',
  'spinner', 'back'
];
const supplementalIcons = new Map([
  ['copy', '<rect x="8" y="8" width="12" height="13" rx="2"/><path d="M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/>'],
  ['edit', '<path d="m16 3 5 5-12 12-6 1 1-6L16 3Zm-2 2 5 5M4 15l5 5"/>'],
  ['folder_add', '<path d="M3 7V5h6l2 3h10v12H3V7Z"/><path d="M12 11v6m-3-3h6"/>'],
  ['waveform', '<path d="M3 10v4m4-8v12m5-16v20m5-16v12m4-8v4"/>'],
  ['grid', '<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>'],
  ['question', '<circle cx="12" cy="12" r="9"/><path d="M9.1 9a3 3 0 0 1 5.8 1c0 2-2.9 2-2.9 4m0 3v.1"/>'],
  ['refresh', '<path d="M20 10a8 8 0 1 0-1.6 7M20 3v7h-7"/>'],
  ['star', '<path d="m12 3 2.8 5.7 6.3.9-4.5 4.4 1.1 6.2-5.7-3-5.7 3 1.1-6.2-4.5-4.4 6.3-.9L12 3Z"/>']
]);
const icons = new Map(htmlNames.map(name => {
  const body = templateIcons.get(name);
  if (!body) {
    throw new Error(`HTML 缺少指定图标：${name}`);
  }
  return [name, body];
}));
for (const [name, body] of supplementalIcons) {
  icons.set(name, body);
}

// 颜色写入 SVG 描边本身，避免 Image.fillColor 只影响填充而不能改变 stroke。
const tones = new Map([
  ['brand', ['#3A80B5', '#83C4ED']],
  ['muted', ['#839BAB', '#9AAEBF']],
  ['amber', ['#C79C59', '#D9B374']],
  ['green', ['#5B9C86', '#85C1A6']],
  ['purple', ['#9673C2', '#B59DD9']],
  ['danger', ['#BD7068', '#DB9990']]
]);
const variants = [];
for (const [tone, colors] of tones) {
  variants.push({ palette: `${tone}_light`, color: colors[0] });
  variants.push({ palette: `${tone}_dark`, color: colors[1] });
}
variants.push({ palette: 'white', color: '#FFFFFF' });

const outputs = new Map();
for (const [name, body] of icons) {
  // 现有非状态栏图标没有填充覆盖；如果模板以后加入实心图形，显式阻止静默偏离线性规范。
  if (/\b(?:fill|stroke)=/.test(body)) {
    throw new Error(`图标 ${name} 包含局部 fill/stroke，需先人工确认线性规范。`);
  }
  for (const { palette, color } of variants) {
    const svg = `<!-- YunX (云析) 鸿蒙版 - 线性图标 ${name}\nCopyright (C) 2026 CYQawa (AGPL-3.0)\n由 docs/ui-concepts/generate-icons.mjs 生成，请修改生成器或 HTML 图形来源。 -->\n<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${body}</svg>\n`;
    outputs.set(path.join(mediaDir, `ui_${name}_${palette}.svg`), svg);
  }
}

const ref = (name, palette) => `$r('app.media.ui_${name}_${palette}')`;
const toneMethod = tone => `${tone}Source`;
const branch = (name, tone) => tone === 'white'
  ? `return ${ref(name, 'white')};`
  : `return isDark ? ${ref(name, `${tone}_dark`)} : ${ref(name, `${tone}_light`)};`;
const methods = [...tones.keys(), 'white'].map(tone => {
  const parameters = tone === 'white' ? 'name: string' : 'name: string, isDark: boolean';
  return `  private static ${toneMethod(tone)}(${parameters}): Resource {\n    switch (name) {\n${[...icons.keys()].map(name => `      case '${name}':\n        ${branch(name, tone)}`).join('\n')}\n      default:\n        ${branch('link', tone)}\n    }\n  }`;
}).join('\n\n');
const component = `/*
 * YunX (云析) 鸿蒙版 - 与 HTML 原型同源的线性图标
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 *
 * 由 docs/ui-concepts/generate-icons.mjs 生成。
 * 图形：27 个原型图标 + 8 个文件/二级页辅助图标。
 * 色调：brand / muted / white / amber / green / purple / danger；自动跟随深浅色。
 * 描边颜色固化到 SVG，不使用 Image.fillColor，保证线条与原型一致。
 * 使用：LineIcon({ name: 'download', iconSize: 20, tone: 'brand' })
 */

/** 所有资源必须用字面量 $r 声明，确保 ArkTS 编译时可以完整收集。 */
class LineIconSource {
  static source(name: string, tone: string, isDark: boolean): Resource {
    switch (tone) {
${[...tones.keys()].filter(tone => tone !== 'muted').map(tone => `      case '${tone}':\n        return LineIconSource.${toneMethod(tone)}(name, isDark);`).join('\n')}
      case 'white':
        return LineIconSource.whiteSource(name);
      default:
        return LineIconSource.mutedSource(name, isDark);
    }
  }

${methods}
}

@Component
export struct LineIcon {
  @Prop name: string = 'link';
  @Prop iconSize: number = 20;
  @Prop tone: string = 'muted';
  @StorageProp('isDarkMode') isDark: boolean = false;

  private source(): Resource {
    return LineIconSource.source(this.name, this.tone, this.isDark);
  }

  build() {
    Image(this.source())
      .width(this.iconSize)
      .height(this.iconSize)
      .hitTestBehavior(HitTestMode.None)
  }
}
`;
outputs.set(componentPath, component);

// 与 HTML .glass 一致：右上冰蓝光与左侧中段淡紫光，避免原生线性渐变方向偏移。
for (const isDark of [false, true]) {
  const theme = isDark ? 'dark' : 'light';
  const background = isDark ? '#101923' : '#F3F9FC';
  const topColor = isDark ? '#234354' : '#BCE4F7';
  const topOpacity = isDark ? '0.6' : '0.4';
  const middleColor = isDark ? '#243353' : '#D2DEF9';
  const middleOpacity = isDark ? '0.4' : '0.46';
  const backgroundSvg = `<!-- YunX (云析) 鸿蒙版 - 冰蓝玻璃环境背景\nCopyright (C) 2026 CYQawa (AGPL-3.0)\n由 docs/ui-concepts/generate-icons.mjs 生成。 -->\n<svg xmlns="http://www.w3.org/2000/svg" width="440" height="900" viewBox="0 0 440 900" preserveAspectRatio="none">\n  <defs>\n    <radialGradient id="top" gradientUnits="userSpaceOnUse" cx="440" cy="45" r="570" gradientTransform="translate(440 45) scale(0.77 1) translate(-440 -45)">\n      <stop offset="0" stop-color="${topColor}" stop-opacity="${topOpacity}"/>\n      <stop offset="1" stop-color="${topColor}" stop-opacity="0"/>\n    </radialGradient>\n    <radialGradient id="middle" gradientUnits="userSpaceOnUse" cx="0" cy="576" r="530" gradientTransform="translate(0 576) scale(0.83 1) translate(0 -576)">\n      <stop offset="0" stop-color="${middleColor}" stop-opacity="${middleOpacity}"/>\n      <stop offset="1" stop-color="${middleColor}" stop-opacity="0"/>\n    </radialGradient>\n  </defs>\n  <rect width="440" height="900" fill="${background}"/>\n  <rect width="440" height="900" fill="url(#middle)"/>\n  <rect width="440" height="900" fill="url(#top)"/>\n</svg>\n`;
  outputs.set(path.join(mediaDir, `ui_glass_background_${theme}.svg`), backgroundSvg);
}

const checkOnly = process.argv.includes('--check');
for (const [target, content] of outputs) {
  if (checkOnly) {
    if (!fs.existsSync(target) || fs.readFileSync(target, 'utf8') !== content) {
      throw new Error(`生成结果不一致：${path.relative(root, target)}`);
    }
  } else {
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, content, 'utf8');
  }
}
const references = new Set([...component.matchAll(/\$r\('app\.media\.(ui_[a-z_]+)'\)/g)].map(match => match[1]));
if (references.size !== icons.size * variants.length) {
  throw new Error('资源静态映射数量与生成 SVG 不一致。');
}
for (const resource of references) {
  if (!outputs.has(path.join(mediaDir, `${resource}.svg`))) {
    throw new Error(`存在未生成的资源引用：${resource}`);
  }
}
process.stdout.write(`${checkOnly ? '校验通过' : '已生成'}：${htmlNames.length} 个 HTML 原始图形 + ${supplementalIcons.size} 个补充图形，${variants.length} 种配色，共 ${references.size} 个图标 SVG、2 张玻璃背景和 LineIcon.ets。\n`);
