{{flutter_js}}
{{flutter_build_config}}

// Keep renderers, PDF workers and fonts on the app's own origin.
_flutter.loader.load({
  config: { canvasKitBaseUrl: new URL('canvaskit/', document.baseURI).toString() },
  onEntrypointLoaded: async function(engineInitializer) {
    try {
    const appRunner = await engineInitializer.initializeEngine();
    await appRunner.runApp();
    // The host page starts update checks even when Flutter cannot boot.
    } catch (error) {
      console.error("冬冉Note 初始化失败", error);
      window.noteStartupFailed?.('应用未能启动。本地笔记仍然保留。');
    }
  }
}).catch(error => {
  console.error('冬冉Note 资源加载失败', error);
  window.noteStartupFailed?.('应用资源加载失败。本地笔记仍然保留。');
});
