# Answer the real Windows folder dialog with a folder (#1471), through UI
# Automation: wait for the window titled "Choose a folder", type the path and
# press "Select Folder". On failure it prints what the dialog holds.
#
# Usage: infra/ci/windows-choose-folder.ps1 -Folder <path>
param(
    [Parameter(Mandatory = $true)][string]$Folder
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$title = 'Choose a folder'
$automation = [System.Windows.Automation.AutomationElement]
$root = $automation::RootElement
$any = [System.Windows.Automation.Condition]::TrueCondition

function New-Match($Property, $Value) {
    New-Object System.Windows.Automation.PropertyCondition($Property, $Value)
}

# The dialog is a top-level window, or a child of the window that owns it.
function Find-Dialog {
    foreach ($window in $root.FindAll('Children', $any)) {
        try {
            if ($window.Current.Name -eq $title) { return $window }
            $owned = $window.FindFirst('Children', (New-Match $automation::NameProperty $title))
            if ($owned) { return $owned }
        }
        catch [System.Windows.Automation.ElementNotAvailableException] {
            # The window closed while it was being looked at.
        }
    }
}

function Find-Control($Dialog, $Id, $Type) {
    $both = New-Object System.Windows.Automation.AndCondition(
        (New-Match $automation::AutomationIdProperty $Id),
        (New-Match $automation::ControlTypeProperty $Type))
    $Dialog.FindFirst('Descendants', $both)
}

function Write-Elements($Elements) {
    foreach ($element in $Elements) {
        $current = $element.Current
        "$($current.ControlType.ProgrammaticName) name='$($current.Name)' id='$($current.AutomationId)'"
    }
}

# Waits up to $Seconds for the dialog to close.
function Wait-Closed([int]$Seconds) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while (Find-Dialog) {
        if ((Get-Date) -gt $deadline) { return $false }
        Start-Sleep -Milliseconds 500
    }
    return $true
}

$deadline = (Get-Date).AddSeconds(30)
while (-not ($dialog = Find-Dialog)) {
    if ((Get-Date) -gt $deadline) {
        Write-Elements $root.FindAll('Children', $any)
        throw "No window named '$title'."
    }
    Start-Sleep -Milliseconds 500
}

try {
    $edit = Find-Control $dialog '1152' ([System.Windows.Automation.ControlType]::Edit)
    if (-not $edit) { throw 'No edit box with AutomationId 1152.' }
    $edit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Folder)

    # The first press may only go into the folder.
    $closed = $false
    for ($press = 1; $press -le 3 -and -not $closed; $press++) {
        $button = Find-Control $dialog '1' ([System.Windows.Automation.ControlType]::Button)
        if (-not $button) { throw 'No button with AutomationId 1.' }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        $closed = Wait-Closed 3
    }
    if (-not $closed) { throw 'The folder dialog was still open after 3 presses.' }
}
catch {
    $open = Find-Dialog
    if ($open) { Write-Elements $open.FindAll('Descendants', $any) }
    throw
}
