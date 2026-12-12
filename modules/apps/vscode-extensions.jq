# --- [OPERATIONS] -----------------------------------------------------------------------

def pin_receipt:
  select(.metadata.source == "vsix" and .metadata.pinned == true and (.metadata.installedTimestamp | type) == "number")
  | {version, installedTimestamp: .metadata.installedTimestamp};

def version_key:
  capture("^(?<core>[0-9]+\\.[0-9]+\\.[0-9]+)(?:-(?<pre>[^+]+))?(?:\\+.*)?$")
  | [(.core | split(".") | map(tonumber)), (.pre == null), (.pre // "" | split(".") | map(tonumber? // .))];

INDEX((input | arrays // error("Expected a VS Code extensions array"))[]; .identifier.id | ascii_downcase) as $installed
| $installed[$pin.id] as $existing
| ($existing | pin_receipt // null) as $receipt
| if $captureReceipt then
    $receipt | select(.version == $pin.version)
  else
    $ARGS.named.bootstrap as $bootstrap
    | $ARGS.named.prior[0] as $prior
    | ($pin.path | select(
        ($bootstrap and $existing == null and $prior == null)
        or ($receipt != null and $receipt == $prior and ($pin.version | version_key) > ($receipt.version | version_key))
      ) // ""),
      ($desired | [.release, .preRelease]
       | map(map(select($bootstrap and $installed[ascii_downcase] == null) | "--install-extension", .))
       | (first | length | tostring), .[][])
  end
