using System.IO.Pipes;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace Chartizer;

/// <summary>AI control (MCP): serves the core's command layer (core/chartizer-ffi control module) to the chartizer-mcp
/// bridge over the named pipe \\.\pipe\chartizer-control-&lt;user&gt; (only this user can open it), only while
/// Settings > "Allow AI control (MCP)" is on (off by default; saved as "aiControl" in prefs.json). Chart commands run
/// on the UI thread, network reads off it. Each change an agent makes shows a notice with Undo.
/// Debug hook: CHARTIZER_MCP=1 turns the server on without saving the setting; CHARTIZER_SOCKET overrides the pipe.</summary>
public sealed partial class MainWindow
{
    private CancellationTokenSource? controlCts;
    private InfoBar? agentBar;
    private int agentBarToken;

    private static string PipeName
    {
        get
        {
            if (Environment.GetEnvironmentVariable("CHARTIZER_SOCKET") is { Length: > 0 } o)
                return o.StartsWith(@"\\.\pipe\", StringComparison.OrdinalIgnoreCase) ? o[9..] : o;
            return "chartizer-control-" + (Environment.GetEnvironmentVariable("USERNAME") is { Length: > 0 } u ? u : Environment.UserName);
        }
    }

    private bool AIControlSaved()
    {
        try { return File.Exists(PrefsPath) && JsonNode.Parse(File.ReadAllText(PrefsPath)) is JsonObject p && (bool?)p["aiControl"] == true; }
        catch (Exception) { return false; }
    }

    /// <summary>At start: the server runs when the setting (or CHARTIZER_MCP) is on.</summary>
    private void InitControl()
    {
        if (AIControlSaved() || Environment.GetEnvironmentVariable("CHARTIZER_MCP") is { Length: > 0 }) StartControl();
    }

    /// <summary>The Settings switch: saved in prefs.json, then the server starts or stops.</summary>
    private void SetAIControl(bool on)
    {
        JsonObject file;
        try { file = File.Exists(PrefsPath) ? JsonNode.Parse(File.ReadAllText(PrefsPath)) as JsonObject ?? new() : new JsonObject(); }
        catch (JsonException) { file = new JsonObject(); }
        file["aiControl"] = on;
        Directory.CreateDirectory(ConfigDir);
        File.WriteAllText(PrefsPath, file.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        if (on) StartControl(); else StopControl();
    }

    /// <summary>The switch in the Settings dialog.</summary>
    private void AddAIControlSection(StackPanel panel)
    {
        panel.Children.Add(new TextBlock { Text = "AI control", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Margin = new Thickness(0, 8, 0, 0) });
        var t = new ToggleSwitch { Header = "Allow AI control (MCP)", IsOn = controlCts != null };
        t.Toggled += (_, _) => SetAIControl(t.IsOn);
        panel.Children.Add(t);
        panel.Children.Add(new TextBlock
        {
            Text = "Lets AI assistants on this computer use Chartizer through the chartizer-mcp bridge. Only this user account can connect; each change can be undone.",
            TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        });
    }

    private void StartControl()
    {
        if (controlCts != null) return;
        var cts = new CancellationTokenSource();
        controlCts = cts;
        _ = Task.Run(() => AcceptLoop(cts.Token));
    }

    private void StopControl()
    {
        controlCts?.Cancel();
        controlCts = null;
    }

    private async Task AcceptLoop(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            NamedPipeServerStream pipe;
            try
            {
                pipe = new NamedPipeServerStream(PipeName, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            }
            catch (Exception)
            {
                try { await Task.Delay(1000, ct); } catch (OperationCanceledException) { return; }
                continue;
            }
            try { await pipe.WaitForConnectionAsync(ct); }
            catch (Exception) { pipe.Dispose(); continue; }
            _ = Task.Run(() => Serve(pipe, ct));
        }
    }

    /// <summary>One connection: a JSON line in, a JSON line out, until it closes.</summary>
    private async Task Serve(NamedPipeServerStream pipe, CancellationToken ct)
    {
        using (pipe)
        {
            var utf8 = new UTF8Encoding(false);
            using var reader = new StreamReader(pipe, utf8, false, 4096, leaveOpen: true);
            using var writer = new StreamWriter(pipe, utf8, 4096, leaveOpen: true) { AutoFlush = true, NewLine = "\n" };
            try
            {
                while (!ct.IsCancellationRequested && pipe.IsConnected)
                {
                    var line = await reader.ReadLineAsync(ct);
                    if (line == null) break;
                    if (line.Trim().Length == 0) continue;
                    JsonNode answer;
                    try { answer = await Dispatch(JsonNode.Parse(line) as JsonObject); }
                    catch (Exception ex) { answer = new JsonObject { ["ok"] = false, ["error"] = ex.Message }; }
                    var output = (bool?)answer["ok"] == true
                        ? new JsonObject { ["ok"] = true, ["result"] = answer["result"]?.DeepClone() }
                        : new JsonObject { ["ok"] = false, ["error"] = answer["error"]?.DeepClone() ?? "Failed" };
                    await writer.WriteLineAsync(output.ToJsonString());
                }
            }
            catch (Exception) { }
        }
    }

    private Task<T> OnUi<T>(Func<T> f)
    {
        var tcs = new TaskCompletionSource<T>();
        if (!DispatcherQueue.TryEnqueue(() => { try { tcs.SetResult(f()); } catch (Exception ex) { tcs.SetException(ex); } }))
            tcs.SetException(new InvalidOperationException("App not ready"));
        return tcs.Task;
    }

    private Task<T> OnUiAsync<T>(Func<Task<T>> f)
    {
        var tcs = new TaskCompletionSource<T>();
        if (!DispatcherQueue.TryEnqueue(async () => { try { tcs.SetResult(await f()); } catch (Exception ex) { tcs.SetException(ex); } }))
            tcs.SetException(new InvalidOperationException("App not ready"));
        return tcs.Task;
    }

    private static JsonNode ControlError(string message) => new JsonObject { ["ok"] = false, ["error"] = message };

    private async Task<JsonNode> Dispatch(JsonObject? req)
    {
        if (req?["command"] is not JsonValue cv || !cv.TryGetValue<string>(out var name)) return ControlError("Bad request");
        var args = req["args"] as JsonObject ?? new JsonObject();
        if (name == "list") return JsonNode.Parse(Native.Control(IntPtr.Zero, """{"command":"list"}"""))!;
        var kind = (string?)Call(new { fn = "controlInfo", command = name })?["kind"] ?? "";
        switch (kind)
        {
            case "data":
                // Network reads: the chart's defaults from the UI thread, the call itself here.
                var state = await OnUi(() => ControlState());
                var q = new JsonObject { ["command"] = name, ["args"] = args.DeepClone(), ["state"] = state };
                return JsonNode.Parse(await Task.Run(() => Native.Control(IntPtr.Zero, q.ToJsonString())))!;
            case "shell":
                return await OnUiAsync(() => RunShellCommand(name, args));
            case "session":
                return await OnUi(() => RunSession(name, args, true));
            default:
                return JsonNode.Parse(Native.Control(IntPtr.Zero, req.ToJsonString()))!;
        }
    }

    /// <summary>What the core needs from the shell: the files it edits, the chart's defaults, the settings folder (sync
    /// tools) and the window's grid (grid tools).</summary>
    private JsonObject ControlState() => new()
    {
        ["watchlists"] = watchlistJson,
        ["layouts"] = layoutsFile,
        ["portfolios"] = ReadPortfolios(),
        ["demo"] = demo,
        ["symbol"] = Native.Symbol(chart),
        ["interval"] = Native.Interval(chart),
        ["localDir"] = ConfigDir,
        ["grid"] = new JsonObject { ["preset"] = gridPreset.DeepClone(), ["sync"] = gridSync.DeepClone() },
    };

    /// <summary>A chart command on the UI thread, then what it changed applied.</summary>
    private JsonNode RunSession(string name, JsonObject args, bool toast)
    {
        var q = new JsonObject { ["command"] = name, ["args"] = args.DeepClone(), ["state"] = ControlState() };
        string raw;
        lock (chartLock) raw = Native.Control(chart, q.ToJsonString());
        var r = JsonNode.Parse(raw) as JsonObject ?? new JsonObject { ["ok"] = false, ["error"] = "No answer" };
        if (r["changes"] is JsonObject ch) ApplyControlChanges(ch);
        if (toast && (bool?)r["mutates"] == true) ShowAgentNotice(name);
        return r;
    }

    private void ApplyControlChanges(JsonObject ch)
    {
        if (ch["watchlists"] is JsonValue w && w.TryGetValue<string>(out var wl))
        {
            watchlistJson = wl;
            SaveWatchlist();
            ShowWatchlist();
            RefreshQuotes();
        }
        if (ch["layouts"] is JsonValue l && l.TryGetValue<string>(out var lf))
        {
            layoutsFile = lf;
            Directory.CreateDirectory(ConfigDir);
            File.WriteAllText(LayoutsPath, JsonNode.Parse(lf)!.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        }
        if (ch["portfolios"] is JsonValue p && p.TryGetValue<string>(out var pf))
        {
            Directory.CreateDirectory(ConfigDir);
            File.WriteAllText(PortfoliosPath, pf);
            Native.Call(new JsonObject { ["fn"] = "setPortfolios", ["file"] = pf }.ToJsonString());
        }
        if ((bool?)ch["prefs"] == true && Cmd(new { cmd = "prefs" }) is JsonObject prefs)
        {
            prefs.Remove("dark");
            prefs.Remove("timeZoneTitle");
            SetPref(prefs);
        }
        var layout = ch["applyLayout"] as JsonObject;
        if (layout != null) ApplyLayout((JsonObject)layout.DeepClone());
        if ((bool?)ch["chart"] == true)
        {
            SaveChartSettings();
            SyncHeader();
        }
        if ((bool?)ch["reload"] == true && layout == null) Load(null, null);
        // Volume profiles / net dollar volume need data beside the bars (a reload fetches it with them).
        if ((bool?)ch["extras"] == true && (bool?)ch["reload"] != true) LoadExtras();
        if (ch["themes"] is JsonValue th && th.TryGetValue<string>(out var themes))
        {
            try { Directory.CreateDirectory(ConfigDir); File.WriteAllText(ThemesPath, themes); } catch (IOException) { }
            ApplyPrefsAll(new JsonObject());
            Canvas.Invalidate();
        }
        if (ch["sync"] is JsonObject sync)
        {
            if (sync["reload"] is JsonArray files)
            {
                ReloadSynced(files.Select(f => (string?)f ?? "").Where(f => f.Length > 0).ToHashSet());
                syncStamp = (string?)SyncCall(new JsonObject { ["fn"] = "syncStamp" })?["stamp"] ?? syncStamp;
                syncPendingStamp = null;
            }
            syncShow?.Invoke(SyncCall(new JsonObject { ["fn"] = "syncStatus" }));
        }
        if (ch["grid"] is JsonObject grid)
        {
            if (grid["preset"] is JsonObject preset) SetPreset(preset);
            if (grid["select"] is JsonValue sel && sel.TryGetValue<int>(out var index) && index >= 0 && index < cells.Count)
            {
                Activate(index);
                PlaceLegend();
            }
            if (grid["sync"] is JsonObject gs)
            {
                gridSync = (JsonObject)gs.DeepClone();
                FollowActive();
                SaveGrid();
                Canvas.Invalidate();
            }
        }
    }

    /// <summary>The notice after an agent's change, with Undo.</summary>
    private void ShowAgentNotice(string name)
    {
        var bar = agentBar;
        if (bar == null)
        {
            bar = new InfoBar
            {
                Title = "AI agent",
                Severity = InfoBarSeverity.Informational,
                IsClosable = true,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 96),
            };
            var undo = new Button { Content = "Undo" };
            var b = bar;
            undo.Click += (_, _) =>
            {
                b.IsOpen = false;
                RunSession("undo", new JsonObject(), false);
            };
            bar.ActionButton = undo;
            Grid.SetRowSpan(bar, 2);
            Grid.SetColumnSpan(bar, 2);
            Root.Children.Add(bar);
            agentBar = bar;
        }
        bar.Message = name.Replace('_', ' ');
        bar.IsOpen = true;
        var token = ++agentBarToken;
        _ = Task.Delay(6000).ContinueWith(_ => DispatcherQueue.TryEnqueue(() => { if (token == agentBarToken) bar.IsOpen = false; }));
    }

    /// <summary>Commands the shell runs itself.</summary>
    private async Task<JsonNode> RunShellCommand(string name, JsonObject args)
    {
        switch (name)
        {
            case "screenshot":
                var png = await WindowPng();
                return png == null ? ControlError("No window to capture") : new JsonObject { ["ok"] = true, ["result"] = new JsonObject { ["image_png_base64"] = Convert.ToBase64String(png) } };
            case "open_panel":
                var panel = (string?)args["panel"] ?? "";
                Task? open = panel switch
                {
                    "financials" => OpenFinancials(),
                    "curve" => OpenCurve(),
                    "options" => OpenOptions(),
                    "portfolio" => OpenPortfolios(),
                    "settings" => OpenPrefs(),
                    _ => null,
                };
                if (open == null && panel is "search" or "none") return ControlError($"open_panel {panel} isn't available on Windows yet");
                if (open == null) return ControlError($"No panel {panel}");
                // The dialog stays open; its task ends when the person closes it.
                _ = open.ContinueWith(t => { _ = t.Exception; }, TaskContinuationOptions.OnlyOnFaulted);
                return new JsonObject { ["ok"] = true, ["result"] = new JsonObject { ["opened"] = panel } };
            default:
                return ControlError($"{name} isn't available on Windows");
        }
    }

    private async Task<byte[]?> WindowPng()
    {
        try
        {
            var rtb = new RenderTargetBitmap();
            await rtb.RenderAsync(Root);
            var pixels = await rtb.GetPixelsAsync();
            using var stream = new InMemoryRandomAccessStream();
            var enc = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
            enc.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)rtb.PixelWidth, (uint)rtb.PixelHeight, 96, 96, pixels.ToArray());
            await enc.FlushAsync();
            stream.Seek(0);
            var bytes = new byte[stream.Size];
            await stream.AsStream().ReadAsync(bytes);
            return bytes;
        }
        catch (Exception) { return null; }
    }
}
