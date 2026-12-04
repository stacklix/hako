package me.stackli.doppel.agent

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AgentProtocolTest {
    @Test fun aggregateNeverReadsHistoryOrRunsActions() {
        val calls = mutableListOf<String>()
        val data = AgentProtocol.aggregate {
            calls.add(it)
            if (it == "query.telephony.sims") throw AgentError("permission_denied", "未授权")
            JSONObject().put("platform", "android")
        }.getJSONObject("data")
        assertEquals(listOf("query.device.status", AgentStorage.COMMAND, AgentBattery.COMMAND, AgentWifi.COMMAND, AgentScreen.COMMAND, "query.network.lan", "query.telephony.sims"), calls)
        assertEquals("android", data.getJSONObject("query.device.status").getJSONObject("result").getString("platform"))
        assertEquals("permission_denied", data.getJSONObject("query.telephony.sims").getJSONObject("error").getString("code"))
        assertFalse(data.has("query.sms.messages"))
        assertFalse(data.has("query.telephony.calls"))
        assertFalse(data.has("query.device.operation"))
    }

    @Test fun challengeBindsServerAccountKeyAndNonce() {
        val payload = "hako-agent-auth/v4\nhttps://example.com\nowner\nkey\nnonce".toByteArray()
        AgentProtocol.checkChallenge(payload, "https://example.com", "owner", "key")
        assertThrows(AgentError::class.java) { AgentProtocol.checkChallenge(payload, "https://other.com", "owner", "key") }
        assertThrows(AgentError::class.java) { AgentProtocol.checkChallenge(payload, "https://example.com", "other", "key") }
        assertThrows(AgentError::class.java) { AgentProtocol.checkChallenge(payload, "https://example.com", "owner", "other") }
        assertThrows(AgentError::class.java) { AgentProtocol.checkChallenge(payload.copyOf(payload.size - 5), "https://example.com", "owner", "key") }
    }

    @Test fun originRejectsCredentialsPathsAndCleartext() {
        assertEquals("https://example.com", AgentProtocol.origin("https://example.com:443/"))
        for (value in listOf("http://example.com", "https://user:pass@example.com", "https://example.com/api", "https://example.com?token=x")) {
            assertThrows(AgentError::class.java) { AgentProtocol.origin(value) }
        }
    }

    @Test fun paginationAndEnvelopeAreStrict() {
        assertEquals(20, AgentProtocol.limit(JSONObject()))
        assertEquals(42L, AgentProtocol.cursor(JSONObject().put("cursor", "42")))
        for (limit in listOf(0, 51, 1.5, "20")) {
            assertThrows(AgentError::class.java) { AgentProtocol.limit(JSONObject().put("limit", limit)) }
        }
        assertThrows(AgentError::class.java) { AgentProtocol.cursor(JSONObject().put("cursor", "0 OR 1=1")) }
        val valid = JSONObject("""{"type":"request","id":"r","method":"query.all","version":1,"params":{}}""")
        assertEquals("query.all", AgentProtocol.request(valid).first)
        assertThrows(AgentError::class.java) { AgentProtocol.request(JSONObject(valid.toString()).put("version", "1")) }
        assertThrows(AgentError::class.java) { AgentProtocol.request(JSONObject(valid.toString()).put("params", org.json.JSONArray())) }
        assertThrows(AgentError::class.java) { AgentProtocol.request(JSONObject(valid.toString()).put("unexpected", true)) }
    }

    @Test fun serverDeclaresAndroidFloorIndependentlyOfOtherClients() {
        val metadata = JSONObject("""{"serverVersion":"0.11.0","minimumAndroidVersion":"1.1.2","minimumAgentVersion":"99.0.0","minimumIosVersion":"99.0.0"}""")
        for (version in listOf("1.1.2", "1.1.10", "1.2.0", "2.0.0")) {
            assertNull(AgentProtocol.compatibilityWarning(metadata, version))
        }
        for (version in listOf("0.99.99", "1.0.99", "1.1.1", "1.1", "1.1.2-beta", "1.-1.2", "1.01.2", "1.1.2147483648"))
            assertNotNull(AgentProtocol.compatibilityWarning(metadata, version))
        for (version in listOf("0.1.0", "0.12.0", "2.0.0")) {
            metadata.put("serverVersion", version)
            assertNull(AgentProtocol.compatibilityWarning(metadata, "1.1.2"))
        }
        for (version in listOf("", "1.2", "1.2.3.4", "1.01.0", "1.0.2147483648", "1.1.0-beta")) {
            assertNotNull(AgentProtocol.compatibilityWarning(JSONObject(metadata.toString()).put("minimumAndroidVersion", version), "1.1.2"))
            assertNotNull(AgentProtocol.compatibilityWarning(JSONObject(metadata.toString()).put("serverVersion", version), "1.1.2"))
        }
        metadata.remove("minimumAndroidVersion")
        assertNotNull(AgentProtocol.compatibilityWarning(metadata, "1.1.2"))
    }
}
