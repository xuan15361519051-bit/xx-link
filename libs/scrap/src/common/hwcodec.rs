use crate::{
    codec::{base_bitrate, codec_thread_num, enable_hwcodec_option, EncoderApi, EncoderCfg},
    convert::*,
    CodecFormat, EncodeInput, ImageFormat, ImageRgb, Pixfmt, HW_STRIDE_ALIGN,
};
use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames, VideoFrame};
use hbb_common::{
    anyhow::{anyhow, bail, Context},
    bytes::Bytes,
    log,
    serde_derive::{Deserialize, Serialize},
    serde_json, ResultType,
};
use hwcodec::{
    common::{
        DataFormat, HwcodecErrno,
        Quality::{self, *},
        RateControl::{self, *},
    },
    ffmpeg::AVPixelFormat,
    ffmpeg_ram::{
        decode::{DecodeContext, DecodeFrame, Decoder},
        encode::{EncodeContext, EncodeFrame, Encoder},
        ffmpeg_linesize_offset_length, CodecInfo,
    },
};

#[cfg(all(test, windows, feature = "vram"))]
mod tests;

const DEFAULT_PIXFMT: AVPixelFormat = AVPixelFormat::AV_PIX_FMT_NV12;
const I444_BITRATE_BOOST: f32 = 1.35;
pub const DEFAULT_FPS: i32 = 30;
const DEFAULT_GOP: i32 = i32::MAX;
const DEFAULT_HW_QUALITY: Quality = Quality_Default;
pub const ERR_HEVC_POC: i32 = HwcodecErrno::HWCODEC_ERR_HEVC_COULD_NOT_FIND_POC as i32;

static NVENC_H264_I444_DISABLED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);
static NVENC_H265_I444_DISABLED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

crate::generate_call_macro!(call_yuv, false);

#[cfg(not(target_os = "android"))]
lazy_static::lazy_static! {
    static ref CONFIG: std::sync::Arc<std::sync::Mutex<Option<HwCodecConfig>>> = Default::default();
    static ref CONFIG_SET_BY_IPC: std::sync::Arc<std::sync::Mutex<bool>> = Default::default();
}

#[cfg(all(test, any(target_os = "android", target_os = "ios")))]
lazy_static::lazy_static! {
    static ref TEST_CONFIG: std::sync::Arc<std::sync::Mutex<Option<HwCodecConfig>>> = Default::default();
}

#[derive(Debug, Clone)]
pub struct HwRamEncoderConfig {
    pub name: String,
    pub mc_name: Option<String>,
    pub width: usize,
    pub height: usize,
    pub quality: f32,
    pub keyframe_interval: Option<usize>,
}

pub struct HwRamEncoder {
    encoder: Encoder,
    pub format: DataFormat,
    pub pixfmt: AVPixelFormat,
    bitrate: u32, //kbs
    config: HwRamEncoderConfig,
}

impl EncoderApi for HwRamEncoder {
    fn new(cfg: EncoderCfg, i444: bool) -> ResultType<Self>
    where
        Self: Sized,
    {
        match cfg {
            EncoderCfg::HWRAM(config) => {
                let format = match Encoder::format_from_name(config.name.clone()) {
                    Ok(format) => format,
                    Err(_) => {
                        return Err(anyhow!(format!(
                            "failed to get format from name:{}",
                            config.name
                        )))
                    }
                };
                let codec_format = match format {
                    DataFormat::H264 => CodecFormat::H264,
                    DataFormat::H265 => CodecFormat::H265,
                    _ => CodecFormat::Unknown,
                };
                let use_yuv444 = i444 && Self::name_supports_i444(&config.name, codec_format);
                let pixfmt = if use_yuv444 {
                    AVPixelFormat::AV_PIX_FMT_YUV444P
                } else {
                    DEFAULT_PIXFMT
                };
                let effective_ratio = if use_yuv444 {
                    config.quality * I444_BITRATE_BOOST
                } else {
                    config.quality
                };
                let rc = Self::rate_control(&config);
                let mut bitrate =
                    Self::bitrate(&config.name, config.width, config.height, effective_ratio);
                bitrate = Self::check_bitrate_range(&config, bitrate);
                let gop = config.keyframe_interval.unwrap_or(DEFAULT_GOP as _) as i32;
                let ctx = EncodeContext {
                    name: config.name.clone(),
                    mc_name: config.mc_name.clone(),
                    width: config.width as _,
                    height: config.height as _,
                    pixfmt,
                    align: HW_STRIDE_ALIGN as _,
                    kbs: bitrate as i32,
                    fps: crate::codec::target_encode_fps(),
                    gop,
                    quality: DEFAULT_HW_QUALITY,
                    rc,
                    q: -1,
                    thread_count: codec_thread_num(16) as _, // ffmpeg's thread_count is used for cpu
                };
                match Encoder::new(ctx.clone()) {
                    Ok(encoder) => Ok(HwRamEncoder {
                        encoder,
                        format,
                        pixfmt: ctx.pixfmt,
                        bitrate,
                        config,
                    }),
                    Err(_) => {
                        if use_yuv444 {
                            log::warn!(
                                "NVENC YUV444P 4:4:4 init failed for {}, disabling HW 4:4:4 for {:?}",
                                config.name,
                                codec_format
                            );
                            Self::mark_i444_disabled(codec_format);
                        }
                        Err(anyhow!(format!("Failed to create encoder")))
                    }
                }
            }
            _ => Err(anyhow!("encoder type mismatch")),
        }
    }

    fn encode_to_message(&mut self, input: EncodeInput, ms: i64) -> ResultType<VideoFrame> {
        let mut vf = VideoFrame::new();
        let mut frames = Vec::new();
        for frame in self
            .encode(input.yuv()?, ms)
            .with_context(|| "Failed to encode")?
        {
            frames.push(EncodedVideoFrame {
                data: Bytes::from(frame.data),
                pts: frame.pts,
                key: frame.key == 1,
                ..Default::default()
            });
        }
        if frames.len() > 0 {
            let frames = EncodedVideoFrames {
                frames: frames.into(),
                ..Default::default()
            };
            match self.format {
                DataFormat::H264 => vf.set_h264s(frames),
                DataFormat::H265 => vf.set_h265s(frames),
                _ => bail!("unsupported format: {:?}", self.format),
            }
            Ok(vf)
        } else {
            Err(anyhow!("no valid frame"))
        }
    }

    fn yuvfmt(&self) -> crate::EncodeYuvFormat {
        let pixfmt = match self.pixfmt {
            AVPixelFormat::AV_PIX_FMT_NV12 => Pixfmt::NV12,
            AVPixelFormat::AV_PIX_FMT_YUV444P => Pixfmt::I444,
            _ => Pixfmt::I420,
        };
        let stride = self
            .encoder
            .linesize
            .clone()
            .drain(..)
            .map(|i| i as usize)
            .collect();
        crate::EncodeYuvFormat {
            pixfmt,
            w: self.encoder.ctx.width as _,
            h: self.encoder.ctx.height as _,
            stride,
            u: self.encoder.offset[0] as _,
            v: if pixfmt == Pixfmt::NV12 {
                0
            } else {
                self.encoder.offset[1] as _
            },
        }
    }

    #[cfg(feature = "vram")]
    fn input_texture(&self) -> bool {
        false
    }

    fn set_quality(&mut self, ratio: f32) -> ResultType<()> {
        let effective_ratio = if self.pixfmt == AVPixelFormat::AV_PIX_FMT_YUV444P {
            ratio * I444_BITRATE_BOOST
        } else {
            ratio
        };
        let mut bitrate = Self::bitrate(
            &self.config.name,
            self.config.width,
            self.config.height,
            effective_ratio,
        );
        if bitrate > 0 {
            bitrate = Self::check_bitrate_range(&self.config, bitrate);
            self.encoder.set_bitrate(bitrate as _).ok();
            self.bitrate = bitrate;
        }
        self.config.quality = ratio;
        Ok(())
    }

    fn bitrate(&self) -> u32 {
        self.bitrate
    }

    fn support_changing_quality(&self) -> bool {
        ["vaapi"].iter().all(|&x| !self.config.name.contains(x))
    }

    fn latency_free(&self) -> bool {
        ["mediacodec", "videotoolbox"]
            .iter()
            .all(|&x| !self.config.name.contains(x))
    }

    fn is_hardware(&self) -> bool {
        true
    }

    fn disable(&self) {
        HwCodecConfig::clear(false, true);
    }
}

impl HwRamEncoder {
    pub fn name_supports_i444(name: &str, format: CodecFormat) -> bool {
        if cfg!(any(target_os = "android", target_os = "ios")) || !name.contains("nvenc") {
            return false;
        }
        match format {
            CodecFormat::H264 => {
                !NVENC_H264_I444_DISABLED.load(std::sync::atomic::Ordering::Relaxed)
            }
            CodecFormat::H265 => {
                !NVENC_H265_I444_DISABLED.load(std::sync::atomic::Ordering::Relaxed)
            }
            _ => false,
        }
    }

    pub fn supports_i444(format: CodecFormat) -> bool {
        Self::try_get(format).is_some_and(|c| Self::name_supports_i444(&c.name, format))
    }

    pub fn mark_i444_disabled(format: CodecFormat) {
        match format {
            CodecFormat::H264 => {
                NVENC_H264_I444_DISABLED.store(true, std::sync::atomic::Ordering::Relaxed);
            }
            CodecFormat::H265 => {
                NVENC_H265_I444_DISABLED.store(true, std::sync::atomic::Ordering::Relaxed);
            }
            _ => {}
        }
    }

    #[cfg(test)]
    pub(crate) fn reset_i444_disabled_for_test() {
        NVENC_H264_I444_DISABLED.store(false, std::sync::atomic::Ordering::Relaxed);
        NVENC_H265_I444_DISABLED.store(false, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn try_get(format: CodecFormat) -> Option<CodecInfo> {
        let mut info = None;
        let best = CodecInfo::prioritized(HwCodecConfig::get().ram_encode);
        match format {
            CodecFormat::H264 => {
                if let Some(v) = best.h264 {
                    info = Some(v);
                }
            }
            CodecFormat::H265 => {
                if let Some(v) = best.h265 {
                    info = Some(v);
                }
            }
            _ => {}
        }
        info
    }

    pub fn encode(&mut self, yuv: &[u8], ms: i64) -> ResultType<Vec<EncodeFrame>> {
        match self.encoder.encode(yuv, ms) {
            Ok(v) => {
                let mut data = Vec::<EncodeFrame>::new();
                data.append(v);
                Ok(data)
            }
            Err(code) => Err(anyhow!("RAM encode failed: {}", code)),
        }
    }

    fn rate_control(_config: &HwRamEncoderConfig) -> RateControl {
        #[cfg(target_os = "android")]
        if _config.name.contains("mediacodec") {
            return RC_VBR;
        }
        if _config.name.contains("nvenc") || _config.name.contains("amf") {
            return RC_VBR;
        }
        RC_CBR
    }

    pub fn bitrate(name: &str, width: usize, height: usize, ratio: f32) -> u32 {
        Self::calc_bitrate(width, height, ratio, name.contains("h264"))
    }

    pub fn calc_bitrate(width: usize, height: usize, ratio: f32, h264: bool) -> u32 {
        let base = base_bitrate(width as _, height as _) as f32 * ratio;
        let threshold = 2000.0;
        let decay_rate = 0.001; // 1000 * 0.001 = 1
        let factor: f32 = if cfg!(target_os = "android") {
            // https://stackoverflow.com/questions/26110337/what-are-valid-bit-rates-to-set-for-mediacodec?rq=3
            if base > threshold {
                1.0 + 4.0 / (1.0 + (base - threshold) * decay_rate)
            } else {
                5.0
            }
        } else if h264 {
            if base > threshold {
                1.0 + 1.0 / (1.0 + (base - threshold) * decay_rate)
            } else {
                2.0
            }
        } else {
            if base > threshold {
                1.0 + 0.5 / (1.0 + (base - threshold) * decay_rate)
            } else {
                1.5
            }
        };
        (base * factor) as u32
    }

    pub fn check_bitrate_range(_config: &HwRamEncoderConfig, bitrate: u32) -> u32 {
        #[cfg(target_os = "android")]
        if _config.name.contains("mediacodec") {
            let info = crate::android::ffi::get_codec_info();
            if let Some(info) = info {
                if let Some(codec) = info
                    .codecs
                    .iter()
                    .find(|c| Some(c.name.clone()) == _config.mc_name && c.is_encoder)
                {
                    if codec.max_bitrate > codec.min_bitrate {
                        if bitrate > codec.max_bitrate {
                            return codec.max_bitrate;
                        }
                        if bitrate < codec.min_bitrate {
                            return codec.min_bitrate;
                        }
                    }
                }
            }
        }
        bitrate
    }
}

pub struct HwRamDecoder {
    decoder: Decoder,
    pub info: CodecInfo,
}

impl HwRamDecoder {
    fn soft_codec_info(format: CodecFormat) -> Option<CodecInfo> {
        let soft = CodecInfo::soft();
        match format {
            CodecFormat::H264 => soft.h264,
            CodecFormat::H265 => soft.h265,
            _ => None,
        }
    }

    pub fn try_get(format: CodecFormat) -> Option<CodecInfo> {
        let mut info = Self::soft_codec_info(format);
        if enable_hwcodec_option() {
            let best = CodecInfo::prioritized(HwCodecConfig::get().ram_decode);
            match format {
                CodecFormat::H264 => {
                    if let Some(v) = best.h264 {
                        info = Some(v);
                    }
                }
                CodecFormat::H265 => {
                    if let Some(v) = best.h265 {
                        info = Some(v);
                    }
                }
                _ => {}
            }
        }
        info
    }

    pub fn new(format: CodecFormat) -> ResultType<Self> {
        let info = HwRamDecoder::try_get(format);
        log::info!("try create {info:?} ram decoder");
        let Some(info) = info else {
            bail!("unsupported format: {:?}", format);
        };
        let thread_count = codec_thread_num(16) as _;
        let ctx = DecodeContext {
            name: info.name.clone(),
            device_type: info.hwdevice.clone(),
            thread_count,
        };
        match Decoder::new(ctx) {
            Ok(decoder) => Ok(HwRamDecoder { decoder, info }),
            Err(_) => {
                HwCodecConfig::clear(false, false);
                let is_hw = info.hwdevice != hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE
                    || info.priority != ::hwcodec::ffmpeg_ram::Priority::Soft as i32;
                if is_hw {
                    if let Some(soft_info) = Self::soft_codec_info(format).filter(|s| s != &info) {
                        log::warn!(
                            "hw ram decoder {} failed, falling back to soft {}",
                            info.name,
                            soft_info.name
                        );
                        let soft_ctx = DecodeContext {
                            name: soft_info.name.clone(),
                            device_type: soft_info.hwdevice.clone(),
                            thread_count,
                        };
                        if let Ok(decoder) = Decoder::new(soft_ctx) {
                            return Ok(HwRamDecoder {
                                decoder,
                                info: soft_info,
                            });
                        }
                    }
                }
                Err(anyhow!(format!("Failed to create decoder")))
            }
        }
    }
    pub fn is_hwaccel(&self) -> bool {
        self.decoder.is_hwaccel()
    }

    pub fn decode<'a>(&'a mut self, data: &[u8]) -> ResultType<Vec<HwRamDecoderImage<'a>>> {
        match self.decoder.decode(data) {
            Ok(v) => Ok(v.iter().map(|f| HwRamDecoderImage { frame: f }).collect()),
            Err(e) => Err(anyhow!(e)),
        }
    }
}

pub struct HwRamDecoderImage<'a> {
    frame: &'a DecodeFrame,
}

impl HwRamDecoderImage<'_> {
    pub fn chroma(&self) -> base::message_proto::Chroma {
        if self.frame.pixfmt == AVPixelFormat::AV_PIX_FMT_YUV444P {
            base::message_proto::Chroma::I444
        } else {
            base::message_proto::Chroma::I420
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    pub fn to_fmt(&self, rgb: &mut ImageRgb, i420: &mut Vec<u8>) -> ResultType<()> {
        let frame = self.frame;
        let width = frame.width;
        let height = frame.height;
        rgb.w = width as _;
        rgb.h = height as _;
        let dst_align = rgb.align();
        let bytes_per_row = (rgb.w * 4 + dst_align - 1) & !(dst_align - 1);
        rgb.raw.resize(rgb.h * bytes_per_row, 0);
        match frame.pixfmt {
            AVPixelFormat::AV_PIX_FMT_NV12 => {
                // I420ToARGB is much faster than NV12ToARGB in tests on Windows
                if cfg!(windows) {
                    let Ok((linesize_i420, offset_i420, len_i420)) = ffmpeg_linesize_offset_length(
                        AVPixelFormat::AV_PIX_FMT_YUV420P,
                        width as _,
                        height as _,
                        HW_STRIDE_ALIGN,
                    ) else {
                        bail!("failed to get i420 linesize, offset, length");
                    };
                    i420.resize(len_i420 as _, 0);
                    let i420_offset_y = unsafe { i420.as_ptr().add(0) as _ };
                    let i420_offset_u = unsafe { i420.as_ptr().add(offset_i420[0] as _) as _ };
                    let i420_offset_v = unsafe { i420.as_ptr().add(offset_i420[1] as _) as _ };
                    call_yuv!(NV12ToI420(
                        frame.data[0].as_ptr(),
                        frame.linesize[0],
                        frame.data[1].as_ptr(),
                        frame.linesize[1],
                        i420_offset_y,
                        linesize_i420[0],
                        i420_offset_u,
                        linesize_i420[1],
                        i420_offset_v,
                        linesize_i420[2],
                        width,
                        height,
                    ));
                    let f = match rgb.fmt() {
                        ImageFormat::ARGB => I420ToARGB,
                        ImageFormat::ABGR => I420ToABGR,
                        _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                    };
                    call_yuv!(f(
                        i420_offset_y,
                        linesize_i420[0],
                        i420_offset_u,
                        linesize_i420[1],
                        i420_offset_v,
                        linesize_i420[2],
                        rgb.raw.as_mut_ptr(),
                        bytes_per_row as _,
                        width,
                        height,
                    ));
                } else {
                    let f = match rgb.fmt() {
                        ImageFormat::ARGB => NV12ToARGB,
                        ImageFormat::ABGR => NV12ToABGR,
                        _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                    };
                    call_yuv!(f(
                        frame.data[0].as_ptr(),
                        frame.linesize[0],
                        frame.data[1].as_ptr(),
                        frame.linesize[1],
                        rgb.raw.as_mut_ptr(),
                        bytes_per_row as _,
                        width,
                        height,
                    ));
                }
            }
            AVPixelFormat::AV_PIX_FMT_YUV420P => {
                let f = match rgb.fmt() {
                    ImageFormat::ARGB => I420ToARGB,
                    ImageFormat::ABGR => I420ToABGR,
                    _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                };
                call_yuv!(f(
                    frame.data[0].as_ptr(),
                    frame.linesize[0],
                    frame.data[1].as_ptr(),
                    frame.linesize[1],
                    frame.data[2].as_ptr(),
                    frame.linesize[2],
                    rgb.raw.as_mut_ptr(),
                    bytes_per_row as _,
                    width,
                    height,
                ));
            }
            AVPixelFormat::AV_PIX_FMT_YUV444P => {
                let f = match rgb.fmt() {
                    ImageFormat::ARGB => I444ToARGB,
                    ImageFormat::ABGR => I444ToABGR,
                    _ => bail!("unsupported format: {:?} -> {:?}", frame.pixfmt, rgb.fmt()),
                };
                call_yuv!(f(
                    frame.data[0].as_ptr(),
                    frame.linesize[0],
                    frame.data[1].as_ptr(),
                    frame.linesize[1],
                    frame.data[2].as_ptr(),
                    frame.linesize[2],
                    rgb.raw.as_mut_ptr(),
                    bytes_per_row as _,
                    width,
                    height,
                ));
            }
        }
        Ok(())
    }
}

#[cfg(target_os = "android")]
static ANDROID_HW_DECODE_DISABLED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

#[cfg(any(target_os = "android", test))]
struct AndroidMediaCodecEntry<'a> {
    name: &'a str,
    is_encoder: bool,
    hw: Option<bool>,
    mime_type: &'a str,
    nv12: bool,
    low_latency: Option<bool>,
    max_width: usize,
    max_height: usize,
}

#[cfg(any(target_os = "android", test))]
fn get_mime_type(codec: DataFormat) -> &'static str {
    match codec {
        DataFormat::VP8 => "video/x-vnd.on2.vp8",
        DataFormat::VP9 => "video/x-vnd.on2.vp9",
        DataFormat::AV1 => "video/av01",
        DataFormat::H264 => "video/avc",
        DataFormat::H265 => "video/hevc",
    }
}

#[cfg(any(target_os = "android", test))]
fn build_android_hwcodec_config(
    w: usize,
    h: usize,
    codecs: &[AndroidMediaCodecEntry<'_>],
    hw_decode_disabled: bool,
) -> HwCodecConfig {
    struct T {
        name_prefix: &'static str,
        data_format: DataFormat,
    }
    let ts = [
        T {
            name_prefix: "h264",
            data_format: DataFormat::H264,
        },
        T {
            name_prefix: "hevc",
            data_format: DataFormat::H265,
        },
    ];
    let mut e = vec![];
    let mut d = vec![];
    let screen_wh = std::cmp::max(w, h);
    for t in &ts {
        let mime = get_mime_type(t.data_format);
        let enc_codecs: Vec<_> = codecs
            .iter()
            .filter(|c| c.is_encoder && c.mime_type == mime && c.nv12 && c.hw == Some(true))
            .collect();
        let mut best = None;
        if let Some(codec) = enc_codecs
            .iter()
            .find(|c| c.max_width >= screen_wh && c.max_height >= screen_wh)
        {
            best = Some(codec.name.to_owned());
        } else {
            let mut max_area = 0usize;
            for codec in enc_codecs.iter() {
                let area = codec.max_width.saturating_mul(codec.max_height);
                if area > max_area {
                    best = Some(codec.name.to_owned());
                    max_area = area;
                }
            }
        }
        if let Some(best) = best {
            e.push(CodecInfo {
                name: format!("{}_mediacodec", t.name_prefix),
                mc_name: Some(best),
                format: t.data_format,
                hwdevice: hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE,
                priority: 0,
            });
        }

        if !hw_decode_disabled {
            if let Some(best) = codecs
                .iter()
                .filter(|c| !c.is_encoder && c.mime_type == mime && c.hw == Some(true))
                .max_by_key(|c| {
                    (
                        c.low_latency == Some(true),
                        c.max_width.saturating_mul(c.max_height),
                    )
                })
            {
                d.push(CodecInfo {
                    name: format!("{}_mediacodec", t.name_prefix),
                    mc_name: Some(best.name.to_owned()),
                    format: t.data_format,
                    hwdevice: hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE,
                    priority: hwcodec::ffmpeg_ram::Priority::Good as i32,
                });
            }
        }
    }
    HwCodecConfig {
        ram_encode: e,
        ram_decode: d,
        ..Default::default()
    }
}

#[derive(Debug, Default, Serialize, Deserialize, Clone)]
pub struct HwCodecConfig {
    #[serde(default)]
    pub signature: u64,
    #[serde(default)]
    pub ram_encode: Vec<CodecInfo>,
    #[serde(default)]
    pub ram_decode: Vec<CodecInfo>,
    #[cfg(feature = "vram")]
    #[serde(default)]
    pub vram_encode: Vec<hwcodec::vram::FeatureContext>,
    #[cfg(feature = "vram")]
    #[serde(default)]
    pub vram_decode: Vec<hwcodec::vram::DecodeContext>,
}

// HwCodecConfig2 is used to store the config in json format,
// confy can't serde HwCodecConfig successfully if the non-first struct Vec is empty due to old toml version.
// struct T { a: Vec<A>, b: Vec<String>} will fail if b is empty, but struct T { a: Vec<String>, b: Vec<String>} is ok.
#[derive(Debug, Default, Serialize, Deserialize, Clone)]
struct HwCodecConfig2 {
    #[serde(default)]
    pub config: String,
}

// ipc server process start check process once, other process get from ipc server once
// install: --server start check process, check process send to --server,  ui get from --server
// portable: ui start check process, check process send to ui
// sciter and unilink: get from ipc server
impl HwCodecConfig {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn apply_config(config: HwCodecConfig) {
        *CONFIG.lock().unwrap() = Some(config);
        *CONFIG_SET_BY_IPC.lock().unwrap() = true;
        crate::codec::Encoder::update(crate::codec::EncodingUpdate::Check);
    }

    #[cfg(all(test, not(any(target_os = "android", target_os = "ios"))))]
    pub(crate) fn set_for_test(config: Option<HwCodecConfig>) {
        HwRamEncoder::reset_i444_disabled_for_test();
        match config {
            Some(config) => Self::apply_config(config),
            None => {
                *CONFIG.lock().unwrap() = None;
                *CONFIG_SET_BY_IPC.lock().unwrap() = false;
            }
        }
    }

    #[cfg(all(test, any(target_os = "android", target_os = "ios")))]
    pub(crate) fn set_for_test(config: Option<HwCodecConfig>) {
        HwRamEncoder::reset_i444_disabled_for_test();
        *TEST_CONFIG.lock().unwrap() = config;
        crate::codec::Encoder::update(crate::codec::EncodingUpdate::Check);
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn set(config: String) {
        let config = serde_json::from_str(&config).unwrap_or_default();
        log::info!("set hwcodec config");
        log::debug!("{config:?}");
        #[cfg(any(windows, target_os = "macos"))]
        hbb_common::config::common_store(
            &HwCodecConfig2 {
                config: serde_json::to_string_pretty(&config).unwrap_or_default(),
            },
            "_hwcodec",
        );
        Self::apply_config(config);
    }

    pub fn get() -> HwCodecConfig {
        #[cfg(all(test, any(target_os = "android", target_os = "ios")))]
        if let Some(c) = TEST_CONFIG.lock().unwrap().clone() {
            return c;
        }
        #[cfg(target_os = "android")]
        {
            let info = crate::android::ffi::get_codec_info();
            log::info!("all codec info: {info:?}");
            let hw_decode_disabled =
                ANDROID_HW_DECODE_DISABLED.load(std::sync::atomic::Ordering::Relaxed);
            let cfg = if let Some(info) = info.as_ref() {
                let entries: Vec<AndroidMediaCodecEntry<'_>> = info
                    .codecs
                    .iter()
                    .map(|c| AndroidMediaCodecEntry {
                        name: &c.name,
                        is_encoder: c.is_encoder,
                        hw: c.hw,
                        mime_type: &c.mime_type,
                        nv12: c.nv12,
                        low_latency: c.low_latency,
                        max_width: c.max_width,
                        max_height: c.max_height,
                    })
                    .collect();
                build_android_hwcodec_config(info.w, info.h, &entries, hw_decode_disabled)
            } else {
                HwCodecConfig::default()
            };
            log::debug!("e: {:?}, d: {:?}", cfg.ram_encode, cfg.ram_decode);
            cfg
        }
        #[cfg(any(windows, target_os = "macos"))]
        {
            let config = CONFIG.lock().unwrap().clone();
            match config {
                Some(c) => c,
                None => {
                    log::info!("try load cached hwcodec config");
                    let c = hbb_common::config::common_load::<HwCodecConfig2>("_hwcodec");
                    let c: HwCodecConfig = serde_json::from_str(&c.config).unwrap_or_default();
                    let new_signature = hwcodec::common::get_gpu_signature();
                    if c.signature == new_signature {
                        log::debug!("load cached hwcodec config: {c:?}");
                        *CONFIG.lock().unwrap() = Some(c.clone());
                        c
                    } else {
                        log::info!(
                            "gpu signature changed, {} -> {}",
                            c.signature,
                            new_signature
                        );
                        HwCodecConfig::default()
                    }
                }
            }
        }
        #[cfg(target_os = "linux")]
        {
            CONFIG.lock().unwrap().clone().unwrap_or_default()
        }
        #[cfg(target_os = "ios")]
        {
            HwCodecConfig::default()
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn get_set_value() -> Option<HwCodecConfig> {
        let set = CONFIG_SET_BY_IPC.lock().unwrap().clone();
        if set {
            CONFIG.lock().unwrap().clone()
        } else {
            None
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn already_set() -> bool {
        CONFIG_SET_BY_IPC.lock().unwrap().clone()
    }

    pub fn clear(vram: bool, encode: bool) {
        log::info!("clear hwcodec config, vram: {vram}, encode: {encode}");
        #[cfg(target_os = "android")]
        if encode {
            crate::android::ffi::clear_codec_info();
            crate::codec::Encoder::update(crate::codec::EncodingUpdate::Check);
        } else {
            ANDROID_HW_DECODE_DISABLED.store(true, std::sync::atomic::Ordering::Relaxed);
        }
        #[cfg(not(target_os = "android"))]
        {
            let mut c = CONFIG.lock().unwrap();
            if let Some(c) = c.as_mut() {
                if vram {
                    #[cfg(feature = "vram")]
                    if encode {
                        c.vram_encode = vec![];
                    } else {
                        c.vram_decode = vec![];
                    }
                } else {
                    if encode {
                        c.ram_encode = vec![];
                    } else {
                        c.ram_decode = vec![];
                    }
                }
            }
            drop(c);
            crate::codec::Encoder::update(crate::codec::EncodingUpdate::Check);
        }
    }
}

pub fn check_available_hwcodec() -> String {
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    hwcodec::common::setup_parent_death_signal();
    let ctx = EncodeContext {
        name: String::from(""),
        mc_name: None,
        width: 1280,
        height: 720,
        pixfmt: DEFAULT_PIXFMT,
        align: HW_STRIDE_ALIGN as _,
        kbs: 1000,
        fps: DEFAULT_FPS,
        gop: DEFAULT_GOP,
        quality: DEFAULT_HW_QUALITY,
        rc: RC_CBR,
        q: -1,
        thread_count: 4,
    };
    #[cfg(feature = "vram")]
    let vram = crate::vram::check_available_vram();
    #[cfg(feature = "vram")]
    let vram_string = vram.2;
    #[cfg(not(feature = "vram"))]
    let vram_string = "".to_owned();
    let c = HwCodecConfig {
        ram_encode: Encoder::available_encoders(ctx, Some(vram_string)),
        ram_decode: Decoder::available_decoders(),
        #[cfg(feature = "vram")]
        vram_encode: vram.0,
        #[cfg(feature = "vram")]
        vram_decode: vram.1,
        signature: hwcodec::common::get_gpu_signature(),
    };
    log::debug!("{c:?}");
    serde_json::to_string(&c).unwrap_or_default()
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn start_check_process() {
    if !enable_hwcodec_option() || HwCodecConfig::already_set() {
        return;
    }
    use hbb_common::allow_err;
    use std::sync::Once;
    let f = || {
        if let Ok(exe) = std::env::current_exe() {
            if let Some(_) = exe.file_name().to_owned() {
                let arg = "--check-hwcodec-config";
                if let Ok(mut child) = std::process::Command::new(exe).arg(arg).spawn() {
                    #[cfg(windows)]
                    hwcodec::common::child_exit_when_parent_exit(child.id());
                    // wait up to 30 seconds, it maybe slow on windows startup for poorly performing machines
                    for _ in 0..30 {
                        std::thread::sleep(std::time::Duration::from_secs(1));
                        if let Ok(Some(_)) = child.try_wait() {
                            break;
                        }
                    }
                    allow_err!(child.kill());
                    std::thread::sleep(std::time::Duration::from_millis(30));
                    match child.try_wait() {
                        Ok(Some(status)) => {
                            log::info!("Check hwcodec config, exit with: {status}")
                        }
                        Ok(None) => {
                            log::info!(
                                "Check hwcodec config, status not ready yet, let's really wait"
                            );
                            let res = child.wait();
                            log::info!("Check hwcodec config, wait result: {res:?}");
                        }
                        Err(e) => {
                            log::error!("Check hwcodec config, error attempting to wait: {e}")
                        }
                    }
                }
            }
        };
    };
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        std::thread::spawn(f);
    });
}

#[cfg(test)]
mod android_hwcodec_tests {
    use super::*;

    fn sample_codecs() -> Vec<AndroidMediaCodecEntry<'static>> {
        vec![
            AndroidMediaCodecEntry {
                name: "c2.qti.avc.encoder",
                is_encoder: true,
                hw: Some(true),
                mime_type: "video/avc",
                nv12: true,
                low_latency: None,
                max_width: 3840,
                max_height: 2160,
            },
            AndroidMediaCodecEntry {
                name: "c2.android.avc.decoder",
                is_encoder: false,
                hw: Some(false),
                mime_type: "video/avc",
                nv12: true,
                low_latency: Some(true),
                max_width: 3840,
                max_height: 2160,
            },
            AndroidMediaCodecEntry {
                name: "c2.qti.avc.decoder",
                is_encoder: false,
                hw: Some(true),
                mime_type: "video/avc",
                nv12: true,
                low_latency: Some(false),
                max_width: 3840,
                max_height: 2160,
            },
            AndroidMediaCodecEntry {
                name: "c2.qti.avc.decoder.low_latency",
                is_encoder: false,
                hw: Some(true),
                mime_type: "video/avc",
                nv12: true,
                low_latency: Some(true),
                max_width: 1920,
                max_height: 1080,
            },
            AndroidMediaCodecEntry {
                name: "c2.qti.hevc.decoder",
                is_encoder: false,
                hw: Some(true),
                mime_type: "video/hevc",
                nv12: true,
                low_latency: None,
                max_width: 3840,
                max_height: 2160,
            },
        ]
    }

    #[test]
    fn build_android_hwcodec_config_populates_ram_decode_and_prefers_low_latency_hw() {
        let codecs = sample_codecs();
        let cfg = build_android_hwcodec_config(1920, 1080, &codecs, false);

        assert_eq!(cfg.ram_encode.len(), 1);
        assert_eq!(cfg.ram_encode[0].name, "h264_mediacodec");
        assert_eq!(
            cfg.ram_encode[0].mc_name.as_deref(),
            Some("c2.qti.avc.encoder")
        );

        assert_eq!(cfg.ram_decode.len(), 2);
        assert_eq!(cfg.ram_decode[0].name, "h264_mediacodec");
        assert_eq!(
            cfg.ram_decode[0].mc_name.as_deref(),
            Some("c2.qti.avc.decoder.low_latency")
        );
        assert_eq!(
            cfg.ram_decode[0].priority,
            hwcodec::ffmpeg_ram::Priority::Good as i32
        );
        assert_eq!(cfg.ram_decode[1].name, "hevc_mediacodec");
        assert_eq!(
            cfg.ram_decode[1].mc_name.as_deref(),
            Some("c2.qti.hevc.decoder")
        );
    }

    #[test]
    fn build_android_hwcodec_config_disables_ram_decode_without_clearing_ram_encode() {
        let codecs = sample_codecs();
        let cfg = build_android_hwcodec_config(1920, 1080, &codecs, true);

        assert!(cfg.ram_decode.is_empty());
        assert_eq!(cfg.ram_encode.len(), 1);
        assert_eq!(
            cfg.ram_encode[0].mc_name.as_deref(),
            Some("c2.qti.avc.encoder")
        );
    }
}
