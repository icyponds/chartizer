using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;

namespace Chartizer;

/// <summary>Watchlist editing: the list menu, the add flyout, row menus and drag to reorder. Every edit is a JSON
/// operation the Rust core applies (WatchlistFile::apply), the same ones the Linux and Android apps send.</summary>
public sealed partial class MainWindow
{
    private string CurrentListId = "", CurrentListName = "";
    private List<(string Id, string Name)> ListNames = new();
    private bool reorderPending;

    private void Edit(JsonObject op)
    {
        var next = Native.WatchlistApply(watchlistJson, op.ToJsonString());
        if (next == null) return;
        watchlistJson = next;
        SaveWatchlist();
        ShowWatchlist();
        var kind = (string?)op["op"];
        if (kind is "add" or "select" or "newList") RefreshQuotes();
    }

    private static JsonObject Op(string op, params (string Key, JsonNode? Value)[] args)
    {
        var o = new JsonObject { ["op"] = op };
        foreach (var (k, v) in args) o[k] = v;
        return o;
    }

    private List<string> Sections() => rows.Where(r => r.IsSection).Select(r => r.Name).ToList();

    private static string Title(string s) => string.Join(' ', s.Split(' ').Select(w => w.Length == 0 ? w : char.ToUpper(w[0]) + w[1..].ToLower()));

    private async Task<string?> AskName(string title, string initial = "")
    {
        var box = new TextBox { Text = initial, Width = 280 };
        box.SelectAll();
        var d = new ContentDialog
        {
            Title = title, Content = box, PrimaryButtonText = "Save", CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary, XamlRoot = Root.XamlRoot,
        };
        return await d.ShowAsync() == ContentDialogResult.Primary && box.Text.Trim().Length > 0 ? box.Text.Trim() : null;
    }

    // MARK: List menu

    private void ListButton_Click(object sender, RoutedEventArgs e) => ListMenu().ShowAt(ListButton);

    private MenuFlyout ListMenu()
    {
        var m = new MenuFlyout();
        foreach (var (id, name) in ListNames)
        {
            var item = new RadioMenuFlyoutItem { Text = name, IsChecked = id == CurrentListId, GroupName = "lists" };
            item.Click += (_, _) => Edit(Op("select", ("id", id)));
            m.Items.Add(item);
        }
        m.Items.Add(new MenuFlyoutSeparator());
        void Add(string text, string glyph, Action a)
        {
            var i = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph } };
            i.Click += (_, _) => a();
            m.Items.Add(i);
        }
        Add("New list…", "", async () => { if (await AskName("New watchlist") is { } n) Edit(Op("newList", ("name", n), ("id", Native.NewId()))); });
        Add("Rename list…", "", async () => { if (await AskName("Rename watchlist", CurrentListName) is { } n) Edit(Op("renameList", ("id", CurrentListId), ("name", n))); });
        Add("Move list up", "", () => Edit(Op("moveList", ("id", CurrentListId), ("by", -1))));
        Add("Move list down", "", () => Edit(Op("moveList", ("id", CurrentListId), ("by", 1))));
        Add("Add section…", "", async () => { if (await AskName("New section") is { } n) Edit(Op("addSection", ("name", n))); });
        m.Items.Add(new MenuFlyoutSeparator());
        Add("Delete list", "", async () =>
        {
            var d = new ContentDialog
            {
                Title = $"Delete “{CurrentListName}”?", Content = "Its symbols are removed with it.",
                PrimaryButtonText = "Delete", CloseButtonText = "Cancel", XamlRoot = Root.XamlRoot,
            };
            if (await d.ShowAsync() == ContentDialogResult.Primary) Edit(Op("deleteList", ("id", CurrentListId)));
        });
        return m;
    }

    // MARK: Add flyout

    private void AddFlyout_Opening(object sender, object e)
    {
        AddSection.Items.Clear();
        foreach (var s in Sections()) AddSection.Items.Add("In " + Title(s));
        AddSection.Items.Add("At the end");
        AddSection.SelectedIndex = 0;
        AddSection.Visibility = Sections().Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void AddSymbol_Click(object sender, RoutedEventArgs e) => AddFromFlyout();

    private void AddBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == Windows.System.VirtualKey.Enter) AddFromFlyout();
    }

    private void AddFromFlyout()
    {
        var sym = AddBox.Text.Trim();
        if (sym.Length == 0) return;
        var secs = Sections();
        JsonNode? sec = AddSection.SelectedIndex >= 0 && AddSection.SelectedIndex < secs.Count ? secs[AddSection.SelectedIndex] : null;
        Edit(Op("add", ("symbol", sym), ("section", sec)));
        AddBox.Text = "";
        AddFlyout.Hide();
    }

    // MARK: Row menus

    private void Row_RightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.DataContext is not Row r) return;
        RowMenu(r).ShowAt((FrameworkElement)sender, e.GetPosition((FrameworkElement)sender));
        e.Handled = true;
    }

    private void Row_Holding(object sender, HoldingRoutedEventArgs e)
    {
        if (e.HoldingState != Microsoft.UI.Input.HoldingState.Started || (sender as FrameworkElement)?.DataContext is not Row r) return;
        RowMenu(r).ShowAt((FrameworkElement)sender, e.GetPosition((FrameworkElement)sender));
        e.Handled = true;
    }

    private MenuFlyout RowMenu(Row r)
    {
        var m = new MenuFlyout();
        void Add(IList<MenuFlyoutItemBase> to, string text, Action a)
        {
            var i = new MenuFlyoutItem { Text = text };
            i.Click += (_, _) => a();
            to.Add(i);
        }
        if (r.IsSection)
        {
            Add(m.Items, "Rename section…", async () => { if (await AskName("Rename section", Title(r.Name)) is { } n) Edit(Op("renameSection", ("old", r.Name), ("name", n))); });
            Add(m.Items, "Remove header (keep tickers)", () => Edit(Op("removeSection", ("name", r.Name))));
            Add(m.Items, "Delete section and its tickers", () => Edit(Op("deleteSection", ("name", r.Name))));
            return m;
        }
        if (r.Index > 0) Add(m.Items, "Move up", () => Edit(Op("move", ("from", r.Index), ("to", r.Index - 1))));
        if (r.Index + 1 < rows.Count) Add(m.Items, "Move down", () => Edit(Op("move", ("from", r.Index), ("to", r.Index + 2))));
        var secs = Sections();
        if (secs.Count > 0)
        {
            var sub = new MenuFlyoutSubItem { Text = "Move to section" };
            foreach (var s in secs) Add(sub.Items, Title(s), () => Edit(Op("moveToSection", ("symbol", r.Symbol), ("section", s))));
            Add(sub.Items, "End of list", () => Edit(Op("moveToSection", ("symbol", r.Symbol), ("section", null))));
            m.Items.Add(sub);
        }
        m.Items.Add(new MenuFlyoutSeparator());
        Add(m.Items, "New section above…", async () => { if (await AskName("New section") is { } n) Edit(Op("addSection", ("name", n), ("before", r.Symbol))); });
        Add(m.Items, "Remove from watchlist", () => Edit(Op("remove", ("symbol", r.Symbol))));
        return m;
    }

    // MARK: Drag to reorder

    private void Watchlist_DragItemsStarting(object sender, DragItemsStartingEventArgs e) => reorderPending = true;

    private void Watchlist_DragItemsCompleted(ListViewBase sender, DragItemsCompletedEventArgs args)
    {
        if (!reorderPending || args.Items.FirstOrDefault() is not Row moved) return;
        reorderPending = false;
        var to = rows.IndexOf(moved);
        if (to < 0 || to == moved.Index) return;
        Edit(Op("move", ("from", moved.Index), ("to", to > moved.Index ? to + 1 : to)));
    }

    // MARK: Debug hooks (CI screenshots)

    private void ApplyDebugWatchlistOps()
    {
        if (Environment.GetEnvironmentVariable("CHARTIZER_WATCHLIST_OPS") is not { Length: > 0 } ops) return;
        foreach (var op in JsonNode.Parse(ops)?.AsArray() ?? new JsonArray())
            if (op != null && Native.WatchlistApply(watchlistJson, op.ToJsonString()) is { } next) watchlistJson = next;
        SaveWatchlist();
        ShowWatchlist();
    }

    private void OpenDebugPopup()
    {
        switch (Environment.GetEnvironmentVariable("CHARTIZER_POPUP"))
        {
            case "lists": ListMenu().ShowAt(ListButton); break;
            case "studies": OpenChartSettings(0); break;
            case "averages": OpenChartSettings(1); break;
            case "add": AddButton.Flyout?.ShowAt(AddButton); break;
            case "compare": CompareButton.Flyout?.ShowAt(CompareButton); break;
            case "grid": GridFlyout().ShowAt(GridButton); break;
            case "prefs": _ = OpenPrefs(); break;
            case "sync": syncScrollIntoView = true; _ = OpenPrefs(); break;
            case "data-sources": _ = OpenDataSources(); break;
            case "theme-edit": _ = OpenThemeEditorHook(); break;
            case "curve": _ = OpenCurve(); break;
            case "portfolios": _ = OpenPortfolios(); break;
            case "options": _ = OpenOptions(Environment.GetEnvironmentVariable("CHARTIZER_OPTIONS_PRESET")); break;
            case "financials": _ = OpenFinancials(Environment.GetEnvironmentVariable("CHARTIZER_FIN_TAB"), Environment.GetEnvironmentVariable("CHARTIZER_FIN_ANNUAL") is { Length: > 0 }); break;
            case "layouts": LayoutMenu().ShowAt(LayoutButton); break;
            case string r when r.StartsWith("row:") && int.TryParse(r[4..], out var i) && i < rows.Count:
                if (Watchlist.ContainerFromIndex(i) is FrameworkElement c) RowMenu(rows[i]).ShowAt(c, new Windows.Foundation.Point(120, 20));
                break;
        }
    }
}
