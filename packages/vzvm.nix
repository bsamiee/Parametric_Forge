{
  lib,
  mkPackageOverride,
  pkgs,
}:
let
  # --- [BOUND_ENDPOINT] ----------------------------------------------------------------

  boundEndpoint = ''
    if port == 0 {
          var size = socklen_t(MemoryLayout<sockaddr_in>.size)
          let status = withUnsafeMutablePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
              getsockname(fd, sa, &size)
            }
          }
          guard status == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            throw VZVMError.runtime("getsockname(): \(reason)")
          }
        }

        listenFD = fd'';
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.vzvm (
  _: old: {
    postPatch = (old.postPatch or "") + ''
        substituteInPlace Sources/vzvm/Config.swift \
          --replace-fail '    var tag: String' '    var readOnly: Bool = false
      var tag: String' \
          --replace-fail 'case tag, path }' 'case tag, path, readOnly }' \
          --replace-fail '      tag = try container.decode' '      readOnly = try container.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        tag = try container.decode'

        substituteInPlace Sources/vzvm/VirtualMachineBuilder.swift \
          --replace-fail \
            'VZSharedDirectory(url: URL(fileURLWithPath: share.path), readOnly: false)' \
            'VZSharedDirectory(url: URL(fileURLWithPath: share.path), readOnly: share.readOnly)'

        substituteInPlace Sources/vzvm/VsockProxy.swift \
          --replace-fail ']), port > 0 else {' ']) else {' \
          --replace-fail 'listenFD = fd' ${lib.escapeShellArg boundEndpoint} \
          --replace-fail 'forwarding \(forward.listen)' 'forwarding \(host):\(UInt16(bigEndian: addr.sin_port))'

        substituteInPlace Tests/VsockProxyTests.swift \
          --replace-fail '"127.0.0.1:0", ' "" \
          --replace-fail 'for invalid in [' \
            'XCTAssertTrue(try VsockProxy.parse(listen: "127.0.0.1:0") == ("127.0.0.1", 0))
      for invalid in ['
    '';
    passthru.tripwire = {
      stillNeeded = lib.versionOlder pkgs.vzvm.version "1.1.1";
      reason = "check vzvm support for read-only shares and OS-assigned listening ports";
    };
  }
)
