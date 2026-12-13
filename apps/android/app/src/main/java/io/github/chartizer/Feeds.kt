package io.github.chartizer

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

// The crypto Feed menu (CryptoFeedMenu.swift): where a crypto chart's prices come from. Default (the symbol's own
// exchange, with older daily history from the exchange that goes back furthest) or one exchange's spot market or
// perpetual (Coinbase, Kraken, Binance, OKX). Saved in prefs.json ("crypto.feeds"), as on the Mac.

private val ChartModel.feedPrefsFile get() = File(filesDir, "prefs.json")

/** The saved feed choices, and where to cache the exchanges' market lists. Call at start, before the first load. */
fun ChartModel.loadCryptoFeeds(cacheDir: File) {
    val prefs = if (feedPrefsFile.exists()) feedPrefsFile.readText() else ""
    call(JSONObject().put("fn", "cryptoFeedsLoad").put("prefs", prefs).put("cacheDir", cacheDir.absolutePath))
}

private fun ChartModel.setCryptoFeed(symbol: String, feed: String?) {
    val prefs = if (feedPrefsFile.exists()) feedPrefsFile.readText() else ""
    val r = call(JSONObject().put("fn", "cryptoFeedSet").put("prefs", prefs).put("symbol", symbol).put("feed", feed ?: JSONObject.NULL)) ?: return
    runCatching { JSONArray("[$r]").getString(0) }.getOrNull()?.let { feedPrefsFile.writeText(it) }
}

/** A crypto symbol as the core reads one (COINBASE:BTCUSD, KRAKEN:KASUSD, BTC-USD, OKX:BTCUSDT.P), with no network. */
fun isCryptoSymbol(raw: String): Boolean {
    var s = raw.uppercase()
    if (s.endsWith(".P")) s = s.dropLast(2)
    val exch = s.substringBefore(':', "")
    val body = s.substringAfter(':')
    val quotes = listOf("USD", "USDT", "USDC", "EUR", "BTC")
    if ('-' in body) return body.split('-').let { it.size == 2 && it[1] in quotes }
    val exchanges = setOf("COINBASE", "BINANCE", "BINANCEUS", "KRAKEN", "BITSTAMP", "GEMINI", "CRYPTO", "BITFINEX", "OKX", "BYBIT", "KUCOIN", "MEXC", "GATEIO", "BITGET", "HTX", "CRYPTOCOM", "HYPERLIQUID")
    return exch in exchanges && quotes.any { body.endsWith(it) && body.length > it.length }
}

/** The Feed chip under the legend, for crypto charts only. */
@Composable
fun FeedChip(model: ChartModel, demo: Boolean) {
    val scope = rememberCoroutineScope()
    val version = model.version
    val sym = remember(version, model.active) { Core.take(Core.lib.cz_chart_symbol(model.handle)) ?: "" }
    if (!isCryptoSymbol(sym)) return
    var open by remember { mutableStateOf(false) }
    var menu by remember(sym) { mutableStateOf<JSONObject?>(null) }
    LaunchedEffect(open, sym) {
        if (open && menu == null) menu = withContext(Dispatchers.IO) { call(JSONObject().put("fn", "cryptoFeeds").put("symbol", sym))?.let { runCatching { JSONObject(it) }.getOrNull() } }
    }
    fun choose(feed: String?) {
        open = false
        model.setCryptoFeed(sym, feed)
        menu = null
        scope.launch { model.load(null, null, demo) }
    }
    Box(Modifier.padding(horizontal = 12.dp)) {
        val source = menu?.let { if (it.isNull("source")) null else it.getString("source") }
        AssistChip(onClick = { open = true }, label = { Text(source ?: "Feed") })
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            val m = menu
            if (m == null) {
                DropdownMenuItem(text = { Text("Loading the exchanges' markets…") }, onClick = {}, enabled = false)
            } else {
                val current = if (m.isNull("current")) null else m.getString("current")
                val def = if (m.isNull("default")) "first exchange that lists it" else m.getString("default")
                DropdownMenuItem(text = { Text("Default: $def, longest history") }, leadingIcon = { RadioButton(selected = current == null, onClick = null) }, onClick = { choose(null) })
                for ((key, title) in listOf("spot" to "Spot", "perp" to "Perpetual futures")) {
                    val items = m.optJSONArray(key) ?: continue
                    if (items.length() == 0) continue
                    HorizontalDivider()
                    Text(title, style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp))
                    for (i in 0 until items.length()) {
                        val item = items.getJSONObject(i)
                        val feed = item.getString("symbol")
                        DropdownMenuItem(text = { Text(item.getString("label")) }, leadingIcon = { RadioButton(selected = current == feed, onClick = null) }, onClick = { choose(feed) })
                    }
                }
            }
        }
    }
}
