(() => {
  'use strict';
  const states = new WeakMap();
  function acquire(canvas, ck) {
    const id = ck.GetWebGLContext(canvas, {majorVersion: 2, alpha: 1, antialias: 0, stencil: 1, premultipliedAlpha: 1});
    if (!id) throw Error('WebGL 2 unavailable');
    const gr = ck.MakeGrContext(id);
    if (!gr) { ck.deleteContext(id); throw Error('CanvasKit context unavailable'); }
    const state = {gr, id, surface: null};
    states.set(canvas, state);
    return state;
  }
  function prepare(canvas, width, height, ck) {
    const state = states.get(canvas) || acquire(canvas, ck);
    if (canvas.getContext('webgl2').isContextLost()) throw Error('WebGL context lost');
    if (!state.surface || canvas.width !== width || canvas.height !== height) {
      state.surface?.delete(); state.surface = null;
      canvas.width = width; canvas.height = height;
      state.surface = ck.MakeOnScreenGLSurface(state.gr, width, height, ck.ColorSpace.SRGB);
      if (!state.surface) throw Error('CanvasKit surface unavailable');
    }
    return state;
  }
  const pending = new WeakMap();
  // Physical pixels. Snap outward to avoid reallocating on every pen sample;
  // two pixels of bleed keep antialiased edges inside the backing store.
  const tile = 256;
  function region(picture, width, height) {
    const bounds = picture.cullRect();
    if (!bounds.every(Number.isFinite)) return [0, 0, width, height];
    const edge = (v, max, round) => Math.max(0, Math.min(max, round(v / tile) * tile));
    const x = edge(bounds[0] - 2, width, Math.floor);
    const y = edge(bounds[1] - 2, height, Math.floor);
    return [x, y, Math.max(1, edge(bounds[2] + 2, width, Math.ceil) - x),
      Math.max(1, edge(bounds[3] + 2, height, Math.ceil) - y)];
  }
  window.noteInkLayer = {
    warm(canvas, width, height) {
      canvas.style.visibility = 'hidden';
      if (width <= 0 || height <= 0) return;
      const job = () => {
        pending.delete(canvas);
        if (states.has(canvas)) return;
        try {
          const ck = window.flutterCanvasKit, state = prepare(canvas, Math.min(tile,width), Math.min(tile,height), ck);
          const target = state.surface.getCanvas(), paint = new ck.Paint();
          try {
            paint.setAntiAlias(true); target.drawCircle(2, 2, 1, paint); state.surface.flush();
            target.clear(ck.TRANSPARENT); state.surface.flush();
          } finally { paint.delete(); }
        } catch (e) { console.warn("Live ink warmup unavailable", e); }
      };
      const idle = typeof window.requestIdleCallback === "function";
      const id = idle ? window.requestIdleCallback(job, {timeout: 800}) : setTimeout(job, 180);
      pending.set(canvas, () => idle ? window.cancelIdleCallback(id) : clearTimeout(id));
    },
    draw(canvas, width, height, finish) {
      const ck = window.flutterCanvasKit;
      let called = false, proto, original;
      try {

        // ui.Picture does not expose a SkPicture handle. Borrow it only while
        // Dart synchronously finishes this one recorder, then restore the SDK.
        proto = ck.PictureRecorder.prototype;
        original = proto.finishRecordingAsPicture;
        let painted = false;
        proto.finishRecordingAsPicture = function(...args) {
          const pic = original.apply(this, args);
          try {
            const [x, y, w, h] = region(pic, width, height);
            const state = prepare(canvas, w, h, ck);
            const target = state.surface.getCanvas();
            const dpr = window.devicePixelRatio, style = canvas.style;
            style.position = 'absolute';
            style.left = x / dpr + 'px';
            style.top = y / dpr + 'px';
            style.width = w / dpr + 'px';
            style.height = h / dpr + 'px';
            target.clear(ck.TRANSPARENT);
            target.save();
            try {
              target.translate(-x, -y);
              target.drawPicture(pic);
            } finally {
              target.restore();
            }
            state.surface.flush();
            style.visibility = 'visible';
            painted = true;
          } catch (e) { console.warn('Live ink draw failed', e); }
          return pic;
        };
        called = true; finish(); return painted;
      } catch (e) {
        console.warn('Live ink surface unavailable', e);
        return false;
      } finally {
        if (original) proto.finishRecordingAsPicture = original;
        if (!called) finish();
      }
    },
    clear(canvas) {
      canvas.style.visibility = 'hidden';
    },
    release(canvas) {
      pending.get(canvas)?.(); pending.delete(canvas);
      const state = states.get(canvas);
      if (!state) return;
      state.surface?.delete(); state.gr.delete(); window.flutterCanvasKit.deleteContext(state.id);
      states.delete(canvas);
    }
  };
})();

