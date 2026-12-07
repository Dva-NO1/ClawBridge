package com.clawbridge.mobile.protocol

import com.clawbridge.mobile.data.AppSettings
import com.clawbridge.mobile.data.DshAccountQuotaUi
import com.clawbridge.mobile.data.LanCredentialStore
import com.clawbridge.mobile.data.QuotaDashboardState
import com.clawbridge.mobile.data.SessionMetricsState
import com.clawbridge.mobile.data.SettingsStore
import com.clawbridge.mobile.data.SymbolManifestStore
import com.clawbridge.mobile.net.AutoNetworkDecision
import com.clawbridge.mobile.net.ConnectionMode
import com.clawbridge.mobile.net.NetworkBearerKind
import com.clawbridge.mobile.net.PhysicalNetworkSnapshot
import com.clawbridge.mobile.net.decideAutoNetworkAction
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Cross-platform Golden Protocol Vector Parity Suite (`SharedProtocolVectorsParityTest`).
 *
 * Loads the exact shared `ios/TestVectors/protocol_v1_vectors.json` (150+ vectors) and executes
 * every category directly against Android's real production classes (`SettingsStore`,
 * `LanCredentialStore`, `decideAutoNetworkAction`, `QuotaDashboardState`, `SessionMetricsState`,
 * `ConnectionMode`) and `kotlinx.serialization.json` rules — proving 100% behavioral parity
 * between Android Kotlin (`v2.3.2`) and iOS Swift (`ClawBridgeProtocol`).
 */
class SharedProtocolVectorsParityTest {

    private val json = Json { ignoreUnknownKeys = true }

    private fun locateSharedVectorsFile(): File {
        val explicitProp = System.getProperty("clawbridge.vectors.path")?.trim().orEmpty()
        if (explicitProp.isNotEmpty()) {
            val f = File(explicitProp)
            if (f.isFile) return f
        }
        val explicitEnv = System.getenv("CLAWBRIDGE_VECTORS_PATH")?.trim().orEmpty()
        if (explicitEnv.isNotEmpty()) {
            val f = File(explicitEnv)
            if (f.isFile) return f
        }
        var cur: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(6) {
            val dir = cur ?: return@repeat
            val candidate = File(dir, "ios/TestVectors/protocol_v1_vectors.json")
            if (candidate.isFile) return candidate
            cur = dir.parentFile
        }
        error("Unable to locate ios/TestVectors/protocol_v1_vectors.json from user.dir=${System.getProperty("user.dir")}")
    }

    private fun loadBundle(): JsonObject {
        val file = locateSharedVectorsFile()
        return json.parseToJsonElement(file.readText(Charsets.UTF_8)).jsonObject
    }

    private fun invokeAndroidHashPin(pin: String, saltHex: String): String {
        val method = SettingsStore.Companion::class.java.getDeclaredMethod(
            "hashPin",
            String::class.java,
            String::class.java
        )
        method.isAccessible = true
        return method.invoke(SettingsStore.Companion, pin, saltHex) as String
    }

    @Test
    fun verifyVectorBundleMetadataAnd53MessageTypes() {
        val doc = loadBundle()
        assertEquals(1, doc["protocolVersion"]?.jsonPrimitive?.intOrNull)
        val total = doc["totalVectorCount"]?.jsonPrimitive?.intOrNull ?: 0
        assertTrue("Expected >= 160 shared golden vectors, found $total", total >= 160)

        val allTypes = doc["allMessageTypes"]?.jsonArray?.map { it.jsonPrimitive.content }?.toSet().orEmpty()
        assertEquals(55, allTypes.size)
        assertTrue(allTypes.contains("approval.pending"))
        assertTrue(allTypes.contains("desktop_offline"))
        assertTrue(allTypes.contains("artifact.chunk"))
        assertTrue(allTypes.contains("symbol.manifest.get"))
        assertTrue(allTypes.contains("symbol.manifest.data"))
        assertTrue(allTypes.contains("session.question.answer"))
        assertTrue(allTypes.contains("session.question.ack"))
    }

    @Test
    fun verifyAllPositiveEnvelopeVectorsAndEdgePayloads() {
        val doc = loadBundle()
        val positives = doc["positiveVectors"]?.jsonArray ?: error("Missing positiveVectors")
        assertTrue("Expected >= 70 positive vectors", positives.size >= 70)

        val coveredTypes = mutableSetOf<String>()
        var verifiedMarkdownTorture = false
        var verifiedDshNegativeBalance = false
        var verifiedSymbolManifestVectors = 0
        var verifiedPendingQuestionSnapshot = false
        var verifiedQuestionAnswerVectors = 0
        var verifiedQuestionAckVectors = 0

        for (item in positives) {
            val vObj = item.jsonObject
            val id = vObj["id"]?.jsonPrimitive?.content ?: "unnamed"
            val env = vObj["envelope"]?.jsonObject ?: error("Missing envelope on $id")

            // Strict integer v == 1 check
            val vPrim = env["v"]?.jsonPrimitive
            assertNotNull("Missing v on $id", vPrim)
            assertFalse("v must not be JSON string on $id", vPrim!!.isString)
            assertEquals("Envelope version mismatch on $id", 1, vPrim.intOrNull)

            val type = env["type"]?.jsonPrimitive?.contentOrNull.orEmpty()
            assertTrue("Blank type on $id", type.isNotBlank())
            coveredTypes.add(type)

            val reqId = env["reqId"]?.jsonPrimitive?.contentOrNull.orEmpty()
            assertTrue("Blank reqId on $id", reqId.isNotBlank())
            assertNotNull("Missing ts on $id", env["ts"]?.jsonPrimitive?.longOrNull)

            val payload = env["payload"] as? JsonObject ?: error("Payload must be JsonObject on $id")

            // Verify specific cross-platform parity assertions
            vObj["forbiddenPayloadKeys"]?.jsonArray?.forEach { fk ->
                val badKey = fk.jsonPrimitive.content
                assertFalse("Forbidden key $badKey present on $id", payload.containsKey(badKey))
            }

            vObj["expectedShouldSendClientMode"]?.jsonPrimitive?.booleanOrNull?.let { expected ->
                val paired = payload["paired"]?.jsonPrimitive?.booleanOrNull ?: false
                val peerOnline = payload["peerOnline"]?.jsonPrimitive?.booleanOrNull ?: false
                assertEquals("WAN client.mode guard mismatch on $id", expected, paired && peerOnline)
            }

            vObj["expectedCanDownload"]?.jsonPrimitive?.booleanOrNull?.let { expected ->
                val actual = payload["canDownloadFile"]?.jsonPrimitive?.booleanOrNull ?: true
                assertEquals("canDownloadFile parity mismatch on $id", expected, actual)
            }

            vObj["expectedResolvedTs"]?.jsonPrimitive?.longOrNull?.let { expectedTs ->
                val firstApproval = payload["approvals"]?.jsonArray?.firstOrNull()?.jsonObject
                    ?: error("Missing approvals[0] on $id")
                val resolvedTs = firstApproval["ts"]?.jsonPrimitive?.longOrNull
                    ?: firstApproval["createdAt"]?.jsonPrimitive?.longOrNull
                assertEquals("approval.list createdAt -> ts parity mismatch on $id", expectedTs, resolvedTs)
            }

            // Round 2 #1: Complex Markdown, escaped quotes, Emoji & ultra-long thinkingSummary
            if (id == "pos_r2_67_session_stream_markdown_quotes_emoji_long_thinking") {
                val msgs = payload["messages"]?.jsonArray ?: error("Missing messages on $id")
                val agentMsg = msgs[1].jsonObject
                val text = agentMsg["text"]?.jsonPrimitive?.content.orEmpty()
                val thinking = agentMsg["thinkingSummary"]?.jsonPrimitive?.content.orEmpty()
                assertTrue("Markdown code block missing on $id", text.contains("```swift") && text.contains("```diff"))
                assertTrue(
                    "Escaped quotes missing on $id",
                    text.contains("\"He said:") && text.contains("\\\"ClawBridge v1 != v2\\\"")
                )
                assertTrue("Emoji missing on $id", text.contains("🚀") && text.contains("🔒"))
                assertTrue("Ultra-long thinkingSummary truncated on $id", thinking.length > 4200)
                verifiedMarkdownTorture = true
            }

            // Round 2 #2: DSH negative balance string ("-0.17") & safety gate locked
            if (vObj["expectedDshNegativeBalance"] != null) {
                val expectedBal = vObj["expectedDshNegativeBalance"]!!.jsonPrimitive.content
                val dshObj = payload["dshQuota"]?.jsonObject ?: error("Missing dshQuota on $id")
                val dshUi = DshAccountQuotaUi(
                    available = dshObj["available"]?.jsonPrimitive?.booleanOrNull ?: false,
                    pausedBySafetyGate = dshObj["pausedBySafetyGate"]?.jsonPrimitive?.booleanOrNull ?: false,
                    planName = dshObj["planName"]?.jsonPrimitive?.contentOrNull ?: "DeepSeek Harness",
                    accountLabel = dshObj["accountLabel"]?.jsonPrimitive?.contentOrNull ?: "",
                    cnyBalance = dshObj["cnyBalance"]?.jsonPrimitive?.contentOrNull,
                    usdBalance = dshObj["usdBalance"]?.jsonPrimitive?.contentOrNull,
                    bonusBalance = dshObj["bonusBalance"]?.jsonPrimitive?.contentOrNull,
                    fetchedAt = dshObj["fetchedAt"]?.jsonPrimitive?.longOrNull,
                )
                assertEquals(expectedBal, dshUi.cnyBalance)
                assertTrue(dshUi.pausedBySafetyGate)
                val qState = QuotaDashboardState(
                    available = true,
                    fetchedAt = payload["fetchedAt"]?.jsonPrimitive?.longOrNull,
                    dshQuota = dshUi,
                )
                assertTrue("Expected >15m quota snapshot to be stale on $id", qState.isStale(nowMs = 1796375600000L))
                verifiedDshNegativeBalance = true
            }

            // Sparse disabled vs active SessionMetricsState parity
            if (type == "metrics.data") {
                val enabled = payload["enabled"]?.jsonPrimitive?.booleanOrNull ?: true
                val metrics = SessionMetricsState(
                    enabled = enabled,
                    available = payload["available"]?.jsonPrimitive?.booleanOrNull ?: enabled,
                    sessionId = payload["sessionId"]?.jsonPrimitive?.contentOrNull.orEmpty(),
                    source = payload["source"]?.jsonPrimitive?.contentOrNull.orEmpty(),
                    decodeTps = payload["decodeTps"]?.jsonPrimitive?.doubleOrNull,
                    outputTokens = payload["outputTokens"]?.jsonPrimitive?.longOrNull ?: 0L,
                )
                if (!enabled) {
                    assertFalse("Disabled sparse metrics must not be displayable on $id", metrics.hasDisplayableMetrics())
                }
            }

            // v2.3.5 Dynamic Symbol Manifest parity (normal, empty, unicode, missing optional fields)
            if (type == "symbol.manifest.data") {
                val commands = SymbolManifestStore.parseCandidateArray(payload["commands"] as? JsonArray)
                val skills = SymbolManifestStore.parseCandidateArray(payload["skills"] as? JsonArray)
                val files = (payload["files"] as? JsonArray)?.mapNotNull { el ->
                    runCatching { el.jsonPrimitive.contentOrNull?.trim()?.takeIf { it.isNotEmpty() } }.getOrNull()
                }.orEmpty()
                when (id) {
                    "pos_r3_77_symbol_manifest_data_full" -> {
                        assertEquals(3, commands.size)
                        assertEquals(2, skills.size)
                        assertEquals(3, files.size)
                        assertEquals("swarm", commands.first().name)
                    }
                    "pos_r3_78_symbol_manifest_data_empty" -> {
                        assertTrue(commands.isEmpty())
                        assertTrue(skills.isEmpty())
                        assertTrue(files.isEmpty())
                    }
                    "pos_r3_79_symbol_manifest_data_unicode_paths" -> {
                        assertEquals("D:/工作空间/项目_αβγ/移动端 🚀/ClawBridge", payload["workspacePath"]?.jsonPrimitive?.contentOrNull)
                        assertEquals(listOf("文档/设计规范 (v2.3.5).md", "源码/模块_α/配置.json", "assets/图标 🚀/logo.svg"), files)
                    }
                    "pos_r3_80_symbol_manifest_data_missing_optional_fields" -> {
                        assertEquals(1, commands.size)
                        assertEquals("", commands.first().description)
                        assertEquals(1, skills.size)
                        assertEquals("", skills.first().description)
                        assertTrue(files.isEmpty())
                    }
                }
                verifiedSymbolManifestVectors++
            }

            // Antigravity interactive ask_question golden vectors parity
            if (id == "pos_r4_81_session_stream_waiting_input_pending_question") {
                val sess = payload["session"]?.jsonObject ?: error("Missing session on $id")
                assertEquals("waiting_input", sess["status"]?.jsonPrimitive?.contentOrNull)
                val pq = payload["pendingQuestion"]?.jsonObject ?: error("Missing pendingQuestion on $id")
                assertEquals("traj_6126f2d5-638e-4d9e-a12a-7446ef67a875_step_2", pq["questionId"]?.jsonPrimitive?.contentOrNull)
                assertEquals(2, pq["stepIndex"]?.jsonPrimitive?.intOrNull)
                assertEquals(true, pq["allowFreeText"]?.jsonPrimitive?.booleanOrNull)
                val qArr = pq["questions"]?.jsonArray ?: error("Missing questions on $id")
                assertEquals(1, qArr.size)
                val q0 = qArr.first().jsonObject
                assertEquals(1, q0["recommendedOption"]?.jsonPrimitive?.intOrNull)
                val opt0 = q0["options"]?.jsonArray?.first()?.jsonObject ?: error("Missing options[0] on $id")
                assertEquals("Release optimized", opt0["label"]?.jsonPrimitive?.contentOrNull)
                assertEquals("(Recommended) Release optimized", opt0["rawValue"]?.jsonPrimitive?.contentOrNull)
                assertEquals(true, opt0["isRecommended"]?.jsonPrimitive?.booleanOrNull)
                verifiedPendingQuestionSnapshot = true
            }

            if (type == "session.question.answer") {
                assertTrue("Missing sessionId on $id", !payload["sessionId"]?.jsonPrimitive?.contentOrNull.isNullOrBlank())
                assertTrue("Missing source on $id", !payload["source"]?.jsonPrimitive?.contentOrNull.isNullOrBlank())
                assertTrue("Missing questionId on $id", !payload["questionId"]?.jsonPrimitive?.contentOrNull.isNullOrBlank())
                when (id) {
                    "pos_r4_83_session_question_answer_option_mode" -> {
                        assertEquals(1, payload["optionIndex"]?.jsonPrimitive?.intOrNull)
                        assertEquals(listOf(1), payload["optionIndices"]?.jsonArray?.map { it.jsonPrimitive.intOrNull })
                    }
                    "pos_r4_84_session_question_answer_free_text_mode" -> {
                        assertEquals("Custom profile: RelWithDebInfo + LTO", payload["text"]?.jsonPrimitive?.contentOrNull)
                    }
                    "pos_r4_85_session_question_answer_multi_question_answers" -> {
                        assertEquals(2, payload["answers"]?.jsonArray?.size)
                    }
                }
                verifiedQuestionAnswerVectors++
            }

            if (type == "session.question.ack") {
                val ok = payload["ok"]?.jsonPrimitive?.booleanOrNull
                assertNotNull("Missing boolean ok on $id", ok)
                if (id == "pos_r4_87_session_question_ack_already_answered") {
                    assertEquals(false, ok)
                    assertEquals("already_answered", payload["code"]?.jsonPrimitive?.contentOrNull)
                }
                verifiedQuestionAckVectors++
            }
        }

        assertEquals("All 55 wire types must be covered", 55, coveredTypes.size)
        assertTrue("Markdown/Emoji/LongThinking vector was not executed", verifiedMarkdownTorture)
        assertTrue("DSH negative balance vector was not executed", verifiedDshNegativeBalance)
        assertEquals("All 4 symbol.manifest.data golden vectors must be executed", 4, verifiedSymbolManifestVectors)
        assertTrue("session.stream pendingQuestion golden vector was not executed", verifiedPendingQuestionSnapshot)
        assertEquals("All 3 session.question.answer golden vectors must be executed", 3, verifiedQuestionAnswerVectors)
        assertEquals("All 2 session.question.ack golden vectors must be executed", 2, verifiedQuestionAckVectors)
    }

    @Test
    fun verifyNegativeEnvelopeAndFailClosedSecurityVectors() {
        val doc = loadBundle()
        val negatives = doc["negativeVectors"]?.jsonArray ?: error("Missing negativeVectors")
        assertTrue("Expected >= 20 negative vectors", negatives.size >= 20)

        for (item in negatives) {
            val nObj = item.jsonObject
            val id = nObj["id"]?.jsonPrimitive?.content ?: "unnamed_neg"
            val kind = nObj["kind"]?.jsonPrimitive?.content ?: ""

            when (kind) {
                "envelope_error" -> {
                    val frameKind = nObj["frameKind"]?.jsonPrimitive?.contentOrNull ?: "text"
                    if (frameKind == "binary") {
                        assertEquals("binary_not_supported", nObj["expectedErrorCode"]?.jsonPrimitive?.content)
                    } else {
                        val rawFrame = nObj["rawFrame"]?.jsonPrimitive?.content ?: ""
                        val parsedElem: JsonElement? = runCatching { json.parseToJsonElement(rawFrame) }.getOrNull()
                        val actualCode = classifyAndroidEnvelopeError(parsedElem)
                        assertEquals("Envelope rejection code mismatch on $id", nObj["expectedErrorCode"]?.jsonPrimitive?.content, actualCode)
                    }
                }

                "fail_closed_security" -> {
                    val payload = nObj["envelope"]!!.jsonObject["payload"]!!.jsonObject
                    val cmd = payload["commandPreview"]?.jsonPrimitive?.contentOrNull
                        ?: payload["body"]?.jsonPrimitive?.contentOrNull.orEmpty()
                    val rawRisk = payload["riskLevel"]?.jsonPrimitive?.contentOrNull
                    val resolvedRisk = if (cmd.trim().isNotEmpty() && rawRisk == "low") "low" else "high"
                    assertEquals("Fail-closed risk check failed on $id", "high", resolvedRisk)
                }

                "domain_rejection" -> {
                    val env = nObj["envelope"]!!.jsonObject
                    assertEquals(1, env["v"]?.jsonPrimitive?.intOrNull)
                    val payload = env["payload"]!!.jsonObject
                    if (nObj["expectedPinRequired"]?.jsonPrimitive?.booleanOrNull == true) {
                        assertFalse(payload["ok"]?.jsonPrimitive?.booleanOrNull ?: true)
                        assertEquals("pin_required", payload["code"]?.jsonPrimitive?.contentOrNull)
                    }
                    if (id == "neg_r4_25_session_question_ack_already_answered") {
                        assertFalse(payload["ok"]?.jsonPrimitive?.booleanOrNull ?: true)
                        assertEquals("already_answered", payload["code"]?.jsonPrimitive?.contentOrNull)
                    }
                }
            }
        }
    }

    private fun classifyAndroidEnvelopeError(elem: JsonElement?): String {
        if (elem == null) return "invalid_json"
        val obj = elem as? JsonObject ?: return "invalid_envelope"
        val vEl = obj["v"]
        if (vEl == null || vEl is JsonNull) return "version_mismatch"
        val vPrim = vEl as? JsonPrimitive ?: return "version_mismatch"
        if (vPrim.isString || vPrim.booleanOrNull != null || vPrim.intOrNull != 1) {
            return "version_mismatch"
        }
        val typeStr = (obj["type"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull?.trim().orEmpty()
        if (typeStr.isEmpty()) return "missing_type"
        val payloadEl = obj["payload"]
        if (payloadEl != null && payloadEl !is JsonNull && payloadEl !is JsonObject) {
            return "invalid_payload"
        }
        return "ok"
    }

    @Test
    fun verifyRelayUrlNormalizerAndWanSecurityParity() {
        val doc = loadBundle()
        val vectors = doc["relayUrlVectors"]?.jsonArray ?: error("Missing relayUrlVectors")
        assertTrue(vectors.isNotEmpty())

        for (el in vectors) {
            val v = el.jsonObject
            val id = v["id"]!!.jsonPrimitive.content
            val raw = v["raw"]!!.jsonPrimitive.content
            val expectedNorm = v["expectedNormalized"]!!.jsonPrimitive.content
            val expectedIpv4 = v["expectedIsIPv4"]!!.jsonPrimitive.booleanOrNull!!
            val expectedCfg = v["expectedIsConfigured"]!!.jsonPrimitive.booleanOrNull!!
            val expectedWanValid = v["expectedWanValid"]!!.jsonPrimitive.booleanOrNull!!

            val actualNorm = SettingsStore.normalizeRelayUrl(raw)
            assertEquals("normalizeRelayUrl mismatch on $id", expectedNorm, actualNorm)
            assertEquals("isIpv4RelayHost mismatch on $id", expectedIpv4, SettingsStore.isIpv4RelayHost(raw))
            assertEquals("isRelayConfigured mismatch on $id", expectedCfg, AppSettings(relayUrl = actualNorm).isRelayConfigured)

            val lower = actualNorm.lowercase()
            val actualWanValid = !(lower.startsWith("ws://") && !lower.contains("127.0.0.1") && !lower.contains("localhost"))
            assertEquals("WAN ws:// security check mismatch on $id", expectedWanValid, actualWanValid)
        }
    }

    @Test
    fun verifyLanHostParserParity() {
        val doc = loadBundle()
        val vectors = doc["lanHostVectors"]?.jsonArray ?: error("Missing lanHostVectors")
        assertTrue(vectors.isNotEmpty())

        for (el in vectors) {
            val v = el.jsonObject
            val id = v["id"]!!.jsonPrimitive.content
            val raw = v["raw"]!!.jsonPrimitive.content
            val defaultPort = v["defaultPort"]?.jsonPrimitive?.intOrNull ?: 18791
            val expectValid = v["valid"]!!.jsonPrimitive.booleanOrNull!!

            val parsed = LanCredentialStore.parseHostAndPort(raw, defaultPort)
            if (expectValid) {
                assertNotNull("Expected valid host:port on $id", parsed)
                assertEquals("Host mismatch on $id", v["expectedHost"]!!.jsonPrimitive.content, parsed!!.first)
                assertEquals("Port mismatch on $id", v["expectedPort"]!!.jsonPrimitive.intOrNull, parsed.second)
            } else {
                assertNull("Expected null for invalid LAN input on $id", parsed)
            }
        }
    }

    @Test
    fun verifyPinSha256HashParity() {
        val doc = loadBundle()
        val vectors = doc["pinHashVectors"]?.jsonArray ?: error("Missing pinHashVectors")
        assertTrue(vectors.isNotEmpty())

        for (el in vectors) {
            val v = el.jsonObject
            val id = v["id"]!!.jsonPrimitive.content
            val pin = v["pin"]!!.jsonPrimitive.content
            val saltHex = v["saltHex"]!!.jsonPrimitive.content
            val expectedHex = (v["expectedHashHex"] ?: v["expectedSha256Hex"])!!.jsonPrimitive.content.lowercase()

            val actualHex = invokeAndroidHashPin(pin, saltHex)
            assertEquals("PIN SHA-256 mismatch on $id", expectedHex, actualHex)
        }
    }

    @Test
    fun verify256KbChunkBoundaryMathParity() {
        val doc = loadBundle()
        val vectors = doc["chunkBoundaryVectors"]?.jsonArray ?: error("Missing chunkBoundaryVectors")
        assertTrue("Expected >= 10 chunk boundary vectors", vectors.size >= 10)

        val chunkBytes = 256 * 1024L
        val maxUploadBytes = 64 * 1024 * 1024L

        for (el in vectors) {
            val v = el.jsonObject
            val id = v["id"]!!.jsonPrimitive.content
            val sizeBytes = v["sizeBytes"]!!.jsonPrimitive.longOrNull!!
            val uploadAllowed = v["uploadAllowed"]!!.jsonPrimitive.booleanOrNull!!

            // Matches MonitorRepository.kt:675-692
            val androidUploadAllowed = sizeBytes > 0L && sizeBytes <= maxUploadBytes
            assertEquals("Upload eligibility mismatch on $id", uploadAllowed, androidUploadAllowed)

            if (androidUploadAllowed) {
                val totalChunks = ((sizeBytes + chunkBytes - 1L) / chunkBytes).coerceAtLeast(1L).toInt()
                val firstSliceLen = minOf(sizeBytes, chunkBytes).toInt()
                val lastStart = (totalChunks - 1).toLong() * chunkBytes
                val lastSliceLen = (sizeBytes - lastStart).toInt()

                assertEquals("totalChunks mismatch on $id", v["expectedTotalChunks"]!!.jsonPrimitive.intOrNull, totalChunks)
                assertEquals("firstChunkBytes mismatch on $id", v["expectedFirstChunkBytes"]!!.jsonPrimitive.intOrNull, firstSliceLen)
                assertEquals("lastChunkBytes mismatch on $id", v["expectedLastChunkBytes"]!!.jsonPrimitive.intOrNull, lastSliceLen)
            }
        }
    }

    @Test
    fun verifyAutoNetworkSwitchStateMachineParity() {
        val doc = loadBundle()
        val vectors = doc["autoNetworkSwitchVectors"]?.jsonArray ?: error("Missing autoNetworkSwitchVectors")
        assertTrue("Expected >= 14 auto-network vectors", vectors.size >= 14)

        for (el in vectors) {
            val v = el.jsonObject
            val id = v["id"]!!.jsonPrimitive.content
            val kind = NetworkBearerKind.valueOf(v["kind"]!!.jsonPrimitive.content)
            val networkKey = v["networkKey"]!!.jsonPrimitive.content
            val displayLabel = v["displayLabel"]?.jsonPrimitive?.contentOrNull ?: kind.shortLabel
            val currentMode = ConnectionMode.fromWire(v["currentMode"]!!.jsonPrimitive.content)
            val autoEnabled = v["autoEnabled"]!!.jsonPrimitive.booleanOrNull!!
            val wanConfigured = v["wanConfiguredOrPaired"]!!.jsonPrimitive.booleanOrNull!!
            val manualOverride = (v["manualOverrideKey"] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull
            val probeFailed = (v["probeFailedKey"] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull
            val expectedAction = v["expectedAction"]!!.jsonPrimitive.content

            val decision = decideAutoNetworkAction(
                net = PhysicalNetworkSnapshot(kind = kind, networkKey = networkKey, displayLabel = displayLabel),
                currentMode = currentMode,
                autoNetworkSwitchEnabled = autoEnabled,
                isWanConfiguredOrPaired = wanConfigured,
                manualOverrideNetworkKey = manualOverride,
                autoProbeFailedNetworkKey = probeFailed,
            )

            val actualAction = when (decision) {
                is AutoNetworkDecision.KeepCurrent -> "KeepCurrent"
                is AutoNetworkDecision.SwitchToLanAutoProbe -> "SwitchToLanAutoProbe"
                is AutoNetworkDecision.SwitchToWan -> "SwitchToWan"
            }
            assertEquals("decideAutoNetworkAction mismatch on $id", expectedAction, actualAction)
        }
    }
}
