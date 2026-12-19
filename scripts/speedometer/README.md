# Speedometer

A slim speedometer and trip computer for GTA VI, as a Lua mod for ViceMenu. The same files work on Windows and Linux.

Needs `ViceHook.dll` and `ViceMenu.asi`, 0.12.0 or newer: https://github.com/0x000NULL/vicehook/releases

## Install

1. Close the game.
2. Unzip into the `mods` folder that holds `ViceMenu.asi`, so that you get `mods/scripts/speedometer/main.lua`.
   For Vodka that is the `mods` folder beside `vodka.exe`, on Windows and on Linux.
3. Start the game and get in a vehicle.

## What it shows

A thin pill at the bottom centre: the speed, a row of bars that fills with it, a rev line above the row, and the gear.

- Gear and revs are read from the game's memory (game build 1.0.2.1; where they lie was learned from Evail's
  DriveHUD, github.com/evaildev/vodka-evail). Where that fails they are worked out from the speed.
  "Read the game's own gear and revs" turns the reading off.
- F7 (a setting), RB + D-pad down on a pad (a setting), or the menu row "Panel: open, next page, close" opens the trip panel above
  it and steps through its pages: trip, last and best times, the vehicle.
- It goes faint after four seconds at a standstill.
- "Animate hard acceleration and braking" (off at first) adds streaks, a glow and a sway while the engine works hard.

Settings: open ViceMenu > Lua mods. To give a row its own key, highlight it and press Home.
To remove the mod, delete the `speedometer` folder.
