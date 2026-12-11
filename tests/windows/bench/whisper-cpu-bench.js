// Times ONE meeting-sized Whisper pass with the engine package the app ships
// (@fugood/whisper.node 1.0.22) on this machine's CPU. One measurement per process:
// whisper.cpp can't be interrupted inside its encoder, so the caller enforces any
// time limit by killing the process.
// usage: node whisper-cpu-bench.js MODEL_FILE WAV_16K_MONO THREADS [VARIANT=default]
// VARIANT picks the package @fugood/node-whisper-win32-x64[-VARIANT]; only 'vulkan' asks for the GPU.
const fs = require('fs');
const os = require('os');
const [model, wav, threads, variant = 'default'] = process.argv.slice(2);
const { initWhisper } = require('@fugood/whisper.node');
const b = fs.readFileSync(wav);
let off = 12;
while (b.toString('ascii', off, off + 4) !== 'data') off += 8 + b.readUInt32LE(off + 4);
const pcm = b.buffer.slice(b.byteOffset + off + 8, b.byteOffset + off + 8 + b.readUInt32LE(off + 4));
// The native promises don't hold the event loop open by themselves (the app's host has its IPC channel).
const keepAlive = setInterval(() => {}, 1 << 30);
(async () => {
  const t0 = Date.now();
  const ctx = await initWhisper({ filePath: model, useGpu: variant === 'vulkan' }, variant);
  const loadMs = Date.now() - t0;
  const t = Date.now();
  const { promise } = ctx.transcribeData(pcm, { language: 'en', temperature: 0, maxThreads: Number(threads) });
  const res = await promise;
  console.log(`RESULT cpus=${os.cpus().length} variant=${variant} model=${require('path').basename(model)} audio=${(pcm.byteLength / 32000).toFixed(1)}s threads=${threads} load=${loadMs}ms pass=${Date.now() - t}ms text="${String(res.result || '').trim().slice(0, 50)}"`);
  clearInterval(keepAlive);
  process.exit(0);
})().catch((e) => { console.log('ERR', e && e.message); process.exit(1); });
