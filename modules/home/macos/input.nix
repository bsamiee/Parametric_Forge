{
  flake.modules.homeManager.darwin =
    let

      # --- [MULTITOUCH] -----------------------------------------------------------------

      trackpad = {
        ActuationStrength = 0;
        ActuateDetents = false;
        ForceSuppressed = true;
        TrackpadThreeFingerTapGesture = 0;
      };
      magicmouse.MouseButtonMode = "TwoButton";
    in
    {
      # --- [TRACKPAD_AND_MOUSE] ---------------------------------------------------------

      targets.darwin.defaults."com.apple.AppleMultitouchTrackpad" = trackpad;
      targets.darwin.defaults."com.apple.driver.AppleBluetoothMultitouch.trackpad" = trackpad;
      targets.darwin.defaults."com.apple.AppleMultitouchMouse" = magicmouse;
      targets.darwin.defaults."com.apple.driver.AppleBluetoothMultitouch.mouse" = magicmouse;

      # --- [KEYBOARD] -------------------------------------------------------------------

      targets.darwin.defaults."com.apple.HIToolbox".AppleFnUsageType = 1;

      # --- [GLOBAL_DOMAIN] --------------------------------------------------------------

      targets.darwin.defaults.NSGlobalDomain = {
        InitialKeyRepeat = 15;
        KeyRepeat = 2;
        ApplePressAndHoldEnabled = false;
        AppleKeyboardUIMode = 2;
        NSAutomaticCapitalizationEnabled = false;
        NSAutomaticSpellingCorrectionEnabled = false;
        NSAutomaticPeriodSubstitutionEnabled = false;
        NSAutomaticQuoteSubstitutionEnabled = false;
        NSAutomaticDashSubstitutionEnabled = false;
        NSAutomaticInlinePredictionEnabled = false;
        "com.apple.trackpad.forceClick" = false;
        AppleEnableMouseSwipeNavigateWithScrolls = false;
        AppleEnableSwipeNavigateWithScrolls = false;
        "com.apple.mouse.linear" = true;
      };
    };
}
