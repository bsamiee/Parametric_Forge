param([string] $Action, [string] $Target)

$ErrorActionPreference = 'Stop'
switch ($Action) {
    'run' {
        Set-Location -LiteralPath $Target
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') + ";$env:ProgramFiles\Git\usr\bin"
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
