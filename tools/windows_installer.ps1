# Build the Windows installer (#1476): a release build of the app, packed by the
# `msix` package and signed with a certificate from this user's own store. It
# writes <name>.msix and the public <name>.cer to app/build/windows/installer.
#
# `msix` cannot declare a share target, so this adds one between the two halves
# of what it does: writing the manifest, then packing it.
#
# Without -Thumbprint it signs with a test certificate, which it makes on first
# use with a private key that cannot be exported, and it reuses no other one.
# `msix`'s own certificate is never used: its private key is public. See
# docs/RELEASES.md.
#
# Usage, after `make setup` (`make windows-installer` does both):
#   tools/windows_installer.ps1 [-Thumbprint <certificate in Cert:\CurrentUser\My>]
# The other parameters are for CI, which packs a test build of the app.

param(
    [string]$Thumbprint,
    [string]$Target,
    [string[]]$DartDefines = @(),
    [string]$ExecutionAlias,
    [string]$OutputName = 'Jeeves'
)

$ErrorActionPreference = 'Stop'

# A program that fails does not stop a script by itself.
function Assert-Succeeded([string]$Program) {
    if ($LASTEXITCODE -ne 0) { throw "$Program failed with exit code $LASTEXITCODE." }
}

$repository = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$app = Join-Path $repository 'app'
$outputFolder = Join-Path $app 'build\windows\installer'

# Windows installs a package over an earlier one only if its version is higher,
# so the last part is the number of commits.
$shallow = & git -C $repository rev-parse --is-shallow-repository
Assert-Succeeded 'git rev-parse'
if ($shallow -eq 'true' -and $env:CI -ne 'true') {
    throw ('This is a shallow clone, so the number of commits, and with it the ' +
        'version, would be too low to install over an earlier build. Run ' +
        '"git fetch --unshallow" first.')
}
$commitCount = & git -C $repository rev-list --count HEAD
Assert-Succeeded 'git rev-list'
$commit = & git -C $repository rev-parse --short=7 HEAD
Assert-Succeeded 'git rev-parse'

$pubspec = Get-Content -Raw (Join-Path $app 'pubspec.yaml')
if ($pubspec -notmatch '(?m)^version:\s*(\d+\.\d+\.\d+)') { throw 'pubspec.yaml has no version.' }
$version = "$($Matches[1]).$commitCount"

# A PC is told to trust whoever signed, so without -Thumbprint only the test
# certificate made here is reused: another one with the same subject, however
# new, has another name or a key that can leave the PC.
$testCertificateName = 'Jeeves test signing'
function Test-CannotBeExported($Certificate) {
    $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    $key -is [System.Security.Cryptography.RSACng] -and
    $key.Key.ExportPolicy -eq [System.Security.Cryptography.CngExportPolicies]::None
}

if ($Thumbprint) {
    $certificate = Get-Item "Cert:\CurrentUser\My\$Thumbprint"
}
else {
    $certificate = Get-ChildItem Cert:\CurrentUser\My |
        Where-Object {
            $_.Subject -ceq 'CN=loonyb.in' -and $_.FriendlyName -ceq $testCertificateName -and
            $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) -and (Test-CannotBeExported $_)
        } |
        Sort-Object NotAfter -Descending |
        Select-Object -First 1
}
if (-not $certificate) {
    Write-Host 'Making a test certificate for CN=loonyb.in in your certificate store.'
    $certificate = New-SelfSignedCertificate -Type Custom -KeyUsage DigitalSignature `
        -KeyExportPolicy NonExportable -Subject 'CN=loonyb.in' -FriendlyName $testCertificateName `
        -CertStoreLocation Cert:\CurrentUser\My `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}')
}

# signtool comes with the Windows SDK, which Visual Studio installs.
$signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" `
    -ErrorAction SilentlyContinue |
    Sort-Object { [version]$_.Directory.Parent.Name } |
    Select-Object -Last 1
if (-not $signtool) { throw 'No signtool.exe: install the Windows SDK with Visual Studio.' }

New-Item -ItemType Directory -Force $outputFolder | Out-Null
$package = Join-Path $outputFolder "$OutputName.msix"

# What makes Windows offer Jeeves when another app shares something. The file
# types are the images `jeeves.exe` files by name; see share_queue.cpp.
function Add-ShareTarget([string]$ManifestPath) {
    $foundation = 'http://schemas.microsoft.com/appx/manifest/foundation/windows10'
    $uap = 'http://schemas.microsoft.com/appx/manifest/uap/windows10'
    $manifest = New-Object System.Xml.XmlDocument
    $manifest.PreserveWhitespace = $true
    $manifest.Load($ManifestPath)
    $names = New-Object System.Xml.XmlNamespaceManager($manifest.NameTable)
    $names.AddNamespace('f', $foundation)
    $extensions = @($manifest.SelectNodes('/f:Package/f:Applications/f:Application/f:Extensions', $names))
    if ($extensions.Count -ne 1) {
        throw "The manifest has $($extensions.Count) Extensions elements for its application, not one."
    }
    $fileTypes = '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.heic', '.heif', '.avif', '.tif', '.tiff' |
        ForEach-Object { "<uap:FileType>$_</uap:FileType>" }
    $share = $manifest.CreateDocumentFragment()
    $share.InnerXml = @"
<uap:Extension xmlns:uap="$uap" Category="windows.shareTarget">
  <uap:ShareTarget Description="Add to your Jeeves Inbox">
    <uap:SupportedFileTypes>$($fileTypes -join '')</uap:SupportedFileTypes>
    <uap:DataFormat>Text</uap:DataFormat>
    <uap:DataFormat>WebLink</uap:DataFormat>
    <uap:DataFormat>Uri</uap:DataFormat>
    <uap:DataFormat>Bitmap</uap:DataFormat>
  </uap:ShareTarget>
</uap:Extension>
"@
    $extensions[0].AppendChild($share) | Out-Null
    # Saved as UTF-8, which the document declares.
    $manifest.Save($ManifestPath)
}
$publicCertificate = Join-Path $outputFolder "$OutputName.cer"

Push-Location $app
try {
    $build = @('build', 'windows', '--release', "--build-number=$commitCount",
        "--dart-define=JEEVES_GIT_SHA=$commit")
    if ($Target) { $build += @('-t', $Target) }
    foreach ($define in $DartDefines) { $build += "--dart-define=$define" }
    & flutter @build
    Assert-Succeeded 'flutter build windows'

    # `jni`, which only the Android app uses, also builds a Windows library on a
    # PC that has a JDK. It needs Java's jvm.dll, so it stays out of the package.
    $javaBridge = 'build\windows\x64\runner\Release\dartjni.dll'
    if (Test-Path $javaBridge) { Remove-Item -Force $javaBridge }

    $msixArguments = @('--build-windows', 'false',
        '--version', $version, '--publisher', $certificate.Subject,
        '--output-path', 'build/windows/installer', '--output-name', $OutputName)
    if ($ExecutionAlias) { $msixArguments += @('--execution-alias', $ExecutionAlias) }
    & dart run msix:build @msixArguments
    Assert-Succeeded 'dart run msix:build'
    Add-ShareTarget (Join-Path $app 'build\windows\x64\runner\Release\AppxManifest.xml')
    & dart run msix:pack @msixArguments
    Assert-Succeeded 'dart run msix:pack'
}
finally {
    Pop-Location
}

& $signtool.FullName sign /fd SHA256 /sha1 $certificate.Thumbprint $package
Assert-Succeeded 'signtool sign'

Export-Certificate -Cert $certificate -FilePath $publicCertificate | Out-Null

Write-Host "Installer:   $package"
Write-Host "Certificate: $publicCertificate"
