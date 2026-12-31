package org.haotian.gnsscontrol;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
import android.location.*;
import android.os.*;
import android.view.*;
import android.widget.*;

public final class Probe extends Activity {
    private final Handler handler = new Handler(Looper.getMainLooper());
    private LocationManager manager;
    private TextView output;
    private Button button;
    private Session current;

    private static long now() { return SystemClock.elapsedRealtime(); }
    private boolean allowed() {
        return checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED;
    }

    private TextView label(LinearLayout box, String text, int size, int color) {
        TextView t = new TextView(this);
        t.setTextSize(size);
        t.setTextColor(color);
        t.setLineSpacing(0, 1.18f);
        t.setText(text);
        t.setPadding(0, 12, 0, 12);
        box.addView(t);
        return t;
    }

    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        manager = getSystemService(LocationManager.class);
        ScrollView scroll = new ScrollView(this);
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        int pad = (int)(24 * getResources().getDisplayMetrics().density);
        box.setPadding(pad, pad, pad, pad);
        box.setOnApplyWindowInsetsListener((v, insets) -> {
            android.graphics.Insets b = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            box.setPadding(pad+b.left,pad+b.top,pad+b.right,pad+b.bottom);
            return insets;
        });
        scroll.addView(box);
        setContentView(scroll);
        label(box, "HAOTIAN    /    GNSS    01", 14, 0xff14695a);
        label(box, "原厂卫星定位对照", 26, 0xff112738);
        label(box, "户外使用 · 仅前台 · 最长 180 秒\n请求每秒一次 GPS 更新。系统会向本应用提供位置，应用不读取坐标值，不写文件，不联网。切换应用或锁屏即停止。", 16, 0xff42576a);
        button = new Button(this);
        button.setText("开始测试");
        button.setOnClickListener(v -> {
            if (current != null) current.finishProbe("手动停止");
            else if (!allowed()) requestPermissions(new String[]{Manifest.permission.ACCESS_COARSE_LOCATION,
                    Manifest.permission.ACCESS_FINE_LOCATION}, 1);
            else startProbe();
        });
        box.addView(button);
        output = label(box, "等待开始。请允许精确定位，授权后再次点击开始。", 18, 0xff12594d);
    }

    @Override public void onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        super.onRequestPermissionsResult(code, permissions, grants);
        output.setText(allowed() ? "已授权，请再次点击开始。" : "需要使用期间的精确位置权限。未发出定位请求。");
    }

    private void startProbe() {
        Session s = new Session();
        current = s;
        try {
            if (!manager.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                s.finishProbe("GPS 未开启");
                return;
            }
            if (!manager.registerGnssStatusCallback(getMainExecutor(), s)) {
                s.finishProbe("卫星状态回调注册失败");
                return;
            }
            manager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, getMainExecutor(), s);
            button.setText("停止测试");
            button.setKeepScreenOn(true);
            s.run();
        } catch (SecurityException | IllegalArgumentException e) {
            s.finishProbe("系统拒绝请求或 GPS 不可用");
        }
    }

    @Override protected void onPause() {
        if (current != null) current.finishProbe("应用离开前台");
        super.onPause();
    }

    private final class Session extends GnssStatus.Callback implements LocationListener, Runnable {
        final Window w = new Window(now());
        int starts, stops;
        @Override public void onStarted() { if (current == this) starts++; }
        @Override public void onStopped() { if (current == this) stops++; }
        @Override public void onProviderDisabled(String name) { finishProbe("定位已关闭"); }
        @Override public void onSatelliteStatusChanged(GnssStatus sky) {
            if (current != this) return;
            int used = 0, positive = 0;
            for (int i=0; i<sky.getSatelliteCount(); i++) {
                if (sky.usedInFix(i)) used++;
                if (sky.getCn0DbHz(i) > 0) positive++;
            }
            w.status(now(), positive, used);
        }
        @Override public void onLocationChanged(Location loc) {
            if (current != this) return;
            w.position(now(), loc.getElapsedRealtimeNanos()/1000000L, loc.isMock(),
                    LocationManager.GPS_PROVIDER.equals(loc.getProvider()));
        }
        @Override public void run() {
            if (current != this) return;
            if (!allowed()) finishProbe("精确定位授权已关闭");
            else if (w.paired) finishProbe("已观察到 GPS 位置与卫星使用记录");
            else if (!w.active(now())) finishProbe("测试到时");
            else {
                render("前台请求中");
                handler.postDelayed(this, 500);
            }
        }
        void finishProbe(String why) {
            if (current != this) return;
            current = null;
            handler.removeCallbacks(this);
            try { manager.removeUpdates(this); } catch (SecurityException ignored) {}
            try { manager.unregisterGnssStatusCallback(this); } catch (SecurityException ignored) {}
            button.setKeepScreenOn(false);
            button.setText("重新开始");
            render(why);
        }
        void render(String title) {
            output.setText(title+"  ·  "+((now()-w.start)/1000)+" 秒\n\n引擎启动 / 停止通知    "+starts+" / "+stops
                    +"\n卫星状态回调    "+w.statuses+"\n正载噪比条目峰值    "+w.peakSignals
                    +"\n用于定位的条目峰值    "+w.peakUsed+"\n新鲜 GPS 位置    "+w.fixes
                    +"\n忽略的位置    "+w.ignored+"\n首个新位置    "+(w.firstFix<0?"未见":w.firstFix+" ms")
                    +"\n5 秒内配对    "+(w.paired?"是":"否"));
        }
    }
}
