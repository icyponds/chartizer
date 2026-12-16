using Microsoft.UI.Xaml;

namespace Chartizer;

public partial class App : Application
{
    private Window? window;

    public App()
    {
        // Crashes go next to the screenshot (debug hook) or into %TEMP%, so a CI run or a user can report them.
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Report(e.ExceptionObject);
        UnhandledException += (_, e) => Report(e.Exception);
        InitializeComponent();
        if (Environment.GetEnvironmentVariable("CHARTIZER_DARK") is { Length: > 0 })
            RequestedTheme = ApplicationTheme.Dark;
        // Settings > Appearance set to Light or Dark: the whole app in that theme from the start (backdrop, frame, the
        // brushes read from the app's resources), not only the window's content (MainWindow.ApplyWindowTheme).
        else if (MainWindow.SavedAppTheme() is ApplicationTheme t)
            RequestedTheme = t;
    }

    internal static void Report(object? e)
    {
        var shot = Environment.GetEnvironmentVariable("CHARTIZER_SCREENSHOT");
        var path = shot is { Length: > 0 } ? shot + ".crash.txt" : Path.Combine(Path.GetTempPath(), "chartizer-crash.txt");
        try { File.WriteAllText(path, e?.ToString() ?? "unknown error"); } catch { }
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try
        {
            window = new MainWindow();
            window.Activate();
            MainWindow.RestoreSavedWindows();
        }
        catch (Exception e)
        {
            Report(e);
            throw;
        }
    }
}
