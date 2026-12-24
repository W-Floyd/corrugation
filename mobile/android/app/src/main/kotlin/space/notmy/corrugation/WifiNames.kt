package space.notmy.corrugation

import android.content.Context
import android.net.ConnectivityManager
import android.net.ConnectivityManager.NetworkCallback
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/**
 * Sends the name of the Wi-Fi the phone is on, now and as it changes; null when on none, or when
 * Android won't say, which takes precise location permission and location turned on.
 */
class WifiNames(context: Context) : EventChannel.StreamHandler {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val wifi = context.applicationContext.getSystemService(WifiManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var callback: NetworkCallback? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        stop()
        val watcher = Watcher(events)
        val callback =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                object : NetworkCallback(FLAG_INCLUDE_LOCATION_INFO) {
                    override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) =
                        watcher.on(n, (c.transportInfo as? WifiInfo)?.ssid)

                    override fun onLost(n: Network) = watcher.lost(n)
                }
            } else {
                object : NetworkCallback() {
                    @Suppress("DEPRECATION")
                    override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) =
                        watcher.on(n, wifi.connectionInfo?.ssid)

                    override fun onLost(n: Network) = watcher.lost(n)
                }
            }
        this.callback = callback
        // Without a Wi-Fi network there is no callback to say so.
        val onWifi =
            connectivity.getNetworkCapabilities(connectivity.activeNetwork)
                ?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        if (!onWifi) events.success(null)
        val request =
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build()
        connectivity.registerNetworkCallback(request, callback, main)
    }

    override fun onCancel(arguments: Any?) = stop()

    private fun stop() {
        callback?.let(connectivity::unregisterNetworkCallback)
        callback = null
    }

    private class Watcher(private val events: EventChannel.EventSink) {
        private var network: Network? = null
        private var last: String? = null

        fun on(network: Network, ssid: String?) {
            // Quoted, unless it isn't text or isn't known.
            val name = ssid?.takeIf { it.length > 2 && it.startsWith('"') }?.removeSurrounding("\"")
            // Called for every change in signal strength too.
            if (network == this.network && name == last) return
            this.network = network
            last = name
            events.success(name)
        }

        fun lost(network: Network) {
            if (network != this.network) return
            this.network = null
            last = null
            events.success(null)
        }
    }
}
