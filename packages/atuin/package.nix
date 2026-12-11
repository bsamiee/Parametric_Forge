{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  pkgs,
}:
let
  arg = text: lib.escapeShellArg (lib.removeSuffix "\n" text);
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.atuin (
  finalAttrs: old: {
    version = "18.27.0";
    src = fetchFromGitHub {
      owner = "atuinsh";
      repo = "atuin";
      tag = "v${finalAttrs.version}";
      hash = "sha256-EtPCr5eTN3iHDosE2iGyjSWT0IaanJk82mneF1Xz5VQ=";
    };
    cargoHash = "sha256-+FSbJwlqCg8X6gUO16Qs1/cn1fzx8JD/8LUlJKVqx7c=";
    cargoBuildFeatures = lib.remove "clipboard" old.cargoBuildFeatures;
    patches = [
      ./threads-batch.patch
      # Retained through Wave A; deleted atomically in Phase 04 when modules/services/atuin.nix ships 3-patch atuinShellInit
      ./zsh-init.patch
    ];
    postPatch = (old.postPatch or "") + ''
      # Scale /api/v0/record Axum body cap by page_size (100) so multi-record pages never HTTP 413;
      # replacing client-side 1 MiB chunking (sync-body-limit.patch) targets self-hosted pkgs.local.atuin servers exclusively
      substituteInPlace crates/atuin-server/src/router.rs \
        --replace-fail \
          '.route("/api/v0/record", post(handlers::v0::record::post))' \
          ${arg ''
            .route(
                "/api/v0/record",
                post(handlers::v0::record::post).layer(match settings.max_record_size.as_u64() {
                    0 => axum::extract::DefaultBodyLimit::disable(),
                    max => axum::extract::DefaultBodyLimit::max(
                        usize::try_from(max.saturating_mul(100)).unwrap_or(usize::MAX),
                    ),
                }),
            )
          ''}

      # Delete PTY proxy socket on SIGHUP/SIGTERM (required by Zsh zstat fast-path)
      substituteInPlace crates/atuin-pty-proxy/src/runtime.rs \
        --replace-fail \
          '    let mut sigchld = signal(SignalKind::child())?;' \
          ${arg ''
            ${"    "}let mut sigchld = signal(SignalKind::child())?;
                let mut sighup = signal(SignalKind::hangup())?;
                let mut sigterm = signal(SignalKind::terminate())?;
          ''} \
        --replace-fail \
          ${arg ''
            ${"    "}let status = loop {
                    if let Some(status) = child.try_wait()? {
                        break status;
                    }
                    sigchld.recv().await;
                };
                let _ = output.await;

                let _ = terminal::disable_raw_mode();
                drop(socket_path); // delete the socket
                Ok(process_exit_code(status.exit_code()))
          ''} \
          ${arg ''
            ${"    "}let finished = async {
                    let status = loop {
                        if let Some(status) = child.try_wait()? {
                            break status;
                        }
                        sigchld.recv().await;
                    };
                    let _ = output.await;
                    Ok::<_, Error>(process_exit_code(status.exit_code()))
                };
                let code = tokio::select! {
                    code = finished => code?,
                    _ = sighup.recv() => 128 + libc::SIGHUP,
                    _ = sigterm.recv() => 128 + libc::SIGTERM,
                };

                let _ = terminal::disable_raw_mode();
                drop(socket_path); // delete the socket
                Ok(code)
          ''}

      # Preserve tool call inputs while omitting bulky outputs
      substituteInPlace crates/atuin-client/src/settings/threads.rs \
        --replace-fail \
          '    pub capture_tools: bool,' \
          ${arg ''
            ${"    "}pub capture_tools: bool,
                pub capture_tool_output: bool,
          ''} \
        --replace-fail \
          '            capture_tools: true,' \
          ${arg ''
            ${"            "}capture_tools: true,
                        capture_tool_output: true,
          ''}
      substituteInPlace crates/atuin-daemon/src/lib.rs \
        --replace-fail \
          '                session_capture::ToolCapture::from_setting(settings.threads.capture_tools),' \
          '                session_capture::ToolCapture::from_setting(settings.threads.capture_tools, settings.threads.capture_tool_output),'
      substituteInPlace crates/atuin-daemon/src/session_capture/mod.rs \
        --replace-fail \
          '            tools.apply(&mut result.output, policy);' \
          '            tools.output().apply(&mut result.output, policy);'
      substituteInPlace crates/atuin-daemon/src/session_capture/tools.rs \
        --replace-fail \
          '    Names,' \
          ${arg ''
            ${"    "}Names,
                Inputs,
          ''} \
        --replace-fail \
          ${arg ''
            ${"    "}pub const fn from_setting(capture_tools: bool) -> Self {
                    if capture_tools {
                        Self::Payloads
                    } else {
                        Self::Names
                    }
                }
          ''} \
          ${arg ''
            ${"    "}pub const fn from_setting(capture_tools: bool, capture_tool_output: bool) -> Self {
                    match (capture_tools, capture_tool_output) {
                        (false, _) => Self::Names,
                        (true, false) => Self::Inputs,
                        (true, true) => Self::Payloads,
                    }
                }
                #[must_use]
                pub(super) const fn output(self) -> Self {
                    match self {
                        Self::Inputs => Self::Names,
                        Self::Names | Self::Payloads => self,
                    }
                }
          ''} \
        --replace-fail \
          '            Self::Payloads => {' \
          '            Self::Inputs | Self::Payloads => {'
    '';
    passthru.ciWeight = 26;
  }
)
