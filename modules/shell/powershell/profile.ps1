# CurrentUserAllHosts profile shared by the Mac, Linux hosts and the Windows guest, each writing its init.ps1 beside it
if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $true
    $PSDefaultParameterValues['Format-Table:Wrap'] = $true
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new()
    return
}

Set-PSReadLineOption -EditMode Emacs
@{ Tab = 'MenuComplete'; PageUp = 'BeginningOfHistory'; PageDown = 'EndOfHistory' }.GetEnumerator().ForEach({ Set-PSReadLineKeyHandler -Chord $_.Key -Function $_.Value })
Get-Item -LiteralPath (Join-Path $PSScriptRoot 'init.ps1') -ErrorAction Ignore | ForEach-Object { . $_.FullName }
