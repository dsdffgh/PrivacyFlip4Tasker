param(
    [string]$Serial = "",
    [switch]$ForceConfig
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptFile = Join-Path $repoRoot "scripts\privacyflip.sh"
$confFile = Join-Path $repoRoot "config\privacyflip.conf"
$xmlFile = Join-Path $repoRoot "tasker\PrivacyFlip4Tasker.prj.xml"

$adbArgs = @()
if ($Serial -ne "") {
    $adbArgs += @("-s", $Serial)
}

Write-Host "Checking connected Android device..."
& adb @adbArgs get-state | Out-Null

Write-Host "Ensuring Tasker directories exist..."
& adb @adbArgs shell "mkdir -p /sdcard/Tasker/scripts /sdcard/Tasker/configs /sdcard/Tasker/projects /sdcard/Tasker/log"

Write-Host "Pushing scripts/privacyflip.sh..."
& adb @adbArgs push $scriptFile "/sdcard/Tasker/scripts/privacyflip.sh"

$remoteConfExists = (& adb @adbArgs shell "[ -f /sdcard/Tasker/configs/privacyflip.conf ] && echo yes || echo no").Trim()
if ($ForceConfig -or $remoteConfExists -ne "yes") {
    Write-Host "Pushing config/privacyflip.conf..."
    & adb @adbArgs push $confFile "/sdcard/Tasker/configs/privacyflip.conf"
} else {
    Write-Host "Skipping privacyflip.conf (already exists on device; pass -ForceConfig to overwrite)."
}

Write-Host "Pushing tasker/PrivacyFlip4Tasker.prj.xml..."
& adb @adbArgs push $xmlFile "/sdcard/Tasker/projects/PrivacyFlip4Tasker.prj.xml"

Write-Host "Running smoke test on device..."
& adb @adbArgs shell "sh /sdcard/Tasker/scripts/privacyflip.sh status"
