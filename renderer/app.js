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
          body += '\n跳过原因：\n';
          for (const d of details) body += `  ${d.reason} —— ${d.count} 项\n`;
        }
        body += `\n磁盘可用：${r.freeGB} GB`;
        await alert('清理完成', body);

        items.value = items.value.filter(i => !ids.includes(i.id));
        picked.value = new Set();
        sel.value = null;
        await loadDrives();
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

    return {
      items, picked, sel, cur, drive, drives, busy, status, progressPct,
      freeBytes, usedPct,
      groups: grouped, allGroups, visibleItems, pickedSize, pickedPct, categories,
      curTitle, subtitle, selItem, dlg, toast, cleaning, cleanPct, cleanName, cleanDone, cleanTotal,
      fmt, riskText, riskClass,
      select, toggle, toggleGroup, resetPick, onDriveChange,
      doScan, doAnalyze, doClean, revealPath, openOne, loadDrives,
      maximized, winMinimize, winMaximize, winClose
    };
  }
}).mount('#app');
