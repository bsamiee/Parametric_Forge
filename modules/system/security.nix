{ siteOptions, ... }:
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base = {

      # --- [SUDO]

      security.sudo.extraConfig = ''
        Defaults env_keep += "NIX_CONFIG"
      '';
    };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) user;
        inherit (config.local.site) network;

        # --- [ASSET_SETS]

        uafPurgeAssetSets = [
          "com.apple.modelcatalog"
          "com.apple.MobileAsset.UAF.FM.Visual"
          "com.apple.MobileAsset.UAF.FM.CodeLM"
          "com.apple.MobileAsset.UAF.FM.Overrides"
          "com.apple.MobileAsset.UAF.Photos.MagicCleanup"
          "com.apple.MobileAsset.UAF.Photos.SpatialPhotosRelive"
          "com.apple.MobileAsset.UAF.Shortcuts.Generator"
          "com.apple.if.planner"
          "com.apple.if.planner.overrides"
          "com.apple.MobileAsset.UAF.AppleEmbeddingModel"
          "com.apple.summarizationkit"
          "com.apple.parsec.sba"
          "com.apple.search.queryparser"
          "com.apple.search.queryparser.overrides"
          "com.apple.siri.understanding"
          "com.apple.siri.understanding.nl.overrides"
        ];

        # --- [MCX_PAYLOAD]

        mkForced = domain: uuid: settings: {
          PayloadType = "com.apple.ManagedClient.preferences";
          PayloadVersion = 1;
          PayloadIdentifier = "${network.reverseDns}.apple-intelligence-off.pref.${domain}";
          PayloadUUID = uuid;
          PayloadDisplayName = "Forced settings: ${domain}";
          PayloadContent.${domain}.Forced = [ { mcx_preference_settings = settings; } ];
        };

        # --- [UAF_PURGE_AI]

        # Keep the private UAF operation available for explicit asset reclamation.
        uafPurgeAi =
          let
            program = "uaf-purge-ai";
            source = pkgs.writeText "${program}.m" ''
              #import <Foundation/Foundation.h>
              #import <dlfcn.h>
              #import <objc/runtime.h>

              static NSString *const kFramework =
                  @"/System/Library/PrivateFrameworks/UnifiedAssetFramework.framework/UnifiedAssetFramework";
              static NSString *const kSubService = @"com.apple.siri.uaf.subscription.service";
              static NSString *const kUserService = @"com.apple.siri.uaf.service";

              @interface NSObject (UAFPrivate)
              + (id)defaultManager;
              + (NSXPCInterface *)defaultInterface;
              - (id)getAssetSet:(NSString *)name;
              - (oneway void)operationWithConfig:(NSDictionary *)cfg
                                      completion:(void (^)(NSError *_Nullable))completion;
              @end

              static NSError *sendReset(NSString *service, NSArray<NSString *> *sets) {
                Class ifaceCls = NSClassFromString(@"UAFXPCProxyServiceInterface");
                if (![ifaceCls respondsToSelector:@selector(defaultInterface)]) {
                  return [NSError errorWithDomain:@"uaf-purge-ai" code:1
                                         userInfo:@{NSLocalizedDescriptionKey: @"UAFXPCProxyServiceInterface unavailable"}];
                }
                NSXPCConnection *conn = [[NSXPCConnection alloc] initWithMachServiceName:service options:0];
                conn.remoteObjectInterface = [ifaceCls defaultInterface];
                [conn resume];
                SEL sel = @selector(operationWithConfig:completion:);
                Protocol *proto = conn.remoteObjectInterface.protocol;
                if (protocol_getMethodDescription(proto, sel, YES, YES).name == NULL &&
                    protocol_getMethodDescription(proto, sel, NO, YES).name == NULL) {
                  [conn invalidate];
                  return [NSError errorWithDomain:@"uaf-purge-ai" code:2
                                         userInfo:@{NSLocalizedDescriptionKey: @"operationWithConfig:completion: absent from protocol"}];
                }
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                __block NSError *result = nil;
                __block BOOL done = NO;
                void (^finish)(NSError *) = ^(NSError *err) {
                  @synchronized(conn) {
                    if (done) return;
                    done = YES;
                    result = err;
                  }
                  [conn invalidate];
                  dispatch_semaphore_signal(sem);
                };
                id proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError *err) { finish(err); }];
                [proxy operationWithConfig:@{@"Operation": @"ResetAssetSets", @"AssetSets": sets}
                                completion:^(NSError *err) { finish(err); }];
                if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 120LL * NSEC_PER_SEC)) != 0) {
                  finish([NSError errorWithDomain:@"uaf-purge-ai" code:3
                                         userInfo:@{NSLocalizedDescriptionKey: @"XPC ResetAssetSets timed out"}]);
                }
                NSError *outErr = nil;
                @synchronized(conn) {
                  outErr = result;
                }
                return outErr;
              }

              int main(int argc, const char *argv[]) {
                @autoreleasepool {
                  BOOL dryRun = NO;
                  for (int i = 1; i < argc; i++) {
                    if (strcmp(argv[i], "--dry-run") == 0) dryRun = YES;
                    else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
                      printf("usage: uaf-purge-ai [--dry-run]\n");
                      return 0;
                    } else {
                      fprintf(stderr, "uaf-purge-ai: unknown argument: %s\n", argv[i]);
                      return 2;
                    }
                  }
                  if (!dlopen(kFramework.fileSystemRepresentation, RTLD_NOW)) {
                    fprintf(stderr, "uaf-purge-ai: dlopen failed: %s\n", dlerror());
                    return 1;
                  }
                  NSArray<NSString *> *targets = @[
                    ${lib.concatMapStringsSep ",\n                " (
                      s: "@${builtins.toJSON s}"
                    ) uafPurgeAssetSets}
                  ];
                  Class cfgCls = NSClassFromString(@"UAFConfigurationManager");
                  id cfgMgr = [cfgCls respondsToSelector:@selector(defaultManager)] ? [cfgCls defaultManager] : nil;
                  NSMutableArray<NSString *> *valid = [NSMutableArray array];
                  for (NSString *name in targets) {
                    if (cfgMgr && [cfgMgr respondsToSelector:@selector(getAssetSet:)] && [cfgMgr getAssetSet:name]) {
                      [valid addObject:name];
                    }
                  }
                  if (valid.count == 0) {
                    fprintf(stderr, "uaf-purge-ai: zero known target asset sets resolved\n");
                    return 1;
                  }
                  if (dryRun) {
                    for (NSString *name in valid) printf("%s\n", name.UTF8String);
                    return 0;
                  }
                  NSError *err = sendReset(kSubService, valid);
                  if (err && [err.domain isEqualToString:NSCocoaErrorDomain] &&
                      (err.code == NSXPCConnectionInterrupted || err.code == NSXPCConnectionInvalid)) {
                    err = sendReset(kUserService, valid);
                  }
                  if (err) {
                    fprintf(stderr, "uaf-purge-ai: ResetAssetSets failed: %s\n", err.localizedDescription.UTF8String);
                    return 1;
                  }
                  printf("uaf-purge-ai: reset %lu asset sets\n", (unsigned long)valid.count);
                  return 0;
                }
              }
            '';
          in
          pkgs.runCommandCC "${program}-1.0.0" { meta.mainProgram = program; } ''
            install -d "$out/bin"
            "$CC" -fobjc-arc -O2 -framework Foundation ${source} -o "$out/bin/${program}"
          '';

      in
      {
        imports = [ siteOptions ];

        # --- [PACKAGES]

        environment.systemPackages = [ uafPurgeAi ];

        # --- [SUDO]

        # macOS's %admin rule keeps a password on sudo -v, the check xcodes runs before its sudo steps
        security.sudo.extraConfig = ''
          Defaults always_set_home
          Defaults verifypw=any
          ${user.username} ALL=(ALL) NOPASSWD: ALL
        '';
        security.pam.services.sudo_local.enable = false;

        # --- [FIREWALL]

        networking.applicationFirewall.enable = false;

        # --- [GATEKEEPER]

        system.defaults.CustomSystemPreferences."/Library/Preferences/com.apple.security".GKAutoRearm =
          false;

        # --- [CONFIG_FILES]

        environment.etc = {
          "mobileconfig/unified-log-private-data.mobileconfig".text =
            lib.generators.toPlist { escape = true; }
              {
                PayloadType = "Configuration";
                PayloadVersion = 1;
                PayloadIdentifier = "${network.reverseDns}.logging.private-data";
                PayloadUUID = "6F0D3C1E-5B7A-4E2C-9A41-3D8E2F7B9C10";
                PayloadDisplayName = "Unified log private data";
                PayloadScope = "System";
                PayloadContent = [
                  {
                    PayloadType = "com.apple.system.logging";
                    PayloadVersion = 1;
                    PayloadIdentifier = "${network.reverseDns}.logging.private-data.system";
                    PayloadUUID = "A2B4C6D8-1E3F-4A5B-8C7D-9E0F1A2B3C4D";
                    System."Enable-Private-Data" = true;
                  }
                ];
              };

          "mobileconfig/apple-intelligence-off.mobileconfig".text =
            lib.generators.toPlist { escape = true; }
              {
                PayloadType = "Configuration";
                PayloadVersion = 1;
                PayloadIdentifier = "${network.reverseDns}.apple-intelligence-off";
                PayloadUUID = "8A4F2C10-9B3E-4D7A-8E51-2C6F9A0B3D11";
                PayloadDisplayName = "Disable Apple Intelligence, Siri & Time Machine";
                PayloadScope = "System";
                PayloadContent = [
                  # Best-effort on unmanaged Macs; Forced MCX below + Layers 2-4 carry primary enforcement
                  {
                    PayloadType = "com.apple.applicationaccess";
                    PayloadVersion = 1;
                    PayloadIdentifier = "${network.reverseDns}.apple-intelligence-off.restrictions";
                    PayloadUUID = "9B5E3D21-0C4F-4E8B-9F62-3D7A0B1C4E22";
                    PayloadDisplayName = "Apple Intelligence & Siri Restrictions";
                    allowAssistant = false;
                    allowWritingTools = false;
                    allowGenmoji = false;
                    allowImagePlayground = false;
                    allowExternalIntelligenceIntegrations = false;
                    allowExternalIntelligenceIntegrationsSignIn = false;
                    allowMailSummary = false;
                    allowMailSmartReplies = false;
                    allowSafariSummary = false;
                    allowNotesTranscriptionSummary = false;
                    allowNotesTranscription = false;
                    allowAppleIntelligenceReport = false;
                    allowSiriServerLogging = false;
                    allowSpotlightInternetResults = false;
                    allowDiagnosticSubmission = false;
                    allowApplePersonalizedAdvertising = false;
                  }
                  (mkForced "com.apple.TimeMachine" "35F8D7CB-A6E9-5825-390C-93E83F6B6C2A" {
                    AutoBackup = false;
                    DoNotOfferNewDisksForBackup = true;
                  })
                  (mkForced "com.apple.assistant.support" "BD705F43-2E61-40AD-B184-5F9C2D3E6044" {
                    "Assistant Enabled" = false;
                    "Siri Data Sharing Opt-In Status" = 2;
                    "Search Queries Data Sharing Status" = 2;
                  })
                  (mkForced "com.apple.Siri" "CE816054-3F72-41BE-C295-60AD3E4F7155" {
                    StatusMenuVisible = false;
                    VoiceTriggerUserEnabled = false;
                  })
                  (mkForced "group.com.apple.mail" "DF927165-4083-42CF-D3A6-71BE4F508266" {
                    DisableAutomaticMessageSummarization = true;
                    PersonalizedSmartReplies = false;
                  })
                  (mkForced "group.com.apple.usernoted" "E0A38276-5194-43D0-E4B7-82CF50619377" {
                    summarize_previews = false;
                  })
                  (mkForced "com.apple.MobileSMS" "F1B49387-62A5-44E1-F5C8-93D06172A488" {
                    messageSummarizationEnabled = false;
                  })
                  (mkForced "com.apple.spatialphotosrelive" "02C5A498-73B6-45F2-06D9-A4E17283B599" {
                    LocallyDisabled = true;
                  })
                  (mkForced ".GlobalPreferences" "24E7C6BA-95D8-4714-28FB-C60394A5D7BB" {
                    NSAutomaticInlinePredictionEnabled = false;
                  })
                ];
              };
        };

        # --- [DEVELOPER_TOOLS]

        system.activationScripts.postActivation.text = ''
          [[ ''${ /usr/sbin/DevToolsSecurity -status 2>/dev/null; } == *enabled* ]] || /usr/sbin/DevToolsSecurity -enable >/dev/null
        '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base =
      { lib, ... }:
      {

        # --- [FIREWALL]

        networking.nftables.enable = lib.mkDefault true;

        # --- [SUDO]

        security = {
          sudo.wheelNeedsPassword = false;
          sudo-rs.extraConfig = ''
            Defaults env_keep += "NIX_CONFIG"
          '';
        };
      };
  };
}
