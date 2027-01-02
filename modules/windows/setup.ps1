#Requires -Version 7.5
#Requires -RunAsAdministrator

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

function Write-ChangedText {
    param([string] $Path, [string] $Content)

    $existing = Get-Content -Raw -LiteralPath $Path -ErrorAction Ignore
    $null = @($Content).Where({
        -not (Test-Path -LiteralPath $Path) -or
            ($existing ?? '').Replace("`r`n", "`n").TrimEnd("`n") -cne $_.Replace("`r`n", "`n").TrimEnd("`n")
    }).ForEach({
        Set-Content -LiteralPath $Path -Value $_
    })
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
$setup.files.GetEnumerator() | ForEach-Object {
    $source = Join-Path $PSScriptRoot "files\$($_.Value)"
    Resolve-Target $_.Key | Where-Object { (Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $_ -ErrorAction Ignore)?.Hash } | ForEach-Object {
        Copy-Item -LiteralPath $source -Destination $_ -Force
    }
}
$setup.merge.GetEnumerator() | ForEach-Object {
    $target = Resolve-Target $_.Key
    $base = (Get-Content -Raw -LiteralPath $target -ErrorAction Ignore | ConvertFrom-Json -AsHashtable) ?? @{}
    Write-ChangedText $target (Merge-Tree $base $_.Value | ConvertTo-Json -Depth 32)
}
$setup.acl.GetEnumerator().ForEach({ $null = icacls.exe ([Environment]::ExpandEnvironmentVariables($_.Key)) ([string[]] $_.Value) })
$watched.Where({ (Get-FileHash -LiteralPath $_.Path).Hash -ne $_.Hash }).ForEach({ $_.Service }) |
    Sort-Object -Unique | ForEach-Object { Restart-Service -Name $_ }

# --- [MCP] ------------------------------------------------------------------------------

$google = Join-Path $setup.state 'google'
$runtime = 'cpython-3.15-windows-x86_64-none'
$python = Join-Path $google 'Scripts\python.exe'
$services = @{
    google = '"{0}" "{1}\accounts.py" "{1}\settings.json" serve' -f $python, $google
    'mcp-muxer' = 'mcp-muxer.exe --listen 127.0.0.1:7492'
}
Get-ScheduledTask -TaskName $services.Keys -ErrorAction Ignore | Stop-ScheduledTask
Get-Process -Name mcp-muxer -ErrorAction SilentlyContinue | Stop-Process -Force -PassThru | ForEach-Object { $_.WaitForExit() }
npm.cmd install --global '--allow-scripts=workerd,@higgsfield/cli' --no-audit --no-fund $setup.npm
$setup.pypi.ForEach({ uv tool install --python $runtime --upgrade $_ })
uv tool update-shell
rustup toolchain install nightly --profile minimal
cargo +nightly install -Zbindeps -Zgit=shallow-deps -Zgitoxide --locked --git $setup.muxer mcp-muxer
uv venv --allow-existing --python $runtime $google
uv pip install --upgrade --python $python $setup.google
$state = $env:XDG_STATE_HOME ?? (Join-Path $HOME '.local\state')
jq.exe --arg state $state '{accounts: (.google.accounts | with_entries(select(.value.project) | .value = {services: .value.services, adc: "\($state)/google/\(.key)/adc.json"}))}' "$PSScriptRoot\toolset.json" |
    Set-Content -LiteralPath "$google\settings.json"

# --- [ACCOUNTS] -------------------------------------------------------------------------

$login = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'login.json') | ConvertFrom-Json -AsHashtable -DateKind String
$login.environment | ConvertTo-Json -Compress | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString |
    Set-Content -LiteralPath "$env:LOCALAPPDATA\cli.session"
& (Join-Path $setup.state 'session.ps1')
$login.google | ConvertTo-Json -Compress -Depth 32 | uv run --no-project --python 3.15 "$PSScriptRoot\signin.py"
$login.instructions | uv run --no-project --python 3.15 "$PSScriptRoot\agents.py" --user "$PSScriptRoot\site.toml" @($setup['devRoot'] ?? @())

# --- [USER_SERVICES] --------------------------------------------------------------------

$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
$services.GetEnumerator() | ForEach-Object {
    $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -File "{0}\session.ps1" run "{1}" {2}' -f $setup.state, $HOME, $_.Value
    $action = New-ScheduledTaskAction -Execute powershell.exe -Argument $arguments
    Register-ScheduledTask -TaskName $_.Key -Force -Action $action -Trigger $trigger -Principal $principal -Settings $settings | Start-ScheduledTask
}

# --- [DESKTOP] --------------------------------------------------------------------------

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
if ((& $explorer $document) -ne (& $explorer $applied.resources)) { Stop-Process -Name explorer -Force }

Get-ChildItem -LiteralPath $setup.folders.path | Where-Object Name -NotIn $setup.folders.names | Remove-Item -Recurse -Force

Write-ChangedText (Join-Path (Split-Path $PROFILE.CurrentUserAllHosts) 'init.ps1') (
    $setup.inits.ForEach({
        $rendered = (& $_.program $_.args) -join "`n"
        @($_.omit).Count ? ($rendered -replace ($_.omit -join '|')) : $rendered
    }) -join "`n"
)

$names = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName'
@($setup.hostname).Where({ $_ -ne (Get-ItemProperty $names).ComputerName }).ForEach({ Rename-Computer -NewName $_ -Force -WarningAction SilentlyContinue })

$setup.knownFolders.GetEnumerator() | ForEach-Object {
    Set-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name $_.Key -Value $shell.Namespace($_.Value).Self.Path
}
$pinned = @($shell.Namespace('shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}').Items() | ForEach-Object Path)
$setup.pins.Where({ $_ -notin $pinned -and (Test-Path -LiteralPath $_) }).ForEach({ $shell.Namespace($_).Self.InvokeVerb('pintohome') })

$setup.clean.Where({ Get-Command $_.program -ErrorAction Ignore }).ForEach({ $null = & $_.program $_.args })

Write-ChangedText "$ledger.pending" (@{
    configurationRevision = $setup.configurationRevision
    resources = $document
    files = @($setup.files.Keys)
} | ConvertTo-Json -Depth 16)
exit ([int] ((Get-ItemProperty $names).ComputerName -ne $env:COMPUTERNAME ? [ExitCode]::RebootRequired : [ExitCode]::Success))
