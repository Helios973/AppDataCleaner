const {app,BrowserWindow}=require('electron');const fs=require('fs');const path=require('path');
const out=path.join(__dirname,'ui-validation');fs.mkdirSync(out,{recursive:true});
const errors=[];app.on('web-contents-created',(_,wc)=>{wc.on('console-message',(_,level,msg)=>{if(level>=3)errors.push(msg)});wc.on('preload-error',(_,p,e)=>errors.push(String(e)))});
require('./main.js');
app.whenReady().then(async()=>{try{await new Promise(r=>setTimeout(r,2500));const w=BrowserWindow.getAllWindows()[0];if(!w)throw Error('no window');
await w.webContents.executeJavaScript(`(()=>{const a=document.querySelector('#app')._vnode.component.proxy; a.items=[{id:'ui-fixture',name:'浏览器页面缓存',category:'software',risk:'safe',size:268435456,app:'浏览器',count:1,path:'UI test fixture',note:'界面测试数据，不触发清理'}];a.picked=new Set(['ui-fixture']);a.bigFiles=[{path:'C:\\\\UI-test\\\\example.zip',size:1073741824,type:'archive',ext:'.zip',mtime:'2026-11-28'}];a.bigFileStats={count:1,total:1073741824,byType:[{type:'archive',size:1073741824,count:1}],byExt:[{ext:'.zip',size:1073741824,count:1}]};a.dupGroups=[{hash:'fixture',size:1024,count:2,wasted:1024,files:[{path:'C:/UI-test/a.zip',mtime:'2026-11-28'},{path:'C:/UI-test/b.zip',mtime:'2026-11-28'}]}];a.expandedDup=['fixture'];})()`);
const results=[];for(const width of [1360,1040]){w.setSize(width,width===1040?680:860);await new Promise(r=>setTimeout(r,350));for(const view of ['clean','bigfile','dup','tree']){
await w.webContents.executeJavaScript(`document.querySelector('#app')._vnode.component.proxy.view=${JSON.stringify(view)}`);await new Promise(r=>setTimeout(r,160));
results.push(await w.webContents.executeJavaScript(`(()=>{const a=document.querySelector('#app')._vnode.component.proxy;const r=document.querySelector('.mid').getBoundingClientRect();return {view:a.view,width:innerWidth,heading:document.querySelector('h1').textContent,mainWidth:r.width,overflow:document.documentElement.scrollWidth>innerWidth,buttons:[...document.querySelectorAll('.win-btn')].map(b=>b.getBoundingClientRect().right<=innerWidth)}})()`));
fs.writeFileSync(path.join(out,`${view}-${width}.png`),(await w.webContents.capturePage()).toPNG());}}
fs.writeFileSync(path.join(out,'result.json'),JSON.stringify({errors,results},null,2));console.log(JSON.stringify({errors,results}));app.exit(errors.length?1:0);
}catch(e){fs.writeFileSync(path.join(out,'failure.txt'),String(e.stack));console.error(e);app.exit(1)}});

