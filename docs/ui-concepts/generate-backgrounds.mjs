/*
 * YunX (云析) 鸿蒙版 - 从 HTML 样式生成共享环境背景
 * Copyright (C) 2026 CYQawa (AGPL-3.0)
 * 运行：node docs/ui-concepts/generate-backgrounds.mjs
 * 由浏览器按原型 CSS 绘制，避免手写 SVG 椭圆半径与 CSS 百分比停止点产生偏差。
 */
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const template = fs.readFileSync(path.join(here, 'preview.template.html'), 'utf8');
const match = template.match(/\.glass\{[^}]*background:([^}]+)\}/);
if (!match) throw new Error('没有找到冰蓝原型的环境背景样式。');
const backgrounds = {
  light: match[1],
  dark: 'radial-gradient(ellipse at 100% 5%,#23435499,transparent 48%),radial-gradient(ellipse at 0% 64%,#24335366,transparent 55%),#101923'
};
const browser = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const port = 29439;
const profile = path.join(os.tmpdir(), `yunx-glass-background-${Date.now()}`);
const proc = spawn(browser, ['--headless=new', '--disable-gpu', '--no-first-run', '--no-default-browser-check', `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore' });
let ws;
try {
  let target;
  for (let i = 0; i < 100; i++) {
    try { target = (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).find(x => x.type === 'page'); } catch {}
    if (target) break;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  if (!target) throw new Error('背景生成浏览器启动失败。');
  ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = reject; });
  let seq = 0;
  const pending = new Map();
  ws.onmessage = e => {
    const message = JSON.parse(e.data);
    if (!message.id) return;
    const p = pending.get(message.id);
    pending.delete(message.id);
    message.error ? p.reject(message.error) : p.resolve(message.result);
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++seq;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
  await send('Page.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 440, height: 900, deviceScaleFactor: 2, mobile: false });
  for (const [theme, css] of Object.entries(backgrounds)) {
    const html = `<html><head><style>html,body{margin:0;width:100%;height:100%;overflow:hidden}body{background:${css}}</style></head><body></body></html>`;
    const frame = await send('Page.getFrameTree');
    await send('Page.setDocumentContent', { frameId: frame.frameTree.frame.id, html });
    await send('Runtime.evaluate', { expression: 'new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))', awaitPromise: true });
    const result = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
    fs.writeFileSync(path.join(root, `entry/src/main/resources/base/media/ui_glass_canvas_${theme}.png`), Buffer.from(result.data, 'base64'));
    process.stdout.write(`已生成 ${theme}：880×1800，共享 CSS 环境背景。\n`);
  }
  await send('Browser.close').catch(() => {});
} finally {
  ws?.close();
  proc.kill();
}
