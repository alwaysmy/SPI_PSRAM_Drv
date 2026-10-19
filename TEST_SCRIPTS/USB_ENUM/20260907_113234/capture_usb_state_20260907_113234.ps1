param([Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$timestamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) { throw 'Output directory does not exist' }
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class UsbEnumerationDeviceNames {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern uint QueryDosDevice(string name, StringBuilder target, int capacity);
}
"@
$endpointNames = @('xillyusb_00_read_32', 'xillyusb_00_write_32', 'xillyusb_00_read_8', 'xillyusb_00_write_8', 'xillyusb_00_mem_8')
$endpointResults = foreach ($endpointName in $endpointNames) {
    $targetBuffer = [System.Text.StringBuilder]::new(4096)
    $resultLength = [UsbEnumerationDeviceNames]::QueryDosDevice($endpointName, $targetBuffer, $targetBuffer.Capacity)
    [pscustomobject]@{ Name=$endpointName; Present=($resultLength -gt 0); Target=$targetBuffer.ToString(); Win32Error= $(if ($resultLength -eq 0) { [Runtime.InteropServices.Marshal]::GetLastWin32Error() } else { 0 }) }
}
$devices = @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match '^USB' -or $_.FriendlyName -match 'Xilly' } | Select-Object Status,Class,FriendlyName,InstanceId,Problem)
$state = [pscustomobject]@{ Timestamp=(Get-Date).ToString('o'); Devices=$devices; Endpoints=@($endpointResults) }
$outputPath = Join-Path $OutputDirectory ('usb_state_' + $timestamp + '.json')
$state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $outputPath -Encoding utf8
$endpointResults | Format-Table -AutoSize
$devices | Where-Object { $_.FriendlyName -match 'Xilly' -or $_.Status -ne 'OK' } | Format-List
Write-Output ('STATE_FILE=' + $outputPath)
