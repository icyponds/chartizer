package io.github.chartizer

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// Settings > Data sources: brokerage accounts as read-only market-data sources (DataSourcesView.swift). The brokers,
// their order and on / off, status, help, Connect / Sign in / Disconnect come from the core (cz_call broker*,
// chartizer-ffi/src/broker_call.rs), which also routes quotes, charts and option chains to them. Interactive Brokers
// is listed as desktop only (its gateway runs on a computer).
//
// Secrets: each broker's credential is encrypted with an AES-256-GCM key that lives in the Android Keystore (it never
// leaves it), and only the ciphertext is kept, in private SharedPreferences. It is decrypted at start and handed to
// the core in memory, and written when a connect or sign-in returns a new one. Never in settings files, the sync
// folder, logs or MCP. Sign-ins open the broker's page in the browser (an ACTION_VIEW intent); no web view.
// The optional FRED API key (FRED's series need it here: FRED's free download doesn't answer this app) is one more
// item, "fred.key", encrypted the same way and handed to the core (cz_call fredSetKey, chartizer-ffi/src/fred_call.rs).
// Debug hook: popup=data-sources (with tab=settings). With demo on, nothing is read from the store.

/** Opens the Data sources dialog (the Settings entry, or the debug hook). */
val dataSourcesOpen = mutableStateOf(false)
/** Bumped when the core's broker list changes, so the dialog redraws. */
private val dataSourcesRevision = mutableIntStateOf(0)

private const val BROKER_STORE_ALIAS = "chartizer.brokers"
private const val BROKER_STORE_PREFS = "chartizer_brokers"
private val BROKER_IDS = listOf("etrade", "tastytrade", "schwab", "tradier", "alpaca", "ibkr")

private fun ChartModel.brokerCall(o: JSONObject): JSONObject =
    call(o.put("localDir", filesDir.absolutePath).put("mobile", true))?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()

/** The Keystore key that encrypts broker credentials (made on first use; it can't be exported). */
private fun brokerStoreKey(): SecretKey {
    val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    (ks.getKey(BROKER_STORE_ALIAS, null) as? SecretKey)?.let { return it }
    val g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
    g.init(
        KeyGenParameterSpec.Builder(BROKER_STORE_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
    )
    return g.generateKey()
}

private fun brokerStoreGet(ctx: Context, id: String): String? = storeGet(ctx, "broker.$id")

private fun brokerStoreSet(ctx: Context, id: String, secret: String) = storeSet(ctx, "broker.$id", secret)

private fun brokerStoreDelete(ctx: Context, id: String) = storeDelete(ctx, "broker.$id")

/** One secure-store item ("broker.<id>", "fred.key"): decrypted with the Keystore key. */
private fun storeGet(ctx: Context, item: String): String? {
    val enc = ctx.getSharedPreferences(BROKER_STORE_PREFS, Context.MODE_PRIVATE).getString(item, null) ?: return null
    return runCatching {
        val b = Base64.decode(enc, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, brokerStoreKey(), GCMParameterSpec(128, b, 0, 12))
        String(c.doFinal(b, 12, b.size - 12), Charsets.UTF_8)
    }.getOrNull()
}

private fun storeSet(ctx: Context, item: String, secret: String) {
    val c = Cipher.getInstance("AES/GCM/NoPadding")
    c.init(Cipher.ENCRYPT_MODE, brokerStoreKey())
    val out = c.iv + c.doFinal(secret.toByteArray(Charsets.UTF_8))
    ctx.getSharedPreferences(BROKER_STORE_PREFS, Context.MODE_PRIVATE).edit().putString(item, Base64.encodeToString(out, Base64.NO_WRAP)).apply()
}

private fun storeDelete(ctx: Context, item: String) {
    ctx.getSharedPreferences(BROKER_STORE_PREFS, Context.MODE_PRIVATE).edit().remove(item).apply()
}

private const val FRED_ITEM = "fred.key"

/** Reset to defaults: the shipped order, every broker off (connections are kept). */
fun ChartModel.resetDataSources() {
    brokerCall(JSONObject().put("fn", "brokerResetOrder"))
    dataSourcesRevision.intValue++
}

/** At start: the order from prefs.json and the stored credentials into the core. */
@Composable
fun DataSourcesEffect(model: ChartModel, demo: Boolean, openNow: Boolean) {
    val ctx = LocalContext.current
    LaunchedEffect(Unit) {
        val creds = JSONObject()
        var fred: String? = null
        if (!demo) withContext(Dispatchers.IO) {
            for (id in BROKER_IDS) brokerStoreGet(ctx, id)?.let { creds.put(id, it) }
            fred = storeGet(ctx, FRED_ITEM)?.takeIf { it.isNotEmpty() }
        }
        model.brokerCall(JSONObject().put("fn", "brokerLoad").put("credentials", creds))
        fred?.let { model.brokerCall(JSONObject().put("fn", "fredSetKey").put("key", it)) }
        dataSourcesRevision.intValue++
        if (openNow) dataSourcesOpen.value = true
    }
    // Drawn here (always composed) rather than in the Settings list, whose rows exist only while scrolled into view.
    if (dataSourcesOpen.value) DataSourcesDialog(model) { dataSourcesOpen.value = false }
}

/** The Settings tab's way in: one row that opens the dialog (drawn by DataSourcesEffect). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DataSourcesEntry(@Suppress("UNUSED_PARAMETER") model: ChartModel) {
    ListItem(
        headlineContent = { Text("Data sources") },
        supportingContent = { Text("Brokerage accounts for real-time quotes, charts and option chains (read-only), and the FRED API key") },
        modifier = Modifier.clickable { dataSourcesOpen.value = true },
    )
}

/** The cache (financials, chart events, SEC filings, market lists): its size and Clear cache. Settings, layouts and
 *  watchlists aren't in it. */
@Composable
fun CacheEntry() {
    fun status() = call(JSONObject().put("fn", "cacheStatus"))?.let { runCatching { JSONObject(it).optString("text") }.getOrNull() } ?: ""
    var text by remember { mutableStateOf(status()) }
    ListItem(
        headlineContent = { Text("Cache") },
        supportingContent = { Text(text) },
        trailingContent = {
            TextButton(onClick = { call(JSONObject().put("fn", "cacheClear")); forgetLogoMisses(); text = status() }) { Text("Clear cache") }
        },
    )
}

/** Damaged copies of the user's files kept aside in the app's folder (chartizer_core::userfile: only the newest per
 *  file, gone after 30 days): a line while any is left, and Remove after a confirmation. "Clear cache" doesn't touch
 *  them. */
@Composable
fun DamagedFilesEntry(model: ChartModel) {
    fun ask(fn: String) = call(JSONObject().put("fn", fn).put("dir", model.filesDir.absolutePath))?.let { runCatching { JSONObject(it).optString("text") }.getOrNull() } ?: ""
    var text by remember { mutableStateOf(ask("swift.userFilesAside")) }
    var confirm by remember { mutableStateOf(false) }
    if (text.isEmpty()) return
    ListItem(
        headlineContent = { Text(text) },
        trailingContent = { TextButton(onClick = { confirm = true }) { Text("Remove…") } },
    )
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text("Remove the damaged files kept aside?") },
            text = { Text("They are copies of files that couldn't be read. This can't be undone.") },
            confirmButton = {
                TextButton(onClick = { confirm = false; text = ask("swift.userFilesAsideRemove") }, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("Remove") }
            },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DataSourcesDialog(model: ChartModel, onDismiss: () -> Unit) {
    val rev = dataSourcesRevision.intValue
    val list = remember(rev) { model.brokerCall(JSONObject().put("fn", "brokerList")) }
    var open by remember { mutableStateOf<String?>(null) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.surface) {
            Column(Modifier.fillMaxSize()) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Data sources", style = MaterialTheme.typography.headlineSmall, modifier = Modifier.weight(1f))
                    TextButton(onClick = { model.resetDataSources() }) { Text("Reset order") }
                    TextButton(onClick = onDismiss) { Text("Done") }
                }
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
                    Text(
                        list.optString("footer"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    )
                    val rows = list.optJSONArray("sources") ?: JSONArray()
                    val usable = (0 until rows.length()).count { rows.getJSONObject(it).optBoolean("available", true) }
                    for (i in 0 until rows.length()) {
                        val r = rows.getJSONObject(i)
                        key(r.optString("id")) {
                            BrokerCard(model, r, list, usable, open == r.optString("id")) { open = if (open == r.optString("id")) null else r.optString("id") }
                        }
                    }
                    FredKeyCard(model)
                }
            }
        }
    }
}

/** FRED: the API key (masked, never shown again once saved), Remove, and FRED's page for a free key. */
@Composable
private fun FredKeyCard(model: ChartModel) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var st by remember { mutableStateOf(model.brokerCall(JSONObject().put("fn", "fredStatus"))) }
    var draft by remember { mutableStateOf("") }
    fun set(key: String) {
        draft = ""
        st = model.brokerCall(JSONObject().put("fn", "fredSetKey").put("key", key))
        scope.launch(Dispatchers.IO) { if (key.isEmpty()) storeDelete(ctx, FRED_ITEM) else storeSet(ctx, FRED_ITEM, key) }
    }
    val has = st.optBoolean("hasKey")
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("FRED", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Medium)
        Text(st.optString("blurb"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedTextField(
            value = draft, onValueChange = { draft = it }, singleLine = true,
            label = { Text(st.optString("title", "FRED API key")) },
            placeholder = { Text(if (has) "Key saved" else st.optString("placeholder")) },
            visualTransformation = PasswordVisualTransformation(),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Button(onClick = { draft.trim().takeIf { it.isNotEmpty() }?.let { set(it) } }, enabled = draft.isNotBlank()) { Text("Save") }
            if (has) OutlinedButton(onClick = { set("") }) { Text("Remove") }
            TextButton(onClick = { runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(st.optString("keyPage")))) } }) { Text("Get a free key") }
        }
        Text(if (has) "A key is saved, encrypted with this device's Keystore." else "No key saved.", style = MaterialTheme.typography.bodySmall)
    }
}

private fun statusColor(state: String, scheme: ColorScheme): Color = when (state) {
    "connected" -> Color(0xFF089981)
    "notSetUp" -> scheme.onSurfaceVariant
    else -> Color(0xFFF23645)
}

/** One broker: on / off, "2. Schwab", its status, help, order arrows, and (expanded) its setup. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun BrokerCard(model: ChartModel, r: JSONObject, list: JSONObject, count: Int, expanded: Boolean, toggle: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val id = r.optString("id")
    val title = r.optString("title")
    val available = r.optBoolean("available", true)
    val st = r.optJSONObject("status") ?: JSONObject()
    val pos = r.optInt("position", 0)
    var help by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var signingIn by remember { mutableStateOf(r.optBoolean("signingIn")) }
    var code by remember { mutableStateOf("") }
    val fields = r.optJSONArray("fields") ?: JSONArray()
    val texts = remember { mutableStateMapOf<String, String>() }
    val toggles = remember { mutableStateMapOf<String, Boolean>() }
    fun reload() { dataSourcesRevision.intValue++ }
    fun values(): JSONObject {
        val o = JSONObject()
        for (i in 0 until fields.length()) {
            val f = fields.getJSONObject(i)
            val k = f.optString("key")
            if (f.optString("kind") == "toggle") o.put(k, toggles[k] == true) else o.put(k, texts[k] ?: f.optString("placeholder"))
        }
        return o
    }
    fun blocking(req: JSONObject, done: (JSONObject) -> Unit) {
        busy = true
        scope.launch {
            val v = withContext(Dispatchers.IO) { model.brokerCall(req) }
            busy = false
            done(v)
        }
    }
    fun saved(v: JSONObject) {
        val c = v.optString("credential")
        if (c.isNotEmpty()) {
            runCatching { brokerStoreSet(ctx, id, c) }.onFailure { message = "Couldn't save to the Keystore: ${it.message}"; return }
        }
        message = v.optString("message", "Connected.")
        reload()
    }

    ElevatedCard(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)) {
        Column(Modifier.padding(horizontal = 8.dp, vertical = 6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                // Off and disabled until the broker is connected (Connect / Sign in below switches it on).
                Switch(r.optBoolean("enabled"), { v ->
                    model.brokerCall(JSONObject().put("fn", "brokerSetEnabled").put("broker", id).put("enabled", v)); reload()
                }, enabled = available && r.optBoolean("switchable"))
                Column(Modifier.weight(1f).padding(start = 8.dp).clickable(enabled = available) { toggle() }) {
                    Text(if (pos > 0) "$pos. $title" else title, fontWeight = FontWeight.Medium)
                    Text(
                        if (available) st.optString("label") else r.optString("unavailableReason"),
                        style = MaterialTheme.typography.bodySmall, color = statusColor(if (available) st.optString("state") else "notSetUp", MaterialTheme.colorScheme),
                    )
                }
                IconButton(onClick = { help = true }) { Icon(Icons.Outlined.Info, contentDescription = "$title setup help") }
                if (available) {
                    IconButton(onClick = { model.brokerCall(JSONObject().put("fn", "brokerMove").put("broker", id).put("delta", -1)); reload() }, enabled = pos > 1) {
                        Icon(Icons.Filled.KeyboardArrowUp, contentDescription = "Use before the one above")
                    }
                    IconButton(onClick = { model.brokerCall(JSONObject().put("fn", "brokerMove").put("broker", id).put("delta", 1)); reload() }, enabled = pos in 1 until count) {
                        Icon(Icons.Filled.KeyboardArrowDown, contentDescription = "Use after the one below")
                    }
                }
            }
            if (expanded && available) {
                Column(Modifier.padding(start = 8.dp, end = 8.dp, bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(r.optString("blurb"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("Serves: " + r.optString("capabilityText"), style = MaterialTheme.typography.labelSmall)
                    if (!r.optBoolean("testedLive")) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(list.optString("untested"), style = MaterialTheme.typography.bodySmall, color = Color(0xFFE08A00))
                            TextButton(onClick = { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(list.optString("issuesUrl")))) }) { Text("Report issues") }
                        }
                    }
                    for (i in 0 until fields.length()) {
                        val f = fields.getJSONObject(i)
                        val k = f.optString("key")
                        when (f.optString("kind")) {
                            "toggle" -> Row(verticalAlignment = Alignment.CenterVertically) {
                                Checkbox(toggles[k] == true, { toggles[k] = it })
                                Text(f.optString("label"), style = MaterialTheme.typography.bodyMedium)
                            }
                            // Masked and never filled back in: the core gets only what the Keystore decrypts.
                            "secret" -> OutlinedTextField(
                                texts[k] ?: "", { texts[k] = it }, label = { Text(f.optString("label")) }, singleLine = true,
                                visualTransformation = PasswordVisualTransformation(),
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
                                modifier = Modifier.fillMaxWidth(),
                            )
                            else -> OutlinedTextField(
                                texts[k] ?: f.optString("placeholder"), { texts[k] = it }, label = { Text(f.optString("label")) }, singleLine = true,
                                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false), modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                    val oauth = r.optString("flow") == "oauth1" || r.optString("flow") == "oauth2"
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(enabled = !busy, onClick = {
                            message = "Working…"
                            blocking(JSONObject().put("fn", if (oauth) "brokerBeginOAuth" else "brokerConnect").put("broker", id).put("values", values())) { v ->
                                if (v.has("error")) { message = v.optString("error"); return@blocking }
                                if (!oauth) { saved(v); return@blocking }
                                runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(v.optString("authorizeUrl")))) }
                                signingIn = true
                                message = v.optString("prompt")
                            }
                        }) { Text(r.optString("connectLabel", "Connect")) }
                        if (st.optString("state") != "notSetUp") {
                            OutlinedButton(enabled = !busy, onClick = {
                                message = "Testing…"
                                blocking(JSONObject().put("fn", "brokerTest").put("broker", id)) { v ->
                                    message = if (v.has("error")) v.optString("error") else v.optString("message")
                                    reload()
                                }
                            }) { Text("Test") }
                        }
                    }
                    if (signingIn) {
                        OutlinedTextField(code, { code = it }, label = { Text(r.optString("codeLabel", "Code")) }, singleLine = true, modifier = Modifier.fillMaxWidth())
                        Button(enabled = !busy && code.isNotBlank(), onClick = {
                            blocking(JSONObject().put("fn", "brokerFinishOAuth").put("broker", id).put("code", code)) { v ->
                                if (v.has("error")) { message = v.optString("error"); return@blocking }
                                signingIn = false
                                code = ""
                                saved(v)
                            }
                        }) { Text("Finish") }
                    }
                    if (st.optString("state") != "notSetUp") {
                        TextButton(onClick = {
                            val v = model.brokerCall(JSONObject().put("fn", "brokerDisconnect").put("broker", id))
                            if (v.optBoolean("deleteCredential")) brokerStoreDelete(ctx, id)
                            message = ""
                            reload()
                        }, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("Disconnect $title") }
                    }
                    if (message.isNotEmpty()) Text(message, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
    if (help) {
        AlertDialog(
            onDismissRequest = { help = false },
            title = { Text("Connect $title") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (!available) Text(r.optString("unavailableReason"), color = MaterialTheme.colorScheme.error)
                    val steps = r.optJSONArray("steps") ?: JSONArray()
                    for (i in 0 until steps.length()) Text("${i + 1}. ${steps.getString(i)}")
                    Text(list.optString("helpFooter"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            },
            confirmButton = { TextButton(onClick = { help = false }) { Text("Close") } },
            dismissButton = {
                TextButton(onClick = { runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(r.optString("setupUrl")))) } }) { Text("Developer page") }
            },
        )
    }
}
