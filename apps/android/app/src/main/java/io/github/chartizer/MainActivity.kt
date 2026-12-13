package io.github.chartizer

import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.CandlestickChart
import androidx.compose.material.icons.filled.Functions
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.util.UUID

data class Row(val symbol: String, val name: String, val section: Boolean)

/** One chart (a core session handle) and the app's state around it. */
class ChartModel(dark: Boolean, private val filesDir: File) {
    val handle = Core.lib.cz_chart_new(if (dark) 1 else 0)
    val lock = Mutex()
    var version by mutableIntStateOf(0)
    var legend by mutableStateOf("")
    var error by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)
    /** Follows the system; applied on every draw so a change during a load isn't lost. */
    var dark by mutableStateOf(false)
    var interval by mutableStateOf("W")
    var studies by mutableStateOf(setOf<String>())
    var quotes by mutableStateOf(mapOf<String, Pair<Double, Double>>())
    val intervals: List<String>
    val types: List<String>
    val studyList: List<Pair<String, String>>
    val rows: List<Row>

    init {
        val cat = JSONObject(Core.take(Core.lib.cz_catalog()) ?: "{}")
        intervals = cat.getJSONArray("intervals").let { a -> List(a.length()) { a.getString(it) } }
        types = cat.getJSONArray("types").let { a -> List(a.length()) { a.getString(it) } }
        studyList = cat.getJSONArray("studies").let { a -> List(a.length()) { a.getJSONArray(it).let { p -> p.getString(0) to p.getString(1) } } }
        val f = File(filesDir, "watchlists.json")
        val stored = if (f.exists()) f.readText() else ""
        val json = Core.take(Core.lib.cz_watchlists(stored, UUID.randomUUID().toString().replace("-", ""))) ?: ""
        if (stored.isEmpty()) f.writeText(json)
        val doc = JSONObject(json)
        val lists = doc.getJSONArray("watchlists")
        val sel = doc.optString("selectedListID")
        var list = lists.getJSONObject(0)
        for (i in 0 until lists.length()) if (lists.getJSONObject(i).getString("id") == sel) list = lists.getJSONObject(i)
        val syms = list.getJSONArray("symbols")
        rows = List(syms.length()) { i ->
            val s = syms.getString(i)
            if (s.startsWith("###")) Row("", s.drop(3), true) else Row(s, Core.take(Core.lib.cz_display(s)) ?: s, false)
        }
    }

    fun refresh() {
        if (!lock.tryLock()) return
        try { legend = Core.take(Core.lib.cz_chart_legend(handle)) ?: "" } finally { lock.unlock() }
        version++
    }

    /** Runs `f` on the chart unless a load is using it (the handle isn't thread-safe), then redraws. */
    fun edit(f: (com.sun.jna.Pointer) -> Unit) {
        if (!lock.tryLock()) return
        try { f(handle) } finally { lock.unlock() }
        refresh()
    }

    suspend fun load(symbol: String?, iv: String?, demo: Boolean) {
        loading = true
        if (iv != null) interval = iv
        val err = withContext(Dispatchers.IO) { lock.withLock { Core.take(Core.lib.cz_chart_load(handle, symbol ?: "", iv ?: "", if (demo) 1 else 0)) } }
        error = err
        loading = false
        refresh()
    }

    suspend fun refreshQuotes() {
        val syms = rows.filter { !it.section }.joinToString(",") { it.symbol }
        val json = withContext(Dispatchers.IO) { Core.take(Core.lib.cz_quotes(syms)) } ?: return
        val o = JSONObject(json)
        quotes = o.keys().asSequence().associateWith { k -> o.getJSONArray(k).let { it.getDouble(0) to it.getDouble(1) } }
    }

    fun chooseStudies(s: Set<String>) {
        studies = s
        edit { Core.lib.cz_chart_set_studies(it, s.joinToString(",")) }
    }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val extra = { k: String -> intent.getStringExtra(k)?.takeIf { it.isNotEmpty() } }
        setContent {
            val dark = extra("dark") != null || isSystemInDarkTheme()
            val ctx = LocalContext.current
            val scheme = when {
                Build.VERSION.SDK_INT >= 31 -> if (dark) dynamicDarkColorScheme(ctx) else dynamicLightColorScheme(ctx)
                dark -> darkColorScheme()
                else -> lightColorScheme()
            }
            MaterialTheme(colorScheme = scheme) {
                val model = remember { ChartModel(dark, ctx.filesDir) }
                model.dark = dark
                LaunchedEffect(dark) { android.util.Log.i("Chartizer", "dark mode: $dark") }
                App(model, extra)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun App(model: ChartModel, extra: (String) -> String?) {
    val scope = rememberCoroutineScope()
    var tab by remember { mutableIntStateOf(if (extra("tab") == "watchlist") 0 else 1) }
    val demo = extra("demo") != null
    LaunchedEffect(Unit) {
        extra("studies")?.let { s -> model.chooseStudies(s.split(",").map { it.trim().uppercase() }.toSet()) }
        extra("hover")?.split(",")?.mapNotNull { it.trim().toDoubleOrNull() }?.takeIf { it.size == 2 }?.let {
            Core.lib.cz_chart_hover(model.handle, it[0], it[1])
        }
        model.load(extra("symbol") ?: "SPY", extra("interval") ?: "W", demo)
        if (model.error != null && extra("demo_fallback") != null) model.load(null, null, true)
    }
    LaunchedEffect(Unit) {
        if (demo) return@LaunchedEffect
        while (true) { model.refreshQuotes(); delay(30_000) }
    }
    Scaffold(
        bottomBar = {
            NavigationBar {
                NavigationBarItem(selected = tab == 0, onClick = { tab = 0 }, icon = { Icon(Icons.AutoMirrored.Filled.List, null) }, label = { Text("Watchlist") })
                NavigationBarItem(selected = tab == 1, onClick = { tab = 1 }, icon = { Icon(Icons.Filled.CandlestickChart, null) }, label = { Text("Chart") })
            }
        },
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            if (tab == 0) WatchlistScreen(model) { sym -> tab = 1; scope.launch { model.load(sym, null, demo) } }
            else ChartScreen(model, demo)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WatchlistScreen(model: ChartModel, open: (String) -> Unit) {
    Column {
        TopAppBar(title = { Text("Watchlist") }, windowInsets = WindowInsets(0, 0, 0, 0))
        LazyColumn(Modifier.fillMaxSize()) {
            items(model.rows) { r ->
                if (r.section) {
                    Text(r.name, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp))
                } else {
                    val q = model.quotes[r.symbol]
                    ListItem(
                        headlineContent = { Text(r.name, fontWeight = FontWeight.SemiBold) },
                        trailingContent = {
                            if (q != null) {
                                val pc = if (q.second != 0.0) (q.first - q.second) / q.second * 100 else 0.0
                                val up = pc >= 0
                                Column(horizontalAlignment = Alignment.End) {
                                    Text(Core.take(Core.lib.cz_format_price(q.first)) ?: "", fontFamily = FontFamily.Monospace)
                                    Surface(color = if (up) Color(0xFF089981) else Color(0xFFF23645), shape = MaterialTheme.shapes.small) {
                                        Text("%+.2f%%".format(pc), color = Color.White, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp))
                                    }
                                }
                            }
                        },
                        modifier = Modifier.clickable { open(r.symbol) },
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ChartScreen(model: ChartModel, demo: Boolean) {
    val scope = rememberCoroutineScope()
    var query by remember { mutableStateOf("") }
    var typeMenu by remember { mutableStateOf(false) }
    var studySheet by remember { mutableStateOf(false) }
    var log by remember { mutableStateOf(false) }
    var pct by remember { mutableStateOf(false) }
    val density = LocalDensity.current.density
    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            windowInsets = WindowInsets(0, 0, 0, 0),
            title = {
                OutlinedTextField(
                    value = query, onValueChange = { query = it }, singleLine = true,
                    placeholder = { Text("Symbol") }, leadingIcon = { Icon(Icons.Filled.Search, null) },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { val s = query.trim(); if (s.isNotEmpty()) { query = ""; scope.launch { model.load(s, null, demo) } } }),
                    shape = MaterialTheme.shapes.extraLarge,
                    modifier = Modifier.fillMaxWidth().padding(end = 8.dp).height(52.dp),
                )
            },
            actions = {
                Box {
                    IconButton(onClick = { typeMenu = true }) { Icon(Icons.Filled.CandlestickChart, "Chart type") }
                    DropdownMenu(expanded = typeMenu, onDismissRequest = { typeMenu = false }) {
                        model.types.forEachIndexed { i, t ->
                            DropdownMenuItem(text = { Text(t) }, onClick = { typeMenu = false; model.edit { Core.lib.cz_chart_set_type(it, i) } })
                        }
                    }
                }
                IconButton(onClick = { studySheet = true }) { Icon(Icons.Filled.Functions, "Indicators") }
            },
        )
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            model.intervals.forEach { iv ->
                FilterChip(selected = model.interval == iv, onClick = { scope.launch { model.load(null, iv, demo) } }, label = { Text(iv) })
            }
            FilterChip(selected = log, onClick = { log = !log; model.edit { Core.lib.cz_chart_set_scale(it, if (log) 1 else 0, if (pct) 1 else 0) } }, label = { Text("log") })
            FilterChip(selected = pct, onClick = { pct = !pct; model.edit { Core.lib.cz_chart_set_scale(it, if (log) 1 else 0, if (pct) 1 else 0) } }, label = { Text("%") })
        }
        Text(model.legend, style = MaterialTheme.typography.bodySmall, maxLines = 1,
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
        Box(Modifier.fillMaxSize().padding(horizontal = 8.dp).padding(bottom = 8.dp)) {
            Surface(shape = MaterialTheme.shapes.large, tonalElevation = 1.dp, modifier = Modifier.fillMaxSize()) {
                Canvas(
                    Modifier.fillMaxSize()
                        .pointerInput(Unit) {
                            detectTransformGestures { _, pan, zoom, _ ->
                                model.edit {
                                    Core.lib.cz_chart_pan(it, (pan.x / density).toDouble())
                                    if (zoom != 1f) Core.lib.cz_chart_zoom(it, (1.0 / zoom))
                                }
                            }
                        }
                        .pointerInput(Unit) {
                            detectTapGestures(
                                onDoubleTap = { model.edit { Core.lib.cz_chart_reset_view(it) } },
                                onTap = { model.edit { Core.lib.cz_chart_hover(it, -1.0, -1.0) } },
                                onLongPress = { p -> model.edit { Core.lib.cz_chart_hover(it, (p.x / density).toDouble(), (p.y / density).toDouble()) } },
                            )
                        }
                        .pointerInput(Unit) {
                            detectDragGesturesAfterLongPress { change, _ ->
                                model.edit { Core.lib.cz_chart_hover(it, (change.position.x / density).toDouble(), (change.position.y / density).toDouble()) }
                            }
                        }
                ) {
                    if (model.version < 0) return@Canvas // redraw when the chart changes
                    val w = size.width / density
                    val h = size.height / density
                    val json = if (model.lock.tryLock()) {
                        try {
                            Core.lib.cz_chart_set_dark(model.handle, if (model.dark) 1 else 0)
                            Core.take(Core.lib.cz_chart_render(model.handle, w.toDouble(), h.toDouble()))
                        } finally { model.lock.unlock() }
                    } else null
                    if (json != null) ChartPainter.paint(drawContext.canvas.nativeCanvas, json, density)
                }
            }
            if (model.loading) LinearProgressIndicator(Modifier.fillMaxWidth().align(Alignment.TopCenter))
            model.error?.let { e ->
                Snackbar(Modifier.align(Alignment.BottomCenter).padding(12.dp)) { Text(e) }
            }
        }
    }
    if (studySheet) {
        ModalBottomSheet(onDismissRequest = { studySheet = false }) {
            Text("Indicators", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
            FlowRow(Modifier.padding(horizontal = 16.dp).padding(bottom = 32.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                model.studyList.forEach { (short, name) ->
                    val on = short.uppercase() in model.studies
                    FilterChip(selected = on, onClick = {
                        model.chooseStudies(if (on) model.studies - short.uppercase() else model.studies + short.uppercase())
                    }, label = { Text(name) })
                }
            }
        }
    }
}
