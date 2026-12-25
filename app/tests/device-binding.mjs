// Device renumbering / extra peripherals / missing devices. Simulated CLI only; never touches real lights.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, basename, join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { request } from 'node:http';

const dir = mkdtempSync(join(tmpdir(), 'studio-devbind-'));
const file = n => join(dir, n);
const source = n => new URL('../' + n, import.meta.url);
const calls = () => existsSync(file('calls.txt')) ? readFileSync(file('calls.txt'), 'utf8').trim().split(/\r?\n/).filter(Boolean) : [];
const statusReads = () => calls().filter(l => l.trim() === 'status').length;
const writes = () => calls().filter(l => l.trim() !== 'status');
const setStatus = t => writeFileSync(file('status.txt'), t);
let child, base, logs = '';
const host = '127.0.0.1';

const L = {
  elc: 'Alienware AW-ELC, VID#6268, PID#1361, APIv4, 0 lights',
  kbd: 'DELL Technologies Keyboard, VID#3426, PID#11196, APIv5, 0 lights',
  k510: 'DELL Alienware 510K, VID#1266, PID#6192, APIv8, 0 lights',
  m610: 'DELL Alienware 610M, VID#1121, PID#20160, APIv7, 0 lights',
  mon: 'HID Device, VID#6268, PID#4128, APIv4, 0 lights',   // 显示器 USB HID：A51 真机 PnP 实测 VID_187C&PID_1020，alienrgb-cli 未列出它（模拟它被列出的情形）
  monNamed: 'Alienware AW3226Q Monitor, VID#6268, PID#4128, APIv4, 0 lights', // 模拟：名称含 Alienware 的显示器
};
const table = arr => 'alienrgb-cli v10.2.1\r\nDell API not found, ' + arr.length + ' low-level devices found.\r\n' + arr.map((d, i) => `Device #${i} - ${d}`).join('\r\n') + '\r\nDone.';

function raw(method, path, { headers = {}, body } = {}) {
  return new Promise((res, rej) => {
    const req = request(base + path, { method, headers, signal: AbortSignal.timeout(15000) }, r => {
      let t = ''; r.setEncoding('utf8'); r.on('data', c => t += c);
      r.on('end', () => { let j = null; try { j = JSON.parse(t); } catch {} res({ status: r.statusCode, body: j }); });
    });
    req.on('error', rej); req.end(body);
  });
}
async function api(path, data) {
  const o = { signal: AbortSignal.timeout(15000) };
  if (data !== undefined) Object.assign(o, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) });
  const r = await fetch(base + path, o); const b = await r.json();
  assert.equal(r.status, 200, path + ' ' + JSON.stringify(b)); return b;
}
const probe = (path, body) => raw('POST', path, { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
async function waitFor(check, timeout = 10000) {
  const s = Date.now();
  while (Date.now() - s < timeout) { if (child.exitCode !== null) throw Error('Studio terminated');
    const r = await check(); if (r) return r; await sleep(40); }
  throw Error('timeout');
}
async function start() {
  const { createServer } = await import('node:net');
  const srv = createServer(); srv.listen(0, host); await once(srv, 'listening');
  const port = srv.address().port; await new Promise(r => srv.close(r));
  base = 'http://' + host + ':' + port;
  child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', file('AlienFX-Studio.ps1'),
    '-NoBrowser', '-Port', String(port), '-MaxMinutes', '3'], { cwd: dir, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
  child.stdout.on('data', b => { logs += b; }); child.stderr.on('data', b => { logs += b; });
  await waitFor(() => existsSync(file('studio.pid')) && Number(readFileSync(file('studio.pid'), 'ascii')) === child.pid);
}
async function stop() { const ex = once(child, 'exit'); await api('/api/shutdown', {}); await ex; child = null; }
const hw = async () => (await api('/api/status')).hardware;
const devsIn = lines => [...lines.join(' ').matchAll(/set(?:one|global)=(\d+),/g)].map(m => Number(m[1]));
let passed = 0; const pass = m => { passed++; console.log('PASS ' + m); };

try {
  for (const n of ['AlienFX-Studio.ps1', 'aa16250_zones.json', 'shortcut_profiles.json']) copyFileSync(source(n), file(n));
  copyFileSync(source('AlienFX-AA16250.ps1'), file('wrapper.ps1'));
  writeFileSync(file('AlienFX-AA16250.ps1'), `param([switch]$AsLibrary)\n. (Join-Path $PSScriptRoot 'wrapper.ps1') -AsLibrary\n$script:AA16250Cli = Join-Path $PSScriptRoot 'fake.ps1'\n`);
  writeFileSync(file('fake.ps1'), `$line = ($args | ForEach-Object { $_ -join ' ' }) -join ' '\nAdd-Content -LiteralPath (Join-Path $PSScriptRoot 'calls.txt') -Value $line -Encoding ASCII\nif ($args.Count -ge 1 -and [string]$args[0] -eq 'status') { $sf = Join-Path $PSScriptRoot 'status.txt'; if (Test-Path $sf) { Get-Content -LiteralPath $sf -Raw } }\nexit 0\n`);
  writeFileSync(file('calls.txt'), '');

  // 1. startup order as at 13:10 on A51: ELC #0, keyboard #1, 510K #2, 610M #3
  setStatus(table([L.elc, L.kbd, L.k510, L.m610]));
  await start();
  let h = await hw();
  assert.deepEqual([h.device_profile, h.chassis_dev, h.kbd_dev], ['a51', 0, 1]);
  pass('startup binds AW-ELC #0 and keyboard #1 with 510K/610M attached');

  // 2. renumber like 14:07 (610M moved to #0): ELC #1, keyboard #2, 510K #3
  setStatus(table([L.m610, L.elc, L.kbd, L.k510]));
  await sleep(1100);
  let before = writes().length;
  await api('/api/paint', { zones: { all: '#123456' } });
  let w = writes().slice(before);
  let d = devsIn(w);
  assert.ok(d.length > 50, 'paint writes lights');
  assert.ok(d.every(x => x === 1 || x === 2), 'writes only to ELC #1 / keyboard #2: ' + w.join(' | '));
  assert.ok(d.includes(1) && d.includes(2));
  h = await hw();
  assert.deepEqual([h.chassis_dev, h.kbd_dev], [1, 2]);
  pass('reorder after 610M reconnect rebinds chassis #1 / keyboard #2 before writing');

  // 3. animation frames also follow rebound numbers
  await api('/api/mode', { mode: 'anim_wave' });
  await sleep(600);
  setStatus(table([L.elc, L.kbd, L.k510, L.m610]));   // back to original order
  await sleep(1500);
  before = writes().length;
  await sleep(800);
  w = writes().slice(before);
  d = devsIn(w);
  assert.ok(d.length > 0, 'animation writes');
  assert.ok(d.every(x => x === 0 || x === 1), 'animation writes only #0/#1: ' + w.slice(-3).join(' | '));
  h = await hw();
  assert.deepEqual([h.chassis_dev, h.kbd_dev], [0, 1]);
  await api('/api/mode', { mode: 'idle' });
  pass('animation rebinds when order returns to ELC #0 / keyboard #1');

  // 4. monitor USB + 5 devices, simulated: 610M #0, monitor #1, ELC #2, keyboard #3, 510K #4
  setStatus(table([L.m610, L.mon, L.elc, L.kbd, L.k510]));
  await sleep(1100);
  before = writes().length;
  await api('/api/paint', { zones: { all: '#223344' } });
  d = devsIn(writes().slice(before));
  assert.ok(d.length > 50 && d.every(x => x === 2 || x === 3), 'five devices: ' + d.join(','));
  h = await hw();
  assert.deepEqual([h.chassis_dev, h.kbd_dev], [2, 3]);
  pass('simulated 5 devices incl. monitor USB HID: binds ELC #2 / keyboard #3, never writes monitor/510K/610M');

  // 5. monitor with Alienware in its name at #0, ELC absent -> chassis writes stop, no fallback to 0
  setStatus(table([L.monNamed, L.m610, L.kbd, L.k510]));
  await sleep(1100);
  before = writes().length;
  await api('/api/paint', { zones: { all: '#334455' } });
  w = writes().slice(before);
  d = devsIn(w);
  assert.ok(d.length > 10 && d.every(x => x === 2), 'ELC missing: only keyboard #2: ' + w.join(' | '));
  h = await hw();
  assert.deepEqual([h.chassis_dev, h.kbd_dev], [-1, 2]);
  pass('chassis missing: chassis writes skipped, no fallback to device 0');

  // 6. keyboard missing -> keyboard writes stop; voice path too
  setStatus(table([L.m610, L.elc, L.k510]));
  await sleep(1100);
  before = writes().length;
  await api('/api/paint', { zones: { all: '#445566' } });
  await raw('POST', '/api/voice', { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ text: '外星蓝' }) });
  w = writes().slice(before);
  d = devsIn(w);
  assert.ok(d.length > 5 && d.every(x => x === 1), 'keyboard missing: only ELC #1: ' + w.join(' | '));
  h = await hw();
  assert.equal(h.kbd_dev, -1);
  pass('keyboard missing: keyboard writes skipped for paint and voice');

  // 7. death preview uses current numbers and skips missing devices
  setStatus(table([L.m610, L.k510, L.elc, L.kbd]));
  await sleep(1100);
  before = writes().length;
  const dp = await api('/api/death-preview', {});
  assert.ok(dp.ok, JSON.stringify(dp));
  w = writes().slice(before);
  d = devsIn(w);
  assert.ok(w.length >= 8 && d.every(x => x === 2 || x === 3), 'death preview: ' + w.join(' | '));
  pass('death preview writes only ELC #2 / keyboard #3 after reorder');

  // 8. probe: refuse peripherals, allow internal devices, remap previously lit probe lights
  setStatus(table([L.m610, L.elc, L.kbd, L.k510]));
  before = writes().length;
  let pr = await probe('/api/probe/light', { dev: 0, light: 5, color: '#00FFFF' });
  assert.equal(pr.status, 400, JSON.stringify(pr.body));
  pr = await probe('/api/probe/light', { dev: 3, light: 5, color: '#00FFFF' });
  assert.equal(pr.status, 400, JSON.stringify(pr.body));
  pr = await probe('/api/probe/light', { dev: 9, light: 5, color: '#00FFFF' });
  assert.equal(pr.status, 400, JSON.stringify(pr.body));
  assert.equal(writes().slice(before).filter(l => /set(?:one|global)=(0|3|9),/.test(l)).length, 0, 'no writes to peripherals: ' + writes().slice(before).join(' | '));
  pr = await probe('/api/probe/light', { dev: 2, light: 7, color: '#00FFFF', clearOthers: false });
  assert.equal(pr.status, 200, JSON.stringify(pr.body));
  assert.match(writes().slice(-1)[0], /setone=2,7,0,255,255/);
  pass('probe refuses 610M #0, 510K #3 and absent #9, allows keyboard #2');

  // keyboard moves #2 -> #1 (610M unplugged): probe off must clear light 7 at new index #1, not old #2
  setStatus(table([L.elc, L.kbd, L.k510]));
  before = writes().length;
  pr = await probe('/api/probe/off', {});
  assert.equal(pr.status, 200, JSON.stringify(pr.body));
  w = writes().slice(before);
  assert.ok(w.some(l => /setone=1,7,0,0,0/.test(l)), 'probe off clears keyboard at new index: ' + w.join(' | '));
  assert.ok(!devsIn(w).includes(2), 'probe off never writes old index #2 (now 510K): ' + w.join(' | '));
  pass('probe off remaps previously lit light to the keyboard new index');

  // 9. status polling does not run status on every call (throttled)
  let s0 = statusReads();
  for (let i = 0; i < 10; i++) await api('/api/status');
  let s1 = statusReads();
  assert.ok(s1 - s0 <= 2, 'throttled status reads: ' + (s1 - s0));
  pass('device re-check is throttled (' + (s1 - s0) + ' status reads for 10 polls)');

  await stop();
  console.log('ALL ' + passed + ' device-binding tests passed');
} catch (e) {
  console.error(logs.slice(-4000));
  throw e;
} finally {
  if (child && child.exitCode === null && child.pid) { const ex = once(child, 'close'); child.kill(); await ex; }
  assert.equal(dirname(resolve(dir)), resolve(tmpdir()));
  assert.match(basename(dir), /^studio-devbind-[a-zA-Z0-9]{6}$/);
  rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
}
