($target | split("-") | last) as $os
| .tools | to_entries[] | .key as $name | .value
| ($pins[0][.pin // ""] // {}) as $release
| ($release.assets[$target].url // $release.url) as $url
| (if $os == "windows" then ".exe" else "" end) as $suffix
| if $url and ($url | endswith(".jar") | not) and (.os // $os) == $os then
    (if .rename then ",rename_exe=\($name)\($suffix)"
     elif .binPath then ",strip_components=1,bin_path=\(.binPath)"
     elif $url | test("\\.(zip|7z|tar\\.[^.]+)$") then ""
     else ",bin=\($name)\($suffix)" end) as $options
    | "http:\($name)[url=\($url)\($options)]@\($release.version)"
  elif .mise and (.pin or (.os // $os) == $os) then .mise
  else empty end
