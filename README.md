# WatchDock

A watch app for an Apple Watch Series 5 (watchOS 10) that controls a home through Home Assistant with the Digital Crown. Swipe sideways between the pages:

| Page | Entity | Crown | Buttons |
|---|---|---|---|
| Ventilation | `fan.vallox` | fan speed | Home, Away, Boost profiles |
| Kitchen blinds | `cover.rollo_kitchen` | position, 100 % is open | open, stop, close |
| Living room | `light.shellydimmer2_48e72968d2fd` | brightness | off, 50 %, full |

Two more pages only show values:

- **Dashboard:** outside temperature, living room humidity and CO₂, current power and the next trash pickup.
- **Internet:** connection state, current speed, today's traffic and line speed (FRITZ!Box).

The entities are set in `WatchDock/Device.swift`. A value is sent when the crown comes to rest. A new fan speed is stored in the active profile, so it stays until it is changed again; the crown stops at 10 % and never switches the ventilation off.

## Install

1. Copy `Secrets.example.xcconfig` to `Secrets.xcconfig` and enter the address, a long-lived access token and your Apple team ID. The file is git-ignored, but the token ends up inside the installed app.
2. Open `WatchDock.xcodeproj`, choose the watch as destination and run. The watch must be paired with an iPhone that this Mac knows, with Developer Mode on.

With a free Apple account the app has to be installed again every 7 days.

## Check

`./check/run` tests the logic on the Mac against a fake Home Assistant.

## Project

Part of the OctoSprout project `OS-P-KSM3S` (LEGO WatchDock).
