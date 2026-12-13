using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;

namespace Chartizer;

/// <summary>The drawing tools: a floating toolbar over the chart's left edge (favorites, more tools, magnet, and
/// color and delete for the selected drawing), as on the Mac. Placing, selecting and dragging go through the core.</summary>
public sealed partial class MainWindow
{
    private readonly List<(string Name, ToggleButton Button)> toolButtons = new();
    private ToggleButton? magnetButton;
    private Button? drawColorButton, deleteDrawingButton;
    private bool syncingTools;

    private static PathIcon Glyph(string path) => new()
    {
        Data = (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), path), Width = 16, Height = 16,
        HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
    };

    private void SetTool(string? name)
    {
        Cmd(new JsonObject { ["cmd"] = "setTool", ["tool"] = name });
        RefreshDrawTools();
        Canvas.Invalidate();
    }

    private void BuildDrawTools()
    {
        var tools = Cmd(new { cmd = "tools" })?.AsArray() ?? new JsonArray();
        var icons = Cmd(new { cmd = "icons" });
        var bar = new StackPanel { Spacing = 2, Padding = new Thickness(4) };
        Button Plain(UIElement content, string tip)
        {
            var b = new Button { Content = content, Width = 36, Height = 34, Padding = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0) };
            ToolTipService.SetToolTip(b, tip);
            return b;
        }
        foreach (var t in tools.Where(t => (bool?)t!["favorite"] == true))
        {
            var name = (string?)t!["name"] ?? "";
            var b = new ToggleButton { Content = Glyph((string?)t["icon"] ?? ""), Width = 36, Height = 34, Padding = new Thickness(0), BorderThickness = new Thickness(0) };
            ToolTipService.SetToolTip(b, name);
            b.Click += (_, _) => { if (!syncingTools) SetTool(b.IsChecked == true ? name : null); };
            toolButtons.Add((name, b));
            bar.Children.Add(b);
        }
        var more = Plain(new FontIcon { Glyph = "", FontSize = 14 }, "More drawing tools");
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.Right };
        foreach (var t in tools.Where(t => (bool?)t!["favorite"] != true))
        {
            var name = (string?)t!["name"] ?? "";
            var item = new MenuFlyoutItem { Text = name, Icon = Glyph((string?)t["icon"] ?? "") };
            item.Click += (_, _) => SetTool(name);
            menu.Items.Add(item);
        }
        more.Flyout = menu;
        bar.Children.Add(more);
        bar.Children.Add(new MenuFlyoutSeparator());
        magnetButton = new ToggleButton { Content = Glyph((string?)icons?["magnet"] ?? ""), Width = 36, Height = 34, Padding = new Thickness(0), BorderThickness = new Thickness(0) };
        ToolTipService.SetToolTip(magnetButton, "Magnet: snap points to the nearest high, low, open or close");
        magnetButton.Click += (_, _) => { Cmd(new { cmd = "magnet", on = magnetButton.IsChecked == true }); SaveChartSettings(); };
        bar.Children.Add(magnetButton);
        drawColorButton = Plain(new Border(), "Drawing color");
        bar.Children.Add(drawColorButton);
        deleteDrawingButton = Plain(new FontIcon { Glyph = "", FontSize = 14 }, "Delete drawing (Delete)");
        deleteDrawingButton.Click += (_, _) => DeleteSelectedDrawing();
        bar.Children.Add(deleteDrawingButton);
        var host = new Border
        {
            Child = bar, CornerRadius = new CornerRadius(8), Margin = new Thickness(8, 0, 0, 0),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center,
            Background = (Brush)Application.Current.Resources["AcrylicInAppFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"], BorderThickness = new Thickness(1),
        };
        ChartGrid.Children.Add(host);
        Root.KeyDown += (_, e) =>
        {
            if (e.OriginalSource is TextBox or AutoSuggestBox) return;
            if (e.Key == Windows.System.VirtualKey.Escape) { SetTool(null); e.Handled = true; }
            else if (e.Key is Windows.System.VirtualKey.Delete or Windows.System.VirtualKey.Back) { DeleteSelectedDrawing(); e.Handled = true; }
        };
        RefreshDrawTools();
    }

    private void DeleteSelectedDrawing()
    {
        Cmd(new { cmd = "deleteSelected" });
        SaveChartSettings();
        RefreshDrawTools();
        Canvas.Invalidate();
    }

    /// <summary>Syncs the toolbar with the core: the tool being placed, magnet, the selection's color and delete.</summary>
    private void RefreshDrawTools()
    {
        var ds = Cmd(new { cmd = "drawState" });
        if (ds == null || magnetButton == null) return;
        syncingTools = true;
        foreach (var (name, b) in toolButtons) b.IsChecked = (string?)ds["tool"] == name;
        magnetButton.IsChecked = (bool?)ds["magnet"] == true;
        var selected = ds["selected"] != null;
        drawColorButton!.Visibility = deleteDrawingButton!.Visibility = selected ? Visibility.Visible : Visibility.Collapsed;
        if (selected)
        {
            var swatch = ColorButton((string?)ds["color"], c => { Cmd(new { cmd = "setDrawingColor", color = c }); SaveChartSettings(); Canvas.Invalidate(); });
            // Move the swatch and its picker onto the toolbar's button (detached first: an element has one parent).
            var (content, flyout) = (swatch.Content, swatch.Flyout);
            swatch.Content = null;
            swatch.Flyout = null;
            drawColorButton.Content = content;
            drawColorButton.Flyout = flyout;
        }
        syncingTools = false;
    }

    // Debug hook: CHARTIZER_DRAW_DEMO places one of each favorite tool once the chart has loaded (CI screenshots).
    private void DrawDemoIfAsked()
    {
        if (Environment.GetEnvironmentVariable("CHARTIZER_DRAW_DEMO") is not { Length: > 0 }) return;
        lock (chartLock) Native.Render(chart, Canvas.ActualWidth, Canvas.ActualHeight);
        Cmd(new { cmd = "demoDrawings" });
        RefreshDrawTools();
        Canvas.Invalidate();
    }
}
