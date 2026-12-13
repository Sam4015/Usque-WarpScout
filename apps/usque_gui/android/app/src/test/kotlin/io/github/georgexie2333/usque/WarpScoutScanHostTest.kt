package io.github.georgexie2333.usque

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class WarpScoutScanHostTest {
    @Test
    fun standardUsesEnginePortsAndDurabilityIsOptIn() {
        for (protocol in listOf("masque", "masque-h2")) {
            for (durability in listOf(false, true)) {
                val options = warpScoutOptions(protocol, true, false, durability, "", 2)
                assertEquals(protocol, options.getString("protocol"))
                assertEquals(0, options.getInt("port"))
                assertEquals(3, options.getInt("masqueAttempts"))
                assertEquals(if (durability) 10 else 0, options.getInt("tunnelPingCount"))
                assertEquals(true, options.getBoolean("ipv6"))
                assertEquals(false, options.getBoolean("checkTelegram"))
            }
        }
    }

    @Test
    fun fullPresetUsesTheEnginesOwnPoolsAndDurabilityChecks() {
        val options = warpScoutOptions("masque-h2", true, false, false, "", 2, full = true)
        assertEquals(true, options.getBoolean("full"))
        assertEquals(0, options.getInt("samplePerSubnet"))
        assertEquals(10, options.getInt("tunnelPingCount"))
        assertEquals(false, options.has("customTarget"))
    }

    @Test
    fun usesTheSelectedProfilesServerNameAndTimeout() {
        val options = warpScoutOptions("masque-h2", false, false, true, "profile.example", 5)
        assertEquals("profile.example", options.getString("masqueSni"))
        assertEquals(5, options.getInt("timeoutSec"))
        assertEquals(10, options.getInt("tunnelPingCount"))
    }

    @Test
    fun specificConnectionFailureTakesPrecedenceOverNoEndpoints() {
        for (stage in listOf("connect", "rejected", "pin", "dns", "https")) {
            val error = JSONObject().put("code", "no_endpoints").put("reason", "masque_$stage")
            assertEquals("WARPSCOUT_" + stage.uppercase(), warpScoutFailure(error))
        }
    }

    @Test
    fun networkAndIdentityFailuresAreNotEmptyReports() {
        assertEquals("WARPSCOUT_NO_IPV6", warpScoutFailure(JSONObject().put("reason", "no_ipv6")))
        assertEquals("WARPSCOUT_PROFILE", warpScoutFailure(JSONObject().put("reason", "masque_keys")))
        assertEquals("WARPSCOUT_EMPTY", warpScoutFailure(JSONObject().put("code", "no_endpoints")))
        val unknown = JSONObject().put("reason", "private detail").put("message", "private detail")
        assertEquals("WARPSCOUT_SCAN_FAILED", warpScoutFailure(unknown))
    }
}
