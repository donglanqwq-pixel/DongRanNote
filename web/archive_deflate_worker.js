'use strict';

let compressor;
try {
  compressor = new CompressionStream('deflate-raw');
} catch (_) {
  self.postMessage('unsupported');
}

if (compressor) {
  self.onmessage = async ({data}) => {
    try {
      const output = await new Response(data.stream().pipeThrough(compressor)).arrayBuffer();
      self.postMessage(output, [output]);
    } catch (_) {
      self.postMessage('failed');
    }
  };
  self.postMessage('ready');
}
