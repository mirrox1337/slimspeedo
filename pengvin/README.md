# SlimSpeedo for PengVIn

The slim speedometer as a native PengVIn mod: speed, a row of bars, the title's own gear and revs, and a trip panel.

- **F8**, or both sticks pressed in, opens the panel and steps through its pages: trip, last / best times, vehicle.
  Rebind it under Pause → Settings → PengVIn → Mods.
- Settings (same place): show, units, size, colours, speed warning, raise.
- Gear and revs are read from the title's memory (build 1.0.2.1); elsewhere they are estimated from the speed.

Build: with PengVIn's source in a folder named `PengVIn` beside this repository (or its path set in `Cargo.toml`),
`cargo build --release`, then put `mod.toml`, this file and `target/release/libslimspeedo.so` in
`~/.local/share/PengVIn/mods/slimspeedo/`. Test: `cargo test`.

Not in this version, compared with the ViceMenu one: the vehicle's name, records kept between sessions, knots in
boats, the status chips and the acceleration animation.

The source here is MIT. The built library links PengVIn's `pengvin-mod` crate, so a binary you pass on is under that
crate's GPL-3.0-or-later.
