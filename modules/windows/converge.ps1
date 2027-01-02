#Requires -RunAsAdministrator
param([string] $Hostname = $env:COMPUTERNAME)

# --- [OPERATIONS] -----------------------------------------------------------------------

function Invoke-Native {
    $command, $arguments = $args
    & $command @arguments
    @($LASTEXITCODE).Where({ $_ }).ForEach({ throw "$command exited $_" })
}

function Expand-Release {
    [OutputType([string])]
    param([string] $Name, [string] $Root)

    $release = $pins.$Name
    $url = @($release.assets.$target.url, $release.url).Where({ $_ })[0]
    $path = Join-Path $Root $release.version
    @($path).Where({ -not (Test-Path -LiteralPath $_) }).ForEach({
        $archive = Join-Path $env:TEMP ([IO.Path]::GetFileName($url))
        $null = [IO.Directory]::CreateDirectory("$path.pending")
        Invoke-Native curl.exe -fsSL --retry 3 -o $archive $url
        Invoke-Native "$env:SystemRoot\System32\tar.exe" -xf $archive -C "$path.pending"
        Move-Item -LiteralPath "$path.pending" -Destination $path
        Remove-Item -LiteralPath $archive
    })
    Get-ChildItem -LiteralPath $Root -Attributes 'Directory+!ReparsePoint' |
        Where-Object FullName -NE $path |
        Move-Item -Destination { "$($_.FullName).stale" } -PassThru -ErrorAction Ignore |
        Remove-Item -Recurse -Force
    $path
}

function Write-Protected {
    param([string] $Path, [string] $Text, [string[]] $Grant)

    $null = [IO.Directory]::CreateDirectory((Split-Path $Path))
    [IO.File]::WriteAllText("$Path.pending", '')
    $null = Invoke-Native icacls.exe "$Path.pending" /inheritance:r /grant:r @Grant
    [IO.File]::WriteAllText("$Path.pending", $Text)
    Move-Item -LiteralPath "$Path.pending" -Destination $Path -Force
}

function Write-Text {
    [OutputType([string])]
    param([string] $Path, [string] $Text)

    @($Path).Where({ (Get-Content -Raw -LiteralPath $_ -ErrorAction Ignore) -cne $Text }).ForEach({
        $null = [IO.Directory]::CreateDirectory((Split-Path $_))
        [IO.File]::WriteAllText($_, $Text)
        $_
    })
}

function Read-Json {
    [OutputType([Collections.IDictionary])]
    param([string] $Path)

    Get-Content -Raw -LiteralPath (Join-Path $modules $Path) | ConvertFrom-Json -AsHashtable
}

function Expand-Token {
    param($Node)

    switch (, $Node) {
        { $_ -is [Collections.IDictionary] } {
            $tree = [ordered]@{}
            $_.GetEnumerator() | ForEach-Object { $tree[[string] (Expand-Token $_.Key)] = Expand-Token $_.Value }
            return $tree
        }
        { $_ -is [Collections.IList] } { return , @($_ | ForEach-Object { Expand-Token $_ }) }
        { $_ -isnot [string] } { return $_ }
        { $_ -match '^@[\w.]+@$' } { return $tokens[$_.Trim('@')] }
        default { return [regex]::Replace($_, '@([\w.]+)@', { $tokens[$args[0].Groups[1].Value] }) }
    }
}

function Merge-Tree {
    [OutputType([Collections.IDictionary])]
    param([Collections.IDictionary] $Base, [Collections.IDictionary] $Overlay)

    $Overlay.GetEnumerator() | ForEach-Object {
        $key, $current, $value = $_.Key, $Base[$_.Key], $_.Value
        $Base[$key] = switch ($true) {
            { $value -is [Collections.IDictionary] -and $current -is [Collections.IDictionary] } { Merge-Tree $current $value; break }
            { $value -is [Collections.IList] -and $value.Id } { , (@($current).Where({ $_ -and $_.Id -notin $value.Id }) + $value); break }
            default { , $value }
        }
    }
    $Base
}

function Merge-Json {
    [OutputType([string])]
    param([string] $Path, [Collections.IDictionary] $Overlay)

    $current = Get-Content -Raw -LiteralPath $Path -ErrorAction Ignore | ConvertFrom-Json -AsHashtable
    Write-Text $Path (Merge-Tree (@($current, @{}).Where({ $_ -is [Collections.IDictionary] })[0]) $Overlay | ConvertTo-Json -Depth 32)
}

function Set-RegistryRow {
    param([Parameter(ValueFromPipeline)] $Row)

    process {
        $data = switch ($Row.Data) {
            { $_ -is [long] } { [int] $_ }
            { $_ -is [Collections.IDictionary] } { $_ | ConvertTo-Json -Depth 8 -Compress }
            default { $_ }
        }
        @($Row).Where({ [Microsoft.Win32.Registry]::GetValue($_.Path, $_.Name, $null) -cne $data }).ForEach({
            [Microsoft.Win32.Registry]::SetValue($_.Path, $_.Name, $data)
            $_.Path
        })
    }
}

function Start-Session {
    param([string] $Name, [string] $Command, [hashtable] $Schedule = @{})

    $action = New-ScheduledTaskAction -Execute conhost.exe -Argument "--headless $Command"
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $Name -Force -Action $action -Principal $principal -Settings $settings @Schedule | Start-ScheduledTask
}

# --- [BOOTSTRAP] ------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$PSNativeCommandUseErrorActionPreference = $true
@($input).Where({ $_ }).ForEach({ $env:OP_SERVICE_ACCOUNT_TOKEN = $_ })
$modules = Split-Path $PSScriptRoot
$arch = [string] [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
$cpu = @{ Arm64 = 'aarch64'; X64 = 'x86_64' }[$arch]
$target = "$cpu-windows"
$administrators = 'Administrators:F', 'SYSTEM:F'
$accept = '--exact', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity'
$pins, $identities = 'packages\pins.json', 'system\identities.json' | ForEach-Object { Get-Content -Raw -LiteralPath (Join-Path $modules $_) | ConvertFrom-Json }

if ($PSVersionTable.PSEdition -eq 'Desktop') {
    @{ PowerShell = '7'; mise = 'current' }.GetEnumerator() | ForEach-Object {
        $root = Join-Path $env:ProgramFiles $_.Key
        $release = Expand-Release $_.Key $root
        $link = Join-Path $root $_.Value
        $held = Get-Item -LiteralPath $link -ErrorAction Ignore
        @($release).Where({ $held.Target -notcontains $_ }).ForEach({
            @($held).Where({ $_ }).ForEach({ [IO.Directory]::Delete($_.FullName) })
            $null = New-Item -ItemType Junction -Path $link -Target $_
        })
    }
    $packages = 'Microsoft.DesktopAppInstaller', 'Microsoft.VCLibs.140.00.UWPDesktop' | ForEach-Object { Get-AppxPackage -AllUsers $_ } | Where-Object Architecture -EQ $arch
    $env:Path = (@($packages.InstallLocation) + $env:Path) -join ';'
    @('Microsoft.OpenSSH.Preview').Where({ -not (Get-Service sshd -ErrorAction Ignore) }).ForEach({ Invoke-Native winget.exe install --id $_ --scope machine @accept })
    Write-Protected "$env:ProgramData\ssh\administrators_authorized_keys" (($identities.PSObject.Properties.Value.user -join "`n") + "`n") $administrators
    Set-Service -Name sshd -StartupType Automatic -Status Running
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    @($identity).Where({ $_.IsSystem }).ForEach({ Get-NetFirewallRule -DisplayName '*OpenSSH*' | Set-NetFirewallRule -Profile Any })
    @($identity).Where({ -not $_.IsSystem }).ForEach({
        & "$env:ProgramFiles\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Hostname $Hostname
    })
    exit $LASTEXITCODE
}

# --- [DATA] -----------------------------------------------------------------------------

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Set-Location -LiteralPath $HOME
$state = Join-Path $env:ProgramData 'cli'
$google = Join-Path $state 'google'
$sessionFile = Join-Path $env:LOCALAPPDATA 'cli.session'
$bin = "$env:LOCALAPPDATA\mise\shims", "$env:ProgramFiles\mise\current\mise\bin", "$env:ProgramFiles\PowerShell\7"
$env:Path = (@($bin) + [Environment]::GetEnvironmentVariable('Path', 'Machine') + [Environment]::GetEnvironmentVariable('Path', 'User') + $env:Path) -join ';'
$env:MISE_YES = '1'
$env:UV_PYTHON = "cpython-3.15-windows-$cpu-none"
$env:LC_ALL = 'en-US'
$shell = New-Object -ComObject Shell.Application
$manufacturer = (Get-CimInstance Win32_ComputerSystem).Manufacturer

$manifest = Join-Path $modules 'cli\toolset.json'
$toolset, $theme, $system, $inits = 'cli\toolset.json', 'theme\theme.json', 'windows\system.json', 'shell\powershell\inits.json' | ForEach-Object { , (Read-Json $_) }
$site = mise exec yq -- yq -p toml -o json (Join-Path $modules 'hosts\site.toml') | ConvertFrom-Json -AsHashtable
$tools = mise exec jq -- jq -r --arg target $target --slurpfile pins (Join-Path $modules 'packages\pins.json') -f (Join-Path $modules 'cli\tools.jq') $manifest
$muxer = @('mcp-muxer').Where({ $pins.$_ })
$owner = $site.workspace.repositories[$site.workspace.flakeRepository].owner
$docker = @($site.hosts.Values.dockerHost).Where({ $_ })[0]
$signers = $toolset.google.accounts.personal.email, $toolset.google.accounts.work.email -join ','
$hosts = $identities.PSObject.Properties.Where({ $_.Value.host })
$families = @($theme.fonts.chain.Values) + $theme.fonts.text.Values
$tokens = @{
    arch = $arch.ToLower()
    state = $state
    hostname = $Hostname
    user = $site.user.name
    fullName = $site.user.fullName
    email = $toolset.google.accounts.personal.email
    workspace = $site.workspace.directory
    domain = $site.network.domain
    tailnet = $site.network.magicDnsSuffix
    cidrs = $site.network.cidrs -join ','
    github = $site.network.githubKey
    peers = $site.hosts.Keys.Where({ $_ -ne $Hostname }) -join ' '
    knownHosts = $hosts.ForEach({ '{0},{0}.{1} {2}' -f $_.Name, $site.network.magicDnsSuffix, $_.Value.host }) -join "`r`n"
    signers = $hosts.ForEach({ '{0} namespaces="git" {1}' -f $signers, $_.Value.user }) -join "`r`n"
    documents = [Environment]::GetFolderPath('MyDocuments')
    downloads = $shell.Namespace('shell:Downloads').Self.Path
    theme = $theme.name
    themeFile = "$env:LOCALAPPDATA\Microsoft\Windows\Themes\$($theme.name)\$($theme.name).theme"
    accent = $theme.palette[$theme.roles.accent.primary].TrimStart('#')
    'docker.name' = $docker
    'docker.host' = "$docker.$($site.network.magicDnsSuffix)"
    'docker.login' = "$($site.user.name)@$docker.$($site.network.magicDnsSuffix)"
    'docker.port' = $site.network.dockerPort
    'docker.id' = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($docker)))
    'font.face' = $theme.fonts.chain.Values.name -join ', '
    'font.size' = $theme.fonts.terminal.size
    'font.cellHeight' = [string] ($theme.fonts.terminal.leading * $theme.fonts.chain.mono.natural)
}
@($theme.roles, $theme.ansi) | ForEach-Object GetEnumerator | ForEach-Object {
    $group = $_.Key
    $_.Value.GetEnumerator() | ForEach-Object {
        $color = @($_.Value.color, $_.Value).Where({ $_ })[0]
        $tokens["$group.$($_.Key)"] = @($theme.palette[$color], $color).Where({ $_ })[0]
    }
}

# --- [DEV_DRIVE] ------------------------------------------------------------------------

$volume = { Get-Volume -FileSystemLabel Dev -ErrorAction Ignore | Where-Object DriveLetter | Select-Object -First 1 }
$size = $site.hosts[$Hostname].guest.disk * 1MB
$disks = @(Get-Disk | Where-Object { $_.PartitionStyle -eq 'RAW' -and $_.Size -eq $size })
@($disks).Where({ $disks.Count -eq 1 -and -not (& $volume) }) |
    Initialize-Disk -PartitionStyle GPT -PassThru |
    New-Partition -UseMaximumSize -AssignDriveLetter |
    Format-Volume -DevDrive -NewFileSystemLabel Dev -Confirm:$false |
    Out-Null
$dev = & $volume
@($dev).Where({ $_.FileSystem -eq 'ReFS' }).ForEach({ $null = fsutil.exe devdrv trust "$($_.DriveLetter):" })
Set-MpPreference -PerformanceModeStatus Enabled
$tokens.drive = [string] @($dev.DriveLetter, $env:SystemDrive[0]).Where({ $_ })[0]

# --- [PACKAGES] -------------------------------------------------------------------------

Get-ScheduledTask -TaskName (@('google') + $muxer) -ErrorAction Ignore | Stop-ScheduledTask
Get-CimInstance Win32_Process |
    Where-Object { [IO.Path]::GetFileNameWithoutExtension($_.Name) -in @('PowerToys', 'Microsoft.CmdPal.UI') + $muxer -or $_.CommandLine -like '*\google\accounts.py*' } |
    ForEach-Object { Get-Process -Id $_.ProcessId -ErrorAction Ignore } |
    Stop-Process -Force -PassThru |
    Wait-Process

$winget = Expand-Token $system.winget
$null = Merge-Json "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\settings.json" $winget.settings
$import, $export = 'import', 'export' | ForEach-Object { Join-Path $env:TEMP "winget-$_.json" }
$null = Write-Text $import ($winget.import | ConvertTo-Json -Depth 8)
winget.exe import --import-file $import --accept-package-agreements --accept-source-agreements --disable-interactivity
& {
    $PSNativeCommandUseErrorActionPreference = $false
    $winget.x64.ForEach({
        winget.exe install --id $_ --architecture x64 @accept
        @($LASTEXITCODE).Where({ $_ -notin 0, -1978335189 }).ForEach({ throw "WinGet exited $_" })
    })
}
$null = winget.exe export --output $export --source winget --accept-source-agreements --disable-interactivity
$present = (Get-Content -Raw -LiteralPath $export | ConvertFrom-Json).Sources.Packages.PackageIdentifier
$winget.absent.Where({ $_ -in $present }).ForEach({ winget.exe uninstall --id $_ --all-versions --exact --silent --accept-source-agreements --disable-interactivity })

& {
    $PSNativeCommandUseErrorActionPreference = $false
    $client = '/CapabilityName:OpenSSH.Client~~~~0.0.1.0'
    @(Dism.exe /Online /English /Get-CapabilityInfo $client).Where({ $_ -match '^State : Installed' }).ForEach({ Dism.exe /Online /English /Quiet /NoRestart /Remove-Capability $client })
}

$rhino = $pins.'rhino-sdk-dotnet'
$held = (Get-ItemProperty "HKLM:\SOFTWARE\McNeel\Rhinoceros\$(([version] $rhino.version).Major).0\Install" -ErrorAction Ignore).Version
@($rhino.url).Where({ [version] $held -lt [version] $rhino.version }).ForEach({
    $installer = Join-Path $env:TEMP ([IO.Path]::GetFileName($_))
    curl.exe -fsSL --retry 3 -o $installer $_
    $run = Start-Process $installer -Wait -PassThru -ArgumentList '-quiet -norestart ENABLE_AUTOMATIC_UPDATES=0 SEND_STATISTICS=0'
    Remove-Item -LiteralPath $installer
    @($run.ExitCode).Where({ $_ -notin 0, 3010 }).ForEach({ throw "Rhino installer exited $_" })
})

$debloat = Expand-Release win11debloat "$state\win11debloat"
$build = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$tweaks = $system.debloat | ConvertTo-Json -Depth 8
@("$($pins.win11debloat.version) $($build.CurrentBuildNumber).$($build.UBR) $tweaks").Where({ (Get-Content -Raw -LiteralPath "$state\debloat" -ErrorAction Ignore) -cne $_ }).ForEach({
    $null = Write-Text "$debloat\config.json" $tweaks
    $script = Get-ChildItem -LiteralPath $debloat -Recurse -Filter Win11Debloat.ps1 | Select-Object -First 1
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script.FullName -Silent -Config "$debloat\config.json"
    $null = Write-Text "$state\debloat" $_
})

# --- [SECRETS] --------------------------------------------------------------------------

@($sessionFile).Where({ -not $env:OP_SERVICE_ACCOUNT_TOKEN }).ForEach({
    $env:OP_SERVICE_ACCOUNT_TOKEN = (Get-Content -LiteralPath $_ | ConvertTo-SecureString | ConvertFrom-SecureString -AsPlainText | ConvertFrom-Json).OP_SERVICE_ACCOUNT_TOKEN
})
$keys = @($identities.$Hostname).Where({ $_ }).ForEach({
    @{ Name = "$($Hostname.ToUpper())_SSH_HOST_KEY"; Path = "$env:ProgramData\ssh\ssh_host_ed25519_key"; Public = $_.host; Grant = $administrators }
    @{ Name = "$($Hostname.ToUpper())_SSH_USER_KEY"; Path = "$HOME\.ssh\id_ed25519"; Public = $_.user; Grant = "${env:USERNAME}:F" }
})
$items = @('ATUIN_PASSWORD', 'ATUIN_KEY') + $keys.ForEach({ $_.Name })
$references = @(mise exec jq -- jq -r -f (Join-Path $modules 'cli\credentials.jq') $manifest) + $items.ForEach({ "$_=op://$($toolset.vault)/$_/token" })
$null = Write-Text "$state\references.env" ($references -join "`n")
$op = @($tools).Where({ $_.StartsWith('http:op[') })[0]
$secrets = mise exec $op jq -- op run --no-masking --env-file "$state\references.env" -- jq -n env | ConvertFrom-Json -AsHashtable -DateKind String
$references.ForEach({ $_.Split('=')[0] }).ForEach({ [Environment]::SetEnvironmentVariable($_, $secrets[$_]) })
$login = mise exec jq -- jq -f (Join-Path $modules 'cli\login.jq') $manifest | ConvertFrom-Json -AsHashtable -DateKind String
$environment = $login.environment + @{ OP_SERVICE_ACCOUNT_TOKEN = $env:OP_SERVICE_ACCOUNT_TOKEN }
$environment | ConvertTo-Json -Compress | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $sessionFile
$environment.GetEnumerator().ForEach({
    [Environment]::SetEnvironmentVariable($_.Key, $_.Value)
    [pscustomobject]@{ Path = 'HKEY_CURRENT_USER\Environment'; Name = $_.Key; Data = $_.Value }
}) | Set-RegistryRow | Out-Null

# --- [MISE] -----------------------------------------------------------------------------

$pending = Join-Path $env:TEMP 'cli.toml'
[IO.File]::WriteAllText($pending, '')
mise use --yes --path $pending @tools
$null = Write-Text "$HOME\.config\mise\conf.d\cli.toml" ([IO.File]::ReadAllText($pending))
mise prune --yes --tools
mise reshim
$null = cua-driver autostart enable
$tokens.dotnet = mise where http:dotnet

# --- [REGISTRY] -------------------------------------------------------------------------

$fonts = $families | ForEach-Object {
    $pattern, $version = $_.pattern, $pins.($_.release).version
    Get-ChildItem -LiteralPath (Expand-Release $_.release "$state\fonts\$($_.release)") -Recurse -Filter *.ttf | Where-Object BaseName -Match "^(?:$pattern)$" | ForEach-Object {
        $name = "$($_.BaseName)-$version.ttf"
        $font = Join-Path $env:SystemRoot "Fonts\$name"
        @($_.FullName).Where({ -not (Test-Path -LiteralPath $font) }).ForEach({ [IO.File]::Copy($_, $font) })
        [pscustomobject]@{ Path = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'; Name = "$($_.BaseName) (TrueType)"; Data = $name }
    }
}
$values = @($system.registry) + @($system.parallels).Where({ $manufacturer -like 'Parallels*' }) | ForEach-Object { (Expand-Token $_).GetEnumerator() } | ForEach-Object {
    $path = $_.Key
    $_.Value.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Path = $path; Name = $_.Key; Data = $_.Value } }
}
$edited = @($fonts) + $values | Set-RegistryRow
$machine = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
$folders = @($bin) + $machine.GetValue('Path', '', 'DoNotExpandEnvironmentNames').Split(';') + (Resolve-Path $system.path.ForEach({ [Environment]::ExpandEnvironmentVariables($_) }) -ErrorAction Ignore).Path
$machine.SetValue('Path', (($folders | Where-Object { $_ } | Select-Object -Unique) -join ';'), 'ExpandString')

# --- [CONFIG_FILES] ---------------------------------------------------------------------

$expand = { param($Path) [Environment]::ExpandEnvironmentVariables($Path) }
$changed = @(
    $keys.ForEach({
        Write-Protected $_.Path ([Environment]::GetEnvironmentVariable($_.Name).TrimEnd() + "`n") $_.Grant
        Write-Text "$($_.Path).pub" "$($_.Public)`n"
    })
    (Expand-Token $system.files).GetEnumerator().ForEach({
        $text = @((($_.Value -join "`r`n") + "`r`n"), ($_.Value | ConvertTo-Json -Depth 16))[[int] ($_.Value -is [Collections.IDictionary])]
        Write-Text (& $expand $_.Key) $text
    })
    (Expand-Token $system.copies).GetEnumerator().ForEach({ Write-Text (& $expand $_.Key) (Expand-Token (Get-Content -Raw -LiteralPath (Join-Path $modules $_.Value))) })
    (Expand-Token $system.merge).GetEnumerator().ForEach({ Merge-Json (& $expand $_.Key) $_.Value })
)
$system.restart.GetEnumerator().Where({ (& $expand $_.Key) -in $changed }).Value | Select-Object -Unique | ForEach-Object { Restart-Service -Name $_ }
Get-ExperimentalFeature | Where-Object Enabled -EQ $false | Enable-ExperimentalFeature -Scope CurrentUser -WarningAction Ignore
$null = Write-Text "$($tokens.documents)\PowerShell\init.ps1" ($inits.ForEach({ ((& $_.program $_.args) -join "`n") -replace ($_.omit -join '|') }) -join "`n")

# --- [ACCOUNTS] -------------------------------------------------------------------------

$login.google | ConvertTo-Json -Compress -Depth 32 | uv run --no-project (Join-Path $modules 'cli\google\signin.py')
$toolset.google.accounts | ConvertTo-Json -Compress -Depth 8 | uv run --no-project (Join-Path $modules 'dev\agents.py') --root (Split-Path (Split-Path $modules))
$env:ATUIN_ENCRYPTION_KEY = $env:ATUIN_KEY
@($owner).Where({ (& { $PSNativeCommandUseErrorActionPreference = $false; atuin status 2>&1 }) -cnotcontains "Username: $_" }).ForEach({
    & { $PSNativeCommandUseErrorActionPreference = $false; atuin logout }
    atuin login --username $_
})
$tailscale = "$env:ProgramFiles\Tailscale\tailscale.exe"
@(& $tailscale status --json --peers=false | ConvertFrom-Json).Where({ $_.BackendState -ne 'Running' }).ForEach({ & $tailscale up --reset })

# --- [DESKTOP] --------------------------------------------------------------------------

$powertoys = "$env:ProgramFiles\PowerToys\PowerToys.DSC.exe"
$system.powertoys.GetEnumerator().ForEach({ $null = & $powertoys set --resource settings --module $_.Key --input (@{ settings = $_.Value } | ConvertTo-Json -Depth 16 -Compress) })
$shortcuts = @($system.shortcuts.GetEnumerator() | ForEach-Object { @{ from = $_.Key; to = $_.Value } })
$null = & $powertoys set --resource profile --module KeyboardManager --input (@{ profile = @{ shortcuts = $shortcuts } } | ConvertTo-Json -Depth 8 -Compress)
Get-ScheduledTask -TaskPath '\PowerToys\' -ErrorAction Ignore | Start-ScheduledTask

$pinned = @($shell.Namespace('shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}').Items() | ForEach-Object Path)
@($shell.Namespace('\\Mac')).Where({ $_ }).ForEach({ $_.Items() }).Where({ $_.Path -notin @($pinned) + '\\Mac\Home' }).ForEach({ $_.InvokeVerb('pintohome') })
@($tokens.themeFile).Where({ $_ -in $changed -or (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes').CurrentTheme -ne $_ }).ForEach({
    Start-Session theme "powershell.exe -NoProfile -Command `"Start-Process '$_'; Start-Sleep 5; Stop-Process -Name SystemSettings`""
})
@($edited).Where({ $_ -like '*\Explorer*' }) | Select-Object -First 1 | ForEach-Object { Stop-Process -Name explorer -Force }
@($Hostname).Where({ $_ -ne $env:COMPUTERNAME }).ForEach({ Rename-Computer -NewName $_ -Force })

# --- [USER_SERVICES] --------------------------------------------------------------------

$python = Join-Path $google 'Scripts\python.exe'
uv venv --quiet --allow-existing $google
uv pip install --quiet --upgrade --python $python $toolset.tools.google.requirements
'accounts.py', 'gateway.py' | ForEach-Object { Copy-Item -LiteralPath (Join-Path $modules "cli\google\$_") -Destination $google }
jq --arg state "$HOME\.local\state" -f (Join-Path $modules 'cli\google\settings.jq') $manifest | Set-Content -LiteralPath "$google\settings.json"
$logon = @{ Trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME" }
Start-Session google "`"$python`" `"$google\accounts.py`" `"$google\settings.json`" serve" $logon
$muxer.ForEach({ Start-Session $_ "`"$(mise which $_)`" --listen 127.0.0.1:7492" $logon })
