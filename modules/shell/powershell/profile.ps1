# CurrentUserAllHosts profile shared by the Mac, Linux hosts and the Windows guest, each writing its inits beside it
Set-PSReadLineOption -EditMode Emacs
Set-PSReadLineKeyHandler -Chord Tab -Function MenuComplete
Set-PSReadLineKeyHandler -Chord PageUp -Function BeginningOfHistory
Set-PSReadLineKeyHandler -Chord PageDown -Function EndOfHistory
'starship', 'atuin' | ForEach-Object { Join-Path $PSScriptRoot "$_.ps1" } | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { . $_ }
