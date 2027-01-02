# Check the Windows installer as its user meets it (#1476): the package will not
# install until its certificate is trusted, installs without anything a
# developer's PC would add, is offered as a share target, is in Start and opens
# from there, keeps its data in its package folder, and uninstalling leaves
# nothing behind.
#
# It trusts a certificate machine-wide and empties the app's data, so it runs in
# CI only. The certificate stays trusted for the steps that follow.
#
# While the app is installed it also shares into it (windows-share-check.ps1).
#
# Usage, in Windows PowerShell:
#   infra/ci/windows-install-check.ps1 <folder> -ShareCheck <share_check.exe>
#   <folder>      what `make windows-installer` wrote: Jeeves.msix and Jeeves.cer
#   <ShareCheck>  the built share_check program, outside the build folder

param(
    [Parameter(Mandatory = $true)][string]$Folder,
    [Parameter(Mandatory = $true)][string]$ShareCheck
)

$ErrorActionPreference = 'Stop'

if ($env:CI -ne 'true') {
    throw 'This trusts a certificate and empties the Jeeves data: it runs only where CI=true.'
}

$repository = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$name = 'loonyb.in.jeeves'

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

# 1. Only the two files a user is handed, and no build or data to lean on.
$handed = Join-Path ([IO.Path]::GetTempPath()) "jeeves-install-check-$PID"
New-Item -ItemType Directory -Force $handed | Out-Null
Move-Item (Join-Path $Folder 'Jeeves.msix'), (Join-Path $Folder 'Jeeves.cer') $handed
$msix = Join-Path $handed 'Jeeves.msix'
$cer = Join-Path $handed 'Jeeves.cer'
Remove-Item -Recurse -Force (Join-Path $repository 'app\build\windows')
$roaming = Join-Path $env:APPDATA 'loonyb.in'
if (Test-Path $roaming) { Remove-Item -Recurse -Force $roaming }
if (Get-AppxPackage -Name $name) { throw "$name is already installed." }

# 2. Signed with our certificate, and refused while nobody trusts it.
$signer = (Get-AuthenticodeSignature $msix).SignerCertificate
if (-not $signer -or $signer.Subject -cne 'CN=loonyb.in') {
    throw "The package's signer is '$($signer.Subject)', not CN=loonyb.in."
}
$installed = $true
try { Add-AppxPackage -Path $msix -ErrorAction Stop }
catch {
    $installed = $false
    Write-Host "Before the certificate is trusted: $($_.Exception.Message)"
}
if ($installed) { throw 'The package installed although its certificate is not trusted.' }

# 3. Trusted as the README says.
Import-Certificate -FilePath $cer -CertStoreLocation Cert:\LocalMachine\TrustedPeople | Out-Null
Add-AppxPackage -Path $msix

try {
    $package = Get-AppxPackage -Name $name
    $location = $package.InstallLocation
    $packageData = Join-Path $env:LOCALAPPDATA "Packages\$($package.PackageFamilyName)"
    Write-Host "Installed $($package.PackageFullName) in $location"

    # Offered when another app shares, and still found by a notification.
    $extensions = @((Get-AppxPackageManifest -Package $package.PackageFullName).Package.Applications.Application.Extensions.Extension)
    $shareTargets = @($extensions | Where-Object { $_.Category -ceq 'windows.shareTarget' })
    if ($shareTargets.Count -ne 1) { throw "The manifest has $($shareTargets.Count) share targets, not one." }
    $formats = @($shareTargets[0].ShareTarget.DataFormat)
    if (($formats -join ',') -cne 'Text,WebLink,Uri,Bitmap') { throw "The share target takes '$($formats -join ',')'." }
    if (@($shareTargets[0].ShareTarget.SupportedFileTypes.FileType) -cnotcontains '.png') {
        throw 'The share target does not take .png files.'
    }
    if (@($extensions | Where-Object { $_.Category -ceq 'windows.toastNotificationActivation' }).Count -ne 1) {
        throw 'The manifest has lost the notification entry.'
    }

    # 4. Everything a program loads is in the package or part of Windows. The
    # runner has the Visual C++ runtime; a user's PC may not.
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $dumpbin = & $vswhere -latest -products * -find 'VC\Tools\MSVC\**\bin\Hostx64\x64\dumpbin.exe' |
        Select-Object -Last 1
    if (-not $dumpbin) { throw 'No dumpbin.exe in Visual Studio.' }
    # Windows looks beside the program, not in the folders below it.
    $packaged = @(Get-ChildItem $location -File -Filter *.dll | ForEach-Object Name)
    $listed = 0
    $missing = @()
    foreach ($binary in Get-ChildItem $location -Recurse -File | Where-Object { $_.Extension -in '.exe', '.dll' }) {
        $output = & $dumpbin /dependents $binary.FullName
        if ($LASTEXITCODE -ne 0) { throw "dumpbin failed on $($binary.Name)." }
        foreach ($line in $output) {
            if ($line -notmatch '^\s{4}(\S+\.dll)\s*$') { continue }
            $library = $Matches[1]
            $listed++
            if ($packaged -contains $library -or $library -match '^(api|ext)-ms-') { continue }
            if ((Test-Path (Join-Path $env:SystemRoot "System32\$library")) -and
                $library -notmatch '^(vcruntime|msvcp|concrt|vccorlib)') { continue }
            $missing += "$($binary.Name) loads $library"
        }
    }
    if ($listed -eq 0) { throw 'dumpbin listed no libraries, so nothing was checked.' }
    if ($missing) { throw "Neither in the package nor part of Windows:`n$($missing -join "`n")" }

    # 5. In Start, and it opens from there.
    Wait-For { Get-StartApps | Where-Object { $_.Name -ceq 'Jeeves' } } 30 'Start does not list Jeeves.'
    $startId = (Get-StartApps | Where-Object { $_.Name -ceq 'Jeeves' } | Select-Object -First 1).AppID

    function Open-FromStart {
        Start-Process explorer.exe "shell:AppsFolder\$startId"
        Wait-For {
            Get-Jeeves | Where-Object {
                $_.MainWindowTitle -ceq 'Jeeves' -and $_.Path -like "$location\*"
            }
        } 60 'No window titled Jeeves from the installed app within 60 seconds.'
        # The window is there before the app has finished starting.
        Start-Sleep -Seconds 15
    }

    # Only one copy runs, so the next opening waits until this one has ended.
    function Close-Jeeves {
        $app = Get-Jeeves | Where-Object { $_.MainWindowTitle -ceq 'Jeeves' } | Select-Object -First 1
        if (-not $app -or -not $app.CloseMainWindow()) { throw 'The Jeeves window would not take a close request.' }
        Wait-For { (Get-Jeeves).Count -eq 0 } 10 'Jeeves was still running 10 seconds after its window was closed.'
    }

    # The two stores, wherever in the package folder Windows put them.
    function Get-Stores {
        @(Get-ChildItem $packageData -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -in 'jeeves_domain.sqlite', 'jeeves_sync.sqlite' } |
                Sort-Object FullName |
                ForEach-Object { "$($_.FullName) made $($_.CreationTimeUtc.ToString('o'))" })
    }

    # 6. Its data is in its package folder, and none of it outside.
    Open-FromStart
    $stores = Get-Stores
    Write-Host ($stores -join "`n")
    if ($stores.Count -ne 2) { throw "Found $($stores.Count) stores under $packageData, not 2." }
    if (Test-Path $roaming) { throw "The installed app wrote to $roaming." }

    # 7. The next opening uses the same stores.
    Close-Jeeves
    Open-FromStart
    Close-Jeeves
    $storesAfter = Get-Stores
    if (($storesAfter -join "`n") -cne ($stores -join "`n")) {
        throw "The stores changed on reopening:`n$($storesAfter -join "`n")"
    }

    # 8. What other apps share reaches it.
    & (Join-Path $PSScriptRoot 'windows-share-check.ps1') `
        -PackageFamilyName $package.PackageFamilyName -StartId $startId -ShareCheck $ShareCheck

    # 9. Uninstalling leaves nothing.
    Remove-AppxPackage -Package $package.PackageFullName
    Wait-For { -not (Get-AppxPackage -Name $name) } 30 'The package is still installed.'
    Wait-For { -not (Get-StartApps | Where-Object { $_.Name -ceq 'Jeeves' }) } 30 'Start still lists Jeeves.'
    Wait-For { -not (Test-Path $location) } 30 "The program folder is still there: $location"
    Wait-For { -not (Test-Path $packageData) } 30 "The data folder is still there: $packageData"
    if (Test-Path $roaming) { throw "Data is left in $roaming." }

    Write-Host 'The installer installs, opens from Start, keeps its data in its package folder and uninstalls cleanly.'
}
finally {
    Get-Jeeves | Stop-Process -Force
    Get-AppxPackage -Name $name | Remove-AppxPackage
    Remove-Item -Recurse -Force $handed -ErrorAction SilentlyContinue
}
