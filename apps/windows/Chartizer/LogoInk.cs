namespace Chartizer;

/// <summary>How a ticker logo reads against the disc behind it (the rule of the Mac's and iPhone's Logos.swift and
/// Android's LogoInk.kt): dark or light marks on transparency, something in between, or an opaque image (its own
/// background). QQQ's logo, white marks on transparency, vanished on the light theme's white disc.</summary>
internal enum LogoInk { Dark, Light, Mixed, Opaque }

internal static class LogoInks
{
    /// <summary>Classifies premultiplied BGRA pixels (as BitmapDecoder gives them with BitmapAlphaMode.Premultiplied);
    /// 24 × 24 is plenty.</summary>
    internal static LogoInk Classify(byte[] bgra)
    {
        double lum = 0, weight = 0;
        var transparent = 0;
        var count = bgra.Length / 4;
        for (var i = 0; i < count * 4; i += 4)
        {
            var a = bgra[i + 3] / 255.0;
            if (a < 0.1) { transparent++; continue; }
            var b = bgra[i] / 255.0 / a;
            var g = bgra[i + 1] / 255.0 / a;
            var r = bgra[i + 2] / 255.0 / a;
            lum += (0.2126 * r + 0.7152 * g + 0.0722 * b) * a;
            weight += a;
        }
        if (transparent < count / 10) return LogoInk.Opaque;
        if (weight <= 0) return LogoInk.Mixed;
        var l = lum / weight;
        return l < 0.4 ? LogoInk.Dark : l > 0.8 ? LogoInk.Light : LogoInk.Mixed;
    }

    /// <summary>The disc behind a logo as (alpha, red, green, blue). Light themes: white, unless the ink is light (dark
    /// grey #424242). Dark themes: no white disc, unless the logo is dark ink (or opaque), which would vanish; that
    /// keeps a softer light disc (white at 85 %); the rest a faint one (white at 8 %).</summary>
    internal static (byte A, byte R, byte G, byte B) Disc(bool dark, LogoInk ink) =>
        !dark ? (ink == LogoInk.Light ? ((byte)255, (byte)66, (byte)66, (byte)66) : ((byte)255, (byte)255, (byte)255, (byte)255))
        : ink is LogoInk.Dark or LogoInk.Opaque ? ((byte)217, (byte)255, (byte)255, (byte)255) : ((byte)20, (byte)255, (byte)255, (byte)255);
}
