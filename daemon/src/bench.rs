//! Host-only micro-benchmarks for `tools/bench/host-bench.sh`. Every test is
//! `#[ignore]`d, so `cargo test` never runs them; the script runs them with
//! `--ignored bench_`. Each prints `BENCH <name> <n> <min> <p50> <p95> <mad>`
//! in microseconds per iteration. Nothing here is product code.

use std::hint::black_box;
use std::time::Instant;

use crate::keymap::bench_hooks::{
    compile_final_keymap, keycap_facts, modifier_masks, parse_keycodes,
};
use crate::keymap::{InstalledKeymap, XkbConfig};
use crate::protocol;

const SAMPLES: usize = 40;
const WARMUP: usize = 3;
/// A sample batches iterations until it lasts at least this long, so fast
/// paths are not lost in timer granularity.
const TARGET_NS: u128 = 2_000_000;

fn report(name: &str, mut per_iter_us: Vec<f64>) {
    per_iter_us.sort_by(|a, b| a.total_cmp(b));
    let n = per_iter_us.len();
    let q = |p: f64| per_iter_us[(((n - 1) as f64) * p).round() as usize];
    let p50 = q(0.5);
    let mut dev: Vec<f64> = per_iter_us.iter().map(|v| (v - p50).abs()).collect();
    dev.sort_by(|a, b| a.total_cmp(b));
    let mad = dev[(n - 1) / 2];
    println!("BENCH {name} {n} {:.3} {p50:.3} {:.3} {mad:.3}", per_iter_us[0], q(0.95));
}

fn measure<R>(name: &str, mut work: impl FnMut() -> R) {
    for _ in 0..WARMUP {
        black_box(work());
    }
    // Calibrate the batch size once.
    let mut batch = 1usize;
    loop {
        let start = Instant::now();
        for _ in 0..batch {
            black_box(work());
        }
        if start.elapsed().as_nanos() >= TARGET_NS || batch >= 1 << 20 {
            break;
        }
        batch *= 2;
    }
    let mut samples = Vec::with_capacity(SAMPLES);
    for _ in 0..SAMPLES {
        let start = Instant::now();
        for _ in 0..batch {
            black_box(work());
        }
        samples.push(start.elapsed().as_nanos() as f64 / 1000.0 / batch as f64);
    }
    report(name, samples);
}

fn config(layouts: &str) -> XkbConfig {
    XkbConfig { layouts: layouts.into(), ..XkbConfig::default() }
}

/// The layouts a case needs, or a stderr note and `None` when this host's xkb
/// data lacks one.
fn available(layouts: &str) -> Option<XkbConfig> {
    let config = config(layouts);
    if compile_final_keymap(&config, None).is_none() {
        eprintln!("bench: skipping {layouts}: xkb data not available on this host");
        return None;
    }
    Some(config)
}

const CASES: [(&str, &str); 3] =
    [("us", "us"), ("us_ua", "us,ua"), ("us_ua_de", "us,ua,de")];

#[test]
#[ignore]
fn bench_keymap_compile() {
    for (label, layouts) in CASES {
        let Some(config) = available(layouts) else { continue };
        measure(&format!("keymap_compile_{label}"), || InstalledKeymap::compile(&config, None));
    }
}

#[test]
#[ignore]
fn bench_keymap_stages() {
    for (label, layouts) in CASES {
        let Some(config) = available(layouts) else { continue };
        measure(&format!("keymap_final_{label}"), || compile_final_keymap(&config, None));
        let (text, compiled) = compile_final_keymap(&config, None).unwrap();
        let codes = parse_keycodes(&text);
        measure(&format!("keycap_facts_{label}"), || keycap_facts(&compiled));
        measure(&format!("modifier_masks_{label}"), || modifier_masks(&compiled, &codes));
        measure(&format!("parse_keycodes_{label}"), || parse_keycodes(&text));
        // The wire form of a caps reply for group 0, every position.
        let facts = keycap_facts(&compiled);
        measure(&format!("caps_reply_{label}"), || protocol::caps_reply(1, &facts, 0, &[]));
    }
}

#[test]
#[ignore]
fn bench_protocol_parse() {
    let lines = [
        ("configure", "configure\tevdev\tpc105\tus,ua,de\t\tgrp:alt_shift_toggle\t\t0"),
        ("tap", "tap 30"),
        ("caps", "caps 0 AE01 AE02 AD01 AC01 AB01"),
        ("mods", "mods 5"),
    ];
    for (label, line) in lines {
        measure(&format!("protocol_parse_{label}"), || protocol::parse(line));
    }
    measure("protocol_parse_hello", || protocol::parse_hello("hello 2"));
    measure("protocol_parse_seat", || protocol::parse_seat("switch\tkeyboard-1\t1"));
}
