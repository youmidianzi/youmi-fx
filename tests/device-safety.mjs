// Regression tests for device identification / failed device reads / honest write results / probe leftovers.
// Simulated CLI only (fake.ps1 replacing alienrgb-cli). Never touches real lights.
// Usage: node tests/device-safety.mjs [packageDir]   (packageDir defaults to the parent of tests/)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, basename, join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { createServer } from 'node:net';
import { request as httpRequest } from 'node:http';
import { fileURLToPath } from 'node:url';

const pkg = resolve(process.argv[2] || join(dirname(fileURLToPath(import.meta.url)), '..'));
const only = process.env.ONLY || '';
const src = n => join(pkg, n);
const host = '127.0.0.1';

const L = {
  elc: 'Alienware AW-ELC, VID#6268, PID#1361, APIv4, 0 lights',
  kbd: 'DELL Technologies Keyboard, VID#3426, PID#11196, APIv5, 0 lights',
  k510: 'DELL Alienware 510K, VID#1266, PID#6192, APIv8, 0 lights',
  m610: 'DELL Alienware 610M, VID#1121, PID#20160, APIv7, 0 lights',
  usb: 'USB Keyboard, VID#1133, PID#49999, APIv5, 0 lights',
  dellOther: 'DELL Keyboard, VID#3426, PID#4660, APIv5, 0 lights',
  unknown: 'Unknown RGB Controller, VID#4660, PID#22136, APIv5, 0 lights',
};
const table = arr => 'alienrgb-cli v10.2.1\r\nDell API not found, ' + arr.length + ' low-level devices found.\r\n' + arr.map((d, i) => 'Device #' + i + ' - ' + d).join('\r\n') + '\r\nDone.';

function makeDir() {
  const dir = mkdtempSync(join(tmpdir(), 'studio-devsafe-'));
  for (const n of ['AlienFX-Studio.ps1', 'aa16250_zones.json', 'shortcut_profiles.json', 'studio_ui.html']) copyFileSync(src(n), join(dir, n));
  copyFileSync(src('AlienFX-AA16250.ps1'), join(dir, 'wrapper.ps1'));
  writeFileSync(join(dir, 'AlienFX-AA16250.ps1'), "param([switch]$AsLibrary)\n. (Join-Path $PSScriptRoot 'wrapper.ps1') -AsLibrary\n$script:AA16250Cli = Join-Path $PSScriptRoot 'fake.ps1'\n");
  writeFileSync(join(dir, 'fake.ps1'), [
    "$line = ($args | ForEach-Object { $_ -join ' ' }) -join ' '",
    "Add-Content -LiteralPath (Join-Path $PSScriptRoot 'calls.txt') -Value $line -Encoding ASCII",
    "if ($args.Count -ge 1 -and [string]$args[0] -eq 'status') {",
    "  $mf = Join-Path $PSScriptRoot 'mode.txt'",
    "  $mode = if (Test-Path $mf) { (Get-Content -LiteralPath $mf -Raw).Trim() } else { 'ok' }",
    "  switch ($mode) {",
    "    'empty' { exit 0 }",
    "    'garbage' { 'something unexpected'; exit 0 }",
    "    'error' { 'fake cli: cannot open device'; exit 3 }",
    "    'nonzero' { $sf = Join-Path $PSScriptRoot 'status.txt'; if (Test-Path $sf) { Get-Content -LiteralPath $sf -Raw }; exit 5 }",
    "    'hang' { Start-Sleep -Seconds 60; exit 0 }",
    "    default { $sf = Join-Path $PSScriptRoot 'status.txt'; if (Test-Path $sf) { Get-Content -LiteralPath $sf -Raw } }",
    "  }",
    "  exit 0",
    "}",
    "$ff = Join-Path $PSScriptRoot 'failwrite.txt'",
    "$fp = ''; if (Test-Path $ff) { $fp = [IO.File]::ReadAllText($ff).Trim() }",
    "if ($fp -and $line -match $fp) { 'simulated write failure'; exit 42 }",
    "exit 0",
    ""].join("\n"));
  writeFileSync(join(dir, 'calls.txt'), '');
  assert.ok(!existsSync(join(dir, 'alienrgb-cli.exe')), 'real CLI must not be present in test dir');
  return dir;
}

class Studio {
  constructor(dir) { this.dir = dir; this.logs = ''; }
  f(n) { return join(this.dir, n); }
  calls() { return existsSync(this.f('calls.txt')) ? readFileSync(this.f('calls.txt'), 'utf8').trim().split(/\r?\n/).filter(Boolean) : []; }
  writes() { return this.calls().filter(l => l.trim() !== 'status'); }
  setStatus(t) { writeFileSync(this.f('status.txt'), t); }
  setMode(m) { writeFileSync(this.f('mode.txt'), m); }
  setFailWrite(p) { writeFileSync(this.f('failwrite.txt'), p); }
  async start(extra = []) {
    const srv = createServer(); srv.listen(0, host); await once(srv, 'listening');
    const port = srv.address().port; await new Promise(r => srv.close(r));
    assert.notEqual(port, 18751);
    this.base = 'http://' + host + ':' + port;
    this.child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', this.f('AlienFX-Studio.ps1'),
      '-NoBrowser', '-Port', String(port), '-MaxMinutes', '4', ...extra], { cwd: this.dir, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
    this.child.stdout.on('data', b => { this.logs += b; }); this.child.stderr.on('data', b => { this.logs += b; });
    const s = Date.now();
    while (!(existsSync(this.f('studio.pid')) && Number(readFileSync(this.f('studio.pid'), 'ascii')) === this.child.pid)) {
      if (this.child.exitCode !== null) throw Error('Studio terminated: ' + this.logs.slice(-2000));
      if (Date.now() - s > 20000) throw Error('Studio start timeout');
      await sleep(40);
    }
  }
  raw(method, path, body) {
    return new Promise((res, rej) => {
      const req = httpRequest(this.base + path, { method, headers: body === undefined ? {} : { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(90000) }, r => {
        let t = ''; r.setEncoding('utf8'); r.on('data', c => t += c);
        r.on('end', () => { let j = null; try { j = JSON.parse(t); } catch {} res({ status: r.statusCode, body: j, text: t }); });
      });
      req.on('error', rej); if (body !== undefined) req.end(typeof body === 'string' ? body : JSON.stringify(body)); else req.end();
    });
  }
  async hw() { return (await this.raw('GET', '/api/status')).body.hardware; }
  async stop() {
    if (!this.child || this.child.exitCode !== null) return;
    const ex = once(this.child, 'exit');
    try { await this.raw('POST', '/api/shutdown', {}); } catch {}
    await Promise.race([ex, sleep(15000)]);
    if (this.child.exitCode === null) { this.child.kill(); await sleep(500); }
  }
  cleanup() {
    assert.equal(dirname(resolve(this.dir)), resolve(tmpdir()));
    assert.match(basename(this.dir), /^studio-devsafe-[a-zA-Z0-9]{6}$/);
    rmSync(this.dir, { recursive: true, force: true, maxRetries: 3 });
  }
}
const devsIn = lines => [...lines.join(' ').matchAll(/set(?:one|global|zone|all)=(\d+),/g)].map(m => Number(m[1]));
const lightCount = lines => [...lines.join(' ').matchAll(/setone=/g)].length;

const results = [];
async function scenario(name, fn) {
  if (only && !name.startsWith(only)) return;
  const st = new Studio(makeDir());
  try { await fn(st); results.push({ name, ok: true }); console.log('PASS ' + name); }
  catch (e) { results.push({ name, ok: false }); console.log('FAIL ' + name + ' :: ' + String(e.message || e).split('\n').slice(0, 6).join(' | ')); if (process.env.VERBOSE) console.log(st.logs.slice(-3000)); }
  finally { await st.stop(); st.cleanup(); }
}

// ---------- 1. generic USB keyboard must not be treated as the internal keyboard ----------
for (const [label, dev] of [['generic USB keyboard', L.usb], ['0D62 keyboard with unlisted PID', L.dellOther]]) {
  await scenario('1 external keyboard not bound: ' + label, async st => {
    st.setStatus(table([dev]));
    await st.start();
    const h = await st.hw();
    const before = st.writes().length;
    const r = await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
    const w = st.writes().slice(before);
    assert.equal(w.length, 0, 'wrote ' + lightCount(w) + ' lights to external keyboard: ' + w.join(' | ').slice(0, 300) + ' ; binding kbd=' + h.kbd_dev + ' chassis=' + h.chassis_dev);
    assert.equal(h.kbd_dev, -1, 'kbd_dev should be -1, got ' + h.kbd_dev);
    assert.equal(r.body.ok, false, 'paint should report failure: ' + JSON.stringify(r.body));
  });
}
await scenario('1 external keyboard + AW-ELC: chassis only, partial reported', async st => {
  st.setStatus(table([L.elc, L.usb]));
  await st.start();
  const before = st.writes().length;
  const r = await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
  const d = devsIn(st.writes().slice(before));
  assert.ok(!d.includes(1), 'wrote to external keyboard #1: ' + d.join(','));
  assert.notEqual(r.body.ok, true, 'partial (keyboard missing) must not be reported as plain success: ' + JSON.stringify(r.body));
});
await scenario('1 normal A51 devices still bound and written', async st => {
  st.setStatus(table([L.k510, L.elc, L.kbd, L.m610]));
  await st.start();
  const h = await st.hw();
  assert.deepEqual([h.device_profile, h.chassis_dev, h.kbd_dev], ['a51', 1, 2]);
  const before = st.writes().length;
  const r = await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
  assert.equal(r.body.ok, true, JSON.stringify(r.body));
  assert.equal(r.body.lights, 133);
  assert.ok(devsIn(st.writes().slice(before)).every(x => x === 1 || x === 2));
});

// ---------- 2. failed device list read must not keep old numbers ----------
for (const mode of ['error', 'empty', 'garbage', 'nonzero']) {
  await scenario('2 failed read blocks writes: ' + mode, async st => {
    st.setStatus(table([L.elc, L.kbd]));
    await st.start();
    let r = await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
    assert.equal(r.body.ok, true, JSON.stringify(r.body));
    st.setMode(mode);
    await sleep(1200);
    const before = st.writes().length;
    r = await st.raw('POST', '/api/paint', { zones: { all: '#654321' } });
    let w = st.writes().slice(before);
    assert.equal(w.length, 0, 'paint wrote ' + lightCount(w) + ' lights after failed status read: ' + w.join(' | ').slice(0, 300));
    assert.equal(r.body.ok, false, 'paint should report failure: ' + JSON.stringify(r.body));
    await st.raw('POST', '/api/mode', { mode: 'anim_wave' });
    await sleep(1500);
    w = st.writes().slice(before);
    assert.equal(w.length, 0, 'animation wrote after failed status read: ' + w.join(' | ').slice(0, 300));
    await st.raw('POST', '/api/mode', { mode: 'idle' });
    st.setMode('ok');
    await sleep(1200);
    const b2 = st.writes().length;
    r = await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
    w = st.writes().slice(b2);
    assert.equal(r.body.ok, true, 'should recover after status works again: ' + JSON.stringify(r.body));
    assert.ok(lightCount(w) > 50 && devsIn(w).every(x => x === 0 || x === 1), 'recovered writes: ' + w.join(' | ').slice(0, 200));
  });
}
await scenario('2 failed read: all-off does not write old numbers and reports failure', async st => {
  st.setStatus(table([L.elc, L.kbd]));
  await st.start();
  await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
  st.setMode('error');
  await sleep(1200);
  const before = st.writes().length;
  const r = await st.raw('POST', '/api/off', {});
  const w = st.writes().slice(before);
  assert.equal(w.length, 0, 'off wrote after failed status read: ' + w.join(' | ').slice(0, 300));
  assert.equal(r.body.ok, false, 'off should report failure: ' + JSON.stringify(r.body));
});
await scenario('2 failed read: exit cleanup does not write old numbers', async st => {
  st.setStatus(table([L.elc, L.kbd]));
  await st.start();
  await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
  st.setMode('empty');
  await sleep(1200);
  const before = st.writes().length;
  await st.stop();
  const w = st.writes().slice(before);
  assert.equal(w.length, 0, 'exit wrote after failed status read: ' + w.join(' | ').slice(0, 300));
});

// ---------- 3. no device: must not report success ----------
await scenario('3 no devices: light endpoints return ok=false', async st => {
  st.setStatus(table([]));
  await st.start();
  const bad = [];
  for (const [path, body] of [['/api/paint', { zones: { all: '#123456' } }], ['/api/off', {}],
    ['/api/keys', { keys: { 42: '#112233' } }], ['/api/trigger', { name: 'x' }], ['/api/voice', { text: '外星蓝' }],
    ['/api/voice', { text: '关灯' }], ['/api/death-preview', {}]]) {
    const before = st.writes().length;
    const r = await st.raw('POST', path, body);
    const w = st.writes().slice(before);
    const wrote = lightCount(w);
    const ok = r.body && r.body.ok;
    console.log('   ' + path + ' ' + JSON.stringify(body) + ' -> status=' + r.status + ' ok=' + ok + ' lights=' + (r.body && r.body.lights) + ' wrote=' + wrote + ' error=' + (r.body && r.body.error));
    if (wrote === 0 && ok !== false) bad.push(path + ' ' + JSON.stringify(body) + ' ok=' + ok);
    if (path === '/api/death-preview') await sleep(300);
  }
  assert.equal(bad.length, 0, 'reported success with 0 lights written: ' + bad.join('; '));
});

// ---------- 4. probe-lit lights must be cleared by normal all-off ----------
await scenario('4 probe-lit unknown light cleared by /api/off', async st => {
  st.setStatus(table([L.elc, L.kbd, L.unknown]));
  await st.start();
  let r = await st.raw('POST', '/api/probe/light', { dev: 2, light: 5, color: '#00FFFF', clearOthers: false });
  assert.equal(r.status, 200, 'probe light: ' + JSON.stringify(r.body));
  assert.ok(st.writes().some(l => /setone=2,5,0,255,255/.test(l)), 'probe lit unknown light');
  let before = st.writes().length;
  await st.raw('POST', '/api/paint', { zones: { all: '#123456' } });
  assert.ok(!devsIn(st.writes().slice(before)).includes(2), 'paint wrote unknown device');
  before = st.writes().length;
  r = await st.raw('POST', '/api/off', {});
  const w = st.writes().slice(before);
  assert.ok(w.some(l => /setone=2,5,0,0,0/.test(l)), '/api/off did not clear probe light 2:5; ok=' + (r.body && r.body.ok) + ' writes: ' + w.join(' | ').slice(0, 200));
});
await scenario('4 renumbered probe light cleared by VID/PID, failed clear keeps record', async st => {
  st.setStatus(table([L.elc, L.kbd, L.unknown]));
  await st.start();
  let r = await st.raw('POST', '/api/probe/light', { dev: 2, light: 5, color: '#00FFFF', clearOthers: false });
  assert.equal(r.status, 200, 'probe light: ' + JSON.stringify(r.body));
  st.setStatus(table([L.unknown, L.elc, L.kbd]));
  await sleep(1200);
  st.setFailWrite('setone=0,5,0,0,0');
  let before = st.writes().length;
  r = await st.raw('POST', '/api/off', {});
  let w = st.writes().slice(before);
  assert.ok(w.some(l => /setone=0,5,0,0,0/.test(l)), 'clear should target unknown device at new index #0: ' + w.join(' | ').slice(0, 300));
  assert.equal(r.body.ok, false, 'failed clear must be reported: ' + JSON.stringify(r.body));
  st.setFailWrite('');
  before = st.writes().length;
  r = await st.raw('POST', '/api/off', {});
  w = st.writes().slice(before);
  assert.ok(w.some(l => /setone=0,5,0,0,0/.test(l)), 'record must be kept after failed clear: ' + w.join(' | ').slice(0, 300));
  assert.equal(r.body.ok, true, JSON.stringify(r.body));
  before = st.writes().length;
  await st.raw('POST', '/api/off', {});
  w = st.writes().slice(before);
  assert.ok(!w.some(l => /setone=0,5,0,0,0/.test(l)), 'record should be dropped after successful clear: ' + w.join(' | ').slice(0, 300));
});

const failed = results.filter(r => !r.ok);
console.log('SUMMARY ' + (results.length - failed.length) + '/' + results.length + ' passed (package ' + pkg + ')');
process.exitCode = failed.length ? 1 : 0;
