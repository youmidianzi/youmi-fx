// 只运行页面的分区面板函数。没有网络、服务进程或设备访问。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { Script } from 'node:vm';

const html = readFileSync(new URL('../studio_ui.html', import.meta.url), 'utf8');
const code = html.slice(html.indexOf('function homeWaveZone'), html.indexOf('var lastRenderedMode ='));
const buttons = ['fast','medium','slow'].map(speed => ({
  dataset: { speed }, setAttribute() {}, classList: { toggle(_, on) { this.on = on; } }
}));
const nodes = { rainbowPanel: { style: {} }, rbSync: {}, rbStatus: {} };
const calls = [];
const rb = { zones: { touchpad: true, keyboard: false }, speed: 'slow', speedChoice: 'slow' };
let fail = false;
const ui = {
  offline: false, studioStatus: { rainbow: rb }, $: id => nodes[id],
  document: { querySelectorAll: selector => selector === '#rbSpeed button' ? buttons : [] },
  refresh: async () => { assert.ok(buttons.every(b => b.disabled)); },
  fetch: async (url, options) => {
    assert.equal(url, '/api/rainbow-wave');
    const body = JSON.parse(options.body);
    calls.push(body);
    if (!fail) {
      if (!body.zones && !body.sync) rb.zones.keyboard = true;
      Object.assign(rb.zones, body.zones);
      if (body.speed) rb.speed = body.speed;
    }
    return { json: async () => ({ ok: !fail, sent: !fail, rainbow: rb }) };
  }
};
new Script(code).runInNewContext(ui);
const selected = () => buttons.filter(b => b.classList.on).map(b => b.dataset.speed);
ui.renderRainbow();
const changing = ui.rbPick('fast');
assert.deepEqual(calls[0], { zones: {}, speed: 'fast' });
assert.equal(rb.zones.keyboard, false);
assert.ok(buttons.every(b => b.disabled));
ui.rbPick('medium');
await changing;
assert.equal(calls.length, 1);
assert.deepEqual(selected(), ['fast']);
assert.ok(buttons.every(b => !b.disabled));
fail = true;
await ui.rbPick('slow');
assert.deepEqual(selected(), ['fast']);
fail = false;
rb.speed = 'slow';
ui.renderRainbow();
assert.deepEqual(selected(), ['slow']);
await ui.rbSync();
assert.deepEqual(calls.at(-1), { sync: true });
rb.zones.rear = true;
await ui.rbToggle('touchpad');
assert.deepEqual(calls.at(-1), { zones: { touchpad: false } });
assert.equal(rb.zones.rear, true);
rb.zones.rear = false;
rb.speed = null;
const n = calls.length;
ui.rbPick('medium');
ui.renderRainbow();
assert.equal(calls.length, n);
await ui.rbToggle('fans');
assert.deepEqual(calls.at(-1), { zones: { fans: true }, speed: 'medium' });
console.log('PASS 分区调速、忙时连点、失败回退、刷新、同步、单区关闭、空闲预选');

nodes.homeWave={options:[{}]};
ui.toast=()=>{};
ui.perKeyMode=false;
ui.selected='touchpad';
rb.available={touchpad:true,rear:true,keyboard:false};
ui.renderRainbow();
assert.equal(nodes.homeWave.value,'off');
await ui.chooseHomeWave('fast');
assert.deepEqual(calls.at(-1),{zones:{touchpad:true},speed:'fast'});
assert.equal(nodes.homeWave.value,'fast');
await ui.chooseHomeWave('off');
assert.deepEqual(calls.at(-1),{zones:{touchpad:false}});
assert.equal(rb.zones.fans,true);
for(const zone of ['power','wasd','keyboard_all']){
  ui.selected=zone; ui.renderRainbow(); assert.equal(nodes.homeWave.hidden,true);
}
ui.selected='touchpad'; ui.perKeyMode=true; ui.renderRainbow();
assert.equal(nodes.homeWave.hidden,true);
console.log('PASS 首页彩虹选区、共享速度、隐藏不可用分区');
