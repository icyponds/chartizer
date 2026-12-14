package io.github.chartizer

import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.History
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

// A typed date with a calendar and quick dates (DateField.swift): type it in the locale's or a common written form,
// pick it from the calendar, or take a preset (start of this year, 1, 3, 5 or 10 years ago). Days only.

/** (short label, date, menu title), as DateField.presetList: the core's list (datePresets) in the device's zone. */
fun datePresets(): List<Triple<String, LocalDate, String>> {
    val zone = ZoneId.systemDefault()
    val list = call(org.json.JSONObject().put("fn", "datePresets").put("zone", zone.id).put("offset", zone.rules.getOffset(Instant.now()).totalSeconds))
        ?.let { runCatching { org.json.JSONArray(it) }.getOrNull() } ?: return emptyList()
    return (0 until list.length()).mapNotNull { i -> list.optJSONObject(i) }.map {
        Triple(it.optString("short"), Instant.ofEpochSecond(it.optLong("date")).atZone(zone).toLocalDate(), it.optString("title"))
    }
}

private val locale get() = Locale.getDefault()

fun formatDate(d: LocalDate): String = d.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale))

/** The locale's short, medium and long forms, ISO, and common written ones; null when it isn't a date. */
fun parseDate(raw: String): LocalDate? {
    val s = raw.trim().replace("  ", " ")
    if (s.isEmpty()) return null
    val tries = FormatStyle.values().filter { it != FormatStyle.FULL }.map { DateTimeFormatter.ofLocalizedDate(it).withLocale(locale) } +
        listOf("yyyy-MM-dd", "yyyy/MM/dd", "yyyyMMdd", "M/d/yyyy", "M/d/yy", "d.M.yyyy", "d.M.yy", "MMM d yyyy", "MMM d, yyyy", "MMMM d yyyy",
            "MMMM d, yyyy", "d MMM yyyy", "d MMM yy", "d MMMM yyyy", "MMM d yy").map { DateTimeFormatter.ofPattern(it, Locale.US) }
    for (f in tries) {
        val d = runCatching { LocalDate.parse(s, f) }.getOrNull() ?: continue
        if (d.year in 1900..2200) return d
    }
    return null
}

/** A date field: text, calendar and quick dates. `max` is the latest date allowed (today by default). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DateField(label: String, date: LocalDate, modifier: Modifier = Modifier, max: LocalDate = LocalDate.now(), presets: Boolean = true, onPick: (LocalDate) -> Unit) {
    var text by remember(date) { mutableStateOf(formatDate(date)) }
    var invalid by remember { mutableStateOf(false) }
    var calendar by remember { mutableStateOf(false) }
    var quick by remember { mutableStateOf(false) }
    fun set(d: LocalDate) {
        val c = if (d.isAfter(max)) max else d
        text = formatDate(c); invalid = false
        onPick(c)
    }
    Row(modifier, verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
        OutlinedTextField(
            text, { text = it; invalid = false; parseDate(it)?.let { d -> if (!d.isAfter(max)) onPick(d) } },
            label = { Text(label) }, singleLine = true, isError = invalid || (text.isNotBlank() && parseDate(text) == null),
            supportingText = if (text.isNotBlank() && parseDate(text) == null) { { Text("Not a date: try 2024-01-15 or Jan 15 2024") } } else null,
            modifier = Modifier.weight(1f),
        )
        IconButton(onClick = { calendar = true }) { Icon(Icons.Filled.CalendarMonth, "Calendar") }
        if (presets) Box {
            IconButton(onClick = { quick = true }) { Icon(Icons.Filled.History, "Quick dates") }
            DropdownMenu(expanded = quick, onDismissRequest = { quick = false }) {
                datePresets().forEach { (_, d, title) -> DropdownMenuItem(text = { Text(title) }, onClick = { quick = false; set(d) }) }
            }
        }
    }
    if (calendar) {
        val state = rememberDatePickerState(
            initialSelectedDateMillis = date.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
            selectableDates = object : SelectableDates {
                override fun isSelectableDate(utcTimeMillis: Long) = !Instant.ofEpochMilli(utcTimeMillis).atZone(ZoneOffset.UTC).toLocalDate().isAfter(max)
            },
        )
        DatePickerDialog(
            onDismissRequest = { calendar = false },
            confirmButton = {
                TextButton(onClick = {
                    calendar = false
                    state.selectedDateMillis?.let { set(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()) }
                }) { Text("OK") }
            },
            dismissButton = { TextButton(onClick = { calendar = false }) { Text("Cancel") } },
        ) {
            DatePicker(state)
            if (presets) Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                datePresets().forEach { (short, d, _) -> AssistChip(onClick = { calendar = false; set(d) }, label = { Text(short) }) }
            }
        }
    }
}

/** Seconds since 1970 of a day's start on this device (as the Mac's Calendar.current.startOfDay). */
fun LocalDate.startSeconds(): Long = atStartOfDay(ZoneId.systemDefault()).toEpochSecond()

fun localDateOf(seconds: Double): LocalDate = Instant.ofEpochSecond(seconds.toLong()).atZone(ZoneId.systemDefault()).toLocalDate()

