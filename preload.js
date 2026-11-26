const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('api', {
  scan: (drive) => ipcRenderer.invoke('scan', drive),
  analyze: () => ipcRenderer.invoke('analyze'),
  clean: (ids, drive) => ipcRenderer.invoke('clean', { ids, drive }),
  openPath: (p) => ipcRenderer.invoke('openPath', p),
  revealPath: (p) => ipcRenderer.invoke('revealPath', p),
  drives: () => ipcRenderer.invoke('drives'),
  winMinimize: () => ipcRenderer.invoke('win:minimize'),
  winMaximize: () => ipcRenderer.invoke('win:maximize'),
  winClose: () => ipcRenderer.invoke('win:close'),
  winIsMaximized: () => ipcRenderer.invoke('win:isMaximized'),
  onWinState: (cb) => {
    const h = (e, d) => cb(d);
    ipcRenderer.on('win:state', h);
    return () => ipcRenderer.removeListener('win:state', h);
  },
  appInfo: () => ipcRenderer.invoke('appInfo'),
  onProgress: (cb) => {
    const handler = (e, data) => cb(data);
    ipcRenderer.on('progress', handler);
    return () => ipcRenderer.removeListener('progress', handler);
  }
});
