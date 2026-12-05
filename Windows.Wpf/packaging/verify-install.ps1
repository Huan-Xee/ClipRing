param(
    [Parameter(Mandatory)][ValidateSet('x86', 'x64')][string]$Arch,
    [Parameter(Mandatory)][ValidateSet('1.0.0', '1.0.1')][string]$PreviousVersion
)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Installation and clipboard startup checks require a disposable GitHub-hosted Windows runner.'
}
$build = (Resolve-Path dist/windows-wpf).Path
$portable = Join-Path $build "$Arch/PasteBack.exe"
$installer = Join-Path $build "PasteBack-Setup-$Arch.exe"
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ClipRing'
$programs = [Environment]::GetFolderPath('Programs')
$link = Join-Path $programs 'PasteBack.lnk'
$oldLink = Join-Path $programs '剪贴环.lnk'
$freshDir = Join-Path $env:LOCALAPPDATA 'Programs\PasteBack'
$legacyDir = Join-Path $env:LOCALAPPDATA 'Programs\ClipRing'
$env:DOTNET_BUNDLE_EXTRACT_BASE_DIR = Join-Path $env:RUNNER_TEMP 'wpf-bundle'
$version = [string]([xml](Get-Content -Raw Windows.Wpf/PasteBack.csproj)).Project.PropertyGroup.Version
if ((Test-Path $key) -or (Test-Path $freshDir) -or (Test-Path $legacyDir)) { throw 'Expected a clean runner' }

function Invoke-Installer([string]$File) {
    $p = Start-Process -FilePath $File -ArgumentList '/S' -PassThru
    if (-not $p.WaitForExit(180000)) { $p.Kill(); throw "$File timed out" }
    if ($p.ExitCode -ne 0) { throw "$File exited with $($p.ExitCode)" }
}

# Inspect windows owned by the launched process, including its hidden WinForms
# NotifyIcon and WPF history panel. A startup error dialog must fail the test.
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class TrayProbe {
    delegate bool Callback(IntPtr hwnd, IntPtr parameter);
    [DllImport("user32")] static extern bool EnumWindows(Callback callback, IntPtr parameter);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint owner);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder buf, int count);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, StringBuilder buf, int count);
    public static bool IsReady(int pid) {
        bool panel = false, forms = false, errorDialog = false;
        EnumWindows(delegate(IntPtr window, IntPtr unused) {
            uint owner; GetWindowThreadProcessId(window, out owner);
            if (owner == pid) {
                var cls = new StringBuilder(256); var text = new StringBuilder(256);
                GetClassName(window, cls, cls.Capacity); GetWindowText(window, text, text.Capacity);
                string name = cls.ToString();
                panel |= name.StartsWith("HwndWrapper[") && text.ToString() == "PasteBack";
                forms |= name.StartsWith("WindowsForms10.");
                errorDialog |= name == "#32770";
            }
            return true;
        }, IntPtr.Zero);
        if (errorDialog) throw new InvalidOperationException("App opened a startup dialog.");
        return panel && forms;
    }
}
'@

function Test-Tray([string]$Exe) {
    $p = Start-Process -FilePath $Exe -PassThru
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(45)
        do {
            if ($p.HasExited) { throw "$Exe exited during startup ($($p.ExitCode))" }
            if ([TrayProbe]::IsReady($p.Id)) { return }
            Start-Sleep -Milliseconds 200
        } while ([DateTime]::UtcNow -lt $deadline)
        throw "Could not find the WPF history window and WinForms tray host for $Exe"
    } finally {
        if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }
        $p.Dispose()
    }
}

function Test-Install([string]$Directory) {
    $app = Join-Path $Directory 'PasteBack.exe'
    $target = (New-Object -ComObject WScript.Shell).CreateShortcut($link).TargetPath
    if ($target -ne $app) { throw "Unexpected shortcut target $target" }
    $entry = Get-ItemProperty $key
    if ($entry.DisplayName -ne 'PasteBack' -or $entry.DisplayVersion -ne $version -or
        $entry.InstallLocation -ne $Directory -or $entry.DisplayIcon -ne $app) {
        throw 'Incorrect Add/Remove Programs entry'
    }
    foreach ($file in @('PasteBack.exe', 'THIRD-PARTY-NOTICES.txt')) {
        if ((Get-FileHash (Join-Path $Directory $file)).Hash -ne (Get-FileHash "$build/$Arch/$file").Hash) {
            throw "Installed file differs from portable file: $file"
        }
    }
    Test-Tray $app
}

function Remove-App([string]$Directory) {
    Invoke-Installer (Join-Path $Directory 'Uninstall.exe')
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    while ((Test-Path (Join-Path $Directory 'Uninstall.exe')) -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 250
    }
    foreach ($path in @($link, $key, "$Directory/Uninstall.exe", "$Directory/PasteBack.exe", "$Directory/THIRD-PARTY-NOTICES.txt")) {
        if (Test-Path $path) { throw "Uninstall left an application file or entry: $path" }
    }
}

foreach ($file in @($portable, $installer)) {
    $info = (Get-Item $file).VersionInfo
    if ($info.ProductName -ne 'PasteBack' -or $info.FileVersion -ne "$version.0") {
        throw "$file has unexpected PE version or product name: $($info.FileVersion), $($info.ProductName)"
    }
}
Test-Tray $portable
if (-not (Get-ChildItem $env:DOTNET_BUNDLE_EXTRACT_BASE_DIR -Recurse -Filter 'libSkiaSharp.dll')) {
    throw 'Portable app did not extract its native SkiaSharp runtime'
}

# A file with the legacy executable's name in an unregistered directory is not ours.
New-Item -ItemType Directory $freshDir | Out-Null
$unrelated = Join-Path $freshDir 'ClipRing.exe'
Set-Content -LiteralPath $unrelated -Value 'independent fixture'
Invoke-Installer $installer
Test-Install $freshDir
Remove-App $freshDir
if ((Get-Content -LiteralPath $unrelated) -ne 'independent fixture') { throw 'Unrelated file was changed' }
Remove-Item -LiteralPath $unrelated
Remove-Item -LiteralPath $freshDir

# Exercise the original signed-off release installer before upgrading in place.
$oldName = if ($PreviousVersion -eq '1.0.0') { 'ClipRing' } else { 'PasteBack' }
$oldDir = if ($oldName -eq 'ClipRing') { $legacyDir } else { $freshDir }
$oldFile = "$oldName-Setup-$Arch.exe"
$downloads = Join-Path $env:RUNNER_TEMP 'previous-release'
gh release download "windows-v$PreviousVersion" --repo Huan-Xee/PasteBack --dir $downloads --pattern $oldFile --pattern SHA256SUMS.txt
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$checksum = (Get-FileHash "$downloads/$oldFile").Hash.ToLowerInvariant()
if ((Get-Content "$downloads/SHA256SUMS.txt") -notcontains "$checksum  $oldFile") { throw 'Previous installer checksum mismatch' }
Invoke-Installer "$downloads/$oldFile"
if ((Get-ItemProperty $key).DisplayVersion -ne $PreviousVersion) { throw 'Previous version was not installed' }

$data = Join-Path $env:LOCALAPPDATA 'ClipRing\History'
New-Item -ItemType Directory -Force $data | Out-Null
$sentinel = Join-Path $data 'previous-history-fixture.bin'
Set-Content -LiteralPath $sentinel -Value 'previous history'
Invoke-Installer $installer
Test-Install $oldDir
if ((Test-Path "$oldDir/ClipRing.exe") -or (Test-Path $oldLink)) { throw 'Stale legacy executable or shortcut' }
Remove-App $oldDir
if (Test-Path $oldDir) { throw 'Uninstall left the managed application directory' }
if ((Get-Content -LiteralPath $sentinel) -ne 'previous history') { throw 'Upgrade or uninstall damaged old data' }
