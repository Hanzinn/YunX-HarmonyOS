// 使用本机 Edge 的调试协议验证独立 HTML，无需安装依赖。
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {spawn} from 'node:child_process';
import {fileURLToPath,pathToFileURL} from 'node:url';
const here=path.dirname(fileURLToPath(import.meta.url));
const port=29437;
const browser='C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const profile=path.join(os.tmpdir(),`yunx-ui-preview-${Date.now()}`);
const proc=spawn(browser,['--headless=new','--disable-gpu','--no-first-run','--no-default-browser-check',`--remote-debugging-port=${port}`,`--user-data-dir=${profile}`,'about:blank'],{stdio:'ignore'});
let ws;
const checks=[];
function assert(ok,message){if(!ok)throw new Error(message);checks.push(message);}
try{
 let target;
 for(let i=0;i<100;i++){try{const targets=await(await fetch(`http://127.0.0.1:${port}/json/list`)).json();target=targets.find(t=>t.type==='page');if(target)break;}catch{}await new Promise(r=>setTimeout(r,100));}
 if(!target)throw new Error('浏览器启动失败');
 ws=new WebSocket(target.webSocketDebuggerUrl);await new Promise((res,rej)=>{ws.onopen=res;ws.onerror=rej;});
 let seq=0;const pending=new Map(),errors=[];
 ws.onmessage=e=>{const msg=JSON.parse(e.data);if(msg.id){const p=pending.get(msg.id);pending.delete(msg.id);msg.error?p.reject(msg.error):p.resolve(msg.result);}else if(msg.method==='Runtime.exceptionThrown')errors.push(msg.params.exceptionDetails.text+': '+msg.params.exceptionDetails.exception?.description);};
 const send=(method,params={})=>new Promise((resolve,reject)=>{const id=++seq;pending.set(id,{resolve,reject});ws.send(JSON.stringify({id,method,params}));});
 const evaluate=async expression=>{const r=await send('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw new Error(r.exceptionDetails.exception?.description||r.exceptionDetails.text);return r.result.value;};
 await send('Page.enable');await send('Runtime.enable');
 const open=async(file,width=1440,height=2400)=>{await send('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:false});await send('Page.navigate',{url:pathToFileURL(path.join(here,file)).href});for(let i=0;i<60;i++){if(await evaluate("document.readyState==='complete' && !!window.__YUNX_PREVIEW__"))break;await new Promise(r=>setTimeout(r,80));}await evaluate('document.fonts.ready');};
 await open('index.html');
 assert(await evaluate("document.querySelectorAll('.phone').length===6"),'总览完整渲染 6 套方案');
 assert(await evaluate("[...document.images].every(x=>x.complete&&x.naturalWidth>0)"),'平台图标全部内嵌且可正常解码');
 assert(await evaluate("document.documentElement.scrollWidth<=innerWidth"),'桌面总览无水平溢出');
 assert(await evaluate("[...document.querySelectorAll('.phone')].every(p=>p.scrollWidth<=p.clientWidth)"),'六套手机容器无水平溢出');
 const allPages=await evaluate(`(()=>{const results=[];for(const page of ['parse','downloads','profile']){document.querySelector('[data-global-page="'+page+'"]').click();for(const p of document.querySelectorAll('.phone')){results.push({theme:p.dataset.theme,page,ok:!!p.querySelector('.'+(page==='parse'?'parse':page==='downloads'?'downloads':'profile')+'-page'),overflow:p.querySelector('.app-scroll').scrollWidth>p.querySelector('.app-scroll').clientWidth});}}document.querySelector('[data-global-page="parse"]').click();return results;})()`);
 assert(allPages.length===18&&allPages.every(x=>x.ok&&!x.overflow),'六套方案的解析、下载、我的共 18 个页面均正确切换且无水平溢出');
 const cancelled=await evaluate(`(async()=>{const p=document.querySelector('.phone[data-theme="cloud"]'),s=window.__YUNX_PREVIEW__.states.cloud;let input=p.querySelector('textarea');input.value='https://pan.quark.cn/s/first';input.dispatchEvent(new Event('input',{bubbles:true}));p.querySelector('[data-action="parse"]').click();input=p.querySelector('textarea');input.value='https://pan.quark.cn/s/changed';input.dispatchEvent(new Event('input',{bubbles:true}));await new Promise(r=>setTimeout(r,850));return !s.busy&&!s.result&&!s.overlay;})()`);
 assert(cancelled,'解析过程中修改链接可取消旧结果，避免过期弹窗');
 const interactions=await evaluate(`(async()=>{const api=window.__YUNX_PREVIEW__,out=[];for(const t of api.themes){const id=t.id,s=api.states[id],p=document.querySelector('.phone[data-theme="'+id+'"]');const click=sel=>{const e=p.querySelector(sel);if(!e)throw new Error(id+' missing '+sel);e.click();};const input=p.querySelector('textarea');input.value='https://pan.quark.cn/s/demo-yunx';input.dispatchEvent(new Event('input',{bubbles:true}));click('[data-action="parse"]');if(!s.busy)throw new Error(id+' no busy');await new Promise(r=>setTimeout(r,850));if(!s.result||s.overlay?.type!=='result')throw new Error(id+' result');click('[data-action="add"]');if(s.tasks.length!==6)throw new Error(id+' add');click('[data-action="close-sheet"]');click('[data-action="nav"][data-page="downloads"]');click('[data-action="toggle-all"]');if(s.tasks.some(t=>t.status==='running'))throw new Error(id+' pause');click('[data-action="toggle-all"]');if(!s.tasks.some(t=>t.status==='running'))throw new Error(id+' resume');click('[data-action="filter"][data-filter="failed"]');if(p.querySelectorAll('.task').length!==1)throw new Error(id+' filter');click('[data-action="delete"]');if(s.overlay?.type!=='delete')throw new Error(id+' confirm');click('[data-action="close-sheet"]');if(s.tasks.length!==6)throw new Error(id+' cancel deletes');click('[data-action="delete"]');click('[data-action="confirm-delete"]');if(s.tasks.length!==5)throw new Error(id+' delete');click('[data-action="nav"][data-page="profile"]');click('[data-action="accounts"]');click('[data-action="login-toggle"][data-key="quark"]');if(s.logged.includes('quark'))throw new Error(id+' logout');click('[data-action="login-toggle"][data-key="quark"]');if(!s.logged.includes('quark'))throw new Error(id+' login');click('[data-action="close-sheet"]');click('[data-action="nav"][data-page="parse"]');click('[data-action="history"]');click('[data-action="history-open"][data-kind="video"]');if(s.overlay?.type!=='result'||s.kind!=='video')throw new Error(id+' history');click('[data-action="close-sheet"]');click('[data-action="clear"]');if(s.result||s.input)throw new Error(id+' clear');out.push(id);}return out;})()`);
 assert(interactions.length===6,'六套方案均通过解析加载/结果/加入下载/暂停继续/筛选/删除确认取消/账号切换/历史直达/清空交互');
 await open('index.html');
 const shot=await send('Page.captureScreenshot',{format:'png',captureBeyondViewport:true});fs.writeFileSync(path.join(here,'overview.png'),Buffer.from(shot.data,'base64'));
 for(const [index,id] of ['cloud','mint','glass','cream','lilac','slate'].entries()){
 await open(`0${index+1}-${id}.html`,1440,1100);
 assert(await evaluate(`document.querySelectorAll('.phone').length===1&&window.__YUNX_PREVIEW__.selectedTheme==='${id}'`),`${id} 独立文件无需服务器即可打开`);
 }
 await open('02-mint.html',390,1050);
 assert(await evaluate('document.documentElement.scrollWidth<=innerWidth'),'390px 手机窗口无页面水平溢出');
 assert(await evaluate("document.querySelector('.phone').scrollWidth<=document.querySelector('.phone').clientWidth"),'390px 手机窗口原型内容无水平溢出');
 const mobile=await send('Page.captureScreenshot',{format:'png',captureBeyondViewport:true});fs.writeFileSync(path.join(here,'mobile-mint.png'),Buffer.from(mobile.data,'base64'));
 assert(errors.length===0,'浏览器运行无 JavaScript 异常');
 fs.writeFileSync(path.join(here,'verification.json'),JSON.stringify({status:'passed',checks,pages:allPages,browser:'Microsoft Edge headless',javascriptErrors:errors},null,2));
 console.log(JSON.stringify({status:'passed',checks},null,2));
 await send('Browser.close').catch(()=>{});
}finally{ws?.close();proc.kill();}
