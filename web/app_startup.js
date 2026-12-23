(() => {
  const retry = document.getElementById('loading-retry');
  const feedback = document.getElementById('loading-message');
  retry.addEventListener('click', () => location.reload());

  function showFailure(message) {
    const loading = document.getElementById('loading');
    if (!loading) return;
    loading.classList.add('failed');
    feedback.textContent = message;
    retry.hidden = false;
  }

  window.noteStartupFailed = showFailure;
  // Script resource errors do not bubble. Register before the bootstrap tag
  // is parsed, and use the same handler under the desktop content policy.
  document.addEventListener('error', event => {
    if (event.target?.id !== 'note-bootstrap') return;
    showFailure('应用资源加载失败。本地笔记仍然保留。');
  }, true);
  if (location.protocol === 'https:' || location.protocol === 'http:') {
    window.addEventListener('offline', () => {
      if (retry.hidden) showFailure('当前没有网络。首次打开需要联网，之后可离线使用。');
    });
    window.noteUpdates?.start();
  }
  setTimeout(() => {
    if (retry.hidden) showFailure('加载时间较长。可继续等待或重新加载。');
  }, 30000);
})();
