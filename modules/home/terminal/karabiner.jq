# --- [MERGE] ----------------------------------------------------------------------------

$live[0] as $l
| (.profiles | map(.name)) as $names
| $l * .
| .profiles = (.profiles | map(
    . as $p
    | (first($l.profiles[]? | select(.name == $p.name)) // {}) as $m
    | $m * $p
    | if $m | has("selected") then .selected = $m.selected end
  ))
  + [$l.profiles[]? | select(.name as $n | $names | index($n) | not)]
