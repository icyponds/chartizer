package io.github.chartizer

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

// Timeframes (TimeframePicker): the starred ones as chips, every timeframe in a sheet grouped Minutes … Months with a
// star each (prefs.json "tf.favorites"). Scale switches (ScaleControls): % log invert ETH auto, saved with the chart.

/** The picker's groups, stars and current timeframe (Session::command "timeframes"); the last answer while a load holds the chart. */
@Composable
private fun rememberTimeframes(model: ChartModel): JSONObject {
    var tf by remember { mutableStateOf(JSONObject()) }
    LaunchedEffect(model.interval, model.prefs, model.active, model.loading) {
        model.cmd("timeframes")?.let { s -> runCatching { JSONObject(s) }.getOrNull()?.let { tf = it } }
    }
    return tf
}

/** Stars or unstars a timeframe and saves the favorites (every chart takes them). */
private fun ChartModel.toggleFavoriteTimeframe(name: String) {
    val r = cmd("toggleFavorite", "interval" to name)?.let { s -> runCatching { JSONObject(s) }.getOrNull() } ?: return
    if (r.optBoolean("changed")) setPref(JSONObject().put("tf.favorites", r.optJSONArray("favorites") ?: JSONArray()))
}

/** The starred timeframes (and the current one when it isn't starred) as chips, then the button opening the picker. */
@Composable
fun TimeframeChips(model: ChartModel, onPick: (String) -> Unit, onMore: () -> Unit) {
    val tf = rememberTimeframes(model)
    val fav = tf.optJSONArray("favorites")?.let { a -> List(a.length()) { a.getString(it) } } ?: emptyList()
    val shown = if (model.interval.isNotEmpty() && model.interval !in fav) fav + model.interval else fav
    shown.forEach { iv ->
        FilterChip(selected = model.interval == iv, onClick = { if (iv != model.interval) onPick(iv) }, label = { Text(iv) })
    }
    AssistChip(onClick = onMore, label = { Text("More") }, trailingIcon = { Icon(Icons.Filled.ArrowDropDown, "All timeframes", Modifier.size(18.dp)) })
}

/** Every timeframe by group; a row switches the chart to it, its star adds it to the chips or takes it away. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TimeframeSheet(model: ChartModel, onPick: (String) -> Unit, onDismiss: () -> Unit) {
    val tf = rememberTimeframes(model)
    val groups = tf.optJSONArray("groups") ?: JSONArray()
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Text("Timeframes", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp))
        LazyColumn(Modifier.padding(bottom = 24.dp)) {
            for (g in 0 until groups.length()) {
                val group = groups.getJSONObject(g)
                item(key = "h" + group.optString("title")) {
                    Text(group.optString("title"), style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.padding(start = 24.dp, top = 16.dp, bottom = 4.dp))
                }
                val ivs = group.optJSONArray("intervals") ?: JSONArray()
                for (i in 0 until ivs.length()) {
                    val iv = ivs.getJSONObject(i)
                    val name = iv.optString("name")
                    val starred = iv.optBoolean("starred")
                    item(key = "i$name") {
                        ListItem(
                            headlineContent = {
                                Text(iv.optString("long"), fontWeight = if (name == model.interval) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (name == model.interval) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface)
                            },
                            leadingContent = { Text(name, style = MaterialTheme.typography.labelLarge, modifier = Modifier.width(36.dp)) },
                            trailingContent = {
                                IconButton(onClick = { model.toggleFavoriteTimeframe(name) }) {
                                    if (starred) Icon(Icons.Filled.Star, "Remove from favorites", tint = MaterialTheme.colorScheme.primary)
                                    else Icon(Icons.Filled.StarBorder, "Add to favorites")
                                }
                            },
                            modifier = Modifier.clickable { onPick(name) },
                        )
                    }
                }
            }
        }
    }
}

/** One scale switch (`log`, `percent`, `inverted`, `autoScale`, `eth`); ETH saves prefs and reloads intraday bars. */
fun ChartModel.setScaleOption(key: String, on: Boolean, demo: Boolean, scope: CoroutineScope) {
    val r = cmd("setScale", key to on)?.let { s -> runCatching { JSONObject(s) }.getOrNull() } ?: return
    if (r.optBoolean("prefs")) setPref(JSONObject().put("chart.eth", r.optBoolean("eth")))
    afterSettingsChange() // saves chart.json (logScale, percentScale, inverted, autoScale) and redraws
    if (r.optBoolean("reload")) scope.launch { load(null, null, demo) }
}

/** % log invert ETH (when the symbol has extended hours) auto, as toggle chips; selected = on. */
@Composable
fun ScaleChips(model: ChartModel, demo: Boolean) {
    val scope = rememberCoroutineScope()
    val s = model.scale
    val items = buildList {
        add(Triple("percent", "%", s.optBoolean("percent")))
        add(Triple("log", "log", s.optBoolean("log")))
        add(Triple("inverted", "invert", s.optBoolean("inverted")))
        if (s.optBoolean("ethApplies")) add(Triple("eth", "ETH", s.optBoolean("eth")))
        add(Triple("autoScale", "auto", s.optBoolean("autoScale", true)))
    }
    items.forEach { (key, label, on) ->
        FilterChip(selected = on, onClick = { model.setScaleOption(key, !on, demo, scope) }, label = { Text(label) })
    }
}

/** Debug hook `scale=invert,log,percent,noauto,stretch` (after the load; stretch drags the price axis by 120 points). */
suspend fun ChartModel.applyScaleHook(spec: String, demo: Boolean, scope: CoroutineScope) {
    Ci.delay(600) // a first draw gives the chart its size
    for (w in spec.split(",").map { it.trim().lowercase() }) {
        when (w) {
            "invert", "inverted" -> setScaleOption("inverted", true, demo, scope)
            "log" -> setScaleOption("log", true, demo, scope)
            "percent", "pct" -> setScaleOption("percent", true, demo, scope)
            "noauto" -> setScaleOption("autoScale", false, demo, scope)
            "stretch" -> {
                val f = lastFrames.getOrNull(active) ?: continue
                cmd("scaleDragBegin", "x" to (f[2] - 10f).toDouble(), "y" to (f[3] / 2f).toDouble())
                cmd("scaleDragTo", "dy" to 120.0)
                cmd("scaleDragEnd")
                afterSettingsChange()
            }
        }
    }
}
