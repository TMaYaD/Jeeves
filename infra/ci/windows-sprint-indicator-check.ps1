# Check the running Sprint in the real Windows tray (#1487): the icon is there,
# its minutes keep changing while the window is minimised, a click opens Focus
# Mode and restores the window, and Stop in its menu takes it away.
#
# Nobody can click a tray icon on a runner, so this posts the window the
# messages Explorer posts on a click. The badge on the taskbar button cannot be
# read back.
#
# It runs the real app, so it runs in CI only.
#
# Usage: infra/ci/windows-sprint-indicator-check.ps1
# Run it after `flutter build windows --debug -t integration_test/sprint_indicator_launch.dart`.

$ErrorActionPreference = 'Stop'

if ($env:CI -ne 'true') {
    throw 'This runs the real app: it runs only where CI=true.'
}

$repository = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$program = Join-Path $repository 'app\build\windows\x64\runner\Debug\jeeves.exe'
$record = Join-Path $env:APPDATA 'loonyb.in\Jeeves\sprint_indicator.txt'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class Tray
{
    [StructLayout(LayoutKind.Sequential)]
    private struct NotifyIconIdentifier
    {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public Guid guidItem;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int left, top, right, bottom;
    }

    [DllImport("shell32.dll")]
    private static extern int Shell_NotifyIconGetRect(
        ref NotifyIconIdentifier identifier, out Rect location);

    [DllImport("user32.dll")]
    public static extern bool PostMessage(IntPtr window, uint message, IntPtr wparam, IntPtr lparam);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr window, int command);

    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr window);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string className, string windowName);

    // S_OK when the tray holds the window's icon.
    public static int IconResult(IntPtr window, uint id)
    {
        var identifier = new NotifyIconIdentifier();
        identifier.cbSize = (uint)Marshal.SizeOf(typeof(NotifyIconIdentifier));
        identifier.hWnd = window;
        identifier.uID = id;
        Rect location;
        return Shell_NotifyIconGetRect(ref identifier, out location);
    }
}
'@

# The tray id and callback message of app/windows/runner/sprint_indicator.cpp.
$trayIconId = 1
$trayMessage = 0x8001 # WM_APP + 1
$ninSelect = 0x0400
$wmContextMenu = 0x007B
$wmKeyDown = 0x0100
$vkReturn = 0x0D
$vkUp = 0x26
$swMinimize = 6

function Get-Lines {
    if (-not (Test-Path $record)) { return @() }
    @(Get-Content $record | Where-Object { $_ })
}

function Get-Shown {
    @(Get-Lines | Where-Object { $_ -like 'shown *' })
}

function Wait-For([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while (-not (& $Condition)) {
        if ((Get-Date) -gt $deadline) { throw $Failure }
        Start-Sleep -Milliseconds 500
    }
}

function Send-Window([IntPtr]$Window, [int]$Message, [int]$WParam, [int]$LParam) {
    if (-not [Tray]::PostMessage($Window, $Message, [IntPtr]$WParam, [IntPtr]$LParam)) {
        throw "Could not post message $Message to Jeeves."
    }
}

# An earlier step's app may still be closing, and only one copy runs.
Wait-For { @(Get-Process -Name jeeves -ErrorAction SilentlyContinue).Count -eq 0 } 30 'Jeeves is already running.'
if (Test-Path $record) { Remove-Item $record }

$process = $null
try {
    $process = Start-Process -FilePath $program -PassThru
    Wait-For { (Get-Shown).Count -ge 1 } 120 'The program showed no Sprint.'
    Wait-For { $process.Refresh(); $process.MainWindowHandle -ne 0 } 30 'Jeeves showed no window.'
    $window = $process.MainWindowHandle

    # 1. The tray holds the icon.
    Wait-For { [Tray]::IconResult($window, $trayIconId) -eq 0 } 30 'The tray holds no icon.'

    # 2. Minimised, the minutes still change and are still drawn.
    $null = [Tray]::ShowWindow($window, $swMinimize)
    Wait-For { [Tray]::IsIconic($window) } 10 'The window did not minimise.'
    $before = (Get-Shown).Count
    Wait-For { (Get-Shown).Count -ge $before + 2 } 30 'No further minutes were shown while minimised.'
    if ((Get-Lines) -contains 'drawing failed') { throw 'An icon could not be drawn.' }

    # 3. A click on the icon.
    Send-Window $window $trayMessage 0 $ninSelect
    Wait-For { (Get-Lines) -contains 'open' } 10 'A click on the icon did not open Focus Mode.'
    Wait-For { -not [Tray]::IsIconic($window) } 10 'Open did not restore the minimised window.'

    # 4. The menu, at (100, 100): Up chooses its last entry, Stop.
    Send-Window $window $trayMessage ((100 -shl 16) -bor 100) $wmContextMenu
    Wait-For { [Tray]::FindWindow('#32768', $null) -ne [IntPtr]::Zero } 10 'No menu opened.'
    Send-Window $window $wmKeyDown $vkUp 0
    Send-Window $window $wmKeyDown $vkReturn 0
    Wait-For { (Get-Lines) -contains 'stop' } 10 'Stop in the menu did not reach the app.'
    Wait-For { [Tray]::IconResult($window, $trayIconId) -ne 0 } 10 'The icon is still in the tray.'

    Write-Host 'The running Sprint was in the tray, changed while minimised, opened and stopped.'
}
catch {
    Write-Host '--- recorded ---'
    Get-Lines | Write-Host
    throw
}
finally {
    if ($process) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
}
