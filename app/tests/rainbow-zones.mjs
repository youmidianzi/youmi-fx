// Per-zone rainbow wave (AWCC original) tests. Simulated CLI and simulated HID only; never touches real lights.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';
import { createServer, request } from 'node:http';

const source = n => new URL('../' + n, import.meta.url);
const REF = fileURLToPath(new URL('./rainbow-zones-ref/', import.meta.url));
const host = '127.0.0.1';
let passed = 0; const pass = m => { passed++; console.log('PASS ' + m); };
const failures = [];
async function test(name, fn) { try { await fn(); pass(name); } catch (e) { failures.push(name); console.log('FAIL ' + name + ' :: ' + (e && e.stack || e)); } }

const L = {
  elc: 'Alienware AW-ELC, VID#6268, PID#1361, APIv4, 0 lights',
  kbd: 'DELL Technologies Keyboard, VID#3426, PID#11196, APIv5, 0 lights',
  aa18: 'Alienware Keyboard, VID#3426, PID#27324, APIv5, 0 lights',
  g16: 'Dell G16 Keyboard, VID#3426, PID#52412, APIv5, 0 lights',
};
const table = arr => 'alienrgb-cli v10.2.1\r\nDell API not found, ' + arr.length + ' low-level devices found.\r\n' + arr.map((d, i) => 'Device #' + i + ' - ' + d).join('\r\n') + '\r\nDone.';
const kbdHid = { vid: 3426, pid: 11196, usage: 204, featureLen: 64, outputLen: 0 };
const elcHid = { vid: 6268, pid: 1361, usage: 0, featureLen: 0, outputLen: 34 };

class Studio {
  constructor() {
    this.dir = mkdtempSync(join(tmpdir(), 'studio-zones-'));
    for (const n of ['AlienFX-Studio.ps1', 'aa16250_zones.json', 'shortcut_profiles.json', 'studio_ui.html']) copyFileSync(source(n), this.f(n));
    copyFileSync(source('AlienFX-AA16250.ps1'), this.f('wrapper.ps1'));
    writeFileSync(this.f('AlienFX-AA16250.ps1'), "param([switch]$AsLibrary)\n. (Join-Path $PSScriptRoot 'wrapper.ps1') -AsLibrary\n$script:AA16250Cli = Join-Path $PSScriptRoot 'fake.ps1'\n");
    writeFileSync(this.f('fake.ps1'), [
      "$line = ($args | ForEach-Object { $_ -join ' ' }) -join ' '",
      "Add-Content -LiteralPath (Join-Path $PSScriptRoot 'calls.txt') -Value $line -Encoding ASCII",
      "if ($args.Count -ge 1 -and [string]$args[0] -eq 'status') { $sf = Join-Path $PSScriptRoot 'status.txt'; if (Test-Path $sf) { Get-Content -LiteralPath $sf -Raw } }",
      "exit 0", ""].join("\n"));
    writeFileSync(this.f('calls.txt'), '');
    this.hid({ devices: [kbdHid, elcHid] });
  }
  f(n) { return join(this.dir, n); }
  hid(o) { writeFileSync(this.f('rainbow_test_hid.json'), JSON.stringify(o)); }
  setStatus(t) { writeFileSync(this.f('status.txt'), t); }
  calls() { return readFileSync(this.f('calls.txt'), 'utf8').trim().split(/\r?\n/).filter(Boolean); }
  hidLog() { return existsSync(this.f('rainbow_test_hid.log')) ? readFileSync(this.f('rainbow_test_hid.log'), 'utf8').trim().split(/\r?\n/).filter(Boolean) : []; }
  mark() { return { c: this.calls().length, h: this.hidLog().length }; }
  since(m) { return { cli: this.calls().slice(m.c).filter(l => l.trim() !== 'status'), hid: this.hidLog().slice(m.h) }; }
  async start() {
    const srv = createServer(); srv.listen(0, host); await once(srv, 'listening');
    const port = srv.address().port; await new Promise(r => srv.close(r));
    this.port = port; this.base = 'http://' + host + ':' + port;
    this.child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', this.f('AlienFX-Studio.ps1'), '-NoBrowser', '-Port', String(port), '-MaxMinutes', '6'], { cwd: this.dir, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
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
      const req = request(this.base + path, { method, headers, signal: AbortSignal.timeout(30000) }, r => {
        let t = ''; r.setEncoding('utf8'); r.on('data', c => { t += c; });
        r.on('end', () => { let j = null; try { j = JSON.parse(t); } catch {} res({ status: r.statusCode, body: j }); });
      });
      req.on('error', rej); req.end(body);
    });
  }
  post(path, body = {}) { return this.raw('POST', path, { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }); }
  async status() { return (await this.raw('GET', '/api/status')).body; }
  async zones() { return (await this.status()).rainbow.zones; }
  async stop() { const ex = once(this.child, 'exit'); await this.post('/api/shutdown', {}); return (await ex)[0]; }
  async kill() { if (this.child && this.child.exitCode === null) { this.child.kill(); await once(this.child, 'exit'); } }
}
async function withStudio(devs, fn, hid) {
  const s = new Studio(); s.setStatus(table(devs)); if (hid) s.hid(hid);
  try { await s.start(); await fn(s); } finally { await s.kill(); }
}

// reference dry-run output of YMCC-RainbowWave-Zones.ps1
const cap = { keyboard: 'Keyboard', touchpad: 'Touchpad', rear: 'Rear', alienhead: 'Alienhead', fans: 'Fans' };
const order = ['keyboard', 'touchpad', 'rear', 'alienhead', 'fans'];
function refPackets(zones, speed) {
  const z = order.filter(x => zones.includes(x));
  const chassis = z.filter(x => x !== 'keyboard');
  let name;
  if (z.includes('keyboard') && chassis.length > 0) {
    const c = refPackets(chassis, speed);
    const k = refPackets(['keyboard'], speed);
    return { up: c.up, play: c.play, kb: k.kb, chassis: true, keyboard: true };
  }
  if (z.includes('keyboard') && chassis.length === 4) name = 'All';
  else if (chassis.length === 0) name = 'Keyboard';
  else name = chassis.map(x => cap[x]).join(',');
  const txt = readFileSync(join(REF, name + '_' + speed[0].toUpperCase() + speed.slice(1) + '.txt'), 'utf8');
  const up = [], kb = [], play = [];
  for (const line of txt.split(/\r?\n/)) {
    let m;
    if ((m = line.match(/chassis-upload \[\d+\] output (.*)$/))) up.push(m[1].trim());
    else if ((m = line.match(/keyboard \[\d+\] feature (.*)$/))) kb.push(m[1].trim());
    else if ((m = line.match(/chassis-play \[0\] output (.*)$/))) play.push(m[1].trim());
  }
  return { up, kb, play, chassis: chassis.length > 0, keyboard: z.includes('keyboard') };
}
const outLine = (hex, ok = true) => 'output ' + hex + ' -> ' + (ok ? 'True' : 'False');
const featLine = (hex, ok = true) => 'feature ' + hex + ' -> ' + (ok ? 'True' : 'False');
function expectStart(zones, speed, syncOrder) {
  const r = refPackets(zones, speed);
  const want = [];
  if (syncOrder) {
    for (const h of r.up) want.push(outLine(h));
    for (const h of r.kb) want.push(featLine(h));
    for (const h of r.play) want.push(outLine(h));
  } else {
    for (const h of r.kb) want.push(featLine(h));
    for (const h of r.up) want.push(outLine(h));
    for (const h of r.play) want.push(outLine(h));
  }
  return want;
}
// decode helpers
function bytes(line) { return line.replace(/^(output|feature) /, '').replace(/ -> \w+$/, '').split(' ').map(h => parseInt(h, 16)); }
function chassisLeds(lines) {
  const leds = [];
  for (const l of lines) { const b = bytes(l); if (l.startsWith('output') && b[2] === 0x23) { for (let k = 0; k < b[6 - 1]; k++) leds.push(b[6 + k]); } }
  return leds;
}
function staticGroups(lines) {
  // returns [{leds, rgb}] for groups whose first record is a static record (mode 00)
  const res = []; let cur = null;
  for (const l of lines) {
    const b = bytes(l); if (!l.startsWith('output')) continue;
    if (b[2] === 0x23) { cur = { leds: [], rgb: null }; for (let k = 0; k < b[5]; k++) cur.leds.push(b[6 + k]); res.push(cur); }
    else if (b[2] === 0x24 && cur && cur.rgb === null) { cur.mode = b[3]; cur.rgb = [b[8], b[9], b[10]]; cur.tail = b.slice(3, 8).map(x => x.toString(16)).join(' '); }
  }
  return res;
}
function safety(lines) {
  for (const l of lines) {
    const b = bytes(l);
    if (l.startsWith('feature')) { assert.ok(!(b[1] === 0x84 || b[1] === 0x73), 'keyboard save command ' + l); }
    if (l.startsWith('output')) {
      assert.ok(!(b[2] === 0x21 && b[4] === 0x02), 'chassis save ' + l);
      assert.notEqual(b[2], 0x22, 'power animation command');
      if (b[2] === 0x23) for (let k = 0; k < b[5]; k++) assert.notEqual(b[6 + k], 27, 'power light 27');
    }
  }
}
const zoneLeds = { touchpad: [31,32,33,34,35,36,37,38,39,40], rear: [...Array(27).keys()], alienhead: [28], fans: [29,30] };
const chassisZones = ['touchpad', 'rear', 'alienhead', 'fans'];
const subsets = [];
for (let m = 1; m < 16; m++) subsets.push(chassisZones.filter((_, i) => m & (1 << i)));
const on = (...z) => Object.fromEntries(z.map(x => [x, true]));

// 1. availability
await test('status lists all five zones available on A51, none playing, speed choice medium', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    const rb = (await s.status()).rainbow;
    assert.deepEqual(rb.available, { keyboard: true, touchpad: true, rear: true, alienhead: true, fans: true });
    assert.deepEqual(rb.zones, { keyboard: false, touchpad: false, rear: false, alienhead: false, fans: false });
    assert.equal(rb.speedChoice, 'medium');
  });
});
await test('hidden on other hardware: G16, AA18250 (same chassis controller, different light map)', async () => {
  await withStudio([L.g16], async s => {
    const rb = (await s.status()).rainbow;
    assert.equal(rb.supported, false);
    assert.deepEqual(rb.available, { keyboard: false, touchpad: false, rear: false, alienhead: false, fans: false });
    const m = s.mark();
    for (const z of order) { const r = await s.post('/api/rainbow-wave', { zones: { [z]: true } }); assert.equal(r.status, 409, z); }
    assert.deepEqual(s.since(m).hid, []); assert.deepEqual(s.since(m).cli, []);
  });
  await withStudio([L.elc, L.aa18], async s => {
    const rb = (await s.status()).rainbow;
    assert.equal(rb.supported, false);
    const m = s.mark();
    const r = await s.post('/api/rainbow-wave', { zones: { touchpad: true } }); assert.equal(r.status, 409);
    assert.deepEqual(s.since(m).hid, []);
  });
});
await test('keyboard missing: only chassis zones available; keyboard request refused, nothing sent', async () => {
  await withStudio([L.elc], async s => {
    const rb = (await s.status()).rainbow;
    assert.deepEqual(rb.available, { keyboard: false, touchpad: true, rear: true, alienhead: true, fans: true });
    let m = s.mark();
    assert.equal((await s.post('/api/rainbow-wave', { zones: { keyboard: true } })).status, 409);
    assert.deepEqual(s.since(m).hid, []);
    m = s.mark();
    assert.equal((await s.post('/api/rainbow-wave', { zones: { rear: true } })).status, 200);
    assert.deepEqual(s.since(m).hid, expectStart(['rear'], 'medium', false));
  }, { devices: [elcHid] });
});
await test('chassis missing: only keyboard available; touchpad request refused', async () => {
  await withStudio([L.kbd], async s => {
    assert.deepEqual((await s.status()).rainbow.available, { keyboard: true, touchpad: false, rear: false, alienhead: false, fans: false });
    const m = s.mark();
    assert.equal((await s.post('/api/rainbow-wave', { zones: { touchpad: true } })).status, 409);
    assert.deepEqual(s.since(m).hid, []);
  }, { devices: [kbdHid] });
});
await test('chassis listed but no matching HID output interface: refused, nothing sent, loops untouched', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/mode', { mode: 'anim_wave' }); await sleep(300);
    const m = s.mark();
    const r = await s.post('/api/rainbow-wave', { zones: { touchpad: true } });
    assert.equal(r.status, 409, JSON.stringify(r.body));
    assert.deepEqual(s.since(m).hid, []);
    assert.equal((await s.status()).mode, 'anim_wave');
  }, { devices: [kbdHid, { ...elcHid, outputLen: 33 }] });
});

// 2. each zone alone
for (const z of order) {
  await test('zone alone: ' + z + ' (medium) matches reference dry run; other controller untouched', async () => {
    await withStudio([L.elc, L.kbd], async s => {
      const m = s.mark();
      const r = await s.post('/api/rainbow-wave', { zones: { [z]: true } });
      assert.equal(r.status, 200, JSON.stringify(r.body));
      const d = s.since(m);
      assert.deepEqual(d.hid, expectStart([z], 'medium', false));
      assert.deepEqual(d.cli, []);
      safety(d.hid);
      const zs = await s.zones(); assert.equal(zs[z], true);
    });
  });
}

// 3. all chassis combinations x 3 speeds, with and without keyboard, against the reference dry run
for (const speed of ['fast', 'medium', 'slow']) {
  await test('all chassis combinations at speed ' + speed + ' are byte-identical to YMCC-RainbowWave-Zones.ps1 dry run', async () => {
    await withStudio([L.elc, L.kbd], async s => {
      for (const sub of subsets) {
        for (const withKb of [false, true]) {
          // fresh state each time: restart studio state by turning everything off is complex; use sync after setting
          const zones = withKb ? ['keyboard', ...sub] : sub;
          const want = Object.fromEntries(order.map(z => [z, zones.includes(z)]));
          let m = s.mark();
          const r = await s.post('/api/rainbow-wave', { zones: want, speed });
          assert.equal(r.status, 200, JSON.stringify(r.body));
          let d = s.since(m);
          // setting several zones at once is not a sync; compare packet sets by controller
          const hidOut = d.hid.filter(l => l.startsWith('output'));
          const hidFeat = d.hid.filter(l => l.startsWith('feature'));
          const ref = refPackets(zones, speed);
          assert.deepEqual(hidOut, [...ref.up, ...ref.play].map(h => outLine(h)), zones.join('+') + ' ' + speed + ' chassis');
          assert.deepEqual(hidFeat, ref.kb.map(h => featLine(h)), zones.join('+') + ' ' + speed + ' keyboard');
          safety(d.hid);
          // sync restarts all on zones in sync order: chassis upload, keyboard, chassis play
          m = s.mark();
          const r2 = await s.post('/api/rainbow-wave', { sync: true, speed });
          assert.equal(r2.status, 200, JSON.stringify(r2.body));
          d = s.since(m);
          assert.deepEqual(d.hid, expectStart(zones, speed, true), 'sync ' + zones.join('+') + ' ' + speed);
          // turn all off
          await s.post('/api/rainbow-wave', { zones: Object.fromEntries(order.map(z => [z, false])) });
          assert.deepEqual(await s.zones(), Object.fromEntries(order.map(z => [z, false])));
        }
      }
    });
  });
}

// 4. keyboard-only change sends no chassis packets and reverse
await test('keyboard-only change sends no chassis packets; chassis-only change sends no keyboard packets', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { touchpad: true, rear: true } });
    let m = s.mark();
    await s.post('/api/rainbow-wave', { zones: { keyboard: true } });
    let d = s.since(m);
    assert.ok(d.hid.length === 4 && d.hid.every(l => l.startsWith('feature')), d.hid.join(' | '));
    m = s.mark();
    await s.post('/api/rainbow-wave', { zones: { fans: true } });
    d = s.since(m);
    assert.ok(d.hid.length > 0 && d.hid.every(l => l.startsWith('output')), 'keyboard packets sent on chassis change');
    const leds = new Set(chassisLeds(d.hid));
    for (const l of [...zoneLeds.touchpad, ...zoneLeds.rear, ...zoneLeds.fans]) assert.ok(leds.has(l), 'led ' + l);
    assert.ok(!leds.has(28), 'alienhead not included');
    assert.deepEqual(await s.zones(), { keyboard: true, touchpad: true, rear: true, alienhead: false, fans: true });
    // keyboard off: no chassis packets
    m = s.mark();
    await s.post('/api/rainbow-wave', { zones: { keyboard: false } });
    d = s.since(m);
    assert.deepEqual(d.hid, [], 'chassis packets when keyboard turned off');
    assert.ok(d.cli.length >= 1 && /^setglobal=1,0,1/.test(d.cli[0]), d.cli.join(' | '));
    assert.ok(d.cli.some(l => /setone=1,/.test(l)), 'keyboard static colours rewritten');
    assert.ok(!d.cli.some(l => /setone=0,/.test(l)), 'chassis written through CLI when keyboard turned off');
  });
});

// 5. turning a chassis zone off restores static colour, keeps other chassis rainbow zones
await test('turning one chassis zone off writes it static (default black) and re-uploads the other playing chassis zones', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { keyboard: true } });
    await s.post('/api/rainbow-wave', { zones: { touchpad: true, rear: true, alienhead: true, fans: true } });
    const m = s.mark();
    const r = await s.post('/api/rainbow-wave', { zones: { rear: false } });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    const d = s.since(m);
    assert.ok(d.hid.every(l => l.startsWith('output')), 'keyboard packets sent');
    assert.deepEqual(d.cli, [], 'CLI writes');
    safety(d.hid);
    const groups = staticGroups(d.hid);
    const st = groups.filter(g => g.mode === 0x00);
    assert.deepEqual(st.map(g => g.leds), [zoneLeds.rear]);
    assert.deepEqual(st[0].rgb, [0, 0, 0]);
    assert.equal(st[0].tail, '0 7 d0 0 fa');
    const rainbowLeds = new Set(groups.filter(g => g.mode === 0x02).flatMap(g => g.leds));
    for (const l of [...zoneLeds.touchpad, ...zoneLeds.alienhead, ...zoneLeds.fans]) assert.ok(rainbowLeds.has(l), 'rainbow led ' + l);
    for (const l of zoneLeds.rear) assert.ok(!rainbowLeds.has(l), 'rear still rainbow');
    assert.deepEqual(await s.zones(), { keyboard: true, touchpad: true, rear: false, alienhead: true, fans: true });
  });
});
await test('turning a zone off restores the last static colour YMCC wrote for that zone', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    assert.equal((await s.post('/api/paint', { zones: { touchpad: '#123456', head: '#abcdef' } })).status, 200);
    await s.post('/api/rainbow-wave', { zones: { touchpad: true, alienhead: true } });
    let m = s.mark();
    await s.post('/api/rainbow-wave', { zones: { touchpad: false } });
    let st = staticGroups(s.since(m).hid).filter(g => g.mode === 0x00);
    assert.deepEqual(st.map(g => [g.leds, g.rgb]), [[zoneLeds.touchpad, [0x12, 0x34, 0x56]]]);
    m = s.mark();
    await s.post('/api/rainbow-wave', { zones: { alienhead: false } });
    const d = s.since(m);
    st = staticGroups(d.hid).filter(g => g.mode === 0x00);
    assert.deepEqual(st.map(g => [g.leds, g.rgb]), [[[28], [0xab, 0xcd, 0xef]]]);
    assert.equal(staticGroups(d.hid).filter(g => g.mode === 0x02).length, 0, 'no rainbow groups when nothing stays on');
  });
});
await test('turning touchpad off while it alone plays (animation 22) and rear plays: rear keeps animation 16 rainbow', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { touchpad: true, rear: true } });
    const m = s.mark();
    await s.post('/api/rainbow-wave', { zones: { touchpad: false } });
    const d = s.since(m);
    const rearOnly = refPackets(['rear'], 'medium');
    // upload = open + rear rainbow groups + touchpad static group, then play
    assert.equal(d.hid[0], outLine(rearOnly.up[0]));
    const st = staticGroups(d.hid).filter(g => g.mode === 0x00);
    assert.deepEqual(st.map(g => g.leds), [zoneLeds.touchpad]);
    assert.deepEqual(d.hid.slice(1, rearOnly.up.length), rearOnly.up.slice(1).map(h => outLine(h)));
  });
});

// 6. partial clearing by later YMCC writes
await test('later touchpad colour change ends only the touchpad rainbow; keyboard and other chassis zones keep playing', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { keyboard: true } });
    await s.post('/api/rainbow-wave', { zones: { touchpad: true, rear: true } });
    const m = s.mark();
    const r = await s.post('/api/paint', { zones: { touchpad: '#ff0000' } });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    const d = s.since(m);
    assert.ok(!d.cli.some(l => /setglobal=/.test(l)), 'keyboard cleared: ' + d.cli.join(' | '));
    assert.ok(!d.cli.some(l => /setone=1,/.test(l)), 'keyboard rewritten: ' + d.cli.join(' | '));
    assert.ok(!d.cli.some(l => /setone=0,(3[1-9]|40),/.test(l)), 'touchpad written by CLI too');
    assert.ok(d.hid.every(l => l.startsWith('output')));
    const groups = staticGroups(d.hid);
    assert.deepEqual(groups.filter(g => g.mode === 0x00).map(g => [g.leds, g.rgb]), [[zoneLeds.touchpad, [255, 0, 0]]]);
    const rl = new Set(groups.filter(g => g.mode === 0x02).flatMap(g => g.leds));
    for (const l of zoneLeds.rear) assert.ok(rl.has(l), 'rear led ' + l);
    safety(d.hid);
    assert.deepEqual(await s.zones(), { keyboard: true, touchpad: false, rear: true, alienhead: false, fans: false });
  });
});
await test('later keyboard colour change ends only the keyboard rainbow; chassis rainbow keeps playing', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { touchpad: true, fans: true } });
    await s.post('/api/rainbow-wave', { zones: { keyboard: true } });
    const m = s.mark();
    const r = await s.post('/api/keys', { keys: { 42: '#112233' } });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    await sleep(300);
    const d = s.since(m);
    assert.ok(d.cli.length >= 1 && /^setglobal=1,0,1/.test(d.cli[0]), d.cli.map(l => l.slice(0, 60)).join(' | '));
    assert.deepEqual(d.hid, [], 'chassis packets on keyboard write');
    assert.ok(!d.cli.some(l => /setone=0,(2[89]|3\d|40|[0-9]|1\d|2[0-6])(,| )/.test(l) && l.split(' ').some(t => { const mm = t.match(/^setone=0,(\d+),/); return mm && +mm[1] !== 27; })), 'chassis lights rewritten: ' + d.cli.map(l => l.slice(0, 200)).join(' | '));
    assert.deepEqual(await s.zones(), { keyboard: false, touchpad: true, fans: true, rear: false, alienhead: false });
  });
});
await test('later write to a chassis zone that is not playing sends no rainbow packets', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { touchpad: true } });
    const m = s.mark();
    await s.post('/api/paint', { zones: { head: '#00ff00' } });
    const d = s.since(m);
    assert.deepEqual(d.hid, []);
    assert.equal((await s.zones()).touchpad, true);
  });
});

// 7. speed change restarts all on zones together
await test('speed change restarts all zones that are on, in sync order, at the new speed', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    await s.post('/api/rainbow-wave', { zones: { keyboard: true, touchpad: true, fans: true }, speed: 'medium' });
    const m = s.mark();
    const r = await s.post('/api/rainbow-wave', { speed: 'slow' });
    // legacy body without zones means keyboard; so send zones unchanged with speed
    void r;
    await s.post('/api/rainbow-wave', { zones: {}, speed: 'slow' });
    const d = s.since(m);
    assert.deepEqual(d.hid, expectStart(['keyboard', 'touchpad', 'fans'], 'slow', true));
  });
});

// 8. failure stops at first failed packet
await test('failure stops at the first failed chassis packet and reports a plain Chinese error', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    s.hid({ devices: [kbdHid, elcHid], failAt: 3 });
    const m = s.mark();
    const r = await s.post('/api/rainbow-wave', { zones: { rear: true, keyboard: true }, sync: true });
    assert.equal(r.status, 500, JSON.stringify(r.body));
    const d = s.since(m);
    assert.equal(d.hid.length, 4, 'stopped after failure: ' + d.hid.length);
    assert.match(d.hid[3], /-> False$/);
    assert.match(r.body.error, /机身没有确认收到/);
    assert.equal((await s.zones()).rear, false);
  });
});
await test('sync: chassis upload failure stops before keyboard is sent', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    s.hid({ devices: [kbdHid, elcHid], failChassis: true });
    const m = s.mark();
    const r = await s.post('/api/rainbow-wave', { zones: { rear: true, keyboard: true }, sync: true });
    assert.equal(r.status, 500);
    const d = s.since(m);
    assert.equal(d.hid.length, 1);
    assert.ok(!d.hid.some(l => l.startsWith('feature')));
  });
});

// 9. exit leaves rainbow
await test('exit while zones play sends nothing', async () => {
  const s = new Studio(); s.setStatus(table([L.elc, L.kbd]));
  try {
    await s.start();
    await s.post('/api/rainbow-wave', { zones: { keyboard: true, touchpad: true, rear: true } });
    const m = s.mark();
    assert.equal(await s.stop(), 0);
    const d = s.since(m);
    assert.deepEqual(d.cli, []); assert.deepEqual(d.hid, []);
  } finally { await s.kill(); }
});

// 10. bad input
await test('bad zone input refused without sending', async () => {
  await withStudio([L.elc, L.kbd], async s => {
    const m = s.mark();
    for (const b of [{ zones: { power: true } }, { zones: { touchpad: 'yes' } }, { zones: ['touchpad'] }, { sync: 'yes' }]) {
      const r = await s.post('/api/rainbow-wave', b);
      assert.equal(r.status, 400, JSON.stringify(b) + ' ' + JSON.stringify(r.body));
    }
    assert.deepEqual(s.since(m).hid, []);
  });
});

console.log((failures.length ? 'FAILED ' + failures.length + '; ' : '') + passed + ' zone tests passed');
process.exit(failures.length ? 1 : 0);
