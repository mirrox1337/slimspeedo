//! SlimSpeedo for PengVIn: a thin speedometer at the bottom centre with the gear, the revs and a trip panel.
//! The script thread measures (`tick`), the HUD thread draws (`overlay`); they share `State` behind a mutex.

pub mod logic;

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, Ordering};

use logic::{Drivetrain, Mem, Times, Trip};
use pengvin_mod::actions::{ActionId, KeyChord, PadChord};
use pengvin_mod::hooks::{Memory, Natives};
use pengvin_mod::input::{PAD_DPAD_DOWN, PAD_RIGHT_SHOULDER, VK_F8};
use pengvin_mod::overlay::Overlay;
use pengvin_mod::{Host, LogLevel, NativeMod, declare_mod};

// Native hashes for title 1.0.2.1, as PengVIn's own cheat-menu mod uses them.
const PLAYER_PED_ID: u64 = 0x6471_F11F_F69D_8A77;
const GET_VEHICLE_PED_IS_USING: u64 = 0xE5D1_5782_9F6B_52FE;
const GET_ENTITY_SPEED: u64 = 0x5ACC_207E_0494_5AEF;
const GET_ENTITY_COORDS: u64 = 0x6C66_0BB2_5792_A0F9;
const GET_CLOCK_HOURS: u64 = 0x3D4E_6E66_37D3_0DF7;
const GET_VEHICLE_ENGINE_HEALTH: u64 = 0xBC4D_DF7E_6F24_0053;
const GET_VEHICLE_BODY_HEALTH: u64 = 0x81CC_3E91_BDEE_C47A;

const UNITS: &[&str] = &["km/h", "mph"];
const SIZES: &[&str] = &["80 %", "100 %", "125 %", "150 %"];
const LOOKS: &[&str] = &["Follow the time of day", "Light", "Dark"];
const WARNS: &[&str] = &["Off", "50", "70", "90", "110", "130", "160", "200"];
const RAISES: &[&str] = &["0 %", "5 %", "10 %", "15 %", "20 %", "25 %", "30 %", "40 %"];
const DIALS: [f32; 11] = [40.0, 80.0, 120.0, 160.0, 200.0, 240.0, 320.0, 400.0, 800.0, 1200.0, 2000.0];
const PAGES: u32 = 3;

struct TitleMem(Memory);
impl Mem for TitleMem {
    fn read(&self, at: usize, out: &mut [u8]) -> bool { self.0.read(at, out) }
}

#[derive(Default)]
struct State {
    car: [u64; 2],
    fade: f32,          // 0 to 1: in a vehicle, and a moment after leaving it
    speed: f32,         // m/s
    shown: f32,         // the speed, eased for the bars
    gear: u32,          // the estimate's: 0 neutral
    real: Option<(i32, f32)>, // the title's own gear (0 reverse) and revs
    engine: Option<f32>,
    body: Option<f32>,
    hour: u32,
    still: f32,         // seconds at a standstill
    slow: f32,          // seconds since what need not be asked every frame was asked
    clock: f64,
    trip: Trip,
    drivetrain: Drivetrain,
    said_found: bool,
    page: u32,          // 0 closed, else the panel's page
}

struct Speedo {
    host: Host,
    state: Mutex<State>,
    ids: [AtomicU32; 6], // show, unit, size, look, warn, raise
}

fn float(cells: Option<[u64; 1]>) -> f32 { cells.map_or(f32::NAN, |r| f32::from_bits(r[0] as u32)) }

impl Speedo {
    fn choice(&self, i: usize) -> usize { self.host.config().get_choice(self.ids[i].load(Ordering::Relaxed)) as usize }
    fn shown(&self) -> bool { self.host.config().get_bool(self.ids[0].load(Ordering::Relaxed)) }
    /// The two timed speeds in m/s, and m/s to the shown unit.
    fn unit(&self) -> ([f32; 2], f32) {
        if self.choice(1) == 1 { ([60.0 / 2.236_936, 120.0 / 2.236_936], 2.236_936) } else { ([100.0 / 3.6, 200.0 / 3.6], 3.6) }
    }

    fn measure(&self, n: &Natives, s: &mut State, dt: f32) {
        // SAFETY: `tick` runs on the script thread, and these natives take an entity handle and nothing else.
        let car = unsafe { n.call::<2>(PLAYER_PED_ID, &[]) }
            .filter(|ped| *ped != [0, 0])
            .and_then(|ped| unsafe { n.call::<2>(GET_VEHICLE_PED_IS_USING, &[ped[0], ped[1], 0]) })
            .unwrap_or([0, 0]);
        if car == [0, 0] {
            s.fade = (s.fade - dt * 4.0).max(0.0);
            s.car = car;
            return;
        }
        if car != s.car {
            let page = s.page;
            *s = State { car, page, fade: s.fade, ..State::default() };
        }
        s.fade = (s.fade + dt * 4.0).min(1.0);
        let speed = float(unsafe { n.call::<1>(GET_ENTITY_SPEED, &car) });
        if !speed.is_finite() {
            return;
        }
        s.speed = speed;
        s.shown += (speed - s.shown) * (dt * 12.0).min(1.0);
        s.still = if speed > 0.3 || s.page > 0 { 0.0 } else { s.still + dt };
        s.clock += f64::from(dt);
        s.trip.step(speed, dt, self.unit().0);
        let limit = s.trip.top.max(50.0);
        s.gear = logic::gear_of(speed, limit, s.gear);

        let at = unsafe { n.call::<2>(GET_ENTITY_COORDS, &[car[0], car[1], 1]) }
            .map(|r| [f32::from_bits(r[0] as u32), f32::from_bits((r[0] >> 32) as u32), f32::from_bits(r[1] as u32)]);
        s.real = at.and_then(|at| s.drivetrain.read(&TitleMem(self.host.memory()), self.host.title_base(), at, s.clock));
        if s.drivetrain.found && !s.said_found {
            s.said_found = true;
            self.host.log(LogLevel::Info, "reading the title's own gear and revs");
        }

        s.slow += dt;
        if s.slow >= 0.25 {
            s.slow = 0.0;
            let engine = logic::health(float(unsafe { n.call::<1>(GET_VEHICLE_ENGINE_HEALTH, &car) }));
            let body = logic::health(float(unsafe { n.call::<1>(GET_VEHICLE_BODY_HEALTH, &car) }));
            // Two noughts at once: the title does not tell.
            (s.engine, s.body) = if engine == 0.0 && body == 0.0 { (None, None) } else { (Some(engine), Some(body)) };
            s.hour = unsafe { n.call::<1>(GET_CLOCK_HOURS, &[]) }.map_or(12, |r| r[0] as u32);
        }
    }

    fn draw(&self, o: &Overlay, s: &State) {
        let (sprints, per) = self.unit();
        let k = [0.8, 1.0, 1.25, 1.5][self.choice(2).min(3)] * o.height / 1440.0;
        let dim = if s.still > 4.0 { 0.5 } else { 1.0 };
        let a = s.fade * dim;
        let day = match self.choice(3) { 1 => true, 2 => false, _ => (7..20).contains(&s.hour) };
        let (glass, ink, soft, off) = if day {
            ([0.93, 0.93, 0.91, 0.78 * a], [0.15, 0.16, 0.17, a], [0.33, 0.33, 0.31, a], [0.0, 0.0, 0.0, 0.18 * a])
        } else {
            ([0.09, 0.09, 0.12, 0.74 * a], [0.96, 0.95, 0.97, a], [0.74, 0.73, 0.78, a], [1.0, 1.0, 1.0, 0.16 * a])
        };
        let accent = if day { [0.04, 0.40, 0.44, a] } else { [0.37, 0.89, 0.84, a] };
        let (red, amber) = ([1.0, 0.24, 0.19, a], [1.0, 0.75, 0.24, a]);
        let rim = [1.0, 1.0, 1.0, 0.28 * a];
        // The text's own height at scale 1, so that sizes can be asked for in pixels.
        let unit_h = o.measure("0", 1.0).1.max(1.0);
        let text = |x: f32, y: f32, t: &str, px: f32, c: [f32; 4], align: i32| {
            let scale = px / unit_h;
            o.text(x, y - o.measure(t, scale).1 / 2.0, t, scale, c, align); // y is the middle of the line
        };

        let (w, h) = (440.0 * k, 46.0 * k);
        let raise = RAISES[self.choice(5).min(7)].trim_end_matches(" %").parse::<f32>().unwrap_or(0.0) / 100.0;
        let (x, y) = ((o.width - w) / 2.0, o.height - h - o.height / 72.0 - o.height * raise);
        o.rect(x, y, w, h, glass, h / 2.0);
        o.outline(x, y, w, h, rim, h / 2.0, 1.5 * k);

        let speed = s.shown * per;
        let warn = WARNS[self.choice(4).min(7)].parse::<f32>().ok();
        let over = warn.is_some_and(|v| speed > v);
        let mid = y + h / 2.0;
        text(x + 0.20 * w, mid, &format!("{:.0}", s.speed * per), 26.0 * k, if over { red } else { ink }, 2);
        text(x + 0.215 * w, mid + 3.0 * k, UNITS[self.choice(1).min(1)], 14.0 * k, soft, 0);

        // the row of bars, with the rev line above it and the marks under it
        let top = s.trip.top.max(50.0) * per;
        let max = DIALS.iter().copied().find(|d| top <= *d).unwrap_or(2000.0);
        let part = (speed / max).min(1.0);
        let (bx, bw, n) = (x + 0.34 * w, 0.47 * w, 32);
        let pitch = bw / n as f32;
        for i in 0..n {
            let lit = (i as f32 + 0.5) / n as f32 <= part;
            let tall = if i % 8 == 0 { 0.46 } else { 0.34 } * h;
            let hot = i as f32 / n as f32 > 0.87;
            let color = if !lit { off } else if over || hot { red } else { accent };
            o.rect(bx + i as f32 * pitch, mid - tall / 2.0 + 2.0 * k, pitch * 0.62, tall, color, 1.0 * k);
        }
        let revs = s.real.map_or_else(|| logic::revs_of(s.speed, s.trip.top.max(50.0), s.gear), |r| r.1);
        o.rect(bx, y + 0.17 * h, bw, 1.5 * k, off, 0.0);
        o.rect(bx, y + 0.17 * h, bw * revs, 1.5 * k, if revs > 0.92 { red } else if revs > 0.8 { amber } else { ink }, 0.0);
        let mark = |v: f32, c: [f32; 4]| o.rect(bx + bw * (v / max).min(1.0) - 1.5 * k, y + 0.86 * h, 3.0 * k, 3.0 * k, c, 0.0);
        if s.trip.top > 1.0 { mark(s.trip.top * per, amber) }
        if let Some(v) = warn.filter(|v| *v <= max) { mark(v, red) }

        // the gear
        let tile = 0.62 * h;
        let tx = x + w - tile - 0.19 * h;
        o.rect(tx, mid - tile / 2.0, tile, tile, off, 7.0 * k);
        let gear = match s.real {
            Some((_, revs)) if s.speed < 0.5 && revs < 0.3 => "N".to_owned(),
            Some((0, _)) => "R".to_owned(),
            Some((g, _)) => g.to_string(),
            None if s.gear == 0 => "N".to_owned(),
            None => s.gear.to_string(),
        };
        text(tx + tile / 2.0, mid, &gear, 20.0 * k, ink, 1);

        if s.page == 0 {
            return;
        }
        // the panel: a header and four tiles
        let (ph, gap) = (176.0 * k, 10.0 * k);
        let py = y - gap - ph;
        o.rect(x, py, w, ph, glass, 20.0 * k);
        o.outline(x, py, w, ph, rim, 20.0 * k, 1.5 * k);
        for i in 0..PAGES {
            let on = i + 1 == s.page;
            let dash = if on { 16.0 } else { 6.0 } * k;
            o.rect(x + w / 2.0 - 20.0 * k + i as f32 * 12.0 * k + if i >= s.page { 10.0 * k } else { 0.0 }, py + 24.0 * k, dash, 3.0 * k, if on { accent } else { soft }, 0.0);
        }
        let time = |t: Option<f32>, suffix: &str| t.map_or("–".to_owned(), |v| format!("{v:.2}{suffix}"));
        let pair = |last: Option<f32>, best: Option<f32>, suffix: &str| format!("{}  /  {}", time(last, suffix), time(best, suffix));
        let percent = |v: Option<f32>| v.map_or("–".to_owned(), |v| format!("{:.0} %", v * 100.0));
        let (far, far_name) = if self.choice(1) == 1 { (0.000_621_371, "mi") } else { (0.001, "km") };
        let (high, high_name) = if self.choice(1) == 1 { (3.280_84, " ft") } else { (1.0, " m") };
        let (Times { first, second, quarter, brake }, best) = (s.trip.last, s.trip.best);
        let fast = [(sprints[0] * per).round(), (sprints[1] * per).round()];
        let (title, rows): (&str, [(String, String); 4]) = match s.page {
            1 => ("TRIP", [
                ("DISTANCE".into(), format!("{:.1} {far_name}", s.trip.far * far)),
                ("TIME".into(), format!("{}:{:02}", s.trip.time as u32 / 60, s.trip.time as u32 % 60)),
                ("AVERAGE".into(), format!("{:.0} {}", if s.trip.time > 0.0 { s.trip.far / s.trip.time * per } else { 0.0 }, UNITS[self.choice(1).min(1)])),
                ("TOP SPEED".into(), format!("{:.0} {}", s.trip.top * per, UNITS[self.choice(1).min(1)])),
            ]),
            2 => ("LAST / BEST", [
                (format!("0–{}", fast[0]), pair(first, best.first, "")),
                (format!("0–{}", fast[1]), pair(second, best.second, "")),
                ("1/4 MI".into(), pair(quarter, best.quarter, "")),
                (format!("{}–0", fast[0]), pair(brake.map(|v| (v * high).round()), best.brake.map(|v| (v * high).round()), high_name).replace(".00", "")),
            ]),
            _ => ("VEHICLE", [
                ("ENGINE".into(), percent(s.engine)),
                ("BODY".into(), percent(s.body)),
                ("GEAR".into(), gear.clone()),
                ("REVS".into(), format!("{:.0} %", revs * 100.0)),
            ]),
        };
        text(x + w - 22.0 * k, py + 25.0 * k, title, 13.0 * k, accent, 2);
        let (tw, th) = ((w - 3.0 * gap - 12.0 * k) / 2.0, 58.0 * k);
        for (i, (label, value)) in rows.iter().enumerate() {
            let (cx, cy) = (x + 16.0 * k + (i % 2) as f32 * (tw + gap), py + 44.0 * k + (i / 2) as f32 * (th + gap));
            o.rect(cx, cy, tw, th, off, 10.0 * k);
            text(cx + 12.0 * k, cy + 17.0 * k, label, 12.0 * k, soft, 0);
            text(cx + 12.0 * k, cy + 39.0 * k, value, 19.0 * k, ink, 0);
        }
    }
}

impl NativeMod for Speedo {
    const HAS_OVERLAY: bool = true;

    fn init(host: Host) -> Result<Self, String> {
        Ok(Self { host, state: Mutex::new(State::default()), ids: Default::default() })
    }

    fn register(&self, host: Host) -> Result<(), String> {
        let cfg = host.config();
        let ids = [
            cfg.register_bool("show", "Show the speedometer", "Draws the bar while you are in a vehicle.", true, None, 0),
            cfg.register_choice("unit", "Units", "The speed's unit; the timed runs follow it.", UNITS, 0, None, 0),
            cfg.register_choice("size", "Size", "How large the bar and its panel are drawn.", SIZES, 1, None, 0),
            cfg.register_choice("look", "Colours", "Light or dark glass, or by the title's clock.", LOOKS, 0, None, 0),
            cfg.register_choice("warn", "Speed warning", "The speed turns red above this.", WARNS, 0, None, 0),
            cfg.register_choice("raise", "Raise", "Lifts the bar from the bottom edge, in parts of the screen.", RAISES, 0, None, 0),
        ];
        for (slot, id) in self.ids.iter().zip(ids) {
            slot.store(id.ok_or("a setting could not be registered")?, Ordering::Relaxed);
        }
        host.actions()
            .action("panel", "Panel: open, next page, close")
            .description("Opens the trip panel above the bar and steps through its pages.")
            .default_key(KeyChord::new(VK_F8, 0))
            .default_pad(PadChord::new(PAD_RIGHT_SHOULDER | PAD_DPAD_DOWN))
            .on_trigger(on_panel, std::ptr::from_ref(self) as usize)
            .ok_or("the panel action could not be registered")?;
        Ok(())
    }

    fn tick(&self, _frame: u32, dt: f64, player_ready: bool) {
        let n = self.host.natives();
        if !player_ready || !n.on_script_thread() {
            return;
        }
        if let Ok(mut s) = self.state.lock() {
            self.measure(&n, &mut s, (dt as f32).clamp(0.0, 0.1));
        }
    }

    fn overlay(&self, surface: &Overlay) {
        if let Ok(s) = self.state.lock() && s.fade > 0.0 && self.shown() {
            self.draw(surface, &s);
        }
    }
}

unsafe extern "C" fn on_panel(user: usize, _id: ActionId) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `user` is the live `Speedo` registered in `NativeMod::register`.
        let Some(m) = (unsafe { (user as *const Speedo).as_ref() }) else { return };
        if let Ok(mut s) = m.state.lock() {
            s.page = (s.page + 1) % (PAGES + 1);
        }
    }));
}

declare_mod!(Speedo);
