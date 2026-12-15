# Prints the settings.json document the declared tables call for, and nothing when $live already holds it.
# $declared holds instances, model rules and settings; $seeded the names the last run declared; the inputs are provider caches

# --- [INSTANCES] ------------------------------------------------------------------------

# A row takes its identity's driver and config, and each variable the identity names keeps that value beside the owner's variables
def restore($identity):
  ([.environment[]?] | INDEX(.name)) as $own
  | . * $identity
  | if $identity.environment then .environment = [$own * ($identity.environment | INDEX(.name)) | .[]] end;

# --- [MODELS] ---------------------------------------------------------------------------

def digits: [scan("[0-9]+") | tonumber];

# Newest slug of each family among the slugs a rule's pattern captures
def newest($rule):
  map(. as $slug | capture($rule.pattern) | {family, $slug, version: (.version | digits)})
  | group_by(.family)
  | map({key: .[0].family, value: max_by(.version).slug})
  | from_entries;

# --- [SETTINGS] -------------------------------------------------------------------------

$declared[0] as {$instances, $models, $settings}
| ($seeded[0] // {}) as $seeded
| INDEX(inputs; .instanceId) as $caches
| $live
# A declared ID the document lacks is seeded unless the last run declared it, and one it holds takes its identity over the owner's row
| reduce ($instances | to_entries[]) as {key: $id, value: $row} (.;
    if .providerInstances[$id] then .providerInstances[$id] |= restore($row.identity)
    elif any($seeded.instances[]?; . == $id) then .
    else .providerInstances[$id] = $row.identity * $row.seed
    end)
# A declared setting is seeded the same way and is the owner's from then on
| reduce ($settings | to_entries[]) as {$key, $value} (.;
    if has($key) or any($seeded.settings[]?; . == $key) then . else .[$key] = $value end)
# An instance whose driver has a rule hides each catalog slug other than the newest of every kept family
| reduce (
    .providerModelPreferences as $preferences
    | .providerInstances // {}
    | to_entries[]
    | $models[.value.driver] as $rule
    | [$caches[.key].models[]?.slug] as $slugs
    | select($rule and $slugs != [])
    | ($preferences[.key].hiddenModels // []) as $hidden
    | {id: .key, hidden: ($hidden + ($slugs - $hidden) - [($slugs | newest($rule))[$rule.keep[]] | values])}
  ) as {$id, $hidden} (.; .providerModelPreferences[$id].hiddenModels = $hidden)
# The default selection follows its model's family to the newest slug
| reduce (
    .defaultModelSelection as {instanceId: $id, $model}
    | $models[.providerInstances[$id // ""].driver // ""] as $rule
    | select($rule and $model)
    | ([$caches[$id].models[]?.slug] | newest($rule))[$model | capture($rule.pattern).family]
    | values
  ) as $slug (.; .defaultModelSelection.model = $slug)
| select(. != $live)
