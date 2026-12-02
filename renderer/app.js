const { createApp, ref, computed, onMounted } = Vue;

/* ══════════ 分类定义 ══════════ */
const CAT_META = {
  all:      { name: '全部项目',    desc: '所有可清理项目',   icon: 'all' },
  system:   { name: '系统垃圾',    desc: '清理系统运行产生的垃圾', icon: 'system' },
  software: { name: '常用软件垃圾', desc: '清理软件缓存垃圾',  icon: 'software' },
  registry: { name: '注册表垃圾',  desc: '清理无效注册表垃圾', icon: 'registry' },
  shortcut: { name: '快捷方式',    desc: '清理用不到的快捷方式', icon: 'shortcut' },
  trace:    { name: '使用痕迹',    desc: '清理电脑使用痕迹',  icon: 'trace' },
  report:   { name: '仅报告',      desc: '仅报告，需手动确认', icon: 'report' }
};
const CAT_ORDER = ['system', 'software', 'registry', 'shortcut', 'trace', 'report'];

const ICONS = {
  all: '<svg viewBox="0 0 24 24"><rect x="4" y="4" width="6" height="6" rx="1"/><rect x="14" y="4" width="6" height="6" rx="1"/><rect x="4" y="14" width="6" height="6" rx="1"/><rect x="14" y="14" width="6" height="6" rx="1" fill="currentColor" stroke="none"/></svg>',
  system: '<svg viewBox="0 0 24 24"><path d="M3 6h18"/><path d="M8 6V4h8v2"/><path d="M6 6l1 15h10l1-15"/><path d="M10 10v7M14 10v7"/></svg>',
  software: '<svg viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18"/><circle cx="6.5" cy="6.5" r=".8" fill="currentColor" stroke="none"/><circle cx="9.2" cy="6.5" r=".8" fill="currentColor" stroke="none"/><circle cx="6.5" cy="13" r=".8" fill="currentColor" stroke="none"/><circle cx="10" cy="13" r=".8" fill="currentColor" stroke="none"/><circle cx="6.5" cy="16.5" r=".8" fill="currentColor" stroke="none"/><circle cx="10" cy="16.5" r=".8" fill="currentColor" stroke="none"/></svg>',
  registry: '<svg viewBox="0 0 24 24"><ellipse cx="12" cy="6" rx="8" ry="2.8"/><path d="M4 6v6c0 1.6 3.6 2.8 8 2.8s8-1.2 8-2.8V6"/><path d="M4 12v6c0 1.6 3.6 2.8 8 2.8s8-1.2 8-2.8v-6"/></svg>',
  shortcut: '<svg viewBox="0 0 24 24"><path d="M20 13v6a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h6"/><path d="M15 3h6v6"/><path d="M11 13L21 3"/></svg>',
  trace: '<svg viewBox="0 0 24 24"><path d="M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h6"/><path d="M14 3v5h5"/><circle cx="16" cy="16.5" r="4"/><path d="M16 14.5v2l1.4 1"/></svg>',
  report: '<svg viewBox="0 0 24 24"><path d="M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9z"/><path d="M14 3v6h6"/><path d="M8 13h6M8 17h4"/></svg>'
};

createApp({
  setup() {
    /* ── 状态 ── */
    const items   = ref([]);
    const picked  = ref(new Set());
    const sel     = ref(null);
    const cur     = ref('all');
    const drive   = ref('C:');
    const drives  = ref(['C:', 'D:', 'E:', 'F:']);
    const busy    = ref(false);
    const status  = ref('就绪');
    const progressPct = ref(0);
    const freeBytes = ref(0);
    const totalBytes = ref(1);

    const maximized  = ref(false);

    // ══════════ 视图切换 ══════════
    const view = ref('clean');           // clean | bigfile | dup

    // ══════════ 空间分析 ══════════
    function switchToTreemap() {
      view.value = 'tree';
    }

    async function doTreeScan() {
      if (treeBusy.value) return;
      treeBusy.value = true;
      treeRects.value = [];
      treeRoot.value = null;
      treeCrumbs.value = [];
      hoverRect.value = -1;
      treeStreamNodes.value = [];
      status.value = '正在分析目录树…';

      try {
        const rootPath = treeDrive.value.endsWith(':') ? treeDrive.value + '\\' : treeDrive.value;
        const r = await window.api.treeSize({
          path: rootPath,
          depth: 0,          // 0 = 不限深度
          minMB: 30,
          timeout: 600
        });
        if (r.error) throw new Error(r.error);
        if (!r.root) throw new Error('没有返回数据');

        treeRoot.value = r.root;
        treeCrumbs.value = [{ name: r.root.name || rootPath, path: rootPath, node: r.root }];
        renderTreemap(r.root);
        status.value = `分析完成，共 ${fmt(r.root.size)}`;
      } catch (e) {
        status.value = '分析失败';
        await alert('分析失败', e.message || String(e));
      } finally {
        treeBusy.value = false;
      }
    }

    function drillInto(r) {
      if (!r || !r.children || !r.children.length) return;
      treeCrumbs.value = [...treeCrumbs.value, { name: r.name, path: r.path, node: r }];
      renderTreemap(r);
      hoverRect.value = -1;
    }

    function gotoCrumb(i) {
      const c = treeCrumbs.value[i];
      if (!c) return;
      treeCrumbs.value = treeCrumbs.value.slice(0, i + 1);
      renderTreemap(c.node);
      hoverRect.value = -1;
    }

    // ══════════ 大文件 ══════════
    const bigFiles      = ref([]);
    const bigFileStats  = ref({ total: 0, count: 0, byType: [], byExt: [] });
    const bigFileMinMB  = ref(300);
    const bigFileDrives = ref('C:');
    const bigFileDepth  = ref(0);
    const bigFileBusy   = ref(false);
    const bigFileType   = ref('all');
    const bigFileExt    = ref('');
    const selBigFile    = ref(null);

    // ══════════ 重复文件 ══════════
    const dupGroups    = ref([]);
    const dupStats     = ref({ groupCount: 0, fileCount: 0, totalWasted: 0 });
    const dupMinMB     = ref(10);
    const dupDrives    = ref('C:');
    const dupDepth     = ref(0);
    const dupBusy      = ref(false);
    const expandedDup  = ref([]);
    const dupHideSystem = ref(true);   // 默认隐藏系统组件

    // ══════════ 空间分析（Treemap）══════════
    const treeRoot    = ref(null);
    const treeRects   = ref([]);
    const treeCrumbs  = ref([]);      // 面包屑栈 [{name, path, node}]
    const treeDrive   = ref('C:');
    const treeDepth   = ref(3);
    const treeBusy    = ref(false);
    const hoverRect   = ref(-1);
    const treeStreamNodes = ref([]);   // 流式收到的节点
    const treeW       = ref(1000);
    const treeH       = ref(600);
    const treeTip     = ref({ x: 0, y: 0 });

    const treeTotal = computed(() =>
      treeRoot.value ? treeRoot.value.size : 0);

    const tipX = computed(() => treeTip.value.x);
    const tipY = computed(() => treeTip.value.y);

    // ── Treemap 布局（binary split 递归二分）──
    const TREE_COLORS = [
      '#f59e0b', '#3b82f6', '#10b981', '#8b5cf6', '#ec4899',
      '#06b6d4', '#f97316', '#84cc16', '#6366f1', '#eab308',
      '#14b8a6', '#a855f7', '#ef4444', '#0ea5e9', '#22c55e'
    ];

    function layoutTreemap(items, x, y, w, h, out) {
      if (!items.length) return out;
      if (items.length === 1) {
        out.push({ ...items[0], x, y, w, h });
        return out;
      }

      const total = items.reduce((s, i) => s + (i.size || 0), 0);
      if (total <= 0) return out;

      // 找能让两边最接近的分割点
      let acc = 0, split = 1, best = Infinity;
      for (let i = 1; i < items.length; i++) {
        acc += items[i - 1].size || 0;
        const diff = Math.abs(acc - total / 2);
        if (diff < best) { best = diff; split = i; }
      }

      const left = items.slice(0, split);
      const right = items.slice(split);
      const leftSize = left.reduce((s, i) => s + (i.size || 0), 0);
      const ratio = total > 0 ? leftSize / total : 0.5;

      if (w >= h) {
        const lw = w * ratio;
        layoutTreemap(left, x, y, lw, h, out);
        layoutTreemap(right, x + lw, y, w - lw, h, out);
      } else {
        const lh = h * ratio;
        layoutTreemap(left, x, y, w, lh, out);
        layoutTreemap(right, x, y + lh, w, h - lh, out);
      }
      return out;
    }

    // 把节点渲染成矩形列表
    function renderTreemap(node) {
      if (!node || !node.children || !node.children.length) {
        treeRects.value = [];
        return;
      }
      const kids = [...node.children]
        .filter(c => c.size > 0)
        .sort((a, b) => b.size - a.size)
        .slice(0, 60);   // 最多 60 个矩形，避免太碎

      const rects = layoutTreemap(kids, 0, 0, treeW.value, treeH.value, []);
      // 上色
      rects.forEach((r, i) => {
        r.color = TREE_COLORS[i % TREE_COLORS.length];
      });
      treeRects.value = rects;
    }

    const TYPE_NAMES = {
      video: '视频', image: '镜像', archive: '压缩包', vm: '虚拟机',
      model: 'AI模型', installer: '安装包', dump: '转储', database: '数据库', other: '其他'
    };
    const typeName = (x) => TYPE_NAMES[x] || '其他';

    // 过滤掉系统组件
    const filteredDupGroups = computed(() =>
      dupHideSystem.value
        ? dupGroups.value.filter(g => !g.isSystem)
        : dupGroups.value);

    // 所有磁盘拼接（用于「全部」选项）
    const allDrives = computed(() => (drives.value || []).join(','));

    const filteredBigFiles = computed(() => {
      let list = bigFiles.value;
      if (bigFileType.value !== 'all') list = list.filter(f => f.type === bigFileType.value);
      if (bigFileExt.value) {
        list = list.filter(f => {
          const e = f.ext ? f.ext.toLowerCase() : '(无扩展名)';
          return e === bigFileExt.value;
        });
      }
      return list;
    });

    const cleaning   = ref(false);
    const cleanPct   = ref(0);
    const cleanName  = ref('');
    const cleanDone  = ref(0);
    const cleanTotal = ref(0);

    const dlg = ref({ show: false, title: '', body: '', okText: '确定', type: 'alert', resolve: () => {} });
    const toast = ref({ show: false, msg: '', type: '' });
    let toastTimer = null;

    /* ── 工具 ── */
    const fmt = (b) => {
      if (!b || b <= 0) return '0 B';
      const u = ['B', 'KB', 'MB', 'GB', 'TB'];
      let i = 0, v = b;
      while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
      return (i === 0 ? v.toFixed(0) : v.toFixed(v >= 100 ? 0 : v >= 10 ? 1 : 2)) + ' ' + u[i];
    };

    const showToast = (msg, type) => {
      toast.value = { show: true, msg, type };
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => { toast.value.show = false; }, 2600);
    };

    const ask = (title, body, okText = '确定') => new Promise(resolve => {
      dlg.value = {
        show: true, title, body, okText, type: 'confirm',
        resolve: (v) => { dlg.value.show = false; resolve(v); }
      };
    });

    const alert = (title, body) => new Promise(resolve => {
      dlg.value = {
        show: true, title, body, okText: '确定', type: 'alert',
        resolve: () => { dlg.value.show = false; resolve(true); }
      };
    });

    /* ── 计算 ── */
    // 全部有数据的分类（左栏导航用，永远不过滤）
    const allGroups = computed(() => {
      const map = {};
      for (const it of items.value) {
        const k = CAT_META[it.category] ? it.category : 'software';
        (map[k] = map[k] || []).push(it);
      }
      return CAT_ORDER.filter(k => map[k]).map(k => {
        const arr = map[k];
        return {
          key: k,
          name: CAT_META[k].name,
          items: arr,
          pickedCount: arr.filter(i => picked.value.has(i.id)).length
        };
      });
    });

    // 按当前分类筛选后的分组（中栏列表用）
    const grouped = computed(() =>
      cur.value === 'all'
        ? allGroups.value
        : allGroups.value.filter(g => g.key === cur.value));

    const visibleItems = computed(() =>
      cur.value === 'all' ? items.value : items.value.filter(i => i.category === cur.value));

    const pickedSize = computed(() =>
      items.value.filter(i => picked.value.has(i.id)).reduce((s, i) => s + i.size, 0));

    const totalSize = computed(() =>
      items.value.reduce((s, i) => s + i.size, 0));

    const pickedPct = computed(() =>
      totalSize.value > 0 ? (pickedSize.value / totalSize.value * 100) : 0);

    const usedPct = computed(() =>
      totalBytes.value > 0 ? ((totalBytes.value - freeBytes.value) / totalBytes.value * 100) : 0);

    const categories = computed(() => {
      const list = [{
        key: 'all',
        name: CAT_META.all.name,
        desc: CAT_META.all.desc,
        icon: ICONS.all,
        size: totalSize.value,
        pct: totalSize.value > 0 ? (pickedSize.value / totalSize.value * 100) : 0
      }];
      for (const g of allGroups.value) {
        const sz = g.items.reduce((s, i) => s + i.size, 0);
        const pk = g.items.filter(i => picked.value.has(i.id)).reduce((s, i) => s + i.size, 0);
        list.push({
          key: g.key,
          name: g.name,
          desc: CAT_META[g.key].desc,
          icon: ICONS[g.key],
          size: sz,
          pct: sz > 0 ? (pk / sz * 100) : 0
        });
      }
      return list;
    });

    const curTitle = computed(() =>
      cur.value === 'all' ? '扫描结果' : (CAT_META[cur.value]?.name || '扫描结果'));

    const subtitle = computed(() => {
      if (busy.value) return status.value;
      if (items.value.length) return `共 ${items.value.length} 项`;
      return '选择需要清理的项目';
    });

    const selItem = computed(() =>
      sel.value ? items.value.find(i => i.id === sel.value) : null);

    const riskText = (it) =>
      it.risk === 'safe' ? '安全' : it.risk === 'readonly' ? '只读' : '谨慎';
    const riskClass = (it) =>
      it.risk === 'safe' ? 'safe' : it.risk === 'readonly' ? 'readonly' : 'warn';

    /* ── 操作 ── */
    function select(it) { sel.value = it.id; }

    async function toggle(it) {
      if (it.risk === 'readonly' && !picked.value.has(it.id)) {
        const ok = await ask('高风险确认',
          `「${it.name}」是只读保护项。\n\n包含程序本体、聊天记录或用户文档，删除后无法恢复。\n\n确定要清理吗？`,
          '确定清理');
        if (!ok) return;
        it.risk = 'confirm';
      }
      const s = new Set(picked.value);
      s.has(it.id) ? s.delete(it.id) : s.add(it.id);
      picked.value = s;
    }

    function toggleGroup(g) {
      const allOn = g.items.every(i => picked.value.has(i.id));
      const s = new Set(picked.value);
      g.items.forEach(i => allOn ? s.delete(i.id) : s.add(i.id));
      picked.value = s;
    }

    function resetPick() {
      picked.value = new Set(items.value.filter(i => i.risk === 'safe').map(i => i.id));
    }

    async function onDriveChange() {
      items.value = [];
      picked.value = new Set();
      sel.value = null;
      cur.value = 'all';
      await loadDrives();
    }

    async function doScan() {
      if (busy.value) return;
      busy.value = true;
      progressPct.value = 2;
      status.value = '正在扫描…';
      items.value = [];
      picked.value = new Set();
      sel.value = null;

      try {
        const r = await window.api.scan(drive.value);
        if (r.error) throw new Error(r.error);
        items.value = r.items || [];
        resetPick();
        status.value = `扫描完成，共 ${items.value.length} 项`;
      } catch (e) {
        status.value = '扫描失败';
        await alert('扫描失败', e.message || String(e));
      } finally {
        busy.value = false;
        progressPct.value = 0;
      }
    }

    async function doAnalyze() {
      if (busy.value) return;
      busy.value = true;
      status.value = '正在分析 AppData…';
      progressPct.value = 2;

      try {
        const r = await window.api.analyze();
        if (r.error) throw new Error(r.error);

        const rows = (r.items || []).slice(0, 15)
          .map(i => `${(i.name || '').padEnd(20)} ${fmt(i.size)}`)
          .join('\n');

        await alert('AppData 目录占用',
          `合计 ${fmt(r.total)}，共 ${r.count} 个目录\n\n${rows}`);
        status.value = `分析完成，共 ${r.count} 个目录`;
      } catch (e) {
        status.value = '分析失败';
        await alert('分析失败', e.message || String(e));
      } finally {
        busy.value = false;
        progressPct.value = 0;
      }
    }

    async function doClean() {
      if (!picked.value.size || busy.value) return;
      const sum = pickedSize.value;
      const ok = await ask('确认清理',
        `将清理 ${picked.value.size} 项，预计释放 ${fmt(sum)}\n\n删除后无法恢复，确认？`,
        '开始清理');
      if (!ok) return;

      busy.value = true;
      cleaning.value = true;
      cleanPct.value = 0;
      cleanName.value = '';
      cleanTotal.value = picked.value.size;
      cleanDone.value = 0;
      status.value = '正在清理…';

      const ids = [...picked.value];
      try {
        const r = await window.api.clean(ids, drive.value);
        if (r.error) throw new Error(r.error);

        status.value = `清理完成，释放 ${fmt(r.freed)}`;

        // 组装带跳过原因的详情
        let body = `成功 ${r.ok} 项`;
        if (r.skip > 0) body += `，跳过 ${r.skip} 项`;
        body += `\n释放 ${fmt(r.freed)}\n`;

        const details = r.skipDetails || [];
        if (details.length) {
          body += '\n有些项目没能删掉，原因如下：\n\n';
          for (const d of details) {
            const name = d.rule || '部分项目';
            const tag = d.tag || '其他原因';
            const hint = d.hint || '';
            body += `  ${name}：${d.count} 个文件出现「${tag}」问题\n`;
            if (hint) body += `      → ${hint}\n`;
            const fl = d.files || [];
            if (fl.length) {
              body += `      例如：${fl.slice(0, 3).join('、')}\n`;
            }
            body += '\n';
          }
        }
        body += `\n磁盘可用：${r.freeGB} GB`;
        await alert('清理完成', body);

        // ══════════ 重置为初始状态（未扫描）══════════
        items.value = [];
        picked.value = new Set();
        sel.value = null;
        cur.value = 'all';
        progressPct.value = 0;

        // 其他视图的结果也清空
        bigFiles.value = [];
        bigFileStats.value = { total: 0, count: 0, byType: [], byExt: [] };
        selBigFile.value = null;
        bigFileType.value = 'all';
        bigFileExt.value = '';

        dupGroups.value = [];
        dupStats.value = { groupCount: 0, fileCount: 0, totalWasted: 0 };
        expandedDup.value = [];

        // 回到清理视图
        view.value = 'clean';

        await loadDrives();
        status.value = '就绪';
      } catch (e) {
        cleaning.value = false;
        status.value = '清理失败';
        await alert('清理失败', e.message || String(e));
      } finally {
        busy.value = false;
        cleaning.value = false;
      }
    }

    // ── 窗口控制 ──
    const winMinimize = () => window.api.winMinimize();
    const winMaximize = () => window.api.winMaximize();
    const winClose = () => window.api.winClose();

    // ══════════ 大文件 ══════════
    function switchToBigFile() {
      view.value = 'bigfile';
    }

    async function doBigFileScan() {
      if (bigFileBusy.value) return;
      bigFileBusy.value = true;
      bigFiles.value = [];
      bigFileStats.value = { total: 0, count: 0, byType: [], byExt: [] };
      selBigFile.value = null;
      status.value = '正在扫描大文件…';

      try {
        const r = await window.api.bigFiles({
          minMB: bigFileMinMB.value,
          drives: bigFileDrives.value,
          timeout: 300,
          maxDepth: bigFileDepth.value
        });
        if (r.error) throw new Error(r.error);

        bigFiles.value = r.items || [];
        bigFileStats.value = {
          total: r.total || 0,
          count: r.count || 0,
          byType: r.byType || [],
          byExt: r.byExt || []
        };
        status.value = `找到 ${r.count} 个大文件，合计 ${fmt(r.total)}`;
      } catch (e) {
        status.value = '扫描失败';
        await alert('扫描失败', e.message || String(e));
      } finally {
        bigFileBusy.value = false;
      }
    }

    function openBigFile(f) {
      if (f && f.path) window.api.revealPath(f.path);
    }

    // ══════════ 重复文件 ══════════
    function switchToDuplicates() {
      view.value = 'dup';
    }

    async function doDupScan() {
      if (dupBusy.value) return;
      dupBusy.value = true;
      dupGroups.value = [];
      dupStats.value = { groupCount: 0, fileCount: 0, totalWasted: 0 };
      expandedDup.value = [];
      status.value = '正在检测重复文件…';

      try {
        const r = await window.api.duplicates({
          minMB: dupMinMB.value,
          drives: dupDrives.value,
          timeout: 300,
          maxDepth: dupDepth.value
        });
        if (r.error) throw new Error(r.error);

        dupGroups.value = r.groups || [];
        dupStats.value = {
          groupCount: r.groupCount || 0,
          fileCount: r.fileCount || 0,
          totalWasted: r.totalWasted || 0,
          sysCount: r.sysCount || 0,
          sysWasted: r.sysWasted || 0,
          usrCount: r.usrCount || 0,
          usrWasted: r.usrWasted || 0
        };
        status.value = `找到 ${r.groupCount} 组重复，可回收 ${fmt(r.totalWasted)}`;
      } catch (e) {
        status.value = '检测失败';
        await alert('检测失败', e.message || String(e));
      } finally {
        dupBusy.value = false;
      }
    }

    function toggleDup(hash) {
      const i = expandedDup.value.indexOf(hash);
      const arr = [...expandedDup.value];
      if (i >= 0) arr.splice(i, 1);
      else arr.push(hash);
      expandedDup.value = arr;
    }

    function revealPath() {
      const it = selItem.value;
      if (!it) return;
      const p = it.fullPath || it.path;
      if (!p) { showToast('没有可用路径', 'err'); return; }
      window.api.revealPath(p);
    }

    // 打开指定路径（右栏列表里点某一条）
    function openOne(p) {
      if (!p) return;
      window.api.revealPath(p);
    }

    /* ── 初始化 ── */
    async function loadDrives() {
      try {
        const list = await window.api.drives();
        if (!list || !list.length) return;
        drives.value = list.map(d => d.name);
        if (!drives.value.includes(drive.value)) drive.value = drives.value[0];
        const cur = list.find(d => d.name === drive.value) || list[0];
        totalBytes.value = cur.total || 1;
        freeBytes.value = cur.free || 0;
      } catch (e) { }
    }

    onMounted(async () => {
      // ── 空间分析流式：扫完一个顶层目录就立刻画 ──
      try {
        window.api.onTreeNode((node) => {
          if (!node || !node.name) return;
          treeStreamNodes.value = [...treeStreamNodes.value, node];
          // 实时重绘（左上角显示已扫到的部分）
          if (!treeRoot.value) {
            treeRoot.value = {
              name: treeDrive.value,
              path: treeDrive.value,
              size: treeStreamNodes.value.reduce((s, n) => s + (n.size || 0), 0),
              children: treeStreamNodes.value.slice()
            };
            renderTreemap(treeRoot.value);
          } else {
            treeRoot.value = {
              ...treeRoot.value,
              size: treeStreamNodes.value.reduce((s, n) => s + (n.size || 0), 0),
              children: treeStreamNodes.value.slice()
            };
            renderTreemap(treeRoot.value);
          }
          status.value = `已扫描 ${treeStreamNodes.value.length} 个目录，${fmt(treeRoot.value.size)}`;
        });

        window.api.onTreeDone((result) => {
          if (result && result.root) {
            treeRoot.value = result.root;
            treeCrumbs.value = [{ name: result.root.name, path: result.path, node: result.root }];
            renderTreemap(result.root);
            status.value = `分析完成，共 ${fmt(result.root.size)}`;
          }
        });
      } catch (e) {}

      window.api.onProgress(({ name, pct }) => {
        if (cleaning.value) {
          cleanName.value = name;
          cleanPct.value = Math.max(2, Math.min(99, pct));
          cleanDone.value = Math.min(cleanTotal.value, Math.round(cleanTotal.value * pct / 100));
          status.value = `清理中：${name}`;
        } else {
          status.value = `扫描中：${name}`;
          progressPct.value = Math.max(2, Math.min(98, pct));
        }
      });
      await loadDrives();
    });

    // 工作区概览只汇总实际数据，不将重复大小等同于可释放空间。
    const anyBusy = computed(() => busy.value || bigFileBusy.value || dupBusy.value || treeBusy.value);
    const uiMeta = computed(() => ({
      clean: { code: '01', title: '磁盘清理', description: '检查缓存与临时文件，逐项确认需要释放的空间。' },
      bigfile: { code: '02', title: '大文件检索', description: '按大小、类型和扩展名定位磁盘中的大型文件。' },
      dup: { code: '03', title: '重复文件检测', description: '通过内容比对查找重复副本，保留每一份文件的上下文。' },
      tree: { code: '04', title: '空间分析', description: '用矩形面积观察目录占比，逐层定位空间去向。' }
    }[view.value]));
    const uiMetrics = computed(() => {
      const base = { label: '磁盘可用空间', value: fmt(freeBytes.value), note: drive.value + ' / AVAILABLE' };
      if (view.value === 'bigfile') return [base,
        {label:'匹配文件',value:String(bigFiles.value.length),note:'FILES / 当前扫描'},
        {label:'文件合计',value:fmt(bigFileStats.value.total),note:'LOGICAL SIZE / 逻辑大小'},
        {label:'筛选结果',value:String(filteredBigFiles.value.length),note:'FILTER / 当前可见'}];
      if (view.value === 'dup') return [base,
        {label:'重复分组',value:String(dupGroups.value.length),note:'GROUPS / 内容比对'},
        {label:'重复逻辑大小',value:fmt(dupStats.value.totalWasted),note:'待确认 / 非可回收保证'},
        {label:'当前可见组',value:String(filteredDupGroups.value.length),note:'FILTER / 组件保护'}];
      if (view.value === 'tree') return [base,
        {label:'已统计大小',value:fmt(treeTotal.value),note:treeBusy.value?'STREAM / 扫描中':'TREE / 当前结果'},
        {label:'可见目录',value:String(treeRects.value.length),note:'MAP / 当前层级'},
        {label:'导航层级',value:String(treeCrumbs.value.length),note:'PATH / 目录下钻'}];
      return [base,
        {label:'已发现项目',value:String(items.value.length),note:'ITEMS / 含仅报告'},
        {label:'已选择大小',value:fmt(pickedSize.value),note:'SELECTED / 待确认清理'},
        {label:'已选择项目',value:String(picked.value.size),note:'QUEUE / 清理队列'}];
    });

    return {
      anyBusy, uiMeta, uiMetrics,
      items, picked, sel, cur, drive, drives, busy, status, progressPct,
      freeBytes, usedPct,
      groups: grouped, allGroups, visibleItems, pickedSize, pickedPct, categories,
      curTitle, subtitle, selItem, dlg, toast, cleaning, cleanPct, cleanName, cleanDone, cleanTotal,
      fmt, riskText, riskClass,
      select, toggle, toggleGroup, resetPick, onDriveChange,
      doScan, doAnalyze, doClean, revealPath, openOne, loadDrives,

      // 视图
      view,
      switchToBigFile, switchToDuplicates,

      // 大文件
      bigFiles, bigFileStats, bigFileMinMB, bigFileDrives, bigFileDepth, bigFileBusy, allDrives,
      bigFileType, bigFileExt, selBigFile, filteredBigFiles, typeName,
      doBigFileScan, openBigFile,

      // 空间分析
      switchToTreemap,
      treeRoot, treeRects, treeCrumbs, treeDrive, treeBusy, treeStreamNodes,
      hoverRect, treeW, treeH, treeTotal, tipX, tipY,
      doTreeScan, drillInto, gotoCrumb,

      // 重复文件
      dupGroups, dupStats, dupMinMB, dupDrives, dupDepth, dupBusy, expandedDup, dupHideSystem, filteredDupGroups,
      doDupScan, toggleDup,
      maximized, winMinimize, winMaximize, winClose
    };
  }
}).mount('#app');
