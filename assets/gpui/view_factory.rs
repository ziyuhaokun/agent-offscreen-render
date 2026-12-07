use gpui::{
    App, AppContext, Context, Entity, FontWeight, IntoElement, ParentElement, Render, Styled,
    Window, div, px, rgb,
};

pub struct SampleView {
    dark: bool,
}

impl Render for SampleView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        let (bg, card, border, ink, sub, accent) = if self.dark {
            (0x181c24, 0x222834, 0x333c4d, 0xf2f5f9, 0x9aa6b8, 0x4cc2ff)
        } else {
            (0xf3f5f9, 0xffffff, 0xd8dee9, 0x18202c, 0x5b677a, 0x0067c0)
        };
        div()
            .size_full()
            .bg(rgb(bg))
            .p(px(32.0))
            .flex()
            .items_center()
            .justify_center()
            .child(
                div()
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
                    ),
            )
    }
}

pub fn create(theme: &str, _window: &mut Window, cx: &mut App) -> Entity<SampleView> {
    let dark = theme.eq_ignore_ascii_case("dark");
    cx.new(|_| SampleView { dark })
}
