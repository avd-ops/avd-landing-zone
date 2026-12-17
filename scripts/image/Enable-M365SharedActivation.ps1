# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
<#
.SYNOPSIS
  Golden image: enable Microsoft 365 Apps shared computer activation (build/specs/image-pipeline-spec.md section 5.3).
.DESCRIPTION
  Multi-session AVD hosts require Shared Computer Licensing so user activations do not count against
  the per-user device install limit. Sets both the Office machine policy (survives updates and Sysprep)
  and ClickToRun Configuration when present.
  Runs on the image build VM, in Windows PowerShell 5.1, as an inline Azure Image Builder customizer.
#>
$ErrorActionPreference = 'Stop'
$policyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\office\16.0\common\licensing'
if (-not (Test-Path $policyKey)) { New-Item -Path $policyKey -Force | Out-Null }
New-ItemProperty -Path $policyKey -Name 'SharedComputerLicensing' -PropertyType DWord -Value 1 -Force | Out-Null
Write-Output "${policyKey}\SharedComputerLicensing = 1"

$c2rKey = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
if (Test-Path $c2rKey) {
  New-ItemProperty -Path $c2rKey -Name 'SharedComputerLicensing' -PropertyType String -Value '1' -Force | Out-Null
  Write-Output "${c2rKey}\SharedComputerLicensing = 1"
}
Write-Output 'Microsoft 365 Apps: shared computer activation enabled.'
