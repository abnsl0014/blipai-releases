'use strict';
// The installed app's own language detector, run on this machine with no app around it:
//   ELECTRON_RUN_AS_NODE=1 <the app's program> detector.js <its app.asar> <results file>
// so with the Electron, the processor and the files a user has. The clips (clips.json) go in
// at four times real speed, in the same pieces the app gets them. Appends result lines:
//   STATUS<TAB>check<TAB>detail
const fs = require('fs');
const path = require('path');
const os = require('os');

const [, , asar, results] = process.argv;
const record = (status, check, detail) => {
  fs.appendFileSync(results, `${status}\t${check}\t${detail}\n`);
  console.log(status, check, detail);
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const CHUNK = 8000; // 250 ms of 16 kHz PCM16, what the app's overlay sends

async function main() {
  const folder = path.join(asar, 'language-detect');
  if (!fs.existsSync(path.join(folder, 'index.js'))) {
    record('SKIP', 'Language detector on its own', 'this version has none');
    return;
  }
  process.env.BLIP_LANGUAGE_DETECT = '1';
  const detect = require(folder);
  const lines = [];
  let favorites = [];
  detect.init({
    store: { get: (k, d) => (k === 'favoriteLanguages' ? favorites : d), set() {} },
    systemLanguages: () => ['en-US'],
    log: (l) => lines.push(l),
  });
  const { clips } = JSON.parse(fs.readFileSync(path.join(__dirname, 'clips.json'), 'utf8'));
  const memory = () => Math.round(process.memoryUsage().rss / 1048576);
  const before = memory();
  let peak = before;
  // How long this thread (in the app: the one that handles keys and windows) was ever held up.
  let pause = 0;
  let last = performance.now();
  const ticker = setInterval(() => {
    const now = performance.now();
    pause = Math.max(pause, now - last - 5);
    last = now;
    peak = Math.max(peak, memory());
  }, 5);

  let id = 0;
  const run = async (clip, list) => {
    favorites = list;
    id += 1;
    detect.start(id, 'auto');
    const pcm = fs.readFileSync(path.join(__dirname, `${clip.code}.wav`)).subarray(44);
    for (let i = 0; i < pcm.length; i += CHUNK) {
      detect.push(id, pcm.subarray(i, i + CHUNK));
      await sleep(62);
    }
    for (let i = 0; i < 100 && !detect._idle(); i++) await sleep(50);
    return detect.take(id);
  };

  const wrong = [];
  const unsure = [];
  const cpu = [];
  const sureness = [];   // the same on every processor, or the model runs differently there
  for (const clip of clips) {
    const got = await run(clip, [clip.code]);
    const line = lines[lines.length - 1] || '';
    cpu.push(Number((/cpu=(\d+)ms/.exec(line) || [])[1]) / clip.seconds);
    sureness.push(`${clip.code} ${(/lead=(\S+ share=\S+)/.exec(line) || [, '?'])[1].replace(' share=', '/')}`);
    if (got === null) unsure.push(clip.name);
    else if (got !== clip.code) wrong.push(`${clip.name} → ${got}`);
  }
  const unlisted = [];
  for (const clip of clips.filter((c) => c.code !== 'en')) {
    const got = await run(clip, [clip.code === 'de' ? 'es' : 'de']);
    if (got !== null) unlisted.push(`${clip.name} → ${got}`);
  }
  clearInterval(ticker);

  const right = clips.length - wrong.length - unsure.length;
  const detail = `${right} of ${clips.length} named right${unsure.length ? `; left to auto-detect: ${unsure.join(', ')}` : ''}${wrong.length ? `; wrong: ${wrong.join(', ')}` : ''}`;
  record(wrong.length || right < clips.length - 1 ? 'FAIL' : 'PASS', 'Language detector on its own: names the language', detail);
  record(unlisted.length ? 'FAIL' : 'PASS', 'Language detector on its own: a language not on the list is left to auto-detect',
    unlisted.length ? `named a wrong one: ${unlisted.join(', ')}` : `${clips.length - 1} of ${clips.length - 1}`);
  record('INFO', 'Language detector on its own: how sure (lead/share)', sureness.join(', '));
  const loaded = (/loaded in (\d+)ms/.exec(lines.join('\n')) || [])[1];
  cpu.sort((a, b) => a - b);
  record('INFO', 'Language detector on its own: cost',
    `${os.arch()}, ${os.cpus()[0].model.trim()}: loads in ${loaded} ms, then ${Math.round(cpu[cpu.length >> 1])} ms of work per second of speech (most: ${Math.round(cpu[cpu.length - 1])}), on a background thread; longest pause of the main thread ${Math.round(pause)} ms; memory ${before} → ${peak} MB at most`);
  detect.stopWorker();
}

main().then(() => process.exit(0), (e) => {
  record('FAIL', 'Language detector on its own: names the language', `stopped: ${String(e && e.stack || e).replace(/\s+/g, ' ').slice(0, 300)}`);
  process.exit(0);
});
