{
  fetchFromGitHub,
  fetchpatch2,
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.zellij-unwrapped.override {
    withTerminal = false;
  })
  (
    finalAttrs: old:
    {
      version = "0.46.1";
      src = fetchFromGitHub {
        owner = "zellij-org";
        repo = "zellij";
        tag = "v${finalAttrs.version}";
        hash = "sha256-sLH3ox4DY6JkrQAaI8IxnA7or1458gF4nEKBuPuQPI8=";
      };
      cargoHash = "sha256-qkXg4Vt+x3r1zka5htPtlO28B6bh+oiKGsinCdBASFA=";
      # Darwin libz-sys's bundled zlib fails against the SDK's stdio.h, so -lz links a static zlib in place of curl's propagated dylib
      buildInputs =
        lib.subtractLists (lib.optional stdenv.hostPlatform.isDarwin pkgs.curl) old.buildInputs
        ++ [ pkgs.aws-lc ]
        ++ lib.optional stdenv.hostPlatform.isDarwin (pkgs.zlib.override { shared = false; });
      patches = lib.optionals (finalAttrs.version == "0.46.1") (
        map
          (
            patch:
            fetchpatch2 {
              name = "${patch.name}.patch";
              url = "https://github.com/zellij-org/zellij/commit/${patch.rev}.patch?full_index=1";
              excludes = [ "CHANGELOG.md" ];
              inherit (patch) hash;
            }
          )
          [
            {
              name = "render-after-floating-pane-pin";
              rev = "2d26ee5c630eec3f958493da466c2122d8f75584";
              hash = "sha256-jI+z9TmMwZbPTbjkKFrUd+b1xjKkeiL1TKwh+OX7R/A=";
            }
            {
              name = "retry-render-on-stalled-synchronized-update";
              rev = "c340372545d0533fee95b49e181ba75cec086565";
              hash = "sha256-MwWQ4OypXlZGAynXXtj2VDKk2V3Y/TuWrPincFJWpl0=";
            }
            {
              name = "break-pane-at-requested-position";
              rev = "bc4a09876518590663317c0d76bf0eb92440bd9a";
              hash = "sha256-5jmuTpodDeTp51fOvsaSIlNT9GmGLUp0ymgp0CD6iWc=";
            }
            {
              name = "serialize-new-tab-cwd";
              rev = "b161064bb7f824c31ce5c6480b297b8b800c326c";
              hash = "sha256-cWX/fBlimfYs1HX0p17anRDTdewWlDyQIIiB09UYRPc=";
            }
            {
              name = "keep-stacked-bars-in-viewport";
              rev = "2b5d697e8bd6976711b2e79767b8fcc99c70f89d";
              hash = "sha256-pmus2tUSdlfDSUElmWleKvpRDu1Cw+Opss7h2JU7ijc=";
            }
            {
              name = "ignore-xtsave-xtrestore";
              rev = "fd815c493dfb8bc480aa49fddbca99618bfe9d54";
              hash = "sha256-qCi5dop3QgFCpYZdFkkPu5hCQmZ/3jeN3Gu+QgHccIo=";
            }
          ]
      );
      postPatch = (old.postPatch or "") + ''
                # 1. Idle (1s) + hard (2s) synchronized-update cap
                substituteInPlace zellij-server/src/panes/grid.rs \
                  --replace-fail \
                    '    render_lock_opened_at: Option<std::time::Instant>,' \
                    '    render_lock_opened_at: Option<std::time::Instant>,
            render_lock_fed_at: Option<std::time::Instant>,' \
                  --replace-fail \
                    'const SYNCHRONIZED_UPDATE_CAP: std::time::Duration = std::time::Duration::from_millis(150);' \
                    'const SYNCHRONIZED_UPDATE_IDLE_CAP: std::time::Duration = std::time::Duration::from_secs(1);
        const SYNCHRONIZED_UPDATE_CAP: std::time::Duration = std::time::Duration::from_secs(2);' \
                  --replace-fail \
                    '            render_lock_opened_at: None,' \
                    '            render_lock_opened_at: None,
                    render_lock_fed_at: None,' \
                  --replace-fail \
                    '    pub fn lock_renders(&mut self) {
                self.lock_renders = true;
                self.render_lock_opened_at = Some(std::time::Instant::now());
            }
            pub fn unlock_renders(&mut self) {
                self.lock_renders = false;
                self.render_lock_opened_at = None;
            }
            pub(crate) fn synchronized_render_deadline(&self) -> Option<std::time::Instant> {
                self.render_lock_opened_at
                    .map(|opened_at| opened_at + SYNCHRONIZED_UPDATE_CAP)
            }' \
                    '    pub fn lock_renders(&mut self) {
                let now = std::time::Instant::now();
                self.lock_renders = true;
                self.render_lock_opened_at.get_or_insert(now);
                self.render_lock_fed_at = Some(now);
            }
            pub fn unlock_renders(&mut self) {
                self.lock_renders = false;
                self.render_lock_opened_at = None;
                self.render_lock_fed_at = None;
            }
            pub fn received_pty_bytes(&mut self) {
                if self.lock_renders {
                    self.render_lock_fed_at = Some(std::time::Instant::now());
                }
            }
            pub(crate) fn synchronized_render_deadline(&self) -> Option<std::time::Instant> {
                self.render_lock_opened_at
                    .zip(self.render_lock_fed_at)
                    .map(|(opened_at, fed_at)| {
                        (opened_at + SYNCHRONIZED_UPDATE_CAP).min(fed_at + SYNCHRONIZED_UPDATE_IDLE_CAP)
                    })
            }'
                substituteInPlace zellij-server/src/panes/terminal_pane.rs \
                  --replace-fail \
                    '    fn handle_pty_bytes(&mut self, bytes: VteBytes) {
                self.set_should_render(true);' \
                    '    fn handle_pty_bytes(&mut self, bytes: VteBytes) {
                self.set_should_render(true);
                self.grid.received_pty_bytes();'

                # 2. Skip viewport scrollback serialization for non-disk layout dumps
                substituteInPlace zellij-server/src/screen.rs \
                  --replace-fail \
                    'self.get_layout_metadata(Some(self.default_shell.clone()), None);' \
                    'self.get_layout_metadata(Some(self.default_shell.clone()), None, true);' \
                  --replace-fail \
                    '        default_shell: Option<PathBuf>,
                tab_index: Option<usize>,
            ) -> SessionLayoutMetadata {' \
                    '        default_shell: Option<PathBuf>,
                tab_index: Option<usize>,
                pane_contents: bool,
            ) -> SessionLayoutMetadata {' \
                  --replace-fail \
                    'if self.serialize_pane_viewport {' \
                    'if pane_contents && self.serialize_pane_viewport {' \
                  --replace-fail \
                    'screen.get_layout_metadata(default_shell, None);' \
                    'screen.get_layout_metadata(default_shell, None, false);' \
                  --replace-fail \
                    'screen.get_layout_metadata(Some(screen.default_shell.clone()), tab_index);' \
                    'screen.get_layout_metadata(Some(screen.default_shell.clone()), tab_index, false);' \
                  --replace-fail \
                    'screen.get_layout_metadata(Some(screen.default_shell.clone()), None);' \
                    'screen.get_layout_metadata(Some(screen.default_shell.clone()), None, false);' \
                  --replace-fail \
                    'let session_layout_metadata = if screen.session_serialization {
                            screen.get_layout_metadata(Some(screen.default_shell.clone()), None)' \
                    'let session_layout_metadata = if screen.session_serialization {
                            screen.get_layout_metadata(Some(screen.default_shell.clone()), None, true)'

                # 3. Lazy CLI config loading (ending in `) {` preserves prompt_in_session's `) -> ! {`)
                substituteInPlace src/commands.rs \
                  --replace-fail \
                    '    requested_session_name: Option<String>,
            config: Option<Config>,
        ) {' \
                    '    requested_session_name: Option<String>,
            config: impl FnOnce() -> Option<Config>,
        ) {' \
                  --replace-fail \
                    '    _config: Option<Config>,' \
                    '    _config: impl FnOnce() -> Option<Config>,' \
                  --replace-fail \
                    '    session_name: &str,
            config: Option<Config>,
        ) {' \
                    '    session_name: &str,
            config: impl FnOnce() -> Option<Config>,
        ) {' \
                  --replace-fail \
                    'match Action::actions_from_cli(cli_action, Box::new(get_current_dir), config) {' \
                    'match Action::actions_from_cli_lazy(cli_action, Box::new(get_current_dir), config) {'
                substituteInPlace src/lib.rs \
                  --replace-fail \
                    '    {
                let config = Config::try_from(&opts).ok();' \
                    '    {
                let config = { let opts = opts.clone(); move || Config::try_from(&opts).ok() };' \
                  --replace-fail \
                    'commands::prompt_in_session(prompt_cli, opts.session, config);' \
                    'commands::prompt_in_session(prompt_cli, opts.session, config());' \
                  --replace-fail \
                    '        {
                    let config = Config::try_from(&opts).ok();' \
                    '        {
                    let config = || Config::try_from(&opts).ok();'
                substituteInPlace zellij-utils/src/input/actions.rs \
                  --replace-fail \
                    '        cli_action: CliAction,
                get_current_dir: Box<dyn Fn() -> PathBuf>,
                config: Option<Config>,
            ) -> Result<Vec<Action>, String> {' \
                    '        cli_action: CliAction,
                get_current_dir: Box<dyn Fn() -> PathBuf>,
                config: Option<Config>,
            ) -> Result<Vec<Action>, String> {
                Self::actions_from_cli_lazy(cli_action, get_current_dir, || config)
            }
            pub fn actions_from_cli_lazy(
                cli_action: CliAction,
                get_current_dir: Box<dyn Fn() -> PathBuf>,
                config: impl FnOnce() -> Option<Config>,
            ) -> Result<Vec<Action>, String> {' \
                  --replace-fail \
                    '.or_else(|| config.and_then(|c| c.options.layout_dir))' \
                    '.or_else(|| config().and_then(|c| c.options.layout_dir))' \
                  --replace-fail \
                    '.or_else(|| config.and_then(|c| c.options.layout_dir.clone()))' \
                    '.or_else(|| config().and_then(|c| c.options.layout_dir.clone()))'
      '';
      passthru.ciWeight = 21;
    }
    // lib.optionalAttrs stdenv.hostPlatform.isDarwin {
      dontCargoUseSystemLibs = true;
      cargoBuildFeatures = old.cargoBuildFeatures ++ [ "isahc/static-curl" ];
      env = old.env // {
        AWS_LC_SYS_USE_SYSTEM = 1;
        NIX_LDFLAGS = "-dead_strip_dylibs";
      };
    }
  )
