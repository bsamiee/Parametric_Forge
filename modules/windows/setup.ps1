#Requires -Version 7.5
#Requires -RunAsAdministrator

[CmdletBinding()]
param([Parameter(Mandatory)] [int] $Configured)

# --- [CONSTANTS] -------------------------------------------------------------------------

enum WindowMessage : uint { FontChange = 0x001D; SettingChange = 0x001A }
enum SystemParameter : uint { SetCursors = 0x0057 }
[Flags()] enum ParameterUpdate : uint { UpdateIniFile = 1; SendChange = 2 }
[Flags()] enum MessageTimeout : uint { AbortIfHung = 2 }
enum ExitCode { Success = 0; RebootRequired = 3010 }

# --- [OPERATIONS] ------------------------------------------------------------------------

function Merge-Tree {
    [OutputType([Collections.IDictionary])]
    param([Collections.IDictionary] $Base, [Collections.IDictionary] $Overlay)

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
$broadcast = [IntPtr] 0xffff
$settingTimeout = [TimeSpan]::FromSeconds(5)
$themes = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes'

$setup = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'setup.json') | ConvertFrom-Json -AsHashtable
$shell = New-Object -ComObject Shell.Application
$env:DOCUMENTS = [Environment]::GetFolderPath('MyDocuments')
$env:Path = 'Machine', 'User' | ForEach-Object { [Environment]::GetEnvironmentVariable('Path', $_) } | Join-String -Separator ';'
$ledger = Join-Path $setup.state 'applied.json'
$applied = (Get-Content -Raw -LiteralPath $ledger -ErrorAction Ignore | ConvertFrom-Json -AsHashtable) ?? @{ resources = @(); files = @() }
$document = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'configuration.winget') | ConvertFrom-Json -AsHashtable).resources |
    Where-Object { $_.type -in 'Microsoft.Windows/Registry', 'Microsoft.WinGet/Package' -and $_.properties['_exist'] -ne $false }
Add-Type -Namespace WindowsSetup -Name Native -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern int AddFontResourceW(string path);
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern bool RemoveFontResourceW(string path);
[DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
[DllImport("user32.dll")] public static extern bool SystemParametersInfoW(uint action, uint param, IntPtr value, uint flags);
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr wParam, string lParam, uint flags, uint timeout, out IntPtr result);
'@

[hashtable[]] $watched = $setup.restartOnChange.GetEnumerator() | ForEach-Object {
    $path = Resolve-Target $_.Key
    @{ Path = $path; Service = $_.Value; Hash = (Get-FileHash -LiteralPath $path -ErrorAction Ignore)?.Hash }
}
$applied.files.Where({ $_ -notin $setup.files.Keys }).ForEach({ Remove-Item -LiteralPath ([Environment]::ExpandEnvironmentVariables($_)) -Force -ErrorAction Ignore })
$setup.files.GetEnumerator().ForEach({ Copy-Item -LiteralPath (Join-Path $PSScriptRoot "files\$($_.Value)") -Destination (Resolve-Target $_.Key) -Force })
$setup.merge.GetEnumerator() | ForEach-Object {
    $target = Resolve-Target $_.Key
    $base = (Get-Content -Raw -LiteralPath $target -ErrorAction Ignore | ConvertFrom-Json -AsHashtable) ?? @{}
    Merge-Tree $base $_.Value | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath $target
}
$setup.acl.GetEnumerator().ForEach({ $null = icacls.exe ([Environment]::ExpandEnvironmentVariables($_.Key)) ($_.Value -split ' ') })
$watched.Where({ (Get-FileHash -LiteralPath $_.Path).Hash -ne $_.Hash }).ForEach({ $_.Service }) |
    Sort-Object -Unique | ForEach-Object { Restart-Service -Name $_ }

$fonts = Join-Path $PSScriptRoot 'fonts'
(Get-Content -Raw -LiteralPath (Join-Path $fonts 'fonts.json') | ConvertFrom-Json -AsHashtable).GetEnumerator() | ForEach-Object {
    Set-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' -Name $_.Value -Value $_.Key
    $source = Join-Path $fonts $_.Key
    Join-Path $env:windir "Fonts\$($_.Key)" | Where-Object { (Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $_ -ErrorAction Ignore)?.Hash } | ForEach-Object {
        $null = [WindowsSetup.Native]::RemoveFontResourceW($_)
        Copy-Item -LiteralPath $source -Destination $_ -Force
        $null = [WindowsSetup.Native]::AddFontResourceW($_)
        $_
    }
} | Select-Object -Last 1 | ForEach-Object { $null = [WindowsSetup.Native]::PostMessageW($broadcast, [WindowMessage]::FontChange, [IntPtr]::Zero, [IntPtr]::Zero) }

Resolve-Target $setup.theme | Where-Object { (Get-ItemProperty $themes).CurrentTheme -ne $_ } | ForEach-Object {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'windows.theme') -Destination $_ -Force
    Get-Process SystemSettings -ErrorAction Ignore | Stop-Process -Force
    Start-Process rundll32.exe "$env:SystemRoot\System32\themecpl.dll,OpenThemeAction $_" -Wait
    $themeDeadline = [DateTime]::UtcNow.AddSeconds(15)
    while ((Get-ItemProperty $themes).CurrentTheme -ne $_ -and [DateTime]::UtcNow -lt $themeDeadline) {
        Start-Sleep -Milliseconds 100
    }
    Get-Process SystemSettings -ErrorAction Ignore | Stop-Process -Force
}

$null = [WindowsSetup.Native]::SystemParametersInfoW([SystemParameter]::SetCursors, 0, [IntPtr]::Zero, [ParameterUpdate] 'UpdateIniFile, SendChange')
('intl', 'Environment', 'Policy').ForEach({
    $null = [WindowsSetup.Native]::SendMessageTimeoutW($broadcast, [WindowMessage]::SettingChange, [IntPtr]::Zero, $_, [MessageTimeout]::AbortIfHung, $settingTimeout.TotalMilliseconds, [ref] [IntPtr]::Zero)
})
$explorer = { param($units) $units.Where({ $_.properties['keyPath'] -like '*\Explorer*' }) | ConvertTo-Json -Depth 8 -Compress }
@($Configured).Where({ $_ -eq 0 -and (& $explorer $document) -ne (& $explorer $applied.resources) }).ForEach({ Stop-Process -Name explorer -Force })

$dev = $setup.devDrive
$devVolume = (Get-Volume -FileSystemLabel $dev.label -ErrorAction Ignore) ?? (
    (Get-Volume -DriveLetter $dev.letter -ErrorAction Ignore) ? $null : $(
        $raw = @(Get-Disk | Where-Object PartitionStyle -EQ RAW)
        if ($raw.Count -ne 1 -or $raw[0].Size -ne $dev.sizeMiB * 1MB) {
            throw "Expected one uninitialized disk of $($dev.sizeMiB) MiB for the Dev Drive."
        }
        $raw |
            Initialize-Disk -PartitionStyle GPT -PassThru |
            New-Partition -UseMaximumSize -DriveLetter $dev.letter |
            Format-Volume -DevDrive -NewFileSystemLabel $dev.label -Confirm:$false
    )
)
@($devVolume) | Where-Object { $_ } | ForEach-Object {
    fsutil.exe devdrv trust "$($dev.letter):" | Out-Null
    Set-MpPreference -PerformanceModeStatus Enabled
}

$folders = [IO.Directory]::CreateDirectory($setup.folders).FullName
$staged = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'folders') -Directory)
$staged.Where({ -not (Test-Path -LiteralPath (Join-Path $folders $_.Name)) }).ForEach({
    $pending = Join-Path $folders ([IO.Path]::GetRandomFileName())
    Copy-Item -LiteralPath $_.FullName -Destination $pending -Recurse
    Move-Item -LiteralPath $pending -Destination (Join-Path $folders $_.Name)
})
Get-ChildItem -LiteralPath $folders | Where-Object Name -NotIn $staged.ForEach('Name') | Remove-Item -Recurse -Force

$setup.inits.ForEach({ ((& $_.program $_.args) -join "`n") -replace ($_.omit -join '|') }) -join "`n" |
    Set-Content -LiteralPath (Join-Path (Split-Path $PROFILE.CurrentUserAllHosts) 'init.ps1')

$names = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName'
@($setup.hostname).Where({ $_ -ne (Get-ItemProperty $names).ComputerName }).ForEach({ Rename-Computer -NewName $_ -Force -WarningAction SilentlyContinue })

$setup.knownFolders.GetEnumerator() | ForEach-Object {
    Set-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name $_.Key -Value $shell.Namespace($_.Value).Self.Path
}
$pinned = @($shell.Namespace('shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}').Items() | ForEach-Object Path)
$setup.pins.Where({ $_ -notin $pinned -and (Test-Path -LiteralPath $_) }).ForEach({ $shell.Namespace($_).Self.InvokeVerb('pintohome') })

@($setup.configure; $setup.clean).Where({ Get-Command $_.program -ErrorAction Ignore }).ForEach({ $null = & $_.program $_.args })

@{ resources = $Configured -eq 0 ? $document : $applied.resources; files = @($setup.files.Keys) } | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $ledger
exit ($Configured -ne [ExitCode]::Success ? $Configured : [int] ((Get-ItemProperty $names).ComputerName -ne $env:COMPUTERNAME ? [ExitCode]::RebootRequired : [ExitCode]::Success))
