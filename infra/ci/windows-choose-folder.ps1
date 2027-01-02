# Answer the real Windows folder dialog with a folder (#1471): find the window
# titled "Choose a folder" and its controls through UI Automation, set the path
# in its "Folder:" box and press "Select Folder". The controls are driven with
# window messages: the runner's UI Automation reports them as plain panes, with
# no pattern to set a value or press them. On failure it prints what the dialog
# holds.
#
# Usage: infra/ci/windows-choose-folder.ps1 -Folder <path>
param(
    [Parameter(Mandatory = $true)][string]$Folder
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Jeeves -Name Window -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wParam, string lParam);
[DllImport("user32.dll")]
public static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
'@
$WM_SETTEXT = 0x000C
$WM_COMMAND = 0x0111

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

# The window of the control with this id and window class. The class keeps out
# the items of the file list, which have small numbers for ids too.
function Find-Control($Dialog, $Id, $Class) {
    $both = New-Object System.Windows.Automation.AndCondition(
        (New-Match $automation::AutomationIdProperty $Id),
        (New-Match $automation::ClassNameProperty $Class))
    $control = $Dialog.FindFirst('Descendants', $both)
    if (-not $control) { throw "No $Class with AutomationId $Id." }
    [IntPtr]$control.Current.NativeWindowHandle
}

function Write-Elements($Elements) {
    foreach ($element in $Elements) {
        $current = $element.Current
        "$($current.ControlType.ProgrammaticName) name='$($current.Name)' id='$($current.AutomationId)' class='$($current.ClassName)'"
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
    $edit = Find-Control $dialog '1152' 'Edit'
    $null = [Jeeves.Window]::SendMessage($edit, $WM_SETTEXT, [IntPtr]::Zero, $Folder)

    # The first press may only go into the folder.
    $closed = $false
    for ($press = 1; $press -le 3 -and -not $closed; $press++) {
        $button = Find-Control $dialog '1' 'Button'
        # What the button itself sends its dialog when it is clicked.
        $window = [IntPtr]$dialog.Current.NativeWindowHandle
        $null = [Jeeves.Window]::PostMessage($window, $WM_COMMAND, [IntPtr]1, $button)
        $closed = Wait-Closed 3
    }
    if (-not $closed) { throw 'The folder dialog was still open after 3 presses.' }
}
catch {
    $open = Find-Dialog
    if ($open) { Write-Elements $open.FindAll('Descendants', $any) }
    throw
}
