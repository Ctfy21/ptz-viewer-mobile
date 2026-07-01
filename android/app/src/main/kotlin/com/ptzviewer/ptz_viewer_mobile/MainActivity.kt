package com.ptzviewer.ptz_viewer_mobile

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "ptz_viewer/routes"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "getVpnRoutedPrefixes") {
                    result.success(getVpnRoutedPrefixes())
                } else {
                    result.notImplemented()
                }
            }
    }

    /**
     * Returns "a.b.c" /24 prefixes for remote LANs routed through the active VPN
     * (e.g. 192.168.42.0/24 behind a tun0 tunnel), so the Dart side can scan
     * them. The default route 0.0.0.0/0 and subnets wider than /24 are skipped
     * (too broad to scan blindly). Best-effort: any failure returns an empty
     * list and the caller falls back to local-IP subnets + manual "+" entry.
     */
    private fun getVpnRoutedPrefixes(): List<String> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return emptyList()
        val out = LinkedHashSet<String>()
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return emptyList()
            for (net in cm.allNetworks) {
                val caps = cm.getNetworkCapabilities(net) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                val lp = cm.getLinkProperties(net) ?: continue
                for (route in lp.routes) {
                    val dest = route.destination ?: continue
                    val addr = dest.address ?: continue
                    val host = addr.hostAddress ?: continue
                    if (host == "0.0.0.0") continue // skip default route
                    val len = dest.prefixLength
                    if (len < 24 || len > 32) continue // only LAN-sized routes
                    val prefix = toPrivatePrefix24(host) ?: continue
                    out.add(prefix)
                }
            }
        } catch (e: Exception) {
            // best-effort: swallow; caller falls back
        }
        return out.toList()
    }

    /** First three octets of a dotted IPv4 address, only for private/LAN ranges. */
    private fun toPrivatePrefix24(host: String): String? {
        val parts = host.split(".")
        if (parts.size != 4) return null
        val a = parts[0].toIntOrNull() ?: return null
        val b = parts[1].toIntOrNull() ?: return null
        val c = parts[2].toIntOrNull() ?: return null
        if (a == 10) return "$a.$b.$c"
        if (a == 192 && b == 168) return "$a.$b.$c"
        if (a == 172 && b in 16..31) return "$a.$b.$c"
        if (a == 100 && b in 64..127) return "$a.$b.$c"
        return null
    }
}
