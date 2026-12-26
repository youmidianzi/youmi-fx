// 只运行首页键帽的构建、点选和渲染逻辑，不连接设备。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const html = readFileSync(new URL('../studio_ui.html', import.meta.url), 'utf8');
const js = html.split('<script>')[1].split('</script>')[0];
new vm.Script(js);
function part(from,to) {
  const i = js.indexOf(from), j = js.indexOf(to,i);
  assert.ok(i >= 0 && j > i, from);
  return js.slice(i,j);
}
function svgEl(tag, attrs) {
  return { ...attrs, setAttribute(k,v){ this[k]=v; }, addEventListener(k,f){ this[k]=f; } };
}
const keys = {0:'#FFA94D',42:'#FF4938',43:'#FF4938',62:'#2589FF',107:'#3BE8D8',114:'#8E6CFF',134:'#8E6CFF',135:'#3BE8D8'};
const ctx = vm.createContext({
  svgEl, bindZoneHit(){}, keyNodes:[], deck:{}, rowH:Array(6).fill(30),
  startX:0,startY:0,rowGap:4,U:45.75,GAP:3.8, hwInfo:null,
  studioStatus:{mode:'shortcuts'},auroraMode:true, f:{keys},power:'#000000'
});
const run = s => vm.runInContext(s,ctx);
run(part('function normHex','function hslToHex') + part('var KEY_IDS =','function togglePerKey') +
    part('var ROWS =','// ---------- 3. FULL-SURFACE'));
const render = part('// Keyboard keys','// Keep UI accent color steady');
run(render);
const caps = ctx.keyNodes;
const cap = id => caps.find(k=>k.lightId===id);
for(const [id,color] of Object.entries(keys)) assert.equal(cap(+id).body.stroke,color,id);
for(const [label,id] of [['Q',42],['A',62],['▲',114],['▼',134],['▶',135]]) {
  const node=caps.find(k=>k.legend?.textContent===label);
  assert.equal(node.lightId,id);
  ctx.perKeyMode=true;
  ctx.onKeyCapClick=k=>assert.equal(k.lightId,id);
  node.g.click({stopImmediatePropagation(){},stopPropagation(){}});
}
keys[42]='#123456';
run(render);
assert.equal(cap(42).body.stroke,'#123456');
ctx.studioStatus.mode='idle';
ctx.auroraMode=false;
run(render);
assert.equal(cap(42).body.fill,'url(#keyMatte)');
console.log('PASS 快捷键逐键配色、空格和方向键、点选、换层、退出');
const controls={};
ctx.$=id=>controls[id]??={setAttribute(){},replaceChildren(item){this.items=[item]},appendChild(group){this.items.push(...group.items)}};
ctx.document={createElement(tag){assert.equal(tag,'optgroup');return {items:[],appendChild(o){this.items.push(o)}}}};
ctx.Option=class {constructor(text,value){Object.assign(this,{text,value})}};
ctx.offline=false;
ctx.setStageView=()=>{};
run(part('var scData =','function scEsc')+part('function scLayerName','function scRenderStatus')+
    part('function scRenderApps','async function scApply'));
const apps=JSON.parse(readFileSync(new URL('../shortcut_profiles.json',import.meta.url),'utf8').replace(/^\uFEFF/,'')).apps;
ctx.scData={apps};
ctx.scApply=async id=>{
  ctx.scData.currentApp=id;
  ctx.scData.layers={single:{legend:[{ids:[42],display:'Q',label:'向左裁剪'}]},
    ctrl:{legend:[{ids:[42],display:'Ctrl + Q',label:'退出应用程序'}]}};
  ctx.studioStatus={mode:'shortcuts',modeInfo:{app:id,layer:'single'}};
};
ctx.scStop=async()=>{ctx.studioStatus={mode:'idle'}};
run('scRenderApps()');
assert.equal(controls.homeShortcut.items.length,apps.length+1);
for(const menu of [controls.homeShortcut,controls.detailShortcut]){
  assert.deepEqual(new Set(menu.items.slice(1).map(o=>o.value)),new Set(apps.map(a=>a.id)));
}
for(const a of apps.slice(8)){
  assert.ok(a.category && a.source.startsWith('https://'),a.id);
  const keys=[...a.single,...a.combos].map(k=>[...(k.mods||[]),k.key].join('+'));
  assert.equal(new Set(keys).size,keys.length,a.id);
}
for(const a of apps){
  await ctx.scChoose(a.id);
  assert.equal(controls.homeShortcut.value,a.id);
  assert.equal(controls.detailShortcut.value,a.id);
}
assert.equal(cap(42).action.textContent,'向左裁剪');
ctx.studioStatus.modeInfo.layer='ctrl';
ctx.renderHomeShortcuts();
assert.equal(cap(42).description,'Ctrl + Q · 退出应用程序');
ctx.toggleShortcutNames();
assert.equal(cap(42).action.textContent,'');
ctx.toggleShortcutNames();
await ctx.scChoose('');
assert.equal(cap(42).description,'');
assert.equal(controls.homeShortcut.value,'');
console.log('PASS '+apps.length+' 套下拉预设、功能名、组合键、隐藏和退出');
if(process.argv.includes('--frame')){
  const {frame,expected}=JSON.parse(readFileSync(0,'utf8').replace(/^\uFEFF/,''));
  ctx.studioStatus.mode='shortcuts';
  ctx.auroraMode=true;
  ctx.f=frame;
  run(render);
  for(const [id,color] of Object.entries(expected)){
    const node=cap([105,110].includes(+id)?107:+id);
    assert.equal(node?.body.stroke,color.toUpperCase(),id);
  }
  console.log('PASS '+Object.keys(expected).length+' 个快捷键灯位与首页一致');
}

// 根据服务端映射核对逐键灯号和每个键帽的边界。
const backend=readFileSync(new URL('../AlienFX-Studio.ps1',import.meta.url),'utf8');
const wideIds=backend.match(/AA18KeyIds = @\(([^)]+)\)/)[1].split(',').map(Number);
for(const profile of ['aa18250','g16_7630','a51']){
  const device=vm.createContext({svgEl,bindZoneHit(){},keyNodes:[],deck:{},rowH:[30,36,36,36,36,38],
    startX:94,startY:241,rowGap:4,U:45.75,GAP:3.8,hwInfo:{device_profile:profile}});
  vm.runInContext(part('var ZONES =','var SWATCHES')+part('var CHASSIS_ZONES','function applyHardwareProfile')+
    part('var KEY_IDS =','function togglePerKey')+part('var ROWS =','// ---------- 3. FULL-SURFACE'),device);
  const zones=device.zonesForHardware({has_chassis:profile!=='g16_7630',keyboard_leds:88});
  const nodes=device.keyNodes;
  const ids=Array.from(nodes,k=>k.lightId).filter(x=>x!=null);
  assert.equal(new Set(ids).size,ids.length);
  if(profile==='aa18250') assert.deepEqual(new Set([...ids,19]),new Set(wideIds));
  if(profile==='g16_7630'){
    assert.ok(!ids.includes(107));
    assert.ok(!zones.some(z=>device.CHASSIS_ZONES.includes(z[0])));
  }
  if(profile==='a51') assert.ok(ids.includes(107) && !ids.includes(119));
  const boxes=nodes.map(({body:b})=>[+b.x,+b.y,+b.x + +b.width,+b.y + +b.height]);
  boxes.forEach(([x,y,r,b],i)=>{
    assert.ok(x>=88 && r<=832 && y>=234 && b<=480,profile+' '+[x,y,r,b]);
    for(const [x2,y2,r2,b2] of boxes.slice(0,i)) assert.ok(x>=r2||r<=x2||y>=b2||b<=y2,profile+' overlap');
  });
  console.log('PASS',profile,'键帽边界与灯号',ids.length);
}
