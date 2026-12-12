import {bindShortcutPanel} from './shortcut-panel.js';
export function createRemoteKeyboard(send, onMode = () => {}) {
    const root = document.getElementById('keyboard-keys');
    const fullTab = document.getElementById('keyboard-full');
    const tip = document.getElementById('keyboard-tip');
    const held = new Set(), pointers = new Map(), buttons = new Map();
    const letters = text => [...text].map(c => [c, c.charCodeAt(0) - 65 + 4]);
    const rows = [
        [['Esc',41], ...Array.from({length:12}, (_,i) => ['F'+(i+1),58+i])],
        [['`',53], ...Array.from({length:10}, (_,i) => [String((i+1)%10), 30+i]), ['−',45], ['=',46], ['⌫',42,'wide']],
        [['Tab',43], ...letters('QWERTYUIOP'), ['[',47], [']',48], ['\\',49]],
        [['Caps',57], ...letters('ASDFGHJKL'), [';',51], ["'",52], ['Enter',40,'wide']],
        [['Shift',225,'wide'], ...letters('ZXCVBNM'), [',',54], ['.',55], ['/',56], ['↑',82]],
        [['Ctrl',224], ['Win',227], ['Alt',226], ['空格',44,'space'], ['←',80], ['↓',81], ['→',79], ['Del',76]],
        [['PrtSc',70],['ScrLk',71],['Pause',72],['Ins',73],['Home',74],['PgUp',75],['End',77],['PgDn',78]],
    ];
    const numberPad = document.createElement('details');
    const numberLabel = document.createElement('summary'); numberLabel.textContent = '数字小键盘';
    numberPad.appendChild(numberLabel);
    rows.push([['Num',83],['÷',84],['×',85],['−',86],['+',87],['Enter',88]],
        Array.from({length:9}, (_,i)=>[String(i+1),89+i]).concat([['0',98],['.',99]]));
    function setKey(code, down) {
        if (held.has(code) === down) return;
        if (down) held.add(code); else held.delete(code);
        send(`key ${code} ${Number(down)}`);
        buttons.get(code)?.classList.toggle('held', down);
        buttons.get(code)?.setAttribute('aria-pressed', String(down));
    }
    for (const row of rows) {
        const line = document.createElement('div'); line.className = 'key-row';
        for (const [label, code, style] of row) {
            const button = document.createElement('button');
            button.type = 'button'; button.textContent = label; button.dataset.key = code;
            button.setAttribute('aria-label', label === '⌫' ? '退格' : label);
            button.setAttribute('aria-pressed', 'false');
            if (style) button.className = style;
            buttons.set(code, button);
            const modifier = code >= 224;
            button.onpointerdown = e => {
                if (e.button !== 0) return;
                e.preventDefault(); button.setPointerCapture(e.pointerId);
                if (modifier) setKey(code, !held.has(code));
                else { pointers.set(e.pointerId, code); setKey(code, true); }
            };
            const up = e => {
                const key = pointers.get(e.pointerId);
                if (key != null) { pointers.delete(e.pointerId); if (![...pointers.values()].includes(key)) setKey(key, false); }
            };
            button.onpointerup = button.onpointercancel = button.onlostpointercapture = up;
            // Keyboard / assistive activation, with no duplicate click after a pointer press.
            button.onclick = e => {
                if (e.detail !== 0) return;
                if (modifier) setKey(code, !held.has(code)); else { setKey(code, true); setKey(code, false); }
            };
            line.appendChild(button);
        }
        if (row[0][1] === 83 || row[0][1] === 89) numberPad.appendChild(line); else root.appendChild(line);
    }
    root.appendChild(numberPad);
    function release() { pointers.clear(); for (const key of [...held]) setKey(key, false); }
    const common = [
        ['复制','Ctrl + C',[224,6]], ['粘贴','Ctrl + V',[224,25]], ['全选','Ctrl + A',[224,4]],
        ['撤销','Ctrl + Z',[224,29]], ['保存','Ctrl + S',[224,22]], ['切换窗口','Alt + Tab',[226,43]],
        ['Esc','退出当前操作',[41]], ['Tab','下一项',[43]], ['Enter','回车',[40]],
        ['⌫','退格',[42]], ['↑','上',[82]], ['↓','下',[81]],
    ];
    const choices = [...common];
    const keyNames = new Map(rows.flat().map(([label,code]) =>
        [code, code >= 84 && code <= 99 ? 'Num' + label : label]));
    for (const [i, name] of ['Ctrl','Shift','Alt','Win'].entries()) keyNames.set(228+i, '右'+name);
    for (const [code,label] of keyNames) {
        if (!choices.some(([, , keys]) => keys.length === 1 && keys[0] === code)) choices.push([label, label, [code]]);
    }
    const shortcuts = bindShortcutPanel(choices, keyNames, keys => {
        release();
        for (const key of keys) setKey(key,true);
        for (const key of [...keys].reverse()) setKey(key,false);
    });
    const imeTab = document.getElementById('keyboard-ime'), ime = document.getElementById('ime-pane');
    const input = document.getElementById('ime-text');
    const sentinel = '\u200b';
    let composing = false, flushTimer;
    const resetInput = () => { input.value = sentinel; input.setSelectionRange(1,1); };
    function stroke(code) { setKey(code,true); setKey(code,false); }
    function flush() {
        if (composing || imeTab.disabled) return;
        const value = input.value.startsWith(sentinel) ? input.value.slice(1) : input.value;
        if (value) {
            const bytes = new TextEncoder().encode(value);
            if (!send('text ' + btoa(String.fromCharCode(...bytes)))) return;
        }
        resetInput();
    }
    input.oncompositionstart = () => { clearTimeout(flushTimer); composing = true; };
    input.oncompositionend = () => { composing = false; flushTimer = setTimeout(flush,0); };
    input.oninput = event => {
        if (composing || event.isComposing) return;
        clearTimeout(flushTimer);
        if (!input.value && event.inputType === 'deleteContentBackward') stroke(42);
        flush();
    };
    input.onbeforeinput = event => {
        if (composing || event.isComposing || !event.cancelable) return;
        const key = {deleteContentBackward:42,deleteContentForward:76,insertParagraph:40,insertLineBreak:40}[event.inputType];
        if (key) { event.preventDefault(); stroke(key); resetInput(); }
    };
    input.onkeydown = event => {
        if (composing || event.isComposing || event.keyCode === 229) return;
        const code = {Enter:40,Backspace:42,Delete:76,Tab:43,ArrowLeft:80,ArrowRight:79,ArrowUp:82,ArrowDown:81}[event.key];
        if (code) { event.preventDefault(); event.stopPropagation(); stroke(code); }
    };
    resetInput();
    function mode(name) {
        const full = name === 'full';
        release(); root.hidden = !full; ime.hidden = full;
        imeTab.setAttribute('aria-selected', String(!ime.hidden));
        onMode(!full);
        if (ime.hidden) input.blur(); else input.focus({preventScroll:true});
        fullTab.setAttribute('aria-selected', String(full));
        tip.textContent = full ? 'Ctrl / Shift / Alt 可点亮组合使用；收起键盘后释放。' : '选字即输入到电脑，回车与退格跟随手机键盘。';
    }
    // Keep the IME focused through pointerdown so Android cannot hide the
    // switch strip before the click reaches it.
    fullTab.onpointerdown = event => event.preventDefault();
    fullTab.onclick = () => mode('full');
    imeTab.onclick = () => mode('ime'); imeTab.disabled = true; mode('full');
    window.addEventListener('blur', release);
    document.addEventListener('visibilitychange', () => { if (document.hidden) release(); });
    return {
        release, shortcuts, keyNames,
        openIme() { if (!imeTab.disabled) mode('ime'); },
        allowText(enabled) { imeTab.disabled = !enabled; },
    };
}
