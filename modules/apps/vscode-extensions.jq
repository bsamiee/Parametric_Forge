# --- [OPERATIONS] -----------------------------------------------------------------------

def pin_receipt:
  select(.metadata.source == "vsix" and .metadata.pinned == true and (.metadata.installedTimestamp | type) == "number")
  | {version, installedTimestamp: .metadata.installedTimestamp};

def version_key:
  capture("^(?<core>[0-9]+\\.[0-9]+\\.[0-9]+)(?:-(?<pre>[^+]+))?(?:\\+.*)?$")
  | [(.core / "." | map(tonumber)), (.pre == null),
     [.pre | strings / "." | .[] | first((select(test("^[0-9]+$")) | tonumber), .)]];

([limit(2; inputs)] | select(length == 1) | first | arrays) // error("Expected one VS Code extensions array")
| INDEX(.[]; .identifier.id | ascii_downcase) as $installed
| $installed[$pin.id | ascii_downcase] as $existing
| ($existing | pin_receipt // null) as $receipt
| if $captureReceipt then
    $receipt | select(.version == $pin.version)
  else
    $ARGS.named.bootstrap as $bootstrap
    | (($ARGS.named.prior | select(length <= 1)) // error("Expected at most one VS Code extension receipt") | first) as $prior
    | ($pin.path | select(
        ($bootstrap and $existing == null and $prior == null)
        or ($receipt != null and $receipt == $prior and ($pin.version | version_key) > ($receipt.version | version_key))
      ) // ""),
      ($desired | [.release, .preRelease]
       | map([select($bootstrap) | .[] | select($installed[ascii_downcase] == null) | "--install-extension", .])
       | (first | length | tostring), .[][])
  end
