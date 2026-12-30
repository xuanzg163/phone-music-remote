package local.netease.probe;

import static local.netease.probe.Heart.*;

/** Only controls explicitly published by the music app participate. */
final class Policy {
    static final int CONFLICT = -2;
    static int merge(int old, int next) {
        if (next == UNKNOWN || next == old) return old;
        if (old == UNKNOWN) return next;
        return CONFLICT;
    }
    static boolean canUse(int current, int kind, int target) {
        if (current == CONFLICT || (target != ON && target != OFF) || current == target) return false;
        if (kind == LIKE) return target == ON;
        if (kind == UNLIKE) return target == OFF;
        // Never guess a direction from an unknown toggle.
        return kind == TOGGLE && current != UNKNOWN;
    }
    static boolean maySwitchOnce(int current, int kind) {
        return current == UNKNOWN && kind == TOGGLE;
    }
    static boolean same(String a, String b) { return a != null && !a.isEmpty() && a.equals(b); }
    static boolean matches(int old, int now, int target) {
        if (now != ON && now != OFF) return false;
        return target == UNKNOWN ? old != UNKNOWN && now != old : target == now && old != target;
    }
    static String name(int value) {
        if (value == ON) return "已喜欢";
        if (value == OFF) return "未喜欢";
        return value == CONFLICT ? "信息冲突" : "状态未知";
    }
}
