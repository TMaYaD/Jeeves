# Answer the Windows open dialog of the running Jeeves with a file, as a user who
# types its path and presses Open (#1476). Nobody can click on a runner, so this
# uses UI Automation.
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

# The file name box: an edit field inside a combo box of the same id.
$name = $dialog.FindFirst($scope::Descendants, (New-Object System.Windows.Automation.AndCondition(
            (Equals-Property $element::AutomationIdProperty '1148'),
            (Equals-Property $element::ControlTypeProperty ([System.Windows.Automation.ControlType]::Edit)))))
if (-not $name) { throw 'The dialog has no file name box.' }
$name.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Path)

# The default button. Only the dialog's own children: the files listed in it
# have small numbers as ids too.
$open = $dialog.FindFirst($scope::Children, (Equals-Property $element::AutomationIdProperty '1'))
if (-not $open) { throw 'The dialog has no Open button.' }
$open.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()

$deadline = (Get-Date).AddSeconds(15)
while (Get-Dialog) {
    if ((Get-Date) -gt $deadline) { throw 'The open dialog stayed open.' }
    Start-Sleep -Milliseconds 500
}
Write-Host "Chose $Path in the open dialog."
