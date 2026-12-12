// Map GKME's effective output, including macro playback, to the assisted display.
(() => {
  const storage = 'yanyi.gkme.touchMap.v1';
  let bindings = {};
  try { bindings = JSON.parse(localStorage.getItem(storage)) || {}; } catch (_) {}
  let previous = new Set(), binding = false, selected = null;
  const mapStorage = 'yanyi.gkme.keyMap.v1';
  const defaults = [
    ['buttons0','A','key 44'], ['buttons1','B','key 41'], ['buttons2','X','key 21'], ['buttons3','Y','key 8'],
    ['buttons4','LB','key 20'], ['buttons5','RB','key 9'], ['buttons6','LT','mb 1'], ['buttons7','RT','mb 0'],
    ['buttons8','选择','key 43'], ['buttons9','开始','key 40'], ['buttons10','L3','key 225'], ['buttons11','R3','key 224'],
    ['leftStickY-1','左摇杆 ↑','key 26'], ['leftStickY1','左摇杆 ↓','key 22'],
    ['leftStickX-1','左摇杆 ←','key 4'], ['leftStickX1','左摇杆 →','key 7'],
    ['rightStickY-1','右摇杆 ↑','key 82'], ['rightStickY1','右摇杆 ↓','key 81'],
    ['rightStickX-1','右摇杆 ←','key 80'], ['rightStickX1','右摇杆 →','key 79'],
    ['dpad0','方向 ↑','key 82'], ['dpad1','方向 ↓','key 81'], ['dpad2','方向 ←','key 80'], ['dpad3','方向 →','key 79'],
    ['buttons16','主页',''], ['buttons17','触控板',''],
  ];
  const map = Object.fromEntries(defaults.map(([source,,output]) => [source,output]));
  try {
    const saved = JSON.parse(localStorage.getItem(mapStorage));
    for (const key of Object.keys(map)) {
      if (typeof saved?.[key] === 'string' && /^(?:key (?:[4-9]|[1-9]\d|22[4-9]|23[01])|mb [0-4])?$/.test(saved[key])) map[key] = saved[key];
    }
  } catch {}
  function editMapping(doc, names) {
    const modal = doc.getElementById('pad-keys'), list = doc.getElementById('pad-key-list');
    list.replaceChildren();
    const entries = [['','不映射'],['mb 0','鼠标左键'],['mb 1','鼠标右键'],['mb 2','鼠标中键'],
      ['mb 3','鼠标后退'],['mb 4','鼠标前进'],...[...names].map(([code,label])=>['key '+code,label])];
    const selects = defaults.map(([source,label]) => {
      const row = doc.createElement('label'), select = doc.createElement('select');
      for (const [value,text] of entries) select.add(new Option(text,value));
      select.value = map[source]; select.dataset.source = source;
      row.append(label, select); list.appendChild(row);
      return select;
    });
    doc.getElementById('pad-default').onclick = () => selects.forEach((s,i) => s.value = defaults[i][2]);
    doc.getElementById('pad-none').onclick = () => selects.forEach(s => s.value = '');
    doc.getElementById('pad-keys-close').onclick = () => modal.close();
    doc.getElementById('pad-done').onclick = () => {
      for (const s of selects) map[s.dataset.source] = s.value;
      try { localStorage.setItem(mapStorage, JSON.stringify(map)); } catch {}
      modal.close();
    };
    modal.showModal();
  }
  // Several controls can hold the same key. Only send transitions of the union.
  let held = new Set(), socket, attached = false;
  function output(active, ws) {
    if (socket !== ws) { held.clear(); socket = ws; }
    const next = new Set();
    if (!binding) for (const key of active) {
      if (bindings[key]) continue;
      const m = /^(key|modifiers|mouseButtons)(\d+)$/.exec(key);
      if (m) next.add((m[1] === 'mouseButtons' ? 'mb ' : 'key ') + (Number(m[2]) + (m[1] === 'modifiers' ? 224 : 0)));
      else if (attached && !window.frameElement.hidden) {
        const source = key === 'leftTrigger' ? 'buttons6' : key === 'rightTrigger' ? 'buttons7' :
          /^buttons1[2-5]$/.test(key) ? 'dpad' + (Number(key.slice(7)) - 12) : key;
        if (map[source] && !bindings[source]) next.add(map[source]);
      }
    }
    for (const key of held) if (!next.has(key)) ws.send(key + ' 0');
    for (const key of next) if (!held.has(key)) ws.send(key + ' 1');
    held = next;
  }
  const tools = document.createElement('div');
  tools.style.cssText = 'position:fixed;bottom:2px;left:50%;transform:translateX(-50%);z-index:15;background:#222;color:white';
  const button = document.createElement('button');
  button.textContent = '映射到远端触点';
  tools.appendChild(button);
  document.body.appendChild(tools);
  const overlay = document.createElement('div');
  overlay.style.cssText = 'position:fixed;inset:0;background:#282828;z-index:10000;display:none;align-items:center;justify-content:center;flex-direction:column;color:white';
  const hint = document.createElement('span'), target = document.createElement('img'), cancel = document.createElement('button');
  target.alt = '点击对应的远端位置';
  target.style.cssText = 'display:block;max-width:95%;max-height:78%;width:auto;height:auto;touch-action:none';
  const fallback = 'data:image/svg+xml,' + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="640" height="360"><rect width="100%" height="100%" fill="#444"/><path d="M320 0v360M0 180h640" stroke="#999"/></svg>');
  cancel.textContent = '取消';
  overlay.append(hint, target, cancel); document.body.appendChild(overlay);
  let selectRemotePoint, closeSelection;
  function savePoint(x, y) {
    if (!binding || !selected) return;
    if (x == null) delete bindings[selected];
    else bindings[selected] = [x, y];
    try { localStorage.setItem(storage, JSON.stringify(bindings)); } catch {}
    finish();
  }
  function label(text) {
    button.textContent = attached ? (binding ? '取消' : '触点') : text;
    button.title = text;
  }
  function finish() {
    closeSelection?.();
    closeSelection = null;
    binding=false;selected=null;overlay.style.display='none';label('映射到远端触点');
  }
  cancel.onclick = finish;
  button.onclick = () => {
    if (binding) return finish();
    binding=true;label('按要绑定的键（点此取消）');
  };
  target.onpointerdown = e => {
    if (!selected) return;
    const r=target.getBoundingClientRect();
    savePoint(Math.round(10000*(e.clientX-r.left)/r.width),Math.round(10000*(e.clientY-r.top)/r.height));
  };
  // Keep one slot per mapped point, even when multiple keys share a binding.
  // Slot zero belongs to the remote screen so it can drag while buttons are held.
  const contacts = new Map();
  let contactSocket;
  function syncContacts(active, ws, state) {
    if (contactSocket !== ws) {
      contacts.clear();
      contactSocket = ws;
    }
    const valid = point => Array.isArray(point) && point.length === 2 &&
      point.every(n => Number.isInteger(n) && n >= 0 && n <= 10000);
    const wanted = new Map();
    if (!binding && state) {
      for (const key of active) {
        const point = bindings[key];
        if (valid(point) && !['leftStick','rightStick'].some(axis => key.startsWith(axis) && valid(bindings[axis])))
          wanted.set(point.join(' '), point.join(' '));
      }
      for (const axis of ['leftStick','rightStick']) {
        const center = bindings[axis];
        if (!valid(center)) continue;
        const dx = state[axis+'X']/32767, dy = state[axis+'Y']/32767;
        const distance = Math.hypot(dx,dy);
        if (!(distance > (contacts.has(axis) ? .08 : .12))) continue;
        const aspect = bindings[axis+'Aspect'] || 1;
        const radius = (window.gkme?.settings.stickRadius || 12) * 100 / Math.max(1, distance);
        const bound = n => Math.min(10000,Math.max(0,Math.round(n)));
        wanted.set(axis, [bound(center[0]+dx*radius/Math.max(1,aspect)),
          bound(center[1]+dy*radius*Math.min(1,aspect))].join(' '));
      }
    }
    for (const [key,p] of contacts) if (!wanted.has(key)) {
      ws.send('contact '+p.id+' '+p.point+' 0');
      contacts.delete(key);
    }
    const used = new Set([...contacts.values()].map(p => p.id));
    const now = performance.now();
    for (const [key,point] of wanted) {
      let p = contacts.get(key);
      if (!p) {
        if (contacts.size >= 8) continue;
        let id = 1;
        while (used.has(id)) id++;
        used.add(id);
        if (key.endsWith('Stick')) ws.send('contact '+id+' '+bindings[key].join(' ')+' 1');
        p = {id};
        contacts.set(key,p);
      }
      if (point === p.point || now-p.time < 16) continue;
      p.time = now;
      p.point = point;
      ws.send('contact '+p.id+' '+point+' 1');
    }
  }
  function bindStick(axis) {
    finish();
    releaseContacts();
    binding=true;
    selected=axis;
    closeSelection=selectRemotePoint?.((x,y,aspect)=>{
      if (aspect) bindings[axis+'Aspect']=aspect;
      savePoint(x,y);
    },finish,'点选远端摇杆中心');
    if (!closeSelection) { finish(); return false; }
    return true;
  }
  function releaseContacts() {
    if (contactSocket?.readyState === 1) syncContacts([], contactSocket);
  }
  window.addEventListener('blur', releaseContacts);
  document.addEventListener('visibilitychange', () => { if (document.hidden) releaseContacts(); });
  function keys(s) {
    const active = new Set();
    for (const field of ['buttons','dpad','mouseButtons','modifiers']) {
      for(let i=0;i<32;i++) if((s[field]>>>i)&1) active.add(field+i);
    }
    for(const code of s.scanCodes)active.add('key'+code);
    for(const field of ['leftTrigger','rightTrigger'])if(s[field]>32)active.add(field);
    for (const field of ['leftStickX','leftStickY','rightStickX','rightStickY']) {
      const direction = field + Math.sign(s[field]);
      if (Math.abs(s[field]) > (previous.has(direction) ? 9000 : 12000)) active.add(direction);
    }
    return active;
  }
  window.yanyiAssist={editMapping, bindStick, cancelMapping:finish, toggleMapping:()=>button.click(), isMapping:()=>binding, attachTools(pickPoint){
    attached = true;
    selectRemotePoint = pickPoint;
    tools.remove();
    label('映射到远端触点');
  },setLive(live){
    label(live?'映射到远端触点':'设置触点映射（离线）');
  },input(s,ws){
    const active=keys(s);
    if (ws?.readyState === 1 && ws.yanyiTouch) syncContacts(active,ws,s);
    if(ws && ws.readyState===1 && ws.yanyiNative) {
      output(active, ws);
      if(!binding && (s.mouseDx || s.mouseDy || s.mouseWheel || s.mousePan))ws.send('move '+[s.mouseDx,s.mouseDy,s.mouseWheel,s.mousePan].map(v=>Math.max(-2000,Math.min(2000,v|0))).join(' '));
    }
    for(const key of active) {
      if(previous.has(key))continue;
      if(binding && !selected){
        selected=key;
        closeSelection = selectRemotePoint?.(savePoint, finish);
        if (closeSelection) continue;
        hint.textContent='选择这个键要点击的远端位置';target.onerror=()=>{target.onerror=null;target.src=fallback;};
        target.src='frame?t='+Date.now();overlay.style.display='flex';
      } else if(!binding && bindings[key] && ws && !ws.yanyiTouch && ws.readyState===1){
        ws.send('tap '+bindings[key].join(' '));
      }
    }
    previous=active;
  }};
})();
