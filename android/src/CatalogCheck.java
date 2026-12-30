package local.netease.probe;

import android.media.MediaDescription;
import android.media.browse.MediaBrowser;
import android.media.browse.MediaBrowser.MediaItem;
import android.media.session.MediaController;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;
import java.util.regex.Pattern;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Only follow the direct session's 我的 branch and one explicitly selected playlist. */
final class CatalogCheck {
    static final int PAGE = 20;
    private static final int LIMIT = 40;
    static final class Failure extends Exception {
        Failure(String message) { super(message); }
    }

    static final class Entry {
        private static final Pattern COUNT = Pattern.compile("[0-9]{1,7}\\s*(首|首歌|首歌曲|首音乐|个作品)");
        private static final Pattern CONTROL = Pattern.compile("[\\p{Cntrl}\\u202a-\\u202e\\u2066-\\u2069]");
        private static final Pattern URI_OR_ID = Pattern.compile("(?i)://|www\\.|^[0-9]{9,}$");
        private static final Pattern HAN = Pattern.compile("[\\u3400-\\u9fff]");
        final String mediaId, title, subtitle;
        final boolean playable, browsable;
        final Entry folder;

        Entry(String id, CharSequence name, CharSequence detail, CharSequence description,
              boolean available, boolean browse, Entry parent) {
            mediaId = id == null ? "" : id;
            folder = parent;
            String label = clean(name), sub = clean(detail), desc = clean(description);
            if (parent == null && label.isEmpty() && !count(sub)) label = sub;
            if (parent == null && label.isEmpty() && !count(desc)) label = desc;
            title = label;
            if (sub.isEmpty() || sub.equals(title)) sub = desc;
            subtitle = !sub.equals(title) && (parent != null || count(sub)) ? shorten(sub) : "";
            browsable = parent == null && browse && !mediaId.isEmpty();
            playable = available && !mediaId.isEmpty() && !title.isEmpty()
                    && (parent == null || !mediaId.equals(parent.mediaId));
        }

        static Entry from(MediaItem item, Entry parent) {
            MediaDescription d = item.getDescription();
            return new Entry(item.getMediaId(), d.getTitle(), d.getSubtitle(), d.getDescription(),
                    item.isPlayable(), item.isBrowsable(), parent);
        }

        private static boolean count(String value) {
            return COUNT.matcher(value).matches();
        }

        private String clean(CharSequence value) {
            if (value == null) return "";
            String text = CONTROL.matcher(value).replaceAll(" ").trim();
            if (URI_OR_ID.matcher(text).find()) return "";
            if (text.equals(mediaId) && !HAN.matcher(text).find()) return "";
            return text;
        }

        private static String shorten(String text) {
            return text.codePointCount(0, text.length()) > 72 ? text.substring(0, text.offsetByCodePoints(0, 71)) + "…" : text;
        }

        String displayTitle(int index) {
            if (!title.isEmpty()) return shorten(title);
            return String.format(Locale.ROOT, folder == null ? "未命名歌单 %02d" : "未命名歌曲 %02d", index + 1);
        }

        Entry find(List<Entry> current) {
            Entry found = null;
            for (Entry other : current) {
                if (!mediaId.equals(other.mediaId)) continue;
                if (found != null || folder != other.folder || !title.equals(other.title)) return null;
                found = other;
            }
            return found;
        }
    }

    /** Per authorized connection. Parent handles survive paging, track handles do not. */
    static final class Snapshot {
        static int offset(Object value) {
            if (!(value instanceof Integer || value instanceof Long)) return -1;
            long n = ((Number)value).longValue();
            return n < 0 || n > Integer.MAX_VALUE ? -1 : (int)n;
        }
        final long epoch, expires;
        final MediaController owner;
        private final Map<String, Entry> choices = new HashMap<>(), page = new HashMap<>();

        Snapshot(long epoch, MediaController owner, long now) {
            this.epoch = epoch;
            this.owner = owner;
            expires = now + 600000;
        }

        boolean valid(long session, MediaController controller, long now) {
            return session == epoch && owner == controller && now < expires;
        }

        String issue(Entry entry) {
            String id = UUID.randomUUID().toString().replace("-", "");
            if (entry.browsable || entry.playable) (entry.folder == null ? choices : page).put(id, entry);
            return id;
        }

        Entry open(String id) {
            Entry folder = choices.get(id);
            if (folder == null || !folder.browsable) return null;
            page.clear();
            return folder;
        }

        Entry consume(String id) {
            Entry item = page.remove(id);
            if (item != null) return item;
            Entry parent = choices.remove(id);
            if (parent != null) page.clear();
            return parent;
        }

        JSONObject describe(List<Entry> entries, boolean tracks, int start) throws JSONException, Failure {
            if (start < 0 || (start != 0 && start >= entries.size())) throw new Failure("歌曲页已变化，请从第一页刷新。");
            JSONArray result = new JSONArray();
            int n = Math.min(tracks ? PAGE : LIMIT, entries.size() - start);
            for (int i = start; i < start + n; i++) {
                Entry entry = entries.get(i);
                boolean unique = entry.find(entries) != null;
                String id = issue(entry);
                if (!unique) { choices.remove(id); page.remove(id); }
                result.put(new JSONObject().put("id", id).put("title", entry.displayTitle(i))
                    .put("subtitle", entry.subtitle).put("playable", unique && entry.playable)
                    .put("browsable", unique && entry.browsable));
            }
            return new JSONObject().put("items", result).put("total", entries.size()).put("offset", start);
        }
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final CountDownLatch done = new CountDownLatch(1);
    private final Map<String, MediaBrowser.SubscriptionCallback> subscriptions = new HashMap<>();
    private final List<Entry> rows = new ArrayList<>();
    private final Entry folder;
    private List<MediaItem> songs;
    private MediaBrowser browser;
    private String result;

    CatalogCheck(Entry folder) { this.folder = folder; }

    // Only the BLE worker waits. The main looper owns the existing connection.
    List<Entry> read(Supplier<MediaBrowser> current, MediaController controller) throws InterruptedException, Failure {
        Runnable start = () -> {
            try {
                browser = current.get();
                if (browser == null || !browser.isConnected() ||
                        !browser.getSessionToken().equals(controller.getSessionToken())) {
                    finish("网易云媒体目录未连接。");
                } else subscribe(browser.getRoot(), 0);
            } catch (RuntimeException unavailable) { finish("网易云媒体目录暂时不可用。"); }
        };
        main.post(start);
        try {
            if (!done.await(4300, TimeUnit.MILLISECONDS)) throw new Failure("读取歌单超时，请刷新重试。");
            if (!result.isEmpty()) throw new Failure(result);
            // Parse potentially long track lists off the UI thread. No extras survive this request.
            if (songs != null) for (MediaItem item : songs) if (item != null) rows.add(Entry.from(item, folder));
            return rows;
        } finally {
            main.removeCallbacks(start);
            if (done.getCount() > 0) main.post(() -> finish(""));
        }
    }

    Bundle extras(Entry target) {
        if (songs != null) for (MediaItem song : songs) {
            if (song != null && target.mediaId.equals(song.getMediaId())) return song.getDescription().getExtras();
        }
        return null;
    }

    private void subscribe(String id, int level) {
        if (id == null || id.isEmpty() || subscriptions.containsKey(id)) { finish("网易云未提供可读目录。"); return; }
        MediaBrowser.SubscriptionCallback cb = new MediaBrowser.SubscriptionCallback() {
            boolean returned;
            @Override public void onError(String parent) { onChildrenLoaded(parent, null); }
            @Override public void onChildrenLoaded(String parent, List<MediaItem> children) {
                if (returned || result != null) return;
                returned = true;
                if (children == null || !id.equals(parent)) { finish("网易云未返回可读的媒体目录。"); return; }
                try {
                    if (level == 2) {
                        songs = children;
                        finish(songs.isEmpty() ? "网易云未返回这个歌单的歌曲。" : "");
                        return;
                    }
                    for (MediaItem item : children) {
                        if (item == null) continue;
                        if (level == 0) {
                            CharSequence title = item.getDescription().getTitle();
                            String name = title == null ? "" : title.toString().replaceAll("\\s+|[（(]?[0-9]+[)）]?$", "");
                            if (item.isBrowsable() && name.matches("我的|我的音乐|我的云音乐|个人中心|我的收藏|我的曲库|我的资料库")) {
                                subscribe(item.getMediaId(), 1);
                                return;
                            }
                        } else {
                            rows.add(Entry.from(item, null));
                            if (rows.size() == LIMIT) break;
                        }
                    }
                    if (level == 0) { finish("网易云没有返回「我的」目录。"); return; }
                    if (folder == null) { finish(""); return; }
                    Entry verified = folder.find(rows);
                    if (verified == null || !verified.browsable) { finish("歌单已变化，请刷新「我的」。"); return; }
                    rows.clear();
                    subscribe(verified.mediaId, 2);
                } catch (RuntimeException badItem) { finish("无法读取网易云目录。"); }
            }
        };
        subscriptions.put(id, cb);
        try { browser.subscribe(id, cb); }
        catch (RuntimeException denied) { cb.onError(id); }
    }

    private void finish(String message) {
        if (result != null) return;
        result = message;
        for (Map.Entry<String, MediaBrowser.SubscriptionCallback> entry : subscriptions.entrySet()) {
            try { browser.unsubscribe(entry.getKey(), entry.getValue()); } catch (RuntimeException ignored) { }
        }
        subscriptions.clear();
        done.countDown();
    }
}
