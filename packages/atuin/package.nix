{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  pkgs,
}:
let

  # --- [PATCH_ARG] ----------------------------------------------------------------------

  arg = text: lib.escapeShellArg (lib.removeSuffix "\n" text);
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.atuin (
  finalAttrs: old: {
    version = "18.28.0";
    src = fetchFromGitHub {
      owner = "atuinsh";
      repo = "atuin";
      tag = "v${finalAttrs.version}";
      hash = "sha256-J2AeVX58Sfl0WgbAJMfhv7OL3vPsF46LpvTyKqZ6KL0=";
    };
    cargoHash = "sha256-jStFR1P+qEoUj1ibrV0f6yn1j9zptkEq57o0EORx7dU=";
    cargoBuildFeatures = lib.remove "clipboard" old.cargoBuildFeatures;
    patches = [
      ./threads-batch.patch
      ./transcript-discovery.patch
    ];
    postPatch = (old.postPatch or "") + ''
      substituteInPlace crates/atuin-daemon/src/{disk_budget,session_capture/engine/mod}.rs \
        --replace-fail '.fetch_update(' '.try_update('

      # Keep Axum's baseline for small records and fit one large record with its JSON envelope.
      substituteInPlace crates/atuin-server/src/router.rs \
        --replace-fail \
          '.route("/api/v0/record", post(handlers::v0::record::post))' \
          ${arg ''
            .route(
                "/api/v0/record",
                post(handlers::v0::record::post)
                    .layer(axum::extract::DefaultBodyLimit::max(
                        usize::try_from(settings.max_record_size.as_u64())
                            .unwrap_or(usize::MAX)
                            .saturating_add(1024 * 1024)
                            .max(2 * 1024 * 1024),
                    )),
            )
          ''}

      # Retry oversized pages in order. The server's ordinary record size check still applies.
      substituteInPlace crates/atuin-client/src/api_client.rs \
        --replace-fail \
          ${arg ''
            ${"        "}let resp = self.client.post(url).json(records).with_extension(Replay::Safe).send().await?;
                    handle_resp_error(resp).await?;

                    Ok(())
          ''} \
          ${arg ''
            ${"        "}let mut remaining = records;
                    let mut batch_size = records.len();
                    loop {
                        let (batch, rest) = remaining.split_at(batch_size.min(remaining.len()));
                        let resp = self.client.post(url.clone()).json(batch).with_extension(Replay::Safe).send().await?;
                        if resp.status() == StatusCode::PAYLOAD_TOO_LARGE && batch.len() > 1 {
                            batch_size = batch.len().div_ceil(2);
                            continue;
                        }
                        handle_resp_error(resp).await?;
                        if rest.is_empty() {
                            return Ok(());
                        }
                        remaining = rest;
                    }
          ''}

      # Restore the terminal and release the socket when the proxy receives a stop signal.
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
                    Ok(process_exit_code(status.exit_code()))
                };
                let status = tokio::select! {
                    status = finished => status,
                    _ = sighup.recv() => Ok(128 + libc::SIGHUP),
                    _ = sigterm.recv() => Ok(128 + libc::SIGTERM),
                };

                let _ = terminal::disable_raw_mode();
                drop(socket_path);
                status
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
  }
)
