using Microsoft.UI.Xaml;

namespace Chartizer;

public partial class App : Application
{
    private Window? window;

    public App()
    {
        InitializeComponent();
        if (Environment.GetEnvironmentVariable("CHARTIZER_DARK") is { Length: > 0 })
            RequestedTheme = ApplicationTheme.Dark;
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new MainWindow();
        window.Activate();
    }
}
