($target | split("-") | last) as $os
| .tools | to_entries[] | .key as $name | .value
| select((.os // $os) == $os)
| select(($ARGS.named.profile // "") as $profile | $profile == "" or .[$profile])
| ($pins[0][.pin // ""] // {}) as $release
| (if $os == "windows" then ".exe" else "" end) as $suffix
| (.mise | objects[$os])
  // (($release.assets[$target].url // $release.url // empty) as $url
    | select($url | endswith(".jar") | not)
    | (if .rename then ",rename_exe=\($name)\($suffix)"
       elif .binPath then ",strip_components=1,bin_path=\(.binPath)"
       elif $url | test("\\.(zip|7z|tar\\.[^.]+)$") then ""
       else ",bin=\($name)\($suffix)" end) as $options
    | "http:\($name)[url=\($url)\($options)]@\($release.version)")
  // (.mise | strings)
