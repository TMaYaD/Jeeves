# Share into the installed Windows app (#1477): what is shared while Jeeves is
# closed waits in the package's own folder and becomes one Capture each when it
# opens, and what is shared while it is open is taken in without a restart.
#
# `share_check`, run inside the package, stands for Windows starting Jeeves with
# a share: it puts each item into a real DataPackage and runs the reader and the
# queue that jeeves.exe ships. Last, it shares through Windows' own share sheet,
# where Windows starts jeeves.exe itself.
#
# It writes into the real Jeeves store, so it runs in CI only, and only from
# windows-install-check.ps1, on the app that script has just installed and
# opened.

param(
    [Parameter(Mandatory = $true)][string]$PackageFamilyName,
    [Parameter(Mandatory = $true)][string]$StartId,
    [Parameter(Mandatory = $true)][string]$ShareCheck
)

$ErrorActionPreference = 'Stop'

if ($env:CI -ne 'true') {
    throw 'This shares into the real Jeeves store: it runs only where CI=true.'
}

$ShareCheck = (Resolve-Path $ShareCheck).Path
$packageData = Join-Path $env:LOCALAPPDATA "Packages\$PackageFamilyName"
$appId = $StartId.Split('!')[1]
# Outside AppData, which Windows redirects for a program inside the package.
$work = Join-Path $env:RUNNER_TEMP "jeeves-share-check-$PID"
New-Item -ItemType Directory -Force $work | Out-Null

function Wait-For([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while (-not (& $Condition)) {
        if ((Get-Date) -gt $deadline) { throw $Failure }
        Start-Sleep -Milliseconds 500
    }
}

function Get-Jeeves {
    @(Get-Process -Name jeeves -ErrorAction SilentlyContinue)
}

function Get-JeevesWindow {
    Get-Jeeves | Where-Object { $_.MainWindowTitle -ceq 'Jeeves' } | Select-Object -First 1
}

function Open-FromStart {
    Start-Process explorer.exe "shell:AppsFolder\$StartId"
    Wait-For { Get-JeevesWindow } 60 'No window titled Jeeves within 60 seconds.'
    # The window is there before the app has finished starting.
    Start-Sleep -Seconds 15
}

function Close-Jeeves {
    $app = Get-JeevesWindow
    if (-not $app -or -not $app.CloseMainWindow()) { throw 'The Jeeves window would not take a close request.' }
    Wait-For { (Get-Jeeves).Count -eq 0 } 10 'Jeeves was still running 10 seconds after its window was closed.'
}

function Get-Queued {
    @(Get-ChildItem $packageData -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ceq '.json' -and $_.Directory.Name -ceq 'share_inbox' })
}

# The command does not wait for the program, so the result file says when it
# has finished.
$script:shared = 0
function Share([string]$Kind, [string]$Value) {
    $script:shared++
    $result = Join-Path $work "result-$($script:shared).txt"
    Invoke-CommandInDesktopPackage -PackageFamilyName $PackageFamilyName -AppId $appId `
        -Command $ShareCheck -Args "queue $Kind `"$Value`" `"$result`""
    Wait-For { Test-Path $result } 30 "Sharing the $Kind said nothing within 30 seconds."
    $outcome = Get-Content -Raw $result
    if ($outcome -cne 'ok') { throw "Sharing the $Kind $outcome" }
}

# What the store holds, read while the app is closed.
$reader = Join-Path $work 'read_captures.py'
Set-Content -Path $reader -Encoding Ascii -Value @'
import json
import sqlite3
import sys

store = sqlite3.connect(sys.argv[1])
captures = store.execute("SELECT title, notes, capture_source FROM captures").fetchall()
attachments = store.execute("SELECT relative_path FROM capture_attachments").fetchall()
print(json.dumps({
    "captures": [dict(zip(("title", "notes", "capture_source"), row)) for row in captures],
    "attachments": [row[0] for row in attachments],
}))
'@

function Read-Store {
    $stores = @(Get-ChildItem $packageData -Recurse -File -Filter jeeves_domain.sqlite)
    if ($stores.Count -ne 1) { throw "Found $($stores.Count) domain stores, not one." }
    $output = & python -I $reader $stores[0].FullName
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the store.' }
    $read = $output | ConvertFrom-Json
    $read | Add-Member -NotePropertyName folder -NotePropertyValue $stores[0].DirectoryName
    $read
}

function Expect-SharedCaptures($Store, [int]$Count) {
    $shared = @($Store.captures | Where-Object { $_.capture_source -ceq 'share_sheet' })
    if ($shared.Count -ne $Count -or @($Store.captures).Count -ne $Count) {
        throw "The store holds $(@($Store.captures).Count) Captures, $($shared.Count) of them shared, not $Count."
    }
}

function Expect-One($Store, [string]$Field, [string]$Value) {
    $found = @($Store.captures | Where-Object { $_.$Field -ceq $Value })
    if ($found.Count -ne 1) { throw "$($found.Count) Captures have the $Field '$Value', not one." }
}

$closedText = 'Shared while Jeeves was closed'
$link = 'https://example.com/shared-into-jeeves'
$openText = 'Shared while Jeeves was open'
$image = Join-Path $work 'shared.png'
[IO.File]::WriteAllBytes($image, [Convert]::FromBase64String(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='))

Write-Host '1. A text, a link and an image shared while Jeeves is closed wait in the package.'
if ((Get-Jeeves).Count -ne 0) { throw 'Jeeves is running before anything was shared.' }
Share text $closedText
Share link $link
Share image $image
if ((Get-Queued).Count -ne 3) { throw "$((Get-Queued).Count) items wait in the package's folder, not 3." }
$outside = Join-Path $env:APPDATA 'loonyb.in'
if (Test-Path $outside) { throw "Sharing wrote to $outside." }
if ((Get-Jeeves).Count -ne 0) { throw 'Queueing a share started Jeeves.' }

Write-Host '2. Opening Jeeves takes them in.'
Open-FromStart
Wait-For { (Get-Queued).Count -eq 0 } 30 'Items still wait 30 seconds after Jeeves opened.'
Close-Jeeves

Write-Host '3. There is one Capture for each, and the image is the one shared.'
$store = Read-Store
Expect-SharedCaptures $store 3
Expect-One $store title $closedText
Expect-One $store notes $link
Expect-One $store title 'Shared image'
if (@($store.attachments).Count -ne 1) { throw "$(@($store.attachments).Count) attachments, not one." }
$stored = Join-Path $store.folder @($store.attachments)[0]
if ((Get-FileHash $stored).Hash -cne (Get-FileHash $image).Hash) { throw 'The stored image is not the one shared.' }

Write-Host '4. A text shared while Jeeves is open is taken in without a restart.'
Add-Type -Namespace ShareCheck -Name Window -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool ShowWindowAsync(System.IntPtr window, int command);
'@
Open-FromStart
# Minimised, so that nothing brings Jeeves back to the front: only its watch on
# the folder can find the item.
[ShareCheck.Window]::ShowWindowAsync((Get-JeevesWindow).MainWindowHandle, 6) | Out-Null
Start-Sleep -Seconds 2
Share text $openText
Wait-For { (Get-Queued).Count -eq 0 } 30 'The item shared while Jeeves was open still waits after 30 seconds.'
Close-Jeeves
# Opening it again adds nothing.
Open-FromStart
Close-Jeeves
$store = Read-Store
Expect-SharedCaptures $store 4
Expect-One $store title $openText

Write-Host '5. Jeeves is offered in the share sheet and takes what is shared there.'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace ShareCheck -Name Mouse -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetCursorPos(int x, int y);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
'@
$automation = [System.Windows.Automation.AutomationElement]
$named = New-Object System.Windows.Automation.PropertyCondition($automation::NameProperty, 'Jeeves')
$offered = 'Shared through the share sheet'
$offerLog = Join-Path $work 'offer.log'
# No console of its own, which would take the foreground from its window.
$offer = Start-Process $ShareCheck -ArgumentList "offer `"$offered`"" -PassThru -NoNewWindow `
    -RedirectStandardOutput $offerLog
function Click([System.Windows.Rect]$Box) {
    [ShareCheck.Mouse]::SetCursorPos([int]($Box.X + $Box.Width / 2), [int]($Box.Y + $Box.Height / 2)) | Out-Null
    [ShareCheck.Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    [ShareCheck.Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
try {
    # A person shares by clicking in the app in front of them.
    $window = New-Object System.Windows.Automation.PropertyCondition($automation::NameProperty, 'Share check')
    $script:source = $null
    Wait-For {
        $script:source = $automation::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Children, $window)
        $script:source
    } 30 'share_check offer opened no window.'
    Start-Sleep -Seconds 2
    Click $script:source.Current.BoundingRectangle

    $script:item = $null
    try {
        Wait-For {
            $script:item = $automation::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $named)
            $script:item
        } 30 'The share sheet did not list Jeeves within 30 seconds.'
    }
    catch {
        Write-Host 'Windows on the screen:'
        $automation::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children,
            [System.Windows.Automation.Condition]::TrueCondition) |
            ForEach-Object { Write-Host "  '$($_.Current.Name)' ($($_.Current.ClassName))" }
        if ($offer.HasExited) { Write-Host "share_check offer ended with $($offer.ExitCode)." }
        Write-Host "share_check offer said: $(Get-Content -Raw $offerLog)"
        throw
    }

    $press = $null
    if ($script:item.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$press)) {
        $press.Invoke()
    }
    else {
        Click $script:item.Current.BoundingRectangle
    }
    Wait-For { (Get-Queued).Count -eq 1 } 30 'Nothing was queued after Jeeves was chosen.'
    # The process Windows started for the share ends by itself, and opens no app.
    Wait-For { (Get-Jeeves).Count -eq 0 } 15 'Jeeves was still running 15 seconds after the share.'
}
finally {
    if (-not $offer.HasExited) { $offer | Stop-Process -Force }
}
Open-FromStart
Wait-For { (Get-Queued).Count -eq 0 } 30 'The item from the share sheet still waits after Jeeves opened.'
Close-Jeeves
$store = Read-Store
Expect-SharedCaptures $store 5
Expect-One $store title $offered

Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
Write-Host 'Shares reach the installed app, each once.'
