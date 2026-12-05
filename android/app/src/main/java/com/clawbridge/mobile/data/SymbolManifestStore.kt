package com.clawbridge.mobile.data

import android.content.Context
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.util.concurrent.ConcurrentHashMap

/**
 * Local memory + SharedPreferences persistence for the Desktop Symbol Manifest (`/` Commands, `$` Skills, `@` Files).
 *
 * Resolution precedence:
 *   1. Fresh live manifest received from Bridge (`symbol.manifest.data`)
 *   2. Last persisted local cache (source-scoped commands/skills + workspace/session-scoped files)
 *   3. Built-in default command list (`SymbolManifestState.DEFAULT_FALLBACK_COMMANDS`) when no cache exists yet
 */
class SymbolManifestStore(context: Context) {

    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true }

    private data class CachedCatalogEntry(
        val commands: List<SymbolCandidateItemUi>,
        val skills: List<SymbolCandidateItemUi>,
        val fetchedAt: Long,
    )

    private data class CachedFilesEntry(
        val workspacePath: String,
        val files: List<String>,
        val fetchedAt: Long,
    )

    private val catalogMemCache = ConcurrentHashMap<String, CachedCatalogEntry>()
    private val filesMemCache = ConcurrentHashMap<String, CachedFilesEntry>()

    private fun normalizeSourceKey(source: String): String {
        val clean = source.trim().lowercase()
        return clean.ifBlank { "antigravity" }
    }

    private fun normalizeWorkspaceKey(workspacePath: String, sessionId: String): String {
        val cleanWs = workspacePath.trim().replace('\\', '/').trimEnd('/').lowercase()
        if (cleanWs.isNotBlank()) return "ws:$cleanWs"
        val cleanSid = sessionId.trim()
        return if (cleanSid.isNotBlank()) "sess:$cleanSid" else ""
    }

    fun resolve(sessionId: String, source: String, workspacePath: String): SymbolManifestState {
        val srcKey = normalizeSourceKey(source)
        val catalog = loadCatalogEntry(srcKey) ?: loadCatalogEntry(GLOBAL_LATEST_KEY)
        val wsKey = normalizeWorkspaceKey(workspacePath, sessionId)
        val filesEntry = if (wsKey.isNotBlank()) {
            loadFilesEntry(wsKey) ?: sessionId.trim().takeIf { it.isNotBlank() }?.let { loadFilesEntry("sess:$it") }
        } else {
            null
        }

        if (catalog != null && catalog.commands.isNotEmpty()) {
            return SymbolManifestState(
                sessionId = sessionId,
                source = srcKey,
                workspacePath = filesEntry?.workspacePath?.ifBlank { workspacePath } ?: workspacePath,
                commands = catalog.commands,
                skills = catalog.skills,
                files = filesEntry?.files ?: emptyList(),
                fetchedAt = maxOf(catalog.fetchedAt, filesEntry?.fetchedAt ?: 0L),
                fromCache = true,
                isDefaultFallback = false,
            )
        }

        return SymbolManifestState(
            sessionId = sessionId,
            source = srcKey,
            workspacePath = workspacePath,
            commands = SymbolManifestState.DEFAULT_FALLBACK_COMMANDS,
            skills = emptyList(),
            files = filesEntry?.files ?: emptyList(),
            fetchedAt = filesEntry?.fetchedAt ?: 0L,
            fromCache = filesEntry != null,
            isDefaultFallback = true,
        )
    }

    fun saveFromServer(manifest: SymbolManifestState): SymbolManifestState {
        val srcKey = normalizeSourceKey(manifest.source)
        val effectiveCommands = manifest.commands.ifEmpty { SymbolManifestState.DEFAULT_FALLBACK_COMMANDS }
        val ts = if (manifest.fetchedAt > 0L) manifest.fetchedAt else System.currentTimeMillis()

        val catalogEntry = CachedCatalogEntry(
            commands = effectiveCommands,
            skills = manifest.skills,
            fetchedAt = ts,
        )
        catalogMemCache[srcKey] = catalogEntry
        catalogMemCache[GLOBAL_LATEST_KEY] = catalogEntry

        val serializedCatalog = serializeCatalogEntry(catalogEntry)
        val editor = prefs.edit()
            .putString("$KEY_CATALOG_PREFIX$srcKey", serializedCatalog)
            .putString("$KEY_CATALOG_PREFIX$GLOBAL_LATEST_KEY", serializedCatalog)

        val filesEntry = CachedFilesEntry(
            workspacePath = manifest.workspacePath,
            files = manifest.files,
            fetchedAt = ts,
        )
        val wsKey = normalizeWorkspaceKey(manifest.workspacePath, manifest.sessionId)
        if (wsKey.isNotBlank()) {
            filesMemCache[wsKey] = filesEntry
            editor.putString("$KEY_FILES_PREFIX$wsKey", serializeFilesEntry(filesEntry))
        }
        val sid = manifest.sessionId.trim()
        if (sid.isNotBlank()) {
            val sessKey = "sess:$sid"
            filesMemCache[sessKey] = filesEntry
            editor.putString("$KEY_FILES_PREFIX$sessKey", serializeFilesEntry(filesEntry))
        }
        editor.apply()

        return manifest.copy(
            source = srcKey,
            commands = effectiveCommands,
            fetchedAt = ts,
            fromCache = false,
            isDefaultFallback = false,
        )
    }

    fun clearAllForTesting() {
        catalogMemCache.clear()
        filesMemCache.clear()
        prefs.edit().clear().commit()
    }

    private fun loadCatalogEntry(key: String): CachedCatalogEntry? {
        catalogMemCache[key]?.let { return it }
        val raw = prefs.getString("$KEY_CATALOG_PREFIX$key", null) ?: return null
        val parsed = deserializeCatalogEntry(raw) ?: return null
        catalogMemCache[key] = parsed
        return parsed
    }

    private fun loadFilesEntry(key: String): CachedFilesEntry? {
        filesMemCache[key]?.let { return it }
        val raw = prefs.getString("$KEY_FILES_PREFIX$key", null) ?: return null
        val parsed = deserializeFilesEntry(raw) ?: return null
        filesMemCache[key] = parsed
        return parsed
    }

    private fun serializeCatalogEntry(entry: CachedCatalogEntry): String {
        val obj = buildJsonObject {
            put("fetchedAt", JsonPrimitive(entry.fetchedAt))
            put(
                "commands",
                buildJsonArray {
                    entry.commands.forEach { item ->
                        add(
                            buildJsonObject {
                                put("name", JsonPrimitive(item.name))
                                put("description", JsonPrimitive(item.description))
                            }
                        )
                    }
                }
            )
            put(
                "skills",
                buildJsonArray {
                    entry.skills.forEach { item ->
                        add(
                            buildJsonObject {
                                put("name", JsonPrimitive(item.name))
                                put("description", JsonPrimitive(item.description))
                            }
                        )
                    }
                }
            )
        }
        return obj.toString()
    }

    private fun deserializeCatalogEntry(raw: String): CachedCatalogEntry? {
        return runCatching {
            val obj = json.parseToJsonElement(raw).jsonObject
            val ts = obj["fetchedAt"]?.jsonPrimitive?.longOrNull ?: 0L
            val commands = parseCandidateArray(obj["commands"] as? JsonArray)
            val skills = parseCandidateArray(obj["skills"] as? JsonArray)
            if (commands.isEmpty() && skills.isEmpty()) null
            else CachedCatalogEntry(commands = commands, skills = skills, fetchedAt = ts)
        }.getOrNull()
    }

    private fun serializeFilesEntry(entry: CachedFilesEntry): String {
        val obj = buildJsonObject {
            put("workspacePath", JsonPrimitive(entry.workspacePath))
            put("fetchedAt", JsonPrimitive(entry.fetchedAt))
            put(
                "files",
                buildJsonArray {
                    entry.files.forEach { rel -> add(JsonPrimitive(rel)) }
                }
            )
        }
        return obj.toString()
    }

    private fun deserializeFilesEntry(raw: String): CachedFilesEntry? {
        return runCatching {
            val obj = json.parseToJsonElement(raw).jsonObject
            val ws = obj["workspacePath"]?.jsonPrimitive?.contentOrNull.orEmpty()
            val ts = obj["fetchedAt"]?.jsonPrimitive?.longOrNull ?: 0L
            val files = (obj["files"] as? JsonArray)?.mapNotNull { el ->
                el.jsonPrimitive.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }
            }.orEmpty()
            CachedFilesEntry(workspacePath = ws, files = files, fetchedAt = ts)
        }.getOrNull()
    }

    companion object {
        private const val PREFS_NAME = "clawbridge_symbol_manifest_v1"
        private const val KEY_CATALOG_PREFIX = "catalog_"
        private const val KEY_FILES_PREFIX = "files_"
        private const val GLOBAL_LATEST_KEY = "__latest__"

        internal fun parseCandidateArray(arr: JsonArray?): List<SymbolCandidateItemUi> {
            if (arr == null) return emptyList()
            val seen = HashSet<String>()
            val out = ArrayList<SymbolCandidateItemUi>(arr.size)
            for (el in arr) {
                val item = runCatching {
                    val o: JsonObject = el.jsonObject
                    val rawName = o["name"]?.jsonPrimitive?.contentOrNull
                        ?.trim()
                        ?.removePrefix("/")
                        ?.removePrefix("$")
                        .orEmpty()
                    val desc = o["description"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
                    if (rawName.isNotEmpty() && seen.add(rawName.lowercase())) {
                        SymbolCandidateItemUi(name = rawName, description = desc)
                    } else {
                        null
                    }
                }.getOrNull()
                if (item != null) out.add(item)
            }
            return out
        }
    }
}
