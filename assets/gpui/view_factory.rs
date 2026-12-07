use std::collections::HashMap;
use std::time::{Duration, Instant};

use gpui::{
    App, AppContext, Context, Entity, FontWeight, IntoElement, ParentElement, Render, Styled,
    Window, div, px, rgb,
};

pub struct SampleView {
    dark: bool,
    expanded: bool,
    progress: f32,
    anim_start: Option<(Instant, Duration)>,
}

impl Render for SampleView {
    fn render(&mut self, window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        if let Some((start, duration)) = self.anim_start {
            let elapsed = start.elapsed();
            let t = (elapsed.as_secs_f32() / duration.as_secs_f32()).clamp(0.0, 1.0);
            self.progress = t;
            if elapsed < duration {
                window.on_next_frame(|window, _| window.refresh());
            } else {
                self.anim_start = None;
            }
        }

        let (bg, card, border, ink, sub, accent, track) = if self.dark {
            (0x181c24, 0x222834, 0x333c4d, 0xf2f5f9, 0x9aa6b8, 0x4cc2ff, 0x2c3444)
        } else {
            (0xf3f5f9, 0xffffff, 0xd8dee9, 0x18202c, 0x5b677a, 0x0067c0, 0xe4e9f2)
        };
        let bar_w = 464.0 * self.progress.clamp(0.0, 1.0);
        let pct = (self.progress.clamp(0.0, 1.0) * 100.0).round() as u32;

        let mut card_el = div()
            .w(px(520.0))
            .p(px(28.0))
            .rounded(px(12.0))
            .bg(rgb(card))
            .border_1()
            .border_color(rgb(border))
            .flex()
            .flex_col()
            .gap(px(12.0))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(10.0))
                    .child(div().w(px(10.0)).h(px(10.0)).rounded_full().bg(rgb(accent)))
                    .child(
                        div()
                            .text_size(px(20.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(ink))
                            .child("Agent Render · GPUI Sample"),
                    ),
            )
            .child(
                div()
                    .text_size(px(14.0))
                    .text_color(rgb(sub))
                    .child(if self.dark {
                        "Theme: dark · Built-in GPUI sample view"
                    } else {
                        "Theme: light · Built-in GPUI sample view"
                    }),
            );

        if self.expanded || self.progress > 0.0 || self.anim_start.is_some() {
            card_el = card_el
                .child(
                    div()
                        .mt(px(4.0))
                        .w(px(464.0))
                        .h(px(10.0))
                        .rounded(px(5.0))
                        .bg(rgb(track))
                        .child(
                            div()
                                .w(px(bar_w))
                                .h(px(10.0))
                                .rounded(px(5.0))
                                .bg(rgb(accent)),
                        ),
                )
                .child(
                    div()
                        .text_size(px(13.0))
                        .text_color(rgb(sub))
                        .child(format!(
                            "State: {} · Progress: {pct}%",
                            if self.expanded { "Expanded" } else { "Compact" }
                        )),
                );
        }

        div()
            .size_full()
            .bg(rgb(bg))
            .p(px(32.0))
            .flex()
            .items_center()
            .justify_center()
            .child(card_el)
    }
}

pub fn create(theme: &str, _window: &mut Window, cx: &mut App) -> Entity<SampleView> {
    let dark = theme.eq_ignore_ascii_case("dark");
    cx.new(|_| SampleView {
        dark,
        expanded: false,
        progress: 0.0,
        anim_start: None,
    })
}

pub fn run_step(
    root: &Entity<SampleView>,
    action: &str,
    args: &HashMap<String, String>,
    window: &mut Window,
    cx: &mut App,
) -> Result<(), String> {
    match action {
        "toggle_expand" => {
            root.update(cx, |view, cx| {
                view.expanded = !view.expanded;
                cx.notify();
            });
            Ok(())
        }
        "set_progress" => {
            let val: f32 = args
                .get("value")
                .ok_or_else(|| "set_progress 缺少 value 参数".to_string())?
                .parse()
                .map_err(|_| "set_progress 的 value 必须是数字（0.0~1.0）".to_string())?;
            root.update(cx, |view, cx| {
                view.anim_start = None;
                view.progress = val.clamp(0.0, 1.0);
                cx.notify();
            });
            Ok(())
        }
        "start_animation" => {
            let ms: u64 = args
                .get("durationMs")
                .and_then(|s| s.parse().ok())
                .unwrap_or(600)
                .max(50);
            root.update(cx, |view, cx| {
                view.expanded = true;
                view.progress = 0.0;
                view.anim_start = Some((Instant::now(), Duration::from_millis(ms)));
                cx.notify();
            });
            window.on_next_frame(|window, _| window.refresh());
            Ok(())
        }
        other => Err(format!("未知的示例动作：{other}（可用：toggle_expand / set_progress / start_animation）")),
    }
}
