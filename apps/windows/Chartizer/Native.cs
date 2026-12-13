using System.Runtime.InteropServices;

namespace Chartizer;

/// <summary>The Rust core (core/chartizer-ffi). Strings returned are UTF-8 and freed with cz_free.</summary>
internal static partial class Native
{
    private const string Lib = "chartizer_ffi";

    [LibraryImport(Lib)] private static partial void cz_free(IntPtr p);
    [LibraryImport(Lib)] internal static partial IntPtr cz_chart_new([MarshalAs(UnmanagedType.U1)] bool dark);
    [LibraryImport(Lib)] internal static partial void cz_chart_free(IntPtr h);
    [LibraryImport(Lib)] internal static partial void cz_chart_set_dark(IntPtr h, [MarshalAs(UnmanagedType.U1)] bool dark);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)]
    private static partial IntPtr cz_chart_load(IntPtr h, string symbol, string interval, [MarshalAs(UnmanagedType.U1)] bool demo);
    [LibraryImport(Lib)] internal static partial void cz_chart_set_type(IntPtr h, uint index);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] internal static partial void cz_chart_set_studies(IntPtr h, string shorts);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)]
    internal static partial void cz_chart_toggle_study(IntPtr h, string shortName, [MarshalAs(UnmanagedType.U1)] bool on);
    [LibraryImport(Lib)]
    internal static partial void cz_chart_set_scale(IntPtr h, [MarshalAs(UnmanagedType.U1)] bool log, [MarshalAs(UnmanagedType.U1)] bool percent);
    [LibraryImport(Lib)] internal static partial void cz_chart_pan(IntPtr h, double dx);
    [LibraryImport(Lib)] internal static partial void cz_chart_zoom(IntPtr h, double factor);
    [LibraryImport(Lib)] internal static partial void cz_chart_reset_view(IntPtr h);
    [LibraryImport(Lib)] internal static partial void cz_chart_hover(IntPtr h, double x, double y);
    [LibraryImport(Lib)] private static partial IntPtr cz_chart_legend(IntPtr h);
    [LibraryImport(Lib)] private static partial IntPtr cz_chart_symbol(IntPtr h);
    [LibraryImport(Lib)] private static partial IntPtr cz_chart_interval(IntPtr h);
    [LibraryImport(Lib)] private static partial IntPtr cz_chart_render(IntPtr h, double width, double height);
    [LibraryImport(Lib)] private static partial IntPtr cz_catalog();
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial IntPtr cz_quotes(string symbols);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial IntPtr cz_display(string symbol);
    [LibraryImport(Lib)] private static partial IntPtr cz_format_price(double v);
    [LibraryImport(Lib, StringMarshalling = StringMarshalling.Utf8)] private static partial IntPtr cz_watchlists(string json, string seed);

    private static string? Take(IntPtr p)
    {
        if (p == IntPtr.Zero) return null;
        var s = Marshal.PtrToStringUTF8(p);
        cz_free(p);
        return s;
    }

    internal static string? Load(IntPtr h, string symbol, string interval, bool demo) => Take(cz_chart_load(h, symbol, interval, demo));
    internal static string Legend(IntPtr h) => Take(cz_chart_legend(h)) ?? "";
    internal static string Symbol(IntPtr h) => Take(cz_chart_symbol(h)) ?? "";
    internal static string Interval(IntPtr h) => Take(cz_chart_interval(h)) ?? "";
    internal static string Render(IntPtr h, double w, double hgt) => Take(cz_chart_render(h, w, hgt)) ?? "[]";
    internal static string Catalog() => Take(cz_catalog()) ?? "{}";
    internal static string Quotes(string symbols) => Take(cz_quotes(symbols)) ?? "{}";
    internal static string Display(string symbol) => Take(cz_display(symbol)) ?? symbol;
    internal static string FormatPrice(double v) => Take(cz_format_price(v)) ?? v.ToString("0.00");
    internal static string Watchlists(string json, string seed) => Take(cz_watchlists(json, seed)) ?? "";
}
