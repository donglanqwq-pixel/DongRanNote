import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const script = readFileSync(new URL('../web/note_live_layer.js', import.meta.url), 'utf8');
const log = [];
let fail = false, context = true, finished = 0;
class Recorder {
  finishRecordingAsPicture() { finished++; return {name: 'stroke', cullRect: () => [270, 280, 320, 385]}; }
}
const original = Recorder.prototype.finishRecordingAsPicture;
const surface = {
  getCanvas: () => ({save() {}, restore() {}, translate(x,y) { assert.deepEqual([x,y],[-256,-256]); }, clear: () => log.push('clear'), drawPicture(pic) {
    assert.equal(pic.name, 'stroke'); if (fail) throw Error('lost'); log.push('draw');
  }}),
  flush: () => log.push('flush'), delete: () => log.push('deleteSurface'),
};
const ck = {
  PictureRecorder: Recorder, ColorSpace: {SRGB: 1}, TRANSPARENT: 0,
  GetWebGLContext: () => context ? 1 : 0, MakeGrContext: () => ({delete: () => log.push('deleteGr')}),
  MakeOnScreenGLSurface: () => surface, deleteContext: () => log.push('deleteContext'),
};
const win = {flutterCanvasKit: ck, devicePixelRatio: 2};
vm.runInNewContext(script, {window: win, console: {warn() {}}});
const ink=win.noteInkLayer, el={style:{},width:0,height:0,getContext:()=>({isContextLost:()=>false})};
const finish=()=>new Recorder().finishRecordingAsPicture();
assert.equal(ink.draw(el, 1280, 960, finish), true);
assert.deepEqual(log.splice(0), ['clear', 'draw', 'flush']);
assert.deepEqual([el.width,el.height,el.style.left,el.style.top],[256,256,'128px','128px']);
assert.equal(el.style.width,'128px'); ink.clear(el); assert.equal(el.style.visibility,'hidden');
assert.equal(Recorder.prototype.finishRecordingAsPicture, original);
fail=true;
assert.equal(ink.draw(el, 1280, 960, finish), false);
assert.equal(Recorder.prototype.finishRecordingAsPicture, original);
assert.equal(finished, 2);
ink.release(el); ink.release(el);
assert.deepEqual(log.splice(0), ['clear','deleteSurface','deleteGr','deleteContext']);
context=false;
assert.equal(ink.draw(el, 1280, 960, finish), false);
assert.equal(finished, 3);
assert.equal(Recorder.prototype.finishRecordingAsPicture, original);

// An offstage view warms its detached canvas before the first stroke. Leaving
// the editor either cancels the idle job or releases its completed allocation.
context = true;
const jobs = new Map();
win.requestIdleCallback = job => { jobs.set(1, job); return 1; };
win.cancelIdleCallback = id => jobs.delete(id);
ck.Paint = class { setAntiAlias() {} delete() {} };
const detached = { ...el, style: {}, isConnected: false };
ck.MakeOnScreenGLSurface = () => ({
  ...surface,
  getCanvas: () => ({drawCircle() { log.push('warm'); }, clear() {}}),
});
ink.warm(detached, 1280, 960);
assert.equal(jobs.size, 1);
ink.release(detached);
assert.equal(jobs.size, 0);
assert.deepEqual(log.splice(0), []);
ink.warm(detached, 1280, 960);
jobs.get(1)(); jobs.clear();
assert.deepEqual(log.splice(0), ['warm','flush','flush']);
ink.release(detached); ink.release(detached);
assert.deepEqual(log, ['deleteSurface','deleteGr','deleteContext']);
