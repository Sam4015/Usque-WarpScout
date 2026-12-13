package io.github.georgexie2333.usque

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.lang.reflect.Proxy
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class WarpScoutIdentity(
    val document: ByteArray,
    val sni: String,
)

/**
 * Optional, foreground-only MASQUE scanner. Credentials never cross the
 * Flutter channel. Only a bounded scan report and progress counters do.
 */
internal class WarpScoutScanHost(
    private val vpnActive: () -> Boolean,
    private val canStart: () -> Boolean,
    private val exportIdentity: (String) -> WarpScoutIdentity,
) {
    companion object {
        private const val CHANNEL = "io.github.georgexie2333.usque/warpscout"
        private const val MAX_EVENT_CHARS = 192 * 1024
        private const val MAX_FULL_REPORT_BYTES = 4 * 1024 * 1024
        private const val REPORT_PART_BYTES = 96 * 1024

        // gomobile has a process-global engine. A recreated Activity cannot
        // start a second operation while its predecessor is shutting down.
        private val occupied = AtomicBoolean(false)
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val cancelRequested = AtomicBoolean(false)
    private var channel: MethodChannel? = null
    private var fullScan = false
    private var found = 0

    @Volatile
    private var largeReport: ByteArray? = null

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
                        "available" -> {
                            result.success(available())
                        }

                        "status" -> {
                            if (ownsScan && (!canStart() || vpnActive())) cancel()
                            // Wait for gomobile to release the scan before allowing a retry.
                            val current = status
                            if (ownsScan && current["state"] != "running") {
                                result.success(mapOf("state" to "running"))
                            } else {
                                result.success(current)
                            }
                        }

                        "reportPart" -> {
                            val data = largeReport
                            val index = call.argument<Int>("index") ?: -1
                            if (data == null || status["state"] != "completed" ||
                                index !in 0..data.lastIndex / REPORT_PART_BYTES
                            ) {
                                result.error("INVALID_ARGUMENT", "Invalid report part.", null)
                            } else {
                                val start = index * REPORT_PART_BYTES
                                result.success(data.copyOfRange(start, minOf(data.size, start + REPORT_PART_BYTES)))
                            }
                        }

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
                            } else if (!canStart() || vpnActive()) {
                                result.error("WARPSCOUT_VPN_ACTIVE", "Disconnect VPN before scanning.", null)
                            } else if (!available() || closed) {
                                result.error("WARPSCOUT_UNAVAILABLE", "Scanner is not linked.", null)
                            } else if (!occupied.compareAndSet(false, true)) {
                                result.error("WARPSCOUT_BUSY", "A scan is already running.", null)
                            } else {
                                val ipv6 = call.argument<Boolean>("ipv6") == true
                                val telegram = call.argument<Boolean>("checkTelegram") == true
                                val durability = call.argument<Boolean>("durability") == true
                                val profileSni = call.argument<Boolean>("profileSni") != false
                                val timeout = if (call.argument<Int>("timeoutSec") == 5) 5 else 2
                                fullScan = protocol == "masque-h2" && call.argument<Boolean>("full") == true
                                found = 0
                                largeReport = null
                                cancelRequested.set(false)
                                ownsScan = true
                                status = mapOf("state" to "running", "completed" to 0, "total" to 0)
                                executor.execute {
                                    scan(
                                        profile,
                                        protocol,
                                        ipv6,
                                        telegram,
                                        durability,
                                        profileSni,
                                        timeout,
                                    )
                                }
                                result.success(null)
                            }
                        }

                        else -> {
                            result.notImplemented()
                        }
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
        durability: Boolean,
        profileSni: Boolean,
        timeout: Int,
    ) {
        var document: ByteArray? = null
        var failureCode = "WARPSCOUT_PROFILE"
        try {
            if (cancelRequested.get()) return
            require(!vpnActive())
            val identity = exportIdentity(profile)
            document = identity.document
            val config = JSONObject(document.toString(Charsets.UTF_8))
            document.fill(0)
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
                warpScoutOptions(
                    protocol,
                    ipv6,
                    telegram,
                    durability,
                    if (profileSni) identity.sni else "",
                    timeout,
                    fullScan,
                )
            val request =
                JSONObject()
                    .put("schemaVersion", 1)
                    .put("operation", "scan")
                    .put("accountJson", account.toString())
                    .put("payload", options)
            failureCode = "WARPSCOUT_SCAN_FAILED"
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
            // Start emits a structured error before throwing through reflection.
            if (status["state"] != "error") {
                status = mapOf("state" to "error", "code" to failureCode)
            }
        } catch (_: LinkageError) {
            status = mapOf("state" to "error", "code" to "WARPSCOUT_UNAVAILABLE")
        } finally {
            document?.fill(0)
            if (cancelRequested.get()) status = mapOf("state" to "cancelled")
            occupied.set(false)
            ownsScan = false
        }
    }

    private fun onEvent(raw: String) {
        if (cancelRequested.get()) return
        if (raw.length > MAX_EVENT_CHARS && (!fullScan || raw.length > MAX_FULL_REPORT_BYTES)) {
            status = mapOf("state" to "error", "code" to "WARPSCOUT_REPORT_SIZE")
            return
        }
        val event = JSONObject(raw)
        if (event.optInt("schemaVersion") != 1) return
        // mobileapi omits operation on error events. This listener belongs to one scan.
        if (event.optString("type") == "error" && event.optString("operation") in setOf("", "scan")) {
            status =
                mapOf(
                    "state" to "error",
                    "code" to warpScoutFailure(event.optJSONObject("error")),
                    "completed" to (status["completed"] ?: 0),
                    "total" to (status["total"] ?: 0),
                )
            return
        }
        if (event.optString("operation") != "scan") return
        if (event.optString("type") == "completed") {
            val bytes = raw.toByteArray(Charsets.UTF_8)
            status =
                when {
                    bytes.size <= MAX_EVENT_CHARS -> {
                        mapOf("state" to "completed", "event" to raw)
                    }

                    fullScan && bytes.size <= MAX_FULL_REPORT_BYTES -> {
                        // A full H2 report may be larger than one method-channel message.
                        largeReport = bytes
                        mapOf("state" to "completed", "parts" to 1 + bytes.lastIndex / REPORT_PART_BYTES)
                    }

                    else -> {
                        mapOf("state" to "error", "code" to "WARPSCOUT_REPORT_SIZE")
                    }
                }
        } else {
            if (event.optString("type") == "endpoint") {
                val row = event.optJSONObject("endpoint")
                if (row?.optBoolean("working") == true && row.optBoolean("durable")) found++
            }
            status =
                mapOf(
                    "state" to "running",
                    "found" to found,
                    "completed" to event.optInt("completed").coerceAtLeast(0),
                    "total" to event.optInt("total").coerceAtLeast(0),
                )
        }
    }

    private fun cancelNative() {
        val _ = runCatching { Class.forName("mobileapi.Mobileapi").getMethod("cancel").invoke(null) }
    }

    fun cancel() {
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

// Match WarpScout Android's Standard, Durable and Full presets. Port zero selects
// the engine's built-in MASQUE endpoints. Zero pings still verifies the tunnel.
internal fun warpScoutOptions(
    protocol: String,
    ipv6: Boolean,
    telegram: Boolean,
    durability: Boolean,
    sni: String,
    timeout: Int,
    full: Boolean = false,
): JSONObject =
    JSONObject()
        .put("protocol", protocol)
        .put("ipv6", ipv6)
        .put("checkTelegram", telegram)
        .put("port", 0)
        .put("timeoutSec", timeout)
        .put("masqueSni", sni)
        .put("jobs", 10)
        .put("full", full)
        .put("samplePerSubnet", if (full) 0 else 5)
        .put("tunnelPingCount", if (durability || full) 10 else 0)
        .put("bestBy", "ping")
        .put("masqueAttempts", 3)
        .put("mtu", 0)

// Only known categories can reach Flutter. Never forward messages or raw errors.
internal fun warpScoutFailure(error: JSONObject?): String =
    when (error?.optString("reason")) {
        "no_ipv4" -> {
            "WARPSCOUT_NO_IPV4"
        }

        "no_ipv6" -> {
            "WARPSCOUT_NO_IPV6"
        }

        "masque_keys" -> {
            "WARPSCOUT_PROFILE"
        }

        "masque_connect" -> {
            "WARPSCOUT_CONNECT"
        }

        "masque_rejected" -> {
            "WARPSCOUT_REJECTED"
        }

        "masque_pin" -> {
            "WARPSCOUT_PIN"
        }

        "masque_dns" -> {
            "WARPSCOUT_DNS"
        }

        "masque_https" -> {
            "WARPSCOUT_HTTPS"
        }

        "masque_no_data" -> {
            "WARPSCOUT_EMPTY"
        }

        else -> {
            when (error?.optString("code")) {
                "no_endpoints" -> "WARPSCOUT_EMPTY"
                "account_required", "invalid_account", "masque_account_missing" -> "WARPSCOUT_PROFILE"
                "scan_setup_failed" -> "WARPSCOUT_SETUP"
                else -> "WARPSCOUT_SCAN_FAILED"
            }
        }
    }
