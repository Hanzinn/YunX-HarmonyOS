// Copyright (C) 2026 CYQawa (AGPL-3.0)
// 将现有平台图标内嵌，生成可离线打开的界面提案。
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const here=path.dirname(fileURLToPath(import.meta.url));
const root=path.resolve(here,'../..');
const keys=['quark','uc','123pan','baidu','xunlei','pan115','c139','guangya','lanzou','aliyun','tianyi','ctfile','weiyun','wopan','pikpak','webdav','github','feijipan','ilanzou'];
const logos=Object.fromEntries(keys.map(key=>[key,'data:image/png;base64,'+fs.readFileSync(path.join(root,'entry/src/main/resources/base/media',`logo_${key}.png`)).toString('base64')]));
const template=fs.readFileSync(path.join(here,'preview.template.html'),'utf8');
const variants=[['index.html',null],['01-cloud.html','cloud'],['02-mint.html','mint'],['03-glass.html','glass'],['04-cream.html','cream'],['05-lilac.html','lilac'],['06-slate.html','slate']];
for(const [file,theme] of variants){const html=template.replace('__LOGO_DATA__',JSON.stringify(logos)).replace('__DEFAULT_THEME__',JSON.stringify(theme));fs.writeFileSync(path.join(here,file),html,'utf8');console.log(`${file}: ${Buffer.byteLength(html)} bytes`);}
