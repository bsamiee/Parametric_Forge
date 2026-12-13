{
  mkPackageOverride,
  pkgs,
  swiftForBuild,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# vzvm 1.1.0 opens every share read-write, so a top-level tag list selects VZSharedDirectory(readOnly:) beside the runner's share records
mkPackageOverride (pkgs.vzvm.override { swift = swiftForBuild; }) (
  _: old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace Sources/vzvm/Config.swift \
        --replace-fail '  var shares: [Share] = []' '  var shares: [Share] = []
        var readOnlyShares: [String] = []' \
        --replace-fail 'case disks, shares,' 'case disks, shares, readOnlyShares,' \
        --replace-fail '    shares = try container.decodeIfPresent([Share].self, forKey: .shares) ?? []' \
          '    shares = try container.decodeIfPresent([Share].self, forKey: .shares) ?? []
          readOnlyShares = try container.decodeIfPresent([String].self, forKey: .readOnlyShares) ?? []'
      substituteInPlace Sources/vzvm/VirtualMachineBuilder.swift \
        --replace-fail 'share.path), readOnly: false)' 'share.path), readOnly: config.readOnlyShares.contains(share.tag))'
    '';
  }
)
