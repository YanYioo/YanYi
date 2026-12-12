// Android preview HUD. The full-size layer never participates in hit testing;
// only the small handle and its open menu accept touch input.
export function createFpsDock(rate, onChange, viewport = document.body) {
  const root = document.createElement('div');
  root.id = 'fps-dock';
  const handle = document.createElement('button');
  handle.id = 'fps-handle';
  handle.type = 'button';
  handle.setAttribute('aria-label', '预览帧率，点击切换或拖动贴边');
  handle.setAttribute('aria-expanded', 'false');
  const menu = document.createElement('div');
  menu.id = 'fps-menu'; menu.hidden = true;
  for (const value of [30, 60, 120, 0]) {
    const button = document.createElement('button');
    button.type = 'button'; button.dataset.rate = value;
    button.textContent = value ? value + ' 帧' : '最高';
    button.onclick = () => {
      rate.value = String(value); onChange(); closeMenu(); update();
    };
    menu.appendChild(button);
  }
  root.append(handle, menu); document.body.appendChild(root);
  const key = 'yanyi.preview.dock.v1';
  let anchor = {edge:'top', ratio:.5}, drag, suppressClick = false, fps = null;
  try {
    const saved = JSON.parse(localStorage.getItem(key));
    if (saved && ['top','bottom','left','right'].includes(saved.edge) && Number.isFinite(saved.ratio)) {
      anchor = {edge:saved.edge, ratio:Math.max(0,Math.min(1,saved.ratio))};
    }
  } catch (_) {}
  const clamp = (v, a, b) => Math.max(a, Math.min(Math.max(a,b),v));
  function bounds() {
    const css = getComputedStyle(root), r = root.getBoundingClientRect();
    const area = viewport.getBoundingClientRect();
    const rail = document.getElementById('left-controls'), railRect = rail?.getBoundingClientRect();
    const left = Math.max(area.left,parseFloat(css.paddingLeft)||0,railRect?.right || 0)+6;
    const top = Math.max(area.top,parseFloat(css.paddingTop)||0)+6;
    const right = Math.min(area.right, r.width-(parseFloat(css.paddingRight)||0));
    const bottom = Math.min(area.bottom,r.height-(parseFloat(css.paddingBottom)||0));
    return {left,top,right:Math.max(left,right-6-handle.offsetWidth),bottom:Math.max(top,bottom-6-handle.offsetHeight)};
  }
  function place(x,y) {
    const b = bounds();
    handle.style.left = clamp(x,b.left,b.right)+'px';
    handle.style.top = clamp(y,b.top,b.bottom)+'px';
  }
  function restore() {
    const b = bounds(), horizontal = anchor.edge === 'top' || anchor.edge === 'bottom';
    place(horizontal ? b.left+(b.right-b.left)*anchor.ratio : anchor.edge==='left' ? b.left : b.right,
      horizontal ? anchor.edge==='top' ? b.top : b.bottom : b.top+(b.bottom-b.top)*anchor.ratio);
    closeMenu();
  }
  function snap() {
    const b = bounds(), x = parseFloat(handle.style.left), y = parseFloat(handle.style.top);
    const distances = [['left',x-b.left],['right',b.right-x],['top',y-b.top],['bottom',b.bottom-y]];
    distances.sort((a,b)=>a[1]-b[1]);
    const edge=distances[0][0], horizontal=edge==='top'||edge==='bottom';
    anchor={edge,ratio:horizontal ? (x-b.left)/Math.max(1,b.right-b.left) : (y-b.top)/Math.max(1,b.bottom-b.top)};
    try {localStorage.setItem(key,JSON.stringify(anchor));} catch (_) {}
    restore();
  }
  function closeMenu() {menu.hidden=true;handle.setAttribute('aria-expanded','false');}
  function update() {
    handle.textContent = fps == null ? '等待画面' : fps+' FPS';
    handle.title = '目标帧率 · '+(rate.value==='0'?'最高':rate.value+' 帧');
    for (const button of menu.children) button.setAttribute('aria-pressed',String(button.dataset.rate===rate.value));
  }
  handle.onpointerdown = e => {
    if (!e.isPrimary) return;
    suppressClick=false;
    drag={id:e.pointerId,x:e.clientX,y:e.clientY,left:parseFloat(handle.style.left),top:parseFloat(handle.style.top),moved:false};
    handle.setPointerCapture(e.pointerId);
  };
  handle.onpointermove = e => {
    if (!drag || e.pointerId!==drag.id) return;
    const dx=e.clientX-drag.x, dy=e.clientY-drag.y;
    if (Math.hypot(dx,dy)>6) drag.moved=true;
    if (drag.moved) {closeMenu();place(drag.left+dx,drag.top+dy);}
  };
  handle.onpointerup = e => {
    if (!drag || e.pointerId!==drag.id) return;
    suppressClick=drag.moved; drag=null;
    if (suppressClick) snap();
  };
  handle.onpointercancel = () => {drag=null;suppressClick=true;restore();};
  handle.onclick = () => {
    if (suppressClick) {suppressClick=false;return;}
    if (!menu.hidden) return closeMenu();
    update();menu.hidden=false;handle.setAttribute('aria-expanded','true');
    const r=handle.getBoundingClientRect(), b=bounds();
    menu.style.left=clamp(r.left,b.left,b.right+handle.offsetWidth-menu.offsetWidth)+'px';
    menu.style.top=clamp(r.bottom+5,b.top,b.bottom+handle.offsetHeight-menu.offsetHeight)+'px';
  };
  document.addEventListener('pointerdown',e=>{if(!handle.contains(e.target)&&!menu.contains(e.target))closeMenu();},true);
  document.addEventListener('keydown',e=>{if(e.key==='Escape')closeMenu();});
  new ResizeObserver(restore).observe(root);
  new ResizeObserver(restore).observe(viewport);
  update();restore();
  return {
    update(value){fps=value;update();},
    visible(value){if(root.hidden===!value)return;root.hidden=!value;if(!value)closeMenu();else restore();},
  };
}
