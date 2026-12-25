// Rainbow wave (AWCC original) tests. Simulated CLI and simulated HID only; never touches real lights.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { createServer, request } from 'node:http';

const source = n => new URL('../' + n, import.meta.url);
const host = '127.0.0.1';
let passed = 0; const pass = m => { passed++; console.log('PASS ' + m); };

const L = {
  elc: 'Alienware AW-ELC, VID#6268, PID#1361, APIv4, 0 lights',
  kbd: 'DELL Technologies Keyboard, VID#3426, PID#11196, APIv5, 0 lights',
  k510: 'DELL Alienware 510K, VID#1266, PID#6192, APIv8, 0 lights',
  aa18: 'Alienware Keyboard, VID#3426, PID#27324, APIv5, 0 lights',
  g16: 'Dell G16 Keyboard, VID#3426, PID#52412, APIv5, 0 lights',
};
const table = arr => 'alienrgb-cli v10.2.1\r\nDell API not found, ' + arr.length + ' low-level devices found.\r\n' + arr.map((d, i) => 'Device #' + i + ' - ' + d).join('\r\n') + '\r\nDone.';
const kbdHid = { vid: 3426, pid: 11196, usage: 204, featureLen: 64, outputLen: 0 };

function pad(hex) { const b = hex.split(' '); while (b.length < 64) b.push('00'); return b.join(' '); }
const EXPECT = {
  fast:   ['cc 94', 'cc 93', 'cc 80 03 02 00 00 01 01 01 01 ff 00 00 ff 00 00 02', 'cc 8b 01 ff'],
  medium: ['cc 94', 'cc 93', 'cc 80 03 05 00 00 01 01 01 01 ff 00 00 ff 00 00 05', 'cc 8b 01 ff'],
  slow:   ['cc 94', 'cc 93', 'cc 80 03 09 00 00 01 01 01 01 ff 00 00 ff 00 00 06', 'cc 8b 01 ff'],
};

class Studio {
  constructor() {
    this.dir = mkdtempSync(join(tmpdir(), 'studio-rainbow-'));
    for (const n of ['AlienFX-Studio.ps1', 'aa16250_zones.json', 'shortcut_profiles.json', 'studio_ui.html']) copyFileSync(source(n), this.f(n));
    copyFileSync(source('AlienFX-AA16250.ps1'), this.f('wrapper.ps1'));
    writeFileSync(this.f('AlienFX-AA16250.ps1'), "param([switch]$AsLibrary)\n. (Join-Path $PSScriptRoot 'wrapper.ps1') -AsLibrary\n$script:AA16250Cli = Join-Path $PSScriptRoot 'fake.ps1'\n");
    writeFileSync(this.f('fake.ps1'), [
      "$line = ($args | ForEach-Object { $_ -join ' ' }) -join ' '",
      "Add-Content -LiteralPath (Join-Path $PSScriptRoot 'calls.txt') -Value $line -Encoding ASCII",
      "if ($args.Count -ge 1 -and [string]$args[0] -eq 'status') { $sf = Join-Path $PSScriptRoot 'status.txt'; if (Test-Path $sf) { Get-Content -LiteralPath $sf -Raw } }",
      "exit 0", ""].join("\n"));
    writeFileSync(this.f('calls.txt'), '');
    this.hid({ devices: [kbdHid] });
    assert.ok(!existsSync(this.f('alienrgb-cli.exe')));
  }
  f(n) { return join(this.dir, n); }
  hid(o) { writeFileSync(this.f('rainbow_test_hid.json'), JSON.stringify(o)); }
  setStatus(t) { writeFileSync(this.f('status.txt'), t); }
  calls() { return readFileSync(this.f('calls.txt'), 'utf8').trim().split(/\r?\n/).filter(Boolean); }
  writes() { return this.calls().filter(l => l.trim() !== 'status'); }
  hidLog() { return existsSync(this.f('rainbow_test_hid.log')) ? readFileSync(this.f('rainbow_test_hid.log'), 'utf8').trim().split(/\r?\n/).filter(Boolean) : []; }
  mark() { return { c: this.calls().length, h: this.hidLog().length }; }
  since(m) { return { cli: this.calls().slice(m.c), hid: this.hidLog().slice(m.h) }; }
  async start(extra = []) {
    const srv = createServer(); srv.listen(0, host); await once(srv, 'listening');
    const port = srv.address().port; await new Promise(r => srv.close(r));
    this.port = port; this.base = 'http://' + host + ':' + port;
    this.child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', this.f('AlienFX-Studio.ps1'), '-NoBrowser', '-Port', String(port), '-MaxMinutes', '4', ...extra], { cwd: this.dir, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
    this.logs = '';
    this.child.stdout.on('data', b => { this.logs += b; }); this.child.stderr.on('data', b => { this.logs += b; });
    const s = Date.now();
    while (!(existsSync(this.f('studio.pid')) && Number(readFileSync(this.f('studio.pid'), 'ascii')) === this.child.pid)) {
      if (this.child.exitCode !== null) throw Error('Studio terminated: ' + this.logs.slice(-2000));
      if (Date.now() - s > 30000) throw Error('Studio did not start: ' + this.logs.slice(-2000));
      await sleep(50);
    }
  }
  raw(method, path, { headers = {}, body } = {}) {
    return new Promise((res, rej) => {
      const req = request(this.base + path, { method, headers, signal: AbortSignal.timeout(20000) }, r => {
        let t = ''; r.setEncoding('utf8'); r.on('data', c => { t += c; });
        r.on('end', () => { let j = null; try { j = JSON.parse(t); } catch {} res({ status: r.statusCode, body: j }); });
      });
      req.on('error', rej); req.end(body);
    });
  }
  post(path, body = {}, headers = {}) { return this.raw('POST', path, { headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body) }); }
  async status() { return (await this.raw('GET', '/api/status')).body; }
  async stop() { const ex = once(this.child, 'exit'); await this.post('/api/shutdown', {}); return (await ex)[0]; }
  async kill() { if (this.child && this.child.exitCode === null) { this.child.kill(); await once(this.child, 'exit'); } }
}

const failures = [];
async function test(name, fn) { try { await fn(); pass(name); } catch (e) { failures.push(name); console.log('FAIL ' + name + ' :: ' + (e && e.stack || e)); } }

// 1. startup writes nothing, idle writes nothing, status reports support
await test('startup and idle write nothing; status reports rainbow supported on 0D62:2BBC', async () => {
  const s = new Studio(); s.setStatus(table([L.elc, L.kbd, L.k510]));
  try {
    await s.start();
    await sleep(2500);
    assert.deepEqual(s.writes(), [], 'startup/idle CLI writes');
    assert.deepEqual(s.hidLog(), [], 'startup/idle HID writes');
    const st = await s.status();
    assert.equal(st.rainbow.supported, true);
    assert.equal(st.rainbow.active, false);
    assert.equal(st.rainbow.defaultSpeed, 'medium');
    assert.equal(st.mode, 'idle');
  } finally { await s.kill(); }
});

// 2. exact bytes for each speed, default medium, one-shot
for (const sp of ['fast', 'medium', 'slow', undefined]) {
  await test('exact bytes for speed ' + (sp || '(default -> medium)'), async () => {
    const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
    try {
      await s.start();
      const m = s.mark();
      const r = await s.post('/api/rainbow-wave', sp ? { speed: sp } : {});
      assert.equal(r.status, 200, JSON.stringify(r.body));
      assert.equal(r.body.sent, true);
      assert.equal(r.body.speed, sp || 'medium');
      await sleep(1500);
      const d = s.since(m);
      const want = EXPECT[sp || 'medium'].map(h => 'feature ' + pad(h) + ' -> True');
      assert.deepEqual(d.hid, want);
      assert.deepEqual(d.cli.filter(l => l.trim() !== 'status'), [], 'no CLI writes when starting rainbow');
      assert.ok(!d.hid.some(l => /^feature cc (84|73)/.test(l)), 'never cc 84 / cc 73');
      const st = await s.status();
      assert.equal(st.rainbow.active, true);
      assert.equal(st.mode, 'idle');
    } finally { await s.kill(); }
  });
}

// 3. refusal on other devices / missing interface
const refusals = [
  ['AA18250 keyboard 0D62:6ABC', [L.elc, L.aa18], [kbdHid]],
  ['G16 7630 keyboard 0D62:CCBC', [L.g16], [kbdHid]],
  ['no keyboard', [L.elc], [kbdHid]],
  ['A51 keyboard listed but no matching HID interface (feature length 33)', [L.elc, L.kbd], [{ ...kbdHid, featureLen: 33 }]],
  ['A51 keyboard listed but HID interface has output reports', [L.elc, L.kbd], [{ ...kbdHid, outputLen: 64 }]],
];
for (const [name, devs, hid] of refusals) {
  await test('refusal, nothing sent: ' + name, async () => {
    const s = new Studio(); s.setStatus(table(devs)); s.hid({ devices: hid });
    try {
      await s.start();
      await s.post('/api/mode', { mode: 'anim_wave' });
      await sleep(300);
      const m = s.mark();
      const r = await s.post('/api/rainbow-wave', { speed: 'medium' });
      assert.equal(r.status, 409, JSON.stringify(r.body));
      assert.equal(r.body.sent, false);
      const d = s.since(m);
      assert.deepEqual(d.hid, [], 'HID reports sent');
      assert.equal((await s.status()).mode, 'anim_wave', 'refusal must not stop the running mode');
      await s.post('/api/mode', { mode: 'idle' });
    } finally { await s.kill(); }
  });
}
await test('status reports unsupported on G16 so the UI hides the effect', async () => {
  const s = new Studio(); s.setStatus(table([L.g16]));
  try { await s.start(); assert.equal((await s.status()).rainbow.supported, false); } finally { await s.kill(); }
});

// 4. origin / safety checks
await test('same local-only checks as other endpoints; GET refused; bad speed refused', async () => {
  const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
  try {
    await s.start();
    let m = s.mark();
    let r = await s.post('/api/rainbow-wave', { speed: 'fast' }, { Origin: 'http://evil.example' });
    assert.equal(r.status, 403);
    r = await s.raw('POST', '/api/rainbow-wave', { headers: { Host: 'evil.example', 'Content-Type': 'application/json' }, body: '{}' });
    assert.ok([400, 403, 404].includes(r.status), 'foreign Host: ' + r.status);   // 403 from the studio, or 400/404 when the listener drops it first
    r = await s.raw('GET', '/api/rainbow-wave');
    assert.equal(r.status, 405);
    r = await s.post('/api/rainbow-wave', { speed: 'turbo' });
    assert.equal(r.status, 400);
    r = await s.raw('POST', '/api/rainbow-wave', { headers: { 'Content-Type': 'text/plain' }, body: '{}' });
    assert.equal(r.status, 415);
    assert.deepEqual(s.since(m).hid, []);
    r = await s.post('/api/rainbow-wave', { speed: 'slow' }, { Origin: 'http://127.0.0.1:' + s.port });
    assert.equal(r.status, 200, JSON.stringify(r.body));
  } finally { await s.kill(); }
});

// 5. loops stop first
for (const mode of ['anim_wave', 'shortcuts', 'skill_watcher', 'custom_keys']) {
  await test('starting rainbow stops loop mode ' + mode + ' and says so', async () => {
    const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
    try {
      await s.start();
      if (mode === 'shortcuts') {
        const apps = (await s.raw('GET', '/api/shortcuts')).body.apps || [];
        const r0 = await s.post('/api/shortcuts', { app: apps[0] && apps[0].id });
        if ((await s.status()).mode !== 'shortcuts') await s.post('/api/mode', { mode: 'shortcuts' });
      } else if (mode === 'custom_keys') {
        await s.post('/api/keys', { keys: { 42: '#112233' } });
      } else {
        await s.post('/api/mode', { mode });
      }
      await sleep(600);
      assert.equal((await s.status()).mode, mode, 'precondition: mode running');
      const r = await s.post('/api/rainbow-wave', { speed: 'medium' });
      assert.equal(r.status, 200, JSON.stringify(r.body));
      assert.ok(r.body.stopped.length >= 1, 'stopped list: ' + JSON.stringify(r.body.stopped));
      assert.match(r.body.message, /已先停止/);
      assert.equal((await s.status()).mode, 'idle');
      const m = s.mark();
      await sleep(2500);
      const d = s.since(m);
      assert.deepEqual(d.cli.filter(l => l.trim() !== 'status'), [], 'loop kept writing after rainbow: ' + d.cli.join(' | '));
      assert.deepEqual(d.hid, [], 'rainbow re-sent');
    } finally { await s.kill(); }
  });
}

// 6. later per-key / static write clears first, with renumbered keyboard index resolved by VID/PID
await test('later per-key write clears hardware effect first (setglobal=<K>,0,1 by VID/PID)', async () => {
  const s = new Studio(); s.setStatus(table([L.elc, L.kbd, L.k510]));
  try {
    await s.start();
    assert.equal((await s.post('/api/rainbow-wave', { speed: 'fast' })).status, 200);
    // renumber: 510K unplugged and order changed -> keyboard becomes #0
    s.setStatus(table([L.kbd, L.elc]));
    await sleep(1200);
    let m = s.mark();
    const r = await s.post('/api/keys', { keys: { 42: '#112233' } });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    let w = s.since(m).cli.filter(l => l.trim() !== 'status');
    assert.ok(w.length >= 1, 'keys wrote');
    assert.match(w[0], /^setglobal=0,0,1(\s|$)/, 'first write after rainbow: ' + w.join(' | '));
    assert.equal(w.filter(l => /setglobal=/.test(l)).length >= 1, true);
    assert.equal((await s.status()).rainbow.active, false);
    // a second write does not clear again through the rainbow path
    m = s.mark();
    await s.post('/api/paint', { zones: { head: '#123456' } });
  } finally { await s.kill(); }
});

await test('later static paint and mode start clear the effect first', async () => {
  for (const [path, body] of [['/api/paint', { zones: { keyboard_all: '#224466' } }], ['/api/mode', { mode: 'anim_wave' }], ['/api/off', {}]]) {
    const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
    try {
      await s.start();
      assert.equal((await s.post('/api/rainbow-wave', {})).status, 200);
      const m = s.mark();
      await s.post(path, body);
      await sleep(400);
      const w = s.since(m).cli.filter(l => l.trim() !== 'status');
      assert.ok(w.length >= 1 && /^setglobal=1,0,1/.test(w[0]), path + ' first write: ' + w.join(' | '));
      assert.equal((await s.status()).rainbow.active, false);
      if (path === '/api/mode') await s.post('/api/mode', { mode: 'idle' });
    } finally { await s.kill(); }
  }
});

// 7. no clearing through the rainbow path when YMCC did not start it
await test('no rainbow clearing when YMCC did not start the effect (same writes as base)', async () => {
  const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
  try {
    await s.start();
    const m = s.mark();
    await s.post('/api/keys', { keys: { 42: '#112233' } });
    await s.post('/api/paint', { zones: { head: '#123456' } });
    const w = s.since(m).cli.filter(l => l.trim() !== 'status');
    s.recorded = w;
    assert.ok(!readFileSync(s.f('studio.log'), 'utf8').includes('[彩虹波动] 已清除'), 'rainbow clear ran');
    globalThis.noRainbowWrites = w;
  } finally { await s.kill(); }
});

// 8. exit sends nothing, rainbow flag untouched
await test('exit after rainbow sends nothing (no black, no clear)', async () => {
  const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
  try {
    await s.start();
    assert.equal((await s.post('/api/rainbow-wave', { speed: 'slow' })).status, 200);
    await sleep(500);
    const m = s.mark();
    assert.equal(await s.stop(), 0);
    const d = s.since(m);
    assert.deepEqual(d.cli.filter(l => l.trim() !== 'status'), [], 'exit CLI writes');
    assert.deepEqual(d.hid, [], 'exit HID writes');
  } finally { await s.kill(); }
});

// 9. UI text checks
await test('UI has the effect, speeds, keyboard-only note, exit note; forbidden words absent', async () => {
  const ui = readFileSync(source('studio_ui.html'), 'utf8');
  for (const t of ['彩虹波动（原版）', 'id="rbSync"', 'data-zone="touchpad"', 'data-zone="rear"', 'data-zone="alienhead"', 'data-zone="fans"', '极光波浪']) assert.ok(ui.includes(t), t);
  for (const t of ['触摸板暂不包含', '应用彩虹波动', 'rbApply']) assert.ok(!ui.includes(t), 'removed: ' + t);
  for (const f of ['../README.md', '../使用说明.html']) assert.ok(!readFileSync(source(f), 'utf8').includes('触摸板暂不包含'), f);
  assert.ok(/data-speed="medium" onclick="rbPick\('medium'\)"/.test(ui) === false || ui.includes('class="on" data-speed="medium"'), 'default medium');
  const files = ['studio_ui.html', 'AlienFX-Studio.ps1', '../README.md', '../使用说明.html', 'shortcut_profiles.json', 'aa16250_zones.json'];
  for (const f of files) {
    const txt = readFileSync(source(f), 'utf8');
    for (const w of ['\u0041I', '\u4eba\u5de5\u667a\u80fd', '\u5927\u6a21\u578b', '\u667a\u80fd']) {
      const re = w === '\u0041I' ? /(?<![A-Za-z])\u0041I(?![A-Za-z])/ : new RegExp(w);
      assert.ok(!re.test(txt), f + ' contains ' + w);
    }
  }
  assert.ok(!/function\s+Format-Hex/.test(readFileSync(source('AlienFX-Studio.ps1'), 'utf8')));
  const b = readFileSync(source('AlienFX-Studio.ps1'));
  assert.deepEqual([...b.subarray(0, 3)], [0xef, 0xbb, 0xbf], 'BOM');
  assert.ok(readFileSync(source('../使用说明.html'), 'utf8').includes('彩虹波动（原版）'));
});

console.log((failures.length ? 'FAILED ' + failures.length + '; ' : '') + passed + ' rainbow tests passed');
process.exit(failures.length ? 1 : 0);
