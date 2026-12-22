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
