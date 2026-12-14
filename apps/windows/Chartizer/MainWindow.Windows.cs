using System.Text.Json.Nodes;

namespace Chartizer;

/// <summary>The app's windows (ChartWindowState on the Mac): each MainWindow is one window with its own chart grid;
/// they share the watchlists, layouts and prefs. grid.json keeps them all, {"windows": [snapshot + "id"]}, the main
/// window first (an older grid.json, one snapshot, is the main window's). Window numbers (AI control's `window`) are
/// the order they were opened in, the main window 1.</summary>
public sealed partial class MainWindow
{
    private const string MainWindowId = "main";
    /// <summary>The open windows, in window-number order.</summary>
    private static readonly List<MainWindow> OpenWindows = new();
    private string windowId = MainWindowId;
    private bool IsMainWindow => windowId == MainWindowId;

    /// <summary>This window's number (1-based).</summary>
    private int WindowNumber => OpenWindows.IndexOf(this) + 1;

    /// <summary>The windows grid.json keeps (an older single snapshot read as the main window's).</summary>
    private static JsonArray SavedWindows()
    {
        if (!File.Exists(GridPath)) return new JsonArray();
        JsonNode? saved;
        try { saved = JsonNode.Parse(File.ReadAllText(GridPath)); } catch { return new JsonArray(); }
        if (saved?["windows"] is JsonArray list) return (JsonArray)list.DeepClone();
        if (saved is JsonObject one && one["preset"] != null)
        {
            var main = (JsonObject)one.DeepClone();
            main["id"] = MainWindowId;
            return new JsonArray(main);
        }
        return new JsonArray();
    }

    /// <summary>This window's saved snapshot, or null.</summary>
    private JsonObject? SavedWindow() =>
        SavedWindows().OfType<JsonObject>().FirstOrDefault(w => (string?)w["id"] == windowId) is { } w ? (JsonObject)w.DeepClone() : null;

    /// <summary>Writes this window's snapshot into grid.json, keeping the other windows'.</summary>
    private void WriteWindow(JsonObject snap)
    {
        snap["id"] = windowId;
        var list = SavedWindows();
        var at = list.Select((w, i) => (w, i)).FirstOrDefault(p => (string?)p.w?["id"] == windowId);
        if (at.w != null) list[at.i] = snap; else list.Add(snap);
        Directory.CreateDirectory(ConfigDir);
        File.WriteAllText(GridPath, new JsonObject { ["windows"] = list }.ToJsonString());
    }

    /// <summary>Forgets a closed window's snapshot.</summary>
    private static void ForgetWindow(string id)
    {
        var list = SavedWindows();
        var keep = new JsonArray(list.Where(w => (string?)w?["id"] != id).Select(w => w!.DeepClone()).ToArray());
        if (keep.Count == list.Count) return;
        File.WriteAllText(GridPath, new JsonObject { ["windows"] = keep }.ToJsonString());
    }
}
