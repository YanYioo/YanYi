package org.localsend.localsend_app;

import android.app.Activity;
import android.graphics.SurfaceTexture;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.media.MediaFormat;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import android.view.Surface;
import android.view.TextureView;
import android.webkit.JavascriptInterface;
import android.webkit.WebView;
import android.widget.FrameLayout;
import java.nio.ByteBuffer;
import java.util.ArrayDeque;
import java.util.Locale;

// The native Surface sits underneath the transparent remote canvas. The WebView
// retains pointer events and maps its transformed canvas and clip rectangle here.
public final class AvcSurface implements TextureView.SurfaceTextureListener {
    private static volatile AvcSurface current;
    private final String token;
    private final Activity owner;
    private final WebView web;
    private final TextureView texture;
    private final FrameLayout clip, page;
    private boolean imeOverlay;
    private int keyboardHeight;
    private final HandlerThread thread = new HandlerThread("YanYi AVC");
    private final Handler worker;
    private final ArrayDeque<byte[]> pending = new ArrayDeque<>();
    private volatile Surface surface;
    private volatile boolean failed, closed, paused, visibleFrame;
    private volatile int painted;
    private volatile String decoder = "";
    private volatile boolean software;
    private MediaCodec codec;
    private int width, height;
    private long lastOutput, configuredAt;
    private volatile long lastPresented;
    private final MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();

    AvcSurface(Activity owner, WebView web, String token, FrameLayout page) {
        this.owner = owner; this.web = web; this.token = token; this.page = page;
        software = owner.getSharedPreferences("assist-view",0).getBoolean("software",false);
        thread.start(); worker = new Handler(thread.getLooper());
        clip = new FrameLayout(owner);
        texture = new TextureView(owner);
        texture.setSurfaceTextureListener(this);
        clip.addView(texture, new FrameLayout.LayoutParams(-1,-1));
        page.addView(clip, new FrameLayout.LayoutParams(-1,-1));
        web.setBackgroundColor(android.graphics.Color.TRANSPARENT);
        web.addJavascriptInterface(this, "YanYiVideo");
        current = this;
    }
    private static boolean hardware(MediaCodecInfo info) {
        if (Build.VERSION.SDK_INT >= 29) return info.isHardwareAccelerated() && !info.isAlias();
        String name = info.getName().toLowerCase(Locale.ROOT);
        return (name.startsWith("omx.") || name.startsWith("c2.")) && !name.startsWith("omx.google.")
            && !name.startsWith("c2.android.") && !name.startsWith("c2.google.") && !name.contains(".sw.");
    }
    private boolean configure(byte[] packet, int offset, int w, int h) {
        ByteBuffer sps = null, pps = null;
        boolean idr = false;
        for (int pos = startCode(packet, offset); pos < packet.length;) {
            int nal = pos + (packet[pos+2] == 1 ? 3 : 4);
            int next = startCode(packet, nal + 1);
            switch (packet[nal] & 31) {
                case 7: sps = codecParameter(packet,nal,next); break;
                case 8: pps = codecParameter(packet,nal,next); break;
                case 5: idr = true; break;
            }
            pos = next;
        }
        if (!idr || sps == null || pps == null) return false;
        releaseCodec();
        for (MediaCodecInfo candidate : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (candidate.isEncoder() || (Build.VERSION.SDK_INT >= 29 && candidate.isAlias())) continue;
            boolean matches = software ? (Build.VERSION.SDK_INT >= 29 ? candidate.isSoftwareOnly() : !hardware(candidate)) : hardware(candidate);
            if (!matches) continue;
            MediaCodec attempt = null;
            try {
                MediaCodecInfo.CodecCapabilities caps = candidate.getCapabilitiesForType("video/avc");
                if (!caps.getVideoCapabilities().isSizeSupported(w,h)) continue;
                MediaFormat fmt = MediaFormat.createVideoFormat("video/avc", w, h);
                fmt.setByteBuffer("csd-0", sps.duplicate()); fmt.setByteBuffer("csd-1", pps.duplicate());
                fmt.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, Math.max(512*1024, w*h));
                fmt.setInteger(MediaFormat.KEY_PRIORITY, 0);
                if (Build.VERSION.SDK_INT >= 30 && caps.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency))
                    fmt.setInteger(MediaFormat.KEY_LOW_LATENCY, 1);
                attempt = MediaCodec.createByCodecName(candidate.getName());
                attempt.configure(fmt, surface, null, 0); attempt.start();
                codec = attempt; width = w; height = h; decoder = candidate.getName();
                configuredAt = lastOutput = lastPresented = SystemClock.elapsedRealtime();
                return true;
            } catch (Exception e) {
                if (attempt != null) try { attempt.release(); } catch (RuntimeException ignored) {}
            }
        }
        throw new IllegalStateException("No selected AVC decoder accepted this format");
    }
    private static ByteBuffer codecParameter(byte[] packet,int nal,int end) {
        if (end-nal > 65536) throw new IllegalArgumentException("Invalid parameter set");
        ByteBuffer data = ByteBuffer.allocate(4+end-nal);
        data.putInt(1); data.put(packet,nal,end-nal); data.flip();
        return data;
    }
    private static int startCode(byte[] b, int pos) {
        for (; pos+3 < b.length; pos++) {
            if (b[pos]==0 && b[pos+1]==0 && (b[pos+2]==1 || (b[pos+2]==0 && pos+4<b.length && b[pos+3]==1))) return pos;
        }
        return b.length;
    }
    private void releaseCodec() {
        if (codec != null) {
            try { codec.stop(); } catch (RuntimeException ignored) {}
            try { codec.release(); } catch (RuntimeException ignored) {}
            codec = null;
        }
        width = height = 0;
    }
    private final Runnable pump = new Runnable() {
        @Override public void run() {
            if (closed || failed || surface == null) return;
            try {
                byte[] packet;
                synchronized (pending) { packet = pending.peek(); }
                if (packet != null) {
                    int w = ((packet[4]&255)<<8) | (packet[5]&255);
                    int h = ((packet[6]&255)<<8) | (packet[7]&255);
                    int offset = 9 + (packet[8]&255);
                    if (codec == null || width != w || height != h) {
                        if (!configure(packet,offset,w,h)) {
                            synchronized (pending) { if (pending.peek() == packet) pending.remove(); }
                            worker.post(pump); return;
                        }
                    }
                    int i = codec.dequeueInputBuffer(0);
                    if (i >= 0) {
                        ByteBuffer input = codec.getInputBuffer(i); input.clear();
                        input.put(packet,offset,packet.length-offset);
                        codec.queueInputBuffer(i,0,packet.length-offset,SystemClock.elapsedRealtimeNanos()/1000,0);
                        synchronized (pending) { if (pending.peek() == packet) pending.remove(); }
                    }
                }
                if (codec != null) {
                    int latest = -1;
                    while (true) {
                        int i = codec.dequeueOutputBuffer(info, 0);
                        if (i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED || i == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED) continue;
                        if (i < 0) break;
                        if (latest >= 0) codec.releaseOutputBuffer(latest,false);
                        latest = i;
                    }
                    if (latest >= 0) { codec.releaseOutputBuffer(latest,true); lastOutput = SystemClock.elapsedRealtime(); }
                    if (packet != null && (SystemClock.elapsedRealtime()-lastOutput > 1800 ||
                            (SystemClock.elapsedRealtime()-Math.max(configuredAt,lastPresented) > 3000))) throw new IllegalStateException("Decoder stalled");
                    worker.removeCallbacks(this); worker.postDelayed(this,5);
                }
            } catch (RuntimeException ex) {
                failed = true; stop();
            }
        }
    };
    public static boolean offer(String token, byte[] data) {
        AvcSurface s = current;
        if (s==null || s.closed || s.failed || s.paused || s.surface==null || !s.token.equals(token) || data.length<10 || data.length>3000000
                || (data[8]&255)+9>=data.length) return false;
        synchronized (s.pending) {
            if (s.pending.size()>=4) return false;
            s.pending.add(data);
        }
        s.worker.removeCallbacks(s.pump); s.worker.post(s.pump); return true;
    }
    public static void reset(String token) {
        AvcSurface s = current;
        if (s != null && s.token.equals(token)) s.stop();
    }
    private void stop() {
        visibleFrame = false; decoder = "";
        synchronized (pending) { pending.clear(); }
        worker.removeCallbacks(pump);
        worker.post(() -> { releaseCodec(); decoder = ""; visibleFrame = false; worker.removeCallbacks(pump);
            synchronized (pending) { if (!pending.isEmpty()) worker.post(pump); }
        });
    }
    void pause(boolean value) {
        paused = value;
        if (value) stop();
    }
    // Hint to the compositor without forcing a physical display mode switch.
    // A rate change must not tear down the TextureView or the current decoder.
    private int requestedRate;
    private void applySurfaceRate() {
        Surface output = surface;
        if (closed || output == null || !output.isValid() || Build.VERSION.SDK_INT < 30) return;
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                output.setFrameRate(requestedRate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS);
            } else {
                output.setFrameRate(requestedRate, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT);
            }
        } catch (IllegalArgumentException | IllegalStateException ignored) {
            // Unsupported rate hints are optional. The sender still paces capture.
        }
    }
    @JavascriptInterface public void targetRate(int fps) {
        if (closed || !(fps == 0 || fps == 30 || fps == 60 || fps == 120)) return;
        owner.runOnUiThread(() -> {
            if (closed || requestedRate == fps) return;
            requestedRate = fps;
            applySurfaceRate();
        });
    }
    @JavascriptInterface public String decoderMode() { return software ? "software" : "hardware"; }
    @JavascriptInterface public void selectDecoder(String mode) {
        if (closed || !("software".equals(mode) || "hardware".equals(mode))) return;
        software = "software".equals(mode);
        owner.getSharedPreferences("assist-view",0).edit().putBoolean("software",software).apply();
        failed=false; stop();
    }
    // Keep WebView and the decoder surface at the original size during remote input.
    // Web content positions the input strip and image using the same CSS coordinates.
    void imeInsets(int bottom) {
        if (closed || bottom == keyboardHeight) return;
        keyboardHeight = bottom;
        if (imeOverlay) {
            publishImeHeight();
            if (bottom == 0) finishImeOverlay();
        } else if (Build.VERSION.SDK_INT >= 30) {
            page.setPadding(0, 0, 0, bottom);
        }
    }
    private void publishImeHeight() {
        float fraction = (float) keyboardHeight / Math.max(1, page.getHeight());
        web.evaluateJavascript("window.dispatchEvent(new CustomEvent('yanyi-ime', {detail:" + fraction + "}))", null);
    }
    private void finishImeOverlay() {
        imeOverlay = false;
        page.setPadding(0, 0, 0, 0);
        owner.getWindow().setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        web.scrollTo(0, 0);
        web.postOnAnimation(() -> {
            if (closed || imeOverlay) return;
            web.scrollTo(0, 0);
            page.requestApplyInsets();
        });
    }
    @JavascriptInterface public void showKeyboard() {
        owner.runOnUiThread(() -> {
            if (closed || !web.hasWindowFocus()) return;
            imeOverlay = true;
            owner.getWindow().setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING);
            page.setPadding(0, 0, 0, 0);
            web.requestFocus();
            if (keyboardHeight > 0) publishImeHeight();
            web.post(() -> {
                if (closed || !imeOverlay) return;
                owner.getSystemService(android.view.inputmethod.InputMethodManager.class).showSoftInput(web,0);
            });
        });
    }
    @JavascriptInterface public void hideKeyboard() {
        owner.runOnUiThread(() -> {
            if (closed || !imeOverlay) return;
            owner.getSystemService(android.view.inputmethod.InputMethodManager.class)
                .hideSoftInputFromWindow(web.getWindowToken(),0);
            if (keyboardHeight == 0) finishImeOverlay();
        });
    }
    @JavascriptInterface public String status() {
        if (closed || failed) return "failed";
        if (paused || surface==null) return "waiting";
        return visibleFrame && !decoder.isEmpty() ? painted+" "+decoder : "ready";
    }
    @JavascriptInterface public void layout(float pageWidth, float left,float top,float right,float bottom,
            float cx,float cy,float w,float h,int turns) {
        if (closed || pageWidth<=0 || w<=0 || h<=0) return;
        owner.runOnUiThread(() -> {
            if (closed) return;
            float k=web.getWidth()/pageWidth;
            int x=Math.round(k*left), y=Math.round(k*top), cw=Math.max(1,Math.round(k*right)-x), ch=Math.max(1,Math.round(k*bottom)-y);
            int tw=Math.max(1,web.getWidth()), th=Math.max(1,web.getHeight());
            // A pan changes the texture position without resizing either view.
            // Requesting layout on every move stalls the hardware video layer.
            if (clip.getLayoutParams().width != cw || clip.getLayoutParams().height != ch) {
                clip.setLayoutParams(new FrameLayout.LayoutParams(cw,ch));
            }
            clip.setX(x);clip.setY(y);
            if (texture.getLayoutParams().width != tw || texture.getLayoutParams().height != th) {
                texture.setLayoutParams(new FrameLayout.LayoutParams(tw,th));
            }
            texture.setScaleX(w*k/tw);texture.setScaleY(h*k/th);
            texture.setPivotX(tw*.5f);texture.setPivotY(th*.5f);texture.setRotation((turns&3)*90f);
            texture.setX(cx*k-x-tw*.5f);texture.setY(cy*k-y-th*.5f);
        });
    }
    @Override public void onSurfaceTextureAvailable(SurfaceTexture st,int w,int h) { surface=new Surface(st); applySurfaceRate(); }
    @Override public void onSurfaceTextureSizeChanged(SurfaceTexture st,int w,int h) {}
    @Override public void onSurfaceTextureUpdated(SurfaceTexture st) { if (!decoder.isEmpty()) {
            lastPresented = SystemClock.elapsedRealtime();
            visibleFrame=true; painted++;
        } }
    @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture st) {
        final Surface old = surface; surface=null; stop();
        worker.post(() -> { if(old!=null)old.release(); st.release(); });
        return false;
    }
    void close() {
        closed=true; if(current==this)current=null; stop();
        texture.setSurfaceTextureListener(null);
        final Surface old = surface; surface=null;
        worker.post(() -> { if(old!=null)old.release(); thread.quitSafely(); });
        web.removeJavascriptInterface("YanYiVideo");
    }
}
