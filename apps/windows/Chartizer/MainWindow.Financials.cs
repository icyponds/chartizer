using System.Text.Json.Nodes;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace Chartizer;

/// <summary>The Financials dialog (FinancialsView): Overview (valuation, next report's consensus, revenue and EPS by
/// quarter) and Earnings (EPS adjusted or GAAP, revenue; quarterly or annual, earlier / later, reported vs estimate with
/// surprises). The core fetches the data and draws the bar charts (cz_call finView).</summary>
public sealed partial class MainWindow
{
    private static Brush HexBrush(string h) => new SolidColorBrush(Hex(h));

    private void Financials_Click(object sender, RoutedEventArgs e) => _ = OpenFinancials();

    private Brush Secondary => (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];

    private async Task OpenFinancials(string? startTab = null, bool startAnnual = false)
    {
        var symbol = Native.Symbol(chart);
        var demo = Environment.GetEnvironmentVariable("CHARTIZER_DEMO") is { Length: > 0 };
        var dark = IsDark;
        JsonObject Base(string tab, double w) => new() { ["fn"] = "finView", ["symbol"] = symbol, ["demo"] = demo, ["dark"] = dark, ["tab"] = tab, ["w"] = w };
        async Task<JsonObject?> View(JsonObject o) => await Task.Run(() => JsonNode.Parse(Native.Call(o.ToJsonString())) as JsonObject);

        var host = new Grid { Width = Math.Min(860, Root.ActualWidth - 120), Height = Math.Min(640, Root.ActualHeight - 200) };
        host.Children.Add(new ProgressRing { IsActive = true, Width = 40, Height = 40 });
        var dlg = new ContentDialog { Title = $"{symbol} · Financials", Content = host, CloseButtonText = "Close", XamlRoot = Root.XamlRoot };
        dlg.Resources["ContentDialogMaxWidth"] = 940.0;
        dlg.Resources["ContentDialogMaxHeight"] = 820.0;
        var shown = dlg.ShowAsync();

        var ov = await View(Base("overview", 400));
        host.Children.Clear();
        if (ov == null || ov["error"] != null)
        {
            var err = new StackPanel { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            err.Children.Add(new TextBlock { Text = $"No financials available for {symbol}", Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"] });
            err.Children.Add(new TextBlock { Text = (string?)ov?["error"] ?? "", Foreground = Secondary, TextWrapping = TextWrapping.Wrap });
            host.Children.Add(err);
            host.Height = 220;
            await shown;
            return;
        }
        if ((string?)ov["name"] is { Length: > 0 } name) dlg.Title = $"{name} · Financials";

        var content = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var tabs = new SelectorBar();
        var overviewItem = new SelectorBarItem { Text = "Overview" };
        var earningsItem = new SelectorBarItem { Text = "Earnings" };
        tabs.Items.Add(overviewItem);
        tabs.Items.Add(earningsItem);
        UIElement Page(bool overview)
        {
            var stack = new StackPanel { Spacing = 16, Padding = new Thickness(0, 4, 16, 8) };
            if (overview) BuildOverview(stack, ov);
            else
            {
                stack.Children.Add(MetricCard("eps", startAnnual, Base, View));
                stack.Children.Add(MetricCard("revenue", startAnnual, Base, View));
            }
            stack.Children.Add(new TextBlock { Text = (string?)ov["source"] ?? "", Foreground = Secondary, FontSize = 12, TextWrapping = TextWrapping.Wrap });
            return new ScrollViewer { Content = stack };
        }
        tabs.SelectionChanged += (_, _) => content.Content = Page(tabs.SelectedItem == overviewItem);
        var root = new Grid { RowSpacing = 12 };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        root.Children.Add(tabs);
        Grid.SetRow(content, 1);
        root.Children.Add(content);
        host.Children.Add(root);
        tabs.SelectedItem = startTab == "overview" ? overviewItem : earningsItem;
        await shown;
    }

    private Border Card(params UIElement[] children)
    {
        var p = new StackPanel { Spacing = 8 };
        foreach (var c in children) p.Children.Add(c);
        return new Border
        {
            Child = p, Padding = new Thickness(12), CornerRadius = new CornerRadius(8),
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"], BorderThickness = new Thickness(1),
        };
    }

    private static TextBlock CardTitle(string t) => new() { Text = t, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] };

    private static CanvasControl OpsCanvas(Func<double, string> ops, double height)
    {
        var c = new CanvasControl { Height = height, HorizontalAlignment = HorizontalAlignment.Stretch };
        c.Draw += (s, a) => ChartPainter.Paint(a.DrawingSession, s, ops(s.ActualWidth));
        return c;
    }

    private void BuildOverview(StackPanel stack, JsonObject ov)
    {
        var stats = new Grid { ColumnSpacing = 12, RowSpacing = 12 };
        for (int c = 0; c < 4; c++) stats.ColumnDefinitions.Add(new ColumnDefinition());
        var arr = ov["stats"]!.AsArray();
        for (int i = 0; i < arr.Count; i++)
        {
            if (i % 4 == 0) stats.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var p = new StackPanel { Spacing = 2 };
            p.Children.Add(new TextBlock { Text = (string)arr[i]![0]!, FontSize = 12, Foreground = Secondary });
            p.Children.Add(new TextBlock { Text = (string)arr[i]![1]!, FontSize = 15, FontWeight = FontWeights.SemiBold });
            Grid.SetRow(p, i / 4);
            Grid.SetColumn(p, i % 4);
            stats.Children.Add(p);
        }
        stack.Children.Add(stats);
        var charts = new Grid { ColumnSpacing = 16 };
        charts.ColumnDefinitions.Add(new ColumnDefinition());
        charts.ColumnDefinitions.Add(new ColumnDefinition());
        var ca = ov["charts"]!.AsArray();
        for (int i = 0; i < ca.Count; i++)
        {
            var c = ca[i]!;
            var groups = c["groups"]!.ToJsonString();
            bool eps = i == 1;
            UIElement body = groups == "[]"
                ? new TextBlock { Text = "No data", Foreground = Secondary }
                : OpsCanvas(w => Native.Call(new JsonObject { ["fn"] = "finView", ["symbol"] = Native.Symbol(chart), ["demo"] = Environment.GetEnvironmentVariable("CHARTIZER_DEMO") is { Length: > 0 }, ["dark"] = IsDark, ["tab"] = "overview", ["w"] = w }.ToJsonString()) is var s && JsonNode.Parse(s) is JsonObject o ? (string?)o["charts"]![eps ? 1 : 0]!["ops"] ?? "[]" : "[]", 170);
            var card = Card(CardTitle((string)c["title"]!), body);
            Grid.SetColumn(card, i);
            charts.Children.Add(card);
        }
        stack.Children.Add(charts);
        if (ov["next"] is JsonObject n)
        {
            var lines = n["lines"]!.AsArray().Select(l => (UIElement)new TextBlock { Text = (string)l! }).Prepend(CardTitle((string)n["title"]!)).ToArray();
            stack.Children.Add(Card(lines));
        }
    }

    /// <summary>A metric card: title, basis, earlier / later, quarterly / annual; the chart (hover shades a group and
    /// shows its numbers); Reported / Estimate / Surprise under their bars; a note.</summary>
    private Border MetricCard(string which, bool startAnnual, Func<string, double, JsonObject> baseFor, Func<JsonObject, Task<JsonObject?>> view)
    {
        bool annual = startAnnual;
        int basis = 0, shift = 0, window = 10;
        int? hover = null;
        JsonObject? v = null;
        var titleRow = new Grid { ColumnSpacing = 8 };
        foreach (var w in new[] { GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto, GridLength.Auto, GridLength.Auto })
            titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = w });
        void Put(FrameworkElement e, int col) { Grid.SetColumn(e, col); e.VerticalAlignment = VerticalAlignment.Center; titleRow.Children.Add(e); }
        Put(CardTitle(which == "eps" ? "EPS" : "Revenue"), 0);
        var basisBar = new SelectorBar();
        Put(basisBar, 1);
        var earlier = new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(8, 6, 8, 6) };
        var later = new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(8, 6, 8, 6) };
        ToolTipService.SetToolTip(earlier, "Earlier periods");
        ToolTipService.SetToolTip(later, "Later periods");
        Put(earlier, 3);
        Put(later, 4);
        var period = new SelectorBar();
        var q = new SelectorBarItem { Text = "Quarterly" };
        var y = new SelectorBarItem { Text = "Annual" };
        period.Items.Add(q);
        period.Items.Add(y);
        period.SelectedItem = annual ? y : q;
        Put(period, 5);

        var legend = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        foreach (var (t, c) in new[] { ("Reported", "#2962FF"), ("Estimate", "#B2B5BE") })
        {
            var item = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            item.Children.Add(new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(2), Background = HexBrush(c), VerticalAlignment = VerticalAlignment.Center });
            item.Children.Add(new TextBlock { Text = t, FontSize = 12, Foreground = Secondary });
            legend.Children.Add(item);
        }
        string ops = "[]";
        var canvas = new CanvasControl { Height = 210, HorizontalAlignment = HorizontalAlignment.Stretch };
        canvas.Draw += (s, a) => ChartPainter.Paint(a.DrawingSession, s, ops);
        var table = new Grid { RowSpacing = 4 };
        var note = new TextBlock { FontSize = 12, Foreground = Secondary, TextWrapping = TextWrapping.Wrap };
        bool basisSync = false;

        async Task Refresh()
        {
            var w = canvas.ActualWidth > 0 ? canvas.ActualWidth : 820;
            var o = baseFor(which, w);
            o["annual"] = annual; o["basis"] = basis; o["shift"] = shift; o["window"] = window;
            if (hover is int h) o["hover"] = h;
            v = await view(o);
            if (v == null || v["error"] != null) return;
            ops = (string?)v["ops"] ?? "[]";
            canvas.Invalidate();
            earlier.IsEnabled = (int)v["shift"]! < (int)v["maxShift"]!;
            later.IsEnabled = (int)v["shift"]! > 0;
            legend.Visibility = (bool)v["showEstimate"]! ? Visibility.Visible : Visibility.Collapsed;
            note.Text = (string?)v["note"] ?? "";
            note.Visibility = v["note"] == null ? Visibility.Collapsed : Visibility.Visible;
            basis = (int)v["basis"]!;
            var bases = v["bases"]!.AsArray();
            basisSync = true;
            if (basisBar.Items.Count != bases.Count)
            {
                basisBar.Items.Clear();
                if (bases.Count > 1) foreach (var b in bases) basisBar.Items.Add(new SelectorBarItem { Text = (string)b! });
            }
            if (bases.Count > 1) basisBar.SelectedItem = basisBar.Items[basis];
            basisSync = false;
            // The rows under the bars, in the same slots as the chart's groups (the axis gutter holds the row titles).
            var groups = v["groups"]!.AsArray();
            table.Children.Clear();
            table.ColumnDefinitions.Clear();
            table.RowDefinitions.Clear();
            for (int i = 0; i < groups.Count; i++) table.ColumnDefinitions.Add(new ColumnDefinition());
            table.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength((double)v["axisWidth"]!) });
            var rows = new List<(string title, string key)> { ("Reported", "reportedText") };
            if ((bool)v["showEstimate"]!) rows.Add(("Estimate", "estimateText"));
            if ((bool)v["showSurprise"]!) rows.Add(("Surprise", "surpriseText"));
            for (int r = 0; r < rows.Count; r++)
            {
                table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                for (int i = 0; i < groups.Count; i++)
                {
                    var g = groups[i]!;
                    var text = (string?)g[rows[r].key];
                    var tb = new TextBlock { Text = text ?? "—", FontSize = 11, HorizontalAlignment = HorizontalAlignment.Center };
                    if (rows[r].key == "surpriseText" && g["surprise"] is JsonNode s) tb.Foreground = HexBrush((double)s >= 0 ? "#089981" : "#F23645");
                    else if (rows[r].key != "reportedText" || text == null) tb.Foreground = Secondary;
                    Grid.SetRow(tb, r); Grid.SetColumn(tb, i);
                    table.Children.Add(tb);
                }
                var t = new TextBlock { Text = rows[r].title, FontSize = 11, Foreground = Secondary, Margin = new Thickness(6, 0, 0, 0) };
                Grid.SetRow(t, r); Grid.SetColumn(t, groups.Count);
                table.Children.Add(t);
            }
        }

        earlier.Click += async (_, _) => { shift += window / 2; await Refresh(); };
        later.Click += async (_, _) => { shift = Math.Max(0, shift - window / 2); await Refresh(); };
        period.SelectionChanged += async (_, _) => { annual = period.SelectedItem == y; shift = 0; await Refresh(); };
        basisBar.SelectionChanged += async (_, _) =>
        {
            if (basisSync || basisBar.SelectedItem == null) return;
            basis = basisBar.Items.IndexOf(basisBar.SelectedItem); shift = 0; await Refresh();
        };
        canvas.PointerMoved += async (_, e) =>
        {
            var n = v?["groups"]?.AsArray().Count ?? 0;
            var x = e.GetCurrentPoint(canvas).Position.X;
            var w = canvas.ActualWidth - 58;
            int? i = x < w && n > 0 ? (int)(x / (w / n)) : null;
            if (i == hover) return;
            hover = i;
            if (i is int k && v?["groups"]?[k] is JsonNode g)
            {
                var tip = (string)g["label"]! + ((bool)g["forecast"]! ? " (forecast)" : "");
                foreach (var (key, t) in new[] { ("reportedText", "Reported"), ("estimateText", "Estimate"), ("surpriseText", "Surprise") })
                    if ((string?)g[key] is string val) tip += $"\n{t}  {val}";
                ToolTipService.SetToolTip(canvas, tip);
            }
            else ToolTipService.SetToolTip(canvas, null);
            await Refresh();
        };
        canvas.PointerExited += async (_, _) => { hover = null; await Refresh(); };
        canvas.SizeChanged += async (_, _) => await Refresh();
        _ = Refresh();
        return Card(titleRow, legend, canvas, table, note);
    }
}
