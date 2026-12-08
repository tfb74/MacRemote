//! BGRA (as the screen is captured) to NV12 (what the H.264 encoder takes), BT.709 limited range.
//! Width and height are rounded down to even numbers, as 4:2:0 needs.

/// A captured picture: 4 bytes per pixel, rows `stride` bytes apart.
pub struct Bgra<'a> {
    pub data: &'a [u8],
    pub width: usize,
    pub height: usize,
    pub stride: usize,
}

/// Even size the encoder gets for a capture of this size.
pub fn even(width: usize, height: usize) -> (usize, usize) {
    (width & !1, height & !1)
}

/// Fills `out` (Y plane, then interleaved UV) and returns the size used.
pub fn bgra_to_nv12(src: &Bgra, out: &mut Vec<u8>) -> (usize, usize) {
    let (w, h) = even(src.width, src.height);
    out.clear();
    out.resize(w * h * 3 / 2, 0);
    let (y_plane, uv_plane) = out.split_at_mut(w * h);
    for row in 0..h {
        let line = &src.data[row * src.stride..row * src.stride + w * 4];
        let y_line = &mut y_plane[row * w..(row + 1) * w];
        for (x, px) in line.as_chunks::<4>().0.iter().enumerate() {
            let (b, g, r) = (px[0] as i32, px[1] as i32, px[2] as i32);
            y_line[x] = (((47 * r + 157 * g + 16 * b + 128) >> 8) + 16) as u8;
        }
    }
    for row in (0..h).step_by(2) {
        let a = &src.data[row * src.stride..];
        let b = &src.data[(row + 1) * src.stride..];
        let uv_line = &mut uv_plane[(row / 2) * w..(row / 2) * w + w];
        for x in (0..w).step_by(2) {
            let mut sum = [0i32; 3];
            for p in [&a[x * 4..x * 4 + 8], &b[x * 4..x * 4 + 8]] {
                for i in [0, 4] {
                    sum[0] += p[i] as i32;
                    sum[1] += p[i + 1] as i32;
                    sum[2] += p[i + 2] as i32;
                }
            }
            let (b, g, r) = (sum[0], sum[1], sum[2]); // 4 pixels summed
            let u = ((-26 * r - 87 * g + 112 * b + 512) >> 10) + 128;
            let v = ((112 * r - 102 * g - 10 * b + 512) >> 10) + 128;
            uv_line[x] = u.clamp(0, 255) as u8;
            uv_line[x + 1] = v.clamp(0, 255) as u8;
        }
    }
    (w, h)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solid(w: usize, h: usize, bgra: [u8; 4]) -> Vec<u8> {
        bgra.iter().copied().cycle().take(w * h * 4).collect()
    }

    #[test]
    fn white_black_and_red_map_to_bt709_limited() {
        let mut out = Vec::new();
        for (bgra, y, u, v) in [([255, 255, 255, 255], 235, 128, 128), ([0, 0, 0, 255], 16, 128, 128), ([0, 0, 255, 255], 63, 102, 240)] {
            let data = solid(4, 2, bgra);
            let size = bgra_to_nv12(&Bgra { data: &data, width: 4, height: 2, stride: 16 }, &mut out);
            assert_eq!(size, (4, 2));
            assert_eq!(out.len(), 12);
            assert!((out[0] as i32 - y).abs() <= 1, "y {} for {:?}", out[0], bgra);
            assert!((out[8] as i32 - u).abs() <= 1, "u {} for {:?}", out[8], bgra);
            assert!((out[9] as i32 - v).abs() <= 1, "v {} for {:?}", out[9], bgra);
        }
    }

    #[test]
    fn odd_size_and_padded_rows() {
        let mut data = vec![0u8; 3 * 20];
        data[20..32].fill(255); // second row white, row padding stays black
        let mut out = Vec::new();
        assert_eq!(bgra_to_nv12(&Bgra { data: &data, width: 3, height: 3, stride: 20 }, &mut out), (2, 2));
        assert_eq!(&out[..4], &[16, 16, 235, 235]);
        assert_eq!(out.len(), 6);
    }
}
