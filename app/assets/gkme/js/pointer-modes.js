// A held shortcut temporarily overrides the selected mode. Pointer IDs keep two
// overlapping holds independent, including when the older finger lifts first.
export function bindPointerModes(change) {
    const buttons = [...document.querySelectorAll('#left-controls [data-mode]')];
    const held = new Map();
    const policies = new Map(), presses = new Map();
    let latched = false;
    let selected = 'direct', effective = 'direct', enabled = false;

    function render() {
        let next = selected;
        for (const mode of held.values()) next = mode;
        if (!enabled) next = 'direct';
        if (next !== effective) {
            effective = next;
            change(next);
        }
        for (const button of buttons) {
            button.setAttribute('aria-pressed', String(button.dataset.mode === effective));
            button.classList.toggle('locked', latched && selected === effective && button.dataset.mode === selected);
            button.disabled = !enabled;
        }
    }
    function release(id) {
        if (held.delete(id)) render();
    }
    function clearHolds() {
        for (const press of presses.values()) clearTimeout(press.timer);
        presses.clear();
        held.clear();
        render();
    }
    for (const button of buttons) {
        const mode = button.dataset.mode;
        const select = document.getElementById('behavior-' + mode);
        const storage = 'yanyi.pointerBehavior.' + mode;
        try {
            const saved = localStorage.getItem(storage);
            if ([...select.options].some(option => option.value === saved)) select.value = saved;
        } catch {}
        policies.set(mode, select.value);
        select.onchange = () => {
            policies.set(mode, select.value);
            try { localStorage.setItem(storage, select.value); } catch {}
            if (selected === mode) { selected = 'direct'; latched = false; }
            clearHolds();
        };
        const trigger = document.getElementById('trigger-' + mode);
        if (trigger) {
            const key = 'yanyi.trigger.' + mode;
            try {
                const saved = localStorage.getItem(key);
                if (['both','tap','long'].includes(saved)) trigger.value = saved;
            } catch {}
            select.disabled = trigger.value === 'long';
            trigger.onchange = () => {
                try { localStorage.setItem(key,trigger.value); } catch {}
                select.disabled = trigger.value === 'long';
                if (selected === mode) { selected = 'direct'; latched = false; }
                clearHolds();
            };
        }
        const hold = () => policies.get(mode) === 'hold' && trigger?.value !== 'long';
        let suppressClick = false;
        button.onpointerdown = e => {
            if (!enabled || e.button !== 0) return;
            suppressClick = false;
            const canLock = trigger && trigger.value !== 'tap';
            if (!trigger && !hold()) return;
            button.setPointerCapture(e.pointerId);
            const press = {x:e.clientX, y:e.clientY};
            presses.set(e.pointerId,press);
            if (hold()) {
                e.preventDefault();
                held.set(e.pointerId, mode);
                render();
            }
            if (trigger && !canLock) press.timer = setTimeout(() => { suppressClick = true; },1000);
            if (canLock) press.timer = setTimeout(() => {
                if (!enabled || presses.get(e.pointerId) !== press) return;
                held.delete(e.pointerId);
                suppressClick = true;
                latched = !(selected === mode && latched);
                selected = latched ? mode : 'direct';
                render();
            }, 1000);
        };
        button.onpointermove = e => {
            const press = presses.get(e.pointerId);
            if (press && Math.hypot(press.x-e.clientX,press.y-e.clientY)>14) {
                clearTimeout(press.timer);
                suppressClick = true;
            }
        };
        for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) {
            button.addEventListener(name, e => {
                clearTimeout(presses.get(e.pointerId)?.timer);
                presses.delete(e.pointerId);
                release(e.pointerId);
            });
        }
        const keyId = 'key-' + mode;
        button.onkeydown = e => {
            if (!hold() || !['Enter', ' '].includes(e.key)) return;
            e.preventDefault();
            if (enabled && !e.repeat) { held.set(keyId, mode); render(); }
        };
        button.onkeyup = e => {
            if (['Enter', ' '].includes(e.key) && hold()) { e.preventDefault(); release(keyId); }
        };
        button.onblur = () => release(keyId);
        button.onclick = event => {
            if (event.detail && suppressClick) { suppressClick = false; return; }
            if (!enabled || (event.detail && trigger?.value === 'long') || (hold() && !(latched && selected === mode))) return;
            latched = false;
            selected = selected === mode ? 'direct' : mode;
            render();
        };
        button.oncontextmenu = e => e.preventDefault();
    }
    window.addEventListener('blur', clearHolds);
    document.addEventListener('visibilitychange', () => { if (document.hidden) clearHolds(); });
    return {
        enable(value) {
            if (value === enabled) return;
            enabled = value;
            if (!enabled) { selected = 'direct'; latched = false; clearHolds(); }
            render();
        },
        closeMouse() {
            if (selected === 'mouse') selected = 'direct';
            for (const [id, mode] of held) if (mode === 'mouse') held.delete(id);
            render();
        },
        afterRightClick() {
            if (!latched && selected === 'right' && policies.get('right') === 'once') {
                selected = 'direct';
                render();
            }
        },
    };
}
