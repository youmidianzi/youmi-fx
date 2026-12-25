// Run on Windows with Node 18+ using "node tests/studio-regression.mjs".
// Only the disposable copy gets a simulated CLI. Never connect to a running Studio.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, basename, join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { Script } from 'node:vm';

const dir = mkdtempSync(join(tmpdir(), 'studio-regression-'));
const file = name => join(dir, name);
const source = name => new URL('../' + name, import.meta.url);
const calls = () => readFileSync(file('calls.txt'), 'utf8').trim().split(/\r?\n/);
const fail = pattern => writeFileSync(file('fail.txt'), pattern);
const host = '127.0.0.1';
let child, base, logs = '', hp = 100;
const game = createServer((req, res) => {
  res.setHeader('Content-Type', 'application/json');
  res.end(JSON.stringify({
    activePlayer: { summonerName: 'Test', championStats: { currentHealth: hp, maxHealth: 100 } },
    allPlayers: [{ summonerName: 'Test', isDead: !hp, respawnTimer: hp ? 0 : 15 }],
    events: { Events: [] }
  }));
});

async function waitFor(check, timeout = 10000) {
  const start = Date.now();
  while (Date.now() - start < timeout) {
    if (child.exitCode !== null) throw Error('Studio terminated with ' + child.exitCode);
    const result = await check();
    if (result) return result;
    await sleep(40);
  }
  throw Error('Timed out waiting for ' + check);
}

async function api(path, data) {
  const options = { signal: AbortSignal.timeout(15000) };
  if (data !== undefined) Object.assign(options, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data)
  });
  const res = await fetch(base + path, options);
  const body = await res.json();
  assert.equal(res.status, 200, path + ' ' + JSON.stringify(body));
  return body;
}
const status = () => api('status');
const preview = () => api('death-preview', {});

// Raw request so tests can set Host / Origin / Content-Type (fetch forbids overriding Host).
function raw(method, path, { headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = request(base.replace(/\/api\/$/, '') + path, { method, headers, signal: AbortSignal.timeout(15000) }, res => {
      let text = '';
      res.setEncoding('utf8');
      res.on('data', c => { text += c; });
      res.on('end', () => { let json = null; try { json = JSON.parse(text); } catch {} resolve({ status: res.statusCode, body: json }); });
    });
    req.on('error', reject);
    req.end(body);
  });
}
const voice = (text, headers = {}) => raw('POST', '/api/voice', {
  headers: { 'Content-Type': 'application/json', ...headers }, body: typeof text === 'string' ? text : JSON.stringify(text)
});

// Run the actual button handlers with the API results, without a browser or hardware.
async function checkToasts(offResult, failedRestore) {
  const js = readFileSync(source('studio_ui.html'), 'utf8').split('<script>')[1].split('</script>')[0];
  new Script(js);
  const handlers = ['api', 'allOff', 'playDeathPreview'].map(name => {
    const start = js.indexOf('async function ' + name + '(');
    assert.notEqual(start, -1);
    return js.slice(start, js.indexOf('\n}', start) + 2);
  });
  const messages = [];
  const ui = {
    offline: false, refresh: async () => {},
    toast: (message, error) => messages.push({ message, error }),
    fetch: async path => ({ ok: true, json: async () => path === '/api/off' ? offResult : failedRestore })
  };
  new Script(handlers.join('\n')).runInNewContext(ui);
  await ui.allOff();
  assert.deepEqual(messages, [{ message: offResult.error, error: true }]);
  await ui.playDeathPreview({});
  assert.equal(messages.at(-1).message, failedRestore.error);
  assert.equal(messages.at(-1).error, true);
  console.log('PASS UI reports failures without success notifications');
}

function upload(size, chunked, stall = false) {
  return new Promise((resolve, reject) => {
    const headers = chunked ? { 'Transfer-Encoding': 'chunked' } : { 'Content-Length': size };
    const req = request(base + 'paint', { method: 'POST', headers, signal: AbortSignal.timeout(12000) }, res => {
      res.resume();
      resolve(res.statusCode);
    });
    req.on('error', reject);
    if (stall) req.write('{');
    else req.end('{}'.padEnd(size, ' '));
  });
}

async function start(profile) {
  const probe = createServer().listen(0, host);
  await once(probe, 'listening');
  const port = probe.address().port;
  await new Promise(resolve => probe.close(resolve));
  base = 'http://' + host + ':' + port + '/api/';
  child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', file('AlienFX-Studio.ps1'),
    '-NoBrowser', '-Port', String(port), '-ProfileOverride', profile, '-MaxMinutes', '2'],
    { cwd: dir, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
  child.stdout.on('data', b => { logs += b; });
  child.stderr.on('data', b => { logs += b; });
  await waitFor(() => existsSync(file('studio.pid')) && Number(readFileSync(file('studio.pid'), 'ascii')) === child.pid);
  assert.equal((await status()).pid, child.pid);
}

async function stop() {
  const exited = once(child, 'exit');
  assert.ok((await api('shutdown', {})).ok);
  assert.equal((await exited)[0], 0);
}

try {
  for (const name of ['AlienFX-Studio.ps1', 'aa16250_zones.json', 'shortcut_profiles.json']) {
    copyFileSync(source(name), file(name));
  }
  copyFileSync(source('AlienFX-AA16250.ps1'), file('wrapper.ps1'));
  writeFileSync(file('AlienFX-AA16250.ps1'), `
param([switch]$AsLibrary)
. (Join-Path $PSScriptRoot 'wrapper.ps1') -AsLibrary
$script:AA16250Cli = Join-Path $PSScriptRoot 'fake.ps1'
`);
  writeFileSync(file('fake.ps1'), `
$line = ($args | ForEach-Object { $_ -join ' ' }) -join ' '
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'calls.txt') -Value $line -Encoding ASCII
$fail = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fail.txt') -Raw
if ($fail -and $line -match $fail) { 'simulated failure'; exit 42 }
exit 0
`);
  fail('');
  await start('a51');
  const paint = { zones: { head: '#123456' } };
  assert.ok((await api('paint', paint)).ok);
  fail('.*');
  let failedOff;
  for (const [path, body] of [['off', {}], ['paint', { zones: { head: '#FFFFFF' } }],
    ['keys', { keys: { 42: '#112233' } }], ['trigger', { zones: ['all'], flashes: 0 }]]) {
    const r = await api(path, body);
    if (path === 'off') failedOff = r;
    assert.equal(r.ok, false, path);
    assert.match(r.error, /42/);
  }
  const s = await status();
  assert.equal(s.frame.head, '#123456');
  assert.equal(s.cli.fails, 4);
  fail('');
  assert.equal((await api('paint', paint)).lights, 133);
  assert.equal((await api('paint', paint)).lights, 0);
  console.log('PASS failed writes, cache invalidation, full retry and deduplication');

  const playing = preview();
  await waitFor(async () => (await status()).deathActive);
  const started = Date.now();
  assert.ok((await api('off', {})).ok);
  const elapsed = Date.now() - started;
  assert.ok(elapsed < 1000, 'Off took ' + elapsed + ' ms');
  assert.equal((await playing).cancelled, true);
  const count = calls().length;
  await sleep(1200);
  assert.equal(calls().length, count);
  assert.equal((await status()).frame.head, '#000000');
  console.log('PASS interrupted preview, off took ' + elapsed + ' ms');

  await api('paint', paint);
  fail('^set(zone|one)=');
  const failed = await preview();
  assert.equal(failed.ok, false);
  assert.equal(failed.restoredExit, 0);
  assert.match(failed.error, /42/);
  assert.ok((await status()).cli.fails > s.cli.fails);
  fail('^setglobal=');
  const restore = await preview();
  assert.equal(restore.restoredExit, 42, calls().at(-1).slice(0, 130));
  assert.equal(restore.ok, false);
  await checkToasts(failedOff, restore);
  fail('');
  assert.equal((await api('paint', paint)).lights, 133);
  console.log('PASS failed animation and failed restoration reported separately');

  const limit = 2 * 1024 * 1024;
  for (const chunks of [true, false]) {
    assert.equal(await upload(limit, chunks), 200);
    assert.equal(await upload(limit + 1, chunks), 413);
  }
  const slow = upload(100, false, true);
  await sleep(100);
  const t = Date.now();
  assert.ok((await api('off', {})).ok);
  assert.ok(Date.now() - t < 1000);
  assert.equal(await slow, 408);
  console.log('PASS 2 MiB fixed and chunked limits, slow upload timeout, concurrent off');

  game.listen(0, host);
  await once(game, 'listening');
  const endpoint = 'http://' + host + ':' + game.address().port + '/liveclientdata/allgamedata';
  const mode = await api('mode', { mode: 'lol_live', endpoint });
  assert.equal(mode.modeInfo.connected, true, JSON.stringify(mode));
  hp = 0;
  await waitFor(async () => (await status()).deathActive);
  const polls = (await status()).modeInfo.polls;
  await waitFor(async () => {
    const r = await status();
    return r.deathActive && r.modeInfo.polls > polls && r.modeInfo.isDead;
  }, 2000);
  hp = 100;
  await waitFor(async () => !(await status()).deathActive, 2200);
  assert.equal((await status()).deathLastPlay.cancelled, true);
  hp = 0;
  await waitFor(async () => (await status()).deathActive);
  await waitFor(async () => !(await status()).deathActive);
  const dead = await status();
  assert.equal(dead.deathLastPlay.ok, true);
  assert.equal(dead.modeInfo.deathCount, 2);
  assert.equal(dead.frame.esc, '#000000');
  assert.equal(dead.frame.head, '#000000');
  await api('off', {});
  console.log('PASS LoL polling, early respawn, full curtain and blackout');
  await stop();

  await start('a51');
  const catalog = await raw('GET', '/api/voice');
  assert.equal(catalog.status, 200);
  assert.equal(catalog.body.ok, true);
  const ids = catalog.body.commands.map(c => c.id);
  for (const id of ['status', 'off', 'jianying_fcpx', 'jianying_pr', 'premiere', 'photoshop', 'excel', 'browser',
    'lol_wasd', 'lol_classic', 'lol_live', 'app_auto', 'ambilight', 'anim_scanner', 'anim_wave', 'hardware_bar', 'idle', 'color_alien_blue']) {
    assert.ok(ids.includes(id), 'catalog missing ' + id);
  }
  // The user's shortcut_profiles.json may hold extra apps, so compare against the file instead of a fixed count.
  const profileApps = JSON.parse(readFileSync(source('shortcut_profiles.json'), 'utf8').replace(/^\uFEFF/, '')).apps || [];
  assert.equal(catalog.body.shortcutApps.length, profileApps.length);
  assert.ok(profileApps.length >= 8);
  const appIds = catalog.body.shortcutApps.map(x => typeof x === 'string' ? x : x.id);
  for (const id of ['jianying_fcpx', 'jianying_pr', 'premiere', 'photoshop', 'excel', 'browser', 'lol_classic', 'lol_wasd']) {
    assert.ok(profileApps.some(x => x.id === id), 'shortcut_profiles.json missing built-in ' + id);
  }
  assert.equal(catalog.body.usage.command, 'POST /api/voice');
  assert.match(catalog.body.powershell, /127\.0\.0\.1:\d+\/api\/voice/);
  assert.equal((await raw('GET', '/api/voice', { headers: { Origin: base.match(/http:\/\/[^/]+/)[0] } })).status, 200);
  assert.equal((await raw('GET', '/api/voice', { headers: { Origin: 'https://evil.com' } })).status, 403);
  // A foreign Host is refused: 403 from the studio, or 400/404 when the HTTP listener drops it first.
  assert.ok([400, 403, 404].includes((await raw('GET', '/api/voice', { headers: { Host: 'evil.com:' + new URL(base).port } })).status));
  assert.ok([200, 400, 404].includes((await raw('GET', '/api/voice', { headers: { Host: 'localhost:' + new URL(base).port } })).status));
  console.log('PASS voice catalog and GET origin/host guard');

  let v = await voice({ text: '切到剪映' });
  assert.equal(v.status, 200, JSON.stringify(v.body));
  assert.equal(v.body.ok, true);
  assert.equal(v.body.matched, 'jianying_fcpx');
  let vs = await status();
  assert.equal(vs.mode, 'shortcuts');
  assert.equal(vs.modeInfo.app, 'jianying_fcpx');

  v = await voice({ text: '剪映PR' });
  assert.equal(v.status, 200, JSON.stringify(v.body));
  assert.equal(v.body.matched, 'jianying_pr');
  assert.equal((await status()).modeInfo.app, 'jianying_pr');

  for (const [text, id] of [['PR快捷键', 'premiere'], ['ps', 'photoshop'], ['打开表格', 'excel'], ['浏览器', 'browser'],
    ['英雄联盟 WASD', 'lol_wasd'], ['英雄联盟快捷键', 'lol_classic'], ['经典英雄联盟', 'lol_classic']]) {
    v = await voice(JSON.stringify({ command: text }));
    assert.equal(v.status, 200, text + ' ' + JSON.stringify(v.body));
    assert.equal(v.body.matched, id, text);
    assert.equal((await status()).modeInfo.app, id, text);
  }

  v = await voice({ text: '开启英雄联盟联动' });
  assert.equal(v.status, 200, JSON.stringify(v.body));
  assert.equal(v.body.matched, 'lol_live');
  assert.equal((await status()).mode, 'lol_live');

  for (const [text, mode] of [['跟随前台软件', 'app_auto'], ['屏幕取色', 'ambilight'], ['彩虹波浪', 'anim_wave'], ['扫描', 'anim_scanner'],
    ['硬件监控', 'hardware_bar'], ['停止模式', 'idle'], ['英雄联盟', 'lol_live']]) {
    v = await voice({ text });
    assert.equal(v.status, 200, text + ' ' + JSON.stringify(v.body));
    assert.equal((await status()).mode, mode, text);
  }
  console.log('PASS voice shortcut presets and modes');

  await voice({ text: '关灯' });
  v = await voice({ text: '帮我换成冰蓝色' });
  assert.equal(v.status, 200, JSON.stringify(v.body));
  assert.equal(v.body.matched, 'color_alien_blue');
  assert.equal(v.body.color, '#00D4FF');
  vs = await status();
  assert.equal(vs.frame.head, '#00D4FF');
  assert.equal(vs.frame.keyboard_all, '#00D4FF');
  assert.equal(vs.mode, 'idle');
  for (const [text, hex] of [['红色', '#FF1A1A'], ['暖白', '#FFE4B5'], ['把灯调成紫色吧', '#9933FF'], ['白色', '#FFFFFF']]) {
    v = await voice({ text });
    assert.equal(v.status, 200, text + ' ' + JSON.stringify(v.body));
    assert.equal((await status()).frame.head, hex, text);
  }

  await voice({ text: '彩虹' });
  assert.equal((await status()).mode, 'anim_wave');
  v = await voice({ text: '当前什么状态' });
  assert.equal(v.status, 200, JSON.stringify(v.body));
  assert.equal(v.body.matched, 'status');
  assert.equal(v.body.status.mode, 'anim_wave');
  assert.equal((await status()).mode, 'anim_wave');

  v = await voice({ text: '关灯' });
  assert.equal(v.status, 200, JSON.stringify(v.body));
  assert.equal(v.body.matched, 'off');
  vs = await status();
  assert.equal(vs.mode, 'idle');
  assert.equal(vs.frame.head, '#000000');
  assert.equal(vs.frame.keyboard_all, '#000000');
  console.log('PASS voice colors, status query and lights off');

  await voice({ text: '切到剪映' });
  const before = await status();
  const callsBefore = calls().length;
  const rejected = [
    [{ Origin: 'https://evil.com' }, JSON.stringify({ text: '关灯' }), 403],
    [{ Origin: 'null' }, JSON.stringify({ text: '关灯' }), 403],
    [{ Host: 'evil.com:' + new URL(base).port }, JSON.stringify({ text: '关灯' }), [400, 403, 404]],
    [{ 'Content-Type': 'text/plain' }, JSON.stringify({ text: '关灯' }), 415],
    [{ 'Content-Type': 'application/x-www-form-urlencoded' }, 'text=%E5%85%B3%E7%81%AF', 415],
    [{ 'Content-Type': '' }, JSON.stringify({ text: '关灯' }), 415],
    [{}, JSON.stringify({ text: '灯'.repeat(201) }), 400],
    [{}, JSON.stringify({ text: '   ' }), 400],
    [{}, JSON.stringify({ text: 42 }), 400],
    [{}, '{}', 400],
    [{}, 'not json', 400],
    [{}, JSON.stringify({ text: '$(calc); rm -rf /' }), 400],
    [{}, JSON.stringify({ text: '退出程序' }), 400],
    [{}, JSON.stringify({ text: 'shutdown' }), 400],
    [{}, JSON.stringify({ text: '保存配置' }), 400]
  ];
  for (const [headers, body, code] of rejected) {
    v = await voice(body, headers);
    assert.ok((Array.isArray(code) ? code : [code]).includes(v.status), JSON.stringify({ headers, body, got: v }));
    if (v.body) assert.equal(v.body.ok, false);
    else assert.notEqual(v.status, 200);
  }
  v = await voice(JSON.stringify({ text: '$(calc); rm -rf /' }));
  assert.match(v.body.error, /未识别的口令/);
  assert.match(v.body.hint, /GET \/api\/voice/);
  assert.ok(Array.isArray(v.body.examples) && v.body.examples.length > 0);
  const after = await status();
  assert.equal(after.mode, before.mode);
  assert.equal(after.modeInfo.app, 'jianying_fcpx');
  assert.equal(after.pid, child.pid);
  assert.equal(calls().length, callsBefore);
  console.log('PASS voice rejects foreign origin/host, non-JSON, bad input, injection and shutdown attempts');

  await voice({ text: '切到剪映' });
  const negBefore = await status();
  const negCalls = calls().length;
  for (const text of ['不要关灯', '别切到剪映', "don't turn off", '不用开彩虹', '取消英雄联盟联动', '不想换成冰蓝色', 'do not turn off lights']) {
    v = await voice({ text });
    assert.equal(v.status, 400, text + ' ' + JSON.stringify(v.body));
    assert.equal(v.body.ok, false, text);
    assert.equal(v.body.negated, true, text);
    assert.match(v.body.error, /否定词/, text);
  }
  for (const text of ['切到剪映', '彩虹', '冰蓝', '跟随前台', '剪映PR', '帮我换成冰蓝色']) {
    v = await voice({ text });
    assert.equal(v.status, 200, text + ' ' + JSON.stringify(v.body));
    assert.equal(v.body.ok, true, text);
  }
  await voice({ text: '切到剪映' });
  const negAfter = await status();
  assert.equal(negAfter.mode, negBefore.mode);
  assert.equal(negAfter.modeInfo.app, 'jianying_fcpx');
  assert.ok(calls().length > negCalls);
  console.log('PASS voice negation phrases ignored, normal phrases still recognized');

  const html = readFileSync(source('studio_ui.html'), 'utf8');
  for (const id of ['voiceCmdInput', 'voiceAutoExec', 'voiceExecBtn', 'voiceMicBtn', 'voiceListBtn', 'voiceBadge']) {
    assert.ok(html.includes('id="' + id + '"'), 'UI missing ' + id);
  }
  assert.ok(html.indexOf('id="voiceBar"') > html.indexOf('</header>') && html.indexOf('id="voiceBar"') < html.indexOf('<main class="workspace">'));
  assert.match(html, /compositionstart/);
  assert.match(html, /compositionend/);
  console.log('PASS voice command bar present in UI below the top bar');

  // Adapter probe tool: local-only guard, strict validation, GPU name in status.
  const st = await status();
  assert.equal(typeof st.gpuName, 'string');
  assert.ok(st.gpuName.length > 0);
  assert.ok('gpuFullName' in st && 'pcModel' in st);
  const info = await raw('GET', '/api/probe/info');
  assert.equal(info.status, 200, JSON.stringify(info.body));
  assert.equal(info.body.ok, true);
  assert.ok(Array.isArray(info.body.devices));
  assert.equal(typeof info.body.profileKey, 'string');
  assert.equal((await raw('GET', '/api/probe/info?refresh=1')).status, 200);
  assert.equal((await raw('GET', '/api/probe/info', { headers: { Origin: 'https://evil.com' } })).status, 403);
  assert.ok([400, 403, 404].includes((await raw('GET', '/api/probe/info', { headers: { Host: 'evil.com:' + new URL(base).port } })).status));
  assert.equal((await raw('POST', '/api/probe/info', { headers: { 'Content-Type': 'application/json' }, body: '{}' })).status, 405);
  const probePost = (path, body, headers = {}) => raw('POST', path, {
    headers: { 'Content-Type': 'application/json', ...headers }, body: typeof body === 'string' ? body : JSON.stringify(body)
  });
  await api('paint', { zones: { esc: '#654321' } });
  await api('mode', { mode: 'anim_wave' });
  let probeCallsBefore = calls().length;
  let pr = await probePost('/api/probe/light', { dev: 0, light: 42, color: '#00ffff', clearOthers: true });
  assert.equal(pr.status, 200, JSON.stringify(pr.body));
  assert.deepEqual([pr.body.ok, pr.body.dev, pr.body.light, pr.body.color, pr.body.exitCode], [true, 0, 42, '#00FFFF', 0]);
  assert.equal((await status()).mode, 'idle', 'probe pauses running modes');
  let pc = calls().slice(probeCallsBefore).join(' ');
  assert.match(pc, /setone=\d+,42,0,255,255/);
  pr = await probePost('/api/probe/light', { dev: 0, light: 43, color: '#FF2020' });
  assert.equal(pr.status, 200, JSON.stringify(pr.body));
  probeCallsBefore = calls().length;
  pr = await probePost('/api/probe/light', { dev: '1', light: '7', color: '#FFFFFF', clearOthers: false });
  assert.equal(pr.status, 200, JSON.stringify(pr.body));
  pc = calls().slice(probeCallsBefore).join(' ');
  assert.doesNotMatch(pc, /,0,0,0/, 'clearOthers=false leaves other lights alone');
  const probeBad = [
    [{ dev: 16, light: 1 }, 400], [{ dev: -1, light: 1 }, 400], [{ dev: 0.5, light: 1 }, 400], [{ dev: true, light: 1 }, 400],
    [{ dev: 0, light: 256 }, 400], [{ dev: 0, light: -3 }, 400], [{ dev: 0, light: '1; calc' }, 400], [{ dev: 0 }, 400],
    [{ dev: 0, light: 1, color: 'red' }, 400], [{ dev: 0, light: 1, color: '#12345' }, 400], [{ dev: 0, light: 1, color: '#GGHHII' }, 400],
    [{ dev: 0, light: 1, clearOthers: 'yes' }, 400], ['[1,2]', 400], ['{bad json', 400],
  ];
  probeCallsBefore = calls().length;
  for (const [body, code] of probeBad) {
    const r = await probePost('/api/probe/light', body);
    assert.equal(r.status, code, JSON.stringify(body) + ' ' + JSON.stringify(r.body));
  }
  assert.equal((await probePost('/api/probe/light', { dev: 0, light: 1 }, { 'Content-Type': 'text/plain' })).status, 415);
  assert.equal((await probePost('/api/probe/light', { dev: 0, light: 1 }, { Origin: 'https://evil.com' })).status, 403);
  assert.equal((await probePost('/api/probe/light', { dev: 0, light: 1 }, { Origin: 'null' })).status, 403);
  assert.equal((await probePost('/api/probe/off', {}, { Origin: 'https://evil.com' })).status, 403);
  assert.equal(calls().length, probeCallsBefore, 'rejected probe requests never touch the lights');
  pr = await probePost('/api/probe/off', {});
  assert.equal(pr.status, 200, JSON.stringify(pr.body));
  assert.equal(pr.body.ok, true);
  const afterOff = await status();
  assert.equal(afterOff.mode, 'idle');
  assert.equal(afterOff.frame.esc, '#000000');
  const ui = readFileSync(source('studio_ui.html'), 'utf8');
  for (const id of ['tab-adapter', 'adDevs', 'adLight', 'adOnly', 'adScanBtn', 'adKeyInput', 'adRows', 'stGpu']) assert.ok(ui.includes('id="' + id + '"'), 'UI missing ' + id);
  assert.ok(!ui.includes('5090'), 'UI must not hardcode a GPU model');
  console.log('PASS adapter probe info, light validation, local-only guard and lights off');
  await stop();

  for (const profile of ['g16_7630', 'aa18250', 'a51']) {
    await start(profile);
    await api('paint', { zones: { esc: '#654321' } });
    const startIndex = calls().length;
    const r = await preview();
    assert.ok(r.ok && r.restoredExit === 0, JSON.stringify(r));
    const cmds = calls().slice(startIndex);
    assert.equal(cmds.length, profile === 'g16_7630' ? 8 : 11);
    assert.ok(cmds.every(line => !line.includes('System.')));
    assert.match(cmds[0], /,70,78,92/);
    if (profile === 'g16_7630') assert.doesNotMatch(cmds.join(' '), /setone=1,|setzone=/);
    if (profile === 'aa18250') assert.match(cmds[0], /setone=1,119,70,78,92/);
    assert.equal((await status()).frame.esc, '#654321');
    console.log('PASS ' + profile + ' full preview and restore, ' + r.play.totalMs + ' ms');
    await stop();
  }
} catch (error) {
  console.error(logs.slice(-3000));
  throw error;
} finally {
  game.close();
  if (child && child.exitCode === null && child.pid) {
    const exited = once(child, 'close');
    child.kill();
    await exited;
  }
  assert.equal(dirname(resolve(dir)), resolve(tmpdir()));
  assert.match(basename(dir), /^studio-regression-[a-zA-Z0-9]{6}$/);
  rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
}
