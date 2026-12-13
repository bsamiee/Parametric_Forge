{
  checker-qual,
  dataflow-errorprone,
  dataflow-nullaway,
  error-prone,
  jspecify,
  lib,
  nullaway,
  pkgs,
}:
let

  # --- [JARS] ---------------------------------------------------------------------------

  jars = [
    checker-qual
    dataflow-errorprone
    dataflow-nullaway
    error-prone
    jspecify
    nullaway
  ];
in

# --- [PACKAGE] --------------------------------------------------------------------------

pkgs.symlinkJoin {
  name = "javac-plugins";
  paths = jars;
  passthru.classpath = lib.concatMapStringsSep ":" (p: "${p}/share/java/${p.pname}.jar") jars;
  meta = {
    description = "Combined javac analyzer plugin JARs (Error Prone, NullAway, Checker, JSpecify)";
    platforms = lib.platforms.unix;
    hydraPlatforms = [ ];
  };
}
