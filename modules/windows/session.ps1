param([string] $Action, [string] $Target)

$ErrorActionPreference = 'Stop'
Get-Content -LiteralPath "$env:LOCALAPPDATA\cli.session" -ErrorAction Ignore | ForEach-Object {
    $values = [Net.NetworkCredential]::new('', (ConvertTo-SecureString $_)).Password | ConvertFrom-Json
    $user = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $values.PSObject.Properties.Where({ $user.GetValue($_.Name, $null, 'DoNotExpandEnvironmentNames') -cne [string] $_.Value }).ForEach({
            $user.SetValue($_.Name, [string] $_.Value, 'String')
        })
    } finally { $user.Dispose() }
    $values.PSObject.Properties.Where({ -not [Environment]::GetEnvironmentVariable($_.Name) }).ForEach({
        [Environment]::SetEnvironmentVariable($_.Name, $_.Value)
    })
}

switch ($Action) {
    'run' {
        Set-Location -LiteralPath $Target
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        $command, $arguments = $args
        & $command @arguments
        exit $LASTEXITCODE
    }
    'rhino' {
        $rhino = Get-ItemPropertyValue "HKLM:\SOFTWARE\McNeel\Rhinoceros\$Target.0\Install" ExePath
        $paths = @($args | ForEach-Object { Get-Item -LiteralPath $_ })
        $env:RHINO_PACKAGE_DIRS = (@($paths.Where({ $_.PSIsContainer }).FullName) + $env:RHINO_PACKAGE_DIRS) -ne $null -join ';'
        $models = $paths.Where({ -not $_.PSIsContainer }).ForEach({ '"{0}"' -f $_.FullName })
        Start-Process -FilePath $rhino -ArgumentList (@('/nosplash', '/notemplate') + $models)
    }
}
