using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Chartizer;

/// <summary>Custom themes (Theme.swift CustomThemes, ThemeEditor.swift): made from a theme family, every color editable,
/// rename, duplicate, reset, delete, export to a file and import from one. The themes live in the core (cz_call theme*
/// functions), saved to themes.json beside prefs.json in the Mac app's shape. Debug hooks: CHARTIZER_THEME_DEMO=1 (a
/// sample custom theme, picked, not saved), CHARTIZER_POPUP=theme-edit.</summary>
public sealed partial class MainWindow
{
    private static string ThemesPath => Path.Combine(ConfigDir, "themes.json");
    private ContentDialog? prefsDialog;
    private string? pendingThemeEdit;

    private static JsonNode? ThemeCall(JsonObject req) => JsonNode.Parse(Native.Call(req.ToJsonString()));

    private static void LoadThemes()
    {
        var file = "[]";
        try { if (File.Exists(ThemesPath)) file = File.ReadAllText(ThemesPath); } catch (IOException) { }
        ThemeCall(new JsonObject { ["fn"] = "themesLoad", ["file"] = file });
    }

    /// <summary>Debug hook: CHARTIZER_THEME_DEMO=1 adds a sample custom theme and picks it (CI screenshots; not saved).</summary>
    private void ThemeDemoHook()
    {
        if (Environment.GetEnvironmentVariable("CHARTIZER_THEME_DEMO") is not { Length: > 0 }) return;
        var t = ThemeCall(new JsonObject { ["fn"] = "themeDemo" })?["theme"];
        if (t == null) return;
        ApplyPrefsAll(new JsonObject { ["lightTheme"] = (string?)t["light"]?["id"], ["darkTheme"] = (string?)t["dark"]?["id"] });
    }

    /// <summary>Runs an edit: saves themes.json and redraws (a deleted theme in use falls back to Paper). Null on error,
    /// with the message in <paramref name="error"/>.</summary>
    private JsonNode? ThemeEdit(JsonObject req, TextBlock? error = null)
    {
        var r = ThemeCall(req);
        if (r?["error"] is JsonNode e)
        {
            if (error != null) { error.Text = (string?)e ?? ""; error.Visibility = Visibility.Visible; }
            return null;
        }
        if (error != null) error.Visibility = Visibility.Collapsed;
        if ((string?)r?["file"] is { } file)
            try { Directory.CreateDirectory(ConfigDir); File.WriteAllText(ThemesPath, file); } catch (IOException) { }
        ApplyPrefsAll(new JsonObject());
        SavePrefs();
        Canvas.Invalidate();
        return r;
    }

    private IntPtr WindowHandle => WinRT.Interop.WindowNative.GetWindowHandle(this);

    private async Task<string?> PickThemeToImport()
    {
        var p = new Windows.Storage.Pickers.FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(p, WindowHandle);
        p.FileTypeFilter.Add(".json");
        var f = await p.PickSingleFileAsync();
        return f == null ? null : await Windows.Storage.FileIO.ReadTextAsync(f);
    }

    private async Task<bool> ExportTheme(string id)
    {
        var r = ThemeCall(new JsonObject { ["fn"] = "themeExport", ["id"] = id });
        if ((string?)r?["text"] is not { } text) return false;
        var p = new Windows.Storage.Pickers.FileSavePicker { SuggestedFileName = (string?)r["name"] ?? "Theme" };
        WinRT.Interop.InitializeWithWindow.Initialize(p, WindowHandle);
        p.FileTypeChoices.Add("Chartizer theme (JSON)", new List<string> { ".json" });
        var f = await p.PickSaveFileAsync();
        if (f == null) return false;
        await Windows.Storage.FileIO.WriteTextAsync(f, text);
        return true;
    }

    private static TextBlock Caption(string text) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
        Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
    };

    private static Microsoft.UI.Xaml.Shapes.Rectangle Swatch(string? bg, string? up) => new()
    {
        Width = 28, Height = 18, RadiusX = 3, RadiusY = 3,
        Fill = new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0), EndPoint = new Windows.Foundation.Point(1, 0),
            GradientStops = { new GradientStop { Color = ParseColor(bg), Offset = 0.6 }, new GradientStop { Color = ParseColor(up), Offset = 0.6 } },
        },
        Stroke = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
    };

    /// <summary>The Settings dialog's "Custom themes" section: each theme (Edit opens the editor), a new one from a family,
    /// and import.</summary>
    private void AddThemesSection(StackPanel panel, JsonObject choices)
    {
        panel.Children.Add(new TextBlock { Text = "Custom themes", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Margin = new Thickness(0, 8, 0, 0) });
        panel.Children.Add(Caption("Your own themes, each with a light and a dark variant. Saved with your settings."));
        var error = new TextBlock { Foreground = new SolidColorBrush(ParseColor("#F23645")), TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        var list = ThemeCall(new JsonObject { ["fn"] = "themesList" });
        foreach (var t in list?["themes"]?.AsArray() ?? new JsonArray())
        {
            if (t == null) continue;
            var id = (string?)t["id"] ?? "";
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var l = Swatch((string?)t["light"]?["background"], (string?)t["light"]?["up"]);
            var d = Swatch((string?)t["dark"]?["background"], (string?)t["dark"]?["up"]);
            var name = new TextBlock { Text = (string?)t["name"] ?? "", VerticalAlignment = VerticalAlignment.Center };
            var edit = new Button { Content = "Edit" };
            edit.Click += (_, _) => { pendingThemeEdit = id; prefsDialog?.Hide(); };
            Grid.SetColumn(d, 1); Grid.SetColumn(name, 2); Grid.SetColumn(edit, 3);
            row.Children.Add(l); row.Children.Add(d); row.Children.Add(name); row.Children.Add(edit);
            panel.Children.Add(row);
        }
        var fams = choices["families"]?.AsArray().Select(f => ((string)f!["id"]!, (string)f["name"]!)).ToList() ?? new();
        var from = new ComboBox { Header = "New theme from", HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var (_, n) in fams) from.Items.Add(n);
        string family;
        lock (chartLock) family = (string?)JsonNode.Parse(Native.Command(chart, "{\"cmd\":\"prefs\"}"))?[IsDark ? "darkTheme" : "lightTheme"] ?? "paper";
        from.SelectedIndex = Math.Max(0, fams.FindIndex(f => f.Item1 == family || family == f.Item1 + "-dark" || family == f.Item1 + "-light"));
        var create = new Button { Content = "Create", Style = (Style)Application.Current.Resources["AccentButtonStyle"], VerticalAlignment = VerticalAlignment.Bottom };
        create.Click += (_, _) =>
        {
            var baseId = from.SelectedIndex >= 0 && from.SelectedIndex < fams.Count ? fams[from.SelectedIndex].Item1 : "paper";
            if (ThemeEdit(new JsonObject { ["fn"] = "themeCreate", ["name"] = "My theme", ["from"] = baseId }, error)?["theme"] is not { } nt) return;
            // A new theme is picked at once (as on the Mac).
            SetPref(new JsonObject { ["lightTheme"] = (string?)nt["light"]?["id"], ["darkTheme"] = (string?)nt["dark"]?["id"] });
            pendingThemeEdit = (string?)nt["id"];
            prefsDialog?.Hide();
        };
        var import = new Button { Content = "Import…", VerticalAlignment = VerticalAlignment.Bottom };
        import.Click += async (_, _) =>
        {
            var text = await PickThemeToImport();
            if (text == null) return;
            if (ThemeEdit(new JsonObject { ["fn"] = "themeImport", ["text"] = text }, error)?["theme"] is not { } nt) return;
            pendingThemeEdit = (string?)nt["id"];
            prefsDialog?.Hide();
        };
        var bar = new Grid { ColumnSpacing = 8 };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(create, 1); Grid.SetColumn(import, 2);
        bar.Children.Add(from); bar.Children.Add(create); bar.Children.Add(import);
        panel.Children.Add(bar);
        panel.Children.Add(error);
    }

    /// <summary>After the Settings dialog closes: the editor it asked for, if any (one ContentDialog at a time).</summary>
    private async Task<bool> RunPendingThemeEdit()
    {
        if (pendingThemeEdit is not { } id) return false;
        pendingThemeEdit = null;
        await OpenThemeEditor(id);
        return true;
    }

    /// <summary>Debug hook (CHARTIZER_POPUP=theme-edit): the editor on the theme in use if custom, else the first custom
    /// theme, else the sample theme.</summary>
    private Task OpenThemeEditorHook()
    {
        var ids = ThemeCall(new JsonObject { ["fn"] = "themesList" })?["themes"]?.AsArray().Select(t => (string?)t?["id"] ?? "").ToList() ?? new();
        string current;
        lock (chartLock) current = (string?)JsonNode.Parse(Native.Command(chart, "{\"cmd\":\"prefs\"}"))?[IsDark ? "darkTheme" : "lightTheme"] ?? "";
        var id = ids.FirstOrDefault(i => current.StartsWith(i + "-")) ?? ids.FirstOrDefault()
            ?? (string?)ThemeCall(new JsonObject { ["fn"] = "themeDemo" })?["theme"]?["id"] ?? "";
        return OpenThemeEditor(id);
    }

    /// <summary>The editor. Changes save as they're made; editing a variant shows it on the chart (the appearance switches
    /// while editing and goes back when the editor closes). Done goes back to Settings.</summary>
    private async Task OpenThemeEditor(string id)
    {
        string savedAppearance;
        lock (chartLock) savedAppearance = (string?)JsonNode.Parse(Native.Command(chart, "{\"cmd\":\"prefs\"}"))?["appearance"] ?? "system";
        var dark = IsDark;
        string? next = null;
        var panel = new StackPanel { Spacing = 10, MinWidth = 460 };
        var dlg = new ContentDialog
        {
            Title = "Edit theme",
            Content = new ScrollViewer { Content = panel, MaxHeight = 600, Padding = new Thickness(0, 0, 16, 0) },
            PrimaryButtonText = "Done",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = Root.XamlRoot,
        };
        dlg.Resources["ContentDialogMaxWidth"] = 620.0;
        var error = new TextBlock { Foreground = new SolidColorBrush(ParseColor("#F23645")), TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };

        Button Confirm(string label, string question, string action, Action then)
        {
            var go = new Button { Content = action, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
            var fly = new Flyout { Content = new StackPanel { Spacing = 10, MaxWidth = 280, Children = { new TextBlock { Text = question, TextWrapping = TextWrapping.Wrap }, go } } };
            go.Click += (_, _) => { fly.Hide(); then(); };
            return new Button { Content = label, Flyout = fly };
        }

        void Fill()
        {
            panel.Children.Clear();
            var t = ThemeCall(new JsonObject { ["fn"] = "themesList" })?["themes"]?.AsArray().FirstOrDefault(x => (string?)x?["id"] == id);
            var keys = ThemeCall(new JsonObject { ["fn"] = "themesList" })?["colorKeys"]?.AsArray() ?? new JsonArray();
            if (t == null) { dlg.Hide(); return; }
            var v = t[dark ? "dark" : "light"]!;
            dlg.Title = (string?)t["name"] ?? "Edit theme";

            var name = new TextBox { Header = "Name", Text = (string?)t["name"] ?? "" };
            name.LostFocus += (_, _) =>
            {
                if (ThemeEdit(new JsonObject { ["fn"] = "themeRename", ["id"] = id, ["name"] = name.Text }, error)?["theme"] is { } r)
                {
                    name.Text = (string?)r["name"] ?? name.Text;
                    dlg.Title = name.Text;
                }
            };
            panel.Children.Add(name);
            var which = new ComboBox { Header = "Editing", Items = { "Light variant", "Dark variant" }, SelectedIndex = dark ? 1 : 0, HorizontalAlignment = HorizontalAlignment.Stretch };
            which.SelectionChanged += (_, _) =>
            {
                var want = which.SelectedIndex == 1;
                if (want == dark) return;
                dark = want;
                if (IsDark != want) SetPref(new JsonObject { ["appearance"] = want ? "dark" : "light" });
                DispatcherQueue.TryEnqueue(Fill);
            };
            panel.Children.Add(which);
            panel.Children.Add(Caption("Changes save as you make them. While this theme is in use, the chart shows the variant you're editing."));

            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            string lightId = (string?)t["light"]?["id"] ?? "", darkId = (string?)t["dark"]?["id"] ?? "";
            bool inUse;
            lock (chartLock)
            {
                var p = JsonNode.Parse(Native.Command(chart, "{\"cmd\":\"prefs\"}"));
                inUse = (string?)p?["lightTheme"] == lightId && (string?)p?["darkTheme"] == darkId;
            }
            var use = new Button { Content = inUse ? "In use" : "Use this theme", IsEnabled = !inUse };
            use.Click += (_, _) => { SetPref(new JsonObject { ["lightTheme"] = lightId, ["darkTheme"] = darkId }); use.Content = "In use"; use.IsEnabled = false; };
            var dup = new Button { Content = "Duplicate" };
            dup.Click += (_, _) =>
            {
                if (ThemeEdit(new JsonObject { ["fn"] = "themeDuplicate", ["id"] = id }, error)?["theme"] is { } r) { next = (string?)r["id"]; dlg.Hide(); }
            };
            var export = new Button { Content = "Export…" };
            export.Click += async (_, _) => { if (await ExportTheme(id)) { error.Text = "Theme exported."; error.Visibility = Visibility.Visible; } };
            actions.Children.Add(use);
            actions.Children.Add(dup);
            actions.Children.Add(export);
            actions.Children.Add(Confirm("Reset colors…", "Every color goes back to the theme it was made from.", "Reset", () =>
            {
                if (ThemeEdit(new JsonObject { ["fn"] = "themeReset", ["id"] = id }, error) != null) DispatcherQueue.TryEnqueue(Fill);
            }));
            actions.Children.Add(Confirm("Delete…", "Delete this theme? Charts using it go back to Paper.", "Delete", () =>
            {
                if (ThemeEdit(new JsonObject { ["fn"] = "themeDelete", ["id"] = id }, error) == null) return;
                SetPref(new JsonObject());
                dlg.Hide();
            }));
            panel.Children.Add(new ScrollViewer { Content = actions, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled });
            panel.Children.Add(error);
            var mono = new ToggleSwitch { Header = "Monospaced numbers and labels", IsOn = (bool?)v["monospaced"] ?? false };
            mono.Toggled += (_, _) => ThemeEdit(new JsonObject { ["fn"] = "themeSetMonospaced", ["id"] = id, ["dark"] = dark, ["on"] = mono.IsOn }, error);
            panel.Children.Add(mono);

            foreach (var g in keys)
            {
                if (g == null) continue;
                panel.Children.Add(new TextBlock { Text = (string?)g["group"] ?? "", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Margin = new Thickness(0, 8, 0, 0) });
                var ks = g["keys"]?.AsArray().Select(k => ((string)k!["key"]!, (string)k["title"]!)).ToList() ?? new();
                var swatches = ks.Count > 0 && (ks[0].Item1.StartsWith("ma") || ks[0].Item1.StartsWith("series"));
                var grid = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal, ItemWidth = swatches ? 44 : 230, ItemHeight = 40 };
                foreach (var (key, title) in ks)
                {
                    var k = key;
                    var b = ColorButton((string?)v["colors"]?[k] ?? "#888888",
                        c => ThemeEdit(new JsonObject { ["fn"] = "themeSetColor", ["id"] = id, ["dark"] = dark, ["key"] = k, ["color"] = c }, error));
                    if (swatches)
                    {
                        ToolTipService.SetToolTip(b, title);
                        grid.Children.Add(b);
                    }
                    else
                    {
                        grid.Children.Add(new StackPanel
                        {
                            Orientation = Orientation.Horizontal, Spacing = 8,
                            Children = { b, new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center } },
                        });
                    }
                }
                panel.Children.Add(grid);
            }
        }

        Fill();
        await dlg.ShowAsync();
        string appearanceNow;
        lock (chartLock) appearanceNow = (string?)JsonNode.Parse(Native.Command(chart, "{\"cmd\":\"prefs\"}"))?["appearance"] ?? "system";
        if (appearanceNow != savedAppearance) SetPref(new JsonObject { ["appearance"] = savedAppearance });
        if (next != null) await OpenThemeEditor(next);
        else await OpenPrefs();
    }
}
