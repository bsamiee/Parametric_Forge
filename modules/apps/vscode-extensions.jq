# --- [OPERATIONS] -----------------------------------------------------------------------

INDEX((input | arrays // error("Expected a VS Code extensions array"))[]; .identifier.id | ascii_downcase) as $installed
| [
    [
      ($desired.release[] | select($installed[ascii_downcase] == null)),
      ($desired.vsix | to_entries[] | select($installed[.key | ascii_downcase].version != .value.version) | .value.path)
    ],
    [$desired.preRelease[] | select($installed[ascii_downcase].metadata.preRelease != true)]
  ]
| map(map("--install-extension", .))
# Prefix the two argument lists with the length of the first.
| (first | length | tostring), .[][]
