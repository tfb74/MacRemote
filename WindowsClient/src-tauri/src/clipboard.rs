//! Clipboard sync with the Mac: text over `control`, images as PNG over `files` (§5).
//! Remembers what it last saw or set, so nothing echoes back and forth.

use arboard::{Clipboard, ImageData};
use sha2::{Digest, Sha256};
use std::borrow::Cow;

pub const TEXT_LIMIT: usize = 100_000;

#[derive(Default)]
pub struct Sync {
    last_text: Option<String>,
    last_image: Option<[u8; 32]>,
    primed: bool,
}

#[derive(serde::Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    pub text: Option<String>,
    pub image: bool,
}

fn image_hash(image: &ImageData) -> [u8; 32] {
    Sha256::new()
        .chain_update((image.width as u64).to_le_bytes())
        .chain_update((image.height as u64).to_le_bytes())
        .chain_update(&image.bytes)
        .finalize()
        .into()
}

impl Sync {
    /// What changed on this PC since the last call. The first call only records the state, so
    /// connecting does not push old clipboard content to the Mac.
    pub fn poll(&mut self) -> Change {
        let Ok(mut clipboard) = Clipboard::new() else { return Change::default() };
        let text = clipboard.get_text().ok().filter(|t| !t.is_empty());
        let image = if text.is_none() { clipboard.get_image().ok().map(|i| image_hash(&i)) } else { None };
        let mut change = Change::default();
        if self.primed {
            if text.is_some() && text != self.last_text {
                change.text = text.clone().map(|t| t.chars().take(TEXT_LIMIT).collect());
            }
            if image.is_some() && image != self.last_image {
                change.image = true;
            }
        }
        self.primed = true;
        self.last_text = text;
        self.last_image = image;
        change
    }

    pub fn image_png(&self) -> Option<Vec<u8>> {
        let image = Clipboard::new().ok()?.get_image().ok()?;
        let mut png_data = Vec::new();
        {
            let mut encoder = png::Encoder::new(&mut png_data, image.width as u32, image.height as u32);
            encoder.set_color(png::ColorType::Rgba);
            encoder.set_depth(png::BitDepth::Eight);
            encoder.write_header().ok()?.write_image_data(&image.bytes).ok()?;
        }
        Some(png_data)
    }

    pub fn set_text(&mut self, text: &str) {
        let text: String = text.chars().take(TEXT_LIMIT).collect();
        if let Ok(mut clipboard) = Clipboard::new() {
            if clipboard.set_text(text.clone()).is_ok() {
                self.last_text = Some(text);
                self.last_image = None;
            }
        }
    }

    pub fn set_png(&mut self, png_data: &[u8]) -> Result<(), String> {
        let decoder = png::Decoder::new(png_data);
        let mut reader = decoder.read_info().map_err(|e| e.to_string())?;
        let info = reader.info();
        // Refuse absurd sizes before allocating (50 MB PNG can still decode to gigabytes).
        if (info.width as u64) * (info.height as u64) > 100_000_000 {
            return Err("image too large".into());
        }
        let mut buffer = vec![0; reader.output_buffer_size()];
        let frame = reader.next_frame(&mut buffer).map_err(|e| e.to_string())?;
        let rgba = to_rgba(&buffer[..frame.buffer_size()], frame.color_type, frame.bit_depth).ok_or("unsupported PNG")?;
        let image = ImageData { width: frame.width as usize, height: frame.height as usize, bytes: Cow::Owned(rgba) };
        let hash = image_hash(&image);
        Clipboard::new().and_then(|mut c| c.set_image(image)).map_err(|e| e.to_string())?;
        self.last_image = Some(hash);
        self.last_text = None;
        Ok(())
    }
}

fn to_rgba(data: &[u8], color: png::ColorType, depth: png::BitDepth) -> Option<Vec<u8>> {
    if depth != png::BitDepth::Eight {
        return None;
    }
    Some(match color {
        png::ColorType::Rgba => data.to_vec(),
        png::ColorType::Rgb => data.chunks(3).flat_map(|p| [p[0], p[1], p[2], 255]).collect(),
        png::ColorType::GrayscaleAlpha => data.chunks(2).flat_map(|p| [p[0], p[0], p[0], p[1]]).collect(),
        png::ColorType::Grayscale => data.iter().flat_map(|g| [*g, *g, *g, 255]).collect(),
        png::ColorType::Indexed => return None,
    })
}
