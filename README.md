# WatchDock

A watch app for an Apple Watch Series 5 (watchOS 10) that controls the ventilation (`fan.vallox`) through Home Assistant. Turning the Digital Crown sets the fan speed. The buttons select the Home, Away and Boost profiles.

A new speed is stored in the active profile, so it stays until it is changed again. The crown stops at 10 % and never switches the ventilation off.

## Install

1. Copy `Secrets.example.xcconfig` to `Secrets.xcconfig` and enter the address, a long-lived access token and your Apple team ID. The file is git-ignored, but the token ends up inside the installed app.
2. Open `WatchDock.xcodeproj`, choose the watch as destination and run. The watch must be paired with an iPhone that this Mac knows, with Developer Mode on.

With a free Apple account the app has to be installed again every 7 days.

## Check

`./check/run` tests the logic on the Mac against a fake Home Assistant.

## Project

Part of the OctoSprout project `OS-P-KSM3S` (LEGO WatchDock).
