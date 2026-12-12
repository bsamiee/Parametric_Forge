{
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
  withQemu ? false,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.lima.override (
    lib.optionalAttrs (stdenv.hostPlatform.isDarwin && !withQemu) {
      qemu = pkgs.emptyDirectory;
    }
  ))
  (
    _: old: {
      postPatch = (old.postPatch or "") + ''
              substituteInPlace pkg/networks/usernet/gvproxy.go \
                --replace-fail \
                  '			files, err := fd.Get(conn.(*net.UnixConn), 1, []string{"client"})
        			if err != nil {
        				logrus.Error("Failed to get FD via socket", err)
        			}

        			if len(files) != 1 {
        				logrus.Error("Invalid number of fd in response", err)
        			}
        			fileConn, err := net.FileConn(files[0])
        			if err != nil {
        				logrus.Error("Error in FD Socket", err)
        			}
        			files[0].Close()' \
                  '			files, err := fd.Get(conn.(*net.UnixConn), 1, []string{"client"})
        			conn.Close()
        			if err != nil {
        				logrus.Error("Failed to get FD via socket", err)
        				for _, f := range files {
        					f.Close()
        				}
        				continue
        			}

        			if len(files) != 1 {
        				logrus.Error("Invalid number of fd in response", err)
        				for _, f := range files {
        					f.Close()
        				}
        				continue
        			}
        			fileConn, err := net.FileConn(files[0])
        			files[0].Close()
        			if err != nil {
        				logrus.Error("Error in FD Socket", err)
        				continue
        			}'
      '';
      passthru.tripwire = {
        stillNeeded = lib.versionOlder pkgs.lima.version "2.3.1";
        reason = "drop gvproxy.go postPatch once upstream lima ships the fix";
      };
      meta = old.meta // {
        platforms = lib.platforms.darwin;
      };
    }
  )
