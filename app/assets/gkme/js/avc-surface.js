// Match the separately composited MediaCodec Surface to noVNC's pointer canvas.
// Coordinates and the viewport clip are expressed in CSS pixels, including zoom.
export function bindAvcSurface(viewport, remote, report) {
    const native = window.YanYiVideo;
    if (!native) return null;
    let previous = '', demand, lastSocket, decoder = '', rendered = 0, active = false, stopped = false;
    let animation = 0;
    function geometry() {
        const canvas = remote.querySelector('canvas');
        if (!active || stopped) return;
        // Keep tracking after a canvas replacement or a transient zero-size view.
        animation = requestAnimationFrame(geometry);
        if (!canvas) { previous = ''; return; }
        const v = viewport.getBoundingClientRect(), c = canvas.getBoundingClientRect();
        const turns = Number(canvas.dataset.yanyiTurns || 0);
        const box = [innerWidth, v.left, v.top, v.right, v.bottom,
            c.left + c.width / 2, c.top + c.height / 2,
            turns % 2 ? c.height : c.width, turns % 2 ? c.width : c.height, turns];
        const signature = box.join(',');
        if (signature !== previous && c.width && c.height) {
            native.layout(...box);
            previous = signature;
        }
    }
    function update(visible, socket) {
        if (stopped) return;
        const state = native.status(), match = /^(\d+) (.+)$/.exec(state);
        const wanted = visible && state !== 'waiting' && state !== 'failed';
        const request = state === 'failed' ? 'avc-error' : 'avc-view ' + Number(wanted);
        if (socket?.readyState === 1 && (lastSocket !== socket || demand !== request)) {
            socket.send(request);
            demand = request;
            lastSocket = socket;
        }
        const showing = !!match && visible;
        if (showing !== active) {
            active = showing;
            document.documentElement.classList.toggle('native-video', active);
            document.body.classList.toggle('native-video', active);
            if (active) { previous = ''; geometry(); }
            else cancelAnimationFrame(animation);
        }
        if (match) {
            const total = Number(match[1]);
            if (total > rendered && showing) report(total - rendered);
            rendered = total;
            decoder = match[2];
        } else decoder = '';
    }
    function close() {
        stopped = true;
        cancelAnimationFrame(animation);
        document.documentElement.classList.remove('native-video');
        document.body.classList.remove('native-video');
    }
    return {update, close, invalidateLayout() { previous = ''; }, restart() { demand = null; }, get decoder() { return decoder; }, get active() { return active; }};
}
