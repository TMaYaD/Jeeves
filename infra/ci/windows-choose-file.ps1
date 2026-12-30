# Answer the Windows open dialog of the running Jeeves with a file, as a user who
# types its path and presses Open (#1476). Nobody can click on a runner, so this
# finds the dialog with UI Automation and works its controls by window message.
#
# Usage: infra/ci/windows-choose-file.ps1 <path of the file, as Windows writes it>

param([Parameter(Mandatory = $true)][string]$Path)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$element = [System.Windows.Automation.AutomationElement]
$scope = [System.Windows.Automation.TreeScope]

function Equals-Property($property, $value) {
    New-Object System.Windows.Automation.PropertyCondition($property, $value)
}

# The dialog of the jeeves process: a window of its own, or one inside the app's.
function Get-Dialog {
    $isDialog = Equals-Property $element::ClassNameProperty '#32770'
    foreach ($process in Get-Process -Name jeeves -ErrorAction SilentlyContinue) {
        $windows = $element::RootElement.FindAll(
            $scope::Children, (Equals-Property $element::ProcessIdProperty $process.Id))
        foreach ($window in $windows) {
            if ($window.Current.ClassName -eq '#32770') { return $window }
            $dialog = $window.FindFirst($scope::Descendants, $isDialog)
            if ($dialog) { return $dialog }
        }
    }
}

$deadline = (Get-Date).AddSeconds(30)
while (-not ($dialog = Get-Dialog)) {
    if ((Get-Date) -gt $deadline) { throw 'No open dialog of Jeeves within 30 seconds.' }
    Start-Sleep -Milliseconds 500
}
# Its controls appear a moment after the window.
Start-Sleep -Seconds 2

# The controls are reached as windows: PowerShell's UI Automation does not show
# the file name box of this dialog.
Add-Type -Namespace Jeeves -Name Dialog -MemberDefinition @'
[DllImport("user32.dll")]
public static extern IntPtr GetDlgItem(IntPtr dialog, int id);
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wParam, string lParam);
[DllImport("user32.dll")]
public static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
'@

function Get-Child([IntPtr]$parent, [string]$class) {
    [Jeeves.Dialog]::FindWindowEx($parent, [IntPtr]::Zero, $class, [NullString]::Value)
}

# What the dialog holds, for the log when a control is not where expected.
function Show-Dialog {
    $all = $dialog.FindAll($scope::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
    foreach ($control in $all) {
        Write-Host ("{0} class={1} id={2} name={3}" -f $control.Current.ControlType.ProgrammaticName,
            $control.Current.ClassName, $control.Current.AutomationId, $control.Current.Name)
    }
}

$handle = [IntPtr]$dialog.Current.NativeWindowHandle
# The file name box: the edit field in the combo box with the id 1148.
$box = [Jeeves.Dialog]::GetDlgItem($handle, 1148)
$edit = Get-Child (Get-Child $box 'ComboBox') 'Edit'
# The default button, whose id is 1.
$open = [Jeeves.Dialog]::GetDlgItem($handle, 1)
if ($box -eq [IntPtr]::Zero -or $edit -eq [IntPtr]::Zero -or $open -eq [IntPtr]::Zero) {
    Show-Dialog
    throw "The dialog's file name box or Open button was not found."
}
$wmSetText = 0x000C
$bmClick = 0x00F5
[Jeeves.Dialog]::SendMessage($edit, $wmSetText, [IntPtr]::Zero, $Path) | Out-Null
[Jeeves.Dialog]::PostMessage($open, $bmClick, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null

$deadline = (Get-Date).AddSeconds(15)
while (Get-Dialog) {
    if ((Get-Date) -gt $deadline) {
        Show-Dialog
        throw 'The open dialog stayed open.'
    }
    Start-Sleep -Milliseconds 500
}
Write-Host "Chose $Path in the open dialog."
