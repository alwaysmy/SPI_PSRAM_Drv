<#
.SYNOPSIS
    直接连接到已启动的 Linux 串口控制台 (COM17, 115200 8N1)，按 Ctrl+] 退出。
.EXAMPLE
    .\soc\linux\scripts\open_console.ps1
#>
param(
    [string]$Port = "COM17",
    [int]$Baud = 115200
)

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
python (Join-Path $scriptDir "boot_linux_jtag.py") --no-load --console --port $Port --baud $Baud
