package io.github.chartizer

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import org.json.JSONArray
import org.json.JSONObject

/** Swatches for indicator and moving-average colors (Android has no system color picker). */
private val PALETTE = listOf(
    "#2962FF", "#00BCD4", "#089981", "#4CAF50", "#8BC34A", "#FFEB3B", "#FF9800", "#F23645",
    "#E91E63", "#9C27B0", "#673AB7", "#795548", "#9E9E9E", "#607D8B", "#212121", "#FFFFFF",
)

private fun parse(hex: String?): Color = runCatching { Color(android.graphics.Color.parseColor((hex ?: "#000000").take(7))) }.getOrDefault(Color.Black)

@Composable
private fun ColorChoice(hex: String?, onPick: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Box(Modifier.size(28.dp).clip(CircleShape).background(parse(hex)).border(1.dp, MaterialTheme.colorScheme.outline, CircleShape).clickable { open = true })
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            PALETTE.chunked(4).forEach { row ->
                Row(Modifier.padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    row.forEach { c ->
                        val sel = c.equals(hex?.take(7), ignoreCase = true)
                        Box(Modifier.size(36.dp).clip(CircleShape).background(parse(c))
                            .border(if (sel) 3.dp else 1.dp, if (sel) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant, CircleShape)
                            .clickable { open = false; onPick(c) })
                    }
                }
            }
        }
    }
}

@Composable
fun ColorChoicePublic(hex: String?, onPick: (String) -> Unit) = ColorChoice(hex, onPick)

/** A number field that reports valid values as they're typed. */
@Composable
private fun NumberField(label: String, value: Double, integer: Boolean, modifier: Modifier = Modifier, allowNegative: Boolean = false, onValue: (Double) -> Unit) {
    var text by remember(value) { mutableStateOf(if (integer) value.toLong().toString() else value.toString()) }
    OutlinedTextField(
        value = text, singleLine = true, label = { Text(label) }, modifier = modifier,
        keyboardOptions = KeyboardOptions(keyboardType = if (integer) KeyboardType.Number else KeyboardType.Decimal),
        isError = text.toDoubleOrNull()?.let { !allowNegative && it <= 0 } ?: true,
        onValueChange = { t -> text = t; t.toDoubleOrNull()?.takeIf { allowNegative || it > 0 }?.let { onValue(if (integer) Math.round(it).toDouble() else it) } },
    )
}

/** Indicator settings and the moving-average editor; edits are core commands, saved to chart.json. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChartSettingsSheet(model: ChartModel, initialPage: Int, onDismiss: () -> Unit) {
    var page by remember { mutableIntStateOf(initialPage) }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        PrimaryTabRow(selectedTabIndex = page) {
            Tab(selected = page == 0, onClick = { page = 0 }, text = { Text("Indicators") })
            Tab(selected = page == 1, onClick = { page = 1 }, text = { Text("Moving averages") })
        }
        Box(Modifier.fillMaxWidth().heightIn(min = 420.dp)) {
            if (page == 0) StudiesPage(model) else AveragesPage(model)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StudiesPage(model: ChartModel) {
    val list = model.studyInfo
    if (list.length() == 0) {
        Text("No indicators on the chart. Add them with the ƒ button; their inputs, colors and sources are set here.",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(24.dp))
        return
    }
    LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        items((0 until list.length()).map { list.getJSONObject(it) }, key = { it.getString("id") }) { st ->
            val id = st.getString("id")
            fun update(vararg kv: Pair<String, Any?>) { model.cmd("updateStudy", "id" to id, *kv); model.afterSettingsChange() }
            ElevatedCard {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(st.getString("kind"), style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                        ColorChoice(st.optString("color")) { update("color" to it) }
                        TextButton(onClick = { update("reset" to true) }) { Text("Reset") }
                        IconButton(onClick = { model.cmd("removeStudy", "id" to id); model.afterSettingsChange() }) { Icon(Icons.Filled.Delete, "Remove indicator") }
                    }
                    val params = st.getJSONArray("params")
                    val values = remember(st.toString()) { DoubleArray(params.length()) { params.getJSONObject(it).getDouble("value") } }
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (i in 0 until params.length()) {
                            val p = params.getJSONObject(i)
                            val integer = p.getDouble("value") % 1 == 0.0 && p.getDouble("default") % 1 == 0.0
                            NumberField(p.getString("name"), values[i], integer, Modifier.width(140.dp)) { v ->
                                values[i] = v
                                model.cmd("updateStudy", "id" to id, "params" to JSONArray(values.toList()))
                                model.refresh()
                                model.cmd("settings")
                            }
                        }
                    }
                    StyleRows(model, st, id)
                    st.optJSONArray("sources")?.let { sources ->
                        Text("Source", style = MaterialTheme.typography.labelLarge)
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            for (i in 0 until sources.length()) {
                                val s = sources.getString(i)
                                FilterChip(selected = st.optString("source") == s, onClick = { update("source" to s) }, label = { Text(s) })
                            }
                        }
                    }
                }
            }
        }
    }
}

/** A labelled dropdown of `options`. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Choice(label: String, value: String, options: List<String>, modifier: Modifier = Modifier.width(150.dp), onPick: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    ExposedDropdownMenuBox(expanded = open, onExpandedChange = { open = it }, modifier = modifier) {
        OutlinedTextField(value = value, onValueChange = {}, readOnly = true, singleLine = true, label = { Text(label) },
            modifier = Modifier.menuAnchor(MenuAnchorType.PrimaryNotEditable))
        ExposedDropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { o -> DropdownMenuItem(text = { Text(o) }, onClick = { open = false; onPick(o) }) }
        }
    }
}

private fun JSONArray.strings() = List(length()) { getString(it) }

/** MA type, offset, precision, each output line (visible, color, width, dashed) and the guide levels. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StyleRows(model: ChartModel, st: JSONObject, id: String) {
    fun send(o: JSONObject) { o.put("cmd", "updateStudy"); o.put("id", id); model.command(o); model.afterSettingsChange() }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        st.optJSONArray("maTypes")?.let { m -> Choice("Moving average", st.optString("maType"), m.strings()) { send(JSONObject().put("maType", it)) } }
        if (!st.isNull("offset")) NumberField("Offset", st.getDouble("offset"), true, Modifier.width(120.dp), allowNegative = true) { send(JSONObject().put("offset", it.toLong())) }
        if (!st.optBoolean("overlay", true)) {
            val opts = listOf("Automatic") + (0..8).map { "$it decimals" }
            Choice("Precision", if (st.isNull("precision")) "Automatic" else "${st.getInt("precision")} decimals", opts) { p ->
                send(JSONObject().put("precision", p.substringBefore(' ').toIntOrNull() ?: JSONObject.NULL))
            }
        }
    }
    val lines = st.optJSONArray("lines") ?: JSONArray()
    for (i in 0 until lines.length()) {
        val l = lines.getJSONObject(i)
        val name = l.getString("name")
        fun line(k: String, v: Any) = send(JSONObject().put("lines", JSONObject().put(name, JSONObject().put(k, v))))
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Switch(checked = !l.optBoolean("hidden"), onCheckedChange = { line("hidden", !it) })
            ColorChoice(l.optString("color")) { line("color", it) }
            Text(name, modifier = Modifier.weight(1f))
            NumberField("Width", l.optDouble("width", 1.2), false, Modifier.width(88.dp)) { line("width", it) }
            if (l.optBoolean("dashable")) FilterChip(selected = l.optBoolean("dashed"), onClick = { line("dashed", !l.optBoolean("dashed")) }, label = { Text("Dashed") })
        }
    }
    st.optJSONArray("levels")?.let { lv ->
        var text by remember(lv.toString()) { mutableStateOf((0 until lv.length()).joinToString(", ") { lv.getDouble(it).toString().removeSuffix(".0") }) }
        OutlinedTextField(value = text, onValueChange = { text = it }, singleLine = true, label = { Text("Levels (comma-separated)") },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text, imeAction = androidx.compose.ui.text.input.ImeAction.Done),
            keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = {
                send(JSONObject().put("levels", JSONArray(text.split(',').mapNotNull { it.trim().toDoubleOrNull() })))
            }), modifier = Modifier.fillMaxWidth())
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = st.optBoolean("showLevels", true), onClick = { send(JSONObject().put("showLevels", !st.optBoolean("showLevels", true))) }, label = { Text("Show levels") })
            FilterChip(selected = st.optBoolean("levelFill"), onClick = { send(JSONObject().put("levelFill", !st.optBoolean("levelFill"))) }, label = { Text("Shade between") })
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AveragesPage(model: ChartModel) {
    val list = model.averages
    fun push(a: JSONArray) { model.cmd("setAverages", "averages" to a); model.afterSettingsChange() }
    fun copy(): JSONArray = JSONArray(list.toString())
    Column {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Drawn on the price chart, in this order.", style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
            TextButton(onClick = { model.cmd("resetAverages"); model.afterSettingsChange() }) { Text("Reset") }
            FilledTonalButton(onClick = { push(copy().put(JSONObject().put("kind", "SMA").put("length", 20).put("colorHex", "#2962FF"))) }) {
                Icon(Icons.Filled.Add, null); Spacer(Modifier.width(4.dp)); Text("Add")
            }
        }
        LazyColumn(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            items((0 until list.length()).map { it to list.getJSONObject(it) }, key = { it.second.optString("id", it.first.toString()) }) { (i, ma) ->
                fun set(k: String, v: Any) = push(copy().also { it.getJSONObject(i).put(k, v) })
                OutlinedCard(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            ColorChoice(ma.optString("colorHex")) { set("colorHex", it) }
                            Choice("Type", ma.getString("kind"), model.maKinds, Modifier.width(120.dp)) { set("kind", it) }
                            NumberField("Length", ma.getDouble("length"), true, Modifier.width(96.dp)) { set("length", it.toLong()) }
                            Spacer(Modifier.weight(1f))
                            IconButton(onClick = { push(copy().also { it.remove(i) }) }) { Icon(Icons.Filled.Delete, "Remove") }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Choice("Source", ma.optString("source", "close"), listOf("close", "open", "high", "low", "hl2", "hlc3", "ohlc4"), Modifier.width(120.dp)) { set("source", it) }
                            NumberField("Offset", ma.optDouble("offset", 0.0), true, Modifier.width(88.dp), allowNegative = true) { set("offset", it.toLong()) }
                            NumberField("Width", ma.optDouble("width", 1.2), false, Modifier.width(80.dp)) { set("width", it) }
                            FilterChip(selected = ma.optBoolean("dashed"), onClick = { set("dashed", !ma.optBoolean("dashed")) }, label = { Text("Dashed") })
                        }
                    }
                }
            }
        }
    }
}
