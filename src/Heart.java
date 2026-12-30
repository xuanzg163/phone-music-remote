package local.netease.probe;

import java.util.Locale;

/** Classifies published controls only. A hint is not proof of an account change. */
public final class Heart {
    public static final int UNKNOWN = -1, OFF = 0, ON = 1;
    public static final int NONE = 0, LIKE = 1, UNLIKE = 2, TOGGLE = 3;

    private Heart() {}

    private static String norm(String value) {
        if (value == null) return "";
        if (value.length() > 256) return "#invalid";
        return value.trim().replace('歡', '欢').replace('紅', '红').replace('這', '这')
                .replace("\uFE0F", "").replaceAll("([a-z])([A-Z])", "$1_$2")
                .toLowerCase(Locale.ROOT).replaceAll("[ .:/-]+", "_");
    }

    private static boolean blocked(String s) {
        return s.matches(".*(不喜欢|不感兴趣|收藏|歌单|列表|赞|拉黑|分享|评论|praise|blacklist|dis_?like|not_interested|"
                + "thumbs?_?(up|down)|playlist|play_list|favorite|favourite|#invalid).*");
    }

    // A generic LIKE identifier is often reused for both states.
    private static int kind(String key) {
        switch (key) {
            case "取消喜欢": case "取消红心": case "移除喜欢":
            case "unlike": case "un_like": case "unlike_song": case "unlike_track":
            case "cancel_like": case "remove_like": case "remove_heart":
                return UNLIKE;
            case "添加喜欢": case "标记喜欢": case "加入喜欢": case "添加红心":
            case "add_like": case "add_heart": case "mark_as_liked":
                return LIKE;
            case "喜欢": case "我喜欢": case "喜欢这首歌": case "红心": case "❤":
            case "♡": case "♥": case "切换喜欢": case "喜欢_取消喜欢":
            case "已喜欢": case "未喜欢": case "like": case "heart": case "liked":
            case "not_liked": case "like_song": case "like_music": case "like_track":
            case "toggle_like": case "like_toggle": case "toggle_heart": case "like_unlike":
                return TOGGLE;
            default:
                return NONE;
        }
    }

    private static int iconHint(String icon) {
        if (icon.matches("(?:[a-z0-9]+_)*(?:not_liked|un_liked)")) return OFF;
        if (icon.matches(".*(?:not_|un_like_|no_like_).*")) return UNKNOWN;
        if (icon.matches("(?:[a-z0-9]+_)*(?:liked|(?:like|heart)_(?:selected|checked|filled|on))")) return ON;
        if (icon.matches("(?:[a-z0-9]+_)*(?:unliked|(?:like|heart)_(?:unselected|unchecked|outline|empty|off))")) return OFF;
        return UNKNOWN;
    }

    // Return a current state only for explicit labels or clearly named state icons.
    // Color, heart glyphs, and a generic action name do not identify the current state.
    private static int classify(String label, String actionId, String iconName, boolean wantState) {
        String text = norm(label), id = norm(actionId), icon = norm(iconName);
        int reject = wantState ? UNKNOWN : NONE;
        if (blocked(text) || blocked(id) || blocked(icon) || id.contains("not_like")
                || id.matches(".*(?:^|_)(?:play|pause|previous|next|skip|download|share|comment|delete|ban|seek)(?:_|$).*")) {
            return reject;
        }
        int a = kind(text);
        if (!text.isEmpty() && a == NONE) return reject;
        id = id.replaceFirst("^com_netease_cloudmusic_", "")
                .replaceFirst("^(?:media_session_|media_|music_|notification_|custom_)?action_", "");
        int b = kind(id);
        int hint = iconHint(icon);
        if (a == NONE && b == NONE) {
            if (!id.isEmpty() || hint == UNKNOWN) return reject;
            a = TOGGLE;
        }
        if ((a == LIKE && b == UNLIKE) || (a == UNLIKE && b == LIKE)) return reject;
        int action = (a == LIKE || b == LIKE) ? LIKE : (a == UNLIKE || b == UNLIKE) ? UNLIKE : TOGGLE;
        boolean on = action == UNLIKE || text.equals("已喜欢") || text.equals("liked") || hint == ON;
        boolean off = text.equals("未喜欢") || text.equals("not_liked") || hint == OFF;
        if (on && (off || action == LIKE)) return reject;
        if (wantState) return on ? ON : off ? OFF : UNKNOWN;
        return action;
    }

    public static int action(String label, String actionId, String iconName) {
        return classify(label, actionId, iconName, false);
    }

    public static int stateHint(String label, String actionId, String iconName) {
        return classify(label, actionId, iconName, true);
    }
}
