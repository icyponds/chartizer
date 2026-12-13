package io.github.chartizer

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

// Watchlist live quotes and tick flashes (CryptoStream.swift): the core streams crypto over venue websockets and polls
// the rest (chartizer_data::stream); the app polls it a few times a second and flashes rows that ticked.

/** Whether the app is in front (MainActivity's onResume / onPause): the core polls quotes faster then. */
val appForeground = mutableStateOf(true)

private fun streamCall(o: JSONObject): JSONObject? = call(o)?.let { runCatching { JSONObject(it) }.getOrNull() }

/** The watchlist's names under the tickers ("Corn · Dec 2026" for futures; the legend label with the setting off). */
fun ChartModel.refreshNames() {
    val syms = rows.filter { !it.section }.map { it.symbol }
    val r = streamCall(
        JSONObject().put("fn", "symbolNames").put("symbols", JSONArray(syms))
            .put("futuresNames", prefs.optBoolean("watchlist.futuresNames", true))
    ) ?: return
    val m = HashMap<String, String>()
    r.keys().forEach { k ->
        val o = r.optJSONObject(k) ?: return@forEach
        if (!o.isNull("subtitle")) o.optString("subtitle").takeIf { it.isNotEmpty() }?.let { m[k] = it }
    }
    if (m != subtitles) subtitles = m
}

/** One poll's quotes and flashes into the model (quotes merged: the one-shot fetch fills in the rest). */
private fun ChartModel.applyStream(r: JSONObject) {
    r.optJSONObject("quotes")?.let { q ->
        val next = HashMap(quotes)
        q.keys().forEach { k -> q.optJSONArray(k)?.takeIf { it.length() >= 2 }?.let { a -> next[k] = a.optDouble(0) to a.optDouble(1) } }
        if (next != quotes) quotes = next
    }
    r.optJSONObject("flash")?.takeIf { it.length() > 0 }?.let { f ->
        val now = System.currentTimeMillis()
        val next = HashMap(flashes)
        f.keys().forEach { k -> next[k] = (f.optString(k) == "up") to now }
        flashes = next
    }
    r.optJSONObject("style")?.let { s -> if (s.toString() != flashStyle.toString()) flashStyle = s }
}

/**
 * Keeps the core streaming the shown watchlist's symbols (again when the list, the app's focus or the "Flash price
 * changes" setting changes), polls it every 250 ms, and refreshes the names under the tickers.
 * Debug hook `flashHook` (extra flash=SYMBOL): that row flashes up again every 300 ms, so a screenshot catches it lit.
 */
@Composable
fun StreamEffect(model: ChartModel, demo: Boolean, flashHook: String?) {
    val symbols = model.rows.filter { !it.section }.map { it.symbol }
    val flashOn = model.prefs.optBoolean("flashTicks", true)
    val active = appForeground.value
    LaunchedEffect(symbols, flashOn, active) {
        withContext(Dispatchers.IO) {
            call(JSONObject().put("fn", "streamSet").put("symbols", JSONArray(symbols)).put("active", active).put("demo", demo).put("flash", flashOn))
        }
    }
    LaunchedEffect(Unit) {
        while (true) {
            withContext(Dispatchers.IO) { streamCall(JSONObject().put("fn", "streamPoll")) }?.let { model.applyStream(it) }
            delay(250)
        }
    }
    val futuresNames = model.prefs.optBoolean("watchlist.futuresNames", true)
    LaunchedEffect(symbols, futuresNames, model.quotes.size) { model.refreshNames() }
    if (flashHook != null) LaunchedEffect(flashHook) {
        delay(1500) // once the watchlist shows
        // Demo data has no quotes: one tick so the row shows a price beside its flash.
        if (demo && flashHook !in model.quotes) call(JSONObject().put("fn", "streamInject").put("symbol", flashHook).put("price", 101.25).put("previousClose", 100.0))
        while (true) {
            call(JSONObject().put("fn", "streamFlash").put("symbol", flashHook).put("up", true))
            delay(300)
        }
    }
}
