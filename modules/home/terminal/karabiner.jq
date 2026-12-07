# --- [OPERATIONS] -----------------------------------------------------------------------

$saved[0] as $saved
| $saved * .
| .profiles |= (
    map(.name) as $names
    | map(.name as $name | (first($saved.profiles[]? | select(.name == $name)) // {}) * del(.selected))
    + [$saved.profiles[]? | select(IN(.name; $names[]) | not)]
  )
