//! Platform capture adapter seam for `agent-render-gpui`.
//! Isolates Win32 `PrintWindow(PW_CLIENTONLY | PW_RENDERFULLCONTENT)` + GDI FFI from the runner.

use gpui::Window;

use crate::contract::{CapturedFrame, MAX_PIXELS};

#[cfg(windows)]
pub fn capture_window(window: &Window) -> Result<CapturedFrame, String> {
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
    Ok(CapturedFrame {
        width: w,
        height: h,
        rgba: buf,
    })
}

#[cfg(not(windows))]
pub fn capture_window(_: &Window) -> Result<CapturedFrame, String> {
    Err("GPUI 宿主当前仅支持 Windows。".into())
}
