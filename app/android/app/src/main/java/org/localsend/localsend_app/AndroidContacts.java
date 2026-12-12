package org.localsend.localsend_app;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.GestureDescription;
import android.accessibilityservice.GestureDescription.StrokeDescription;
import android.annotation.TargetApi;
import android.graphics.Path;
import android.util.DisplayMetrics;
import android.view.WindowManager;
import java.util.ArrayDeque;
import java.util.LinkedHashMap;
import java.util.Map;

// Runs on the accessibility service's main looper, only during a consented session.
// Continue every held finger in the same gesture, including stationary buttons.
@TargetApi(26)
final class AndroidContacts {
    private static final class Contact {
        final int id;
        final float x, y;
        final boolean down;
        StrokeDescription stroke;
        Contact(int id, float x, float y, boolean down) {
            this.id=id; this.x=x; this.y=y; this.down=down;
        }
    }
    private final AccessibilityService service;
    private final Map<Integer, Contact> active = new LinkedHashMap<>();
    private final ArrayDeque<Contact> pending = new ArrayDeque<>();
    private boolean sending;
    private int width, height;

    AndroidContacts(AccessibilityService service) { this.service = service; }

    boolean busy() { return sending || !active.isEmpty() || !pending.isEmpty(); }

    void update(int id, int x, int y, boolean down) {
        DisplayMetrics display = new DisplayMetrics();
        service.getSystemService(WindowManager.class).getDefaultDisplay().getRealMetrics(display);
        if (width != display.widthPixels || height != display.heightPixels) {
            release();
            width = display.widthPixels;
            height = display.heightPixels;
        }
        Contact next = new Contact(id,(width-1)*x/10000f,(height-1)*y/10000f,down);
        // Replace only intermediate moves. Never drop a brief press or a lift.
        Contact tail = pending.peekLast();
        if (down && tail != null && tail.down && tail.id == id && active.containsKey(id) && pending.size()==1)
            pending.removeLast();
        if (pending.size() >= 48) { release(); return; }
        pending.add(next);
        drain();
    }

    void release() {
        pending.clear();
        for (Contact p : active.values()) pending.add(new Contact(p.id,p.x,p.y,false));
        drain();
    }

    private void drain() {
        if (sending || pending.isEmpty()) return;
        Map<Integer,Contact> changes = new LinkedHashMap<>();
        while (!pending.isEmpty()) {
            Contact next = pending.peek();
            Contact old = changes.get(next.id);
            if (old != null && (!old.down || !next.down || !active.containsKey(next.id))) break;
            pending.remove();
            if (next.down || active.containsKey(next.id)) changes.put(next.id,next);
        }
        if (changes.isEmpty()) return;
        for (Contact p : active.values()) {
            if (!changes.containsKey(p.id)) changes.put(p.id,new Contact(p.id,p.x,p.y,true));
        }
        GestureDescription.Builder builder = new GestureDescription.Builder();
        try {
            for (Contact p : changes.values()) {
                Contact prev = active.get(p.id);
                Path path = new Path();
                if (prev == null) {
                    path.moveTo(p.x,p.y);
                    p.stroke = new StrokeDescription(path,0,16,true);
                } else {
                    path.moveTo(prev.x,prev.y);
                    if (prev.x != p.x || prev.y != p.y) path.lineTo(p.x,p.y);
                    p.stroke = prev.stroke.continueStroke(path,0,16,p.down);
                }
                builder.addStroke(p.stroke);
            }
            sending = true;
            if (service.dispatchGesture(builder.build(), new AccessibilityService.GestureResultCallback() {
                @Override public void onCompleted(GestureDescription gesture) {
                    sending=false;
                    drain();
                }
                @Override public void onCancelled(GestureDescription gesture) { clear(); }
            },null)) {
                active.clear();
                for (Contact p : changes.values()) if (p.down) active.put(p.id,p);
            } else clear();
        } catch (RuntimeException error) {
            clear();
        }
    }

    private void clear() {
        active.clear();
        pending.clear();
        sending=false;
    }
}
