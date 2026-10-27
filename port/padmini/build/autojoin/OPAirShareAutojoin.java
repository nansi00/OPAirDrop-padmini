/**
 * Re-asserts the framework's global Wi-Fi autojoin flag.
 *
 * mosey's provider calls WifiManager.allowAutojoinGlobal(false) shortly after it
 * starts, and an LSPosed module scoped to mosey causes a second call from a
 * different thread that does not go through mosey's own byt.q(Z) helper (that
 * one is already patched to always pass true). Once the flag is false the
 * framework never picks a network again, so a dropped STA cannot re-associate
 * and Wi-Fi looks permanently dead until someone taps the network by hand.
 *
 * There is no shell command for this flag, so the module runs this class through
 * app_process as root, the same way payload/native/session-wifi.jar is run.
 * Everything is resolved by reflection: the tool compiles without android.jar
 * and does not depend on hidden-API stubs at build time.
 *
 * Usage: app_process /system/bin OPAirShareAutojoin [0|1]   (default 1)
 */
public final class OPAirShareAutojoin {

    public static void main(String[] args) {
        boolean enable = args.length == 0 || !"0".equals(args[0]);
        try {
            Class<?> serviceManager = Class.forName("android.os.ServiceManager");
            Object binder = serviceManager.getMethod("getService", String.class)
                    .invoke(null, "wifi");
            if (binder == null) {
                System.err.println("wifi service not found");
                System.exit(2);
            }
            Class<?> iBinder = Class.forName("android.os.IBinder");
            Class<?> stub = Class.forName("android.net.wifi.IWifiManager$Stub");
            Object wifiManager = stub.getMethod("asInterface", iBinder).invoke(null, binder);
            Class<?> iface = Class.forName("android.net.wifi.IWifiManager");
            // SDK 37 binder signature: allowAutojoinGlobal(boolean, String, Bundle).
            // The two-argument public API is a thin wrapper around this.
            Class<?> bundleClass = Class.forName("android.os.Bundle");
            Object extras = bundleClass.getDeclaredConstructor().newInstance();
            iface.getMethod("allowAutojoinGlobal", boolean.class, String.class, bundleClass)
                    .invoke(wifiManager, enable, "android", extras);
            System.out.println("allowAutojoinGlobal(" + enable + ") ok");
        } catch (Throwable t) {
            Throwable cause = (t.getCause() != null) ? t.getCause() : t;
            System.err.println("failed: " + cause);
            System.exit(1);
        }
    }
}
