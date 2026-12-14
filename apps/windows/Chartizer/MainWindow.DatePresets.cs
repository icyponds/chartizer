using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chartizer;

/// <summary>Quick dates beside a date field (DateField's presets on the Mac): start of this year, 1, 3, 5 and 10 years
/// ago, in this device's calendar.</summary>
public sealed partial class MainWindow
{
    private static IEnumerable<(string Title, DateTimeOffset Date)> DatePresetList()
    {
        var today = DateTime.Today;
        DateTimeOffset Local(DateTime d) => new(DateTime.SpecifyKind(d, DateTimeKind.Local));
        yield return ("Start of this year", Local(new DateTime(today.Year, 1, 1)));
        foreach (var y in new[] { 1, 3, 5, 10 }) yield return ($"{y} year{(y == 1 ? "" : "s")} ago", Local(today.AddYears(-y)));
    }

    /// <summary>The picker with a quick-dates button after it; picking one sets the picker's date (its DateChanged runs).</summary>
    private static Grid WithDatePresets(CalendarDatePicker picker)
    {
        var g = new Grid { ColumnSpacing = 4 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.HorizontalAlignment = picker.HorizontalAlignment;
        picker.HorizontalAlignment = HorizontalAlignment.Stretch;
        g.Children.Add(picker);
        var menu = new MenuFlyout();
        foreach (var (title, date) in DatePresetList())
        {
            var item = new MenuFlyoutItem { Text = title };
            item.Click += (_, _) => picker.Date = date;
            menu.Items.Add(item);
        }
        var b = new Button { Content = new FontIcon { Glyph = "", FontSize = 14 }, Flyout = menu, Padding = new Thickness(8, 6, 8, 6), VerticalAlignment = VerticalAlignment.Bottom };
        ToolTipService.SetToolTip(b, "Quick dates");
        Grid.SetColumn(b, 1);
        g.Children.Add(b);
        if (Environment.GetEnvironmentVariable("CHARTIZER_DATE_PRESETS") is { Length: > 0 })
            b.Loaded += async (_, _) => { await Task.Delay(600); menu.ShowAt(b); };
        return g;
    }
}
