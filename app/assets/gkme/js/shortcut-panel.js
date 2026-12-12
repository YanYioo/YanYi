export function bindShortcutPanel(choices, keyNames, send) {
    const el = id => document.getElementById(id);
    const panel = el('shortcut-panel'), grid = el('keyboard-shortcuts'), toggle = el('shortcuts-open');
    const handle = el('shortcut-handle'), options = el('shortcut-options');
    const cols = el('shortcut-cols'), rows = el('shortcut-rows');
    const key = 'yanyi.shortcuts.v1';
    const idFor = keys => keys.join('-');
    let state = {cols:3, rows:2, x:0.62, y:0.15, selected:choices.slice(0,6).map(c => idFor(c[2]))};
    try { Object.assign(state, JSON.parse(localStorage.getItem(key))); } catch {}
    const clamp = (n,min,max) => Math.max(min, Math.min(max,n));
    const number = (v,fallback,min,max) => Number.isFinite(v) ? clamp(v,min,max) : fallback;
    state.cols = Math.round(number(state.cols,3,1,6)); state.rows = Math.round(number(state.rows,2,1,6));
    state.x = number(state.x,.62,0,1); state.y = number(state.y,.15,0,1);
    const entries = new Map(choices.map(c => [idFor(c[2]), c]));
    const describe = keys => keys.map(k => keyNames.get(k)).join('+');
    function addCustom(keys) {
        const id = idFor(keys);
        if (!entries.has(id)) entries.set(id, [describe(keys), describe(keys), keys]);
    }
    if (Array.isArray(state.custom)) {
        for (const keys of state.custom) {
            if (Array.isArray(keys) && keys.length > 1 && keys.every(k => keyNames.has(k)) &&
                new Set(keys).size === keys.length) addCustom(keys);
        }
    }
    const builtIn = new Set(choices.map(c => idFor(c[2])));
    state.custom = [...entries.values()].filter(c => !builtIn.has(idFor(c[2]))).map(c => c[2]);
    state.selected = Array.isArray(state.selected) ? [...new Set(state.selected.filter(id => entries.has(id)))] : [];
    if (!state.selected.length) state.selected.push(idFor(choices[0][2]));
    const save = () => { try { localStorage.setItem(key, JSON.stringify(state)); } catch {} };
    function position() {
        if (panel.hidden) return;
        panel.style.left = state.x * Math.max(0, innerWidth-panel.offsetWidth) + 'px';
        panel.style.top = state.y * Math.max(0, innerHeight-panel.offsetHeight) + 'px';
    }
    function render() {
        grid.replaceChildren();
        panel.style.setProperty('--cols',state.cols); panel.style.setProperty('--rows',state.rows);
        for (const id of state.selected) {
            const [label,caption,keys] = entries.get(id);
            const button = document.createElement('button');
            button.dataset.shortcut = id; button.textContent = label; button.title = caption; button.onclick = () => send(keys);
            grid.appendChild(button);
        }
        position();
    }
    for (const [select,field] of [[cols,'cols'],[rows,'rows']]) {
        for (let i = 1; i <= 6; i++) select.add(new Option(i,i));
        select.value = state[field];
        select.onchange = () => { state[field] = Number(select.value); render(); save(); };
    }
    function option([label,caption,keys]) {
        const id = idFor(keys), wrapper = document.createElement('label'), check = document.createElement('input');
        check.type = 'checkbox'; check.checked = state.selected.includes(id);
        check.onchange = () => {
            if (!check.checked && state.selected.length === 1) { check.checked = true; return; }
            if (check.checked) state.selected.push(id); else state.selected = state.selected.filter(item => item !== id);
            render(); save();
        };
        check.dataset.choice = id;
        wrapper.title = caption; wrapper.append(check, label);
        return wrapper;
    }
    for (const choice of choices) options.appendChild(option(choice));

    const custom = el('shortcut-custom'), draft = el('shortcut-draft'), picker = el('shortcut-picker');
    const add = el('shortcut-add'), clear = el('shortcut-reset');
    function renderCustom() {
        custom.replaceChildren();
        for (const keys of state.custom) {
            const id = idFor(keys), row = document.createElement('div'), remove = document.createElement('button');
            remove.type = 'button'; remove.textContent = '删除';
            remove.setAttribute('aria-label', '删除 ' + describe(keys));
            remove.onclick = () => {
                state.custom = state.custom.filter(k => idFor(k) !== id);
                entries.delete(id);
                state.selected = state.selected.filter(item => item !== id);
                if (!state.selected.length) {
                    state.selected.push(idFor(choices[0][2]));
                    options.querySelector('input').checked = true;
                }
                renderCustom(); render(); save();
            };
            row.append(option(entries.get(id)), remove);
            custom.appendChild(row);
        }
    }
    const picked = new Set();
    // Hold modifiers first even if they were selected after a letter.
    const combination = () => [...picked].sort((a,b) => Number(b >= 224) - Number(a >= 224));
    function updateDraft(message) {
        draft.textContent = message || describe(combination()) || '点选单键或依次选择组合键';
        clear.disabled = add.disabled = !picked.size;
        for (const button of picker.children) {
            button.setAttribute('aria-pressed', String(picked.has(Number(button.dataset.code))));
        }
    }
    for (const [code,label] of [...keyNames].sort(([a],[b]) => Number(b >= 224) - Number(a >= 224))) {
        const button = document.createElement('button');
        button.type = 'button'; button.dataset.code = code; button.textContent = label;
        button.onclick = () => {
            if (picked.has(code)) picked.delete(code); else picked.add(code);
            updateDraft();
        };
        picker.appendChild(button);
    }
    clear.onclick = () => { picked.clear(); updateDraft(); };
    add.onclick = () => {
        const keys = combination(), id = idFor(keys);
        if (!keys.length) return;
        if (!entries.has(id)) {
            addCustom(keys);
            state.custom.push(keys);
        }
        if (!state.selected.includes(id)) state.selected.push(id);
        renderCustom();
        const check = options.querySelector('[data-choice="' + id + '"]');
        if (check) check.checked = true;
        render(); save();
        grid.scrollTop = grid.scrollHeight;
        picked.clear(); updateDraft('已添加 ' + describe(keys));
    };
    renderCustom(); updateDraft();
    function show(visible) { panel.hidden = !visible; toggle.setAttribute('aria-expanded',String(visible)); position(); }
    toggle.onclick = () => show(panel.hidden);
    el('shortcuts-close').onclick = () => show(false);
    let drag;
    handle.onpointerdown = e => {
        if (e.button !== 0 || drag) return;
        drag = {id:e.pointerId, dx:e.clientX-panel.offsetLeft, dy:e.clientY-panel.offsetTop};
        handle.setPointerCapture(e.pointerId);
    };
    handle.onpointermove = e => {
        if (drag?.id !== e.pointerId) return;
        state.x = clamp((e.clientX-drag.dx)/Math.max(1,innerWidth-panel.offsetWidth),0,1);
        state.y = clamp((e.clientY-drag.dy)/Math.max(1,innerHeight-panel.offsetHeight),0,1);
        position();
    };
    handle.onlostpointercapture = () => { drag = null; save(); };
    window.addEventListener('resize',position);
    render();
    return {enable(active) { toggle.disabled = !active; if (!active) show(false); }};
}
