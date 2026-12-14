package io.github.chartizer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

// The Options sheet (OptionsView on the phone): Chain (calls | strike | puts with the phone's columns; tap a side to
// buy, long-press to sell) and Strategy (presets, legs, the payoff chart with days and IV sliders, stats). Everything
// comes from the core's optionsView call.

private fun optColor(h: String) = Color(android.graphics.Color.parseColor(h))

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun OptionsSheet(model: ChartModel, demo: Boolean, startPreset: String?, onDismiss: () -> Unit) {
    val symbol = remember { commandOn(model.handle, JSONObject().put("cmd", "layout").put("includeSymbol", true))?.optString("symbol") ?: "" }
    var expiry by remember { mutableStateOf<Double?>(null) }
    var strategy by remember { mutableStateOf<JSONObject?>(startPreset?.let { JSONObject().put("preset", it) }) }
    var days by remember { mutableFloatStateOf(0f) }
    var ivShift by remember { mutableFloatStateOf(0f) }
    var hoverX by remember { mutableStateOf<Float?>(null) }
    var width by remember { mutableIntStateOf(0) }
    var tab by remember { mutableIntStateOf(if (startPreset != null) 1 else 0) }
    var v by remember { mutableStateOf<JSONObject?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var presetMenu by remember { mutableStateOf(false) }
    LaunchedEffect(expiry, strategy, days, ivShift, hoverX, width) {
        if (width == 0) return@LaunchedEffect
        val r = withContext(Dispatchers.IO) {
            val o = JSONObject().put("fn", "optionsView").put("symbol", symbol).put("demo", demo).put("dark", model.dark)
                .put("w", width).put("h", 240).put("daysForward", days.toDouble()).put("ivShift", ivShift / 100.0)
                .put("columns", JSONArray(listOf("delta", "bid", "ask")))
            expiry?.let { o.put("expiry", it) }
            strategy?.let { o.put("strategy", it) }
            hoverX?.let { o.put("hover", it.toDouble()) }
            call(o)?.let { runCatching { JSONObject(it) }.getOrNull() }
        }
        if (r == null || r.has("error")) { if (v == null) error = r?.optString("error") ?: "No data" }
        else {
            v = r
            // A preset becomes its legs, so later edits keep them.
            r.optJSONObject("strategy")?.optJSONArray("legs")?.let { legs ->
                val out = JSONArray()
                for (i in 0 until legs.length()) {
                    val l = legs.getJSONObject(i)
                    out.put(JSONObject().put("kind", l.get("kind")).put("quantity", l.get("quantity")).put("strike", l.get("strike"))
                        .put("expiry", l.get("expiry")).put("price", l.get("price")).put("iv", l.get("iv")))
                }
                val next = JSONObject().put("name", r.getJSONObject("strategy").optString("name")).put("legs", out)
                if (next.toString() != strategy?.toString()) strategy = next
            }
        }
    }
    fun addLeg(kind: String, q: Int, strike: Double, exp: Double?) {
        val s = strategy?.takeIf { it.has("legs") } ?: JSONObject().put("name", "Custom").put("legs", JSONArray())
        val legs = s.getJSONArray("legs")
        val out = JSONArray()
        var found = false
        for (i in 0 until legs.length()) {
            val l = legs.getJSONObject(i)
            if (l.optString("kind") == kind && l.optDouble("strike") == strike && (exp == null || l.optDouble("expiry") == exp)) {
                found = true
                val nq = l.optInt("quantity") + q
                if (nq != 0) out.put(JSONObject(l.toString()).put("quantity", nq))
            } else out.put(l)
        }
        if (!found) out.put(JSONObject().put("kind", kind).put("quantity", q).put("strike", strike).apply { exp?.let { put("expiry", it) } })
        strategy = JSONObject().put("name", s.optString("name", "Custom")).put("legs", out)
    }
    val density = LocalDensity.current.density
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.padding(horizontal = 12.dp).padding(bottom = 16.dp).fillMaxHeight(0.95f)) {
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val w = (constraints.maxWidth / density).toInt()
                LaunchedEffect(w) { width = w }
            }
            val m = v
            val c = m?.optJSONObject("chain")
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                TickerLogo(symbol, 28.dp)
                Text(c?.optString("title") ?: "Options", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            }
            if (c != null) Text("${c.optString("underlyingText")}  ·  ${c.optString("atmIvText")}", color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 13.sp)
            Spacer(Modifier.height(8.dp))
            when {
                m == null && error != null -> Text("No options for $symbol.\n$error", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(24.dp))
                m == null || c == null -> Box(Modifier.fillMaxWidth().height(200.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                else -> {
                    // Expiry chips.
                    val exps = c.optJSONArray("expiries") ?: JSONArray()
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        for (i in 0 until exps.length()) {
                            val e = exps.getJSONObject(i)
                            FilterChip(selected = e.optBoolean("selected"), onClick = { expiry = e.getDouble("t") },
                                label = { Text("${e.optString("label")} · ${e.optString("dteText")}", fontSize = 12.sp) })
                        }
                    }
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                        listOf("Chain", "Strategy").forEachIndexed { i, t ->
                            SegmentedButton(selected = tab == i, onClick = { tab = i }, shape = SegmentedButtonDefaults.itemShape(i, 2)) { Text(t) }
                        }
                    }
                    if (tab == 0) Chain(c, dark = model.dark) { kind, q, strike -> addLeg(kind, q, strike, c.optJSONObject("expiry")?.optDouble("t")) }
                    else Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box {
                            OutlinedButton(onClick = { presetMenu = true }) { Text("Strategies") }
                            DropdownMenu(presetMenu, { presetMenu = false }) {
                                val groups = m.optJSONArray("presets") ?: JSONArray()
                                for (g in 0 until groups.length()) {
                                    val grp = groups.getJSONObject(g)
                                    Text(grp.optString("group"), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp))
                                    val ps = grp.getJSONArray("presets")
                                    for (k in 0 until ps.length()) {
                                        val name = ps.getJSONObject(k).optString("name")
                                        DropdownMenuItem(text = { Text(name) }, onClick = { presetMenu = false; days = 0f; strategy = JSONObject().put("preset", name) })
                                    }
                                }
                            }
                        }
                        val pay = m.optJSONObject("payoff")
                        val legs = m.optJSONObject("strategy")?.optJSONArray("legs") ?: JSONArray()
                        if (pay == null) Text("No strategy yet. Pick one from Strategies, or tap a call or put in the chain to buy it (long-press to sell).", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        for (i in 0 until legs.length()) {
                            val l = legs.getJSONObject(i)
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(l.optString("quantityText"), Modifier.width(36.dp), color = optColor(l.optString("quantityColor")), fontWeight = FontWeight.SemiBold)
                                Column(Modifier.weight(1f)) {
                                    Text("${l.optString("kindName")} ${l.optString("strikeText")}")
                                    Text("${l.optString("expiryLabel")} · ${l.optString("priceText")}", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                IconButton(onClick = {
                                    val s = strategy ?: return@IconButton
                                    val a = s.getJSONArray("legs"); val out = JSONArray()
                                    for (k in 0 until a.length()) if (k != i) out.put(a.get(k))
                                    strategy = JSONObject().put("name", s.optString("name")).put("legs", out)
                                }) { Icon(Icons.Filled.Delete, "Remove this leg") }
                            }
                        }
                        if (pay != null) {
                            Canvas(Modifier.fillMaxWidth().height(240.dp).pointerInput(Unit) {
                                awaitPointerEventScope { while (true) { val e = awaitPointerEvent(); e.changes.firstOrNull()?.let { hoverX = if (it.pressed) it.position.x / density else null } } }
                            }) { drawIntoCanvas { ChartPainter.paint(it.nativeCanvas, pay.optString("ops"), density) } }
                            Text("P&L on ${pay.optString("dateLabel")} (orange)", fontSize = 12.sp)
                            Slider(days, { days = Math.round(it).toFloat() }, valueRange = 0f..maxOf(1f, pay.optDouble("maxDays", 30.0).toFloat()))
                            Text("IV shift ${pay.optString("ivShiftText")}", fontSize = 12.sp)
                            Slider(ivShift, { ivShift = Math.round(it).toFloat() }, valueRange = -50f..50f)
                            val rows = pay.optJSONArray("rows") ?: JSONArray()
                            for (r in 0 until (rows.length() + 2) / 3) {
                                Row(Modifier.fillMaxWidth()) {
                                    for (k in 0..2) {
                                        val i = r * 3 + k
                                        Column(Modifier.weight(1f)) {
                                            if (i < rows.length()) {
                                                Text(rows.getJSONArray(i).getString(0), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                                Text(rows.getJSONArray(i).getString(1), fontWeight = FontWeight.SemiBold)
                                            }
                                        }
                                    }
                                }
                            }
                            Text(pay.optString("note"), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Chain(c: JSONObject, dark: Boolean, add: (String, Int, Double) -> Unit) {
    val cols = c.optJSONArray("columns") ?: JSONArray()
    val n = cols.length()
    val tint = optColor(c.optString(if (dark) "itmTintDark" else "itmTint"))
    val held = optColor(c.optString("accent")).copy(alpha = 0.22f)
    val accent = optColor(c.optString("accent"))
    val rows = c.optJSONArray("rows") ?: JSONArray()
    val spot = c.optInt("spotIndex")
    val dim = MaterialTheme.colorScheme.onSurfaceVariant
    Column(Modifier.verticalScroll(rememberScrollState())) {
        Row {
            Text("Calls", Modifier.weight(1f), fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
            Spacer(Modifier.width(72.dp))
            Text("Puts", Modifier.weight(1f), fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        }
        Row {
            Row(Modifier.weight(1f)) { for (i in 0 until n) Text(cols.getJSONObject(i).optString("title"), Modifier.weight(1f), fontSize = 11.sp, color = dim, textAlign = TextAlign.End) }
            Text("Strike", Modifier.width(72.dp), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
            Row(Modifier.weight(1f)) { for (i in n - 1 downTo 0) Text(cols.getJSONObject(i).optString("title"), Modifier.weight(1f), fontSize = 11.sp, color = dim, textAlign = TextAlign.End) }
        }
        for (k in 0 until rows.length()) {
            val row = rows.getJSONObject(k)
            if (k == spot) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 2.dp)) {
                    HorizontalDivider(Modifier.weight(1f), color = accent)
                    Text("  ${c.optString("spotText")}  ", fontSize = 11.sp, color = accent)
                    HorizontalDivider(Modifier.weight(1f), color = accent)
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                for ((side, kind) in listOf("call" to "C", "put" to "P")) {
                    if (side == "put") Text(row.optString("strikeText"), Modifier.width(72.dp), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center, color = if (row.optBoolean("atm")) accent else MaterialTheme.colorScheme.onSurface)
                    val cell = row.optJSONObject(side)
                    val itm = row.optBoolean(if (side == "call") "callItm" else "putItm")
                    val bg = when { cell?.optBoolean("inStrategy") == true -> held; itm -> tint; else -> Color.Transparent }
                    val order = if (side == "call") (0 until n) else (n - 1 downTo 0)
                    Row(
                        Modifier.weight(1f).background(bg).padding(vertical = 5.dp)
                            .then(if (cell != null) Modifier.combinedClickable(onClick = { add(kind, 1, row.getDouble("strike")) }, onLongClick = { add(kind, -1, row.getDouble("strike")) }) else Modifier),
                    ) {
                        for (i in order) {
                            val key = cols.getJSONObject(i).optString("key")
                            Text(cell?.optJSONObject("text")?.optString(key) ?: "", Modifier.weight(1f), fontSize = 12.sp, textAlign = TextAlign.End,
                                color = if (key == "delta") dim else MaterialTheme.colorScheme.onSurface)
                        }
                    }
                }
            }
        }
        Text(c.optString("sourceLine"), fontSize = 11.sp, color = dim, modifier = Modifier.padding(top = 8.dp))
    }
}
