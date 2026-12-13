package io.github.georgexie2333.usque

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.lang.reflect.Proxy
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Optional, foreground-only MASQUE scanner. Credentials never cross the
 * Flutter channel. Only a bounded scan report and progress counters do.
 */
internal class WarpScoutScanHost(
    private val vpnActive: () -> Boolean,
    private val exportIdentity: (String) -> ByteArray,
) {
    companion object {
        private const val CHANNEL = "io.github.georgexie2333.usque/warpscout"
        private const val MAX_EVENT_CHARS = 192 * 1024
        // gomobile has a process-global engine. A recreated Activity cannot
        // start a second operation while its predecessor is shutting down.
        private val occupied = AtomicBoolean(false)
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val cancelRequested = AtomicBoolean(false)
    private var channel: MethodChannel? = null

    @Volatile
    private var status: Map<String, Any> = mapOf("state" to "idle")

    @Volatile
    private var ownsScan = false

    @Volatile
    private var closed = false

    fun attach(messenger: BinaryMessenger) {
        channel?.setMethodCallHandler(null)
        channel =
            MethodChannel(messenger, CHANNEL).also { attached ->
                attached.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "available" -> result.success(available())
                        "status" -> result.success(status)
                        "cancel" -> {
                            cancel()
                            result.success(null)
                        }
                        "start" -> {
                            val profile = call.argument<String>("profile_id")
                            val protocol = call.argument<String>("protocol")
                            if (profile.isNullOrBlank() ||
                                (protocol != "masque" && protocol != "masque-h2")
                            ) {
                                result.error("INVALID_ARGUMENT", "Invalid scan options.", null)
                            } else if (vpnActive()) {
                                result.error("WARPSCOUT_VPN_ACTIVE", "Disconnect VPN before scanning.", null)
                            } else if (!available() || closed) {
                                result.error("WARPSCOUT_UNAVAILABLE", "Scanner is not linked.", null)
                            } else if (!occupied.compareAndSet(false, true)) {
                                result.error("WARPSCOUT_BUSY", "A scan is already running.", null)
                            } else {
                                val ipv6 = call.argument<Boolean>("ipv6") == true
                                val telegram = call.argument<Boolean>("checkTelegram") == true
                                cancelRequested.set(false)
                                ownsScan = true
                                status = mapOf("state" to "running", "completed" to 0, "total" to 0)
                                executor.execute { scan(profile, protocol, ipv6, telegram) }
                                result.success(null)
                            }
                        }
                        else -> result.notImplemented()
                    }
                }
            }
    }

    private fun available(): Boolean =
        runCatching {
            Class.forName("mobileapi.Mobileapi")
            Class.forName("mobileapi.Listener")
        }.isSuccess

    private fun scan(
        profile: String,
        protocol: String,
        ipv6: Boolean,
        telegram: Boolean,
    ) {
        var document: ByteArray? = null
        try {
            if (cancelRequested.get()) return
            require(!vpnActive())
            document = exportIdentity(profile)
            val config = JSONObject(document.toString(Charsets.UTF_8))
            // Managed Zero Trust identities must not be used by this scanner.
            require(config.optString("zero_trust_team").isBlank())
            require(config.optString("identity_provider") != "zero_trust")
            val account =
                JSONObject().put(
                    "masque",
                    JSONObject()
                        .put("private_key", config.getString("private_key"))
                        .put("peer_public_key", config.getString("endpoint_pub_key"))
                        .put("ipv4", config.getString("ipv4"))
                        .put("ipv6", config.getString("ipv6")),
                )
            val options =
                JSONObject()
                    .put("protocol", protocol)
                    .put("ipv6", ipv6)
                    .put("checkTelegram", telegram)
                    .put("port", 443)
                    .put("timeoutSec", 5)
                    .put("jobs", 8)
                    .put("samplePerSubnet", 4)
                    .put("masqueAttempts", 2)
                    .put("mtu", 1280)
            val request =
                JSONObject()
                    .put("schemaVersion", 1)
                    .put("operation", "scan")
                    .put("accountJson", account.toString())
                    .put("payload", options)
            val api = Class.forName("mobileapi.Mobileapi")
            val listenerType = Class.forName("mobileapi.Listener")
            val listener =
                Proxy.newProxyInstance(listenerType.classLoader, arrayOf(listenerType)) { _, method, args ->
                    if (method.name == "onEvent" && args?.size == 1) {
                        val raw = args[0] as? String
                        if (raw != null) onEvent(raw)
                        if (vpnActive()) cancelRequested.set(true)
                        if (cancelRequested.get()) cancelNative()
                    }
                    null
                }
            if (cancelRequested.get()) return
            require(!vpnActive())
            api.getMethod("start", String::class.java, listenerType).invoke(null, request.toString(), listener)
            if (status["state"] == "running") {
                status = mapOf("state" to "error", "code" to "WARPSCOUT_NO_REPORT")
            }
        } catch (_: Exception) {
            // Native errors may contain credential or endpoint details.
            status = mapOf("state" to "error", "code" to "WARPSCOUT_SCAN_FAILED")
        } catch (_: LinkageError) {
            status = mapOf("state" to "error", "code" to "WARPSCOUT_UNAVAILABLE")
        } finally {
            document?.fill(0)
            if (cancelRequested.get()) status = mapOf("state" to "cancelled")
            ownsScan = false
            occupied.set(false)
        }
    }

    private fun onEvent(raw: String) {
        if (cancelRequested.get() || raw.length > MAX_EVENT_CHARS) return
        val event = JSONObject(raw)
        if (event.optInt("schemaVersion") != 1 || event.optString("operation") != "scan") return
        if (event.optString("type") == "completed") {
            status = mapOf("state" to "completed", "event" to raw)
        } else {
            status =
                mapOf(
                    "state" to "running",
                    "completed" to event.optInt("completed").coerceAtLeast(0),
                    "total" to event.optInt("total").coerceAtLeast(0),
                )
        }
    }

    private fun cancelNative() {
        runCatching { Class.forName("mobileapi.Mobileapi").getMethod("cancel").invoke(null) }
    }

    private fun cancel() {
        if (!ownsScan) return
        cancelRequested.set(true)
        cancelNative()
    }

    fun close() {
        closed = true
        channel?.setMethodCallHandler(null)
        channel = null
        cancel()
        executor.shutdown()
    }
}
