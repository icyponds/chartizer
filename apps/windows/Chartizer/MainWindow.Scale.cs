using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;

namespace Chartizer;

/// <summary>The price scale (ScaleControls.swift): the % log invert ETH auto capsule in the chart's corner, dragging the
/// price axis to stretch or squeeze it (auto-fit goes off), double-clicking the axis to fit again. The switches are the
/// core's (setScale), saved with the chart settings; ETH is a pref. Debug hook: CHARTIZER_SCALE=invert,log,percent,noauto,stretch,pane.</summary>
public sealed partial class MainWindow
{
    private bool axisDrag, paneAxisDrag;
    private double axisStartY;

    /// <summary>Brings the capsule in step with the active chart (after loads, layouts, agent changes).</summary>
    private void SyncScaleButtons(JsonNode? s = null)
    {
        s ??= Cmd(new { cmd = "scale" });
        if (s == null || s["log"] == null) return;
        PercentButton.IsChecked = (bool?)s["percent"] == true;
        LogButton.IsChecked = (bool?)s["log"] == true;
        InvertButton.IsChecked = (bool?)s["inverted"] == true;
        AutoButton.IsChecked = (bool?)s["autoScale"] == true;
        EthButton.IsChecked = (bool?)s["eth"] == true;
        EthButton.Visibility = (bool?)s["ethApplies"] == true ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Scale_Click(object sender, RoutedEventArgs e)
    {
        var key = sender == PercentButton ? "percent" : sender == LogButton ? "log" : sender == InvertButton ? "inverted" : sender == EthButton ? "eth" : "autoScale";
        var on = (sender as ToggleButton)?.IsChecked == true;
        var r = Cmd(new JsonObject { ["cmd"] = "setScale", [key] = on });
        SaveChartSettings();
        if ((bool?)r?["prefs"] == true)
        {
            // ETH is a pref: every chart takes it.
            ApplyPrefsAll(new JsonObject { ["chart.eth"] = on });
            SavePrefs();
        }
        SyncScaleButtons(r);
        if ((bool?)r?["reload"] == true) Load(null, null);
        Canvas.Invalidate();
    }

    /// <summary>A press on the price axis starts stretching it (true: the press is the axis's).</summary>
    private bool AxisDragBegin(Windows.Foundation.Point p, PointerRoutedEventArgs e)
    {
        // An indicator pane's axis stretches that pane (saved with the indicator as its paneScale).
        if (Cmd(new { cmd = "paneAxisBegin", x = p.X, y = p.Y })?["pane"] is JsonValue)
        {
            paneAxisDrag = true;
            axisStartY = p.Y;
            Canvas.CapturePointer(e.Pointer);
            return true;
        }
        if ((bool?)Cmd(new { cmd = "scaleDragBegin", x = p.X, y = p.Y })?["axis"] != true) return false;
        axisDrag = true;
        axisStartY = p.Y;
        Canvas.CapturePointer(e.Pointer);
        return true;
    }

    private bool AxisDragMove(Windows.Foundation.Point p)
    {
        if (paneAxisDrag)
        {
            Cmd(new { cmd = "paneAxisTo", dy = p.Y - axisStartY });
            Canvas.Invalidate();
            return true;
        }
        if (!axisDrag) return false;
        SyncScaleButtons(Cmd(new { cmd = "scaleDragTo", dy = p.Y - axisStartY }));
        Canvas.Invalidate();
        return true;
    }

    private bool AxisDragEnd(PointerRoutedEventArgs e)
    {
        if (paneAxisDrag)
        {
            paneAxisDrag = false;
            Canvas.ReleasePointerCapture(e.Pointer);
            Cmd(new { cmd = "paneAxisEnd" });
            SaveChartSettings();
            Canvas.Invalidate();
            return true;
        }
        if (!axisDrag) return false;
        axisDrag = false;
        Canvas.ReleasePointerCapture(e.Pointer);
        SyncScaleButtons(Cmd(new { cmd = "scaleDragEnd" }));
        SaveChartSettings();
        Canvas.Invalidate();
        return true;
    }

    /// <summary>A double-click on the price axis fits the prices again (auto back on).</summary>
    private bool AxisDoubleClick(Windows.Foundation.Point p)
    {
        if (Cmd(new { cmd = "paneAxisReset", x = p.X, y = p.Y })?["pane"] is JsonValue)
        {
            SaveChartSettings();
            Canvas.Invalidate();
            return true;
        }
        if ((bool?)Cmd(new { cmd = "scaleDragBegin", x = p.X, y = p.Y })?["axis"] != true) return false;
        Cmd(new { cmd = "scaleDragEnd" });
        SyncScaleButtons(Cmd(new { cmd = "resetScale" }));
        SaveChartSettings();
        Canvas.Invalidate();
        return true;
    }

    /// <summary>Debug hook: CHARTIZER_SCALE=invert,log,percent,noauto (switches) or stretch (the axis dragged 120 px
    /// down from its middle), applied after the first load; not saved.</summary>
    private void ScaleDebug()
    {
        if (Environment.GetEnvironmentVariable("CHARTIZER_SCALE") is not { Length: > 0 } hook) return;
        foreach (var part in hook.Split(',').Select(x => x.Trim().ToLowerInvariant()))
        {
            switch (part)
            {
                case "invert": Cmd(new { cmd = "setScale", inverted = true }); break;
                case "log": Cmd(new { cmd = "setScale", log = true }); break;
                case "percent": Cmd(new { cmd = "setScale", percent = true }); break;
                case "noauto": Cmd(new { cmd = "setScale", autoScale = false }); break;
                case "stretch":
                    double w = Canvas.ActualWidth, h = Canvas.ActualHeight;
                    // The core takes the axis's place from the size it last drew at.
                    lock (chartLock) Native.Render(chart, w, h);
                    if ((bool?)Cmd(new { cmd = "scaleDragBegin", x = w - 20, y = h / 2 })?["axis"] == true)
                    {
                        Cmd(new { cmd = "scaleDragTo", dy = 120.0 });
                        Cmd(new { cmd = "scaleDragEnd" });
                    }
                    break;
                case "pane":
                    // The first indicator pane's axis dragged 120 px up (stretched); saved like a real drag.
                    double pw = Canvas.ActualWidth, ph = Canvas.ActualHeight;
                    lock (chartLock) Native.Render(chart, pw, ph);
                    for (var y = ph - 40; y > ph / 2; y -= 10)
                        if (Cmd(new { cmd = "paneAxisBegin", x = pw - 20, y })?["pane"] is JsonValue)
                        {
                            Cmd(new { cmd = "paneAxisTo", dy = -120.0 });
                            Cmd(new { cmd = "paneAxisEnd" });
                            SaveChartSettings();
                            break;
                        }
                    break;
            }
        }
        SyncScaleButtons();
        Canvas.Invalidate();
    }
}
