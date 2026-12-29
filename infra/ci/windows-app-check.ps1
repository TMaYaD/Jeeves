# Check the Windows app as its user meets it (#1472): the real `make windows`
# opens a window titled Jeeves without a runtime error, closing the window ends
# the app, and its two stores are in AppData, not in Documents.
#
# The on-device tests drive widgets from inside the app. Neither they nor the
# headless tests run `make windows`, see the window's title or close it.
#
# It opens an app that uses the real Jeeves store, so it runs in CI only.
#
# Usage: infra/ci/windows-app-check.ps1
# Run it after the app has used its stores once, so there is data to find.

$ErrorActionPreference = 'Stop'

if ($env:CI -ne 'true') {
    throw 'This drives the real app over the real Jeeves store: it runs only where CI=true.'
}

$repository = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$work = Join-Path ([IO.Path]::GetTempPath()) "jeeves-windows-check-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
$standardOutput = Join-Path $work 'output.log'
$standardError = Join-Path $work 'error.log'

function Read-Output {
    @($standardOutput, $standardError) |
        Where-Object { Test-Path $_ } |
        ForEach-Object { Get-Content -Raw $_ }
}

function Get-JeevesWindow {
    Get-Process -Name jeeves -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowTitle -ceq 'Jeeves' } |
        Select-Object -First 1
}

if (Get-Process -Name jeeves -ErrorAction SilentlyContinue) {
    throw 'Jeeves is already running, so its window would not be the one make opens.'
}

# Git Bash, as the README says to run it.
$bash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
$make = Start-Process -FilePath $bash -ArgumentList '-c', '"make windows"' `
    -WorkingDirectory $repository -PassThru `
    -RedirectStandardOutput $standardOutput -RedirectStandardError $standardError

try {
    $deadline = (Get-Date).AddMinutes(10)
    while (-not ($app = Get-JeevesWindow)) {
        if ($make.HasExited) { throw 'make windows ended before a window titled Jeeves appeared.' }
        if ((Get-Date) -gt $deadline) { throw 'No window titled Jeeves appeared within 10 minutes.' }
        Start-Sleep -Seconds 1
    }
    # The window is there before the app has finished starting.
    Start-Sleep -Seconds 15

    # Keep the handle, so the process can still be waited for once it is gone.
    $null = $app.Handle
    if (-not $app.CloseMainWindow()) { throw 'The Jeeves window would not take a close request.' }
    if (-not $app.WaitForExit(10000)) { throw 'Jeeves was still running 10 seconds after its window was closed.' }
    if (-not $make.WaitForExit(60000)) { throw 'make windows was still running a minute after Jeeves closed.' }

    $output = (Read-Output) -join "`n"
    foreach ($fault in 'Unhandled exception', 'EXCEPTION CAUGHT BY', 'MissingPluginException') {
        if ($output.Contains($fault)) { throw "The app's output contains '$fault'." }
    }
    # Without this line the output is not the running app's, and shows nothing.
    if (-not $output.Contains('Dart VM Service')) {
        throw "The output has no 'Dart VM Service' line, so the app's own output was not captured."
    }

    $appData = Join-Path $env:APPDATA 'loonyb.in\Jeeves'
    $documents = [Environment]::GetFolderPath('MyDocuments')
    foreach ($store in 'jeeves_domain.sqlite', 'jeeves_sync.sqlite') {
        if (-not (Test-Path (Join-Path $appData $store))) { throw "$store is not in $appData." }
        if (Test-Path (Join-Path $documents $store)) { throw "$store is in $documents." }
    }

    Write-Host 'make windows opened Jeeves, closing it ended it, and its stores are in AppData.'
}
catch {
    Write-Host '--- output of make windows ---'
    Read-Output | Write-Host
    throw
}
finally {
    if (-not $make.HasExited) { & taskkill /T /F /PID $make.Id | Out-Null }
    Get-Process -Name jeeves -ErrorAction SilentlyContinue | Stop-Process -Force
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
