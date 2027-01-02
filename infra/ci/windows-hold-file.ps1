# Open a file the way an editor does and keep it open (#1471): while it is held,
# Windows refuses to have another file renamed over it.
#
# With -From, the text is replaced and written back through the same handle, as
# an editor that saves a page it keeps open. Prints HELD once the file is held,
# and lets go when -ReleaseFile exists, or after 5 minutes.
#
# Usage: infra/ci/windows-hold-file.ps1 -Path <file> -ReleaseFile <file>
#        [-Share ReadWrite|None] [-From <text> -To <text>]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$ReleaseFile,
    [ValidateSet('ReadWrite', 'None')][string]$Share = 'ReadWrite',
    [string]$From,
    [string]$To
)

$ErrorActionPreference = 'Stop'

$stream = [IO.File]::Open($Path, 'Open', 'ReadWrite', $Share)
try {
    if ($From) {
        $utf8 = New-Object Text.UTF8Encoding($false)
        $reader = New-Object IO.StreamReader($stream, $utf8, $false, 4096, $true)
        $text = $reader.ReadToEnd()
        $reader.Dispose()
        if (-not $text.Contains($From)) { throw "$Path does not say: $From" }
        $bytes = $utf8.GetBytes($text.Replace($From, $To))
        $stream.SetLength(0)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    }
    [Console]::Out.WriteLine('HELD')
    [Console]::Out.Flush()
    $deadline = (Get-Date).AddMinutes(5)
    while (-not (Test-Path -LiteralPath $ReleaseFile) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 200
    }
}
finally {
    $stream.Dispose()
}
