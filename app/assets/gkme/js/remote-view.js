import {clientToElement} from '../novnc/core/util/element.js';
import {bindEdgeWheel} from './edge-wheel.js';
import {bindPointerModes} from './pointer-modes.js';
import RFB from '../novnc/core/rfb.js';
import {createFpsDock} from './fps-dock.js';
import {createRemoteControls} from './remote-controls.js';
import {createRemoteKeyboard} from './remote-keyboard.js';
import {bindAvcSurface} from './avc-surface.js';
import {createVirtualTrackpad} from './virtual-trackpad.js';

const opts = await (await fetch('view-options')).json();
const viewport = document.getElementById('viewport'), remote = document.getElementById('remote');
const settings = document.getElementById('settings'), pad = document.getElementById('pad');
const message = document.getElementById('message'), connection = document.getElementById('connection');
const displayOptions = document.getElementById('display-options');
const rate = displayOptions.elements.namedItem('rate'), preference = displayOptions.elements.namedItem('quality');
const quality = document.getElementById('quality-options');
const railCodec = document.getElementById('rail-codec'), statsClose = document.getElementById('stats-close');
const split = document.getElementById('split'), closePad = document.getElementById('pad-close');
const open = document.getElementById('settings-open');
const keyboardPanel = document.getElementById('keyboard');
const keyboardButtons = [...document.querySelectorAll('[data-keyboard]')];
const statsOpen = document.getElementById('stats-open'), stats = document.getElementById('stats');
const restoreTools = document.getElementById('restore-tools'), immersive = document.getElementById('immersive');

let videoSurface, videoTimer, trackpad, lastSample, sampling = false, lastPaintTime = performance.now();
let lastFocus = 0;
let displayFps = null, jpegDisplayed = false;
preference.value = opts.preference || 'balanced';
displayOptions.hidden = !opts.screen;
displayOptions.onchange = event => {
    if (event.target.name === 'rate') { preview(); return; }
    const ws = pad.contentWindow.gkme?.conn.ws;
    if (!ended && ws?.readyState === 1) ws.send('quality ' + preference.value);
    else preference.value = lastSample?.preference || opts.preference || 'balanced';
};
async function sampleStats() {
    if (sampling || ended || document.hidden) return;
    sampling = true;
    try {
        const response = await fetch('view-stats', {cache: 'no-store'});
        if (!response.ok) throw new Error('view-stats unavailable');
        const sample = await response.json();
        if (ended) return;
        keyboard.allowText(sample.unicodeText === true);
        if (pendingMobileIme && sample.unicodeText === true && !keyboardPanel.hidden) {
            pendingMobileIme = false;
            keyboard.openIme();
        }
        document.querySelector('input[value="uhd"]').disabled = !sample.uhd;
        if (sample.imeFocus > lastFocus && sample.unicodeText && opts.mobile && !editing) {
            showKeyboard(true);
        }
        lastFocus = sample.imeFocus || 0;
        quality.disabled = !opts.screen || !sample.adaptive;
        const elapsed = sample.timeMs - lastSample?.timeMs;
        const frames = sample.frames - lastSample?.frames, bytes = sample.bytes - lastSample?.bytes;
        const valid = elapsed >= 300 && elapsed <= 3500 && frames >= 0 && bytes >= 0;
        document.getElementById('stats-receive').textContent = valid ? Math.round(frames * 1000 / elapsed) + ' FPS' : '—';
        document.getElementById('stats-stream').textContent = valid ? (bytes * 8 / elapsed / 1000).toFixed(2) + ' Mbps' : '—';
        document.getElementById('stats-input').textContent = sample.inputAckMs == null ? '—' : sample.inputAckMs + ' ms';
        lastSample = sample;
        if (!stats.hidden) updateStats();
    } catch {
        quality.disabled = true;
        clearSamples();
        if (!stats.hidden) updateStats();
    }
    finally { sampling = false; }
}
let editing = false, layoutEditor = false, padSettings = false, ended = false, rfb, count = 0, dock, controls;
const pointerModes = bindPointerModes(mode => {
    controls?.setMode(mode);
    trackpad?.setActive(mode === 'mouse');
});
let sentMode, sentVisible;
rate.value = String(opts.fps ?? 30); split.checked = opts.split ?? true;
pad.src = 'gamepad.html';
function sendNative(command) {
    const ws = pad.contentWindow.gkme?.conn.ws;
    if (!ended && pad.contentWindow.gkme?.conn.connected && ws?.readyState === 1 && ws.yanyiNative) { ws.send(command); return true; }
    return false;
}
const imePane = document.getElementById('ime-pane');
const imeInput = document.getElementById('ime-text');
const mobileIme = !!opts.mobile;
let insetFraction = 0, pendingMobileIme = false;
function positionIme() {
    const open = mobileIme && !keyboardPanel.hidden && !imePane.hidden;
    const inset = open ? Math.round(innerHeight * insetFraction) : 0;
    keyboardPanel.style.setProperty('--ime-bottom', inset + 'px');
    // Move the center of the picture into the uncovered portion of the viewport.
    // Its scale, rotation and the user's existing pan stay intact.
    const covered = mobileIme && !keyboardPanel.hidden && (imePane.hidden || inset > 0)
        ? Math.max(0, viewport.getBoundingClientRect().bottom - keyboardPanel.getBoundingClientRect().top) : 0;
    controls?.setKeyboardCoverage(covered);
}
function dismissIme() {
    pendingMobileIme = false;
    insetFraction = 0;
    imeInput.blur();
    window.YanYiVideo?.hideKeyboard?.();
    positionIme();
    if (mobileIme) requestAnimationFrame(() => {
        if (!keyboardPanel.hidden && !imePane.hidden) return;
        // Some WebViews scroll a focused field into view after the IME animation.
        window.scrollTo(0, 0);
        viewport.scrollTo(0, 0);
        positionIme();
        videoSurface?.invalidateLayout();
    });
}
if (mobileIme) {
    keyboardPanel.classList.add('mobile-keyboard');
    window.addEventListener('yanyi-ime', event => {
        if (imePane.hidden || keyboardPanel.hidden || !Number.isFinite(event.detail)) return;
        if (event.detail === 0 && insetFraction > 0) {
            showKeyboard(false);
            return;
        }
        insetFraction = Math.min(.95, Math.max(0, event.detail));
        positionIme();
    });
    window.addEventListener('resize',positionIme);
    window.visualViewport?.addEventListener('resize', () => {
        positionIme();
        videoSurface?.invalidateLayout();
    });
    const imeObserver = new ResizeObserver(positionIme);
    imeObserver.observe(keyboardPanel);
    imeObserver.observe(viewport);
    // Android can scroll a focused editor again after its closing animation.
    function resetPageScroll() {
        if (!scrollX && !scrollY && !viewport.scrollTop && !viewport.scrollLeft) return;
        window.scrollTo(0, 0);
        viewport.scrollTo(0, 0);
        positionIme();
        videoSurface?.invalidateLayout();
    }
    for (const target of [window, viewport, window.visualViewport])
        target?.addEventListener('scroll', resetPageScroll, {passive:true});
}
const keyboard = createRemoteKeyboard(sendNative, useIme => {
    keyboardPanel.classList.toggle('ime-only', useIme);
    if (!mobileIme || keyboardPanel.hidden) return;
    if (useIme) window.YanYiVideo?.showKeyboard?.();
    else dismissIme();
});
const decoderMode = document.getElementById('decoder-mode');
decoderMode.parentElement.hidden = !opts.mobile || !opts.screen ||
    typeof window.YanYiVideo?.decoderMode !== 'function' || typeof window.YanYiVideo?.selectDecoder !== 'function';
if (!decoderMode.parentElement.hidden) {
    decoderMode.value = window.YanYiVideo.decoderMode();
    decoderMode.onchange = () => {
        const socket = pad.contentWindow.gkme?.conn.ws;
        window.YanYiVideo.selectDecoder(decoderMode.value);
        if (socket?.readyState === 1) socket.send('avc-retry');
        videoSurface?.restart(); preview();
    };
}
const wheel = bindEdgeWheel(document.getElementById('edge-wheel'), sendNative);

function preview() {
    const ws = pad.contentWindow.gkme?.conn.ws;
    if (ws?.readyState !== 1 || ended) return;
    const visible = opts.screen && !viewport.hidden && !document.hidden;
    if (sentMode !== rate.value) { window.YanYiVideo?.targetRate?.(Number(rate.value)); ws.send('preview-mode ' + rate.value); sentMode = rate.value; }
    if (sentVisible !== visible) { ws.send('preview-visible ' + Number(visible)); sentVisible = visible; }
    videoSurface?.update(visible, ws);
    if (rfb) rfb.viewOnly = !visible;
    dock?.visible(visible);
}
function size() {
    controls?.resize();
}
function layout() {
    settings.classList.toggle('editing', editing);
    document.body.classList.toggle('gkme-open', editing);
    const splitView = split.checked && !layoutEditor && !padSettings;
    document.body.classList.toggle('pad-settings-open',editing && padSettings);
    document.body.classList.toggle('layout-editor', editing && layoutEditor);
    document.body.classList.toggle('gkme-split', editing && splitView && opts.screen);
    document.getElementById('panel-title').textContent = editing ? '游戏按键' : '远控工具';
    document.getElementById('quick-gkme').setAttribute('aria-pressed', String(editing));
    wheel.enable(!!opts.screen && !editing && keyboardPanel.hidden && !ended && !!pad.contentWindow.gkme?.conn.ws?.yanyiNative);
    viewport.hidden = !opts.screen || (editing && !splitView);
    document.body.classList.toggle('pad-only', viewport.hidden);
    if ((viewport.hidden || editing) && trackpad?.active) pointerModes.closeMouse();
    if (!editing && !pad.hidden) {
        pad.contentWindow.gkme?.layout.cancelContacts();
        pad.contentWindow.yanyiAssist?.cancelMapping();
    }
    pad.hidden = !editing; closePad.hidden = !editing;
    positionPadDock();
    if (editing) requestAnimationFrame(() => pad.contentWindow.gkme?._onViewportChange());
    if (!viewport.hidden) videoSurface?.invalidateLayout();
    size(); preview();
}
function showSettings() {
    setStats(false);
    settings.classList.remove('mobile-closed');
    document.body.classList.toggle('tools-visible', !editing);
    open.setAttribute('aria-expanded', String(!editing));
    sampleStats();
}
function hideSettings() {
    settings.classList.add('mobile-closed');
    document.body.classList.remove('tools-visible');
    open.setAttribute('aria-expanded', 'false');
}
function setStats(visible) {
    stats.hidden = !visible;
    statsOpen.setAttribute('aria-expanded', String(visible));
    if (visible) {
        if (opts.screen && !editing && !settings.classList.contains('mobile-closed')) hideSettings();
        updateStats();
        sampleStats();
        statsClose.focus({preventScroll: true});
    }
}
function clearSamples() {
    lastSample = null;
    for (const id of ['stats-stream','stats-receive','stats-input']) document.getElementById(id).textContent = '—';
}
function shownCodec() {
    if (ended || !opts.screen || viewport.hidden || message.hidden === false) return '';
    if (videoSurface?.active) return 'H.264';
    return jpegDisplayed ? 'JPEG' : '';
}
function updateCodecLabel() {
    const text = ended ? '已断开' : shownCodec() || '信息';
    if (railCodec.textContent !== text) {
        railCodec.textContent = text;
        statsOpen.setAttribute('aria-label', '连接信息，' + text);
    }
}
function updateStats() {
    const canvas = remote.querySelector('canvas'), codec = shownCodec();
    document.getElementById('stats-session').textContent = connection.textContent;
    for (const id of ['codec-row','size-row','fps-row','receive-row','stream-row']) document.getElementById(id).hidden = !opts.screen;
    document.getElementById('stats-codec').textContent = codec === 'H.264' ? (window.YanYiVideo?.decoderMode?.() === 'software' ? 'H.264 软解' : 'H.264 硬解') : codec === 'JPEG'
        ? (lastSample?.avcFailed ? 'JPEG · 已回退' : 'JPEG') : ended ? '已停止' : viewport.hidden ? '已暂停' : '等待画面';
    document.getElementById('stats-size').textContent = codec ? canvas.width + ' × ' + canvas.height : '—';
    document.getElementById('stats-fps').textContent = codec && displayFps != null ? displayFps + ' FPS' : '—';
    document.getElementById('codec-names').hidden = codec !== 'H.264';
    if (codec === 'H.264') {
        document.getElementById('stats-encoder').textContent = lastSample?.encoder || '—';
        document.getElementById('stats-decoder').textContent = videoSurface.decoder || '—';
    }
}
function showKeyboard(visible) {
    if (!visible) keyboard.release();
    keyboardPanel.hidden = !visible;
    keyboardButtons.forEach(b => b.setAttribute('aria-pressed', String(visible)));
    document.body.classList.toggle('keyboard-visible', visible);
    if (visible) {
        setStats(false); sampleStats();
        if (mobileIme) {
            if (!editing) hideSettings();
            pendingMobileIme = !lastSample && document.getElementById('keyboard-ime').disabled;
            keyboard.openIme();
        } else if (!imePane.hidden) imeInput.focus();
    } else {
        dismissIme();
    }
    positionIme();
    keyboardButtons.forEach(b => b.setAttribute('aria-expanded', String(visible)));
}
function showGkme(page) {
    const app = pad.contentWindow.gkme;
    if (!app || ended) return;
    showKeyboard(false); editing = true; showSettings(); layout();
    pad.contentWindow.yanyiAssist?.cancelMapping();
    if (page !== 'layout' && app.editor.isOpen) app.editor.close();
    if (page === 'layout') app.enterEditMode();
    else if (page === 'macros') { app.openSettings(); app._selectCategory('macros'); }
    else if (page === 'settings') app.openSettings();
    else app.closeSettings();
}
document.querySelectorAll('[data-gkme]').forEach(button => button.onclick = () => showGkme(button.dataset.gkme));
closePad.onclick = () => {
    if (!keyboardPanel.hidden) showKeyboard(false);
    closeSettings();
};
pad.addEventListener('pad-settings', event => {
    padSettings = event.detail;
    if (!editing) return;
    if (padSettings && !keyboardPanel.hidden) showKeyboard(false);
    layout();
    videoSurface?.invalidateLayout();
});
const padDock = document.getElementById('pad-dock');
let dockPress, suppressDockClick = false;
const dockKey = () => 'yanyi.padDock.' + (innerWidth > innerHeight ? 'landscape' : 'portrait');
function placeDock(x,y) {
    const clamp = (n,max) => Math.max(0, Math.min(max,n));
    padDock.style.left = clamp(x,innerWidth-padDock.offsetWidth) + 'px';
    padDock.style.top = clamp(y,innerHeight-padDock.offsetHeight) + 'px';
}
function positionPadDock() {
    padDock.style.left = padDock.style.top = '';
    if (!editing || layoutEditor || padSettings) return;
    try {
        const pos = JSON.parse(localStorage.getItem(dockKey()));
        if (Number.isFinite(pos?.x) && Number.isFinite(pos?.y)) {
            placeDock(pos.x*(innerWidth-padDock.offsetWidth),pos.y*(innerHeight-padDock.offsetHeight));
        }
    } catch {}
}
padDock.addEventListener('pointerdown', event => {
    suppressDockClick = false;
    if (!editing || dockPress || event.button !== 0) return;
    const target = event.target.closest('button');
    if (!target || target.disabled) return;
    const box = padDock.getBoundingClientRect();
    dockPress = {id:event.pointerId, x:event.clientX, y:event.clientY,
        dx:event.clientX-box.left, dy:event.clientY-box.top, active:false};
    target.setPointerCapture(event.pointerId);
    dockPress.timer = setTimeout(() => {
        dockPress.active = suppressDockClick = true;
        padDock.classList.add('dragging');
    }, 400);
});
padDock.addEventListener('pointermove', event => {
    const p = dockPress;
    if (event.pointerId !== p?.id) return;
    if (p.active) placeDock(event.clientX-p.dx,event.clientY-p.dy);
    else if (Math.hypot(event.clientX-p.x,event.clientY-p.y)>10) {
        clearTimeout(p.timer);
        suppressDockClick = true;
    }
});
function endDockPress(event) {
    if (!dockPress || (event.pointerId != null && event.pointerId !== dockPress.id)) return;
    clearTimeout(dockPress.timer);
    if (dockPress.active && event.type==='pointerup') {
        const box = padDock.getBoundingClientRect();
        try {
            localStorage.setItem(dockKey(),JSON.stringify({x:box.left/Math.max(1,innerWidth-box.width),
                y:box.top/Math.max(1,innerHeight-box.height)}));
        } catch {}
    }
    padDock.classList.remove('dragging');
    dockPress = null;
    positionPadDock();
}
for (const type of ['pointerup','pointercancel','lostpointercapture']) padDock.addEventListener(type,endDockPress);
padDock.addEventListener('click',event => {
    if (suppressDockClick && event.detail) {
        event.preventDefault(); event.stopImmediatePropagation(); suppressDockClick = false;
    }
},true);
padDock.addEventListener('contextmenu',event => { if (editing) event.preventDefault(); });
window.addEventListener('blur',endDockPress);
window.addEventListener('resize',event => { endDockPress(event); positionPadDock(); });
document.getElementById('quick-gkme').onclick = () => {
    if (editing) closePad.click(); else showGkme('pad');
};
split.onchange = layout;
pad.addEventListener('pad-mapping', () => {
    pad.contentWindow.gkme?.layout.cancelContacts();
    pad.contentWindow.yanyiAssist?.cancelMapping();
    pad.contentWindow.yanyiAssist?.editMapping(document, keyboard.keyNames);
});
function pickRemotePoint(save, cancel, title = '点选画面中的目标位置') {
    const canvas = remote.querySelector('canvas');
    if (!canvas || viewport.hidden || ended) return null;
    const layer = document.createElement('div');
    layer.id = 'pad-target';
    const hint = document.createElement('span');
    hint.textContent = title;
    const remove = document.createElement('button'), abort = document.createElement('button');
    remove.textContent = '清除映射'; remove.onclick = () => save(null);
    abort.textContent = '取消'; abort.onclick = cancel;
    hint.append(remove, abort); layer.append(hint);
    layer.onpointerdown = event => {
        if (event.target !== layer || event.button !== 0) return;
        const box = canvas.getBoundingClientRect(), {clientX:x,clientY:y} = event;
        if (x < box.left || y < box.top || x >= box.right || y >= box.bottom) return;
        const p = clientToElement(x, y, canvas);
        const unit = (v, size) => Math.min(10000, Math.round(10000 * v / Math.max(1, size - 1)));
        event.preventDefault();
        save(unit(p.x,canvas.clientWidth), unit(p.y,canvas.clientHeight), canvas.width / Math.max(1,canvas.height));
    };
    viewport.appendChild(layer);
    return () => layer.remove();
}
pad.addEventListener('layout-editor', event => {
    layoutEditor = event.detail;
    if (editing) {
        layout();
        videoSurface?.invalidateLayout();
    }
});
pad.addEventListener('load', () => {
    const assist = pad.contentWindow.yanyiAssist;
    if (assist) assist.attachTools(pickRemotePoint);
});
function closeSettings() {
    if (!opts.screen) {
        if (editing) { editing = false; layout(); showSettings(); }
        else showGkme('pad');
        return;
    }
    editing = false;
    layout();
    hideSettings();
}
document.getElementById('settings-close').onclick = closeSettings;
open.onclick = () => {
    if (!keyboardPanel.hidden) showKeyboard(false);
    if (editing) { editing = false; layout(); showSettings(); }
    else if (settings.classList.contains('mobile-closed')) showSettings();
    else closeSettings();
};
function toggleKeyboard() {
    showKeyboard(keyboardPanel.hidden);
}
keyboardButtons.forEach(b => b.onclick = toggleKeyboard);
document.getElementById('keyboard-close').onclick = toggleKeyboard;
statsOpen.onclick = () => setStats(stats.hidden);
statsClose.onclick = () => { setStats(false); statsOpen.focus({preventScroll: true}); };
function setImmersive(enabled) {
    if (trackpad?.active) pointerModes.closeMouse();
    showKeyboard(false);
    editing = false;
    hideSettings();
    setStats(false);
    document.body.classList.toggle('immersive', enabled);
    if (!opts.mobile) window.chrome?.webview?.postMessage(enabled ? 'enter-fullscreen' : 'exit-fullscreen');
    restoreTools.hidden = !enabled;
    layout();
    (enabled ? restoreTools : immersive).focus({preventScroll: true});
}
immersive.hidden = !opts.screen;
immersive.onclick = () => setImmersive(true);
restoreTools.onclick = () => setImmersive(false);
document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !keyboardPanel.hidden && !event.isComposing) {
        event.preventDefault(); event.stopImmediatePropagation(); showKeyboard(false);
        return;
    }
    if (event.key === 'Escape' && !stats.hidden) {
        event.preventDefault();
        event.stopImmediatePropagation();
        statsClose.click();
        return;
    }
    if (event.key === 'Escape' && !restoreTools.hidden) {
        event.preventDefault();
        event.stopImmediatePropagation();
        setImmersive(false);
    }
}, true);
const nativeReturn = document.getElementById('return-yanyi');
if (opts.mobile) {
    nativeReturn.hidden = false;
    nativeReturn.onclick = () => { location.search = '?action=return-to-yanyi'; };
} else if (window.chrome?.webview) {
    nativeReturn.hidden = false;
    nativeReturn.onclick = () => window.chrome.webview.postMessage('return-to-yanyi');
}
new ResizeObserver(size).observe(viewport);
document.addEventListener('visibilitychange', preview);
if (opts.mobile) {
    dock = createFpsDock(rate, preview, viewport);
}
hideSettings();
if (opts.screen) {
    const url = new URL('remote', location.href); url.protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
    rfb = new RFB(remote, url.href);
    rfb.scaleViewport = true; rfb.resizeSession = false; rfb.showDotCursor = true; rfb.background = '#111';
    controls = createRemoteControls(viewport, remote, rfb, opts.turns || 0, pointerModes.afterRightClick, wheel.speed);
    trackpad = createVirtualTrackpad(viewport, remote, rfb, wheel.speed);
    rfb.addEventListener('connect', () => {
        if (opts.mobile && window.YanYiVideo) {
            videoSurface = bindAvcSurface(viewport, remote, frames => {
                jpegDisplayed = false;
                count += frames;
                message.hidden = true;
                connection.textContent = '已连接 · 远程画面';
            });
            videoTimer = setInterval(preview, 120);
        }
        connection.textContent = '已连接 · 等待画面';
        statsOpen.classList.add('connected');
        size();
    });
    rfb.addEventListener('disconnect', () => {
        clearInterval(videoTimer); videoSurface?.close();
        showKeyboard(false); keyboard.shortcuts.enable(false); wheel.enable(false); controls.close(); ended = true; connection.textContent = '连接已断开';
        message.hidden = false; message.textContent = '远端已断开，请返回言易重新发起协助。';
        statsOpen.classList.remove('connected');
        pointerModes.enable(false);
        quality.disabled = document.getElementById('rate-options').disabled = true;
        clearSamples();
        updateCodecLabel();
        if (!stats.hidden) updateStats();
        if (!restoreTools.hidden) setImmersive(false);
        immersive.disabled = true;
        document.querySelectorAll('[data-gkme]').forEach(b => b.disabled = true);
        keyboardButtons.forEach(b => b.disabled = true);
        keyboardPanel.querySelectorAll('button').forEach(b => b.disabled = true);
        dock?.visible(false);
    });
    // Tight JPEG draws each decoded image once. A canvas resize or an enqueued
    // flip can occur with no image and must not light up the codec indicator.
    const drawImage = rfb._display.drawImage.bind(rfb._display);
    rfb._display.drawImage = (...args) => {
        drawImage(...args);
        if (ended || videoSurface?.active) return;
        jpegDisplayed = true;
        count++; message.hidden = true;
        if (connection.textContent !== '已连接 · 远程画面') connection.textContent = '已连接 · 远程画面';
    };
} else {
    connection.textContent = '仅控制 · 正在连接'; editing = true; showSettings();
    document.getElementById('rotate').disabled = true;
    document.getElementById('rate-options').disabled = true;
    document.getElementById('split-choice').hidden = true;
    document.querySelectorAll('#zoom-bar button').forEach(b => b.disabled = true);
}
layout();
const timer = setInterval(() => {
    const app = pad.contentWindow.gkme;
    if (app && !ended) {
        document.querySelectorAll('[data-gkme]').forEach(b => b.disabled = false);
        const native = app.conn.connected && app.conn.ws?.yanyiNative === true && app.conn.ws.readyState === 1;
        keyboard.shortcuts.enable(native);
        keyboardButtons.forEach(b => b.disabled = !native);
        wheel.enable(native && !!opts.screen && !editing && keyboardPanel.hidden && !document.body.classList.contains('immersive'));
        controls?.capabilities(native, !!(app.conn.connected && app.conn.ws?.yanyiTouch && app.conn.ws.readyState === 1));
        pointerModes.enable(native && !!opts.screen);
        if (!native && trackpad?.active) pointerModes.closeMouse();
        if (!native && !keyboardPanel.hidden) toggleKeyboard();
        if (!opts.screen) {
            const connected = app.conn.ws?.readyState === 1 && app.conn.connected;
            connection.textContent = connected ? '已连接 · 仅控制' : '仅控制 · 未连接';
            statsOpen.classList.toggle('connected', !!connected);
        }
    }
    preview();
    const now = performance.now(), fps = Math.round(count * 1000 / Math.max(1, now - lastPaintTime));
    lastPaintTime = now;
    displayFps = fps;
    updateCodecLabel();
    sampleStats();
    if (!stats.hidden) updateStats();
    dock?.update(fps); count = 0;
}, 1000);
window.addEventListener('pagehide', () => { clearInterval(videoTimer); videoSurface?.close(); keyboard.release(); controls?.close(); clearInterval(timer); rfb?.disconnect(); });
