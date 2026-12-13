package io.github.chartizer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

// The Financials sheet (FinancialsView): Overview (valuation, revenue and EPS by quarter, next report's consensus) and
// Earnings (EPS adjusted or GAAP, revenue; quarterly or annual, earlier / later, reported vs estimate with surprises).
// The core fetches the data and draws the bar charts (cz_call finView).

private fun finColor(h: String) = Color(android.graphics.Color.parseColor(h))

private suspend fun finView(base: JSONObject, extra: JSONObject.() -> Unit): JSONObject? = withContext(Dispatchers.IO) {
    val o = JSONObject(base.toString()).apply(extra)
    call(o)?.let { runCatching { JSONObject(it) }.getOrNull() }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FinancialsSheet(model: ChartModel, demo: Boolean, startTab: String?, startAnnual: Boolean, onDismiss: () -> Unit) {
    val symbol = remember { commandOn(model.handle, JSONObject().put("cmd", "layout").put("includeSymbol", true))?.optString("symbol") ?: "" }
    val base = remember { JSONObject().put("fn", "finView").put("symbol", symbol).put("demo", demo).put("dark", model.dark).put("phone", true) }
    var tab by remember { mutableIntStateOf(if (startTab == "overview") 0 else 1) }
    var overview by remember { mutableStateOf<JSONObject?>(null) }
    LaunchedEffect(Unit) { overview = finView(base) { put("tab", "overview").put("w", 360) } }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp).fillMaxHeight(0.92f)) {
            val ov = overview
            Text(ov?.optString("name")?.takeIf { it.isNotEmpty() && it != "null" } ?: symbol, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            Text("Financials", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.height(12.dp))
            when {
                ov == null -> Box(Modifier.fillMaxWidth().height(200.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                ov.has("error") -> Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("No financials available for $symbol", style = MaterialTheme.typography.titleMedium)
                    Text(ov.optString("error"), color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                }
                else -> {
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        listOf("Overview", "Earnings").forEachIndexed { i, t ->
                            SegmentedButton(selected = tab == i, onClick = { tab = i }, shape = SegmentedButtonDefaults.itemShape(i, 2)) { Text(t) }
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        if (tab == 0) Overview(ov) else {
                            MetricCard(base, "eps", startAnnual)
                            MetricCard(base, "revenue", startAnnual)
                        }
                        Text(ov.optString("source"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

@Composable
private fun FinCard(content: @Composable ColumnScope.() -> Unit) {
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh)) {
        Column(Modifier.padding(12.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
    }
}

@Composable
private fun Ops(ops: String, heightDp: Int) {
    val density = LocalDensity.current.density
    Canvas(Modifier.fillMaxWidth().height(heightDp.dp)) {
        drawIntoCanvas { ChartPainter.paint(it.nativeCanvas, ops, density) }
    }
}

@Composable
private fun Overview(ov: JSONObject) {
    val stats = ov.optJSONArray("stats") ?: JSONArray()
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        for (r in 0 until (stats.length() + 1) / 2) {
            Row(Modifier.fillMaxWidth()) {
                for (c in 0..1) {
                    val i = r * 2 + c
                    Column(Modifier.weight(1f)) {
                        if (i < stats.length()) {
                            val s = stats.getJSONArray(i)
                            Text(s.getString(0), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(s.getString(1), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }
    }
    ov.optJSONObject("next")?.let { n ->
        FinCard {
            Text(n.optString("title"), style = MaterialTheme.typography.titleSmall)
            val lines = n.optJSONArray("lines") ?: JSONArray()
            for (i in 0 until lines.length()) Text(lines.getString(i), style = MaterialTheme.typography.bodyMedium)
        }
    }
    val charts = ov.optJSONArray("charts") ?: JSONArray()
    for (i in 0 until charts.length()) {
        val c = charts.getJSONObject(i)
        FinCard {
            Text(c.optString("title"), style = MaterialTheme.typography.titleSmall)
            val ops = c.optString("ops")
            if (ops.isEmpty()) Text("No data", color = MaterialTheme.colorScheme.onSurfaceVariant) else Ops(ops, 170)
        }
    }
}

@Composable
private fun MetricCard(base: JSONObject, which: String, startAnnual: Boolean) {
    var annual by remember { mutableStateOf(startAnnual) }
    var basis by remember { mutableIntStateOf(0) }
    var shift by remember { mutableIntStateOf(0) }
    var width by remember { mutableIntStateOf(0) }
    var v by remember { mutableStateOf<JSONObject?>(null) }
    val window = 6
    LaunchedEffect(annual, basis, shift, width) {
        if (width > 0) v = finView(base) { put("tab", which).put("annual", annual).put("basis", basis).put("shift", shift).put("window", window).put("w", width) }
    }
    val density = LocalDensity.current.density
    FinCard {
        val m = v
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(if (which == "eps") "EPS" else "Revenue", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            IconButton(onClick = { shift += window / 2 }, enabled = m != null && m.optInt("shift") < m.optInt("maxShift")) { Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, "Earlier periods") }
            IconButton(onClick = { shift = maxOf(0, shift - window / 2) }, enabled = m != null && m.optInt("shift") > 0) { Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, "Later periods") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            SingleChoiceSegmentedButtonRow(Modifier.weight(1f)) {
                listOf("Quarterly", "Annual").forEachIndexed { i, t ->
                    SegmentedButton(selected = annual == (i == 1), onClick = { annual = i == 1; shift = 0 }, shape = SegmentedButtonDefaults.itemShape(i, 2)) { Text(t, fontSize = 13.sp) }
                }
            }
            val bases = m?.optJSONArray("bases") ?: JSONArray()
            if (bases.length() > 1) {
                SingleChoiceSegmentedButtonRow(Modifier.weight(1f)) {
                    for (i in 0 until bases.length()) {
                        SegmentedButton(selected = m?.optInt("basis") == i, onClick = { basis = i; shift = 0 }, shape = SegmentedButtonDefaults.itemShape(i, bases.length())) { Text(bases.getString(i), fontSize = 13.sp) }
                    }
                }
            }
        }
        if (m != null && m.optBoolean("showEstimate")) {
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                Text("■ Reported", color = finColor("#2962FF"), style = MaterialTheme.typography.labelSmall)
                Text("■ Estimate", color = finColor("#B2B5BE"), style = MaterialTheme.typography.labelSmall)
            }
        }
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val w = (constraints.maxWidth / density).toInt()
            LaunchedEffect(w) { width = w }
            if (m != null) Ops(m.optString("ops"), 210) else Spacer(Modifier.height(210.dp))
        }
        if (m != null) {
            val groups = m.optJSONArray("groups") ?: JSONArray()
            val rows = mutableListOf("Reported" to "reportedText")
            if (m.optBoolean("showEstimate")) rows += "Estimate" to "estimateText"
            if (m.optBoolean("showSurprise")) rows += "Surprise" to "surpriseText"
            for ((title, key) in rows) {
                Row(Modifier.fillMaxWidth()) {
                    for (i in 0 until groups.length()) {
                        val g = groups.getJSONObject(i)
                        val t = if (g.isNull(key)) "—" else g.getString(key)
                        val c = when {
                            key == "surpriseText" && !g.isNull("surprise") -> finColor(if (g.getDouble("surprise") >= 0) "#089981" else "#F23645")
                            key == "reportedText" && !g.isNull(key) -> MaterialTheme.colorScheme.onSurface
                            else -> MaterialTheme.colorScheme.onSurfaceVariant
                        }
                        Text(t, Modifier.weight(1f), color = c, fontSize = 11.sp, textAlign = TextAlign.Center, maxLines = 1)
                    }
                    Text(title, Modifier.width(58.dp).padding(start = 4.dp), fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
            }
            if (!m.isNull("note")) Text(m.optString("note"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
