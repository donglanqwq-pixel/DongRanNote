/* Release updates wait for the running app's save barrier; the worker only switches static assets. */
(() => {
  let registration, started = false, applying = false, checking = false;
  const panel = document.getElementById('note-update');
  const title = document.getElementById('note-update-title');
  const message = document.getElementById('note-update-message');
  const actions = document.getElementById('note-update-actions');
  const progress = document.getElementById('note-update-progress');
  const apply = document.getElementById('note-update-apply');
  const later = document.getElementById('note-update-later');
  let pending;
  let sequence = 0;
  let closeTimer;
  function reveal() {
    clearTimeout(closeTimer);
    panel.classList.remove('closing');
    panel.inert = false;
    requestAnimationFrame(() => {
      if (panel.open && !panel.classList.contains('closing')) panel.classList.add('visible');
    });
  }
  function closeLater() {
    if (applying) return;
    clearTimeout(closeTimer);
    panel.classList.remove('visible');
    panel.classList.add('closing');
    panel.inert = true;
    closeTimer = setTimeout(() => {
      if (applying) return;
      panel.close();
      panel.classList.remove('closing');
      panel.inert = false;
    }, 180);
  }
  function show(heading, text = '') {
    title.textContent = heading;
    message.textContent = text;
    message.hidden = !text;
    actions.hidden = applying;
    progress.hidden = !applying;
    if (!applying) {
      panel.setAttribute('open', '');
      reveal();
    }
  }

  function retry(heading, text) {
    applying = false;
    pending = null;
    if (panel.open) panel.close();
    show(heading, text);
    apply.focus({preventScroll: true});
  }

  panel.addEventListener('cancel', event => {
    event.preventDefault();
    if (!applying) closeLater();
  });
  // A native dialog inerts the canvas but Flutter also listens on window.
  // Keep its global shortcuts out; still release keys pressed before the lock.
  const blockedKeys = new Set();
  window.addEventListener('keydown', event => {
    if (!applying && panel.open && event.key === 'Escape') {
      event.preventDefault();
      event.stopImmediatePropagation();
      closeLater();
      return;
    }
    if (!event.repeat) blockedKeys.delete(event.code);
    if (!applying && !blockedKeys.has(event.code)) return;
    if (!event.repeat) blockedKeys.add(event.code);
    event.stopImmediatePropagation();
  }, {capture: true});
  window.addEventListener('keyup', event => {
    if (blockedKeys.delete(event.code)) event.stopImmediatePropagation();
  }, {capture: true});
  // Browser-level handler paths can bypass the inert Flutter canvas. Keep
  // native scrolling of the dialog, but do not open or import dropped files.
  const dragEvents = ['dragenter', 'dragover', 'drop'];
  for (const type of ['wheel', 'contextmenu', 'paste', ...dragEvents]) {
    window.addEventListener(type, event => {
      if (!applying) return;
      event.stopImmediatePropagation();
      if (dragEvents.includes(type)) {
        event.preventDefault();
        if (event.dataTransfer) event.dataTransfer.dropEffect = 'none';
      }
    }, {capture: true});
  }
  later.addEventListener('click', closeLater);
  apply.addEventListener('click', async () => {
    if (applying) return;
    const worker = registration?.waiting;
    if (!worker) { check(); return; }
    // A native modal makes the editor inert until the static switch ends.
    // The offer and the lock use the same element and the same screen position.
    if (typeof panel.showModal !== 'function') {
      show('请关闭窗口后更新', '保存笔记后，关闭所有冬冉Note窗口再重新打开。');
      return;
    }
    clearTimeout(closeTimer);
    panel.classList.remove('closing');
    panel.inert = false;
    panel.removeAttribute('open');
    applying = true;
    show('正在保存…');
    try { panel.showModal(); }
    catch (_) {
      applying = false;
      show('请关闭窗口后更新', '保存笔记后，关闭所有冬冉Note窗口再重新打开。');
      return;
    }
    reveal();
    title.focus({preventScroll: true});
    try {
      if (typeof window.qingjianFlushBeforeClose !== 'function' ||
          await window.qingjianFlushBeforeClose() !== true) {
        retry('还不能更新', '请返回笔记库后重试。');
        return;
      }
    } catch (_) {
      retry('保存未完成', '请返回笔记处理保存提示，再重试。');
      return;
    }
    if (registration.waiting !== worker) {
      retry('更新已变化', '请重试。');
      return;
    }
    show('正在更新…', '完成后自动重新打开。');
    const attempt = pending = {worker, id: ++sequence};
    try { worker.postMessage({type: 'NOTE_APPLY_UPDATE', requestId: attempt.id}); }
    catch (_) {
      // Synchronous delivery failure cannot have initiated skipWaiting.
      retry('更新未开始', '可以重新尝试，或稍后更新。');
      return;
    }
    setTimeout(() => {
      if (applying && pending === attempt) {
        // skipWaiting cannot be cancelled. Keep consent and the editor lock
        // so a late controllerchange still reloads the old runtime.
        show('仍在更新…', '也可以关闭所有冬冉Note窗口后重新打开。');
      }
    }, 15000);
  });

  function offer() {
    if (!applying && !panel.open && registration?.waiting && navigator.serviceWorker.controller) {
      show('更新已就绪');
    }
  }
  async function check() {
    if (applying || !registration || checking || navigator.onLine === false || document.hidden) return;
    checking = true;
    try { await registration.update(); offer(); }
    catch (error) { console.info('暂时无法检查更新，保留当前版本。', error); }
    finally { checking = false; }
  }
  async function start() {
    if (started || !('serviceWorker' in navigator) || !window.isSecureContext) return;
    started = true;
    navigator.serviceWorker.addEventListener('controllerchange', () => {
      if (pending) { location.reload(); } // Keep modal locked until navigation completes.
    });
    navigator.serviceWorker.addEventListener('message', event => {
      if (applying && event.source === pending?.worker &&
          event.data?.type === 'NOTE_UPDATE_BUSY' && event.data.requestId === pending.id) {
        retry('还有其他窗口打开', '请在其他窗口保存笔记并关闭，再重试。');
      }
    });
    try {
      registration = await navigator.serviceWorker.register(new URL('app_offline.js', document.baseURI), {
        scope: new URL('./', document.baseURI).pathname, updateViaCache: 'none'
      });
      registration.addEventListener('updatefound', () => {
        const worker = registration.installing;
        worker?.addEventListener('statechange', () => { if (worker.state === 'installed') offer(); });
      });
      offer();
      await check();
      window.addEventListener('online', check);
      document.addEventListener('visibilitychange', () => { if (!document.hidden) check(); });
      setInterval(check, 5 * 60 * 1000);
    } catch (error) { started = false; console.info('离线缓存暂未就绪，保留本地笔记。', error); }
  }
  window.noteUpdates = {start};
})();
