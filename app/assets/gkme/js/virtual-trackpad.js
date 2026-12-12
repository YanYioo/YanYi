import {clientToElement} from '../novnc/core/util/element.js';

// Separate relative motion from two-finger scrolling and two-finger taps. The pointer
// is drawn in viewport coordinates and mapped through the same rotation as taps.
export function createVirtualTrackpad(viewport, remote, rfb, wheelSpeed = () => 1) {
    const surface = document.getElementById('trackpad-surface');
    const cursor = document.getElementById('trackpad-cursor');
    const toggle = document.getElementById('trackpad-open');
    const fingers = new Map();
    let x = .5, y = .5, scroll = 0, pending = 0, mayTap = false;
    let contacts = 0, began = 0, dragPoint = null;
    function releaseDrag() {
        if (!dragPoint) return;
        cancelAnimationFrame(pending);
        pending = 0;
        rfb._handleMouseButton(dragPoint.x, dragPoint.y, 0);
        dragPoint = null;
    }
    function point() {
        const canvas = remote.querySelector('canvas');
        if (!canvas || !canvas.clientWidth || surface.hidden) return null;
        const area = viewport.getBoundingClientRect(), box = canvas.getBoundingClientRect();
        const left = Math.max(area.left, box.left), top = Math.max(area.top, box.top);
        const width = Math.min(area.right, box.right) - left, height = Math.min(area.bottom, box.bottom) - top;
        if (width < 1 || height < 1) return null;
        const cx = left + x * (width - 1), cy = top + y * (height - 1);
        cursor.style.left = (cx - area.left) + 'px';
        cursor.style.top = (cy - area.top) + 'px';
        return {pos: clientToElement(cx, cy, canvas), width, height};
    }
    function send(extra = 0) {
        cancelAnimationFrame(pending);
        pending = 0;
        const at = point();
        if (!at) return;
        rfb._handleMouseButton(at.pos.x, at.pos.y, extra);
    }
    function reset() {
        releaseDrag();
        cancelAnimationFrame(pending);
        pending = 0;
        contacts = 0;
        fingers.clear();
        mayTap = false;
        scroll = 0;
    }
    function setActive(active) {
        reset();
        surface.hidden = !active;
        toggle.setAttribute('aria-pressed', String(active));
        if (active) point();
    }
    surface.onpointerdown = e => {
        if (e.button !== 0) return;
        if (!fingers.size) {
            began = performance.now(); contacts = 0; mayTap = true; scroll = 0;
        }
        fingers.set(e.pointerId, {x:e.clientX,y:e.clientY,distance:0});
        contacts++;
        if (contacts > 1) releaseDrag();
        if (contacts > 2) mayTap = false;
        surface.setPointerCapture(e.pointerId);
        e.preventDefault();
    };
    surface.onpointermove = e => {
        const finger = fingers.get(e.pointerId);
        if (!finger) return;
        const dx = e.clientX - finger.x, dy = e.clientY - finger.y;
        finger.x = e.clientX; finger.y = e.clientY;
        finger.distance += Math.hypot(dx, dy);
        if (contacts >= 2 && finger.distance > 9) mayTap = false;
        if (fingers.size >= 2) {
            scroll += dy * wheelSpeed() / fingers.size;
            const ticks = Math.min(8, Math.floor(Math.abs(scroll) / 22));
            for (let i = 0; i < ticks; i++) { send(scroll > 0 ? 16 : 8); send(); }
            scroll -= Math.sign(scroll) * ticks * 22;
        } else if (contacts === 1 && finger.distance > 4) {
            const at = point();
            if (!at) return;
            if (mayTap && performance.now() - began >= 500) {
                dragPoint = at.pos;
                send(1);
            }
            mayTap = false;
            x = Math.max(0, Math.min(1, x + dx / at.width));
            y = Math.max(0, Math.min(1, y + dy / at.height));
            if (dragPoint) {
                dragPoint = point()?.pos ?? dragPoint;
                send(1);
            } else if (!pending) pending = requestAnimationFrame(() => send());
        }
    };
    function finish(e) {
        if (!fingers.delete(e.pointerId)) return;
        if (e.type !== 'pointerup') mayTap = false;
        if (fingers.size) return;
        releaseDrag();
        const elapsed = performance.now() - began;
        if (mayTap && contacts === 2 && elapsed < 300) {
            send(4); send();
        } else if (mayTap && contacts === 1 && elapsed < 450) {
            send(1); send();
        }
        mayTap = false;
    }
    surface.onpointerup = surface.onpointercancel = surface.onlostpointercapture = finish;
    new ResizeObserver(point).observe(viewport);
    window.addEventListener('blur', reset);
    document.addEventListener('visibilitychange', () => { if (document.hidden) reset(); });
    return {setActive, get active() { return !surface.hidden; }};
}
