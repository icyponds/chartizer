package io.github.chartizer

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import org.json.JSONObject

// Chart style settings (ChartTypes.swift ChartStyleSettings), from the chart type menu's "Style settings…": the
// extended-hours shading's color and opacity (prefs.json "chart.extHoursColor", "chart.extHoursOpacity"; an empty
// color is the theme's), with Reset to defaults.

/** A shipped default (Defaults.swift's value, from the core's prefs::shipped), found by its key at any depth. */
fun shipped(key: String): Any? {
    fun find(o: Any?): Any? = when (o) {
        is JSONObject -> if (o.has(key)) o.get(key) else o.keys().asSequence().firstNotNullOfOrNull { find(o.get(it)) }
        is org.json.JSONArray -> null
        else -> null
    }
    return find(call(JSONObject().put("fn", "swift.prefsDefaults"))?.let { runCatching { JSONObject(it) }.getOrNull() })
}

@Composable
private fun PercentSlider(title: String, value: Float, range: ClosedFloatingPointRange<Float>, steps: Int = 0, text: String, onValue: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, maxLines = 1, modifier = Modifier.widthIn(min = 110.dp))
        Slider(value, onValue, valueRange = range, steps = steps, modifier = Modifier.weight(1f).padding(horizontal = 8.dp))
        Text(text, fontFamily = FontFamily.Monospace, modifier = Modifier.width(48.dp))
    }
}

/** Color and opacity of the pre/post-market and overnight shading (ExtendedHoursSettings). */
@Composable
fun ExtendedHoursSettings(model: ChartModel) {
    val p = model.prefs
    val color = p.optString("chart.extHoursColor")
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Extended hours", modifier = Modifier.weight(1f))
        if (color.isNotEmpty()) TextButton(onClick = { model.setPref(JSONObject().put("chart.extHoursColor", "")) }) { Text("Theme color") }
        else Text("Theme color", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(end = 10.dp))
        ColorChoicePublic(color.ifEmpty { null }) { model.setPref(JSONObject().put("chart.extHoursColor", it)) }
    }
    val o = p.optDouble("chart.extHoursOpacity", 8.0).toFloat()
    PercentSlider("Opacity", o, 0f..40f, steps = 39, text = "${o.toInt()}%") { model.setPref(JSONObject().put("chart.extHoursOpacity", Math.round(it))) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChartStyleSheet(model: ChartModel, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Chart style", style = MaterialTheme.typography.titleLarge)
            ExtendedHoursSettings(model)
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
                TextButton(onClick = {
                    model.setPref(JSONObject().put("chart.extHoursColor", shipped("extHoursColor") ?: "").put("chart.extHoursOpacity", shipped("extHoursOpacity") ?: 8.0))
                }) { Text("Reset to defaults") }
            }
        }
    }
}
