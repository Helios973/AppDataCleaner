const { app, BrowserWindow, ipcMain, shell, nativeTheme } = require('electron');
const path = require('path');
const fs = require('fs');
const { spawn } = require('child_process');

// ── 应用标识（必须最先设置）──
// 任务栏分组、通知、注册表项名都依赖它，且必须在创建窗口前生效
app.setName('磁盘清理');

const AUMID = 'com.yg.appdatacleaner';

// 任务栏显示名来自 AUMID 在注册表里的 DisplayName，必须注册才有
function registerAumid() {
  if (process.platform !== 'win32') return;
  try {
    const { execFileSync } = require('child_process');
    const key = 'HKCU\\SOFTWARE\\Classes\\AppUserModelId\\' + AUMID;
    const exe = process.execPath;

    // reg.exe 是 Windows 内置命令，比拼 PowerShell 字符串可靠
    execFileSync('reg', [
      'add', key,
      '/v', 'DisplayName', '/t', 'REG_SZ', '/d', '磁盘清理', '/f'
    ], { stdio: 'ignore', timeout: 4000, windowsHide: true });

    execFileSync('reg', [
      'add', key,
      '/v', 'IconUri', '/t', 'REG_SZ', '/d', exe, '/f'
    ], { stdio: 'ignore', timeout: 4000, windowsHide: true });
  } catch (e) {
    // 注册失败不影响主流程
  }
}

if (process.platform === 'win32') {
  try { app.setAppUserModelId(AUMID); } catch (e) {}
  registerAumid();
}

const WORKER_SRC = path.join(__dirname, 'workers');
const WORKER_DIR = path.join(app.getPath('userData'), 'workers');

let win = null;

// 把 PowerShell 脚本从安装目录复制到可写目录
function ensureWorkers() {
  try {
    if (!fs.existsSync(WORKER_DIR)) fs.mkdirSync(WORKER_DIR, { recursive: true });
    for (const f of fs.readdirSync(WORKER_SRC)) {
      const src = path.join(WORKER_SRC, f);
      const dst = path.join(WORKER_DIR, f);
      if (fs.statSync(src).isFile()) fs.copyFileSync(src, dst);
    }
  } catch (e) {
    console.error('ensureWorkers failed:', e);
  }
}

function createWindow() {
  win = new BrowserWindow({
    width: 1360,
    height: 860,
    minWidth: 1040,
    minHeight: 680,
    frame: false,                  // 去掉系统标题栏
    backgroundColor: '#0b0d12',
    show: false,
    autoHideMenuBar: true,
    icon: path.join(__dirname, 'app.ico'),
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false
    }
  });

  // 关键：把 AUMID 挂到窗口上，任务栏右键菜单标题读的是 relaunchDisplayName
  if (process.platform === 'win32') {
    try {
      win.setAppDetails({
        appId: AUMID,
        relaunchCommand: process.execPath,
        relaunchDisplayName: '磁盘清理'
      });
    } catch (e) {}
  }


  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  win.once('ready-to-show', () => win.show());

  // 外链走系统浏览器
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith('http')) shell.openExternal(url);
    return { action: 'deny' };
  });

  win.on('closed', () => { win = null; });
}

// ── 调 PowerShell worker ────────────────────────────────
function runWorker(script, args, withProgress) {
  return new Promise((resolve, reject) => {
    const file = path.join(WORKER_DIR, script);
    if (!fs.existsSync(file)) {
      return reject(new Error('脚本缺失：' + script));
    }

    const ps = spawn('powershell.exe', [
      '-NoProfile', '-ExecutionPolicy', 'Bypass',
      '-File', file, ...args
    ], { windowsHide: true, cwd: WORKER_DIR });

    let out = '';
    let buf = '';

    ps.stdout.on('data', d => { out += d.toString('utf8'); });

    ps.stderr.on('data', d => {
      buf += d.toString('utf8');
      const lines = buf.split('\n');
      buf = lines.pop();
      for (const line of lines) {
        // 进度事件
        const m = line.match(/PROGRESS\|([^|]+)\|(\d+)/);
        if (m && withProgress) {
          const wins = BrowserWindow.getAllWindows();
          for (const w of wins) {
            if (!w.isDestroyed()) w.webContents.send('progress', { name: m[1], pct: parseInt(m[2], 10) });
          }
        }

        // 流式节点（空间分析）
        if (line.startsWith('NODE|')) {
          try {
            const node = JSON.parse(line.slice(5));
            const wins = BrowserWindow.getAllWindows();
            for (const w of wins) {
              if (!w.isDestroyed()) w.webContents.send('treeNode', node);
            }
          } catch (e) {}
        }

        // 完成事件
        if (line.startsWith('DONE|')) {
          try {
            const result = JSON.parse(line.slice(5));
            const wins = BrowserWindow.getAllWindows();
            for (const w of wins) {
              if (!w.isDestroyed()) w.webContents.send('treeDone', result);
            }
          } catch (e) {}
        }
      }
    });

    ps.on('error', err => reject(err));

    ps.on('close', () => {
      const text = out.trim();
      if (!text) return reject(new Error('脚本没有输出'));
      try {
        resolve(JSON.parse(text));
      } catch (e) {
        reject(new Error('返回格式异常：' + text.slice(0, 200)));
      }
    });
  });
}

// ── IPC ────────────────────────────────────────────────
ipcMain.handle('scan', (e, drive) =>
  runWorker('ScanWorker.ps1', ['-Drive', drive || 'C:'], true));

ipcMain.handle('analyze', () =>
  runWorker('AnalyzeWorker.ps1', [], true));

ipcMain.handle('clean', (e, { ids, drive }) => {
  const arg = (ids || []).join(',');
  return runWorker('CleanWorker.ps1', ['-Ids', arg, '-Drive', drive || 'C:'], true);
});

ipcMain.handle('openPath', (e, p) => {
  if (!p) return false;
  try {
    shell.openPath(p);
    return true;
  } catch { return false; }
});

ipcMain.handle('revealPath', (e, p) => {
  if (!p) return false;
  try {
    // 文件 → 在资源管理器里选中；目录 → 直接打开
    if (fs.existsSync(p)) {
      const st = fs.statSync(p);
      if (st.isDirectory()) shell.openPath(p);
      else shell.showItemInFolder(p);
    } else {
      // 路径不存在（可能已删），退到父目录
      const parent = path.dirname(p);
      if (fs.existsSync(parent)) shell.openPath(parent);
      else return false;
    }
    return true;
  } catch { return false; }
});

// 磁盘容量：用 PowerShell 取（Node 无原生 API）
ipcMain.handle('drives', () => {
  return new Promise(resolve => {
    const ps = spawn('powershell.exe', [
      '-NoProfile', '-Command',
      "Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID,Size,FreeSpace | ConvertTo-Json -Compress"
    ], { windowsHide: true });

    let out = '';
    ps.stdout.on('data', d => { out += d.toString('utf8'); });
    ps.on('close', () => {
      try {
        const arr = JSON.parse(out.trim());
        const list = (Array.isArray(arr) ? arr : [arr]).map(d => ({
          name: d.DeviceID,
          total: d.Size,
          free: d.FreeSpace
        }));
        resolve(list);
      } catch { resolve([]); }
    });
    ps.on('error', () => resolve([]));
  });
});

// ── 窗口控制 ──
ipcMain.handle('win:minimize', (e) => {
  BrowserWindow.fromWebContents(e.sender)?.minimize();
});

ipcMain.handle('win:maximize', (e) => {
  const w = BrowserWindow.fromWebContents(e.sender);
  if (!w) return false;
  if (w.isMaximized()) w.unmaximize();
  else w.maximize();
  return w.isMaximized();
});

ipcMain.handle('win:close', (e) => {
  BrowserWindow.fromWebContents(e.sender)?.close();
});

ipcMain.handle('win:isMaximized', (e) => {
  return BrowserWindow.fromWebContents(e.sender)?.isMaximized() || false;
});

// 窗口状态变化时通知渲染进程（用于切换最大化图标）
const notifyState = (win) => {
  try { win.webContents.send('win:state', { maximized: win.isMaximized() }); } catch {}
};

app.on('browser-window-created', (_, win) => {
  win.on('maximize', () => notifyState(win));
  win.on('unmaximize', () => notifyState(win));
});

// ── 大文件扫描 ──
ipcMain.handle('bigFiles', async (e, opts = {}) => {
  const minMB = String(opts.minMB || 300);
  const drives = opts.drives || 'C:';
  const timeout = String(opts.timeout || 300);
  const maxDepth = String(opts.maxDepth || 0);
  return runWorker('BigFileWorker.ps1', [
    '-MinSizeMB', minMB,
    '-Drives', drives,
    '-TimeoutSec', timeout,
    '-MaxDepth', maxDepth
  ], true);
});

// ── 重复文件检测 ──
ipcMain.handle('duplicates', async (e, opts = {}) => {
  const minMB = String(opts.minMB || 10);
  const drives = opts.drives || 'C:';
  const timeout = String(opts.timeout || 300);
  const maxDepth = String(opts.maxDepth || 0);
  return runWorker('DuplicateWorker.ps1', [
    '-Drives', drives,
    '-MinSizeMB', minMB,
    '-TimeoutSec', timeout,
    '-MaxDepth', maxDepth
  ], true);
});

// ── 目录树用量（Treemap 数据源）──
ipcMain.handle('treeSize', async (e, opts = {}) => {
  const targetPath = opts.path || '';
  const depth = String(opts.depth || 3);
  const minMB = String(opts.minMB || 1);
  const timeout = String(opts.timeout || 120);
  return runWorker('TreeSizeWorker.ps1', [
    '-Path', targetPath,
    '-Depth', depth,
    '-MinSizeMB', minMB,
    '-TimeoutSec', timeout
  ], true);
});

ipcMain.handle('appInfo', () => ({
  version: app.getVersion(),
  electron: process.versions.electron,
  chrome: process.versions.chrome,
  node: process.versions.node
}));

// ── 生命周期 ───────────────────────────────────────────
app.whenReady().then(() => {

  nativeTheme.themeSource = 'dark';
  ensureWorkers();
  createWindow();

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow();
  });
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});
