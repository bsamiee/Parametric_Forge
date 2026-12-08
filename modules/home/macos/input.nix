{
  flake.modules.homeManager.darwin =
    let

      # --- [MULTITOUCH] -----------------------------------------------------------------

      trackpad = {
        ActuationStrength = 0;
        ActuateDetents = false;
        ForceSuppressed = true;
      };
      magicmouse.MouseButtonMode = "TwoButton";
    in
    {
      targets.darwin.defaults = {

        # --- [TRACKPAD_AND_MOUSE] -------------------------------------------------------

        "com.apple.AppleMultitouchTrackpad" = trackpad;
        "com.apple.driver.AppleBluetoothMultitouch.trackpad" = trackpad // {
          TrackpadThreeFingerTapGesture = 0;
        };
        "com.apple.AppleMultitouchMouse" = magicmouse;
        "com.apple.driver.AppleBluetoothMultitouch.mouse" = magicmouse;

        # --- [KEYBOARD] -----------------------------------------------------------------

        "com.apple.HIToolbox".AppleFnUsageType = 1;

        # --- [GLOBAL_DOMAIN] ------------------------------------------------------------

        NSGlobalDomain = {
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
    };
}
