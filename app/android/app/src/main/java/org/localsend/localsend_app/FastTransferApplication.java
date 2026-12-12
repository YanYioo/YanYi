package org.localsend.localsend_app;

import android.app.Activity;
import android.app.Application;
import android.net.wifi.WifiManager;
import android.os.Bundle;

public class FastTransferApplication extends Application implements Application.ActivityLifecycleCallbacks {
    private static FastTransferApplication app;
    private static java.lang.ref.WeakReference<Activity> mainActivity = new java.lang.ref.WeakReference<>(null);
    private static java.lang.ref.WeakReference<Activity> editorActivity = new java.lang.ref.WeakReference<>(null);
    static boolean openAssistAccessibility() {
        Activity owner = mainActivity.get();
        if (owner == null || owner.isFinishing()) return false;
        String id = new android.content.ComponentName(owner, AttendedInput.class).flattenToString();
        android.content.Intent detail = new android.content.Intent("android.settings.ACCESSIBILITY_DETAILS_SETTINGS")
            .putExtra(android.content.Intent.EXTRA_COMPONENT_NAME, id);
        try { owner.startActivity(detail); return true; }
        catch (android.content.ActivityNotFoundException | SecurityException unavailable) {
            Bundle args = new Bundle(); args.putString(":settings:fragment_args_key",id);
            try {
                owner.startActivity(new android.content.Intent(android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS)
                    .putExtra(":settings:fragment_args_key",id).putExtra(":settings:show_fragment_args",args));
                return true;
            } catch (android.content.ActivityNotFoundException | SecurityException ignored) { return false; }
        }
    }
    public static void openGkmeEditor(String url) {
        if (!url.matches("http://127\\.0\\.0\\.1:39276/[A-Za-z0-9_-]{32}/index\\.html")) return;
        Activity owner = mainActivity.get();
        if (owner == null || owner.isFinishing() || owner.isDestroyed()) throw new IllegalStateException("言易主界面已关闭");
        owner.runOnUiThread(() -> {
            Activity previous = editorActivity.get();
            if (previous != null && !previous.isFinishing()) previous.finish();
            owner.startActivity(new android.content.Intent(owner, GkmeEditor.class).putExtra("editor",url));
        });
    }
    public static final class GkmeEditor extends Activity {
        private android.webkit.WebView view;
        private AvcSurface video;
        @Override public void onCreate(Bundle state) {
            super.onCreate(state);
            setRequestedOrientation(android.content.pm.ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR);
            if (android.os.Build.VERSION.SDK_INT >= 28) {
                android.view.WindowManager.LayoutParams params = getWindow().getAttributes();
                params.layoutInDisplayCutoutMode = android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
                getWindow().setAttributes(params);
            }
            editorActivity = new java.lang.ref.WeakReference<>(this);
            String url=getIntent().getStringExtra("editor");
            if(url==null){finish();return;}
            view = new android.webkit.WebView(this) {
                @Override public android.view.inputmethod.InputConnection onCreateInputConnection(
                        android.view.inputmethod.EditorInfo info) {
                    android.view.inputmethod.InputConnection connection = super.onCreateInputConnection(info);
                    // Keep the remote desktop visible even with a landscape input method.
                    info.imeOptions |= android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI
                        | android.view.inputmethod.EditorInfo.IME_FLAG_NO_FULLSCREEN;
                    return connection;
                }
            };
            view.getSettings().setJavaScriptEnabled(true);
            view.getSettings().setDomStorageEnabled(true);
            view.getSettings().setAllowFileAccess(false);
            view.getSettings().setAllowContentAccess(false);
            final android.net.Uri returnToApp = android.net.Uri.parse(url).buildUpon()
                .appendQueryParameter("action", "return-to-yanyi").build();
            view.setWebViewClient(new android.webkit.WebViewClient(){
                @Override public boolean shouldOverrideUrlLoading(android.webkit.WebView v,android.webkit.WebResourceRequest r){
                    if (r.isForMainFrame() && returnToApp.equals(r.getUrl()) && url.equals(v.getUrl())) {
                        finish();
                        return true;
                    }
                    return r.isForMainFrame() || !android.net.Uri.parse(url).buildUpon()
                        .path(android.net.Uri.parse(url).getPath().replace("index.html","gamepad.html"))
                        .build().equals(r.getUrl());
                }
            });
            view.setWebChromeClient(new android.webkit.WebChromeClient());
            android.widget.FrameLayout page = new android.widget.FrameLayout(this);
            page.setBackgroundColor(android.graphics.Color.BLACK);
            video = new AvcSurface(this, view, android.net.Uri.parse(url).getPathSegments().get(0), page);
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                page.setOnApplyWindowInsetsListener((v, insets) -> {
                    int ime = android.view.WindowInsets.Type.ime();
                    video.imeInsets(insets.isVisible(ime) ? insets.getInsets(ime).bottom : 0);
                    // The page already handles these insets. WebView must not pan a second time.
                    return new android.view.WindowInsets.Builder(insets)
                        .setInsets(ime, android.graphics.Insets.NONE).setVisible(ime, false).build();
                });
            } else {
                android.graphics.Rect visible = new android.graphics.Rect();
                int[] origin = new int[2];
                page.getViewTreeObserver().addOnGlobalLayoutListener(() -> {
                    page.getWindowVisibleDisplayFrame(visible);
                    page.getLocationOnScreen(origin);
                    int covered = origin[1] + page.getHeight() - visible.bottom;
                    int threshold = Math.round(80 * getResources().getDisplayMetrics().density);
                    video.imeInsets(covered > threshold ? covered : 0);
                });
            }
            page.addView(view, new android.widget.FrameLayout.LayoutParams(-1,-1));
            setContentView(page);enterFullscreen();view.loadUrl(url);
        }
        private void enterFullscreen() {
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                getWindow().setDecorFitsSystemWindows(false);
                android.view.WindowInsetsController controller = getWindow().getInsetsController();
                if (controller != null) {
                    controller.setSystemBarsBehavior(android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                    controller.hide(android.view.WindowInsets.Type.systemBars());
                }
            } else {
                getWindow().getDecorView().setSystemUiVisibility(
                    android.view.View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | android.view.View.SYSTEM_UI_FLAG_FULLSCREEN
                    | android.view.View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | android.view.View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    | android.view.View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | android.view.View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
            }
        }
        @Override public void onWindowFocusChanged(boolean focused) {
            super.onWindowFocusChanged(focused);
            if (focused) enterFullscreen();
        }
        @Override protected void onStop() {
            if(video!=null)video.pause(true);
            super.onStop();
        }
        @Override protected void onStart() {
            super.onStart();
            if(video!=null)video.pause(false);
        }
        @Override public void onDestroy(){
            if(editorActivity.get()==this)editorActivity.clear();
            if(video!=null)video.close();
            if(view!=null)view.destroy();
            super.onDestroy();
        }
    }
    private static final String CHAT_CHANNEL = "yanyi_chat";
    private static final java.util.concurrent.atomic.AtomicInteger sequence = new java.util.concurrent.atomic.AtomicInteger();

    public static boolean deleteReceivedDocument(String location) throws java.io.FileNotFoundException {
        android.net.Uri uri = android.net.Uri.parse(location);
        if (app == null || !"content".equals(uri.getScheme())) return false;
        android.content.ContentResolver resolver = app.getContentResolver();
        String type = resolver.getType(uri);
        if (type == null || android.provider.DocumentsContract.Document.MIME_TYPE_DIR.equals(type)) return false;
        if (android.provider.DocumentsContract.isDocumentUri(app, uri)) {
            return android.provider.DocumentsContract.deleteDocument(resolver, uri);
        }
        if ("media".equals(uri.getAuthority()) && uri.getLastPathSegment() != null
                && uri.getLastPathSegment().matches("[0-9]+") && type.startsWith("vnd.android.cursor.dir/") == false) {
            return resolver.delete(uri, null, null) == 1;
        }
        return false;
    }

    public static boolean postChatNotification(String sender, String preview) {
        if (app == null) return false;
        android.app.NotificationManager manager = app.getSystemService(android.app.NotificationManager.class);
        if (manager == null || (android.os.Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled())) return false;
        android.app.Notification.Builder notice;
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(new android.app.NotificationChannel(CHAT_CHANNEL, "聊天消息", android.app.NotificationManager.IMPORTANCE_HIGH));
            notice = new android.app.Notification.Builder(app, CHAT_CHANNEL);
        } else {
            notice = new android.app.Notification.Builder(app).setPriority(android.app.Notification.PRIORITY_HIGH).setDefaults(android.app.Notification.DEFAULT_ALL);
        }
        android.content.Intent launch = app.getPackageManager().getLaunchIntentForPackage(app.getPackageName());
        if (launch != null) notice.setContentIntent(android.app.PendingIntent.getActivity(app, 0, launch,
            android.app.PendingIntent.FLAG_UPDATE_CURRENT | android.app.PendingIntent.FLAG_IMMUTABLE));
        manager.notify(sequence.incrementAndGet(), notice.setSmallIcon(app.getApplicationInfo().icon)
            .setContentTitle(sender).setContentText(preview).setCategory(android.app.Notification.CATEGORY_MESSAGE)
            .setVisibility(android.app.Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build());
        return true;
    }

    private WifiManager.MulticastLock multicast;
    private int visible;
    private static volatile long listenUntil;
    private static LanListener listener;
    private static final long IDLE_LIMIT = 15 * 60_000L;

    public static boolean lanWindowOpen() {
        return listenUntil == Long.MAX_VALUE || android.os.SystemClock.elapsedRealtime() < listenUntil;
    }

    public static final class LanListener extends android.app.Service {
        private final android.os.Handler handler = new android.os.Handler(android.os.Looper.getMainLooper());
        private WifiManager.MulticastLock lock;
        private final Runnable check = new Runnable() {
            @Override public void run() {
                long remaining = listenUntil - android.os.SystemClock.elapsedRealtime();
                if (remaining <= 0 || listenUntil == Long.MAX_VALUE) {
                    stopSelf();
                } else {
                    handler.postDelayed(this, Math.min(30_000L, remaining));
                }
            }
        };
        @Override public int onStartCommand(android.content.Intent intent, int flags, int id) {
            android.app.Notification.Builder notice;
            if (android.os.Build.VERSION.SDK_INT >= 26) {
                android.app.NotificationManager manager = getSystemService(android.app.NotificationManager.class);
                manager.createNotificationChannel(new android.app.NotificationChannel("lan_wait", "后台接收", android.app.NotificationManager.IMPORTANCE_LOW));
                notice = new android.app.Notification.Builder(this, "lan_wait");
            } else {
                notice = new android.app.Notification.Builder(this).setPriority(android.app.Notification.PRIORITY_LOW);
            }
            startForeground(31762, notice.setSmallIcon(getApplicationInfo().icon).setContentTitle("言易正在等待局域网设备")
                .setContentText("后台等待最多 15 分钟").setOngoing(true).build());
            listener = this;
            WifiManager wifi = (WifiManager)getApplicationContext().getSystemService(WIFI_SERVICE);
            if (wifi != null && lock == null) {
                lock = wifi.createMulticastLock("yanyi-background-discovery");
                lock.acquire();
            }
            handler.removeCallbacks(check);
            check.run();
            return START_NOT_STICKY;
        }
        @Override public android.os.IBinder onBind(android.content.Intent intent) { return null; }
        @Override public void onDestroy() {
            listener = null;
            handler.removeCallbacks(check);
            if (lock != null && lock.isHeld()) lock.release();
            stopForeground(true);
            super.onDestroy();
        }
    }

    @Override public void onCreate() {
        super.onCreate();
        app = this;
        registerActivityLifecycleCallbacks(this);
    }

    @Override public void onActivityStarted(Activity activity) {
        if (++visible != 1) return;
        WifiManager wifi = (WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE);
        if (wifi == null) return;
        try {
            multicast = wifi.createMulticastLock("yanyi-discovery");
            multicast.acquire();
        } catch (SecurityException ignored) {
            multicast = null;
        }
    }

    @Override public void onActivityStopped(Activity activity) {
        if (--visible == 0 && multicast != null) {
            if (multicast.isHeld()) multicast.release();
            multicast = null;
        }
    }

    @Override public void onActivityCreated(Activity activity, Bundle state) {}
    @Override public void onActivityResumed(Activity activity) {
        listenUntil = Long.MAX_VALUE;
        if (listener != null) listener.stopSelf();
        if (activity.getClass().getName().equals("org.localsend.localsend_app.MainActivity")) {
            mainActivity = new java.lang.ref.WeakReference<>(activity);
        }
        if (android.os.Build.VERSION.SDK_INT >= 33 && activity.getClass().getName().endsWith(".MainActivity")
                && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            android.content.SharedPreferences prefs = getSharedPreferences("chat_alerts", MODE_PRIVATE);
            if (!prefs.getBoolean("asked", false)) {
                prefs.edit().putBoolean("asked", true).apply();
                activity.requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS}, 7021);
            }
        }
    }
    @Override public void onActivityPaused(Activity activity) {
        if (activity.isFinishing() || activity.isChangingConfigurations()) return;
        listenUntil = android.os.SystemClock.elapsedRealtime() + IDLE_LIMIT;
        android.content.Intent intent = new android.content.Intent(this, LanListener.class);
        try {
            if (android.os.Build.VERSION.SDK_INT >= 26) startForegroundService(intent);
            else startService(intent);
        } catch (IllegalStateException | SecurityException e) {
            android.util.Log.w("YanYi", "系统未允许启动后台接收", e);
        }
    }
    @Override public void onActivitySaveInstanceState(Activity activity, Bundle state) {}
    @Override public void onActivityDestroyed(Activity activity) {}
}
