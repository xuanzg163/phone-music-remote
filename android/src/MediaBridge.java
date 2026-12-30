package local.netease.probe;

import android.app.NotificationManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ResolveInfo;
import android.content.pm.ServiceInfo;
import android.graphics.Bitmap;
import android.media.MediaDescription;
import android.media.MediaMetadata;
import android.media.Rating;
import android.media.browse.MediaBrowser;
import android.media.session.MediaController;
import android.media.session.MediaSessionManager;
import android.media.session.PlaybackState;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.service.media.MediaBrowserService;
import android.util.Base64;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/** Android public APIs only. Browser lifetime is managed on the main thread.
 *  The radio worker serializes reads and actions, including the heart read-back. */
public final class MediaBridge {
    private static final String MUSIC = "com.netease.cloudmusic";
    private static final String STAR = MUSIC + ".STAR";
    private static final String CHANGED = "歌曲、红心或播放状态已变化，请刷新后重试。";
    private static final String GRANT = "请在手机音乐遥控器中开启通知使用权，以访问网易云播放会话。";
    private static final String PLAY_FIRST = "请先在手机网易云音乐里播放一首歌。";
    private static final long MAX_AGE_MS = 12000;
    private final Context app;
    private final NotificationManager notifications;
    private final MediaSessionManager sessions;
    private final ComponentName listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final List<ComponentName> browsers = new ArrayList<>();
    private MediaBrowser browser;
    private int attempt;
    private volatile MediaController direct;
    private volatile boolean running, connecting, installed = true;
    private volatile boolean unusable, partial;
    private final MediaController.Callback directChanges = new MediaController.Callback() {
        @Override public void onMetadataChanged(MediaMetadata ignored) { checkDirect(); }
        @Override public void onPlaybackStateChanged(PlaybackState ignored) { checkDirect(); }
        @Override public void onSessionDestroyed() {
            if (running && direct != null) {
                disconnect();
                connecting = true;
                scheduleReconnect();
            }
        }
    };
    private volatile long generation;
    private String lastGuard;
    private volatile CoverSlices coverCache;
    private volatile CatalogCheck.Snapshot catalog;
    private long lastReadTime;
    private String lastFingerprint;
    private android.media.session.MediaSession.Token lastToken;

    public MediaBridge(Context context) {
        app = context.getApplicationContext();
        sessions = app.getSystemService(MediaSessionManager.class);
        notifications = app.getSystemService(NotificationManager.class);
        listener = new ComponentName(app, MusicListener.class);
    }

    public void start() {
        if (running) return;
        running = true;
        installed = true;
        browsers.clear();
        try {
            app.getPackageManager().getApplicationInfo(MUSIC, 0);
            Intent intent = new Intent(MediaBrowserService.SERVICE_INTERFACE).setPackage(MUSIC);
            for (ResolveInfo r : app.getPackageManager().queryIntentServices(intent, 0)) {
                ServiceInfo s = r.serviceInfo;
                if (s != null && MUSIC.equals(s.packageName) && s.enabled && s.exported
                        && (s.permission == null || app.checkSelfPermission(s.permission)
                            == android.content.pm.PackageManager.PERMISSION_GRANTED)) {
                    browsers.add(new ComponentName(s.packageName, s.name));
                }
            }
        } catch (android.content.pm.PackageManager.NameNotFoundException e) {
            installed = false;
        } catch (RuntimeException ignored) { }
        connect(0);
    }

    private void disconnect() {
        ++attempt;
        if (direct != null) {
            try { direct.unregisterCallback(directChanges); } catch (RuntimeException ignored) { }
        }
        direct = null;
        catalog = null;
        unusable = partial = false;
        if (browser != null) {
            try { browser.disconnect(); } catch (RuntimeException ignored) { }
            browser = null;
        }
    }

    private void scheduleReconnect() {
        final int ticket = attempt;
        main.postDelayed(new Runnable() {
            @Override public void run() { if (running && attempt == ticket) connect(0); }
        }, 1600);
    }

    private void connect(int index) {
        disconnect();
        if (!running || index >= browsers.size()) { connecting = false; return; }
        connecting = true;
        final int ticket = attempt;
        try {
            browser = new MediaBrowser(app, browsers.get(index), new MediaBrowser.ConnectionCallback() {
                @Override public void onConnected() {
                    if (ticket != attempt || !running) return;
                    try {
                        MediaController c = new MediaController(app, browser.getSessionToken());
                        if (MUSIC.equals(c.getPackageName())) {
                            direct = c;
                            connecting = false;
                            try { c.registerCallback(directChanges, main); }
                            catch (RuntimeException ignored) { }
                            checkDirect();
                            return;
                        }
                    } catch (RuntimeException ignored) { }
                    connect(index + 1);
                }

                @Override public void onConnectionFailed() {
                    if (ticket == attempt) connect(index + 1);
                }

                @Override public void onConnectionSuspended() {
                    if (ticket != attempt) return;
                    disconnect();
                    connecting = true;
                    scheduleReconnect();
                }
            }, null);
            browser.connect();
            main.postDelayed(new Runnable() {
                @Override public void run() {
                    if (ticket == attempt && connecting) connect(index + 1);
                }
            }, 3500);
        } catch (RuntimeException refused) {
            if (ticket == attempt) connect(index + 1);
        }
    }

    public void close() {
        running = false;
        resetSession();
        main.removeCallbacksAndMessages(null);
        disconnect();
        connecting = false;
    }

    /** Invalidate prior commands when the authorized BLE peer disconnects. */
    public void resetSession() {
        generation++;
        coverCache = null;
        catalog = null;
    }

    private boolean granted() {
        try { return notifications != null && notifications.isNotificationListenerAccessGranted(listener); }
        catch (RuntimeException unavailable) { return false; }
    }

    private void checkDirect() {
        MediaController c = direct;
        if (c == null) return;
        try {
            Track t = new Track(c);
            unusable = false;
            partial = t.star == null;
        } catch (Exception noPlayback) {
            unusable = true;
            partial = false;
        }
    }

    public boolean needsPermission() {
        return running && installed && !connecting && (direct == null || unusable || partial) && !granted();
    }

    public String status() {
        if (!running) return "尚未启动音乐连接";
        if (!installed) return "未找到网易云音乐，请安装后重新启动手机音乐遥控器";
        if (direct != null && !unusable && !partial) return "网易云已直连，支持红心控制";
        if (partial && !granted()) return "已直连，当前歌曲未提供红心。可选开通通知使用权再试";
        if (granted()) return "已允许访问播放会话，仅处理网易云音乐";
        if (connecting) return "正在尝试直连网易云音乐…";
        if (unusable) return "直连未获得播放信息，可在播放音乐后重试或开启通知使用权";
        return "网易云未开放直连，需要通知使用权来访问播放会话";
    }

    private static final class Failure extends Exception {
        Failure(String message) { super(message); }
    }

    private static String text(CharSequence value) {
        return value == null ? "" : value.toString().trim();
    }

    private static String digest(String value) throws Exception {
        byte[] bytes = MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
        StringBuilder hex = new StringBuilder(64);
        for (byte b : bytes) hex.append(Integer.toHexString(256 | (b & 255)).substring(1));
        return hex.toString();
    }

    private static final class Track {
        final MediaController player;
        final String song, fingerprint;
        final Bitmap cover;
        final int state;
        final long duration;
        final JSONArray controls = new JSONArray();
        final JSONObject view = new JSONObject();
        PlaybackState.CustomAction star;

        Track(MediaController player) throws Exception {
            if (!MUSIC.equals(player.getPackageName())) throw new Failure(PLAY_FIRST);
            this.player = player;
            PlaybackState p = player.getPlaybackState();
            MediaMetadata m = player.getMetadata();
            if (p == null || m == null) throw new Failure(PLAY_FIRST);
            boolean playing = p.getState() == PlaybackState.STATE_PLAYING;
            if (!playing && p.getState() != PlaybackState.STATE_PAUSED) throw new Failure(PLAY_FIRST);
            MediaDescription description = m.getDescription();
            String title = text(m.getText(MediaMetadata.METADATA_KEY_TITLE));
            String artist = text(m.getText(MediaMetadata.METADATA_KEY_ARTIST));
            String album = text(m.getText(MediaMetadata.METADATA_KEY_ALBUM));
            if (title.isEmpty()) title = text(description.getTitle());
            if (artist.isEmpty()) artist = text(description.getSubtitle());
            if (title.isEmpty()) throw new Failure("网易云暂未提供歌名，请稍后重试。");
            String id = text(description.getMediaId());
            duration = Math.max(0, m.getLong(MediaMetadata.METADATA_KEY_DURATION));
            song = digest(new JSONArray().put(id).put(title).put(artist).put(album).put(duration).toString());
            cover = description.getIconBitmap();
            long pos = p.getPosition(), update = p.getLastPositionUpdateTime();
            float rate = playing && Float.isFinite(p.getPlaybackSpeed()) ? p.getPlaybackSpeed() : 0;
            if (pos >= 0 && rate > 0 && update > 0)
                pos += (long)(Math.max(0, SystemClock.elapsedRealtime() - update) * (double) rate);
            if (duration > 0) pos = Math.min(pos, duration);
            long flags = p.getActions();
            if ((flags & PlaybackState.ACTION_SKIP_TO_PREVIOUS) != 0) controls.put("prev");
            if ((flags & PlaybackState.ACTION_SKIP_TO_NEXT) != 0) controls.put("next");
            if (playing && (flags & (PlaybackState.ACTION_PAUSE | PlaybackState.ACTION_PLAY_PAUSE)) != 0)
                controls.put("pause");
            if (!playing && (flags & (PlaybackState.ACTION_PLAY | PlaybackState.ACTION_PLAY_PAUSE)) != 0)
                controls.put("play");
            if (duration > 0 && pos >= 0 && (flags & PlaybackState.ACTION_SEEK_TO) != 0) controls.put("seek");

            Rating rating = m.getRating(MediaMetadata.METADATA_KEY_USER_RATING);
            state = rating != null && rating.getRatingStyle() == Rating.RATING_HEART && rating.isRated()
                    ? (rating.hasHeart() ? Heart.ON : Heart.OFF) : Heart.UNKNOWN;
            int count = 0;
            for (PlaybackState.CustomAction candidate : p.getCustomActions()) {
                if (STAR.equals(candidate.getAction())) { count++; star = candidate; }
            }
            if (count != 1 || state == Heart.UNKNOWN || (id.isEmpty() && artist.isEmpty() && duration == 0))
                star = null;
            if (star != null) controls.put(state == Heart.ON ? "unlike" : "like");
            fingerprint = song + "/" + state + "/" + controls.toString();
            view.put("title", title).put("artist", artist).put("album", album).put("song", song)
                .put("playback", playing ? "播放中" : "已暂停").put("positionMs", pos)
                .put("durationMs", duration).put("speed", rate).put("hasCover", cover != null)
                .put("state", Policy.name(state)).put("controls", controls);
        }

        boolean supports(String op) {
            for (int i = 0; i < controls.length(); i++) if (op.equals(controls.optString(i))) return true;
            return false;
        }

        boolean sameTrack(Track other) {
            return song.equals(other.song) && player.getSessionToken().equals(other.player.getSessionToken());
        }
    }

    private Track read() throws Exception {
        if (!running) throw new Failure("手机音乐遥控器已停止。");
        if (!installed) throw new Failure("未找到网易云音乐。");
        MediaController current = direct;
        Track limited = null;
        if (current != null) {
            try {
                Track t = new Track(current);
                unusable = false;
                partial = t.star == null;
                if (t.star != null || !granted()) return t;
                limited = t;
            } catch (Failure | RuntimeException e) { unusable = true; }
        }
        if (!granted()) {
            if (limited != null) return limited;
            if (current != null) throw new Failure(PLAY_FIRST);
            throw new Failure(connecting ? "正在直连网易云音乐…" : GRANT);
        }
        try { return viaSessionManager(); }
        catch (Failure | SecurityException unavailable) {
            if (limited != null) return limited;
            throw unavailable;
        }
    }

    private Track viaSessionManager() throws Exception {
        MediaController playing = null, paused = null;
        int activeCount = 0, pausedCount = 0;
        for (MediaController c : sessions.getActiveSessions(listener)) {
            // Filter before reading any playback state or metadata.
            if (!MUSIC.equals(c.getPackageName())) continue;
            PlaybackState p = c.getPlaybackState();
            if (p == null) continue;
            if (p.getState() == PlaybackState.STATE_PLAYING) { activeCount++; playing = c; }
            if (p.getState() == PlaybackState.STATE_PAUSED) { pausedCount++; paused = c; }
        }
        if (activeCount > 1 || (activeCount == 0 && pausedCount > 1))
            throw new Failure("检测到多个网易云会话，请只保留一个播放器。");
        if (playing == null && paused == null) throw new Failure(PLAY_FIRST);
        Track track = new Track(playing != null ? playing : paused);
        if (track.view.getString("playback").equals("播放中") != (playing != null)) throw new Failure(CHANGED);
        return track;
    }

    // A transfer holds a single immutable Base64 string for one validated guard.
    static final class CoverSlices {
        final String guard, value;
        CoverSlices(String guard, String value) {
            this.guard = guard;
            this.value = value;
        }

        boolean matches(String currentGuard) { return guard.equals(currentGuard); }

        String slice(Object index) {
            if (!(index instanceof Integer || index instanceof Long)) return null;
            long start = ((Number) index).longValue();
            if (start < 0 || (start != 0 && start >= value.length())) return null;
            int offset = (int) start;
            return value.substring(offset, Math.min(offset + 2048, value.length()));
        }
    }

    private JSONObject coverReply(JSONObject request, Track track, long epoch) throws Exception {
        if (!request.has("offset")) return new JSONObject().put("cover", jpeg(track.cover, false));
        CoverSlices cache = coverCache;
        if (cache == null || !cache.matches(lastGuard)) {
            cache = new CoverSlices(lastGuard, jpeg(track.cover, true));
            coverCache = cache;
        }
        if (!running || epoch != generation || SystemClock.elapsedRealtime() - lastReadTime > MAX_AGE_MS)
            throw new Failure(CHANGED);
        Object index = request.opt("offset");
        String part = cache.slice(index);
        if (part == null) return error("封面偏移量无效。");
        return new JSONObject().put("cover", part).put("offset", index).put("total", cache.value.length());
    }

    // Older clients retain the original one-shot cover response.
    private static String jpeg(Bitmap source, boolean segmented) {
        if (source == null || source.isRecycled()) return "";
        int[] sizes = segmented ? new int[]{336, 288, 224, 144} : new int[]{400, 320, 232, 160};
        int[] quality = segmented ? new int[]{77, 72, 65, 54} : new int[]{84, 77, 68, 59};
        int maxBytes = segmented ? 12000 : 21000;
        for (int i = 0; i < sizes.length; i++) {
            double ratio = Math.min(1, sizes[i] / (double)Math.max(source.getWidth(), source.getHeight()));
            Bitmap image = Bitmap.createScaledBitmap(source, Math.max(1, (int)(source.getWidth() * ratio)),
                    Math.max(1, (int)(source.getHeight() * ratio)), true);
            try (ByteArrayOutputStream data = new ByteArrayOutputStream()) {
                if (image.compress(Bitmap.CompressFormat.JPEG, quality[i], data) && data.size() <= maxBytes)
                    return Base64.encodeToString(data.toByteArray(), Base64.NO_WRAP);
            } catch (java.io.IOException impossible) { return ""; }
            finally { if (image != source) image.recycle(); }
        }
        return "";
    }

    private static JSONObject error(String message) {
        JSONObject result = new JSONObject();
        try { result.put("error", message); } catch (JSONException ignored) { }
        return result;
    }

    private long readGeneration;

    private JSONObject directory(JSONObject request, String action) {
        final String expired = "目录或连接已变化，请刷新「我的」后再选择。";
        boolean load = "catalog".equals(action), tracks = "tracks".equals(action);
        if (load) catalog = null;
        boolean sent = false;
        try {
            MediaController player = direct;
            if (!running || player == null || !MUSIC.equals(player.getPackageName()))
                return error("请先连接网易云音乐。");
            if (load) catalog = new CatalogCheck.Snapshot(generation, player, SystemClock.elapsedRealtime());
            CatalogCheck.Snapshot snapshot = catalog;
            if (snapshot == null || !snapshot.valid(generation, player, SystemClock.elapsedRealtime()))
                return error(expired);
            int offset = tracks && request.has("offset") ? CatalogCheck.Snapshot.offset(request.opt("offset")) : 0;
            if (offset < 0) return error("歌曲页偏移量无效。");
            String id = request.optString("id", "");
            CatalogCheck.Entry picked = load ? null : tracks ? snapshot.open(id) : snapshot.consume(id);
            if (!load && picked == null) return error(expired);
            CatalogCheck.Entry folder = load ? null : picked.folder != null ? picked.folder : picked;
            if (folder != null && !folder.browsable) return error("网易云未开放这个项目的歌曲列表。");
            CatalogCheck check = new CatalogCheck(folder);
            List<CatalogCheck.Entry> rows = check.read(
                    () -> running && catalog == snapshot && direct == player ? browser : null, player);
            if (!running || catalog != snapshot || !snapshot.valid(generation, direct, SystemClock.elapsedRealtime()))
                return error(expired);
            if (load || tracks) return snapshot.describe(rows, tracks, offset);
            // A playlist's parent ID is not a song. Resolve it to its first playable child.
            CatalogCheck.Entry song = null;
            if (picked == folder) {
                for (CatalogCheck.Entry row : rows) if (row.playable) { song = row.find(rows); break; }
                if (song == null) return error("这个歌单没有可唯一识别的可播放歌曲。");
            } else {
                song = picked.find(rows);
                if (song == null || !song.playable) return error("歌曲已变化或不可播放，请刷新歌单。");
            }
            android.os.Bundle extras = check.extras(song);
            if (!running || catalog != snapshot || !snapshot.valid(generation, direct, SystemClock.elapsedRealtime()))
                return error(expired);
            lastGuard = null;
            coverCache = null;
            sent = true;
            player.getTransportControls().playFromMediaId(song.mediaId, extras);
            return new JSONObject().put("ok", true).put("nextId", snapshot.issue(picked))
                    .put("expectedTitle", song.displayTitle(0));
        } catch (CatalogCheck.Failure failure) {
            return error(failure.getMessage());
        } catch (Exception failed) {
            if (failed instanceof InterruptedException) Thread.currentThread().interrupt();
            return error(sent ? "请在手机核对播放结果，避免重复操作。" : "读取网易云目录失败，请重试。");
        }
    }

    public synchronized JSONObject handle(JSONObject request) {
        String command = request.optString("action");
        if ("catalog".equals(command) || "tracks".equals(command) || "playItem".equals(command))
            return directory(request, command);
        boolean sent = false;
        try {
            String action = request.optString("action", "");
            long epoch = generation;
            Track t = read();
            if (epoch != generation || !running) throw new Failure(CHANGED);
            if ("read".equals(action)) {
                // Keep the nonce stable only for the same live session and controls.
                if (epoch != readGeneration || !Policy.same(lastFingerprint, t.fingerprint)
                        || !t.player.getSessionToken().equals(lastToken)
                        || SystemClock.elapsedRealtime() - lastReadTime > MAX_AGE_MS || lastGuard == null) {
                    coverCache = null;
                    lastGuard = digest(UUID.randomUUID().toString());
                }
                lastFingerprint = t.fingerprint;
                lastToken = t.player.getSessionToken();
                lastReadTime = SystemClock.elapsedRealtime();
                readGeneration = epoch;
                return t.view.put("guard", lastGuard);
            }
            if (epoch != readGeneration || !Policy.same(lastGuard, request.optString("guard"))
                    || !Policy.same(lastFingerprint, t.fingerprint) || !t.player.getSessionToken().equals(lastToken)
                    || SystemClock.elapsedRealtime() - lastReadTime > MAX_AGE_MS)
                throw new Failure(CHANGED);
            if ("cover".equals(action)) return coverReply(request, t, epoch);
            if (!t.supports(action)) throw new Failure("当前状态不支持这项操作。");
            long position = -1;
            if ("seek".equals(action)) {
                Object n = request.opt("positionMs");
                if (!(n instanceof Integer || n instanceof Long)) throw new Failure("进度值无效。");
                position = ((Number)n).longValue();
                if (position < 0 || position >= t.duration) throw new Failure("进度超出歌曲范围。");
            }
            // Consume before sending. Never repeat a command after a timeout.
            lastGuard = null;
            coverCache = null;
            Track fresh = read();
            if (!running || epoch != generation || !t.sameTrack(fresh) || !t.fingerprint.equals(fresh.fingerprint))
                throw new Failure(CHANGED);
            MediaController.TransportControls tc = fresh.player.getTransportControls();
            sent = true;
            switch (action) {
                case "play": tc.play(); break;
                case "pause": tc.pause(); break;
                case "prev": tc.skipToPrevious(); break;
                case "next": tc.skipToNext(); break;
                case "seek": tc.seekTo(position); break;
                case "like": case "unlike":
                    tc.sendCustomAction(fresh.star, fresh.star.getExtras());
                    int target = action.equals("like") ? Heart.ON : Heart.OFF;
                    for (int delay : new int[]{420, 720, 1300}) {
                        Thread.sleep(delay);
                        if (!running || generation != epoch) break;
                        Track after = read();
                        if (!fresh.sameTrack(after)) break;
                        if (Policy.matches(fresh.state, after.state, target))
                            return new JSONObject().put("ok", true)
                                    .put("message", target == Heart.ON ? "已添加喜欢" : "已取消喜欢");
                    }
                    return error("已发送一次，未能确认变化。请在手机核对红心。");
                default: return error("不支持的操作。");
            }
            return new JSONObject().put("ok", true);
        } catch (Exception e) {
            lastGuard = null;
            coverCache = null;
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            if (sent) return error("已尝试发送，请在手机核对结果，避免重复操作。");
            if (e instanceof Failure) return error(e.getMessage());
            if (e instanceof SecurityException) return error("请检查手机音乐遥控器的通知使用权。");
            return error("网易云暂时无法响应，请稍后重试。");
        }
    }
}
