import {clientToElement} from '../novnc/core/util/element.js';

// Local view transforms stay separate from noVNC's framebuffer scale. Only the
// small coordinate adapter in element.js knows about the outer zoom/rotation.
export function createRemoteControls(viewport, remote, rfb, initialTurns, afterRightClick, wheelSpeed = () => 1) {
    rfb._gestures.moveThreshold = 12;
    const byId = id => document.getElementById(id);
    const hint = byId('mode-hint'), value = byId('zoom-value');
    let zoom = 1, turns = initialTurns % 4, x = 0, y = 0;
    let armed = false, rightDown = false, tabletMode = false, native = false;
    let mouseDrag, gesture, stopped = false;
    let maxX = 0, maxY = 0, covered = 0, beforeKeyboard = null;
    let selection = null;
    function setKeyboardCoverage(height) {
        const next = Math.max(0, Math.min(height, viewport.clientHeight - 1));
        if (covered === next) return;
        if (!covered) beforeKeyboard = {x, y, zoom, turns};
        covered = next;
        remote.style.top = covered ? 'calc(50% - ' + Math.round(covered / 2) + 'px)' : '';
        if (!covered && beforeKeyboard) {
            const saved = beforeKeyboard;
            beforeKeyboard = null;
            if (zoom === saved.zoom && turns === saved.turns) {
                x = saved.x;
                y = saved.y;
            } else x = y = 0;
        }
        paint();
    }
    const canvas = () => remote.querySelector('canvas');
    const clamp = (n, a, b) => Math.max(a, Math.min(b, n));
    const zoomed = () => zoom > 1.001;
    function panBy(dx, dy) {
        x = clamp(x + dx, -maxX, maxX);
        y = clamp(y + dy, -maxY, maxY);
        remote.style.transform = `translate(-50%,-50%) translate(${x}px,${y}px) rotate(${turns * 90}deg) scale(${zoom})`;
    }
    function paint() {
        const c = canvas(), odd = turns % 2;
        if (c && viewport.clientWidth && viewport.clientHeight) {
            const width = (odd ? c.clientHeight : c.clientWidth) * zoom;
            const height = (odd ? c.clientWidth : c.clientHeight) * zoom;
            const visible = Math.max(1, viewport.clientHeight - covered);
            const limit = (content, span) => Math.abs(content - span) / 2 +
                Math.min(content, span) * (covered ? .32 : .15);
            maxX = limit(width, viewport.clientWidth);
            maxY = limit(height, visible);
            c.dataset.yanyiTurns = String(turns); c.dataset.yanyiZoom = String(zoom);
        }
        panBy(0, 0);
        rfb._gestures.localPanThreshold = native && zoomed() && !tabletMode ? 6 : null;
        value.textContent = Math.round(zoom * 100) + '%';
        byId('zoom-fit').disabled = tabletMode;
        byId('zoom-out').disabled = tabletMode || zoom <= .15; byId('zoom-in').disabled = tabletMode || zoom >= 4;
        viewport.classList.toggle('panning', zoomed());
        hint.textContent = tabletMode ? '轻点操作 · 滑动滚动远端内容' : armed ? '轻点执行右键 · 放大后拖动只移动画面' : zoomed() ? (native ? '拖动画面 · 长按拖动选字 · 长按松开右击' : '拖动调整显示位置 · 轻点操作远端') : '';
        hint.hidden = !armed && !zoomed() && !tabletMode;
    }
    function resize() {
        const w = viewport.clientWidth, h = viewport.clientHeight;
        if (!w || !h) return;
        remote.style.width = (turns % 2 ? h : w) + 'px';
        remote.style.height = (turns % 2 ? w : h) + 'px';
        paint();
    }
    function setZoom(next, at, shiftX = 0, shiftY = 0) {
        if (tabletMode) return;
        next = clamp(next, .15, 4);
        if (next !== zoom) rfb._gestureLastTapTime = null;
        const rect = viewport.getBoundingClientRect();
        const px = at ? at.x - rect.left - rect.width / 2 : 0;
        const py = at ? at.y - rect.top - remote.offsetTop : 0;
        x = px - (px - x) * next / zoom + shiftX;
        y = py - (py - y) * next / zoom + shiftY;
        zoom = next; paint();
    }
    byId('zoom-in').onclick = () => setZoom(zoom * 1.25);
    byId('zoom-out').onclick = () => setZoom(zoom / 1.25);
    byId('zoom-fit').onclick = () => { release(); zoom = 1; x = y = 0; paint(); };
    byId('rotate').onclick = () => { release(); turns = (turns + 1) % 4; x = y = 0; resize(); };

    // Pin noVNC internals here, rather than modifying its mouse/gesture state
    // machine. Always pair mapped right-button down with its corresponding up.
    const sendButton = rfb._handleMouseButton.bind(rfb);
    rfb._handleMouseButton = (px, py, mask) => {
        if (armed && (mask & 1)) rightDown = true;
        sendButton(px, py, rightDown ? (mask & ~1) | (mask & 1 ? 4 : 0) : mask);
        if (rightDown && !(mask & 1)) {
            rightDown = false;
            rfb._gestureLastTapTime = null;
            afterRightClick();
        }
    };
    function finishSelection() {
        if (selection?.last) sendButton(selection.last.x, selection.last.y, 0);
        selection = null;
    }
    function release() {
        finishSelection();
        if (rfb._mouseButtonMask) sendButton(rfb._mousePos.x, rfb._mousePos.y, 0);
        rfb._gestureLastTapTime = null;
        rightDown = false; mouseDrag = gesture = null;
    }
    function scroll(state, cx, cy) {
        let dx = cx - state.cx, dy = cy - state.cy;
        for (let i = 0; i < turns; i++) [dx, dy] = [dy, -dx];
        state.scroll += dy * wheelSpeed(); state.cx = cx; state.cy = cy;
        const pos = clientToElement(cx, cy, canvas());
        let steps = Math.min(8, Math.floor(Math.abs(state.scroll) / 24));
        const direction = Math.sign(state.scroll), mask = direction > 0 ? 8 : 16;
        while (steps-- > 0) {
            sendButton(pos.x, pos.y, mask); sendButton(pos.x, pos.y, 0);
            state.scroll -= direction * 24;
        }
    }
    // A touch retains its original DOM target even after the desktop moves under it.
    const onDesktop = target => target === viewport || remote.contains(target);
    // Track the initial contact in viewport coordinates, including letterbox bars.
    // Only claim a canvas touch after actual motion so taps still reach noVNC.
    let localTouch = false, anchor, android = false, direct;
    function directTouch(t, down) {
        const c = canvas();
        if (!c) return;
        const p = clientToElement(t.clientX, t.clientY, c);
        sendButton(p.x, p.y, down ? 1 : 0);
        direct = down ? t : null;
    }
    function contact(touches) {
        const [a,b] = touches;
        if (!a) return null;
        if (!b) return {x:a.clientX,y:a.clientY,ids:String(a.identifier)};
        return {x:(a.clientX+b.clientX)/2, y:(a.clientY+b.clientY)/2,
            span:Math.max(1, Math.hypot(a.clientX-b.clientX, a.clientY-b.clientY)),
            ids:[a.identifier,b.identifier].sort().join(',')};
    }
    function desktopTouch(e) {
        if (stopped || tabletMode || ![...e.changedTouches].some(t => onDesktop(t.target))) return;
        const touches = [...e.touches].filter(t => onDesktop(t.target));
        const next = contact(touches);
        const fresh = e.type === 'touchstart' && touches.every(t =>
            [...e.changedTouches].some(c => c.identifier === t.identifier));
        if (fresh) {
            if (localTouch) interruptTouch();
            anchor = next;
        }
        // Android can hold a real accessibility stroke. Avoid waiting for
        // noVNC's mouse gesture recognizer before forwarding the first point.
        if (fresh && android && touches.length === 1 && touches[0].target === canvas() && zoom === 1 && !covered) {
            e.preventDefault(); e.stopImmediatePropagation();
            directTouch(touches[0], true);
            return;
        }
        if (direct) {
            const t = [...e.changedTouches].find(t => t.identifier === direct.identifier);
            if (touches.length < 2) {
                e.preventDefault(); e.stopImmediatePropagation();
                directTouch(t || direct, e.type === 'touchmove');
                anchor = next;
                return;
            }
            directTouch(direct, false);
        }
        const moving = e.type === 'touchmove' && next && next.ids === anchor?.ids;
        const border = touches.some(t => t.target !== canvas());
        if (!localTouch) {
            const pan = moving && !selection && (covered || Math.abs(zoom-1) > .001) &&
                Math.hypot(next.x-anchor.x, next.y-anchor.y) >= 4;
            if (!border && !pan && touches.length < 2) {
                if (e.type !== 'touchmove') anchor = next;
                return;
            }
            rfb._gestures.cancel();
            release();
            localTouch = true;
        }
        e.preventDefault();
        e.stopImmediatePropagation();
        if (moving) {
            const dx = next.x-anchor.x, dy = next.y-anchor.y;
            if (next.span && anchor.span) setZoom(zoom*next.span/anchor.span, anchor, dx, dy);
            else panBy(dx,dy);
        }
        // Re-anchor immediately when another finger joins or lifts.
        anchor = next;
        if (!next) localTouch = false;
    }
    for (const type of ['touchstart','touchmove','touchend','touchcancel'])
        viewport.addEventListener(type, desktopTouch, {capture:true, passive:false});
    viewport.addEventListener('wheel', e => {
        if (!e.ctrlKey || !canvas() || !onDesktop(e.target)) return;
        e.preventDefault(); e.stopImmediatePropagation();
        setZoom(zoom * Math.exp(-e.deltaY * .002), {x:e.clientX, y:e.clientY});
    }, {capture:true, passive:false});
    viewport.addEventListener('pointerdown', e => {
        const border = e.target !== canvas();
        if (e.pointerType === 'touch' || e.button !== 0 || !onDesktop(e.target) || stopped) return;
        if (border ? tabletMode : (zoom === 1 && !tabletMode)) return;
        e.preventDefault(); e.stopImmediatePropagation();
        mouseDrag = {id:e.pointerId, cx:e.clientX, cy:e.clientY, startX:e.clientX, startY:e.clientY, scroll:0, moved:false, border, pan:!tabletMode};
        viewport.setPointerCapture(e.pointerId);
    }, true);
    viewport.addEventListener('pointermove', e => {
        if (mouseDrag?.id !== e.pointerId) return;
        e.preventDefault(); e.stopImmediatePropagation();
        const d = mouseDrag;
        if (Math.hypot(e.clientX - d.startX, e.clientY - d.startY) > 6) d.moved = true;
        if (!d.moved) return;
        if (d.pan) { panBy(e.clientX - d.cx, e.clientY - d.cy); d.cx = e.clientX; d.cy = e.clientY; }
        else scroll(d, e.clientX, e.clientY);
    }, true);
    function endMouse(e) {
        if (mouseDrag?.id !== e.pointerId) return;
        e.preventDefault(); e.stopImmediatePropagation();
        if (e.type === 'pointerup' && !mouseDrag.moved && !mouseDrag.border) {
            const p = clientToElement(e.clientX, e.clientY, canvas());
            rfb._handleMouseButton(p.x, p.y, 1); rfb._handleMouseButton(p.x, p.y, 0);
        }
        mouseDrag = null;
    }
    viewport.addEventListener('pointerup', endMouse, true);
    viewport.addEventListener('pointercancel', endMouse, true);
    viewport.addEventListener('lostpointercapture', endMouse, true);
    for (const type of ['gesturestart', 'gesturemove', 'gestureend']) viewport.addEventListener(type, e => {
        const d = e.detail;
        if (type === 'gesturestart' && d.type !== 'onetap') rfb._gestureLastTapTime = null;
        // Wait for movement before choosing a left drag or a stationary right click.
        // Bypass the armed right-button remap for the entire selection stroke.
        if (native && d.type === 'longpress') {
            e.preventDefault(); e.stopImmediatePropagation();
            if (stopped) return;
            if (type === 'gesturestart') {
                release();
                selection = {cx:d.clientX, cy:d.clientY, start:clientToElement(d.clientX, d.clientY, canvas())};
            } else if (type === 'gesturemove' && selection) {
                const s = selection;
                if (!s.last) {
                    if (Math.hypot(d.clientX - s.cx, d.clientY - s.cy) < 4) return;
                    sendButton(s.start.x, s.start.y, 1);
                }
                s.last = clientToElement(d.clientX, d.clientY, canvas());
                sendButton(s.last.x, s.last.y, 1);
            } else if (type === 'gestureend' && selection) {
                const {start, last} = selection;
                finishSelection();
                if (!last && !d.cancelled) {
                    sendButton(start.x, start.y, 4);
                    sendButton(start.x, start.y, 0);
                    if (armed) afterRightClick();
                }
            }
            return;
        }
        if (tabletMode && d.type === 'pinch') return; // noVNC forwards pinch as Ctrl + wheel at the touch point.
        const local = d.type === 'pinch' || d.type === 'twodrag' || (zoomed() && ['drag','longpress'].includes(d.type));
        const scrolling = tabletMode && native && !armed && (d.type === 'drag' || d.type === 'twodrag');
        if (!local && !scrolling) return;
        e.preventDefault(); e.stopImmediatePropagation();
        if (stopped) return;
        if (type === 'gesturestart') {
            release();
            gesture = {cx:d.clientX, cy:d.clientY, mx:d.magnitudeX || 0, my:d.magnitudeY || 0,
                distance:Math.max(1, Math.hypot(d.magnitudeX, d.magnitudeY)), scroll:0};
        } else if (type === 'gesturemove' && gesture) {
            if (d.type === 'pinch') {
                const distance = Math.max(1, Math.hypot(d.magnitudeX, d.magnitudeY));
                setZoom(zoom * distance / gesture.distance, {x:d.clientX, y:d.clientY}); gesture.distance = distance;
            } else if (scrolling) scroll(gesture, d.clientX, d.clientY);
            else if (d.type === 'twodrag') {
                panBy(d.magnitudeX - gesture.mx, d.magnitudeY - gesture.my);
                gesture.mx = d.magnitudeX; gesture.my = d.magnitudeY;
            } else {
                panBy(d.clientX - gesture.cx, d.clientY - gesture.cy);
                gesture.cx = d.clientX; gesture.cy = d.clientY;
            }
        } else if (type === 'gestureend') gesture = null;
    }, true);
    viewport.addEventListener('touchcancel', () => { rfb._gestureLastTapTime = null; }, true);
    const observer = new ResizeObserver(resize);
    observer.observe(viewport); observer.observe(rfb._canvas);
    function interruptTouch() {
        if (direct) directTouch(direct, false);
        localTouch = false; anchor = null;
        rfb._gestures.cancel();
        release();
    }
    function onVisibilityChange() { if (document.hidden) interruptTouch(); }
    window.addEventListener('blur', interruptTouch);
    document.addEventListener('visibilitychange', onVisibilityChange);
    resize();
    return {
        resize, setKeyboardCoverage,
        setMode(mode) {
            interruptTouch();
            armed = mode === 'right';
            tabletMode = mode === 'tablet';
            paint();
        },
        capabilities(isNative, isAndroid = false) {
            if (native !== isNative || android !== isAndroid) {
                interruptTouch();
                native = isNative; android = isAndroid;
                rfb.touchDoubleTap = native ? {timeout: 320, distance: 6} : null;
                rfb._gestures.longPressTimeout = native ? 500 : 1000;
                paint();
            }
        },
        close() {
            window.removeEventListener('blur', interruptTouch);
            document.removeEventListener('visibilitychange', onVisibilityChange);
            interruptTouch(); stopped = true;
            observer.disconnect();
        },
    };
}
