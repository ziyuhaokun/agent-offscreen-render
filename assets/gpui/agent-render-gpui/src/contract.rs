//! Pure contract, argument parsing, pixel-diff, hashing, and JSON formatting logic.
//! Kept free of Win32 FFI and GPUI window handles so it can be unit-tested via `cargo test`.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAX_PIXELS: u64 = 60_000_000;
pub const MAX_WAIT_MS: u64 = 10_000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StepSpec {
    pub name: Option<String>,
    pub action: Option<String>,
    pub custom_action: Option<String>,
    pub args: HashMap<String, String>,
    pub at_ms: Vec<u64>,
    pub wait_ms: u64,
    pub capture: bool,
}

#[derive(Clone, Debug)]
pub struct HostArgs {
    pub out_dir: PathBuf,
    pub width: u32,
    pub height: u32,
    pub dpi: u32,
    pub theme: String,
    pub background: String,
    pub config_path: Option<PathBuf>,
    pub element: Option<String>,
    pub tool_version: Option<String>,
    pub window_host: bool,
    pub delay_ms: u64,
    pub source_view_type: Option<String>,
    pub steps: Vec<StepSpec>,
    pub continue_on_error: bool,
}

impl HostArgs {
    pub fn parse() -> Result<Self, String> {
        Self::parse_from(std::env::args().skip(1))
    }

    pub fn parse_from<I>(iter: I) -> Result<Self, String>
    where
        I: IntoIterator<Item = String>,
    {
        let mut args = iter.into_iter();
        let mut out_dir: Option<PathBuf> = None;
        let mut width: u32 = 1280;
        let mut height: u32 = 800;
        let mut dpi: u32 = 96;
        let mut theme = String::from("light");
        let mut background = String::from("auto");
        let mut config_path: Option<PathBuf> = None;
        let mut element: Option<String> = None;
        let mut tool_version: Option<String> = None;
        let mut window_host = false;
        let mut delay_ms: u64 = 250;

        while let Some(flag) = args.next() {
            match flag.as_str() {
                "--out" => out_dir = Some(PathBuf::from(next_val(&mut args, "--out")?)),
                "--width" => width = next_val(&mut args, "--width")?.parse().map_err(|_| "无效的 --width")?,
                "--height" => height = next_val(&mut args, "--height")?.parse().map_err(|_| "无效的 --height")?,
                "--dpi" => dpi = next_val(&mut args, "--dpi")?.parse().map_err(|_| "无效的 --dpi")?,
                "--theme" => theme = next_val(&mut args, "--theme")?,
                "--background" => background = next_val(&mut args, "--background")?,
                "--config" => config_path = Some(PathBuf::from(next_val(&mut args, "--config")?)),
                "--element" => element = Some(next_val(&mut args, "--element")?),
                "--tool-version" => tool_version = Some(next_val(&mut args, "--tool-version")?),
                "--window-host" => window_host = true,
                "--delay-ms" => delay_ms = next_val(&mut args, "--delay-ms")?.parse().map_err(|_| "无效的 --delay-ms")?,
                _ => {}
            }
        }

        let out_dir = out_dir.ok_or_else(|| "缺少必需参数 --out".to_string())?;
        let mut source_view_type = None;
        let mut steps = Vec::new();
        let mut continue_on_error = false;
        if let Some(ref cfg) = config_path {
            if let Ok(raw) = std::fs::read_to_string(cfg) {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) {
                    (source_view_type, continue_on_error, steps) = parse_harness_config(&val);
                }
            }
        }

        Ok(Self {
            out_dir,
            width,
            height,
            dpi,
            theme,
            background,
            config_path,
            element,
            tool_version,
            window_host,
            delay_ms,
            source_view_type,
            steps,
            continue_on_error,
        })
    }
}

fn next_val(args: &mut impl Iterator<Item = String>, flag: &str) -> Result<String, String> {
    args.next().ok_or_else(|| format!("参数 {flag} 缺少值"))
}

pub fn parse_harness_config(val: &serde_json::Value) -> (Option<String>, bool, Vec<StepSpec>) {
    let source_view_type = val
        .get("viewFactory")
        .and_then(|v| v.as_str())
        .or_else(|| val.get("viewType").and_then(|v| v.as_str()))
        .map(|s| s.to_string());
    let continue_on_error = val
        .get("continueOnError")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let mut steps = Vec::new();
    if let Some(arr) = val.get("steps").and_then(|v| v.as_array()) {
        for item in arr {
            steps.push(parse_step_spec(item));
        }
    }
    (source_view_type, continue_on_error, steps)
}

pub fn parse_step_spec(item: &serde_json::Value) -> StepSpec {
    let name = item.get("name").and_then(|v| v.as_str()).map(|s| s.to_string());
    let action = item.get("action").and_then(|v| v.as_str()).map(|s| s.to_string());
    let custom_action = item
        .get("customAction")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let mut args = HashMap::new();
    if let Some(arr) = item.get("args").and_then(|v| v.as_array()) {
        for entry in arr {
            if let Some(k) = entry.get("key").and_then(|v| v.as_str()) {
                let v = entry
                    .get("value")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default();
                args.insert(k.to_string(), v.to_string());
            }
        }
    }
    let at_ms = item
        .get("atMs")
        .and_then(|v| v.as_array())
        .map(|arr| arr.iter().filter_map(|v| v.as_u64()).collect())
        .unwrap_or_default();
    let wait_ms = item
        .get("waitMs")
        .and_then(|v| v.as_u64())
        .unwrap_or(0)
        .min(MAX_WAIT_MS);
    let capture = item
        .get("capture")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);
    StepSpec {
        name,
        action,
        custom_action,
        args,
        at_ms,
        wait_ms,
        capture,
    }
}

#[derive(Clone)]
pub struct CapturedFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

pub fn save_png(path: &Path, frame: &CapturedFrame) -> Result<(), String> {
    image::save_buffer(
        path,
        &frame.rgba,
        frame.width,
        frame.height,
        image::ColorType::Rgba8,
    )
    .map_err(|e| format!("保存 {} 失败：{e}", path.display()))
}

pub fn changed_bounds_json(prev: &CapturedFrame, curr: &CapturedFrame, scale: f32) -> serde_json::Value {
    let scale_f = if scale > 0.0 { scale as f64 } else { 1.0 };
    if prev.width != curr.width || prev.height != curr.height {
        return serde_json::json!([
            0.0,
            0.0,
            round1(curr.width as f64 / scale_f),
            round1(curr.height as f64 / scale_f)
        ]);
    }
    let w = curr.width as usize;
    let h = curr.height as usize;
    let mut min_x = w;
    let mut min_y = h;
    let mut max_x = 0usize;
    let mut max_y = 0usize;
    let mut changed = false;
    for y in 0..h {
        let row = y * w * 4;
        for x in 0..w {
            let off = row + x * 4;
            if prev.rgba[off..off + 4] != curr.rgba[off..off + 4] {
                changed = true;
                if x < min_x { min_x = x; }
                if x > max_x { max_x = x; }
                if y < min_y { min_y = y; }
                if y > max_y { max_y = y; }
            }
        }
    }
    if !changed {
        return serde_json::Value::Null;
    }
    serde_json::json!([
        round1(min_x as f64 / scale_f),
        round1(min_y as f64 / scale_f),
        round1((max_x - min_x + 1) as f64 / scale_f),
        round1((max_y - min_y + 1) as f64 / scale_f)
    ])
}

pub fn make_step_json(
    index: usize,
    name: &str,
    action: Option<&str>,
    status: &str,
    error: Option<&str>,
    snapshot: serde_json::Value,
    changed_bounds_dip: serde_json::Value,
    frames: Vec<serde_json::Value>,
) -> serde_json::Value {
    serde_json::json!({
        "index": index,
        "name": name,
        "action": action,
        "status": status,
        "error": error,
        "snapshot": snapshot,
        "changedBoundsDip": changed_bounds_dip,
        "bindingIssueCount": 0,
        "bindingIssues": [],
        "layoutIssueCount": 0,
        "frames": frames,
        "dialogs": [],
        "warnings": []
    })
}

pub fn sanitize_dir_segment(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    for ch in name.chars() {
        if ch.is_alphanumeric() || ch == '-' || ch == '_' {
            out.push(ch);
        } else {
            out.push('-');
        }
    }
    let trimmed = out.trim_matches('-');
    if trimmed.is_empty() {
        "step".to_string()
    } else {
        trimmed.chars().take(48).collect()
    }
}

pub fn resolve_background(value: &str, theme: &str) -> (String, String) {
    if value.eq_ignore_ascii_case("transparent") {
        return ("transparent".into(), "transparent".into());
    }
    if value.eq_ignore_ascii_case("auto") {
        return if theme.eq_ignore_ascii_case("dark") {
            ("#1E1E1E".into(), "theme-fallback".into())
        } else {
            ("#FFFFFF".into(), "theme-fallback".into())
        };
    }
    (value.to_uppercase(), "explicit".into())
}

pub fn round1(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

pub fn utc_iso8601_now() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    format_utc_iso8601(secs)
}

pub fn format_utc_iso8601(secs: u64) -> String {
    // Civil date from Unix epoch days (Howard Hinnant's algorithm).
    let days = (secs / 86400) as i64;
    let rem = secs % 86400;
    let hour = rem / 3600;
    let min = (rem % 3600) / 60;
    let sec = rem % 60;
    let z = days + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = (z - era * 146097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y:04}-{m:02}-{d:02}T{hour:02}:{min:02}:{sec:02}Z")
}

/// Minimal dependency-free SHA-256 for manifest integrity hashing.
pub fn sha256_bytes(data: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64) * 8;
    let mut padded = data.to_vec();
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0);
    }
    padded.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([chunk[4 * i], chunk[4 * i + 1], chunk[4 * i + 2], chunk[4 * i + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh.wrapping_add(s1).wrapping_add(ch).wrapping_add(K[i]).wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        for (slot, delta) in h.iter_mut().zip([a, b, c, d, e, f, g, hh]) {
            *slot = slot.wrapping_add(delta);
        }
    }
    let mut out = String::with_capacity(64);
    for word in h {
        use std::fmt::Write;
        let _ = write!(&mut out, "{word:08x}");
    }
    out
}

pub fn sha256_file(path: &Path) -> Result<String, String> {
    let data = std::fs::read(path).map_err(|e| format!("读取快照计算 SHA-256 失败：{e}"))?;
    Ok(sha256_bytes(&data))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_matches_nist_vectors() {
        assert_eq!(
            sha256_bytes(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_bytes(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn utc_iso8601_formats_known_epochs() {
        assert_eq!(format_utc_iso8601(0), "1970-01-01T00:00:00Z");
        assert_eq!(format_utc_iso8601(1700000000), "2023-11-14T22:13:20Z");
    }

    #[test]
    fn resolve_background_handles_auto_transparent_and_explicit() {
        assert_eq!(resolve_background("auto", "dark"), ("#1E1E1E".into(), "theme-fallback".into()));
        assert_eq!(resolve_background("auto", "light"), ("#FFFFFF".into(), "theme-fallback".into()));
        assert_eq!(resolve_background("transparent", "dark"), ("transparent".into(), "transparent".into()));
        assert_eq!(resolve_background("#aabbcc", "light"), ("#AABBCC".into(), "explicit".into()));
    }

    #[test]
    fn sanitize_dir_segment_strips_invalid_chars_and_falls_back() {
        assert_eq!(sanitize_dir_segment("dark -> light!"), "dark----light");
        assert_eq!(sanitize_dir_segment("///"), "step");
        assert_eq!(sanitize_dir_segment("切换主题_01"), "切换主题_01");
    }

    #[test]
    fn parse_args_and_harness_steps() {
        let args = HostArgs::parse_from([
            "--out", "out_dir", "--width", "800", "--height", "600", "--theme", "dark", "--delay-ms", "100",
        ].into_iter().map(String::from)).unwrap();
        assert_eq!(args.width, 800);
        assert_eq!(args.height, 600);
        assert_eq!(args.theme, "dark");
        assert_eq!(args.delay_ms, 100);

        let cfg = serde_json::json!({
            "viewFactory": "my_crate::preview::main",
            "continueOnError": true,
            "steps": [
                { "name": "toggle", "action": "custom", "customAction": "toggle_theme", "args": [{"key": "x", "value": "10"}], "capture": false },
                { "name": "rec", "action": "animate", "atMs": [0, 50, 100], "waitMs": 999999 }
            ]
        });
        let (view, cont, steps) = parse_harness_config(&cfg);
        assert_eq!(view.as_deref(), Some("my_crate::preview::main"));
        assert!(cont);
        assert_eq!(steps.len(), 2);
        assert!(!steps[0].capture);
        assert_eq!(steps[0].args.get("x").map(String::as_str), Some("10"));
        assert_eq!(steps[1].at_ms, vec![0, 50, 100]);
        assert_eq!(steps[1].wait_ms, MAX_WAIT_MS);
    }

    #[test]
    fn changed_bounds_computes_dip_rect_and_null_when_identical() {
        let a = CapturedFrame { width: 4, height: 4, rgba: vec![0u8; 4 * 4 * 4] };
        assert_eq!(changed_bounds_json(&a, &a, 2.0), serde_json::Value::Null);

        let mut b = a.clone();
        // Flip pixels at (2, 1) and (3, 2) -> px rect [2, 1, 2, 2], at scale 2.0 -> DIP [1.0, 0.5, 1.0, 1.0]
        b.rgba[(1 * 4 + 2) * 4] = 255;
        b.rgba[(2 * 4 + 3) * 4] = 255;
        assert_eq!(changed_bounds_json(&a, &b, 2.0), serde_json::json!([1.0, 0.5, 1.0, 1.0]));
    }
}
