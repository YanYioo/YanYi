export function bindEdgeWheel(root, send) {
    let pointer = null, previousY = 0, remainder = 0;
    const slider = document.getElementById('wheel-speed'), percent = document.getElementById('wheel-percent');
    const key = 'yanyi.wheelSpeed';
    try { slider.value = localStorage.getItem(key) || '100'; } catch {}
    const speed = () => Number(slider.value) / 100;
    percent.textContent = slider.value + '%';
    slider.oninput = () => {
        percent.textContent = slider.value + '%';
        try { localStorage.setItem(key,slider.value); } catch {}
    };
    const scroll = steps => send('move 0 0 ' + steps + ' 0');
    function stop() {
        const id = pointer;
        pointer = null;
        remainder = 0;
        root.classList.remove('rolling');
        if (id !== null && source?.hasPointerCapture(id)) source.releasePointerCapture(id);
    }
    let source, startY, swiping = false, skipClick = false;
    const keyboard = document.getElementById('pad-dock'), rail = document.getElementById('session-tools');
    for (const zone of [root,keyboard,rail]) {
        zone.addEventListener('pointerdown', e => {
            if (root.hidden || pointer !== null || e.button !== 0) return;
            if (zone === root) e.preventDefault();
            pointer = e.pointerId; source = e.target.closest('button') || root;
            previousY = startY = e.clientY; swiping = skipClick = false;
            source.setPointerCapture(pointer);
        });
        zone.addEventListener('pointermove', e => {
            if (e.pointerId !== pointer) return;
            if (!swiping && Math.abs(e.clientY-startY) < 8) return;
            swiping = true;
            remainder += previousY - e.clientY; previousY = e.clientY;
            const period = 14 / speed();
            const steps = Math.trunc(remainder/period);
            if (steps) { scroll(Math.max(-12,Math.min(12,steps))); remainder -= steps*period; }
        });
        for (const type of ['pointerup','pointercancel','lostpointercapture'])
            zone.addEventListener(type, e => {
                if (e.pointerId !== pointer) return;
                skipClick = swiping;
                stop();
            });
        zone.addEventListener('click', e => {
            if (skipClick && e.detail) { e.preventDefault(); e.stopImmediatePropagation(); skipClick = false; }
        }, true);
    }
    const cancel = stop;
    root.onkeydown = e => {
        if (e.key === 'ArrowUp' || e.key === 'ArrowDown') { e.preventDefault(); scroll(e.key === 'ArrowUp' ? 1 : -1); }
    };
    window.addEventListener('blur', cancel);
    window.addEventListener('pagehide', cancel);
    document.addEventListener('visibilitychange', () => { if (document.hidden) cancel(); });
    return {speed, enable(active) { root.hidden = !active; if (!active) cancel(); }};
}
