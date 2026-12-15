# Emit changed settings from the declaration, seed ledger and provider caches.

# --- [INSTANCES] ------------------------------------------------------------------------

def restore($row):
  $row.identity as $identity
  | del(($row.retired | objects | keys[]) as $key | .config[$key] | select(. == $row.retired[$key]))
  | INDEX(.environment[]?; .name) as $own
  | . * $identity
  | (select($identity.environment).environment) = [$own + INDEX($identity.environment[]?; .name) | .[]];

# --- [MODELS] ---------------------------------------------------------------------------

def model_policy($exact; $family; $slugs; $current):
  first(
    ($exact | strings | {visible: [.], selected: (select(IN($slugs[])) // null)}),
    ($family | objects | . as {$pattern, $keep}
      | [$slugs[] as $slug | $slug | capture($pattern) | {family, $slug, version: [.version | scan("[0-9]+") | tonumber]}]
      | INDEX(group_by(.family)[] | max_by(.version); .family)
      | map_values(.slug) as $newest
      | {visible: [$newest[$keep[]] | strings], selected: (($current | strings | capture($pattern).family | $newest[.]) // null)})
  );

# --- [SETTINGS] -------------------------------------------------------------------------

$declared[0] as {$instances, $models, $settings}
| ($seeded[0] // {}) as $seeded
| input as $live
| INDEX(inputs | objects | select(.instanceId | strings); .instanceId) as $caches
| $live
# A declared ID the document lacks is seeded unless the last run declared it, and one it holds takes its identity over the owner's row
| reduce ($instances | to_entries[]) as {key: $id, value: $row} (.;
    if .providerInstances[$id] then .providerInstances[$id] |= restore($row)
    elif any($seeded.instances[]?; . == $id) then .
    else .providerInstances[$id] = $row.identity * $row.seed
    end)
# A declared setting is seeded the same way and is the owner's from then on
| reduce ($settings | to_entries[]) as {$key, $value} (.;
    if has($key) or any($seeded.settings[]?; . == $key) then . else .[$key] = $value end)
# T3 correlates a cache by instance ID and driver. Move a default only to an available model in that instance.
| reduce (
    .defaultModelSelection as $selection
    | .providerInstances // {}
    | to_entries[]
    | .key as $id
    | $caches[$id] as $cache
    | select($cache.driver == .value.driver and $cache.enabled and .value.enabled != false and .value.config.enabled? != false)
    | [$cache.models[]?.slug | strings] as $slugs
    | select($slugs != [])
    | model_policy($models.exact[$id]; $models.families[.value.driver]; $slugs; $selection.model)
    | {$id, $slugs, visible, selected: (select($selection.instanceId == $id and $selection.model).selected // null)}
  ) as {$id, $slugs, $visible, $selected} (.;
    .providerModelPreferences[$id].hiddenModels |= ((. // []) as $hidden | $hidden + ($slugs - $hidden) - $visible)
    | (select($selected).defaultModelSelection.model) = $selected)
| select(. != $live)
