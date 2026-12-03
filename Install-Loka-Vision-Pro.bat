<# : batch part: hands this same file to PowerShell, which skips everything up to the closing mark
@echo off
title Loka Vision Pro installer
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex ([IO.File]::ReadAllText('%~f0'))"
exit /b
#>

# Loka Vision Pro installer for Windows.
# Installs the app on an Android phone over USB with Google's platform-tools (adb), so the phone
# never has to open an APK from the browser, then installs and starts Shizuku over the same cable.

$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$AppPackage     = 'com.loka.visionpro'
$ShizukuPackage = 'moe.shizuku.privileged.api'
$ReleaseBase    = 'https://github.com/malikelbialy/Loka_Vision_Pro/releases/latest/download'
$PlatformTools  = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'
$ShizukuRelease = 'https://api.github.com/repos/RikkaApps/Shizuku/releases/latest'
$WorkDir        = Join-Path $env:LOCALAPPDATA 'LokaVisionPro'
$Adb            = Join-Path $WorkDir 'platform-tools\adb.exe'

function Step($text) { Write-Host ''; Write-Host "==> $text" -ForegroundColor Cyan }
function Info($text) { Write-Host "    $text" }
function Done($text) { Write-Host "    $text" -ForegroundColor Green }
function Stop-Installer($text) {
    Write-Host ''
    Write-Host "    $text" -ForegroundColor Red
    Read-Host '    Press Enter to close'
    exit 1
}

# curl.exe ships with Windows 10 and 11: it follows GitHub's redirects and shows progress
function Get-File($url, $out) {
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path $curl) {
        & $curl -L --fail --retry 3 --progress-bar -o $out $url
        if ($LASTEXITCODE -ne 0) { Stop-Installer "Download failed: $url" }
    } else {
        try { Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing -ErrorAction Stop }
        catch { Stop-Installer "Download failed: $url ($($_.Exception.Message))" }
    }
}

function Test-Installed($package) {
    return [bool](& $Adb shell pm path $package 2>$null | Select-String -SimpleMatch 'package:')
}

function Install-Apk($apk) {
    $out = (& $Adb install -r -d $apk 2>&1 | Out-String)
    if ($out -match 'INSTALL_FAILED_UPDATE_INCOMPATIBLE') {
        Info 'The installed copy was signed by a different build, so Android will not update it.'
        $answer = Read-Host '    Remove the old copy (its app data goes too) and install fresh? [y/N]'
        if ($answer -notmatch '^[yY]') { Stop-Installer 'Nothing was changed on the phone.' }
        & $Adb uninstall $AppPackage | Out-Null
        $out = (& $Adb install -r $apk 2>&1 | Out-String)
    }
    if ($out -notmatch 'Success') { Stop-Installer "Android refused the install:`n    $($out.Trim())" }
}

function Start-Shizuku {
    if (-not (Test-Installed $ShizukuPackage)) {
        Step 'Installing Shizuku (lets Loka Vision Pro open your Android apps in windows)'
        try { $release = Invoke-RestMethod -Uri $ShizukuRelease -Headers @{ 'User-Agent' = 'LokaVisionPro-installer' } -ErrorAction Stop }
        catch { Stop-Installer "Could not reach Shizuku's releases on GitHub: $($_.Exception.Message)" }
        $asset = $release.assets | Where-Object { $_.name -like '*.apk' } | Select-Object -First 1
        if (-not $asset) { Stop-Installer "No APK found in Shizuku's latest release." }
        $shizukuApk = Join-Path $WorkDir $asset.name
        Get-File $asset.browser_download_url $shizukuApk
        $out = (& $Adb install -r $shizukuApk 2>&1 | Out-String)
        if ($out -notmatch 'Success') { Stop-Installer "Shizuku did not install:`n    $($out.Trim())" }
        Done "Shizuku $($release.tag_name) installed"
    }

    Step 'Starting Shizuku over the cable'
    # Shizuku writes its start script the first time it opens
    & $Adb shell monkey -p $ShizukuPackage -c android.intent.category.LAUNCHER 1 2>&1 | Out-Null
    Start-Sleep -Seconds 4
    $out = (& $Adb shell sh /sdcard/Android/data/$ShizukuPackage/start.sh 2>&1 | Out-String)
    if ($out -match 'exit with 0' -or $out -match 'shizuku_server.*pid') { Done 'Shizuku is running' }
    else {
        Info ($out.Trim() -replace "`n", "`n    ")
        Info 'If Shizuku says it is not running, unlock the phone and run this installer again (option 2).'
    }
}

Write-Host ''
Write-Host '  Loka Vision Pro installer' -ForegroundColor White
Write-Host '  -------------------------'
Write-Host '  1  Install or update Loka Vision Pro, then start Shizuku   (downloads about 350 MB)'
Write-Host '  2  Only start Shizuku again                                  (after the phone restarts)'
$choice = Read-Host '  Choose 1 or 2'
if ($choice -ne '2') { $choice = '1' }

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

if (-not (Test-Path $Adb)) {
    Step "Getting Google's platform-tools (adb)"
    $zip = Join-Path $WorkDir 'platform-tools-latest-windows.zip'
    Get-File $PlatformTools $zip
    Expand-Archive -Path $zip -DestinationPath $WorkDir -Force
    Remove-Item $zip
    Done "platform-tools ready in $WorkDir"
}

Step 'Connect your phone'
Info '1. Settings > About phone: tap "Build number" 7 times to unlock Developer options.'
Info '2. Settings > Developer options: turn on "USB debugging".'
Info '3. Plug the phone into this PC and tap "Allow" on the phone when it asks.'
& $Adb start-server 2>&1 | Out-Null
$lastState = ''
while ($true) {
    $lines = & $Adb devices | Select-Object -Skip 1 | Where-Object { $_.Trim() }
    $state = if ($lines) { ($lines | Select-Object -First 1).Split("`t")[1] } else { 'none' }
    if ($state -eq 'device') { break }
    if ($state -ne $lastState) {
        switch ($state) {
            'unauthorized' { Info 'Waiting for you to tap "Allow" on the phone...' }
            'none'         { Info 'Waiting for the phone (is the cable a data cable?)...' }
            default        { Info "Phone state: $state, waiting..." }
        }
        $lastState = $state
    }
    Start-Sleep -Seconds 2
}
$model = (& $Adb shell getprop ro.product.model).Trim()
Done "Connected: $model"

if ($choice -eq '1') {
    $abis = (& $Adb shell getprop ro.product.cpu.abilist).Trim()
    $flavor = if ($abis -match 'arm64-v8a') { 'arm64' } else { 'armv7' }
    $apk = Join-Path $WorkDir "Loka_Vision_Pro-$flavor.apk"

    Step "Downloading Loka Vision Pro ($flavor)"
    Get-File "$ReleaseBase/Loka_Vision_Pro-$flavor.apk" $apk

    Step 'Installing Loka Vision Pro'
    Install-Apk $apk
    Done 'Loka Vision Pro installed'
}

Start-Shizuku

Step 'Opening Loka Vision Pro'
& $Adb shell monkey -p $AppPackage -c android.intent.category.LAUNCHER 1 2>&1 | Out-Null
Info 'When the phone asks, allow Loka Vision Pro in Shizuku. That is the only tap needed.'
Info 'After the phone restarts, run this file again and pick option 2 to start Shizuku.'
Write-Host ''
Read-Host '  All done. Press Enter to close'
