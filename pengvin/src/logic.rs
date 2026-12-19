//! What the speedometer knows, apart from the game: the reading of gear and revs from memory, the estimate that
//! stands in for it, and the trip and timing. No PengVIn types, so `cargo test` covers it.

pub const QUARTER: f32 = 402.336; // metres in a quarter mile
const GRAVITY: f32 = 9.81;

/// Title memory, read only. `false` when the bytes cannot be read.
pub trait Mem {
    fn read(&self, at: usize, out: &mut [u8]) -> bool;
}

fn bytes<const N: usize>(mem: &impl Mem, at: usize) -> Option<[u8; N]> {
    let mut out = [0u8; N];
    (at >= 0x10000 && at < 0x7FFF_FFFF_0000 && mem.read(at, &mut out)).then_some(out)
}
fn u32_at(mem: &impl Mem, at: usize) -> Option<u32> { bytes(mem, at).map(u32::from_le_bytes) }
fn f32_at(mem: &impl Mem, at: usize) -> Option<f32> { bytes(mem, at).map(f32::from_le_bytes) }
fn pointer(mem: &impl Mem, at: usize) -> Option<usize> {
    let p = u64::from_le_bytes(bytes(mem, at)?) as usize;
    (p >= 0x10000 && p < 0x7FFF_FFFF_0000 && p % 8 == 0).then_some(p)
}

// Where the gear and the engine speed lie in title build 1.0.2.1, from the title's base. Learned from Evail's
// DriveHUD (github.com/evaildev/vodka-evail, GPL-3.0), whose author found them by test drives; only the places are
// taken. The vehicle is found in the vehicle pool by where it stands; gearbox and engine are rows in two tables.
const POOLS: usize = 0x0ABB_E7C0;
const COLS: usize = 0x0ABB_DFE4;
const INDEX: usize = 0x0ABB_DFF0;
const STORE: usize = 0x0ABB_E000;

/// Where an entity stands: three floats and the 32 m cell they count from.
fn stands(mem: &impl Mem, ent: usize) -> Option<[f32; 3]> {
    let b: [u8; 16] = bytes(mem, ent + 0x70)?;
    let f = |i: usize| f32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]]);
    let cell = |i: usize| f32::from(i16::from_le_bytes([b[i], b[i + 1]]));
    Some([f(0) + 32.0 * cell(12), f(4) + 32.0 * cell(14), f(8)])
}
fn near(mem: &impl Mem, ent: usize, at: [f32; 3], reach: f32) -> bool {
    stands(mem, ent).is_some_and(|p| (0..3).all(|i| (p[i] - at[i]).abs() < reach))
}
fn find_vehicle(mem: &impl Mem, base: usize, at: [f32; 3]) -> Option<(usize, u32)> {
    let pool = pointer(mem, base + POOLS + 8 * 2)?; // entity type 2 is vehicles
    let (storage, flags) = (pointer(mem, pool)?, pointer(mem, pool + 0x28)?);
    let (stride, cap, mask) = (u32_at(mem, pool + 8)?, u32_at(mem, pool + 12)?, u32_at(mem, pool + 0x30)?);
    if stride == 0 || stride > 0x10000 {
        return None;
    }
    (0..cap.min(1024) as usize).find_map(|i| {
        let ent = storage + i * stride as usize;
        let live = u32_at(mem, flags + 4 * i).is_some_and(|f| mask & !f == 0);
        let id = (live && near(mem, ent, at, 2.0)).then(|| u32_at(mem, ent + 0x9C)).flatten()?;
        (id & 0x3E_0000 == 0x4_0000).then_some((ent, id))
    })
}
fn component(mem: &impl Mem, base: usize, id: u32, cols: u32, slot: usize) -> Option<(usize, usize)> {
    let (index, store) = (pointer(mem, base + INDEX)?, pointer(mem, base + STORE)?);
    let row = u16::from_le_bytes(bytes(mem, index + ((id & 0x1_FFFF) as usize * cols as usize + slot) * 2)?);
    let rows = pointer(mem, store + slot * 16)?;
    let size = u64::from_le_bytes(bytes(mem, store + slot * 16 + 8)?) as usize;
    (row != 0xFFFF && size > 0 && size <= 0x10_0000).then_some((rows + row as usize * size, size))
}

/// The vehicle's gearbox and engine, found once and checked again every second.
#[derive(Default)]
pub struct Drivetrain {
    ent: Option<usize>,
    parts: Option<(usize, usize)>,
    checked: f64,
    retry_at: f64,
    wait: f64,
    pub found: bool,
}
impl Drivetrain {
    /// The gear (0 is reverse) and the revs as a part of the redline, or `None`: then the estimate takes over.
    pub fn read(&mut self, mem: &impl Mem, base: usize, at: [f32; 3], now: f64) -> Option<(i32, f32)> {
        if self.ent.is_none() || now - self.checked > 1.0 {
            if !self.ent.is_some_and(|ent| near(mem, ent, at, 6.0)) {
                self.ent = None;
                if now < self.retry_at {
                    return None;
                }
                let Some((ent, id)) = find_vehicle(mem, base, at) else {
                    self.wait = (self.wait * 2.0).clamp(0.5, 10.0); // a search is a thousand reads: ask less often
                    self.retry_at = now + self.wait;
                    return None;
                };
                self.wait = 0.0;
                let cols = u32_at(mem, base + COLS).filter(|c| (0x1D..=256).contains(c))?;
                let (gearbox, engine) = (component(mem, base, id, cols, 0x10), component(mem, base, id, cols, 0x12));
                self.ent = Some(ent);
                self.parts = match (gearbox, engine) {
                    (Some((g, gs)), Some((e, es))) if gs >= 0xE4 && es >= 0x130 => Some((g, e)),
                    _ => None, // a bicycle, a boat, an aircraft
                };
                self.found = self.parts.is_some();
            }
            self.checked = now;
        }
        let (gearbox, engine) = self.parts?;
        let gear = u32_at(mem, gearbox + 0xE0)? as i32;
        let (redline, spin) = (f32_at(mem, gearbox + 0xC8)?, f32_at(mem, engine + 0x12C)?);
        let rpm = spin * 60.0 / std::f32::consts::TAU;
        let sane = (0..=12).contains(&gear) && (1000.0..=20000.0).contains(&redline) && (0.0..=30000.0).contains(&rpm);
        sane.then(|| (gear, (rpm / redline).min(1.0)))
    }
}

// The estimate: slow vehicles get fewer gears; gear i of n ends at (i/n)^1.25 of the top speed.
fn gears_for(limit: f32) -> u32 { if limit < 35.0 { 4 } else if limit < 50.0 { 5 } else { 6 } }
fn shift_at(i: u32, n: u32) -> f32 { (i as f32 / n as f32).powf(1.25) }
const DOWN: f32 = 0.88; // it shifts down a little below where it shifted up, so it does not flicker at the edge

/// The estimated gear (0 is neutral) from the speed, the vehicle's top speed and the gear it was in.
pub fn gear_of(speed: f32, limit: f32, was: u32) -> u32 {
    if speed < 0.5 {
        return 0;
    }
    let (n, part) = (gears_for(limit), speed / limit);
    let mut g = was.clamp(1, n);
    while g < n && part >= shift_at(g, n) { g += 1 }
    while g > 1 && part < shift_at(g - 1, n) * DOWN { g -= 1 }
    g
}
/// How far through its estimated gear the vehicle is, 0 to 1.
pub fn revs_of(speed: f32, limit: f32, gear: u32) -> f32 {
    if gear == 0 {
        return 0.0;
    }
    let n = gears_for(limit);
    let low = if gear > 1 { shift_at(gear - 1, n) * DOWN * 0.8 } else { 0.0 };
    ((speed / limit - low) / (shift_at(gear, n) - low)).clamp(0.0, 1.0)
}

/// Health as a part of whole. The title counts to 1000; a reading up to 1 is taken as a share already.
pub fn health(raw: f32) -> f32 {
    if !raw.is_finite() { 0.0 } else if raw > 1.5 { (raw / 1000.0).min(1.0) } else { raw.max(0.0) }
}

#[derive(Clone, Copy, Default, PartialEq, Debug)]
pub struct Times {
    pub first: Option<f32>,   // seconds from a standstill to 100 km/h or 60 mph
    pub second: Option<f32>,  // ... to 200 km/h or 120 mph
    pub quarter: Option<f32>, // seconds over a quarter mile from a standstill
    pub brake: Option<f32>,   // metres from the first speed to a standstill
}
struct Run { time: f32, far: f32, peak: f32 }
struct Brake { far: f32, low: f32 }

/// One vehicle's trip and timing. Speeds in m/s, `step` in seconds.
#[derive(Default)]
pub struct Trip {
    pub far: f32,
    pub time: f32,   // seconds spent moving
    pub top: f32,
    pub last: Times,
    pub best: Times,
    run: Option<Run>,
    brake: Option<Brake>,
}
fn keep(last: &mut Option<f32>, best: &mut Option<f32>, value: f32) {
    *last = Some(value);
    if best.is_none_or(|b| value < b) { *best = Some(value) }
}
impl Trip {
    /// `sprints`: the two speeds timed from a standstill, in m/s; braking is measured from the first.
    pub fn step(&mut self, speed: f32, step: f32, sprints: [f32; 2]) {
        let moved = speed * step;
        self.far += moved;
        self.top = self.top.max(speed);
        if speed > 0.5 { self.time += step }

        if speed < 0.5 {
            self.run = Some(Run { time: 0.0, far: 0.0, peak: 0.0 });
        } else if let Some(run) = &mut self.run {
            let was = (run.time, run.far, run.peak);
            run.time += step;
            run.far += moved;
            run.peak = run.peak.max(speed);
            let (time, far, peak) = (run.time, run.far, run.peak);
            if was.2 < sprints[0] && speed >= sprints[0] { keep(&mut self.last.first, &mut self.best.first, time) }
            if was.2 < sprints[1] && speed >= sprints[1] { keep(&mut self.last.second, &mut self.best.second, time) }
            if was.1 < QUARTER && far >= QUARTER { keep(&mut self.last.quarter, &mut self.best.quarter, time) }
            if speed < peak * 0.85 { self.run = None } // braked: no longer one clean run
        }

        if speed >= sprints[0] {
            self.brake = Some(Brake { far: 0.0, low: speed });
        } else if let Some(brake) = &mut self.brake {
            brake.far += moved;
            brake.low = brake.low.min(speed);
            let (far, low) = (brake.far, brake.low);
            if speed > low + 1.0 {
                self.brake = None; // sped up again
            } else if speed < 0.5 {
                self.brake = None;
                // Shorter than at 2 g is a crash, not braking.
                if far > sprints[0] * sprints[0] / (4.0 * GRAVITY) { keep(&mut self.last.brake, &mut self.best.brake, far) }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    struct Fake(HashMap<usize, u8>);
    impl Mem for Fake {
        fn read(&self, at: usize, out: &mut [u8]) -> bool {
            out.iter_mut().enumerate().all(|(i, b)| self.0.get(&(at + i)).map(|v| *b = *v).is_some())
        }
    }
    impl Fake {
        fn put(&mut self, at: usize, bytes: &[u8]) { for (i, b) in bytes.iter().enumerate() { self.0.insert(at + i, *b); } }
    }
    const BASE: usize = 0x1_0000_0000;
    /// A title with one car at (100, 200, 10), id 0x40005, in gear `gear` at `rpm` of a 6000 redline.
    fn title(gear: i32, rpm: f32) -> Fake {
        let mut m = Fake(HashMap::new());
        let (pool, storage, flags, index, store, boxes, engines) = (0x20_0000, 0x30_0000, 0x40_0000, 0x50_0000, 0x60_0000, 0x70_0000, 0x80_0000);
        m.put(BASE + POOLS + 16, &(pool as u64).to_le_bytes());
        m.put(pool, &(storage as u64).to_le_bytes());
        m.put(pool + 8, &0x200u32.to_le_bytes());
        m.put(pool + 12, &4u32.to_le_bytes());
        m.put(pool + 0x28, &(flags as u64).to_le_bytes());
        m.put(pool + 0x30, &1u32.to_le_bytes());
        for i in 0..4 { m.put(flags + 4 * i, &u32::from(i == 2).to_le_bytes()) } // only slot 2 is live
        let ent = storage + 2 * 0x200;
        for (i, v) in [4.0f32, 8.0, 10.0].iter().enumerate() { m.put(ent + 0x70 + 4 * i, &v.to_le_bytes()) }
        m.put(ent + 0x7C, &3i16.to_le_bytes()); // 4 + 32 * 3 = 100
        m.put(ent + 0x7E, &6i16.to_le_bytes()); // 8 + 32 * 6 = 200
        m.put(ent + 0x9C, &0x4_0005u32.to_le_bytes());
        m.put(BASE + COLS, &0x20u32.to_le_bytes());
        m.put(BASE + INDEX, &(index as u64).to_le_bytes());
        m.put(BASE + STORE, &(store as u64).to_le_bytes());
        for (slot, rows, size, row) in [(0x10usize, boxes, 0x108u64, 3u16), (0x12, engines, 0x218, 1)] {
            m.put(index + (5 * 0x20 + slot) * 2, &row.to_le_bytes());
            m.put(store + slot * 16, &(rows as u64).to_le_bytes());
            m.put(store + slot * 16 + 8, &size.to_le_bytes());
        }
        m.put(boxes + 3 * 0x108 + 0xE0, &gear.to_le_bytes());
        m.put(boxes + 3 * 0x108 + 0xC8, &6000f32.to_le_bytes());
        m.put(engines + 0x218 + 0x12C, &(rpm * std::f32::consts::TAU / 60.0).to_le_bytes());
        m
    }

    #[test]
    fn reads_the_gear_and_revs_of_the_vehicle_where_the_player_is() {
        let (mem, mut d) = (title(3, 3000.0), Drivetrain::default());
        let (gear, revs) = d.read(&mem, BASE, [100.0, 200.0, 10.0], 0.0).unwrap();
        assert_eq!(gear, 3);
        assert!((revs - 0.5).abs() < 0.001 && d.found);
    }
    #[test]
    fn gives_nothing_for_another_place_a_wild_gear_or_unreadable_memory() {
        assert!(Drivetrain::default().read(&title(3, 3000.0), BASE, [500.0, 200.0, 10.0], 0.0).is_none());
        assert!(Drivetrain::default().read(&title(40, 3000.0), BASE, [100.0, 200.0, 10.0], 0.0).is_none());
        assert!(Drivetrain::default().read(&Fake(HashMap::new()), BASE, [100.0, 200.0, 10.0], 0.0).is_none());
    }
    #[test]
    fn a_failed_search_waits_longer_each_time() {
        let (mem, mut d) = (Fake(HashMap::new()), Drivetrain::default());
        d.read(&mem, BASE, [0.0; 3], 0.0);
        assert_eq!(d.retry_at, 0.5);
        d.read(&mem, BASE, [0.0; 3], 0.6);
        assert_eq!(d.retry_at, 1.6);
    }
    #[test]
    fn the_estimate_shifts_up_with_speed_and_does_not_flicker() {
        assert_eq!(gear_of(0.2, 60.0, 3), 0);
        let up = gear_of(60.0 * shift_at(2, 6) + 0.1, 60.0, 1);
        assert_eq!(up, 3);
        assert_eq!(gear_of(60.0 * shift_at(2, 6) - 0.5, 60.0, up), 3); // just under the edge: stays
        assert_eq!(gear_of(60.0 * shift_at(2, 6) * 0.8, 60.0, up), 2);
        assert!(revs_of(59.9, 60.0, 6) > 0.95 && revs_of(0.0, 60.0, 0) == 0.0);
    }
    #[test]
    fn health_on_either_scale() {
        assert_eq!((health(1000.0), health(750.0), health(0.5), health(-4000.0), health(f32::NAN)), (1.0, 0.75, 0.5, 0.0, 0.0));
    }
    #[test]
    fn a_run_is_timed_from_a_standstill_and_braking_back_to_one() {
        let (mut t, sprints) = (Trip::default(), [27.78, 55.56]);
        t.step(0.0, 0.1, sprints);
        for i in 1..=60 { t.step(i as f32, 0.1, sprints) } // 10 m/s² for six seconds
        assert!((t.last.first.unwrap() - 2.8).abs() < 0.01 && (t.last.second.unwrap() - 5.6).abs() < 0.01);
        assert!(t.last.quarter.is_none() && t.top == 60.0);
        for i in (0..60).rev() { t.step(i as f32, 0.1, sprints) } // and back down at the same rate
        let brake = t.last.brake.unwrap();
        assert!((brake - 27.78 * 27.78 / 20.0).abs() < 3.0, "{brake}");
        assert_eq!(t.best, t.last);
    }
    #[test]
    fn a_crash_is_not_a_braking_distance() {
        let (mut t, sprints) = (Trip::default(), [27.78, 55.56]);
        t.step(30.0, 0.1, sprints);
        t.step(0.0, 0.1, sprints);
        assert!(t.last.brake.is_none());
    }
}
