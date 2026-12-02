const fs=require('fs'); const p='renderer/index.html'; let h=fs.readFileSync(p,'utf8');
function once(a,b){if(!h.includes(a))throw Error('找不到锚点 '+a.slice(0,60));h=h.replace(a,b)}
const start=h.indexOf('    <!-- 视图切换 -->');const end=h.indexOf('    <div class="top-right">',start);let tabs=h.slice(start,end);h=h.slice(0,start)+h.slice(end);
let n=0;tabs=tabs.replace(/(<button class="view-tab"[^>]*>)/g,m=>m+'<span class="tab-index">0'+(++n)+'</span>');
once('  </header>','  </header>\n  <nav class="module-bar" aria-label="功能模块">'+tabs+'<span class="module-meta">WORKSPACE / LOCAL</span></nav>');
once('<div class="logo">\n      <svg viewBox="0 0 24 24"><path d="M3 6h18M8 6V4h8v2M6 6l1 14h10l1-14"/><path d="M10 11v5M14 11v5"/></svg>\n    </div>','<div class="logo" aria-hidden="true">&gt;_</div>');
once('磁盘清理<span>DISK CLEANER</span>','磁盘清理<span>DISK / WORKSPACE</span>');
once('  <!-- 三栏 -->',`  <section class="workspace-heading">
    <div><div class="eyebrow">{{ uiMeta.code }} / STORAGE WORKSPACE</div><h1>{{ uiMeta.title }}</h1><p>{{ uiMeta.description }}</p></div>
    <span class="heading-tag">{{ anyBusy ? 'RUNNING' : 'READY' }} / {{ drive }}</span>
  </section>
  <section class="workspace-summary" aria-label="当前模块概览">
    <article class="metric" v-for="metric in uiMetrics" :key="metric.label"><label>{{ metric.label }}</label><strong>{{ metric.value }}</strong><small>{{ metric.note }}</small></article>
  </section>
  <!-- 三栏 -->`);
h=h.replace('class="prog" :class="{ on: busy }"','class="prog" :class="{ on: anyBusy }"');
h=h.replace('class="nav-label">分类','class="nav-label">EXPLORER / 分类');
h=h.replace(/class="detail-label">/g,'class="detail-label">INSPECT / ');
h=h.replace('<div class="cb" :class="{ on: picked.has(it.id) }" @click.stop="toggle(it)"></div>','<button class="cb" :class="{ on: picked.has(it.id) }" :aria-label="\'选择 \' + it.name" :aria-pressed="picked.has(it.id)" @click.stop="toggle(it)"></button>');
h=h.replace("{{ picked.has(it.id) ? `共 ${fmt(it.size)}，已选中 ${fmt(it.size)}` : `共 ${fmt(it.size)}` }}","{{ fmt(it.size) }}");
h=h.replace('class="bigfile-row">','class="bigfile-row" :class="{sel: selBigFile && selBigFile.path === f.path}" @click="selBigFile = f" tabindex="0" @keydown.enter="selBigFile = f">');
h=h.replace('3 层（最快）','3 层').replace('6 层（快 2 倍）','6 层');
h=h.replaceAll('浪费 {{','重复大小 {{').replaceAll('可回收 {{','重复大小 {{').replace('可删 {{ dupStats.usrCount }}','待确认 {{ dupStats.usrCount }}');
h=h.replace('当前版本只报告不删除。确认后请手动保留一份，删除其余。','内容相同不代表可以删除。系统组件和应用依赖可能需要各自保留；此处仅展示重复结果。');
h=h.replace('选择磁盘和深度，点击「开始分析」','选择磁盘，完整扫描目录并逐步显示结果');
h=h.replace('还没有扫描','等待扫描任务').replace('点击右上角「扫描」分析当前磁盘','选择目标磁盘，启动只读扫描。确认清理前不会删除文件。');
once('  <!-- 弹窗 -->',`  <div class="system-status" role="status"><i></i><span class="status-message">{{ status }}</span><span>LOCAL FILES</span><span>/</span><span>IPC CONNECTED</span></div>
  <!-- 弹窗 -->`);
fs.writeFileSync(p,h);
