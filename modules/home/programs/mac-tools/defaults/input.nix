_: let
  trackpad = {
    ActuationStrength = 0;
    ActuateDetents = false;
    ForceSuppressed = true;
  };
  magicmouse.MouseButtonMode = "TwoButton";
in {
  targets.darwin.defaults = {
    # --- [TRACKPAD_CONFIGURATION]
    "com.apple.AppleMultitouchTrackpad" = trackpad;
    "com.apple.driver.AppleBluetoothMultitouch.trackpad" =
      trackpad
      // {
        FirstClickThreshold = 1;
        SecondClickThreshold = 1;
        TrackpadThreeFingerTapGesture = 0;
      };
    # --- [MAGIC_MOUSE_SETTINGS]
    "com.apple.AppleMultitouchMouse" = magicmouse;
    "com.apple.driver.AppleBluetoothMultitouch.mouse" = magicmouse;
    # --- [FN_KEY]
    "com.apple.HIToolbox".AppleFnUsageType = 1;
    # --- [GLOBAL_INPUT_BEHAVIOR]
    NSGlobalDomain = {
      InitialKeyRepeat = 15;
      KeyRepeat = 2;
      ApplePressAndHoldEnabled = false;
      AppleKeyboardUIMode = 2;
      "com.apple.keyboard.fnState" = false;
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
