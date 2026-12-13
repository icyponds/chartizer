using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Chartizer;

/// <summary>Indicator settings and the moving-average editor, in one dialog with a selector bar. Edits are core
/// commands (Session::command); the result is saved to chart.json in the Swift app's Study / MovingAverage shapes.</summary>
public sealed partial class MainWindow
{
    private string ChartSettingsPath => Path.Combine(ConfigDir, "chart.json");

    private JsonNode? Cmd(object o)
    {
        string answer;
        lock (chartLock) answer = Native.Command(chart, JsonSerializer.Serialize(o));
        return JsonNode.Parse(answer);
    }

    private void LoadChartSettings()
    {
        if (!File.Exists(ChartSettingsPath)) return;
        try { Native.Command(chart, new JsonObject { ["cmd"] = "applySettings", ["settings"] = JsonNode.Parse(File.ReadAllText(ChartSettingsPath)) }.ToJsonString()); }
        catch (JsonException) { }
    }

    private void SaveChartSettings()
    {
        Directory.CreateDirectory(ConfigDir);
        // Written over the old file: keys another device synced (the Mac's settings.json) are kept.
        var file = File.Exists(ChartSettingsPath) ? File.ReadAllText(ChartSettingsPath) : "";
        var merged = Native.Call(new JsonObject { ["fn"] = "syncOverlay", ["file"] = file, ["value"] = Cmd(new { cmd = "settings" }) }.ToJsonString());
        File.WriteAllText(ChartSettingsPath, (string?)JsonNode.Parse(merged)?["text"] ?? "{}");
    }

    /// <summary>Ticks the Indicators menu from what's on the chart.</summary>
    private void SyncStudiesMenu()
    {
        var on = (Cmd(new { cmd = "studies" })?.AsArray() ?? new JsonArray()).Select(s => (string?)s?["short"]).ToHashSet();
        foreach (var item in StudiesMenu.Items.OfType<ToggleMenuFlyoutItem>()) item.IsChecked = on.Contains(item.Tag as string);
    }

    private void Changed(bool redrawMenu = false)
    {
        SaveChartSettings();
        if (redrawMenu) SyncStudiesMenu();
        Canvas.Invalidate();
    }

    private static Windows.UI.Color ParseColor(string? hex)
    {
        hex = (hex ?? "#000000").TrimStart('#');
        if (hex.Length < 6) hex = "000000";
        return Windows.UI.Color.FromArgb(255, Convert.ToByte(hex[..2], 16), Convert.ToByte(hex[2..4], 16), Convert.ToByte(hex[4..6], 16));
    }

    private static string Hex(Windows.UI.Color c) => $"#{c.R:X2}{c.G:X2}{c.B:X2}";

    /// <summary>A swatch that opens a color picker flyout.</summary>
    private static Button ColorButton(string? hex, Action<string> changed)
    {
        var swatch = new Microsoft.UI.Xaml.Shapes.Rectangle { Width = 22, Height = 22, RadiusX = 4, RadiusY = 4, Fill = new SolidColorBrush(ParseColor(hex)) };
        var picker = new ColorPicker { Color = ParseColor(hex), IsAlphaEnabled = false, IsMoreButtonVisible = false, IsColorChannelTextInputVisible = false };
        picker.ColorChanged += (_, e) => { swatch.Fill = new SolidColorBrush(e.NewColor); changed(Hex(e.NewColor)); };
        return new Button { Content = swatch, Padding = new Thickness(5), Flyout = new Flyout { Content = picker }, VerticalAlignment = VerticalAlignment.Center };
    }

    private void ChartSettings_Click(object sender, RoutedEventArgs e) => OpenChartSettings(0);

    private ContentDialog? settingsDialog;

    private async void OpenChartSettings(int page)
    {
        if (settingsDialog != null) return;
        var bar = new SelectorBar();
        bar.Items.Add(new SelectorBarItem { Text = "Indicators", Icon = new FontIcon { Glyph = "" } });
        bar.Items.Add(new SelectorBarItem { Text = "Moving averages", Icon = new FontIcon { Glyph = "" } });
        var body = new ScrollViewer { Height = 520, Padding = new Thickness(0, 0, 12, 0) };
        void Show()
        {
            body.Content = bar.SelectedItem == bar.Items[1] ? AveragesPanel(Show) : StudiesPanel(Show);
        }
        bar.SelectionChanged += (_, _) => Show();
        bar.SelectedItem = bar.Items[page];
        Show();
        var root = new StackPanel { Spacing = 8, Width = 600 };
        root.Children.Add(bar);
        root.Children.Add(body);
        settingsDialog = new ContentDialog { Title = "Chart settings", Content = root, CloseButtonText = "Done", XamlRoot = Root.XamlRoot };
        settingsDialog.Resources["ContentDialogMaxWidth"] = 720.0;
        await settingsDialog.ShowAsync();
        settingsDialog = null;
    }

    private static Border Card(UIElement child) => new()
    {
        Child = child, Padding = new Thickness(14, 10, 14, 12), CornerRadius = new CornerRadius(8),
        Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
        BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"], BorderThickness = new Thickness(1),
    };

    private static Grid LabeledRow(string label, FrameworkElement control)
    {
        var g = new Grid { ColumnSpacing = 12, MinHeight = 36 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(control, 1);
        control.VerticalAlignment = VerticalAlignment.Center;
        g.Children.Add(control);
        return g;
    }

    private StackPanel StudiesPanel(Action rebuild)
    {
        var panel = new StackPanel { Spacing = 10 };
        var list = Cmd(new { cmd = "studies" })?.AsArray() ?? new JsonArray();
        if (list.Count == 0)
            panel.Children.Add(new TextBlock { Text = "No indicators on the chart. Add them from the Indicators menu; their inputs, colors and sources are set here.", TextWrapping = TextWrapping.Wrap, Opacity = 0.7 });
        foreach (var st in list)
        {
            var id = (string?)st!["id"] ?? "";
            var card = new StackPanel { Spacing = 4 };
            var head = new Grid();
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.Children.Add(new TextBlock { Text = (string?)st["kind"], Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], VerticalAlignment = VerticalAlignment.Center });
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            var reset = new Button { Content = "Reset" };
            reset.Click += (_, _) => { Cmd(new { cmd = "updateStudy", id, reset = true }); Changed(); rebuild(); };
            var remove = new Button { Content = new FontIcon { Glyph = "", FontSize = 14 } };
            ToolTipService.SetToolTip(remove, "Remove indicator");
            remove.Click += (_, _) => { Cmd(new { cmd = "removeStudy", id }); Changed(true); rebuild(); };
            actions.Children.Add(reset);
            actions.Children.Add(remove);
            Grid.SetColumn(actions, 1);
            head.Children.Add(actions);
            card.Children.Add(head);
            var ps = st["params"]?.AsArray() ?? new JsonArray();
            var values = ps.Select(p => (double)p!["value"]!).ToArray();
            for (var i = 0; i < ps.Count; i++)
            {
                var idx = i;
                var isInt = values[i] % 1 == 0 && (double)ps[i]!["default"]! % 1 == 0;
                var nb = new NumberBox { Value = values[i], Minimum = isInt ? 1 : 0.01, Maximum = 5000, SmallChange = isInt ? 1 : 0.1, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Width = 150 };
                nb.ValueChanged += (_, e) =>
                {
                    if (double.IsNaN(e.NewValue)) return;
                    values[idx] = isInt ? Math.Round(e.NewValue) : e.NewValue;
                    Cmd(new { cmd = "updateStudy", id, @params = values });
                    Changed();
                };
                card.Children.Add(LabeledRow((string?)ps[i]!["name"] ?? "", nb));
            }
            card.Children.Add(LabeledRow("Color", ColorButton((string?)st["color"], c => { Cmd(new { cmd = "updateStudy", id, color = c }); Changed(); })));
            if (st["sources"] is JsonArray sources)
            {
                var names = sources.Select(x => (string?)x ?? "").ToList();
                var box = new ComboBox { ItemsSource = names, SelectedItem = (string?)st["source"], Width = 150 };
                box.SelectionChanged += (_, _) => { if (box.SelectedItem is string src) { Cmd(new { cmd = "updateStudy", id, source = src }); Changed(); } };
                card.Children.Add(LabeledRow("Source", box));
            }
            StyleRows(card, st, id);
            panel.Children.Add(Card(card));
        }
        return panel;
    }

    /// MA type, offset, precision, each output line (visible, color, width, dashed) and the guide levels.
    private void StyleRows(StackPanel card, JsonNode st, string id)
    {
        void Send(JsonObject v) { v["cmd"] = "updateStudy"; v["id"] = id; Cmd(v); Changed(); }
        if (st["maTypes"] is JsonArray mas)
        {
            var box = new ComboBox { ItemsSource = mas.Select(x => (string?)x ?? "").ToList(), SelectedItem = (string?)st["maType"], Width = 150 };
            box.SelectionChanged += (_, _) => { if (box.SelectedItem is string m) Send(new JsonObject { ["maType"] = m }); };
            card.Children.Add(LabeledRow("Moving average", box));
        }
        if (st["offset"] is JsonValue ov && ov.TryGetValue<int>(out var off))
        {
            var nb = new NumberBox { Value = off, Minimum = -500, Maximum = 500, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Width = 150 };
            nb.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) Send(new JsonObject { ["offset"] = (int)Math.Round(e.NewValue) }); };
            card.Children.Add(LabeledRow("Offset", nb));
        }
        if ((bool?)st["overlay"] == false)
        {
            var names = new List<string> { "Automatic" };
            names.AddRange(Enumerable.Range(0, 9).Select(p => $"{p} decimals"));
            var cur = st["precision"] is JsonValue pv && pv.TryGetValue<int>(out var p0) ? $"{p0} decimals" : "Automatic";
            var box = new ComboBox { ItemsSource = names, SelectedItem = cur, Width = 150 };
            box.SelectionChanged += (_, _) =>
            {
                var sel = box.SelectedItem as string ?? "Automatic";
                Send(new JsonObject { ["precision"] = sel == "Automatic" ? null : JsonValue.Create(int.Parse(sel.Split(' ')[0])) });
            };
            card.Children.Add(LabeledRow("Precision", box));
        }
        var first = true;
        foreach (var l in st["lines"]?.AsArray() ?? new JsonArray())
        {
            var name = (string?)l!["name"] ?? "";
            JsonObject Line(string k, JsonNode? v) => new() { ["lines"] = new JsonObject { [name] = new JsonObject { [k] = v } } };
            var body = new StackPanel { Spacing = 4 };
            body.Children.Add(LabeledRow("Color", ColorButton((string?)l["color"], c => Send(Line("color", c)))));
            var w = new NumberBox { Value = (double?)l["width"] ?? 1.2, Minimum = 0.5, Maximum = 6, SmallChange = 0.5, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Width = 150 };
            w.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) Send(Line("width", e.NewValue)); };
            body.Children.Add(LabeledRow("Width", w));
            if ((bool?)l["dashable"] == true)
            {
                var d = new ToggleSwitch { IsOn = (bool?)l["dashed"] == true, OnContent = "Dashed", OffContent = "Solid", MinWidth = 0 };
                d.Toggled += (_, _) => Send(Line("dashed", d.IsOn));
                body.Children.Add(LabeledRow("Style", d));
            }
            var visible = new ToggleSwitch { IsOn = (bool?)l["hidden"] != true, OnContent = "", OffContent = "", MinWidth = 0 };
            visible.Toggled += (_, _) => Send(Line("hidden", !visible.IsOn));
            var head = new Grid();
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.Children.Add(new TextBlock { Text = name, VerticalAlignment = VerticalAlignment.Center });
            Grid.SetColumn(visible, 1);
            head.Children.Add(visible);
            card.Children.Add(new Expander
            {
                Header = head, Content = body, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                IsExpanded = first && Environment.GetEnvironmentVariable("CHARTIZER_POPUP") is { Length: > 0 },
            });
            first = false;
        }
        if (st["levels"] is JsonArray levels)
        {
            var text = new TextBox { Text = string.Join(", ", levels.Select(x => ((double?)x ?? 0).ToString(System.Globalization.CultureInfo.InvariantCulture))), Width = 150 };
            text.LostFocus += (_, _) =>
            {
                var lv = new JsonArray();
                foreach (var part in text.Text.Split(','))
                    if (double.TryParse(part.Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v)) lv.Add(v);
                Send(new JsonObject { ["levels"] = lv });
            };
            card.Children.Add(LabeledRow("Levels", text));
            var show = new ToggleSwitch { IsOn = (bool?)st["showLevels"] != false, MinWidth = 0 };
            show.Toggled += (_, _) => Send(new JsonObject { ["showLevels"] = show.IsOn });
            card.Children.Add(LabeledRow("Show levels", show));
            var fill = new ToggleSwitch { IsOn = (bool?)st["levelFill"] == true, MinWidth = 0 };
            fill.Toggled += (_, _) => Send(new JsonObject { ["levelFill"] = fill.IsOn });
            card.Children.Add(LabeledRow("Shade between levels", fill));
        }
    }

    private StackPanel AveragesPanel(Action rebuild)
    {
        var panel = new StackPanel { Spacing = 8 };
        var kinds = (Cmd(new { cmd = "maKinds" })?.AsArray() ?? new JsonArray()).Select(k => (string?)k ?? "").ToList();
        var list = Cmd(new { cmd = "averages" })?.AsArray() ?? new JsonArray();
        void Push(bool structural)
        {
            Cmd(new JsonObject { ["cmd"] = "setAverages", ["averages"] = JsonNode.Parse(list.ToJsonString()) });
            Changed();
            if (structural) rebuild();
        }
        var top = new Grid();
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(new TextBlock { Text = "Drawn on the price chart, in this order.", Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var reset = new Button { Content = "Reset to defaults" };
        reset.Click += (_, _) => { Cmd(new { cmd = "resetAverages" }); Changed(); rebuild(); };
        var add = new Button { Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { new FontIcon { Glyph = "", FontSize = 12 }, new TextBlock { Text = "Add" } } }, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        add.Click += (_, _) => { list.Add(new JsonObject { ["kind"] = "SMA", ["length"] = 20, ["colorHex"] = "#2962FF" }); Push(true); };
        buttons.Children.Add(reset);
        buttons.Children.Add(add);
        Grid.SetColumn(buttons, 1);
        top.Children.Add(buttons);
        panel.Children.Add(top);
        var sources = new List<string> { "close", "open", "high", "low", "hl2", "hlc3", "ohlc4" };
        for (var i = 0; i < list.Count; i++)
        {
            var ma = list[i]!.AsObject();
            var title = new TextBlock { Text = $"{ma["kind"]} {ma["length"]}", VerticalAlignment = VerticalAlignment.Center };
            void Set(string k, JsonNode? v) { ma[k] = v; title.Text = $"{ma["kind"]} {ma["length"]}"; Push(false); }
            var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            head.Children.Add(ColorButton((string?)ma["colorHex"], c => Set("colorHex", c)));
            head.Children.Add(title);
            var del = new Button { Content = new FontIcon { Glyph = "\uE74D", FontSize = 14 } };
            ToolTipService.SetToolTip(del, "Remove");
            var index = i;
            del.Click += (_, _) => { list.RemoveAt(index); Push(true); };
            var header = new Grid();
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.Children.Add(head);
            Grid.SetColumn(del, 1);
            header.Children.Add(del);
            var body = new StackPanel { Spacing = 4 };
            var kind = new ComboBox { ItemsSource = kinds, SelectedItem = (string?)ma["kind"], Width = 150 };
            kind.SelectionChanged += (_, _) => { if (kind.SelectedItem is string k) Set("kind", k); };
            body.Children.Add(LabeledRow("Type", kind));
            var len = new NumberBox { Value = (double?)ma["length"] ?? 20, Minimum = 1, Maximum = 2000, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Width = 150 };
            len.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) Set("length", (int)Math.Round(e.NewValue)); };
            body.Children.Add(LabeledRow("Length", len));
            var src = new ComboBox { ItemsSource = sources, SelectedItem = (string?)ma["source"] ?? "close", Width = 150 };
            src.SelectionChanged += (_, _) => { if (src.SelectedItem is string x) Set("source", x); };
            body.Children.Add(LabeledRow("Source", src));
            var off = new NumberBox { Value = (double?)ma["offset"] ?? 0, Minimum = -500, Maximum = 500, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Width = 150 };
            off.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) Set("offset", (int)Math.Round(e.NewValue)); };
            body.Children.Add(LabeledRow("Offset", off));
            var width = new NumberBox { Value = (double?)ma["width"] ?? 1.2, Minimum = 0.5, Maximum = 6, SmallChange = 0.5, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, Width = 150 };
            width.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) Set("width", e.NewValue); };
            body.Children.Add(LabeledRow("Width", width));
            var dashed = new ToggleSwitch { IsOn = (bool?)ma["dashed"] == true, OnContent = "Dashed", OffContent = "Solid", MinWidth = 0 };
            dashed.Toggled += (_, _) => Set("dashed", dashed.IsOn);
            body.Children.Add(LabeledRow("Style", dashed));
            panel.Children.Add(new Expander
            {
                Header = header, Content = body, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                IsExpanded = i == 0 && Environment.GetEnvironmentVariable("CHARTIZER_POPUP") is { Length: > 0 },
            });
        }
        return panel;
    }
}
