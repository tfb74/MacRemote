//! H.264 with Windows' own encoder (Media Foundation), so the app ships no codec of its own.
//! Output is Annex B (start codes), as WebRTC's H.264 packetizer expects. Low latency,
//! constant bitrate, no B-frames; a key frame on request (the client lost packets) and every
//! few seconds.

/// One encoded picture.
pub struct Encoded {
    pub data: Vec<u8>,
    pub key: bool,
}

/// Settings the client can change during a session (`videoLimits`, D18).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rate {
    pub fps: u32,
    pub bitrate_kbps: u32,
}

impl Rate {
    /// Same start values as the Mac host.
    pub const DEFAULT: Rate = Rate { fps: 30, bitrate_kbps: 8_000 };

    /// The client's limits within what this encoder does well.
    pub fn clamped(fps: u32, bitrate_kbps: u32) -> Rate {
        Rate { fps: fps.clamp(1, 60), bitrate_kbps: bitrate_kbps.clamp(300, 20_000) }
    }
}

#[cfg(windows)]
pub use platform::Encoder;

#[cfg(windows)]
mod platform {
    use super::{Encoded, Rate};
    use std::mem::ManuallyDrop;
    use windows::core::{Interface, Result, VARIANT};
    use windows::Win32::Media::MediaFoundation::*;
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED};

    pub struct Encoder {
        transform: IMFTransform,
        codec: Option<ICodecAPI>,
        width: usize,
        height: usize,
        rate: Rate,
        frame: i64,
    }

    unsafe impl Send for Encoder {}

    fn packed(high: u32, low: u32) -> u64 {
        ((high as u64) << 32) | low as u64
    }

    impl Encoder {
        /// Call on the thread that encodes; `width`/`height` even.
        pub fn new(width: usize, height: usize, rate: Rate) -> Result<Self> {
            unsafe {
                let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
                MFStartup(MF_VERSION, MFSTARTUP_FULL)?;
                let transform: IMFTransform = CoCreateInstance(&CLSID_MSH264EncoderMFT, None, CLSCTX_INPROC_SERVER)?;
                let codec = transform.cast::<ICodecAPI>().ok();
                if let Some(codec) = &codec {
                    let _ = codec.SetValue(&CODECAPI_AVLowLatencyMode, &VARIANT::from(true));
                    let _ = codec.SetValue(&CODECAPI_AVEncCommonRateControlMode, &VARIANT::from(eAVEncCommonRateControlMode_CBR.0 as u32));
                    let _ = codec.SetValue(&CODECAPI_AVEncMPVDefaultBPictureCount, &VARIANT::from(0u32));
                    // A key frame at least every 4 s, so a client that joined late recovers.
                    let _ = codec.SetValue(&CODECAPI_AVEncMPVGOPSize, &VARIANT::from(rate.fps * 4));
                }
                let output = MFCreateMediaType()?;
                output.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
                output.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_H264)?;
                output.SetUINT32(&MF_MT_AVG_BITRATE, rate.bitrate_kbps * 1000)?;
                output.SetUINT64(&MF_MT_FRAME_SIZE, packed(width as u32, height as u32))?;
                output.SetUINT64(&MF_MT_FRAME_RATE, packed(rate.fps, 1))?;
                output.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, packed(1, 1))?;
                output.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
                // Baseline decodes everywhere (iPad hardware decoder, WebView2, Mac).
                output.SetUINT32(&MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Base.0 as u32)?;
                transform.SetOutputType(0, &output, 0)?;
                let input = MFCreateMediaType()?;
                input.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
                input.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_NV12)?;
                input.SetUINT64(&MF_MT_FRAME_SIZE, packed(width as u32, height as u32))?;
                input.SetUINT64(&MF_MT_FRAME_RATE, packed(rate.fps, 1))?;
                input.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, packed(1, 1))?;
                input.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)?;
                transform.SetInputType(0, &input, 0)?;
                transform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
                transform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)?;
                Ok(Encoder { transform, codec, width, height, rate, frame: 0 })
            }
        }

        pub fn size(&self) -> (usize, usize) {
            (self.width, self.height)
        }

        /// New bitrate right away; a new frame rate only changes the time stamps.
        pub fn set_rate(&mut self, rate: Rate) {
            if let Some(codec) = &self.codec {
                unsafe {
                    let _ = codec.SetValue(&CODECAPI_AVEncCommonMeanBitRate, &VARIANT::from(rate.bitrate_kbps * 1000));
                }
            }
            self.rate = rate;
        }

        pub fn request_key_frame(&mut self) {
            if let Some(codec) = &self.codec {
                unsafe {
                    let _ = codec.SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &VARIANT::from(1u32));
                }
            }
        }

        /// Encodes one NV12 picture of the encoder's size; returns what the encoder let out.
        pub fn encode(&mut self, nv12: &[u8]) -> Result<Vec<Encoded>> {
            unsafe {
                let buffer = MFCreateMemoryBuffer(nv12.len() as u32)?;
                let mut ptr = std::ptr::null_mut();
                buffer.Lock(&mut ptr, None, None)?;
                std::ptr::copy_nonoverlapping(nv12.as_ptr(), ptr, nv12.len());
                buffer.Unlock()?;
                buffer.SetCurrentLength(nv12.len() as u32)?;
                let sample = MFCreateSample()?;
                sample.AddBuffer(&buffer)?;
                let duration = 10_000_000 / self.rate.fps as i64;
                sample.SetSampleTime(self.frame * duration)?;
                sample.SetSampleDuration(duration)?;
                self.frame += 1;
                self.transform.ProcessInput(0, &sample, 0)?;
                self.drain()
            }
        }

        unsafe fn drain(&mut self) -> Result<Vec<Encoded>> {
            let mut out = Vec::new();
            loop {
                let info = self.transform.GetOutputStreamInfo(0)?;
                let provides = info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32 != 0;
                let sample = if provides {
                    None
                } else {
                    let sample = MFCreateSample()?;
                    sample.AddBuffer(&MFCreateMemoryBuffer(info.cbSize.max(1 << 20))?)?;
                    Some(sample)
                };
                let mut buffers = [MFT_OUTPUT_DATA_BUFFER {
                    dwStreamID: 0,
                    pSample: ManuallyDrop::new(sample),
                    dwStatus: 0,
                    pEvents: ManuallyDrop::new(None),
                }];
                let mut status = 0;
                let result = self.transform.ProcessOutput(0, &mut buffers, &mut status);
                let sample = ManuallyDrop::take(&mut buffers[0].pSample);
                drop(ManuallyDrop::take(&mut buffers[0].pEvents));
                match result {
                    Ok(()) => {}
                    Err(e) if e.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => return Ok(out),
                    Err(e) if e.code() == MF_E_TRANSFORM_STREAM_CHANGE => {
                        let kind = self.transform.GetOutputAvailableType(0, 0)?;
                        self.transform.SetOutputType(0, &kind, 0)?;
                        continue;
                    }
                    Err(e) => return Err(e),
                }
                let Some(sample) = sample else { continue };
                let key = sample.GetUINT32(&MFSampleExtension_CleanPoint).unwrap_or(0) != 0;
                let buffer = sample.ConvertToContiguousBuffer()?;
                let mut ptr = std::ptr::null_mut();
                let mut len = 0;
                buffer.Lock(&mut ptr, None, Some(&mut len))?;
                let data = std::slice::from_raw_parts(ptr, len as usize).to_vec();
                buffer.Unlock()?;
                out.push(Encoded { data, key });
            }
        }
    }

    impl Drop for Encoder {
        fn drop(&mut self) {
            unsafe {
                let _ = self.transform.ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
                let _ = MFShutdown();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Rate;

    #[test]
    fn limits_are_clamped() {
        assert_eq!(Rate::clamped(0, 50), Rate { fps: 1, bitrate_kbps: 300 });
        assert_eq!(Rate::clamped(120, 90_000), Rate { fps: 60, bitrate_kbps: 20_000 });
        assert_eq!(Rate::clamped(30, 8_000), Rate::DEFAULT);
    }
}
