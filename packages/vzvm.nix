{
  lib,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.vzvm (
  _: old: {
    postPatch = (old.postPatch or "") + ''
          substituteInPlace Sources/vzvm/Config.swift \
            --replace-fail \
              '  struct Share: Decodable {
        var tag: String
        var path: String

        enum CodingKeys: String, CodingKey, CaseIterable { case tag, path }

        init(from decoder: Decoder) throws {
          let container = try decoder.container(keyedBy: CodingKeys.self)
          try decoder.rejectUnknownKeys(CodingKeys.self)
          tag = try container.decode(String.self, forKey: .tag)
          path = try container.decode(String.self, forKey: .path)
        }
      }' \
              '  struct Share: Decodable {
        var tag: String
        var path: String
        var readOnly: Bool = false

        enum CodingKeys: String, CodingKey, CaseIterable { case tag, path, readOnly }

        init(from decoder: Decoder) throws {
          let container = try decoder.container(keyedBy: CodingKeys.self)
          try decoder.rejectUnknownKeys(CodingKeys.self)
          tag = try container.decode(String.self, forKey: .tag)
          path = try container.decode(String.self, forKey: .path)
          readOnly = try container.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        }
      }'

          substituteInPlace Sources/vzvm/VirtualMachineBuilder.swift \
            --replace-fail \
              'VZSharedDirectory(url: URL(fileURLWithPath: share.path), readOnly: false)' \
              'VZSharedDirectory(url: URL(fileURLWithPath: share.path), readOnly: share.readOnly)'
    '';
    passthru.tripwire = {
      stillNeeded = lib.versionOlder pkgs.vzvm.version "1.1.1";
      reason = "check vzvm readOnly share support upstream";
    };
  }
)
