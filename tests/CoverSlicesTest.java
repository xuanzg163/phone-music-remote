package local.netease.probe;

import java.util.Base64;
import java.util.Random;
import local.netease.probe.MediaBridge.CoverSlices;

/** Plain JVM test. Compile alongside the Android classes, run without android.jar. */
public final class CoverSlicesTest {
    private static int count;
    private static void check(boolean valid) {
        if (!valid) throw new AssertionError("Check " + count);
        count++;
    }

    public static void main(String[] args) {
        Random rng = new Random(17863L);
        for (int length : new int[] {0, 1, 2, 1535, 1536, 1537, 3072, 3073, 12000}) {
            byte[] jpeg = new byte[length];
            rng.nextBytes(jpeg);
            String original = Base64.getEncoder().encodeToString(jpeg);
            CoverSlices cache = new CoverSlices("guard1", original);
            check(cache.matches("guard1") && !cache.matches("guard2") && !cache.matches(null));
            for (Object bad : new Object[]{null, false, "0", 0.0, -1, -1L, 4294967296L,
                    Integer.MAX_VALUE, Long.MAX_VALUE, original.length()+1}) {
                check(cache.slice(bad) == null);
            }
            if (original.isEmpty()) {
                check(cache.slice(0).isEmpty());
                continue;
            }
            check(cache.slice(original.length()) == null);
            check(cache.slice((long) original.length()-1).equals(original.substring(original.length()-1)));
            StringBuilder joined = new StringBuilder();
            while (joined.length() < original.length()) {
                String part = cache.slice(joined.length());
                check(part.length() == Math.min(2048, original.length()-joined.length()));
                check(part.equals(cache.slice((long)joined.length())));
                joined.append(part);
            }
            check(joined.toString().equals(original));
        }
        System.out.println("Cover slice checks passed: " + count);
    }
}
