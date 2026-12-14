package io.github.chartizer

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import kotlinx.coroutines.delay
import org.json.JSONObject
import java.io.File

// The user's own files (watchlists, layouts, chart.json, prefs.json, portfolios, strategies, themes, the grid) go
// through the core's one rule (chartizer_core::userfile): a file that doesn't read is moved aside next to itself
// (<name>-damaged-<date and time>.json), never written over, and the user is told; saves are whole (a temporary file
// renamed over the old one). The same rule runs on the Mac, iPhone, Linux and Windows.

/** The file's text; null when it is missing, or didn't read and was moved aside. */
fun readUser(f: File): String? =
    call(JSONObject().put("fn", "swift.userFileRead").put("path", f.path))?.let { runCatching { JSONObject(it) }.getOrNull() }
        ?.takeIf { it.has("text") }?.getString("text")

/** Saves the file whole; a failure is told through the notices. */
fun writeUser(f: File, text: String) {
    call(JSONObject().put("fn", "swift.userFileSave").put("path", f.path).put("text", text))
}

/** Shows the notices (a damaged file moved aside, a save that failed) in a dialog, checked every two seconds. */
@Composable
fun FileNotices() {
    var shown by remember { mutableStateOf(listOf<String>()) }
    LaunchedEffect(Unit) {
        while (true) {
            val a = call(JSONObject().put("fn", "swift.userFileNotices"))?.let { runCatching { JSONObject(it).getJSONArray("notices") }.getOrNull() }
            if (a != null && a.length() > 0) shown = shown + List(a.length()) { a.getString(it) }
            delay(2000)
        }
    }
    if (shown.isNotEmpty()) {
        AlertDialog(
            onDismissRequest = { shown = emptyList() },
            confirmButton = { TextButton(onClick = { shown = emptyList() }) { Text("OK") } },
            title = { Text("Your files") },
            text = { Text(shown.joinToString("\n\n")) },
        )
    }
}
