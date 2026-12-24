<#
.SYNOPSIS
Installs Agent Profiles for Windows for the current user. No admin rights needed.

.DESCRIPTION
Puts the tray app and its engine in %LOCALAPPDATA%\Programs\AgentProfiles, adds
an `agent-profiles` command to the user PATH, a Start menu shortcut and (unless
-NoStartup) a launch-at-sign-in entry, then starts the tray.

The package comes from -From (the unzipped AgentProfiles-Windows-x64 folder or
its .zip) or, without it, from the latest GitHub release of -Repo.

Profiles are not touched: installing, updating or uninstalling keeps every
Claude, Codex and Antigravity profile as it is.

.EXAMPLE
irm https://raw.githubusercontent.com/ajipurn/agent-profiles/main/scripts/install-windows.ps1 | iex

.EXAMPLE
.\scripts\install-windows.ps1 -From "$HOME\Downloads\AgentProfiles-Windows-x64"

.EXAMPLE
.\scripts\install-windows.ps1 -Uninstall
#>
param(
    [string]$From = '',
    [string]$Repo = 'ajipurn/agent-profiles',
    [switch]$Uninstall,
    [switch]$NoStartup,
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$App = Join-Path $env:LOCALAPPDATA 'Programs\AgentProfiles'
$Bin = Join-Path $App 'bin'
$Tray = Join-Path $App 'AgentProfiles.exe'
$Shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Agent Profiles.lnk'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$RunName = 'AgentProfiles'

function Write-Step([string]$Text) { Write-Host "  $Text" }

# The user PATH, read and written unexpanded so %VARIABLES% in it survive.
function Get-UserPath {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    try { return [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames') } finally { $key.Close() }
}

function Set-UserPath([string]$Value) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try { $key.SetValue('Path', $Value, [Microsoft.Win32.RegistryValueKind]::ExpandString) } finally { $key.Close() }
    # Tell Explorer, so terminals opened from now on see the change.
    if (-not ('AgentProfilesInstall.Native' -as [type])) {
        Add-Type -Namespace AgentProfilesInstall -Name Native -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
    }
    $result = [UIntPtr]::Zero
    [void][AgentProfilesInstall.Native]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
}

function Get-PathEntries([string]$Value) { @($Value -split ';' | Where-Object { $_ }) }

function Test-SamePath([string]$A, [string]$B) {
    [Environment]::ExpandEnvironmentVariables($A).TrimEnd('\') -ieq $B.TrimEnd('\')
}

function Stop-Tray {
    $running = @(Get-Process -Name AgentProfiles -ErrorAction SilentlyContinue)
    foreach ($process in $running) {
        Write-Step "Closing the running tray ($($process.Path))"
        $process.CloseMainWindow() | Out-Null
        if (-not $process.WaitForExit(3000)) { $process.Kill(); $process.WaitForExit(5000) | Out-Null }
    }
    # A read the tray started (a cost scan, say) can outlive it and keep the
    # engine's files locked: let it finish, then stop it. Only the engine
    # installed here, not one run from a build folder.
    $engines = @(Get-Process -Name agent-profiles -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -and (Split-Path $_.Path) -ieq $App
    })
    foreach ($process in $engines) {
        if (-not $process.WaitForExit(10000)) {
            Write-Step "Stopping a running agent-profiles read ($($process.Id))"
            $process.Kill(); $process.WaitForExit(5000) | Out-Null
        }
    }
}

if ($Uninstall) {
    Write-Host 'Uninstalling Agent Profiles'
    Stop-Tray
    $current = (Get-ItemProperty $RunKey -ErrorAction SilentlyContinue).$RunName
    if ($current -and $current.Trim('"') -ieq $Tray) { Remove-ItemProperty $RunKey -Name $RunName; Write-Step 'Removed the launch at sign-in' }
    if (Test-Path $Shortcut) { Remove-Item $Shortcut -Force; Write-Step 'Removed the Start menu shortcut' }
    $path = Get-UserPath
    $kept = @(Get-PathEntries $path | Where-Object { -not (Test-SamePath $_ $Bin) })
    if ($kept.Count -ne (Get-PathEntries $path).Count) { Set-UserPath ($kept -join ';'); Write-Step 'Removed agent-profiles from PATH' }
    if (Test-Path $App) { Remove-Item $App -Recurse -Force; Write-Step "Removed $App" }
    Write-Host 'Done. Your profiles were left as they are.'
    return
}

Write-Host 'Installing Agent Profiles'

# 1. Find the package: a folder holding AgentProfiles.exe and agent-profiles.exe.
$temp = $null
try {
    if (-not $From) {
        $url = "https://github.com/$Repo/releases/latest/download/AgentProfiles-Windows-x64.zip"
        $temp = Join-Path ([IO.Path]::GetTempPath()) ("agent-profiles-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory $temp | Out-Null
        Write-Step "Downloading $url"
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $url -OutFile (Join-Path $temp 'package.zip') -UseBasicParsing
        $From = Join-Path $temp 'package.zip'
    }
    $From = (Resolve-Path $From).Path
    if ((Get-Item $From) -isnot [IO.DirectoryInfo]) {
        if (-not $temp) {
            $temp = Join-Path ([IO.Path]::GetTempPath()) ("agent-profiles-" + [Guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory $temp | Out-Null
        }
        $unzipped = Join-Path $temp 'package'
        Expand-Archive -Path $From -DestinationPath $unzipped
        $From = $unzipped
    }
    $engine = Get-ChildItem $From -Recurse -Filter 'agent-profiles.exe' | Where-Object { Test-Path (Join-Path $_.DirectoryName 'AgentProfiles.exe') } | Select-Object -First 1
    if (-not $engine) { throw "No AgentProfiles.exe with agent-profiles.exe next to it in $From." }
    $source = $engine.DirectoryName
    if (Test-SamePath $source $App) { throw "$source is already the install folder." }

    # 2. Replace the installed files. Only the package's own files are copied,
    #    not folders someone keeps beside them (backups and the like).
    Stop-Tray
    New-Item -ItemType Directory -Force $App | Out-Null
    Get-ChildItem $App -File | Remove-Item -Force
    Get-ChildItem $source -File | Copy-Item -Destination $App -Force
    Write-Step "Copied $((Get-ChildItem $App -File).Count) files to $App"
} finally {
    if ($temp -and (Test-Path $temp)) { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
}

# 3. The `agent-profiles` command. A small launcher in bin\, so PATH gets only
#    that folder and not the engine's DLLs, which other programs could pick up.
New-Item -ItemType Directory -Force $Bin | Out-Null
Set-Content -Path (Join-Path $Bin 'agent-profiles.cmd') -Encoding ASCII -Value @(
    '@echo off'
    '"%~dp0..\agent-profiles.exe" %*'
    'exit /b %ERRORLEVEL%'
)
$path = Get-UserPath
if (-not (Get-PathEntries $path | Where-Object { Test-SamePath $_ $Bin })) {
    Set-UserPath ((@(Get-PathEntries $path) + $Bin) -join ';')
    Write-Step "Added $Bin to PATH (open a new terminal to use agent-profiles)"
}

# 4. Start menu shortcut and launch at sign-in.
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut($Shortcut)
$link.TargetPath = $Tray
$link.WorkingDirectory = $App
$link.Description = 'Agent Profiles'
$link.Save()
Write-Step 'Added Agent Profiles to the Start menu'
if (-not $NoStartup) {
    # Never New-Item -Force here: on a registry key it wipes every other value.
    if (-not (Test-Path $RunKey)) { New-Item -Path $RunKey | Out-Null }
    Set-ItemProperty -Path $RunKey -Name $RunName -Value "`"$Tray`""
    Write-Step 'Agent Profiles starts when you sign in'
}

# 5. Check the engine runs from its new home, then start the tray.
& (Join-Path $App 'agent-profiles.exe') providers --json | Out-Null
if ($LASTEXITCODE -ne 0) { throw "The installed agent-profiles.exe did not run ($LASTEXITCODE)." }
if (-not $NoLaunch) { Start-Process -FilePath $Tray -WorkingDirectory $App }
Write-Host "Done. Agent Profiles is installed in $App."
