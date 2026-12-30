# Check that pressing a button of a toast reaches Jeeves on Windows (#1474):
# with the app closed, Windows starts it and the press arrives exactly once;
# with it running, the press arrives there and no second copy starts.
#
# Nobody can click a toast on a runner, so this does what Windows does on a
# click: it creates the COM object the plugin registered for the app and calls
# its activation method.
#
# It writes to the machine-wide registry, so it runs in CI only.
#
# Usage: infra/ci/windows-toast-launch-check.ps1
# Run it after `flutter build windows --debug -t integration_test/windows_toast_launch.dart`.

$ErrorActionPreference = 'Stop'

if ($env:CI -ne 'true') {
    throw 'This writes to the machine-wide registry: it runs only where CI=true.'
}

$repository = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$program = Join-Path $repository 'app\build\windows\x64\runner\Debug\jeeves.exe'
$responses = Join-Path $env:APPDATA 'loonyb.in\Jeeves\toast_responses.txt'

# The activation GUID and app id of app/lib/services/windows_toasts.dart.
$guid = '2630b2a3-8c95-4417-bb03-ae57f6d1e3c6'
$appId = 'loonyb.in.jeeves'
$classKey = "Software\Classes\CLSID\{$guid}"

function Get-Jeeves {
    @(Get-Process -Name jeeves -ErrorAction SilentlyContinue)
}

function Wait-For([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while (-not (& $Condition)) {
        if ((Get-Date) -gt $deadline) { throw $Failure }
        Start-Sleep -Milliseconds 500
    }
}

# The lines of the responses file, `ready` aside.
function Get-Responses {
    if (-not (Test-Path $responses)) { return @() }
    @(Get-Content $responses | Where-Object { $_ -and $_ -ne 'ready' })
}

function Test-Ready {
    (Test-Path $responses) -and (@(Get-Content $responses) -contains 'ready')
}

function Close-Jeeves {
    foreach ($process in Get-Jeeves) {
        # Keep the handle, so the process can still be waited for once it is gone.
        $null = $process.Handle
        Wait-For { $process.Refresh(); $process.HasExited -or $process.MainWindowHandle -ne 0 } 30 'Jeeves showed no window.'
        if (-not $process.HasExited) { $null = $process.CloseMainWindow() }
        if (-not $process.WaitForExit(10000)) { throw 'Jeeves was still running 10 seconds after its window was closed.' }
    }
}

# Exactly these responses, and still so a little later: a press that arrived
# twice would show by then.
function Assert-Responses([string[]]$Expected) {
    Wait-For { (Get-Responses).Count -ge $Expected.Count } 30 "No response within 30 seconds; wanted $($Expected.Count)."
    Start-Sleep -Seconds 5
    $actual = Get-Responses
    if (($actual -join "`n") -cne ($Expected -join "`n")) {
        throw "Responses are [$($actual -join ' | ')], not [$($Expected -join ' | ')]."
    }
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

// NotificationActivationCallback.h
[ComImport, Guid("53E31837-6600-4A81-9395-75CFFE746F94"),
 InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface INotificationActivationCallback
{
    void Activate(
        [MarshalAs(UnmanagedType.LPWStr)] string appUserModelId,
        [MarshalAs(UnmanagedType.LPWStr)] string invokedArgs,
        IntPtr data,
        uint count);
}

public static class ToastPress
{
    public static void Press(Guid activator, string appUserModelId, string arguments)
    {
        var type = Type.GetTypeFromCLSID(activator, true);
        var callback = (INotificationActivationCallback)Activator.CreateInstance(type);
        callback.Activate(appUserModelId, arguments, IntPtr.Zero, 0);
        Marshal.ReleaseComObject(callback);
    }
}
'@

# An earlier step's app may still be closing, and only one copy runs.
Wait-For { (Get-Jeeves).Count -eq 0 } 30 'Jeeves is already running.'
if (Test-Path $responses) { Remove-Item $responses }

try {
    # 1. A first run registers the app with Windows.
    $null = Start-Process -FilePath $program -PassThru
    Wait-For { Test-Ready } 120 'The program did not get ready.'
    Close-Jeeves
    Remove-Item $responses

    # 2. What Windows starts on a press. The runner works as administrator, and
    # COM ignores a per-user class then, so it is copied machine-wide.
    $command = (Get-ItemProperty -LiteralPath "HKCU:\$classKey\LocalServer32").'(default)'
    if (-not $command.Contains($program) -or -not $command.EndsWith('----AppNotificationActivated:')) {
        throw "The registered command is '$command'."
    }
    $null = New-Item -Path "HKLM:\$classKey\LocalServer32" -Force -Value $command

    # 3 and 4. Closed: the press starts it, and arrives once.
    [ToastPress]::Press($guid, $appId, 'action:snooze_default|ci:closed|check')
    $first = "snooze_default`tci:closed|check"
    Assert-Responses @($first)

    # 5. Running: the press arrives there.
    [ToastPress]::Press($guid, $appId, 'action:skip_today|ci:running|check')
    Assert-Responses @($first, "skip_today`tci:running|check")
    if ((Get-Jeeves).Count -ne 1) { throw "$((Get-Jeeves).Count) copies of Jeeves are running after a press." }

    # 6. A second start by hand leaves one copy.
    $second = Start-Process -FilePath $program -PassThru
    $null = $second.Handle
    if (-not $second.WaitForExit(30000)) { throw 'A second copy of Jeeves was still running after 30 seconds.' }
    if ((Get-Jeeves).Count -ne 1) { throw "$((Get-Jeeves).Count) copies of Jeeves are running after a second start." }
    Close-Jeeves

    Write-Host 'A toast button started the closed app and arrived once, reached the running app, and only one copy ran.'
}
catch {
    if (Test-Path $responses) {
        Write-Host '--- responses ---'
        Get-Content $responses | Write-Host
    }
    throw
}
finally {
    Get-Jeeves | Stop-Process -Force
    Remove-Item -LiteralPath "HKCU:\$classKey", "HKLM:\$classKey" -Recurse -Force -ErrorAction SilentlyContinue
}
