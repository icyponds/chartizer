using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chartizer;

/// <summary>Settings sync through a folder the person picks (OneDrive, Dropbox, a network drive…): the same files and
/// format as the Mac app's iCloud Drive/Chartizer folder, so a Mac and this app sharing a folder stay in step. The
/// engine is the core's (cz_call sync*, chartizer-ffi/src/sync_call.rs); this runs it on start, a few seconds after a
/// local save, every two minutes and on Sync now, and reads back what changed. Debug hooks: CHARTIZER_SYNC_DIR (the
/// folder), CHARTIZER_SYNC=1 (on for this run), CHARTIZER_POPUP=sync (Settings scrolled to Sync).</summary>
public sealed partial class MainWindow
{
    private readonly DispatcherTimer syncStampTimer = new() { Interval = TimeSpan.FromSeconds(2) };
    private readonly DispatcherTimer syncTimer = new() { Interval = TimeSpan.FromMinutes(2) };
    private bool syncRunning;
    private string syncStamp = "";
    private string? syncPendingStamp;
    /// <summary>Updates the Sync section of the open Settings dialog.</summary>
    private Action<JsonNode?>? syncShow;
    private bool syncScrollIntoView;

    private static JsonNode? SyncCall(JsonObject req)
    {
        req["localDir"] = ConfigDir;
        return JsonNode.Parse(Native.Call(req.ToJsonString()));
    }

    private void InitSync()
    {
        syncStamp = (string?)SyncCall(new JsonObject { ["fn"] = "syncStamp" })?["stamp"] ?? "";
        // A local save: synced once the files have been still for a tick (2–4 s). The same tick shows the notices of
        // the user's files (ShowFileNotices).
        syncStampTimer.Tick += (_, _) =>
        {
            ShowFileNotices();
            if ((bool?)SyncCall(new JsonObject { ["fn"] = "syncStatus" })?["enabled"] != true) return;
            var now = (string?)SyncCall(new JsonObject { ["fn"] = "syncStamp" })?["stamp"] ?? "";
            if (now == syncStamp) { syncPendingStamp = null; return; }
            if (now == syncPendingStamp) RunSync();
            else syncPendingStamp = now;
        };
        syncStampTimer.Start();
        syncTimer.Tick += (_, _) => RunSync();
        syncTimer.Start();
        RunSync();
    }

    /// <summary>One pass off the UI thread (the folder may be on a network drive), then the changed files read back in.</summary>
    private void RunSync()
    {
        if (syncRunning) return;
        syncRunning = true;
        var req = new JsonObject { ["fn"] = "syncNow", ["localDir"] = ConfigDir }.ToJsonString();
        _ = Task.Run(() => Native.Call(req)).ContinueWith(t => DispatcherQueue.TryEnqueue(() =>
        {
            syncRunning = false;
            JsonNode? r = null;
            try { r = JsonNode.Parse(t.Result); } catch (Exception) { }
            if ((string?)r?["stamp"] is { } s) { syncStamp = s; syncPendingStamp = null; }
            var names = r?["reload"]?.AsArray().Select(n => (string?)n ?? "").ToHashSet() ?? new HashSet<string>();
            ReloadSynced(names);
            syncShow?.Invoke(r);
        }));
    }

    /// <summary>Reads synced files back in after a pass brought changes from another device (Store.reloadSynced).</summary>
    private void ReloadSynced(HashSet<string> names)
    {
        if (names.Count == 0) return;
        if (names.Contains("watchlists.json") && File.Exists(WatchlistPath))
        {
            watchlistJson = Native.Watchlists((ReadUser(WatchlistPath) ?? ""), Convert.ToHexString(Guid.NewGuid().ToByteArray()));
            ShowWatchlist();
            RefreshQuotes();
        }
        if (names.Contains("layouts.json")) layoutsFile = ReadUser(LayoutsPath) ?? "";
        if (names.Contains("portfolios.json")) InitPortfolios();
        if (names.Contains("themes.json")) LoadThemes();
        if (names.Contains("prefs.json") && File.Exists(PrefsPath))
        {
            try { if (JsonNode.Parse(ReadUser(PrefsPath) ?? "null") is JsonObject p) ApplyPrefsAll(p); } catch (JsonException) { }
            ApplyAppearance();
            WatchlistPrefsChanged();
            BuildIntervalChips();
        }
        if (names.Contains("chart.json"))
        {
            lock (chartLock) LoadChartSettings();
            SyncStudiesMenu();
            SyncScaleButtons();
            LoadExtras();
        }
        lock (chartLock) foreach (var h in cells) Native.cz_chart_set_dark(h, IsDark ? 1 : 0);
        Canvas.Invalidate();
    }

    /// <summary>Reset to defaults: sync back to off (the picked folder is kept).</summary>
    private void ResetSync() => SyncCall(new JsonObject { ["fn"] = "syncSet", ["reset"] = true });

    /// <summary>"Synced 14:02 · last: watchlists.json ← folder", the error, or what's missing.</summary>
    private static string DescribeSync(JsonNode? s)
    {
        switch ((string?)s?["state"])
        {
            case "needsFolder": return "Choose the folder to sync with.";
            case "error": return "Sync error: " + ((string?)s?["error"] ?? "unknown");
            case "idle":
                if (s?["lastSync"] is JsonValue v && v.TryGetValue<double>(out var t))
                {
                    var when = DateTimeOffset.FromUnixTimeMilliseconds((long)(t * 1000)).ToLocalTime().ToString("t");
                    var changes = s["lastChanges"]?.AsArray().Select(c => (string?)c ?? "").Where(c => c.Length > 0).ToList() ?? new List<string>();
                    return changes.Count == 0 ? $"Synced {when}" : $"Synced {when} · last: {string.Join(", ", changes)}";
                }
                return "Not synced yet";
            default: return "Off";
        }
    }

    private void AddSyncSection(StackPanel panel)
    {
        var s = SyncCall(new JsonObject { ["fn"] = "syncStatus" });
        var header = new TextBlock { Text = "Sync", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Margin = new Thickness(0, 8, 0, 0) };
        panel.Children.Add(header);
        panel.Children.Add(new TextBlock
        {
            Text = "Keeps watchlists, layouts, portfolios, option strategies, themes and settings the same on your devices through a folder they share (OneDrive, Dropbox, a network drive…). A Mac uses the same files in iCloud Drive/Chartizer. What each screen shows (symbol, timeframe, panel sizes) stays on each device.",
            TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        });
        var on = new ToggleSwitch { Header = "Sync through a folder", IsOn = (bool?)s?["enabled"] == true };
        panel.Children.Add(on);
        var folder = new TextBlock { TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, IsTextSelectionEnabled = true };
        var choose = new Button { Content = "Choose folder…" };
        if ((bool?)s?["envFolder"] == true) { choose.IsEnabled = false; ToolTipService.SetToolTip(choose, "Set by CHARTIZER_SYNC_DIR"); }
        var folderRow = new Grid { ColumnSpacing = 12 };
        folderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        folderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(choose, 1);
        folderRow.Children.Add(folder);
        folderRow.Children.Add(choose);
        panel.Children.Add(folderRow);
        var status = new TextBlock
        {
            TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        var now = new Button { Content = "Sync now" };
        var statusRow = new Grid { ColumnSpacing = 12 };
        statusRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        statusRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(now, 1);
        statusRow.Children.Add(status);
        statusRow.Children.Add(now);
        panel.Children.Add(statusRow);

        var updating = false;
        void Show(JsonNode? st)
        {
            if (st == null) return;
            folder.Text = "Folder: " + ((string?)st["folder"] ?? "none chosen");
            status.Text = DescribeSync(st);
            now.IsEnabled = (bool?)st["enabled"] == true && st["folder"] != null;
            updating = true;
            on.IsOn = (bool?)st["enabled"] == true;
            updating = false;
        }
        Show(s);
        syncShow = Show;
        panel.Unloaded += (_, _) => { if (syncShow == Show) syncShow = null; };

        async Task Pick()
        {
            var p = new Windows.Storage.Pickers.FolderPicker();
            p.FileTypeFilter.Add("*");
            WinRT.Interop.InitializeWithWindow.Initialize(p, WindowHandle);
            var f = await p.PickSingleFolderAsync();
            if (f == null) return;
            Show(SyncCall(new JsonObject { ["fn"] = "syncSet", ["folder"] = f.Path }));
            RunSync();
        }
        on.Toggled += async (_, _) =>
        {
            if (updating) return;
            var st = SyncCall(new JsonObject { ["fn"] = "syncSet", ["enabled"] = on.IsOn });
            Show(st);
            if (!on.IsOn) return;
            if (st?["folder"] == null) await Pick();
            else RunSync();
        };
        choose.Click += async (_, _) => await Pick();
        now.Click += (_, _) => RunSync();
        AddExportImport(panel);
        if (syncScrollIntoView)
        {
            syncScrollIntoView = false;
            header.Loaded += (_, _) => header.StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0.0 });
        }
    }

    /// <summary>"Export settings…" / "Import…" (SyncSettingsSection on the Mac): one JSON file with the watchlists,
    /// layouts, strategies and settings (the core's export_settings / import_settings, the sync's files); an import is
    /// merged item by item, nothing here is dropped.</summary>
    private void AddExportImport(StackPanel panel)
    {
        var export = new Button { Content = "Export settings…" };
        var import = new Button { Content = "Import…" };
        var status = new TextBlock
        {
            TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(export);
        row.Children.Add(import);
        row.Children.Add(status);
        panel.Children.Add(row);
        export.Click += async (_, _) =>
        {
            var p = new Windows.Storage.Pickers.FileSavePicker { SuggestedFileName = "Chartizer settings" };
            WinRT.Interop.InitializeWithWindow.Initialize(p, WindowHandle);
            p.FileTypeChoices.Add("Chartizer settings (JSON)", new List<string> { ".json" });
            var f = await p.PickSaveFileAsync();
            if (f == null) return;
            var r = SettingsBundle("export_settings", f.Path);
            status.Text = (bool?)r?["ok"] == true ? "Exported" : (string?)r?["error"] ?? "Export failed";
        };
        import.Click += async (_, _) =>
        {
            var p = new Windows.Storage.Pickers.FileOpenPicker();
            WinRT.Interop.InitializeWithWindow.Initialize(p, WindowHandle);
            p.FileTypeFilter.Add(".json");
            var f = await p.PickSingleFileAsync();
            if (f == null) return;
            status.Text = ImportSettings(f.Path);
        };
    }

    /// <summary>Runs export_settings / import_settings on the settings folder; an import's changed files are reloaded
    /// as a sync's are.</summary>
    private JsonObject? SettingsBundle(string command, string path)
    {
        var q = new JsonObject { ["command"] = command, ["args"] = new JsonObject { ["path"] = path }, ["state"] = ControlState() };
        var r = JsonNode.Parse(Native.Control(IntPtr.Zero, q.ToJsonString())) as JsonObject;
        if (r?["changes"] is JsonObject ch && ch.Count > 0) ApplyControlChanges((JsonObject)ch.DeepClone());
        return r;
    }

    private string ImportSettings(string path)
    {
        var r = SettingsBundle("import_settings", path);
        if ((bool?)r?["ok"] != true) return (string?)r?["error"] ?? "Import failed";
        var changed = r!["result"]?["changed"]?.AsArray().Select(x => (string?)x ?? "").ToList() ?? new();
        return changed.Count == 0 ? "Nothing new to import" : "Imported: " + string.Join(", ", changed);
    }

    /// <summary>Debug hooks (CI): CHARTIZER_EXPORT=&lt;file&gt; exports the settings at start, CHARTIZER_IMPORT=&lt;file&gt;
    /// imports one (the result is written next to it as .result.txt).</summary>
    private void SettingsBundleDebug()
    {
        if (Environment.GetEnvironmentVariable("CHARTIZER_EXPORT") is { Length: > 0 } e)
            File.WriteAllText(e + ".result.txt", SettingsBundle("export_settings", e)?.ToJsonString() ?? "null");
        if (Environment.GetEnvironmentVariable("CHARTIZER_IMPORT") is { Length: > 0 } i)
            File.WriteAllText(i + ".result.txt", ImportSettings(i));
    }
}
