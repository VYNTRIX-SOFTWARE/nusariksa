[CmdletBinding()]
param([Parameter(Mandatory=$true)][ValidateSet('start','stop','restart','network','local','recover','backup','verify','diagnostics','rehearse','audit','restore','restore-recover','restore-portable')][string]$Action)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'NusaRiksa'
$script = Join-Path $root 'tools\manager.ps1'
if ($PSScriptRoot -ine (Join-Path $root 'tools')) { throw 'Invalid installed location.' }
$ps = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
# Only an installed, fixed script and a validated operation enum cross UAC.
try {
    $p = Start-Process -FilePath $ps -Verb RunAs -WorkingDirectory $root -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $script + '"'),'-Action',$Action,'-Interactive') -Wait -PassThru
    exit $p.ExitCode
} catch { exit 1 }
