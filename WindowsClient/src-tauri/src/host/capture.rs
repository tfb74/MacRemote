//! Screen capture without anyone at the PC (D32 stage 2): DXGI Desktop Duplication of the
//! primary monitor, copied to memory as BGRA, with the mouse pointer drawn in (duplication
//! leaves it out). The secure desktop (UAC, lock screen) is not captured without admin (M9).

/// The pointer as DXGI hands it out.
#[derive(Clone, Default)]
pub struct PointerShape {
    /// 1 = monochrome (AND mask over XOR mask, 1 bit each), 2 = color (BGRA, alpha),
    /// 4 = masked color (BGRA, alpha 0xFF = XOR with the screen, 0 = replace).
    pub kind: u32,
    pub width: usize,
    /// For monochrome: the height of one mask (the buffer holds two).
    pub height: usize,
    pub pitch: usize,
    pub hot_x: i32,
    pub hot_y: i32,
    pub data: Vec<u8>,
}

/// A captured frame: BGRA, `stride` = width * 4.
pub struct Frame {
    pub data: Vec<u8>,
    pub width: usize,
    pub height: usize,
}

impl Frame {
    pub fn stride(&self) -> usize {
        self.width * 4
    }
}

/// Draws the pointer with its hot spot at (x, y), clipped to the frame.
pub fn draw_pointer(frame: &mut Frame, shape: &PointerShape, x: i32, y: i32) {
    let stride = frame.stride();
    let (left, top) = (x - shape.hot_x, y - shape.hot_y);
    for row in 0..shape.height {
        let fy = top + row as i32;
        if fy < 0 || fy as usize >= frame.height {
            continue;
        }
        for col in 0..shape.width {
            let fx = left + col as i32;
            if fx < 0 || fx as usize >= frame.width {
                continue;
            }
            let at = fy as usize * stride + fx as usize * 4;
            let px = &mut frame.data[at..at + 4];
            match shape.kind {
                1 => {
                    let bit = 0x80u8 >> (col % 8);
                    let and = shape.data[row * shape.pitch + col / 8] & bit != 0;
                    let xor = shape.data[(row + shape.height) * shape.pitch + col / 8] & bit != 0;
                    for c in &mut px[..3] {
                        let mut v = if and { *c } else { 0 };
                        if xor {
                            v ^= 0xFF;
                        }
                        *c = v;
                    }
                }
                2 => {
                    let s = &shape.data[row * shape.pitch + col * 4..][..4];
                    let a = s[3] as u32;
                    for i in 0..3 {
                        px[i] = ((s[i] as u32 * a + px[i] as u32 * (255 - a) + 127) / 255) as u8;
                    }
                }
                4 => {
                    let s = &shape.data[row * shape.pitch + col * 4..][..4];
                    for i in 0..3 {
                        px[i] = if s[3] == 0xFF { px[i] ^ s[i] } else { s[i] };
                    }
                }
                _ => {}
            }
        }
    }
}

#[cfg(windows)]
pub use platform::Capturer;

#[cfg(windows)]
mod platform {
    use super::{draw_pointer, Frame, PointerShape};
    use windows::core::{Interface, Result};
    use windows::Win32::Foundation::HMODULE;
    use windows::Win32::Graphics::Direct3D::D3D_DRIVER_TYPE_HARDWARE;
    use windows::Win32::Graphics::Direct3D11::*;
    use windows::Win32::Graphics::Dxgi::Common::*;
    use windows::Win32::Graphics::Dxgi::*;

    /// Duplication of the primary monitor. Recreate it after an error (mode change, secure
    /// desktop); `next` keeps returning the last picture while nothing changes.
    pub struct Capturer {
        device: ID3D11Device,
        context: ID3D11DeviceContext,
        duplication: IDXGIOutputDuplication,
        staging: Option<ID3D11Texture2D>,
        frame: Frame,
        pointer: PointerShape,
        pointer_at: Option<(i32, i32)>,
        /// The picture without pointer, so a moved pointer leaves no trail.
        clean: Vec<u8>,
    }

    // COM objects are used from the one capture thread only.
    unsafe impl Send for Capturer {}

    impl Capturer {
        pub fn new() -> Result<Self> {
            unsafe {
                let mut device = None;
                let mut context = None;
                D3D11CreateDevice(
                    None,
                    D3D_DRIVER_TYPE_HARDWARE,
                    HMODULE::default(),
                    D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                    None,
                    D3D11_SDK_VERSION,
                    Some(&mut device),
                    None,
                    Some(&mut context),
                )?;
                let device: ID3D11Device = device.unwrap();
                let context = context.unwrap();
                let adapter = device.cast::<IDXGIDevice>()?.GetAdapter()?;
                let output = adapter.EnumOutputs(0)?.cast::<IDXGIOutput1>()?;
                let duplication = output.DuplicateOutput(&device)?;
                let desc = duplication.GetDesc();
                let (width, height) = (desc.ModeDesc.Width as usize, desc.ModeDesc.Height as usize);
                Ok(Capturer {
                    device,
                    context,
                    duplication,
                    staging: None,
                    frame: Frame { data: vec![0; width * height * 4], width, height },
                    pointer: PointerShape::default(),
                    pointer_at: None,
                    clean: vec![0; width * height * 4],
                })
            }
        }

        pub fn size(&self) -> (usize, usize) {
            (self.frame.width, self.frame.height)
        }

        /// Waits up to `timeout_ms` for a change; returns the current picture with pointer.
        pub fn next(&mut self, timeout_ms: u32) -> Result<&Frame> {
            unsafe {
                let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
                let mut resource = None;
                match self.duplication.AcquireNextFrame(timeout_ms, &mut info, &mut resource) {
                    Ok(()) => {}
                    Err(e) if e.code() == DXGI_ERROR_WAIT_TIMEOUT => return Ok(&self.frame),
                    Err(e) => return Err(e),
                }
                let result = self.take(&info, resource);
                let _ = self.duplication.ReleaseFrame();
                result?;
            }
            self.frame.data.copy_from_slice(&self.clean);
            if let Some((x, y)) = self.pointer_at {
                draw_pointer(&mut self.frame, &self.pointer, x, y);
            }
            Ok(&self.frame)
        }

        unsafe fn take(&mut self, info: &DXGI_OUTDUPL_FRAME_INFO, resource: Option<IDXGIResource>) -> Result<()> {
            if info.LastMouseUpdateTime != 0 {
                self.pointer_at = info
                    .PointerPosition
                    .Visible
                    .as_bool()
                    .then(|| (info.PointerPosition.Position.x, info.PointerPosition.Position.y));
            }
            if info.PointerShapeBufferSize > 0 {
                let mut data = vec![0u8; info.PointerShapeBufferSize as usize];
                let mut needed = 0;
                let mut shape = DXGI_OUTDUPL_POINTER_SHAPE_INFO::default();
                self.duplication.GetFramePointerShape(
                    data.len() as u32,
                    data.as_mut_ptr().cast(),
                    &mut needed,
                    &mut shape,
                )?;
                let monochrome = shape.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME.0 as u32;
                self.pointer = PointerShape {
                    kind: shape.Type,
                    width: shape.Width as usize,
                    height: if monochrome { shape.Height as usize / 2 } else { shape.Height as usize },
                    pitch: shape.Pitch as usize,
                    hot_x: shape.HotSpot.x,
                    hot_y: shape.HotSpot.y,
                    data,
                };
            }
            if info.LastPresentTime == 0 {
                return Ok(()); // only the pointer changed
            }
            let Some(resource) = resource else { return Ok(()) };
            let texture = resource.cast::<ID3D11Texture2D>()?;
            if self.staging.is_none() {
                let mut desc = D3D11_TEXTURE2D_DESC::default();
                texture.GetDesc(&mut desc);
                desc.Usage = D3D11_USAGE_STAGING;
                desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
                desc.BindFlags = 0;
                desc.MiscFlags = 0;
                desc.MipLevels = 1;
                desc.ArraySize = 1;
                desc.SampleDesc = DXGI_SAMPLE_DESC { Count: 1, Quality: 0 };
                let mut staging = None;
                self.device.CreateTexture2D(&desc, None, Some(&mut staging))?;
                self.staging = staging;
            }
            let staging = self.staging.as_ref().unwrap();
            self.context.CopyResource(staging, &texture);
            let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
            self.context.Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
            let row = self.frame.width * 4;
            let pitch = mapped.RowPitch as usize;
            let src = std::slice::from_raw_parts(mapped.pData as *const u8, pitch * self.frame.height);
            for y in 0..self.frame.height {
                self.clean[y * row..(y + 1) * row].copy_from_slice(&src[y * pitch..y * pitch + row]);
            }
            self.context.Unmap(staging, 0);
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame() -> Frame {
        Frame { data: vec![100; 4 * 4 * 4], width: 4, height: 4 }
    }

    #[test]
    fn color_pointer_blends_and_clips() {
        let mut f = frame();
        // 2x2 pointer: opaque red, transparent, half white, opaque blue.
        let data = vec![0, 0, 255, 255, 9, 9, 9, 0, 255, 255, 255, 128, 255, 0, 0, 255];
        let shape = PointerShape { kind: 2, width: 2, height: 2, pitch: 8, hot_x: 1, hot_y: 1, data };
        draw_pointer(&mut f, &shape, 0, 0); // only the bottom right pixel (blue) lands at (0,0)
        assert_eq!(&f.data[..3], &[255, 0, 0]);
        draw_pointer(&mut f, &shape, 2, 2);
        let at = |x: usize, y: usize| f.data[(y * 4 + x) * 4];
        assert_eq!(at(1, 1), 0); // red pixel: blue channel 0
        assert_eq!(at(2, 1), 100); // transparent
        assert_eq!(at(1, 2), 178); // half white over 100
    }

    #[test]
    fn monochrome_pointer_and_xor() {
        let mut f = frame();
        // 1 pixel wide, 2 high: row 0 AND=0 XOR=0 (black), row 1 AND=1 XOR=1 (inverted).
        let data = vec![0x00, 0x80, 0x00, 0x80];
        let shape = PointerShape { kind: 1, width: 1, height: 2, pitch: 1, hot_x: 0, hot_y: 0, data };
        draw_pointer(&mut f, &shape, 0, 0);
        assert_eq!(&f.data[..3], &[0, 0, 0]);
        assert_eq!(&f.data[16..19], &[155, 155, 155]);
    }
}
