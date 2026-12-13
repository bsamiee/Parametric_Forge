#Requires -Version 7.5
#Requires -RunAsAdministrator

# Exit code of winget configure, so the ledger records only a converged document
[CmdletBinding()]
param([Parameter(Mandatory)] [int] $Configured)

# --- [OPERATIONS] ------------------------------------------------------------------------

function Merge-Tree {
    [OutputType([Collections.IDictionary])]
    param([Collections.IDictionary] $Base, [Collections.IDictionary] $Overlay)

    # Id-keyed object lists keep the entries the overlay does not declare
    $Overlay.GetEnumerator() | ForEach-Object {
        $key, $current, $value = $_.Key, $Base[$_.Key], $_.Value
        $tree = $value -is [Collections.IDictionary] -and $current -is [Collections.IDictionary]
        $rows = $current -is [Collections.IList] -and $value -is [Collections.IList] -and $value.Where({ $_ -is [Collections.IDictionary] -and $_.Contains('Id') })
        $Base[$key] = $tree ? (Merge-Tree $current $value) : $rows ? @($current.Where({ $_.Id -notin $value.Id })) + $value : $value
    }
    $Base
}

function Resolve-Target {
    [OutputType([string])]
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
$ledger = Join-Path $setup.state 'applied.json'
$applied = (Test-Path -LiteralPath $ledger) ? (Get-Content -Raw -LiteralPath $ledger | ConvertFrom-Json -AsHashtable) : @{ resources = @(); files = @() }
$document = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'configuration.winget') | ConvertFrom-Json -AsHashtable).resources |
    Where-Object { $_.type -in 'Microsoft.Windows/Registry', 'Microsoft.WinGet/Package' -and $_.properties['_exist'] -ne $false }

# Services whose config file changes restart after the copy
[hashtable[]] $watched = $setup.restartOnChange.GetEnumerator() | ForEach-Object {
    $path = Resolve-Target $_.Key
    @{ Path = $path; Service = $_.Value; Hash = (Get-FileHash -LiteralPath $path -ErrorAction Ignore)?.Hash }
}
# Files an earlier apply placed and the setup no longer declares go
$applied.files.Where({ $_ -notin $setup.files.Keys }).ForEach({ Remove-Item -LiteralPath ([Environment]::ExpandEnvironmentVariables($_)) -Force -ErrorAction Ignore })
$setup.files.GetEnumerator().ForEach({ Copy-Item -LiteralPath (Join-Path $PSScriptRoot "files\$($_.Value)") -Destination (Resolve-Target $_.Key) -Force })
$setup.merge.GetEnumerator() | ForEach-Object {
    $target = Resolve-Target $_.Key
    $base = (Test-Path -LiteralPath $target) ? (Get-Content -Raw -LiteralPath $target | ConvertFrom-Json -AsHashtable) : @{}
    Merge-Tree $base $_.Value | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath $target
}

icacls.exe (Join-Path $env:ProgramData 'ssh\administrators_authorized_keys') /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
$watched.Where({ (Get-FileHash -LiteralPath $_.Path).Hash -ne $_.Hash }).ForEach({ Restart-Service $_.Service })
# 1Password's agent serves the OpenSSH pipe only while the stock agent service stays off
Get-Service ssh-agent -ErrorAction Ignore | Set-Service -StartupType Disabled -PassThru | Stop-Service
# DISM COM classes are unreachable from packaged pwsh, so Windows PowerShell removes capabilities
$setup.capabilitiesAbsent.ForEach({ powershell.exe -NoProfile -Command "Get-WindowsCapability -Online -Name '$_' | Where-Object State -EQ Installed | Remove-WindowsCapability -Online | Out-Null" })

# Machine fonts: copy, register under the full name fonts.json carries, load into the session, then announce WM_FONTCHANGE
Add-Type -Namespace WindowsSetup -Name Font -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern int AddFontResourceW(string path);
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern bool RemoveFontResourceW(string path);
[DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
'@
$fonts = Join-Path $PSScriptRoot 'fonts'
(Get-Content -Raw -LiteralPath (Join-Path $fonts 'fonts.json') | ConvertFrom-Json -AsHashtable).GetEnumerator() | ForEach-Object {
    $source = Join-Path $fonts $_.Key
    $target = Join-Path $env:windir "Fonts\$($_.Key)"
    $target | Where-Object { (Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $_ -ErrorAction Ignore)?.Hash } | ForEach-Object {
        $null = [WindowsSetup.Font]::RemoveFontResourceW($_)
        Copy-Item -LiteralPath $source -Destination $_ -Force
        $null = [WindowsSetup.Font]::AddFontResourceW($_)
    }
    Set-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' -Name $_.Value -Value $_.Key
}
$null = [WindowsSetup.Font]::PostMessageW([IntPtr] 0xffff, 0x1D, [IntPtr]::Zero, [IntPtr]::Zero)

# Theme applies once per content-named file; an open Settings window skips the accent palette recompute
Resolve-Target $setup.theme | Where-Object { (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes').CurrentTheme -ne $_ } | ForEach-Object {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'windows.theme') -Destination $_ -Force
    Get-Process SystemSettings -ErrorAction Ignore | Stop-Process -Force
    Start-Process rundll32.exe "$env:SystemRoot\System32\themecpl.dll,OpenThemeAction $_" -Wait
    Start-Sleep -Seconds 3
    Get-Process SystemSettings -ErrorAction Ignore | Stop-Process -Force
    Get-ChildItem -LiteralPath (Split-Path $_) -Exclude (Split-Path -Leaf $_) | Remove-Item
}

# Pointer, time format, environment and policy rows take effect in the running session without a sign-out
Add-Type -Namespace WindowsSetup -Name Session -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SystemParametersInfoW(uint action, uint param, IntPtr value, uint flags);
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr wParam, string lParam, uint flags, uint timeout, out IntPtr result);
'@
$null = [WindowsSetup.Session]::SystemParametersInfoW(0x57, 0, [IntPtr]::Zero, 3)
('intl', 'Environment', 'Policy').ForEach({ $null = [WindowsSetup.Session]::SendMessageTimeoutW([IntPtr] 0xffff, 0x1A, [IntPtr]::Zero, $_, 2, 5000, [ref] [IntPtr]::Zero) })
# Explorer reads its own rows only at start, so it restarts when they changed since the last apply
$explorer = { param($units) $units.Where({ $_.properties['keyPath'] -like '*\Explorer*' }) | ConvertTo-Json -Depth 8 -Compress }
@($Configured).Where({ $_ -eq 0 -and (& $explorer $document) -ne (& $explorer $applied.resources) }).ForEach({ Stop-Process -Name explorer -Force })

# Dev Drive on the second Parallels disk, formatted once, trusted for Defender performance mode
$dev = $setup.devDrive
$null = (Get-Volume -FileSystemLabel $dev.label -ErrorAction Ignore) ?? $(
    Get-Disk | Where-Object PartitionStyle -EQ RAW | Select-Object -First 1 | Initialize-Disk -PartitionStyle GPT -PassThru |
        New-Partition -UseMaximumSize -DriveLetter $dev.letter | Out-Null
    Format-Volume -DriveLetter $dev.letter -DevDrive -NewFileSystemLabel $dev.label -Confirm:$false)
fsutil.exe devdrv trust "$($dev.letter):" | Out-Null
Set-MpPreference -PerformanceModeStatus Enabled

# Prompt and history inits sit beside the shared profile, cached per apply so shells skip a process spawn each
$inits = Split-Path $PROFILE.CurrentUserAllHosts
starship init powershell --print-full-init | Set-Content -LiteralPath (Join-Path $inits 'starship.ps1')
atuin init powershell | Set-Content -LiteralPath (Join-Path $inits 'atuin.ps1')

# Computer name follows the VM's tailnet hostname; applies at the next restart
$names = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName'
@($setup.hostname).Where({ $_ -ne (Get-ItemProperty $names).ComputerName }).ForEach({ Rename-Computer -NewName $_ -Force -WarningAction SilentlyContinue })

# Empty desktop: shortcuts installers drop on the user and Public desktops
Remove-Item -Path "$([Environment]::GetFolderPath('Desktop'))\*.lnk", "$env:PUBLIC\Desktop\*.lnk" -Force -ErrorAction SilentlyContinue

# Screenshots known folder follows the shared Downloads
Set-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' `
    -Name '{B7BEDE81-DF94-4682-A7D8-57A52620B86F}' -Value $shell.Namespace('shell:Downloads').Self.Path
$pinned = @($shell.Namespace('shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}').Items() | ForEach-Object Path)
$setup.pins.Where({ $_ -notin $pinned -and (Test-Path -LiteralPath $_) }).ForEach({ $shell.Namespace($_).Self.InvokeVerb('pintohome') })

# Ledger of what this apply owns; resources advance only when configure converged
@{ resources = $Configured -eq 0 ? $document : $applied.resources; files = @($setup.files.Keys) } | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $ledger
# 3010: the rename waits for a restart, which the host performs
exit ($Configured -ne 0 ? $Configured : ((Get-ItemProperty $names).ComputerName -ne $env:COMPUTERNAME ? 3010 : 0))
