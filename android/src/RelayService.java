package local.netease.probe;

import android.app.*;
import android.bluetooth.BluetoothDevice;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.IBinder;
import android.os.SystemClock;
import org.json.JSONObject;
import java.util.Locale;
import java.security.SecureRandom;
import java.security.MessageDigest;
import java.nio.charset.StandardCharsets;
import android.util.Base64;

/** User-started connected-device service. Only one controller is trusted at a time. */
public final class RelayService extends Service implements BleServer.Listener {
    static volatile RelayService current;
    private static final String CHANNEL = "nearby", TRUST = "browser", STOP = "local.netease.stop";
    private final SecureRandom random = new SecureRandom();
    private SharedPreferences settings;
    private BleServer ble;
    MediaBridge media;
    private volatile String radio = "正在开启蓝牙连接…";
    private boolean closed;
    private String key = "", binding = "", code = "";
    private long expires;
    private BluetoothDevice client;
    private boolean allowed;
    private int session;

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent == null || STOP.equals(intent.getAction())) {
            stopSelf();
            return START_NOT_STICKY;
        }
        if (ble == null) {
            settings = getSharedPreferences("connections", MODE_PRIVATE);
            NotificationManager manager = getSystemService(NotificationManager.class);
            manager.createNotificationChannel(new NotificationChannel(CHANNEL, "蓝牙连接", NotificationManager.IMPORTANCE_LOW));
            int options = PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT;
            PendingIntent ui = PendingIntent.getActivity(this, 1, new Intent(this, MainActivity.class), options);
            PendingIntent stop = PendingIntent.getService(this, 2, new Intent(this, RelayService.class).setAction(STOP), options);
            Notification n = new Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.status)
                .setContentTitle("手机音乐遥控器 · 蓝牙助手").setContentText("正在提供网易云音乐控制，点击管理连接")
                .setContentIntent(ui).setOngoing(true).setShowWhen(false).setLocalOnly(true)
                .addAction(new Notification.Action.Builder(null, "停止", stop).build()).build();
            try {
                startForeground(11, n);
                media = new MediaBridge(this);
                media.start();
                ble = new BleServer(this, this);
                ble.start();
                current = this;
            } catch (RuntimeException e) {
                MainActivity.problem = "启动失败，请检查附近设备权限及蓝牙开关";
                stopSelf();
            }
        }
        return START_NOT_STICKY;
    }

    @Override public void onDestroy() {
        current = null;
        synchronized (this) { closed = true; clearSession(); }
        if (ble != null) ble.close();
        if (media != null) media.close();
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }

    @Override public void status(String message) { radio = message; }

    private void clearSession() {
        session++;
        client = null;
        key = binding = code = "";
        allowed = false;
        expires = 0L;
        if (media != null) media.resetSession();
    }
    @Override public synchronized void disconnected() { clearSession(); }

    synchronized String radioStatus() {
        if (allowed) return "Mac 已连接";
        if (!code.isEmpty()) return "请核对 Mac 和手机上的数字";
        return radio;
    }
    synchronized String radioHint() {
        if (allowed) return "现在可以在 Mac 上控制网易云音乐。声音仍由手机播放。";
        if (!code.isEmpty()) return "请在下方确认是否允许这台 Mac 控制播放。";
        return "在 Mac 打开「手机音乐遥控器」，点击「连接蓝牙」或「重新连接」。";
    }
    synchronized String pending() {
        if (!code.isEmpty() && SystemClock.elapsedRealtime() > expires) {
            clearSession();
            ble.disconnect();
        }
        return code;
    }
    synchronized boolean hasTrust() { return settings.contains(TRUST); }
    synchronized void approve(String shown) {
        if (closed || pending().isEmpty() || !code.equals(shown)) return;
        if (!binding.isEmpty()) settings.edit().putString(TRUST, binding).apply();
        else settings.edit().remove(TRUST).apply();
        allowed = true;
        code = "";
        media.resetSession();
    }
    synchronized void deny() { clearSession(); ble.disconnect(); }
    synchronized void forget() { settings.edit().remove(TRUST).apply(); deny(); }
    private static String bindingFor(BluetoothDevice peer, String secret) throws Exception {
        if (peer.getBondState() != BluetoothDevice.BOND_BONDED) return "";
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(
            (peer.getAddress() + ":" + secret).getBytes(StandardCharsets.US_ASCII));
        return Base64.encodeToString(digest, Base64.NO_WRAP);
    }

    @Override public JSONObject request(BluetoothDevice peer, JSONObject in) throws Exception {
        String action = in.optString("action"), secret = in.optString("client");
        int generation;
        synchronized (this) {
            if (closed || !secret.matches("[a-f0-9]{32}")) return new JSONObject().put("error","无效的控制端连接");
            if (client != null && (!client.equals(peer) || !key.equals(secret)))
                return new JSONObject().put("error","已连接其他控制端，请先断开之前的连接");
            if (action.equals("hello")) {
                if (client == null) {
                    client = peer;
                    key = secret;
                    binding = bindingFor(peer, secret);
                    allowed = !binding.isEmpty() && binding.equals(settings.getString(TRUST,""));
                    if (!allowed) {
                        code = String.format(Locale.ROOT,"%06d",random.nextInt(1000000));
                        expires = SystemClock.elapsedRealtime()+90000L;
                    }
                }
                if (allowed) return new JSONObject().put("ready", true);
                if (pending().isEmpty()) return new JSONObject().put("error","确认已超时，请重新连接");
                return new JSONObject().put("ready",false).put("code",code);
            }
            if (!allowed || client == null) return new JSONObject().put("error","请先在手机确认连接");
            generation = session;
        }
        in.remove("client");
        JSONObject reply = media.handle(in);
        synchronized (this) {
            if (generation != session || !allowed) return new JSONObject().put("error","连接已断开");
            return reply;
        }
    }
}
