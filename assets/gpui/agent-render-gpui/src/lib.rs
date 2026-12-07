//! GPUI offscreen render host runtime for `agent-render`.
//!
//! Implements the same CLI and output contract as the .NET hosts (WPF / Avalonia / WinForms):
//! - CLI: `--out <dir> --width <dip> --height <dip> --dpi <dpi> --theme <light|dark>
//!         --background <auto|transparent|#RRGGBB> [--config <harness.json>]
//!         [--element <name>] [--tool-version <ver>] [--window-host] [--delay-ms <ms>]`
//! - Outputs: `snapshot.png`, `manifest.json`, `layout.json`, `binding-errors.txt`,
//!            `binding-errors.json`, optional `steps.json` + `steps/<step>/`, and `error.txt` on failure.
//! - Exit codes: 0 = ok, 1 = failed, 3 = step failed.

mod capture;
mod contract;

use std::collections::HashMap;
use std::marker::PhantomData;
use std::path::Path;
use std::time::{Duration, Instant};

use gpui::{
    App, Application, AssetSource, Bounds, Entity, Render, Window, WindowBounds, WindowKind,
    WindowOptions, point, px, size,
};

pub use contract::{HostArgs, StepSpec};
use contract::{
    CapturedFrame, changed_bounds_json, make_step_json, resolve_background, round1,
    sanitize_dir_segment, save_png, sha256_file, utc_iso8601_now,
};

type DefaultStepHandler<V> =
    fn(&Entity<V>, &str, &HashMap<String, String>, &mut Window, &mut App) -> Result<(), String>;

/// Configurable GPUI offscreen render host entry point.
/// Replaces combinatorial `run_*` permutations with a single chainable interface:
/// `Host::new(factory).with_assets(assets).with_steps(run_step).run()`.
pub struct Host<V, F, S = DefaultStepHandler<V>> {
    app: Application,
    factory: F,
    step_handler: Option<S>,
    _marker: PhantomData<V>,
}

impl<V, F> Host<V, F, DefaultStepHandler<V>>
where
    V: Render + 'static,
    F: FnOnce(&str, &mut Window, &mut App) -> Entity<V> + 'static,
{
    pub fn new(factory: F) -> Self {
        Self {
            app: Application::new(),
            factory,
            step_handler: None,
            _marker: PhantomData,
        }
    }
}

impl<V, F, S> Host<V, F, S>
where
    V: Render + 'static,
    F: FnOnce(&str, &mut Window, &mut App) -> Entity<V> + 'static,
    S: FnMut(&Entity<V>, &str, &HashMap<String, String>, &mut Window, &mut App) -> Result<(), String>
        + 'static,
{
    pub fn with_assets<A: AssetSource + 'static>(mut self, assets: A) -> Self {
        self.app = Application::new().with_assets(assets);
        self
    }

    pub fn with_steps<S2>(self, step_handler: S2) -> Host<V, F, S2>
    where
        S2: FnMut(&Entity<V>, &str, &HashMap<String, String>, &mut Window, &mut App) -> Result<(), String>
            + 'static,
    {
        Host {
            app: self.app,
            factory: self.factory,
            step_handler: Some(step_handler),
            _marker: PhantomData,
        }
    }

    pub fn run(self) -> ! {
        run_app(self.app, self.factory, self.step_handler)
    }
}

fn run_app<V, F, S>(app: Application, factory: F, step_handler: Option<S>) -> !
where
    V: Render + 'static,
    F: FnOnce(&str, &mut Window, &mut App) -> Entity<V> + 'static,
    S: FnMut(&Entity<V>, &str, &HashMap<String, String>, &mut Window, &mut App) -> Result<(), String>
        + 'static,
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
                schedule_capture(window, cx, root.clone(), args.clone(), bg_label, bg_source, step_handler);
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

fn schedule_capture<V, S>(
    window: &mut Window,
    _cx: &mut App,
    root: Entity<V>,
    args: HostArgs,
    bg_label: String,
    bg_source: String,
    mut step_handler: Option<S>,
) where
    V: Render + 'static,
    S: FnMut(&Entity<V>, &str, &HashMap<String, String>, &mut Window, &mut App) -> Result<(), String>
        + 'static,
{
    let delay = Duration::from_millis(args.delay_ms);
    window.on_next_frame(move |window, _cx| {
        window.refresh();
        window.on_next_frame(move |window, _cx| {
            window.refresh();
            window.on_next_frame(move |window, cx| {
                window
                    .spawn(cx, async move |cx| {
                        cx.background_executor().timer(delay).await;
                        let initial = cx.update(|window, _| {
                            capture_and_write_initial(window, &args, &bg_label, &bg_source)
                        });
                        let (mut prev_frame, scale) = match initial {
                            Ok(Ok(pair)) => pair,
                            Ok(Err(e)) => {
                                write_failure(&args.out_dir, &e, 1);
                                std::process::exit(1);
                            }
                            Err(e) => {
                                write_failure(&args.out_dir, &format!("更新窗口上下文失败：{e}"), 1);
                                std::process::exit(1);
                            }
                        };

                        if args.steps.is_empty() {
                            println!("{} (exit=0)", args.out_dir.display());
                            std::process::exit(0);
                        }

                        let mut results: Vec<serde_json::Value> = Vec::with_capacity(args.steps.len());
                        let mut any_failed = false;

                        for (idx, step) in args.steps.iter().enumerate() {
                            let step_num = idx + 1;
                            let step_name = step
                                .name
                                .clone()
                                .unwrap_or_else(|| format!("step-{step_num}"));
                            let action_label = step.action.as_deref();

                            if any_failed && !args.continue_on_error {
                                results.push(make_step_json(
                                    step_num, &step_name, action_label, "skipped", None,
                                    serde_json::Value::Null, serde_json::Value::Null, Vec::new(),
                                ));
                                continue;
                            }

                            let step_dir = args
                                .out_dir
                                .join("steps")
                                .join(format!("{step_num:02}-{}", sanitize_dir_segment(&step_name)));

                            let entry = match action_label {
                                Some("custom") => {
                                    let custom_action = step.custom_action.as_deref().unwrap_or("");
                                    let action_res = cx.update(|window, app| {
                                        let res = match step_handler.as_mut() {
                                            Some(handler) => handler(&root, custom_action, &step.args, window, app),
                                            None => Err("未注册 GPUI custom 步骤处理器：请使用 -FactoryFile 提供实现 pub fn run_step 的 view_factory.rs。".into()),
                                        };
                                        window.refresh();
                                        res
                                    });
                                    if step.capture || step.wait_ms > 0 {
                                        cx.background_executor().timer(Duration::from_millis(30)).await;
                                        let _ = cx.update(|window, _| window.refresh());
                                        let settle_ms = if step.capture { step.wait_ms.max(50) } else { step.wait_ms };
                                        cx.background_executor().timer(Duration::from_millis(settle_ms)).await;
                                    }
                                    match action_res {
                                        Ok(Ok(())) => capture_single_step(cx, step_num, &step_name, action_label, &step_dir, step.capture, &mut prev_frame, scale, &mut any_failed),
                                        Ok(Err(msg)) => {
                                            any_failed = true;
                                            let fail_snap = capture_failure_snapshot(cx, &step_dir);
                                            make_step_json(step_num, &step_name, action_label, "failed", Some(&msg), fail_snap, serde_json::Value::Null, Vec::new())
                                        }
                                        Err(e) => {
                                            any_failed = true;
                                            let msg = format!("更新窗口上下文失败：{e}");
                                            make_step_json(step_num, &step_name, action_label, "failed", Some(&msg), serde_json::Value::Null, serde_json::Value::Null, Vec::new())
                                        }
                                    }
                                }
                                Some("animate") => {
                                    run_animate_step(cx, step_num, &step_name, step, &step_dir, &mut prev_frame, scale, &mut any_failed).await
                                }
                                None => {
                                    if step.wait_ms > 0 {
                                        cx.background_executor().timer(Duration::from_millis(step.wait_ms)).await;
                                    }
                                    let _ = cx.update(|window, _| window.refresh());
                                    capture_single_step(cx, step_num, &step_name, None, &step_dir, step.capture, &mut prev_frame, scale, &mut any_failed)
                                }
                                Some(other) => {
                                    any_failed = true;
                                    let msg = format!("GPUI 宿主不支持动作 '{other}'（支持 animate、custom 及无动作延时截图步骤）。");
                                    let fail_snap = capture_failure_snapshot(cx, &step_dir);
                                    make_step_json(step_num, &step_name, Some(other), "failed", Some(&msg), fail_snap, serde_json::Value::Null, Vec::new())
                                }
                            };
                            results.push(entry);
                        }

                        if let Err(e) = std::fs::write(
                            args.out_dir.join("steps.json"),
                            serde_json::to_string_pretty(&results).unwrap(),
                        ) {
                            write_failure(&args.out_dir, &format!("写入 steps.json 失败：{e}"), 1);
                            std::process::exit(1);
                        }

                        let exit_code = if any_failed { 3 } else { 0 };
                        println!("{} (exit={exit_code})", args.out_dir.display());
                        std::process::exit(exit_code);
                    })
                    .detach();
            });
        });
    });
}

fn capture_single_step(
    cx: &mut gpui::AsyncWindowContext,
    step_num: usize,
    step_name: &str,
    action_label: Option<&str>,
    step_dir: &Path,
    should_capture: bool,
    prev_frame: &mut CapturedFrame,
    scale: f32,
    any_failed: &mut bool,
) -> serde_json::Value {
    if !should_capture {
        return make_step_json(
            step_num, step_name, action_label, "ok", None,
            serde_json::Value::Null, serde_json::Value::Null, Vec::new(),
        );
    }
    let res = match cx.update(|window, _| capture::capture_window(window)) {
        Ok(Ok(frame)) => std::fs::create_dir_all(step_dir)
            .map_err(|e| format!("创建步骤目录失败：{e}"))
            .and_then(|()| {
                let snap_path = step_dir.join("snapshot.png");
                save_png(&snap_path, &frame)?;
                let changed = changed_bounds_json(prev_frame, &frame, scale);
                *prev_frame = frame;
                Ok((serde_json::Value::String(snap_path.to_string_lossy().into_owned()), changed))
            }),
        Ok(Err(e)) => Err(e),
        Err(e) => Err(format!("更新窗口上下文失败：{e}")),
    };
    match res {
        Ok((snap_val, changed_val)) => make_step_json(step_num, step_name, action_label, "ok", None, snap_val, changed_val, Vec::new()),
        Err(err_msg) => {
            *any_failed = true;
            make_step_json(step_num, step_name, action_label, "failed", Some(&err_msg), serde_json::Value::Null, serde_json::Value::Null, Vec::new())
        }
    }
}

async fn run_animate_step(
    cx: &mut gpui::AsyncWindowContext,
    step_num: usize,
    step_name: &str,
    step: &StepSpec,
    step_dir: &Path,
    prev_frame: &mut CapturedFrame,
    scale: f32,
    any_failed: &mut bool,
) -> serde_json::Value {
    if step.at_ms.is_empty() {
        *any_failed = true;
        return make_step_json(step_num, step_name, Some("animate"), "failed", Some("animate 步骤缺少 atMs 采样时刻。"), serde_json::Value::Null, serde_json::Value::Null, Vec::new());
    }
    if let Err(e) = std::fs::create_dir_all(step_dir) {
        *any_failed = true;
        let msg = format!("创建步骤目录失败：{e}");
        return make_step_json(step_num, step_name, Some("animate"), "failed", Some(&msg), serde_json::Value::Null, serde_json::Value::Null, Vec::new());
    }

    let start = Instant::now();
    let mut raw_frames: Vec<(usize, u64, CapturedFrame)> = Vec::with_capacity(step.at_ms.len());
    let mut step_err: Option<String> = None;

    // Buffer raw frames in memory during real-time sampling so PNG encoding
    // never starves the GPUI paint loop (especially in debug builds).
    for (frame_idx, &target_ms) in step.at_ms.iter().enumerate() {
        let _ = cx.update(|window, _| window.refresh());
        let elapsed = start.elapsed();
        let target = Duration::from_millis(target_ms);
        let wait = if target > elapsed { target - elapsed } else { Duration::from_millis(16) };
        cx.background_executor().timer(wait).await;

        match cx.update(|window, _| capture::capture_window(window)) {
            Ok(Ok(frame)) => raw_frames.push((frame_idx, target_ms, frame)),
            Ok(Err(e)) => { step_err = Some(e); break; }
            Err(e) => { step_err = Some(format!("更新窗口上下文失败：{e}")); break; }
        }
    }

    let mut frames_json: Vec<serde_json::Value> = Vec::with_capacity(raw_frames.len());
    let mut last_frame: Option<CapturedFrame> = None;
    let mut last_changed = serde_json::Value::Null;

    for (frame_idx, target_ms, frame) in raw_frames {
        let frame_path = step_dir.join(format!("frame-{frame_idx:03}-{target_ms:04}ms.png"));
        if let Err(e) = save_png(&frame_path, &frame) {
            step_err = Some(e);
            break;
        }
        let changed = changed_bounds_json(prev_frame, &frame, scale);
        last_changed = changed.clone();
        *prev_frame = frame.clone();
        last_frame = Some(frame);
        frames_json.push(serde_json::json!({
            "atMs": target_ms,
            "snapshot": frame_path.to_string_lossy(),
            "changedBoundsDip": changed
        }));
    }

    let mut snap_val = serde_json::Value::Null;
    if let Some(ref lf) = last_frame {
        let snap_path = step_dir.join("snapshot.png");
        if save_png(&snap_path, lf).is_ok() {
            snap_val = serde_json::Value::String(snap_path.to_string_lossy().into_owned());
        }
    }
    if step.wait_ms > 0 {
        cx.background_executor().timer(Duration::from_millis(step.wait_ms)).await;
    }
    if let Some(err_msg) = step_err {
        *any_failed = true;
        make_step_json(step_num, step_name, Some("animate"), "failed", Some(&err_msg), snap_val, last_changed, frames_json)
    } else {
        make_step_json(step_num, step_name, Some("animate"), "ok", None, snap_val, last_changed, frames_json)
    }
}

fn capture_failure_snapshot(cx: &mut gpui::AsyncWindowContext, step_dir: &Path) -> serde_json::Value {
    if let Ok(Ok(frame)) = cx.update(|window, _| capture::capture_window(window)) {
        if std::fs::create_dir_all(step_dir).is_ok() {
            let snap_path = step_dir.join("snapshot.png");
            if save_png(&snap_path, &frame).is_ok() {
                return serde_json::Value::String(snap_path.to_string_lossy().into_owned());
            }
        }
    }
    serde_json::Value::Null
}

fn capture_and_write_initial(
    window: &Window,
    args: &HostArgs,
    bg_label: &str,
    bg_source: &str,
) -> Result<(CapturedFrame, f32), String> {
    let frame = capture::capture_window(window)?;
    let (w, h) = (frame.width, frame.height);

    std::fs::create_dir_all(&args.out_dir).map_err(|e| e.to_string())?;
    let png_path = args.out_dir.join("snapshot.png");
    save_png(&png_path, &frame)?;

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

    let warning = if args.dpi != 96 {
        serde_json::Value::String(format!(
            "GPUI 宿主使用窗口所在显示器的系统缩放（scaleFactor={scale:.2}），请求的 {} DPI 不会强制重算布局。",
            args.dpi
        ))
    } else {
        serde_json::Value::Null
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
    Ok((frame, scale))
}

fn write_failure(out_dir: &Path, message: &str, exit_code: i32) {
    let _ = std::fs::create_dir_all(out_dir);
    let _ = std::fs::write(out_dir.join("error.txt"), message);
    let _ = std::fs::write(out_dir.join("binding-errors.txt"), "");
    let _ = std::fs::write(out_dir.join("binding-errors.json"), "[]");
    eprintln!("{message}");
    println!("{} (exit={exit_code})", out_dir.display());
}
