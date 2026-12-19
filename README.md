# SlimSpeedo

A slim speedometer and trip computer for GTA VI on PC, as a Lua mod for ViceMenu. One thin bar at the bottom centre
of the screen, out of the way of the game's own HUD. The same files work on Windows and Linux.

![The bar with its trip panel open](images/preview.png)

*A rendered preview: in the game the text is drawn in the system's own fonts.*

## What it shows

- **Speed** in km/h or mph (knots in boats), with a row of bars that fills with it.
- **Gear and engine revs**, read from the game itself, with a rev line that turns red near the redline.
- **A trip panel** that opens above the bar: trip distance, time and average; last and best 0-100, 0-200,
  quarter mile and braking, kept per vehicle model; engine, body and tyres.
- Marks for the vehicle's best top speed and for a speed warning you choose.
- Light and dark colours that can follow the game's time of day.
- Optional animation while the engine works hard or you brake hard (off at first).

## Needs

- GTA VI build 1.0.2.1 for the real gear and revs. On other builds they are worked out from the speed.
- `ViceHook.dll` and `ViceMenu.asi`, 0.12.0 or newer: https://github.com/0x000NULL/vicehook/releases

## Install

1. Close the game.
2. Download the zip from Releases and unzip it into the `mods` folder that holds `ViceMenu.asi`, so that you get
   `mods/scripts/speedometer/main.lua`.
3. Start the game and get in a vehicle.

## Use

- **F7**, or both sticks pressed in on a pad, opens the trip panel and steps through its pages.
- Settings are in ViceMenu > Lua mods > Speedometer. To give a menu row your own key, highlight it and press Home.
- To remove the mod, delete the `speedometer` folder.

## Limits

- Single player only.
- The gear and revs are read from the game's memory at places that are right for build 1.0.2.1. Anything that does
  not look right is ignored, and the mod then estimates them from the speed.
- Not tested on Windows by the author.

## PengVIn

[pengvin/](pengvin/) holds the same speedometer as a native mod for PengVIn (Linux), written in Rust. See its README.

## Test

`lua tests/test.lua scripts/speedometer` drives the mod in a stub game and checks what it draws (Lua 5.4).

## Credits

- Where the gear and the engine speed lie in the game's memory was learned from
  [Evail's DriveHUD](https://github.com/evaildev/vodka-evail) (GPL-3.0), whose author found them by test drives.
  No code from it is used here.
- [ViceHook and ViceMenu](https://github.com/0x000NULL/vicehook), the loader this runs on.

## Licence

MIT. See [LICENSE](LICENSE).

Not affiliated with, endorsed by or sponsored by Rockstar Games or Take-Two Interactive.
