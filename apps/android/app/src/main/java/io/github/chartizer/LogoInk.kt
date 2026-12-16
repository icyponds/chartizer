package io.github.chartizer

// How a ticker logo reads against the disc behind it (Logos.kt), in plain Kotlin so the unit tests reach it
// (app/src/test). A logo drawn in white on transparency (Invesco's QQQ) vanished on the light themes' white disc.

/** A logo's ink: dark or light marks on transparency, something in between, or an opaque image (its own background). */
enum class LogoInk { DARK, LIGHT, MIXED, OPAQUE }

/** Classifies a logo from its pixels, ARGB as `Bitmap.getPixel` packs them (not premultiplied); 24 × 24 is plenty. */
fun logoInk(argb: IntArray): LogoInk {
    var lum = 0.0
    var weight = 0.0
    var transparent = 0
    for (c in argb) {
        val a = (c ushr 24 and 0xFF) / 255.0
        if (a < 0.1) { transparent++; continue }
        val r = (c shr 16 and 0xFF) / 255.0
        val g = (c shr 8 and 0xFF) / 255.0
        val b = (c and 0xFF) / 255.0
        lum += (0.2126 * r + 0.7152 * g + 0.0722 * b) * a
        weight += a
    }
    if (transparent < argb.size / 10) return LogoInk.OPAQUE
    if (weight <= 0) return LogoInk.MIXED
    val l = lum / weight
    return when {
        l < 0.4 -> LogoInk.DARK
        l > 0.8 -> LogoInk.LIGHT
        else -> LogoInk.MIXED
    }
}

/** White. */
const val DISC_WHITE: Int = -0x1
/** White at 85 %: dark ink (or an opaque logo) on a dark theme. */
const val DISC_SOFT_WHITE: Int = 0xD9FFFFFF.toInt()
/** White at 8 %: the rest on a dark theme. */
const val DISC_FAINT: Int = 0x14FFFFFF
/** Dark grey: light ink on a light theme, which a white disc would hide. */
const val DISC_DARK: Int = 0xFF424242.toInt()

/** The disc behind a logo, ARGB. Light themes: white, unless the ink is light. Dark themes: no white disc, unless the
 *  logo is dark ink (or opaque), which would vanish; that keeps a softer light disc. */
fun logoDisc(darkTheme: Boolean, ink: LogoInk): Int = when {
    !darkTheme -> if (ink == LogoInk.LIGHT) DISC_DARK else DISC_WHITE
    ink == LogoInk.DARK || ink == LogoInk.OPAQUE -> DISC_SOFT_WHITE
    else -> DISC_FAINT
}
