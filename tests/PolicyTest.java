package local.netease.probe;
import static local.netease.probe.Heart.*;
import static local.netease.probe.Policy.*;
public class PolicyTest {
    private static int count;
    static void check(boolean b) { if (!b) throw new AssertionError(count); count++; }
    public static void main(String[] args) {
        for (int k: new int[] {NONE, LIKE, UNLIKE, TOGGLE}) {
            check(!canUse(CONFLICT, k, ON));
            check(!canUse(CONFLICT, k, OFF));
            check(!canUse(ON, k, ON));
            check(!canUse(OFF, k, OFF));
        }
        check(!canUse(UNKNOWN, TOGGLE, ON));
        check(!canUse(UNKNOWN, TOGGLE, OFF));
        check(canUse(ON, TOGGLE, OFF));
        check(canUse(OFF, TOGGLE, ON));
        check(!canUse(OFF, UNLIKE, ON));
        check(!canUse(ON, LIKE, OFF));
        check(canUse(UNKNOWN, UNLIKE, OFF));
        check(canUse(UNKNOWN, LIKE, ON));
        check(!maySwitchOnce(CONFLICT, TOGGLE));
        check(!maySwitchOnce(OFF, TOGGLE));
        check(maySwitchOnce(UNKNOWN, TOGGLE));
        check(merge(UNKNOWN, OFF) == OFF);
        check(merge(ON, OFF) == CONFLICT);
        check(merge(CONFLICT, ON) == CONFLICT);
        check(!same(null, null) && !same("", "") && !same("a","b") && same("a","a"));
        check(!matches(UNKNOWN, OFF, UNKNOWN));
        check(!matches(ON, UNKNOWN, OFF));
        check(!matches(OFF, OFF, OFF));
        check(matches(OFF, ON, ON));
        check(matches(ON, OFF, OFF));
        System.out.println("Policy tests passed: " + count);
    }
}
