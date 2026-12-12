package org.localsend.localsend_app;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.GestureDescription;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Base64;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.WindowManager;
import android.view.accessibility.AccessibilityEvent;
import android.widget.Button;
import java.io.ByteArrayOutputStream;
import java.util.concurrent.atomic.AtomicReference;

public final class AttendedInput extends AccessibilityService {
    private static volatile AttendedInput service;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private volatile boolean active, screen;
    private final AtomicReference<String> frame = new AtomicReference<>("");
    private volatile long heartbeat;
    private volatile int generation;
    private volatile boolean pendingCapture;
    static boolean waiting(int id) {return service!=null && service.pendingCapture && service.generation==id;}
    static void captureDenied(int id) {if(waiting(id))service.end();}
    static boolean startLegacy(int id) {
        if(!waiting(id))return false;
        service.pendingCapture=false;
        service.activate(true);
        return service.active;
    }
    static void legacyStopped(int id) {if(service!=null && service.generation==id)service.end();}
    static void legacyFrame(int id,String data) {
        AttendedInput s=service;
        if(s!=null) synchronized(s) {if(s.active && s.generation==id)s.frame.set(data);}
    }
    private AndroidContacts contacts;
    private Button stop;
    private final Runnable watchdog = new Runnable() {
        public void run() {
            if (!active) return;
            if (locked() || SystemClock.elapsedRealtime() - heartbeat > 10000) end();
            else ui.postDelayed(this, 1000);
        }
    };
    private boolean locked() {return getSystemService(KeyguardManager.class).isKeyguardLocked();}
    @Override protected void onServiceConnected() {service=this;}
    @Override public void onInterrupt() {end();}
    @Override public void onDestroy() {end();service=null;super.onDestroy();}
    @Override public void onAccessibilityEvent(AccessibilityEvent event) {}

    public static String command(String value) {
        AttendedInput s=service;
        if (value.equals("open-settings")) return FastTransferApplication.openAssistAccessibility() ? "ok" : "unavailable";
        if (s==null) return "disabled";
        if (value.equals("status")) return s.active ? "active" : s.pendingCapture ? "awaitingConsent" : "ready";
        if (value.equals("end")) {s.active=false;s.ui.post(s::end);return "ok";}
        if (value.equals("screen") || value.equals("blind")) {
            s.ui.post(()->s.begin(value.equals("screen")));return "ok";
        }
        if (!s.active || s.locked()) return "ended";
        s.heartbeat=SystemClock.elapsedRealtime();
        if (value.equals("ping")) return "ok";
        if (value.startsWith("preview ")) return LegacyProjection.configurePreview(value) ? "ok" : "invalid";
        if (value.equals("frame") && s.screen) {
            String result=s.frame.getAndSet("");
            LegacyProjection.requestFrame();
            return result;
        }
        if (value.equals("touch-caps")) return Build.VERSION.SDK_INT >= 26 ? "touch-v1" : "legacy";
        if (Build.VERSION.SDK_INT >= 26 && (value.startsWith("contact ") || value.equals("touch-reset") || value.equals("touch-back"))) {
            final int session = s.generation;
            final int[] args = new int[4];
            if (value.startsWith("contact ")) {
                String[] parts = value.split(" ");
                if (parts.length != 5) return "invalid";
                try {
                    for (int i=0; i<4; i++) {
                        args[i] = Integer.parseInt(parts[i+1]);
                        if (args[i] < 0 || args[i] > 10000) return "invalid";
                    }
                } catch (NumberFormatException ignored) { return "invalid"; }
                if (args[0] > 8 || args[3] > 1) return "invalid";
            }
            s.ui.post(() -> {
                if (!s.active || s.generation != session || s.locked()) return;
                if (s.contacts == null) s.contacts = new AndroidContacts(s);
                if (value.equals("touch-reset")) s.contacts.release();
                else if (value.equals("touch-back")) {
                    s.contacts.release();
                    s.performGlobalAction(GLOBAL_ACTION_BACK);
                } else s.contacts.update(args[0],args[1],args[2],args[3] == 1);
            });
            return "ok";
        }
        if(value.startsWith("gesture ")) {
            String[] words=value.split(" ");
            if(words.length!=5) return "invalid";
            int[] v=new int[4];
            try {for(int i=0;i<4;i++){v[i]=Integer.parseInt(words[i+1]);if(v[i]<0 || v[i]>10000)return "invalid";}}
            catch(NumberFormatException e){return "invalid";}
            final int session = s.generation;
            s.ui.post(()->{if (s.generation == session) s.gesture(v);});return "ok";
        }
        return "invalid";
    }
    private void begin(boolean withScreen) {
        end();
        if(locked())return;
        if(withScreen) {
            pendingCapture=true;
            try {startActivity(new Intent(this,LegacyProjection.Consent.class)
                .putExtra("session",generation).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));}
            catch(RuntimeException error){end();}
            return;
        }
        activate(withScreen);
    }
    private void activate(boolean withScreen) {
        if(locked())return;
        screen=withScreen; heartbeat=SystemClock.elapsedRealtime();
        WindowManager wm=(WindowManager)getSystemService(WINDOW_SERVICE);
        stop=new Button(this);stop.setText(withScreen?"结束屏幕协助":"结束仅操作协助");
        stop.setOnClickListener(v->end());
        WindowManager.LayoutParams lp=new WindowManager.LayoutParams(-2,-2,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,PixelFormat.TRANSLUCENT);
        lp.gravity=Gravity.TOP|Gravity.END;
        try {wm.addView(stop,lp);active=true;ui.post(watchdog);} catch(RuntimeException ex){end();}
    }
    private synchronized void end() {
        if (contacts != null) {contacts.release(); contacts=null;}
        active=false;screen=false;generation++;pendingCapture=false;frame.set("");
        stopService(new Intent(this,LegacyProjection.class));
        ui.removeCallbacks(watchdog);
        if(stop!=null){try{((WindowManager)getSystemService(WINDOW_SERVICE)).removeView(stop);}catch(RuntimeException ignored){}stop=null;}
    }
    private void gesture(int[] v) {
        // A separate wheel swipe would cancel fingers held on the gamepad.
        if(!active || locked() || (contacts != null && contacts.busy()))return;
        DisplayMetrics d=new DisplayMetrics();
        ((WindowManager)getSystemService(WINDOW_SERVICE)).getDefaultDisplay().getRealMetrics(d);
        float x=(d.widthPixels-1)*v[0]/10000f,y=(d.heightPixels-1)*v[1]/10000f;
        float xx=(d.widthPixels-1)*v[2]/10000f,yy=(d.heightPixels-1)*v[3]/10000f;
        Path path=new Path();path.moveTo(x,y);
        boolean tap=v[0]==v[2] && v[1]==v[3];
        if(!tap)path.lineTo(xx,yy);
        dispatchGesture(new GestureDescription.Builder().addStroke(new GestureDescription.StrokeDescription(path,0,tap?65:240)).build(),null,null);
    }
}
