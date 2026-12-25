import java.lang.reflect.Field;
import java.util.List;

public class TestAgent {
    private static void verifyFlag(String className, String getterName, String fieldName) throws Exception {
        Class<?> type = Class.forName(className);
        Object instance = type.getMethod("getDefaultInstance").invoke(null);
        boolean getter = (Boolean) type.getMethod(getterName).invoke(instance);
        Field field = type.getDeclaredField(fieldName);
        field.setAccessible(true);
        boolean stored = field.getBoolean(instance);
        System.out.println("RESULT " + className + " getter=" + getter + " field=" + stored);
        if (!getter || !stored) throw new AssertionError("flag was not patched: " + className);
    }

    public static void main(String[] args) throws Exception {
        verifyFlag("com.lunarclient.websocket.cosmetic.v2.LoginResponse",
                "getHasAllCosmeticsFlag", "hasAllCosmeticsFlag_");
        verifyFlag("com.lunarclient.websocket.emote.v1.LoginResponse",
                "getHasAllEmotesFlag", "hasAllEmotesFlag_");
        verifyFlag("com.lunarclient.websocket.spray.v1.LoginResponse",
                "getHasAllSpraysFlag", "hasAllSpraysFlag_");
        verifyFlag("com.lunarclient.websocket.badge.v1.LoginResponse",
                "getHasAllBadgesFlag", "hasAllBadgesFlag_");

        Class<?> cosmetic = Class.forName("com.lunarclient.websocket.cosmetic.v2.LoginResponse");
        Object instance = cosmetic.getMethod("getDefaultInstance").invoke(null);
        Object plus = cosmetic.getMethod("getPlusColor").invoke(instance);
        int plusColor = (Integer) plus.getClass().getMethod("getColor").invoke(plus);
        List<?> colors = (List<?>) cosmetic.getMethod("getAvailableLunarPlusColorsList").invoke(instance);
        if (plusColor == 0 || colors.isEmpty()) throw new AssertionError("plus colors not patched");
        System.out.println("RESULT plusColor=" + Integer.toHexString(plusColor)
                + " availablePlusColors=" + colors.size());
        System.out.println("PASS");
    }
}
