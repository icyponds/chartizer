package io.github.chartizer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/** LogoInk.kt: which disc a logo gets, from its pixels (`gradle testDebugUnitTest`, run by apps/android/build.sh). */
class LogoInkTest {
    private val clear = 0x00000000
    private val white = 0xFFFFFFFF.toInt()
    private val black = 0xFF000000.toInt()

    /** 24 × 24 pixels: `ink` in the middle rows, transparent around it (a logo's marks on transparency). */
    private fun marks(ink: Int, rows: Int = 10): IntArray = IntArray(24 * 24) { i -> if (i / 24 in 7 until 7 + rows) ink else clear }

    @Test fun whiteInkOnTransparencyIsLight() {
        // QQQ's logo: white marks on transparency, measured lum 1.0 with 332 of 576 pixels transparent.
        assertEquals(LogoInk.LIGHT, logoInk(marks(white)))
    }

    @Test fun lightInkGetsADarkDiscOnLightThemes() {
        // The bug: a white disc under white ink, so the logo was a blank circle.
        val disc = logoDisc(darkTheme = false, ink = logoInk(marks(white)))
        assertNotEquals(DISC_WHITE, disc)
        assertEquals(DISC_DARK, disc)
    }

    @Test fun otherLogosKeepTheWhiteDiscOnLightThemes() {
        assertEquals(DISC_WHITE, logoDisc(false, logoInk(marks(black))))
        assertEquals(DISC_WHITE, logoDisc(false, logoInk(marks(0xFF2E7D32.toInt()))))
        assertEquals(DISC_WHITE, logoDisc(false, logoInk(IntArray(24 * 24) { white })))
    }

    @Test fun darkThemesAsBefore() {
        assertEquals(LogoInk.DARK, logoInk(marks(black)))
        assertEquals(DISC_SOFT_WHITE, logoDisc(true, LogoInk.DARK))
        // An opaque logo (its own background) keeps the light disc.
        assertEquals(LogoInk.OPAQUE, logoInk(IntArray(24 * 24) { white }))
        assertEquals(DISC_SOFT_WHITE, logoDisc(true, LogoInk.OPAQUE))
        assertEquals(DISC_FAINT, logoDisc(true, LogoInk.LIGHT))
        assertEquals(DISC_FAINT, logoDisc(true, LogoInk.MIXED))
    }

    @Test fun fullyTransparentIsMixed() {
        assertEquals(LogoInk.MIXED, logoInk(IntArray(24 * 24) { clear }))
    }
}
