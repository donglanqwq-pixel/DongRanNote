'use strict';

const path = require('node:path');
const {app, BrowserWindow, Menu, dialog, protocol, session} = require('electron');
const {
  APP_SCHEME, APP_URL, PARTITION, isTrustedURL, isAllowedResourceURL,
  isAllowedDownloadURL, safeDownloadName, browserOptions,
} = require('./policy.cjs');
const {createAssetHandler} = require('./assets.cjs');

// Stable across installation paths, package versions and portable launches.
app.setName('冬冉Note');
app.setPath('userData', path.join(app.getPath('appData'), 'QingjianNotes'));
app.setAppUserModelId('app.qingjian.notes.desktop');
app.enableSandbox();
protocol.registerSchemesAsPrivileged([{
  scheme: APP_SCHEME,
  privileges: {
    standard: true, secure: true, supportFetchAPI: true, corsEnabled: true,
    // Packaged assets are already local. A worker cache could retain old code
    // after an application update, so the wrapper never installs one.
    allowServiceWorkers: false,
  },
}]);

let mainWindow = null;
let mayClose = false;
let closing = false;
let clipboardDialogOpen = false;

function trustedFocusedWindow(contents, url, mainFrame = true) {
  return Boolean(mainWindow && !mainWindow.isDestroyed() &&
    contents === mainWindow.webContents && mainWindow.isFocused() &&
    mainFrame !== false && isTrustedURL(url || '') && isTrustedURL(contents.getURL()));
}

function installSessionGuards(ses) {
  ses.webRequest.onBeforeRequest((details, callback) => {
    callback({cancel: !isAllowedResourceURL(details.url)});
  });
  ses.setPermissionCheckHandler((contents, permission, origin, details) => {
    const trusted = trustedFocusedWindow(contents, details.requestingUrl || origin, details.isMainFrame);
    // Reads go through the explicit request dialog. Writes still need a user
    // action in the web application; no unrelated permission is pre-granted.
    return Boolean(trusted && permission === 'clipboard-sanitized-write');
  });
  ses.setPermissionRequestHandler(async (contents, permission, callback, details) => {
    if (!trustedFocusedWindow(contents, details.requestingUrl, details.isMainFrame)) {
      callback(false);
      return;
    }
    if (permission === 'clipboard-sanitized-write') { callback(true); return; }
    if (permission !== 'clipboard-read' || clipboardDialogOpen) { callback(false); return; }
    clipboardDialogOpen = true;
    try {
      const result = await dialog.showMessageBox(mainWindow, {
        type: 'question', title: '读取剪贴板',
        message: '允许冬冉Note读取本次要粘贴的图片或文字？',
        detail: '内容只进入此电脑上的笔记，不会上传。',
        buttons: ['取消', '允许这一次'], defaultId: 0, cancelId: 0,
        noLink: true,
      });
      callback(result.response === 1 &&
        trustedFocusedWindow(contents, details.requestingUrl, details.isMainFrame));
    } catch { callback(false); }
    finally { clipboardDialogOpen = false; }
  });
  ses.on('will-download', (event, item, contents) => {
    if (!mainWindow || contents !== mainWindow.webContents ||
        !isTrustedURL(contents.getURL()) || !isAllowedDownloadURL(item.getURL())) {
      event.preventDefault();
      return;
    }
    // Leave savePath unset: Electron shows the user's native Save As dialog.
    // The renderer never supplies a destination path or invokes the shell.
    item.setSaveDialogOptions({
      title: '保存冬冉Note导出文件',
      defaultPath: path.join(app.getPath('downloads'), safeDownloadName(item.getFilename())),
      buttonLabel: '保存',
    });
    item.once('done', (_event, state) => {
      if (state === 'interrupted' && mainWindow && !mainWindow.isDestroyed()) {
        void dialog.showMessageBox(mainWindow, {
          type: 'error', title: '导出未完成',
          message: '文件未能保存，请检查目标目录空间并重新导出。',
        });
      }
    });
  });
}

async function closeAfterSaving(event) {
  if (mayClose || !mainWindow || mainWindow.isDestroyed()) return;
  event.preventDefault();
  if (closing) return;
  closing = true;
  const window = mainWindow;
  let timer;
  try {
    const saved = await Promise.race([
      window.webContents.executeJavaScript(
        "typeof window.qingjianFlushBeforeClose === 'function' ? window.qingjianFlushBeforeClose() : false",
      ),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error('save_timeout')), 8000);
      }),
    ]);
    if (saved !== true) throw new Error('save_not_confirmed');
    window.webContents.session.flushStorageData();
    mayClose = true;
    window.close();
  } catch {
    if (!window.isDestroyed()) {
      const result = await dialog.showMessageBox(window, {
        type: 'warning', title: '尚未确认保存完成',
        message: '请返回笔记库并确认保存状态后再退出。',
        detail: '强制退出可能丢失尚未提交的编辑；已经提交的本地数据会保留。',
        buttons: ['继续使用', '强制退出'], defaultId: 0, cancelId: 0, noLink: true,
      });
      if (result.response === 1) {
        window.webContents.session.flushStorageData();
        mayClose = true;
        // The user explicitly accepted unsaved-data loss. destroy() also
        // bypasses the page's beforeunload veto; ordinary close never does.
        window.destroy();
      }
    }
  } finally {
    clearTimeout(timer);
    closing = false;
  }
}

function buildMenu() {
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    {label: '文件', submenu: [{label: '退出冬冉Note', click: () => mainWindow?.close()}]},
    {label: '视图', submenu: [{role: 'togglefullscreen', label: '全屏'}]},
    {label: '帮助', submenu: [{label: '关于桌面版', click: () => {
      if (!mainWindow) return;
      void dialog.showMessageBox(mainWindow, {
        type: 'info', title: '冬冉Note桌面版',
        message: `冬冉Note ${app.getVersion()} · Windows 桌面封装`,
        detail: '本程序使用 Electron 运行随包 Flutter Web。数据只保存在本机。请通过设置导出完整备份。\nPencil 专属硬件事件不适用于 Windows；可使用鼠标、触屏与设备实际提供的笔输入。',
      });
    }}]},
  ]));
}

async function createWindow() {
  const ses = session.fromPartition(PARTITION);
  const webRoot = app.isPackaged
    ? path.join(process.resourcesPath, 'web') : path.join(__dirname, '..', 'web');
  await ses.protocol.handle(APP_SCHEME, createAssetHandler(webRoot));
  installSessionGuards(ses);
  mainWindow = new BrowserWindow(browserOptions(app.isPackaged));
  mainWindow.setMenuBarVisibility(true);
  const contents = mainWindow.webContents;
  contents.setWindowOpenHandler(() => ({action: 'deny'}));
  contents.on('will-attach-webview', event => event.preventDefault());
  contents.on('will-navigate', event => {
    // In-app Flutter navigation is handled without a document navigation.
    if (event.url !== APP_URL && event.url !== contents.getURL()) event.preventDefault();
  });
  contents.on('will-redirect', event => event.preventDefault());
  contents.on('will-frame-navigate', event => {
    if (!event.isMainFrame || !isTrustedURL(event.url)) event.preventDefault();
  });
  contents.on('will-prevent-unload', () => {
    // A new edit can arrive after the flush promise resolves. Preserve the
    // page's veto and require a fresh successful flush on the next close.
    // Calling preventDefault here would override that veto, so do not do it.
    mayClose = false;
  });
  mainWindow.on('close', closeAfterSaving);
  mainWindow.on('closed', () => { mainWindow = null; });
  mainWindow.once('ready-to-show', () => mainWindow?.show());
  contents.on('render-process-gone', (_event, details) => {
    mayClose = true;
    if (mainWindow) {
      void dialog.showMessageBox(mainWindow, {
        type: 'error', title: '编辑页面已停止',
        message: '请关闭并重新打开冬冉Note。已经提交的本地笔记会保留。',
        detail: `状态：${details.reason}`,
      });
    }
  });
  buildMenu();
  try { await mainWindow.loadURL(APP_URL); }
  catch (error) {
    mayClose = true;
    if (mainWindow) {
      mainWindow.show();
      await dialog.showMessageBox(mainWindow, {
        type: 'error', title: '无法打开冬冉Note',
        message: '随安装包的页面资源未能加载，请重新安装完整软件包。',
        detail: String(error.message),
      });
    }
  }
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (!mainWindow) return;
    if (mainWindow.isMinimized()) mainWindow.restore();
    mainWindow.show();
    mainWindow.focus();
  });
  app.whenReady().then(createWindow).catch(error => {
    dialog.showErrorBox('冬冉Note启动失败', String(error.message));
    mayClose = true;
    app.quit();
  });
  app.on('window-all-closed', () => app.quit());
}
