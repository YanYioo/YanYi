import assert from 'node:assert/strict';
import fs from 'node:fs';
let pages;
for (let i=0;i<300;i++) {
  try {
    const port=Number(fs.readFileSync(process.env.YANYI_TEST_CHROME_PROFILE+'/DevToolsActivePort','utf8').split('\n')[0]);
    pages=await (await fetch('http://127.0.0.1:'+port+'/json/list')).json();
    if(pages.some(p=>p.type==='page')) break;
  } catch {}
  await new Promise(r=>setTimeout(r,100));
}
assert(pages?.some(p=>p.type==='page'),'Headless Chrome never published its debugging endpoint');
const ws=new WebSocket(pages.find(p=>p.type==='page').webSocketDebuggerUrl);
await new Promise(r=>ws.onopen=r);
let serial=0; const pending=new Map(),errors=[];
ws.onmessage=e=>{const v=JSON.parse(e.data),p=pending.get(v.id);if(p){pending.delete(v.id);v.error?p.reject(v.error):p.resolve(v.result);}if(v.method==='Runtime.exceptionThrown')errors.push(v.params.exceptionDetails);};
function send(method,params={}){const id=++serial;return new Promise((resolve,reject)=>{pending.set(id,{resolve,reject});ws.send(JSON.stringify({id,method,params}));});}
async function evaluate(expression){const r=await send('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true});assert(!r.exceptionDetails,JSON.stringify(r.exceptionDetails));return r.result.value;}
const pause=ms=>new Promise(r=>setTimeout(r,ms));
async function until(expression){for(let i=0;i<100;i++){if(await evaluate(expression))return;await pause(100);}throw Error('Timed out: '+expression+'\n'+JSON.stringify(errors));}
async function click(x,y){await send('Input.dispatchMouseEvent',{type:'mousePressed',x,y,button:'left',buttons:1,clickCount:1});await send('Input.dispatchMouseEvent',{type:'mouseReleased',x,y,button:'left',buttons:0,clickCount:1});}
async function button(selector){
  await evaluate(`(() => {
    const button = [...document.querySelectorAll(${JSON.stringify(selector)})].find(el => el.checkVisibility({checkVisibilityCSS: true}));
    button?.scrollIntoView({block: 'nearest', inline: 'nearest'});
  })()`);
  const at=await evaluate("(()=>{const e=[...document.querySelectorAll("+JSON.stringify(selector)+")].find(e=>{const r=e.getBoundingClientRect();return r.width>0&&r.height>0&&r.left>=0&&r.top>=0&&r.right<=innerWidth&&r.bottom<=innerHeight&&getComputedStyle(e).visibility==='visible';});if(!e||e.disabled)return null;const r=e.getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2};})()");
  assert(at,'Visible enabled button required: '+selector);await click(at.x,at.y);await pause(150);
}
async function operation(selector){await button('#settings-open');await button(selector);if(await evaluate("!document.querySelector('#settings').classList.contains('mobile-closed')&&!document.querySelector('#settings').classList.contains('editing')"))await button('#settings-close');}
async function probePoint(){return evaluate("(()=>{const c=document.querySelector('#remote canvas'),r=c.getBoundingClientRect(),t=Number(c.dataset.yanyiTurns||0),z=Number(c.dataset.yanyiZoom||1);let x=(probe.x/(probe.w-1)*(c.clientWidth-1)-c.clientWidth/2)*z,y=(probe.y/(probe.h-1)*(c.clientHeight-1)-c.clientHeight/2)*z;for(let i=0;i<t;i++)[x,y]=[-y,x];return {x:r.left+r.width/2+x,y:r.top+r.height/2+y,turn:t};})()");}
async function probeLog(){return evaluate("(async()=>(await(await fetch('/probe-log')).text()))()");}
async function clicks(){return (await probeLog()).split('click').length-1;}
async function waitClicks(expected){await until("(async()=>(await(await fetch('/probe-log')).text()).split('click').length-1>="+expected+")()");assert.equal(await clicks(),expected);}
async function drag(a,b){await send('Input.dispatchMouseEvent',{type:'mousePressed',x:a.x,y:a.y,button:'left',buttons:1,clickCount:1});for(let i=1;i<=6;i++)await send('Input.dispatchMouseEvent',{type:'mouseMoved',x:a.x+(b.x-a.x)*i/6,y:a.y+(b.y-a.y)*i/6,button:'left',buttons:1});await send('Input.dispatchMouseEvent',{type:'mouseReleased',x:b.x,y:b.y,button:'left',buttons:0,clickCount:1});await pause(160);}
async function ready(){await until("document.querySelector('#remote canvas')?.width>100&&document.querySelector('#message')?.hidden&&!!document.querySelector('#pad').contentWindow.gkme?.conn.connected");await until("!document.querySelector('#quick-gkme').disabled");await evaluate("(async()=>{window.probe=await(await fetch('/probe')).json();return true;})()");}
async function fullscreen(){
  assert.deepEqual(await evaluate("[...document.querySelectorAll('#pad-dock button')].map(b=>b.textContent.trim())"),['快捷键','键盘','返回']);
  assert.deepEqual(await evaluate("[...document.querySelectorAll('#session-tools button')].slice(0,3).map(b=>b.id)"),['settings-open','immersive','stats-open']);
  assert(await evaluate(`(() => {
    const view = document.querySelector('#viewport').getBoundingClientRect();
    const rail = document.querySelector('#session-tools').getBoundingClientRect();
    return view.left === 0 && view.top === 0 && (innerWidth > innerHeight
      ? view.right === rail.left && rail.right === innerWidth && view.height === innerHeight
      : view.bottom === rail.top && rail.bottom === innerHeight && view.width === innerWidth);
  })()`), 'The toolbar sits outside the remote image');
  await button('#immersive');
  assert(await evaluate("(()=>{const r=document.querySelector('#viewport').getBoundingClientRect();return r.width===innerWidth&&r.height===innerHeight;})()"), 'Immersive preview fills the window');
  await button('#rail-keyboard'); assert(await evaluate("!document.querySelector('#keyboard').hidden && document.body.classList.contains('immersive')"));
  await button('#rail-keyboard'); await button('#restore-tools');
  await button('#stats-open');
  assert(await evaluate("!document.querySelector('#stats').hidden && document.querySelector('#stats-size').textContent.includes('×')"));
  await button('#stats-open');
}
async function screenshot(suffix){if(process.env.YANYI_TEST_SCREENSHOT){const shot=await send('Page.captureScreenshot',{format:'png'});fs.writeFileSync(process.env.YANYI_TEST_SCREENSHOT+'.'+suffix+'.png',Buffer.from(shot.data,'base64'));}}
await send('Runtime.enable');await ready();await fullscreen();
async function verifyVideoOverlay(turn) {
  const result = await evaluate(`(async () => {
    const {bindAvcSurface} = await import('./js/avc-surface.js');
    const viewport = document.querySelector('#viewport'), remote = document.querySelector('#remote');
    const canvas = remote.querySelector('canvas'), c = canvas.getBoundingClientRect();
    let state = 'ready', box, frames = 0;
    window.YanYiVideo = {status: () => state, layout: (...values) => { box = values; }};
    const messages = [], socket = {readyState: 1, send: text => messages.push(text)};
    const surface = bindAvcSurface(viewport,remote,n => { frames += n; });
    try {
      surface.update(true,socket);
      state = '3 test-decoder';
      surface.update(true,socket);
      const transparent = getComputedStyle(canvas).opacity === '0' && getComputedStyle(document.body).backgroundColor === 'rgba(0, 0, 0, 0)';
      state = 'failed'; surface.update(true,socket);
      return {box, w:c.width, h:c.height, frames, transparent, messages, restored:getComputedStyle(canvas).opacity === '1'};
    } finally { surface.close(); delete window.YanYiVideo; }
  })()`);
  assert.equal(result.frames,3);
  assert(result.transparent && result.restored);
  assert.deepEqual(result.messages,['avc-view 1','avc-error']);
  assert.equal(result.box[9],turn);
  assert.equal(result.box[7],turn%2 ? result.h : result.w);
  assert.equal(result.box[8],turn%2 ? result.w : result.h);
}
for(let turn=0;turn<4;turn++){
  await verifyVideoOverlay(turn);
  const at=await probePoint();assert.equal(at.turn,turn);await click(at.x,at.y);await waitClicks(turn+1);await operation('#rotate');
}
await operation('#zoom-in');await operation('#zoom-in');
assert.equal(await evaluate("document.querySelector('#zoom-value').textContent"),'156%');
for(let turn=0;turn<4;turn++){
  const at=await probePoint();await click(at.x,at.y);await waitClicks(5+turn);await operation('#rotate');
}
// No mode switch: dragging at zoom must never press a remote mouse button.
let at=await probePoint(),before=await probeLog(),transform=await evaluate("document.querySelector('#remote').style.transform");
await drag(at,{x:at.x+50,y:at.y+40});
assert.notEqual(await evaluate("document.querySelector('#remote').style.transform"),transform);
assert.equal(await probeLog(),before,'Zoom drag sends neither a mouse press nor a click');
at=await probePoint();await click(at.x,at.y);await waitClicks(9);
at=await probePoint();await drag(at,{x:at.x+2,y:at.y+2});await waitClicks(10);
// Arming right click must not turn a local pan into a right-button drag.
await button('#right-click');at=await probePoint();before=await probeLog();
await drag(at,{x:at.x-30,y:at.y-25});assert.equal(await probeLog(),before);
assert.equal(await evaluate("document.querySelector('#right-click').getAttribute('aria-pressed')"),'true');
at=await probePoint();await click(at.x,at.y);
await until("(async()=>(await(await fetch('/probe-log')).text()).includes('right\\n'))()");
assert.equal(await clicks(),10);
assert.equal(await evaluate("document.querySelector('#right-click').getAttribute('aria-pressed')"),'false');
// Tablet gestures operate on the remote page at the current fixed zoom.
await button('#tablet');at=await probePoint();before=await probeLog();
const fixed = await evaluate("document.querySelector('#remote').style.transform");
await drag(at,{x:at.x,y:at.y+55});
assert.equal(await evaluate("document.querySelector('#remote').style.transform"),fixed);
assert((await probeLog()).slice(before.length).includes('wheel:'));
await button('#tablet'); await operation('#zoom-fit');
// The wheel works at the existing Windows cursor. Put it over the probe first.
at=await probePoint();await click(at.x,at.y);await pause(180);
const grip=await evaluate("(()=>{const r=document.querySelector('#edge-wheel').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()");
const dragLog=await probeLog();
await drag(grip,{x:grip.x,y:grip.y-46});
const dragDelta=(await probeLog()).slice(dragLog.length);
assert.equal([...dragDelta.matchAll(/wheel:(-?\d+)/g)].reduce((sum,m)=>sum+Number(m[1]),0),360);
assert(await evaluate("!document.querySelector('#edge-wheel button')"));
at=await probePoint();await send('Input.dispatchMouseEvent',{type:'mouseWheel',x:at.x,y:at.y,deltaX:0,deltaY:-100,modifiers:2});await pause(150);
assert(await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)>1"));
await operation('#zoom-fit');
await button('#settings-open');
await evaluate("for(let i=0;i<12;i++)document.querySelector('#zoom-in').click();true");assert.equal(await evaluate("document.querySelector('#zoom-value').textContent"),'400%');
await evaluate("for(let i=0;i<24;i++)document.querySelector('#zoom-out').click();true");assert.equal(await evaluate("document.querySelector('#zoom-value').textContent"),'15%');
await button('#zoom-fit');await button('#settings-close');
await button('#rail-keyboard');assert(await evaluate("document.querySelector('#keyboard-full').getAttribute('aria-selected')==='true'"));
await until("!document.querySelector('#keyboard-ime').disabled");
await button('#keyboard-ime');await send('Input.insertText',{text:'言易'});
await until("(async()=>(await(await fetch('/probe-log')).text()).includes('char:35328'))()");
await button('#shortcuts-open');await button('[data-shortcut="224-4"]');await button('#shortcuts-close');
assert((await probeLog()).includes('down:ControlKey\ndown:A\nup:A\nup:ControlKey'));
await button('#keyboard-full');await button('[data-key="224"]');await button('[data-key="5"]');await button('#keyboard-close');
assert((await probeLog()).includes('up:B')&&(await probeLog()).includes('up:ControlKey'));
await operation('[data-gkme="macros"]');assert.equal(await evaluate("document.querySelector('#pad').contentWindow.gkme._category"),'macros');
await evaluate("document.querySelector('#pad').contentWindow.gkme.closeSettings(true);true"); await pause(220);
await button('#pad-close');await button('#settings-open');await button('.choices [data-gkme="layout"]');
assert(await evaluate("document.querySelector('#pad').contentWindow.gkme.editor.isOpen"));
assert(await evaluate("(()=>{const f=document.querySelector('#pad').contentDocument,c=f.querySelector('#gamepad').getBoundingClientRect(),p=f.querySelector('#editpanel').getBoundingClientRect();return c.right<=p.left+.1 || c.bottom<=p.top+.1;})()"),'Layout inspector and gamepad do not overlap');
await evaluate("(async()=>{const a=document.querySelector('#pad').contentWindow.gkme;await a._addControl('btnMacroRect');const b=a.layout.buttons.at(-1);const m=a.macroRepository.save({id:'qa-native-rfb',name:'QA native macro',durationMs:180,events:[{type:'KEY',code:4,pressed:true,timeMs:0},{type:'KEY',code:4,pressed:false,timeMs:120}]});a.macros=a.macroRepository.list();b.macroId=m.id;b.macroLongPress=false;a._saveCurrentPreset();window.qaButton=b;return true;})()");
await evaluate("document.querySelector('#pad').contentWindow.gkme.editor.btnSave.click();true");await pause(180);
await button('#pad-close');at=await probePoint();let n=await clicks();await click(at.x,at.y);await waitClicks(n+1);
const beforeMacro=(await probeLog()).split('up:A').length-1;
await evaluate("document.querySelector('#pad').contentWindow.gkme._onMacroButtonUp(qaButton);true");
await until("(async()=>(await(await fetch('/probe-log')).text()).split('up:A').length-1>"+beforeMacro+")()");
await evaluate("location.reload();true");await pause(400);await ready();await fullscreen();
assert(await evaluate("!!document.querySelector('#pad').contentWindow.gkme.macroRepository.load('qa-native-rfb')"));
await button('#settings-open');
await until("!document.querySelector('#quality-options').disabled");
for (const quality of ['responsive', 'detailed', 'balanced']) {
  await button('input[name="quality"][value="'+quality+'"]');
  await until("(async()=>(await (await fetch('/view-stats')).json()).preference==="+JSON.stringify(quality)+")()");
}
await button('#settings-close');
await button('#trackpad-open');
const cursor = () => evaluate("(()=>{const r=document.querySelector('#trackpad-cursor').getBoundingClientRect();return {x:r.left,y:r.top};})()");
await button('#rail-keyboard'); await button('#rail-keyboard');
assert(await evaluate("!document.querySelector('#trackpad-surface').hidden"),'Mouse mode survives keyboard toggling');
const initial = await cursor(), target = await probePoint();
await drag(initial,target);
assert(Math.hypot((await cursor()).x-target.x,(await cursor()).y-target.y)<4);
n=await clicks();await click(target.x,target.y);await waitClicks(n+1);
await button('#trackpad-open');
assert(await evaluate("document.querySelector('#trackpad-surface').hidden"));
assert.equal(await clicks(),n+1,'Closing the touchpad does not click the remote desktop');

// A temporary mode must return to the previous selection, even on cancellation.
const setBehavior = (mode, value) => evaluate(`(() => {
    const select = document.getElementById('behavior-' + ${JSON.stringify(mode)});
    select.value = ${JSON.stringify(value)}; select.dispatchEvent(new Event('change')); return true;
})()`);
const pressed = mode => evaluate("document.querySelector('[data-mode=" + mode + "]').getAttribute('aria-pressed') === 'true'");
const centerOf = selector => evaluate("(()=>{const r=document.querySelector("+JSON.stringify(selector)+").getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2};})()");
await setBehavior('right','sticky');
await button('#right-click');at=await probePoint();
const stickyBefore=(await probeLog()).split('right\n').length;
await click(at.x,at.y);await click(at.x,at.y);await pause(150);
assert.equal((await probeLog()).split('right\n').length,stickyBefore+2);
assert(await pressed('right'));
await setBehavior('tablet','hold');
const tabletCenter=await centerOf('#tablet');
await send('Input.dispatchMouseEvent',{type:'mousePressed',...tabletCenter,button:'left',buttons:1,clickCount:1});
assert(await pressed('tablet'));
await send('Input.dispatchMouseEvent',{type:'mouseReleased',...tabletCenter,button:'left',buttons:0,clickCount:1});
assert(await pressed('right'));
await setBehavior('mouse','hold');
const mouseCenter=await centerOf('#trackpad-open');
await send('Input.dispatchMouseEvent',{type:'mousePressed',...mouseCenter,button:'left',buttons:1,clickCount:1});
assert(await pressed('mouse'));
await evaluate("window.dispatchEvent(new Event('blur'));true");
assert(await pressed('right'));assert(await evaluate("document.querySelector('#trackpad-surface').hidden"));
await send('Input.dispatchMouseEvent',{type:'mouseReleased',...mouseCenter,button:'left',buttons:0,clickCount:1});
await button('#right-click');
await setBehavior('right','once');await setBehavior('tablet','sticky');await setBehavior('mouse','sticky');

// Enable touch support before loading the mobile page so Chrome exposes the touch API.
await send('Emulation.setTouchEmulationEnabled',{enabled:true,maxTouchPoints:5});
await send('Emulation.setDeviceMetricsOverride',{width:780,height:430,deviceScaleFactor:1,mobile:true});
await send('Page.enable');
const nativeStub = await send('Page.addScriptToEvaluateOnNewDocument', {source:
  "window.qaCodecState='waiting';window.mode='hardware';window.qaRates=[];window.YanYiVideo={targetRate:v=>window.qaRates.push(v),decoderMode:()=>window.mode,selectDecoder:v=>window.mode=v,status:()=>window.qaCodecState,layout:()=>{}};"});
await evaluate("location.search='mobile=1';true");await pause(400);await ready();await fullscreen();
await until("!document.querySelector('#fps-dock') && document.querySelector('#rail-codec').textContent==='JPEG'");
assert.equal(await evaluate("typeof window.YanYiVideo?.status"),'function','Android Surface fixture installed before navigation');
await until("!document.querySelector('#keyboard-ime').disabled");
const desktopBox = () => evaluate("document.querySelector('#remote').getBoundingClientRect().toJSON()");
const originalBox = await desktopBox();
await until("window.qaRates.length>0");
const originalRate=await evaluate("window.qaRates.at(-1)");
await evaluate("window.qaRates=[];window.originalCanvas=document.querySelector('#remote canvas');true");
const changes = [60,120,0,30,120,60,originalRate].filter((v,i,a) => v !== (i ? a[i-1] : originalRate));
for (const rate of changes) {
  await evaluate("Array.from(document.querySelectorAll('input[name=rate]')).find(b=>Number(b.value)==="+rate+").click();true");
  await pause(60);
  assert(await evaluate("!document.querySelector('#fps-dock,#fps-menu,#fps-handle') && window.originalCanvas===document.querySelector('#remote canvas')"));
  assert.deepEqual(await desktopBox(),originalBox);
}
assert.deepEqual(await evaluate("window.qaRates"),changes);

await button('#rail-keyboard');
assert(await evaluate("document.activeElement.id==='ime-text' && document.querySelector('#keyboard-keys').hidden && document.querySelector('#keyboard').offsetHeight<=25 && getComputedStyle(document.querySelector('#ime-pane')).opacity==='0'"));
await evaluate("window.dispatchEvent(new CustomEvent('yanyi-ime',{detail:0.42}))");
const movedBox = await desktopBox();
assert(movedBox.top < originalBox.top && movedBox.height === originalBox.height && movedBox.width === originalBox.width);
await evaluate("window.dispatchEvent(new CustomEvent('yanyi-ime',{detail:0}))");
await until("document.querySelector('#keyboard').hidden");
assert.deepEqual(await desktopBox(),originalBox,'Dismissing the IME must restore the original desktop position');
await evaluate("window.qaCodecState='2 c2.test.avc.decoder'");
await until("document.querySelector('#rail-codec').textContent==='H.264'");
await button('#stats-open');
await until("document.querySelector('#stats-codec').textContent==='H.264 硬解' && document.querySelector('#stats-decoder').textContent==='c2.test.avc.decoder'");
await evaluate("document.querySelector('#decoder-mode').value='software';document.querySelector('#decoder-mode').dispatchEvent(new Event('change'));true");
await until("document.querySelector('#stats-codec').textContent==='H.264 软解'");
before=await probeLog();await button('#stats-fps');await button('#stats-close');
assert.equal(await probeLog(),before,'Connection panel must consume pointer input locally');
await evaluate("window.qaCodecState='failed'");
await until("document.querySelector('#rail-codec').textContent==='JPEG'");
await button('#stats-open');
await until("document.querySelector('#stats-codec').textContent.includes('已回退') && document.querySelector('#codec-names').hidden");
await button('#stats-close');
await send('Page.removeScriptToEvaluateOnNewDocument',{identifier:nativeStub.identifier});
const touch=(x,y,id)=>({x,y,id,radiusX:2,radiusY:2,force:1});
async function touchTap(p){await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(p.x,p.y,1)]});await pause(45);await send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});}
async function touchDrag(a,b,cancel=false){
  await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(a.x,a.y,1)]});
  for(let i=1;i<=8;i++){await send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[touch(a.x+(b.x-a.x)*i/8,a.y+(b.y-a.y)*i/8,1)]});await pause(18);}
  await send('Input.dispatchTouchEvent',{type:cancel?'touchCancel':'touchEnd',touchPoints:[]});await pause(160);
}
// Verify a single two-finger tap on the mobile page without carrying touch IDs across navigation.
await button('#trackpad-open');
const mouseTarget = await probePoint();
await drag(await cursor(),mouseTarget);
const clicksBeforePair = await clicks();
const rightCount=(await probeLog()).split('right\n').length;
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[{id:1,x:240,y:160},{id:2,x:280,y:160}]});
await send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
await pause(180);
assert.equal((await probeLog()).split('right\n').length,rightCount+1);
assert.equal(await clicks(),clicksBeforePair);
await button('#trackpad-open');
// Start both contacts entirely on the black margin of a shrunken desktop.
await button('#settings-open'); await evaluate("for(let i=0;i<16;i++)document.querySelector('#zoom-out').click();true");
await button('#settings-close');
const marginPair=(x,r)=>[touch(x-r,80,1),touch(x+r,80,2)];
const marginLog=await probeLog();
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:marginPair(270,22)});
await send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:marginPair(310,44)});
await send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
await pause(150);
assert(await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)>.27"));
assert.equal(await probeLog(),marginLog);await operation('#zoom-fit');
await setBehavior('right','hold');
const rightRail = await centerOf('#right-click');
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(rightRail.x,rightRail.y,1)]});
assert(await pressed('right'));
at=await probePoint();
const heldRightCount = (await probeLog()).split('right\n').length;
await click(at.x,at.y);
await until("(async()=>(await(await fetch('/probe-log')).text()).split('right\\n').length>"+heldRightCount+")()");
await send('Input.dispatchTouchEvent',{type:'touchCancel',touchPoints:[]});
assert.equal(await pressed('right'),false);
await setBehavior('right','once');
before=await probeLog();
const pinchCenter = await probePoint();
const pinchContacts = radius => [touch(pinchCenter.x-radius,pinchCenter.y,1),touch(pinchCenter.x+radius,pinchCenter.y,2)];
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:pinchContacts(30)});
for(let i=1;i<=8;i++){await send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:pinchContacts(30+i*6)});await pause(18);}
await send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});await pause(150);
assert(await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)>1.3"));
assert.equal(await probeLog(),before,'Pinch must not send remote input');
const finger = (type, x, y) => send('Input.dispatchTouchEvent', {
  type, touchPoints: type==='touchEnd'||type==='touchCancel' ? [] : [touch(x,y,1)]
});
const canvasLeft = () => evaluate("document.querySelector('#remote canvas').getBoundingClientRect().left");
await evaluate("window.YanYiVideo.layout = (...box) => { window.qaLastBox = box; }; window.qaCodecState = '4 c2.test.avc.decoder'");
await until("document.body.classList.contains('native-video') && !!window.qaLastBox");
const origin = await canvasLeft();
const videoX = await evaluate('window.qaLastBox[5]');
await finger('touchStart',300,190);
for (const dx of [8,18,11,-4]) {
  await finger('touchMove',300+dx,190);
  const shift = (await canvasLeft())-origin;
  assert(Math.abs(shift-dx)<1, 'Pan should follow each move 1:1 including reversal: '+dx+' => '+shift);
}
await until("Math.abs(window.qaLastBox[5]-("+videoX+"-4))<1");
await pause(570);
await finger('touchEnd');
await evaluate("window.qaCodecState='failed'");
await until("!document.body.classList.contains('native-video')");
assert.equal(await probeLog(),before,'Pausing mid-pan must not right-click');
transform=await evaluate("document.querySelector('#remote').style.transform");
await touchDrag({x:300,y:190},{x:375,y:225});
assert.notEqual(await evaluate("document.querySelector('#remote').style.transform"),transform);
assert.equal(await probeLog(),before,'One-finger zoom drag must not press or click remotely');
await touchDrag({x:320,y:190},{x:280,y:170},true);
assert.equal(await probeLog(),before,'Cancelling a drag must not click');
at=await probePoint();n=await clicks();
assert(await evaluate("document.elementFromPoint("+at.x+","+at.y+")?.tagName==='CANVAS'"),'Expected zoomed probe on canvas at '+JSON.stringify(at));
await evaluate(`window.tapTrace = [];
for (const kind of ['touchstart','touchend','gesturestart','gestureend']) {
  window.addEventListener(kind, e => tapTrace.push([kind,e.target.id || e.target.tagName,e.detail?.type]), {capture:true,once:true});
}`);
await touchTap(at);
try { await waitClicks(n+1); }
catch (error) { throw Error(String(error)+' at '+JSON.stringify(at)+' trace '+JSON.stringify(await evaluate('tapTrace'))); }
// Reproduce a WebView handing the last release to another surface. The next
// touchstart is a fresh sequence even when Android recycles a contact ID.
const recoverAt = await probePoint();
const recoverPair = radius => [touch(recoverAt.x-radius,recoverAt.y,1),touch(recoverAt.x+radius,recoverAt.y,2)];
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:recoverPair(24)});
await send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:recoverPair(40)});
await evaluate(`window.addEventListener('touchend', function swallowFinalRelease(e) {
  if (e.touches.length) return;
  window.removeEventListener('touchend', swallowFinalRelease, true);
  e.stopImmediatePropagation();
}, true)`);
await send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
at=await probePoint();
n=await clicks();
await touchTap(at);
try { await waitClicks(n+1); }
catch (error) { throw Error('First tap after interrupted pinch failed: '+error); }
before=await probeLog();
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(at.x,at.y,1)]});
await send('Input.dispatchTouchEvent',{type:'touchCancel',touchPoints:[]});
await pause(120);
assert.equal(await probeLog(),before,'A cancelled tap must not click the remote button');
await touchTap(at);
await waitClicks(n+2);
// Both points are inside the native button. A normal double-tap snaps within
// 50 CSS pixels in noVNC, which would miss small neighbouring controls at zoom.
const delta = 12;
const neighbor = {x:at.x+delta, y:at.y};
await touchTap(neighbor);
await waitClicks(n+3);
const presses = await evaluate("(async()=>(await(await fetch('/probe-presses')).json()).slice(-2))()");
const [p1,p2] = presses.map(msg => msg.split(' ').slice(1,3).map(Number));
const screen = await evaluate("document.querySelector('#remote canvas').getBoundingClientRect().width");
assert(Math.abs((p2[0]-p1[0])-delta*10000/screen)<35, 'Two rapid taps must hit distinct magnified coordinates: '+presses);
assert(Math.abs(p2[1]-p1[1])<20, 'Tapping across a row keeps the same remote Y');

// Verify the actual OS double-click message with a slightly displaced second tap.
await pause(520);
at=await probePoint();
before=await probeLog();
await touchTap(at);
await touchTap({x:at.x+4,y:at.y+1});
await until("(async()=>(await(await fetch('/probe-log')).text()).split('double\\n').length>"+before.split('double\n').length+")()");
const dbl = (await probeLog()).slice(before.length);
assert.equal(dbl.split('double\n').length-1,1);
assert.equal(dbl.split('press:Left\n').length-1,2);
const pair = await evaluate("(async()=>(await(await fetch('/probe-presses')).json()).slice(-2))()");
assert.equal(pair[0],pair[1],'Slight finger drift should still land on the first point');
const slowCount=await clicks();
await touchTap(at);await pause(420);await touchTap({x:at.x+4,y:at.y+1});
await waitClicks(slowCount+2);
const slowPair=await evaluate("(async()=>(await(await fetch('/probe-presses')).json()).slice(-2))()");
assert.notEqual(slowPair[0],slowPair[1],'Outside the tap-pair window the second contact keeps its own position');
async function verifyHold(p) {
  const initial = await probeLog();
  await finger('touchStart',p.x,p.y);
  await finger('touchMove',p.x+2,p.y+1);
  await pause(640);
  assert.equal(await probeLog(),initial,'A hold waits for a drag or release before choosing a button');
  await finger('touchEnd');
  for (let i=0;i<12&&!(await probeLog()).endsWith('right\n');i++) await pause(80);
  assert.equal((await probeLog()).slice(initial.length),'press:Right\nright\n','Stationary release opens the menu once');
}
await verifyHold(at);
before=await probeLog();
await finger('touchStart',at.x,at.y);
await pause(640);
await finger('touchMove',at.x+15,at.y);
await finger('touchMove',at.x+32,at.y+5);
await finger('touchEnd');
await pause(180);
const heldDrag=(await probeLog()).slice(before.length);
assert.equal(heldDrag.split('press:Left\n').length-1,1,'A hold and drag starts one text selection');
assert(!heldDrag.includes('Right'),'Selecting text never opens the context menu');
before=await probeLog();
await finger('touchStart',at.x,at.y);
await pause(160);await finger('touchCancel');
await pause(450);
assert.equal(await probeLog(),before,'Cancelling a pending hold must clear its timer');

for (let cycle = 0; cycle < 10; cycle++) {
  const center = await probePoint();
  const contacts = radius => [touch(center.x-radius,center.y,1),touch(center.x+radius,center.y,2)];
  const startRadius = cycle%2 ? 26 : 44;
  const endRadius = cycle%2 ? 44 : 26;
  const zoomBefore = await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)");
  const count = await clicks();
  await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:contacts(startRadius)});
  await send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:contacts(endRadius)});
  await send('Input.dispatchTouchEvent',{type:cycle%3 ? 'touchEnd' : 'touchCancel',touchPoints:[]});
  const zoomAfter = await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)");
  assert(Math.abs(zoomAfter-zoomBefore)>.15, 'Pinch changed the view on cycle '+cycle);
  await touchTap(await probePoint());
  await waitClicks(count+1);
}
at=await probePoint();
n=await clicks();
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(at.x,at.y,1)]});
await evaluate("window.dispatchEvent(new Event('blur'))");
await send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
await touchTap(at);
await waitClicks(n+1);
before=await probeLog();
const handoffZoom = await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)");
await finger('touchStart',310,190);
await finger('touchMove',325,190);
await pause(300);
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(325,190,1),touch(415,190,2)]});
await send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[touch(344,190,1),touch(396,190,2)]});
await finger('touchEnd');
assert(await evaluate("Number(document.querySelector('#remote canvas').dataset.yanyiZoom)<"+(handoffZoom-.15)),'Placing a second finger during a pan must switch directly to pinch');
assert.equal(await probeLog(),before,'Changing from pan to pinch sends no remote buttons');
await button('#right-click');
await touchDrag({x:320,y:190},{x:355,y:210});
assert.equal(await probeLog(),before,'Armed right click still allows safe local touch panning');
await button('#right-click');await operation('#zoom-fit');
await verifyHold(await probePoint());
before=await probeLog();
at=await probePoint();
await finger('touchStart',at.x,at.y);
await pause(300);
await send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[touch(at.x,at.y,1),touch(at.x+25,at.y,2)]});
await pause(300);
await finger('touchEnd');
await pause(80);
assert.equal(await probeLog(),before,'A late second finger disarms the pending right click');
await operation('[data-gkme="macros"]');
await evaluate("document.querySelector('#pad').contentWindow.gkme.closeSettings(true);true"); await pause(220);
assert(await evaluate("(()=>{const v=document.querySelector('#viewport').getBoundingClientRect(),p=document.querySelector('#pad').getBoundingClientRect();return v.width>200&&p.width>200&&p.left>=v.right;})()"));
assert(await evaluate("!document.querySelector('#fps-dock,#fps-handle,#fps-menu')"));
await button('#rail-keyboard');assert(await evaluate("!document.querySelector('#keyboard').hidden && !document.querySelector('#pad').hidden"));await button('#rail-keyboard');await button('#pad-close');
await evaluate("fetch('/test-pattern');true");
await until("document.querySelector('#remote canvas')?.width===320&&document.querySelector('#remote canvas').getContext('2d').getImageData(80,60,1,1).data[0]>200");
const colors=await evaluate("(()=>{const c=document.querySelector('#remote canvas').getContext('2d');return [[80,60],[240,60],[80,180],[240,180]].map(([x,y])=>Array.from(c.getImageData(x,y,1,1).data).slice(0,3));})()");
const expected=[[220,30,30],[30,210,30],[30,30,220],[220,210,30]];
colors.forEach((color,i)=>color.forEach((v,j)=>assert(Math.abs(v-expected[i][j])<12,JSON.stringify(colors))));
await screenshot('landscape-fullscreen');
await button('#settings-open');
assert(await evaluate("['#quality-options','#rate-options','#rotate','#zoom-fit','#return-yanyi'].every(id=>{const b=document.querySelector(id).getBoundingClientRect();return b.top>=0&&b.bottom<=innerHeight;})"));
assert(await evaluate("!document.querySelector('#rail-pad') && !!document.querySelector('#quick-gkme')"));
await screenshot('operations');await button('#quick-gkme');await screenshot('gkme-split');
assert(await evaluate("!document.querySelector('#gkme-tabs') && document.querySelector('#pad-close').getBoundingClientRect().top >= document.querySelector('#rail-keyboard').getBoundingClientRect().bottom"));
await evaluate("document.querySelector('#pad').contentWindow.gkme.layout.cb.onOpenSettings();true");
assert(await evaluate("document.querySelector('#pad').contentWindow.gkme._category==='assist'"));
await evaluate("document.querySelector('#pad').contentDocument.getElementById('pad-play').click();true"); await pause(220);
await send('Emulation.setDeviceMetricsOverride',{width:568,height:320,deviceScaleFactor:1,mobile:true});await pause(200);
assert(await evaluate("(()=>{const v=document.querySelector('#viewport').getBoundingClientRect(),p=document.querySelector('#pad').getBoundingClientRect();return v.width>240&&p.width>200&&p.left>=v.right&&p.right<=innerWidth;})()"));
assert(await evaluate("(()=>{const l=document.querySelector('#pad').contentWindow.gkme.layout;return l.buttons.filter(b=>b.visible).every(b=>{const r=l.gridRect(b);return r.x>=-.1 && r.y>=-.1 && r.x+r.w<=l.cssW+.1 && r.y+r.h<=l.cssH+.1;});})()"), 'Controls must fit the split viewport');
await button('#pad-close');await fullscreen();
await send('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});await pause(200);
await fullscreen();await button('#stats-open');await screenshot('portrait-stats');await button('#stats-close');await button('#settings-open');await button('#quick-gkme');
assert(await evaluate("(()=>{const v=document.querySelector('#viewport').getBoundingClientRect(), p=document.querySelector('#pad').getBoundingClientRect();return p.top>=v.bottom&&p.width>=v.width-20&&v.height>200;})()"),'Portrait split stacks the controls under the image');
await button('#pad-close');
await evaluate("location.search='mobile=1&blind=1';true");
await until("location.search==='?mobile=1&blind=1' && document.readyState!=='loading' && document.querySelector('#pad')?.contentWindow?.gkme?.conn?.connected && document.querySelector('#rail-keyboard')?.disabled===false");
await button('#rail-keyboard');assert(await evaluate("!document.querySelector('#keyboard').hidden&&document.querySelector('#keyboard').clientWidth>300"));await button('#keyboard-close');
assert(await evaluate("!document.querySelector('#pad').hidden"), 'Closing the blind keyboard restores the controller');
await button('#pad-close');await button('#settings-close');
assert(await evaluate("!document.querySelector('#pad').hidden"), 'Closing the blind tools returns to the controller');
await button('#pad-close');await button('#return-yanyi');
await until("location.search==='?action=return-to-yanyi'");
assert.deepEqual(errors,[]);
console.log('PASS: landscape and portrait toolbars, immersive mode, live stats, rotated pointer input, mouse and touch gestures, keyboard, GKME macros, split and blind sessions, JPEG color fidelity.');
await send('Browser.close').catch(()=>{});ws.close();
