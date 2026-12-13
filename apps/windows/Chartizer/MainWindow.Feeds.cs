using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace Chartizer;

/// <summary>The crypto Feed menu (CryptoFeedMenu.swift): where a crypto chart's prices come from. Default (the symbol's
/// own exchange, with older daily history from the exchange that goes back furthest) or one exchange's spot market or
/// perpetual (Coinbase, Kraken, Binance, OKX). Saved in prefs.json ("crypto.feeds"), as on the Mac. The button shows
/// only for crypto symbols.</summary>
public sealed partial class MainWindow
{
    private readonly Button feedButton = new() { Content = "Feed", Visibility = Visibility.Collapsed };

    private static string CryptoCacheDir => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Chartizer");

    private void InitFeeds()
    {
        var prefs = File.Exists(PrefsPath) ? File.ReadAllText(PrefsPath) : "";
        Call(new JsonObject { ["fn"] = "cryptoFeedsLoad", ["prefs"] = prefs, ["cacheDir"] = CryptoCacheDir });
        ToolTipService.SetToolTip(feedButton, "Where the prices come from. Pick an exchange, spot or perpetual; Default joins older daily history from the exchange that goes back furthest.");
        feedButton.Click += async (_, _) => await ShowFeedMenu();
        if (CompareButton.Parent is Panel p) p.Children.Insert(p.Children.IndexOf(CompareButton) + 1, feedButton);
    }

    private void SyncFeedButton()
    {
        feedButton.Visibility = IsCrypto(Native.Symbol(chart)) ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>Crypto: what the core calls a crypto symbol (search kind), with no network.</summary>
    private static bool IsCrypto(string symbol)
    {
        var s = symbol.ToUpperInvariant();
        if (s.EndsWith(".P")) s = s[..^2];
        var colon = s.IndexOf(':');
        var exch = colon > 0 ? s[..colon] : "";
        var body = colon > 0 ? s[(colon + 1)..] : s;
        string[] quotes = { "USD", "USDT", "USDC", "EUR", "BTC" };
        if (body.Contains('-')) { var p = body.Split('-'); return p.Length == 2 && quotes.Contains(p[1]); }
        string[] exchanges = { "COINBASE", "BINANCE", "BINANCEUS", "KRAKEN", "BITSTAMP", "GEMINI", "CRYPTO", "BITFINEX", "OKX", "BYBIT", "KUCOIN", "MEXC", "GATEIO", "BITGET", "HTX", "CRYPTOCOM", "HYPERLIQUID" };
        return exchanges.Contains(exch) && quotes.Any(q => body.EndsWith(q) && body.Length > q.Length);
    }

    private async Task ShowFeedMenu()
    {
        var sym = Native.Symbol(chart);
        var menu = await Task.Run(() => Call(new { fn = "cryptoFeeds", symbol = sym }));
        if (menu is not JsonObject m) return;
        var fly = new MenuFlyout { Placement = FlyoutPlacementMode.Bottom };
        var current = (string?)m["current"];
        var def = new RadioMenuFlyoutItem { Text = $"Default: {(string?)m["default"] ?? "first exchange that lists it"}, longest history", IsChecked = current == null, GroupName = "feed" };
        def.Click += (_, _) => SetFeed(sym, null);
        fly.Items.Add(def);
        foreach (var (key, title) in new[] { ("spot", "Spot"), ("perp", "Perpetual futures") })
        {
            var items = m[key]?.AsArray();
            if (items == null || items.Count == 0) continue;
            fly.Items.Add(new MenuFlyoutSeparator());
            fly.Items.Add(new MenuFlyoutItem { Text = title, IsEnabled = false });
            foreach (var it in items)
            {
                var feed = (string?)it!["symbol"] ?? "";
                var item = new RadioMenuFlyoutItem { Text = (string?)it["label"] ?? feed, IsChecked = current == feed, GroupName = "feed" };
                item.Click += (_, _) => SetFeed(sym, feed);
                fly.Items.Add(item);
            }
        }
        if ((string?)m["source"] is { } src) feedButton.Content = src;
        fly.ShowAt(feedButton);
    }

    private void SetFeed(string symbol, string? feed)
    {
        var prefs = File.Exists(PrefsPath) ? File.ReadAllText(PrefsPath) : "";
        if (Call(new JsonObject { ["fn"] = "cryptoFeedSet", ["prefs"] = prefs, ["symbol"] = symbol, ["feed"] = feed }) is JsonValue v && v.GetValue<string>() is { } next)
        {
            Directory.CreateDirectory(ConfigDir);
            File.WriteAllText(PrefsPath, next);
        }
        feedButton.Content = "Feed";
        Load(null, null);
    }
}
