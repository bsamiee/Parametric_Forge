#Requires -Version 7.5
#Requires -RunAsAdministrator

# --- [OPERATIONS] ------------------------------------------------------------------------

function Merge-Tree {
    param([Collections.IDictionary] $Base, [Collections.IDictionary] $Overlay)

    $Overlay.GetEnumerator().ForEach({
        $Base[$_.Key] = $_.Value -is [Collections.IDictionary] -and $Base[$_.Key] -is [Collections.IDictionary] ?
            (Merge-Tree $Base[$_.Key] $_.Value) : $_.Value
    })
    $Base
}

function Resolve-Target {
    param([string] $Path)

    $target = [Environment]::ExpandEnvironmentVariables($Path)
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    $target
}

# --- [COMPOSITION] -----------------------------------------------------------------------

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$ProgressPreference = 'SilentlyContinue'

$setup = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'setup.json') | ConvertFrom-Json -AsHashtable
$shell = New-Object -ComObject Shell.Application
$env:DOCUMENTS = [Environment]::GetFolderPath('MyDocuments')
$env:Path = 'Machine', 'User' | ForEach-Object { [Environment]::GetEnvironmentVariable('Path', $_) } | Join-String -Separator ';'

# Services whose config file changes restart after the copy
$before = @{}
$setup.restartOnChange.Keys.ForEach({ $before[$_] = (Get-FileHash -LiteralPath (Resolve-Target $_) -ErrorAction Ignore)?.Hash })
$setup.files.GetEnumerator().ForEach({ Copy-Item -LiteralPath (Join-Path $PSScriptRoot $_.Value) -Destination (Resolve-Target $_.Key) -Force })
$setup.merge.GetEnumerator().ForEach({
    $target = Resolve-Target $_.Key
    $overlay = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot $_.Value) | ConvertFrom-Json -AsHashtable
    $base = (Test-Path -LiteralPath $target) ? (Get-Content -Raw -LiteralPath $target | ConvertFrom-Json -AsHashtable) : @{}
    Merge-Tree $base $overlay | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath $target
})

icacls.exe (Join-Path $env:ProgramData 'ssh\administrators_authorized_keys') /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
$setup.restartOnChange.GetEnumerator().Where({ (Get-FileHash -LiteralPath (Resolve-Target $_.Key)).Hash -ne $before[$_.Key] }).ForEach({ Restart-Service $_.Value })
# DISM COM classes are unreachable from packaged pwsh, so Windows PowerShell removes capabilities
$setup.capabilitiesAbsent.ForEach({ powershell.exe -NoProfile -Command "Get-WindowsCapability -Online -Name '$_' | Where-Object State -EQ Installed | Remove-WindowsCapability -Online | Out-Null" })

# Machine fonts: copy, register under the full name fonts.json carries, load into the session, then announce WM_FONTCHANGE
Add-Type -Namespace WindowsSetup -Name Font -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern int AddFontResourceW(string path);
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern bool RemoveFontResourceW(string path);
[DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
'@
$fonts = Join-Path $PSScriptRoot 'fonts'
(Get-Content -Raw -LiteralPath (Join-Path $fonts 'fonts.json') | ConvertFrom-Json -AsHashtable).GetEnumerator().ForEach({
    $source = Join-Path $fonts $_.Key
    @(Join-Path $env:windir "Fonts\$($_.Key)").Where({ (Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $_ -ErrorAction Ignore)?.Hash }).ForEach({
        $null = [WindowsSetup.Font]::RemoveFontResourceW($_)
        Copy-Item -LiteralPath $source -Destination $_ -Force
        $null = [WindowsSetup.Font]::AddFontResourceW($_)
    })
    Set-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' -Name $_.Value -Value $_.Key
})
$null = [WindowsSetup.Font]::PostMessageW([IntPtr] 0xffff, 0x1D, [IntPtr]::Zero, [IntPtr]::Zero)

# Theme applies once per content-named file; an open Settings window skips the accent palette recompute
@(Resolve-Target $setup.theme).Where({ (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes').CurrentTheme -ne $_ }).ForEach({
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'windows.theme') -Destination $_ -Force
    Get-Process SystemSettings -ErrorAction Ignore | Stop-Process -Force
    Start-Process rundll32.exe "$env:SystemRoot\System32\themecpl.dll,OpenThemeAction $_" -Wait
    Start-Sleep -Seconds 3
    Get-Process SystemSettings -ErrorAction Ignore | Stop-Process -Force
    Get-ChildItem -LiteralPath (Split-Path $_) -Exclude (Split-Path -Leaf $_) | Remove-Item
})

# Pointer size and time format rows take effect in the running session without a sign-out
Add-Type -Namespace WindowsSetup -Name Session -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SystemParametersInfoW(uint action, uint param, IntPtr value, uint flags);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr wParam, string lParam, uint flags, uint timeout, out IntPtr result);
'@
$null = [WindowsSetup.Session]::SystemParametersInfoW(0x57, 0, [IntPtr]::Zero, 3)
$null = [WindowsSetup.Session]::SendMessageTimeoutW([IntPtr] 0xffff, 0x1A, [IntPtr]::Zero, 'intl', 2, 5000, [ref] [IntPtr]::Zero)

# Dev Drive on the second Parallels disk, formatted once, trusted for Defender performance mode
$dev = $setup.devDrive
$null = (Get-Volume -FileSystemLabel $dev.label -ErrorAction Ignore) ?? $(
    Get-Disk | Where-Object PartitionStyle -EQ RAW | Select-Object -First 1 | Initialize-Disk -PartitionStyle GPT -PassThru |
        New-Partition -UseMaximumSize -DriveLetter $dev.letter | Out-Null
    Format-Volume -DriveLetter $dev.letter -DevDrive -NewFileSystemLabel $dev.label -Confirm:$false)
fsutil.exe devdrv trust "$($dev.letter):" | Out-Null
Set-MpPreference -PerformanceModeStatus Enabled

# Starship init cached per apply, so shells skip a process spawn
starship init powershell --print-full-init | Set-Content -LiteralPath (Resolve-Target '%LOCALAPPDATA%\starship\init.ps1')

# Empty desktop: shortcuts installers drop on the user and Public desktops
Remove-Item -Path "$([Environment]::GetFolderPath('Desktop'))\*.lnk", "$env:PUBLIC\Desktop\*.lnk" -Force -ErrorAction SilentlyContinue

# Screenshots known folder follows the shared Downloads
Set-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' `
    -Name '{B7BEDE81-DF94-4682-A7D8-57A52620B86F}' -Value $shell.Namespace('shell:Downloads').Self.Path
$pinned = @($shell.Namespace('shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}').Items() | ForEach-Object Path)
$setup.pins.Where({ $_ -notin $pinned -and (Test-Path -LiteralPath $_) }).ForEach({ $shell.Namespace($_).Self.InvokeVerb('pintohome') })
