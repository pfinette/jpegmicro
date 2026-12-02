//! `jpegmicro-cli --serve`: the engine behind JPEGmicro.app.
//!
//! The app writes one job per line to stdin, and the engine prints one JSON
//! event per line to stdout as each file moves from queued to working to done.
//! All jobs share one worker pool, so a second drop joins the running batch
//! instead of doubling memory.
//!
//! Job: `<strict|balanced|aggressive>\t<min saving %>\t<path>\t<path>…`
//!
//! Events, each with the file's `id`:
//! - `queued`: `path`, `name`, `size`
//! - `working`
//! - `done`: `before`, `saved`, `sizes` and `pct` when it shrank, else `status`; `tip` when there is more to say
//! - `failed`: `status`, `tip`
//!
//! A job that adds no file (no JPEGs, or only ones already queued) prints `{"event":"none"}`.
//!
//! When stdin closes, nothing new starts and no new swap begins. A swap
//! already under way lands, then `serve` returns and the engine exits, dropping
//! analyses that haven't touched the disk. The app closes stdin to quit, and an
//! app that dies closes it too, so quitting never strands an original in the Trash.

use std::collections::HashSet;
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use rayon::prelude::*;

use crate::{Outcome, Settings, Strictness, close_swaps, collect_jpegs, format_size, process_file, swap_in_progress, worker_pool};

struct Shared<W> {
    out: Arc<Mutex<W>>,
    /// Files queued or running, so a second drop of the same file is skipped.
    active: Mutex<HashSet<PathBuf>>,
    stop: AtomicBool,
}

impl<W: Write> Shared<W> {
    fn emit(&self, line: String) {
        if let Ok(mut w) = self.out.lock() {
            // A closed pipe means the app is gone; keep going so a swap still lands.
            let _ = writeln!(w, "{line}");
            let _ = w.flush();
        }
    }
}

/// Read jobs from `input` until it closes, printing events to `out`.
/// Once it returns, every swap is refused for the rest of the process.
pub fn serve<R: BufRead, W: Write + Send + 'static>(input: R, out: Arc<Mutex<W>>, dry_run: bool) {
    let shared = Arc::new(Shared { out, active: Mutex::new(HashSet::new()), stop: AtomicBool::new(false) });
    let pool = worker_pool();
    let mut next_id = 0usize;

    for line in input.lines() {
        let Ok(line) = line else { break };
        let Some((settings, inputs)) = parse_job(&line, dry_run) else { continue };

        let mut files = collect_jpegs(&inputs);
        {
            let mut a = shared.active.lock().unwrap();
            files.retain(|f| a.insert(f.clone()));
        }
        if files.is_empty() {
            shared.emit(r#"{"event":"none"}"#.to_string());
            continue;
        }
        let jobs: Vec<(usize, PathBuf)> = files
            .into_iter()
            .map(|path| {
                let id = next_id;
                next_id += 1;
                let size = std::fs::metadata(&path).map_or(0, |m| m.len());
                let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                shared.emit(format!(
                    r#"{{"event":"queued","id":{id},"path":{},"name":{},"size":{size}}}"#,
                    json(&path.to_string_lossy()),
                    json(&name)
                ));
                (id, path)
            })
            .collect();

        let shared = shared.clone();
        pool.spawn(move || {
            jobs.par_iter().for_each(|(id, path)| {
                if !shared.stop.load(Ordering::SeqCst) {
                    shared.emit(format!(r#"{{"event":"working","id":{id}}}"#));
                    shared.emit(event(*id, process_file(path, &settings)));
                }
                shared.active.lock().unwrap().remove(path);
            });
        });
    }

    // Stdin closed: start nothing, refuse new swaps, and let a running swap land.
    shared.stop.store(true, Ordering::SeqCst);
    close_swaps();
    while swap_in_progress() {
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// `aggressive\t5\t/a.jpg\t/b` → settings and paths.
/// shortcut: a path containing a tab or newline can't be sent; such names are vanishingly rare.
fn parse_job(line: &str, dry_run: bool) -> Option<(Settings, Vec<PathBuf>)> {
    let mut fields = line.split('\t');
    let strictness = match fields.next()? {
        "strict" => Strictness::Strict,
        "balanced" => Strictness::Balanced,
        "aggressive" => Strictness::Aggressive,
        _ => return None,
    };
    let min_saving: f64 = fields.next()?.parse().ok()?;
    let paths: Vec<PathBuf> = fields.filter(|p| !p.is_empty()).map(PathBuf::from).collect();
    let mut settings = Settings::new(strictness, min_saving.clamp(0.0, 100.0));
    settings.dry_run = dry_run;
    (!paths.is_empty()).then_some((settings, paths))
}

/// The finished file as the app shows it.
fn event(id: usize, result: Result<Outcome, String>) -> String {
    let outcome = match result {
        Ok(o) => o,
        Err(e) => {
            return format!(r#"{{"event":"failed","id":{id},"status":"COULDN'T SHRINK","tip":{}}}"#, json(&capitalize(&e)));
        }
    };
    let (status, tip) = match &outcome {
        Outcome::Compressed { before, after, quality, dssim } => {
            let pct = (before - after) as f64 * 100.0 / *before as f64;
            return format!(
                r#"{{"event":"done","id":{id},"before":{before},"saved":{},"sizes":{},"pct":{},"tip":{}}}"#,
                before - after,
                json(&before_after(*before, *after)),
                json(&format!("\u{2212}{pct:.0}%")),
                json(&format!("Quality {quality}, DSSIM {dssim:.5}"))
            );
        }
        Outcome::AlreadyProcessed { .. } => ("ALREADY SHRUNK".to_string(), None),
        Outcome::NoGain { best, .. } => (
            "KEPT ORIGINAL".to_string(),
            Some(match best {
                Some(b) => format!("Best result was {}, below the minimum saving", format_size(*b)),
                None => "No quality setting stayed visually identical".into(),
            }),
        ),
        Outcome::Skipped { reason, .. } => (
            format!("SKIPPED: {}", reason.to_uppercase()),
            Some(match reason.as_str() {
                "HDR gain map" => "Re-encoding would drop the gain map embedded in this file, so it stays as it is.".into(),
                "CMYK" => "CMYK files aren't supported, so this one stays as it is.".into(),
                _ => format!("Left as it is: {reason}"),
            }),
        ),
    };
    format!(
        r#"{{"event":"done","id":{id},"before":{},"saved":0,"status":{},"tip":{}}}"#,
        outcome.size_before(),
        json(&status),
        tip.map_or("null".into(), |t| json(&t))
    )
}

/// "4.5 → 2.1 MB", or "1.2 MB → 640 KB" when the units differ.
fn before_after(before: u64, after: u64) -> String {
    let (b, a) = (format_size(before), format_size(after));
    match (b.rsplit_once(' '), a.rsplit_once(' ')) {
        (Some((b_num, b_unit)), Some((_, a_unit))) if b_unit == a_unit => format!("{b_num} \u{2192} {a}"),
        _ => format!("{b} \u{2192} {a}"),
    }
}

fn capitalize(s: &str) -> String {
    let mut c = s.chars();
    c.next().map_or(String::new(), |f| f.to_uppercase().chain(c).collect())
}

/// A JSON string literal.
fn json(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use mozjpeg::{ColorSpace, Compress};

    /// A 256 px noisy gradient saved at quality 98, which always has room to shrink.
    fn photo(path: &std::path::Path) {
        let (w, h) = (256usize, 256usize);
        let mut px = Vec::with_capacity(w * h * 3);
        let mut seed = 7u32;
        for y in 0..h {
            for x in 0..w {
                seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
                let n = (seed >> 24) as usize % 24;
                px.extend([((x + n) % 256) as u8, ((y + n) % 256) as u8, ((x + y) / 2 % 256) as u8]);
            }
        }
        let mut c = Compress::new(ColorSpace::JCS_RGB);
        c.set_size(w, h);
        c.set_quality(98.0);
        let mut s = c.start_compress(Vec::new()).unwrap();
        s.write_scanlines(&px).unwrap();
        std::fs::write(path, s.finish().unwrap()).unwrap();
    }

    #[test]
    fn serves_events_for_each_file() {
        let dir = std::env::temp_dir().join(format!("jpegmicro-serve-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        photo(&dir.join("a \"quoted\".jpg"));
        std::fs::write(dir.join("broken.jpg"), b"\xFF\xD8\xFF\xE0 truncated").unwrap();

        // Stdin stays open until both files finish, as it does while the app runs.
        let out = Arc::new(Mutex::new(Vec::new()));
        let (reader, mut writer) = std::io::pipe().unwrap();
        std::thread::scope(|s| {
            let o = out.clone();
            s.spawn(move || serve(std::io::BufReader::new(reader), o, true));
            writeln!(writer, "aggressive\t5\t{}\nnonsense\nbalanced\tx\t/a.jpg", dir.display()).unwrap();
            while String::from_utf8_lossy(&out.lock().unwrap()).lines().count() < 6 {
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            drop(writer);
        });
        let text = String::from_utf8(out.lock().unwrap().clone()).unwrap();
        let lines: Vec<&str> = text.lines().collect();

        // Two files: queued, working and finished each; the bad job lines are ignored.
        assert_eq!(lines.len(), 6, "{text}");
        assert!(!text.contains("none"), "{text}");
        assert!(text.contains(r#""name":"a \"quoted\".jpg""#), "{text}");
        assert!(text.contains(r#""event":"done","id":0,"before":"#) && text.contains(r#""pct":"−"#), "{text}");
        assert!(text.contains(r#""event":"failed","id":1,"status":"COULDN'T SHRINK""#), "{text}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn closing_stdin_starts_nothing_new() {
        let out = Arc::new(Mutex::new(Vec::new()));
        serve(format!("aggressive\t5\t{}\n", std::env::temp_dir().join("none.jpg").display()).as_bytes(), out.clone(), true);
        // A missing file adds nothing, and the engine says so.
        assert_eq!(String::from_utf8(out.lock().unwrap().clone()).unwrap(), "{\"event\":\"none\"}\n");
    }

    #[test]
    fn parses_jobs() {
        let (s, p) = parse_job("strict\t12.5\t/x.jpg\t/y", false).unwrap();
        assert_eq!((s.strictness, s.min_saving, p.len()), (Strictness::Strict, 0.125, 2));
        assert!(parse_job("strict\t5", false).is_none());
        assert!(parse_job("loose\t5\t/x.jpg", false).is_none());
        assert_eq!(json("a\"b\\c\nd\u{1}"), r#""a\"b\\c\nd\u0001""#);
    }
}
