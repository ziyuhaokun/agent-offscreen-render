//! GPUI offscreen render host runtime for `agent-render`.
//!
//! Implements the same CLI and output contract as the .NET hosts (WPF / Avalonia / WinForms):
//! - CLI: `--out <dir> --width <dip> --height <dip> --dpi <dpi> --theme <light|dark>
//!         --background <auto|transparent|#RRGGBB> [--config <harness.json>]
//!         [--element <name>] [--tool-version <ver>] [--window-host] [--delay-ms <ms>]`
//! - Outputs: `snapshot.png`, `manifest.json`, `layout.json`, `binding-errors.txt`,
//!            `binding-errors.json`, and `error.txt` on failure.
//! - Exit codes: 0 = ok, 1 = failed, 3 = unsupported steps.

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use gpui::{
    App, Application, AssetSource, Bounds, Entity, Render, Window, WindowBounds, WindowKind,
    WindowOptions, point, px, size,
};

const MAX_PIXELS: u64 = 60_000_000;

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
}

impl HostArgs {
    pub fn parse() -> Result<Self, String> {
        let mut args = std::env::args().skip(1);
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
        if let Some(ref cfg) = config_path {
            if let Ok(raw) = std::fs::read_to_string(cfg) {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) {
                    source_view_type = val
                        .get("viewFactory")
                        .and_then(|v| v.as_str())
                        .or_else(|| val.get("viewType").and_then(|v| v.as_str()))
                        .map(|s| s.to_string());
                    if let Some(steps) = val.get("steps").and_then(|v| v.as_array()) {
                        if !steps.is_empty() {
                            write_failure(&out_dir, "GPUI 宿主本期不支持交互步骤（steps），请去掉 steps 后再渲染。", 3);
                            std::process::exit(3);
                        }
                    }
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
        })
    }
}

fn next_val(args: &mut impl Iterator<Item = String>, flag: &str) -> Result<String, String> {
    args.next().ok_or_else(|| format!("参数 {flag} 缺少值"))
}

/// Run the GPUI host with a custom `AssetSource`.
/// The factory returns the window's direct root `Entity<V>` so frameworks like `gpui_component::Root`
/// remain the true top-level window root.
pub fn run_with_assets<A, V, F>(assets: A, factory: F) -> !
where
    A: AssetSource + 'static,
    V: Render + 'static,
    F: FnOnce(&str, &mut Window, &mut App) -> Entity<V> + 'static,
{
    run_app(Application::new().with_assets(assets), factory)
}

/// Run the GPUI host without a custom `AssetSource`.
pub fn run<V, F>(factory: F) -> !
where
    V: Render + 'static,
    F: FnOnce(&str, &mut Window, &mut App) -> Entity<V> + 'static,
{
    run_app(Application::new(), factory)
}

fn run_app<V, F>(app: Application, factory: F) -> !
where
    V: Render + 'static,
    F: FnOnce(&str, &mut Window, &mut App) -> Entity<V> + 'static,
{
    let args = match HostArgs::parse() {
        Ok(a) => a,
        Err(e) => {
            eprintln!("{e}");
            std::process::exit(1);
        }
    };

    let _ = std::fs::create_dir_all(&args.out_dir);

    // Install panic hook so any panic inside the business view writes error.txt cleanly.
    let panic_out = args.out_dir.clone();
    std::panic::set_hook(Box::new(move |info| {
        let msg = format!("GPUI 宿主发生 panic：{info}");
        write_failure(&panic_out, &msg, 1);
    }));

    if args.window_host {
        write_failure(
            &args.out_dir,
            "GPUI 宿主默认使用屏外窗口渲染，不支持显式 --window-host 标志。",
            1,
        );
        std::process::exit(1);
    }

    if let Some(ref el) = args.element {
        write_failure(
            &args.out_dir,
            &format!("GPUI 宿主本期不支持按元素裁剪（--element {el}），请去掉 element 参数后渲染整页。"),
            1,
        );
        std::process::exit(1);
    }

    let (bg_label, bg_source) = resolve_background(&args.background, &args.theme);

    app.run(move |cx: &mut App| {
        let req_w = args.width as f32;
        let req_h = args.height as f32;
        let out_on_err = args.out_dir.clone();
        let bounds = Bounds::new(point(px(-32000.0), px(-32000.0)), size(px(req_w), px(req_h)));

        let open_res = cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                kind: WindowKind::PopUp,
                focus: false,
                show: true,
                titlebar: None,
                is_resizable: false,
                is_minimizable: false,
                ..Default::default()
            },
            move |window, cx| {
                // Ensure client viewport matches requested DIP size even when opened offscreen
                // across mixed-DPI displays.
                window.resize(size(px(req_w), px(req_h)));
                let root = factory(&args.theme, window, cx);
                schedule_capture(window, cx, args.clone(), bg_label, bg_source);
                root
            },
        );

        if let Err(e) = open_res {
            write_failure(&out_on_err, &format!("打开 GPUI 离屏窗口失败：{e}"), 1);
            std::process::exit(1);
        }
    });

    std::process::exit(0);
}

fn schedule_capture(
    window: &mut Window,
    _cx: &mut App,
    args: HostArgs,
    bg_label: String,
    bg_source: String,
) {
    // Wait 3 animation frames so layout, text shaping, image/SVG loading and D3D11 present settle,
    // then wait a short timer for DWM to latch the DirectComposition surface.
    let delay = Duration::from_millis(args.delay_ms);
    window.on_next_frame(move |window, _cx| {
        window.refresh();
        window.on_next_frame(move |window, _cx| {
            window.refresh();
            window.on_next_frame(move |window, cx| {
                window
                    .spawn(cx, async move |cx| {
                        cx.background_executor().timer(delay).await;
                        let outcome = cx.update(|window, _| {
                            capture_and_write(window, &args, &bg_label, &bg_source)
                        });
                        let exit_code = match outcome {
                            Ok(Ok(())) => 0,
                            Ok(Err(e)) => {
                                write_failure(&args.out_dir, &e, 1);
                                1
                            }
                            Err(e) => {
                                write_failure(&args.out_dir, &format!("更新窗口上下文失败：{e}"), 1);
                                1
                            }
                        };
                        println!("{} (exit={exit_code})", args.out_dir.display());
                        std::process::exit(exit_code);
                    })
                    .detach();
            });
        });
    });
}

#[cfg(windows)]
fn capture_and_write(
    window: &Window,
    args: &HostArgs,
    bg_label: &str,
    bg_source: &str,
) -> Result<(), String> {
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    use windows::Win32::Foundation::{HWND, RECT};
    use windows::Win32::Graphics::Gdi::*;
    use windows::Win32::Storage::Xps::{PrintWindow, PRINT_WINDOW_FLAGS};
    use windows::Win32::UI::WindowsAndMessaging::GetClientRect;

    let handle = HasWindowHandle::window_handle(window)
        .map_err(|e| format!("取不到 Win32 窗口句柄：{e}"))?;
    let RawWindowHandle::Win32(h) = handle.as_raw() else {
        return Err("当前窗口不是 Win32 HWND".into());
    };
    let hwnd = HWND(h.hwnd.get() as *mut _);

    let (w, h, mut buf) = unsafe {
        let mut rect = RECT::default();
        GetClientRect(hwnd, &mut rect).map_err(|e| format!("GetClientRect 失败：{e}"))?;
        let (w, h) = (rect.right - rect.left, rect.bottom - rect.top);
        if w <= 0 || h <= 0 {
            return Err(format!("窗口客户区尺寸为 0（{w}x{h}）"));
        }
        if (w as u64) * (h as u64) > MAX_PIXELS {
            return Err(format!("截图超过 6000 万像素上限（{w}x{h}）"));
        }

        let screen = GetDC(None);
        let dc = CreateCompatibleDC(Some(screen));
        let bmp = CreateCompatibleBitmap(screen, w, h);
        let old = SelectObject(dc, bmp.into());
        // PW_CLIENTONLY (1) | PW_RENDERFULLCONTENT (2) captures DirectComposition / D3D11 content.
        let ok = PrintWindow(hwnd, dc, PRINT_WINDOW_FLAGS(3)).as_bool();

        let mut bi = BITMAPINFO::default();
        bi.bmiHeader = BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: w,
            biHeight: -h,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        };
        let mut buf = vec![0u8; (w as usize) * (h as usize) * 4];
        let lines = GetDIBits(
            dc,
            bmp,
            0,
            h as u32,
            Some(buf.as_mut_ptr() as *mut _),
            &mut bi,
            DIB_RGB_COLORS,
        );
        SelectObject(dc, old);
        let _ = DeleteObject(bmp.into());
        let _ = DeleteDC(dc);
        ReleaseDC(None, screen);

        if !ok {
            return Err("PrintWindow(PW_CLIENTONLY | PW_RENDERFULLCONTENT) 失败（需要交互式桌面会话）".into());
        }
        if lines == 0 {
            return Err("GetDIBits 读取像素失败".into());
        }
        (w as u32, h as u32, buf)
    };

    // BGRA -> RGBA, set opaque alpha, detect all-black failure.
    let mut nonblank = false;
    for px in buf.chunks_exact_mut(4) {
        px.swap(0, 2);
        px[3] = 255;
        if px[0] != 0 || px[1] != 0 || px[2] != 0 {
            nonblank = true;
        }
    }
    if !nonblank {
        return Err("截图全黑：窗口可能尚未完成首帧绘制，或当前无交互式桌面会话。".into());
    }

    std::fs::create_dir_all(&args.out_dir).map_err(|e| e.to_string())?;
    let png_path = args.out_dir.join("snapshot.png");
    image::save_buffer(&png_path, &buf, w, h, image::ColorType::Rgba8)
        .map_err(|e| format!("保存 snapshot.png 失败：{e}"))?;

    let sha256 = sha256_file(&png_path)?;
    let vp = window.viewport_size();
    let actual_w = f32::from(vp.width) as f64;
    let actual_h = f32::from(vp.height) as f64;
    let scale = window.scale_factor();

    let layout = serde_json::json!({
        "viewport": [0.0, 0.0, round1(actual_w), round1(actual_h)],
        "nodeCount": 0,
        "nodesTruncated": false,
        "issueCount": 0,
        "issues": [],
        "nodes": []
    });
    std::fs::write(args.out_dir.join("layout.json"), serde_json::to_string_pretty(&layout).unwrap())
        .map_err(|e| e.to_string())?;

    let mut warnings: Vec<String> = Vec::new();
    if args.dpi != 96 {
        warnings.push(format!(
            "GPUI 宿主使用窗口所在显示器的系统缩放（scaleFactor={scale:.2}），请求的 {} DPI 不会强制重算布局。",
            args.dpi
        ));
    }
    let warning = if warnings.is_empty() {
        serde_json::Value::Null
    } else {
        serde_json::Value::String(warnings.join(" "))
    };

    let manifest = serde_json::json!({
        "stack": "gpui",
        "generatedAt": utc_iso8601_now(),
        "toolVersion": args.tool_version,
        "mode": "offscreen-window",
        "sourceViewType": args.source_view_type.as_deref().unwrap_or("ViewFactory"),
        "theme": args.theme,
        "widthDip": args.width,
        "heightDip": args.height,
        "pixelWidth": w,
        "pixelHeight": h,
        "dpi": args.dpi,
        "scaleFactor": scale,
        "actualWidthDip": round1(actual_w),
        "actualHeightDip": round1(actual_h),
        "background": bg_label,
        "backgroundSource": bg_source,
        "bindingTraceVerified": serde_json::Value::Null,
        "layoutIssueCount": 0,
        "layoutReportError": serde_json::Value::Null,
        "element": serde_json::Value::Null,
        "elementRectDip": serde_json::Value::Null,
        "elementImage": serde_json::Value::Null,
        "elementError": serde_json::Value::Null,
        "image": "snapshot.png",
        "sha256": sha256,
        "targetFramework": serde_json::Value::Null,
        "runtime": format!("Rust / GPUI 0.2.2 ({})", std::env::consts::ARCH),
        "processArchitecture": std::env::consts::ARCH,
        "machineName": std::env::var("COMPUTERNAME").unwrap_or_default(),
        "warning": warning,
        "note": "GPUI offscreen PopUp snapshot via PrintWindow; Rust UI is compile-time typed so runtime binding trace is not applicable.",
        "bindingWarningOrErrorCount": 0,
        "exitCode": 0
    });

    std::fs::write(args.out_dir.join("binding-errors.txt"), "").map_err(|e| e.to_string())?;
    std::fs::write(args.out_dir.join("binding-errors.json"), "[]").map_err(|e| e.to_string())?;
    std::fs::write(
        args.out_dir.join("manifest.json"),
        serde_json::to_string_pretty(&manifest).unwrap(),
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

#[cfg(not(windows))]
fn capture_and_write(
    _: &Window,
    _: &HostArgs,
    _: &str,
    _: &str,
) -> Result<(), String> {
    Err("GPUI 宿主当前仅支持 Windows。".into())
}

fn write_failure(out_dir: &Path, message: &str, exit_code: i32) {
    let _ = std::fs::create_dir_all(out_dir);
    let _ = std::fs::write(out_dir.join("error.txt"), message);
    let _ = std::fs::write(out_dir.join("binding-errors.txt"), "");
    let _ = std::fs::write(out_dir.join("binding-errors.json"), "[]");
    eprintln!("{message}");
    println!("{} (exit={exit_code})", out_dir.display());
}

fn resolve_background(value: &str, theme: &str) -> (String, String) {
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

fn round1(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

fn utc_iso8601_now() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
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
fn sha256_file(path: &Path) -> Result<String, String> {
    let data = std::fs::read(path).map_err(|e| format!("读取快照计算 SHA-256 失败：{e}"))?;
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
    let mut padded = data;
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
    Ok(out)
}
