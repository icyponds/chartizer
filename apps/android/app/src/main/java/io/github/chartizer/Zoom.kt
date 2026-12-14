package io.github.chartizer

import com.sun.jna.Pointer
import org.json.JSONObject

// Each chart's zoom remembered as a candle width (Store.zoomWidth / setZoomWidth): points per bar, so it holds across
// timeframes and restarts. Saved in chart.json's "zoom" ("<chart>|w" and "*|w" for charts without their own; the
// Mac's settings.json key, kept on each device by sync). The core measures and applies it ("candleWidth",
// "setCandleWidth", applied at the next draw).

/** Zooms chart `i` (handle `h`) to its saved candle width, after new bars. */
fun ChartModel.restoreZoom(i: Int, h: Pointer) {
    val w = zoom.optDouble("$i|w").takeIf { !it.isNaN() } ?: zoom.optDouble("*|w").takeIf { !it.isNaN() } ?: return
    commandOn(h, JSONObject().put("cmd", "setCandleWidth").put("width", w))
}

/** Saves the active chart's zoom once a pinch or a reset is over (not restores of a saved one). */
fun ChartModel.saveZoom() {
    val w = cmd("candleWidth")?.let { JSONObject(it).optDouble("width") }?.takeIf { !it.isNaN() && it > 0 } ?: return
    val v = Math.round(w.coerceIn(0.2, 80.0) * 100) / 100.0
    if (zoom.optDouble("$active|w") == v && zoom.optDouble("*|w") == v) return
    zoom.put("$active|w", v).put("*|w", v)
    afterSettingsChange()
}
