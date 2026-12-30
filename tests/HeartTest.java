package local.netease.probe;

import static local.netease.probe.Heart.*;

public final class HeartTest {
    private static int count;

    private static void expect(String label, String id, String icon, int operation, int state) {
        int a = action(label, id, icon), h = stateHint(label, id, icon);
        if (a != operation || h != state) {
            throw new AssertionError(label + " / " + id + " / " + icon + " got " + a + ", " + h);
        }
        count++;
    }

    public static void main(String[] args) {
        expect(null, null, null, NONE, UNKNOWN);
        expect("喜欢", "", "", TOGGLE, UNKNOWN);
        expect("喜欢", "com.netease.cloudmusic.action.LIKE", "ic_heart_filled", TOGGLE, ON);
        expect("喜欢", "com.netease.cloudmusic.action.LIKE", "ic_heart_outline", TOGGLE, OFF);
        expect("喜欢", "toggleLike", "drawable/ic_liked", TOGGLE, ON);
        expect("喜歡", null, "ic_heart_not_liked", TOGGLE, OFF);
        expect("取消喜歡", "LIKE", "", UNLIKE, ON);
        expect("已喜欢", "", "", TOGGLE, ON);
        expect("未喜欢", "", "", TOGGLE, OFF);
        expect("添加喜欢", "", "", LIKE, UNKNOWN);
        expect("已喜欢", "ADD_LIKE", null, NONE, UNKNOWN);
        expect("喜欢", "", "ic_like_unselected", TOGGLE, OFF);
        expect("❤️", null, "heart", TOGGLE, UNKNOWN);
        expect("Like", "com.netease.cloudmusic.action.toggleLike", "", TOGGLE, UNKNOWN);
        expect("Unlike", null, "", UNLIKE, ON);
        expect("", "com.netease.cloudmusic.action.CANCEL_LIKE", "", UNLIKE, ON);
        expect("", "addLike", "ic_heart_empty", LIKE, OFF);
        expect("喜欢", "dislike", "", NONE, UNKNOWN);
        expect("喜欢", "ACTION_NEXT", "", NONE, UNKNOWN);
        expect("喜欢", "pause", "", NONE, UNKNOWN);
        expect("喜欢", "share", "", NONE, UNKNOWN);
        expect("喜欢", "com.netease.cloudmusic.action.DOWNLOAD", "", NONE, UNKNOWN);
        expect("喜欢", "ACTION_NOT_LIKE", "", NONE, UNKNOWN);
        expect("喜欢", "toggleLike", "ic_thumb_down", NONE, UNKNOWN);
        expect("取消喜欢", "ACTION_ADD_LIKE", "", NONE, UNKNOWN);
        expect("取消喜欢", null, "ic_heart_off", NONE, UNKNOWN);
        expect("已喜欢", null, "ic_heart_outline", NONE, UNKNOWN);
        expect("", "", "ic_heart", NONE, UNKNOWN);
        for (String other : new String[]{"不喜欢", "不感兴趣", "收藏", "赞", "点赞", "添加到歌单",
                "加入我喜欢的音乐", "收藏歌单", "收藏到歌单", "取消收藏", "收藏电台", "我的喜欢列表",
                "dislike", "thumbs down", "add to playlist", "replay", "somethingLike", "分享"}) {
            expect(other, "LIKE", "ic_heart_selected", NONE, UNKNOWN);
            expect("", other, null, NONE, UNKNOWN);
        }
        System.out.println("Heart tests passed: " + count);
    }
}
