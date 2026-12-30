package local.netease.probe;

import java.util.Arrays;
import java.util.Collections;
import static local.netease.probe.CatalogCheck.*;

/** Local-only test. Synthetic data and no media controller calls. */
public final class CatalogTest {
    private static int count;
    static void check(boolean condition) {
        if (!condition) throw new AssertionError("Check " + count);
        count++;
    }
    static Entry track(Entry parent, String id, String title, boolean playable) {
        return new Entry(id, title, "歌手", null, playable, false, parent);
    }
    public static void main(String[] args) {
        Entry first = new Entry("entry-A", "第一项", "12 首", null, true, true, null);
        Entry second = new Entry("entry-B", "第二项", "https://example.invalid", null, true, true, null);
        check(first.subtitle.equals("12 首"));
        check(second.subtitle.isEmpty());
        check(new Entry("歌单名字", "歌单名字", "", null, true, true, null).displayTitle(1).equals("歌单名字"));
        check(new Entry("entry", "entry", "备选", null, true, true, null).displayTitle(1).equals("备选"));
        check(new Entry("entry", null, "12首歌", "来源", true, true, null).displayTitle(2).equals("来源"));
        Entry unknown = new Entry("entry", "entry", "12首", "private://id", true, true, null);
        check(unknown.browsable && unknown.displayTitle(1).equals("未命名歌单 02"));
        check(!track(first,"entry", "entry", false).playable);
        check(!track(first, "entry-A", "重复的父级", true).playable);
        check(!track(first, "", "标题", true).playable);
        check(first.find(Arrays.asList(second, first)) == first);
        check(first.find(Arrays.asList(first, first)) == null);
        Entry one = track(first,"song-A","歌 A",true), two = track(first,"song-B","歌 B",true);
        check(one.subtitle.equals("歌手") && !one.browsable && one.playable);
        check(one.find(Arrays.asList(two, one)) == one);
        check(one.find(Collections.singletonList(track(first,"song-A","歌 X",true))) == null);
        check(one.find(Collections.singletonList(track(first,"song-X","歌 A",true))) == null);
        check(one.find(Collections.singletonList(track(second,"song-A","歌 A",true))) == null);
        check(!one.find(Collections.singletonList(track(first,"song-A","歌 A",false))).playable);
        check(PAGE == 20 && Snapshot.offset(0) == 0 && Snapshot.offset(40L) == 40);
        for(Object arg : new Object[]{"20", 4.1, true, null, -1, (long)Integer.MAX_VALUE+1}) check(Snapshot.offset(arg) < 0);
        Snapshot cache = new Snapshot(7, null, 1000);
        check(cache.valid(7, null, 600999));
        check(!cache.valid(7, null, 601000));
        check(!cache.valid(8, null, 1001));
        String id = cache.issue(first), other = cache.issue(second);
        check(id.matches("[0-9a-f]{32}") && !id.equals(other));
        check(cache.consume("entry-A") == null);
        check(cache.open(id) == first && cache.open(id) == first);
        String songId = cache.issue(one), otherSong = cache.issue(two);
        check(cache.consume(songId) == one && cache.consume(songId) == null);
        String rotated = cache.issue(one);
        check(!rotated.equals(songId) && cache.consume(songId) == null);
        check(cache.consume(otherSong) == two);
        check(cache.open(other) == second && cache.consume(rotated) == null);
        check(cache.consume(id) == first && cache.consume(id) == null);
        check(new Snapshot(7, null, 1000).consume(other) == null);
        check(cache.consume(cache.issue(track(first, "blocked", "不可播放", false))) == null);
        System.out.println("Catalog checks passed: " + count);
    }
}
