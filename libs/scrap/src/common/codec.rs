use std::{
    collections::HashMap,
    ops::{Deref, DerefMut},
    sync::{
        atomic::{AtomicU32, Ordering},
        Arc, Mutex,
    },
    time::Instant,
};

#[cfg(feature = "hwcodec")]
use crate::hwcodec::*;
#[cfg(feature = "mediacodec")]
use crate::mediacodec::{MediaCodecDecoder, H264_DECODER_SUPPORT, H265_DECODER_SUPPORT};
#[cfg(feature = "vram")]
use crate::vram::*;
use crate::{
    aom::{self, AomDecoder, AomEncoder, AomEncoderConfig},
    common::GoogleImage,
    vpxcodec::{self, VpxDecoder, VpxDecoderConfig, VpxEncoder, VpxEncoderConfig, VpxVideoCodecId},
    CodecFormat, EncodeInput, EncodeYuvFormat, ImageRgb, ImageTexture,
};

use base::message_proto::{
    supported_decoding::PreferCodec, video_frame, Chroma, CodecAbility, EncodedVideoFrames,
    SupportedDecoding, SupportedEncoding, VideoFrame,
};
#[cfg(any(
    feature = "hwcodec",
    feature = "mediacodec",
    feature = "vram",
    target_os = "windows"
))]
use hbb_common::config::option2bool;
use hbb_common::{
    anyhow::anyhow,
    bail,
    config::{Config, PeerConfig},
    lazy_static, log,
    sysinfo::System,
    ResultType,
};

lazy_static::lazy_static! {
    static ref PEER_DECODINGS: Arc<Mutex<HashMap<i32, SupportedDecoding>>> = Default::default();
    static ref ENCODE_CODEC_FORMAT: Arc<Mutex<CodecFormat>> = Arc::new(Mutex::new(CodecFormat::VP9));
    static ref THREAD_LOG_TIME: Arc<Mutex<Option<Instant>>> = Arc::new(Mutex::new(None));
    static ref USABLE_ENCODING: Arc<Mutex<Option<SupportedEncoding>>> = Arc::new(Mutex::new(None));
}

static TARGET_ENCODE_FPS: AtomicU32 = AtomicU32::new(30);

pub(crate) fn target_encode_fps() -> i32 {
    TARGET_ENCODE_FPS.load(Ordering::Relaxed).clamp(1, 120) as i32
}

pub const ENCODE_NEED_SWITCH: &'static str = "ENCODE_NEED_SWITCH";

#[derive(Debug, Clone)]
pub enum EncoderCfg {
    VPX(VpxEncoderConfig),
    AOM(AomEncoderConfig),
    #[cfg(feature = "hwcodec")]
    HWRAM(HwRamEncoderConfig),
    #[cfg(feature = "vram")]
    VRAM(VRamEncoderConfig),
}

pub trait EncoderApi {
    fn new(cfg: EncoderCfg, i444: bool) -> ResultType<Self>
    where
        Self: Sized;

    fn encode_to_message(&mut self, frame: EncodeInput, ms: i64) -> ResultType<VideoFrame>;

    fn yuvfmt(&self) -> EncodeYuvFormat;

    #[cfg(feature = "vram")]
    fn input_texture(&self) -> bool;

    fn set_quality(&mut self, ratio: f32) -> ResultType<()>;

    fn set_framerate(&mut self, _fps: u32) -> ResultType<()> {
        Ok(())
    }

    fn bitrate(&self) -> u32;

    fn support_changing_quality(&self) -> bool;

    fn latency_free(&self) -> bool;

    fn is_hardware(&self) -> bool;

    fn disable(&self);
}

pub struct Encoder {
    pub codec: Box<dyn EncoderApi>,
}

impl Deref for Encoder {
    type Target = Box<dyn EncoderApi>;

    fn deref(&self) -> &Self::Target {
        &self.codec
    }
}

impl DerefMut for Encoder {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.codec
    }
}

pub struct Decoder {
    vp8: Option<VpxDecoder>,
    vp9: Option<VpxDecoder>,
    av1: Option<AomDecoder>,
    #[cfg(feature = "hwcodec")]
    h264_ram: Option<HwRamDecoder>,
    #[cfg(feature = "hwcodec")]
    h265_ram: Option<HwRamDecoder>,
    #[cfg(feature = "vram")]
    h264_vram: Option<VRamDecoder>,
    #[cfg(feature = "vram")]
    h265_vram: Option<VRamDecoder>,
    #[cfg(feature = "vram")]
    vram_luid: Option<i64>,
    #[cfg(feature = "vram")]
    vram_fallback_active: bool,
    #[cfg(feature = "vram")]
    vram_fallback_seen_i444: bool,
    #[cfg(feature = "vram")]
    vram_restore_on_keyframe: bool,
    #[cfg(feature = "mediacodec")]
    h264_media_codec: MediaCodecDecoder,
    #[cfg(feature = "mediacodec")]
    h265_media_codec: MediaCodecDecoder,
    format: CodecFormat,
    valid: bool,
    #[cfg(feature = "hwcodec")]
    i420: Vec<u8>,
}

#[derive(Debug, Clone)]
pub enum EncodingUpdate {
    Update(i32, SupportedDecoding),
    Remove(i32),
    NewOnlyVP9(i32),
    Check,
}

impl Encoder {
    pub fn new(config: EncoderCfg, i444: bool) -> ResultType<Encoder> {
        log::info!("new encoder: {config:?}, i444: {i444}");
        match config {
            EncoderCfg::VPX(_) => Ok(Encoder {
                codec: Box::new(VpxEncoder::new(config, i444)?),
            }),
            EncoderCfg::AOM(_) => Ok(Encoder {
                codec: Box::new(AomEncoder::new(config, i444)?),
            }),

            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(_) => match HwRamEncoder::new(config, i444) {
                Ok(hw) => Ok(Encoder {
                    codec: Box::new(hw),
                }),
                Err(e) => {
                    if i444 {
                        log::warn!("new hw 4:4:4 encoder failed: {e:?}, renegotiating without clearing 4:2:0 hw config");
                        Self::update(EncodingUpdate::Check);
                    } else {
                        log::error!("new hw encoder failed: {e:?}, clear config");
                        HwCodecConfig::clear(false, true);
                        *ENCODE_CODEC_FORMAT.lock().unwrap() = CodecFormat::VP9;
                    }
                    Err(e)
                }
            },
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(_) => match VRamEncoder::new(config, i444) {
                Ok(tex) => Ok(Encoder {
                    codec: Box::new(tex),
                }),
                Err(e) => {
                    log::error!("new vram encoder failed: {e:?}, clear config");
                    Self::handle_vram_init_failure();
                    Err(e)
                }
            },
        }
    }

    #[cfg(feature = "vram")]
    fn handle_vram_init_failure() {
        HwCodecConfig::clear(true, true);
        #[cfg(feature = "hwcodec")]
        let hwram_usable = {
            let negotiated = Self::negotiated_codec();
            enable_hwcodec_option()
                && matches!(negotiated, CodecFormat::H264 | CodecFormat::H265)
                && HwRamEncoder::try_get(negotiated).is_some()
        };
        #[cfg(not(feature = "hwcodec"))]
        let hwram_usable = false;
        if !hwram_usable {
            *ENCODE_CODEC_FORMAT.lock().unwrap() = CodecFormat::VP9;
        }
    }

    pub fn update(update: EncodingUpdate) {
        log::info!("update:{:?}", update);
        let mut decodings = PEER_DECODINGS.lock().unwrap();
        match update {
            EncodingUpdate::Update(id, decoding) => {
                decodings.insert(id, decoding);
            }
            EncodingUpdate::Remove(id) => {
                decodings.remove(&id);
            }
            EncodingUpdate::NewOnlyVP9(id) => {
                decodings.insert(
                    id,
                    SupportedDecoding {
                        ability_vp9: 1,
                        ..Default::default()
                    },
                );
            }
            EncodingUpdate::Check => {}
        }

        let vp8_useable = decodings.len() > 0 && decodings.iter().all(|(_, s)| s.ability_vp8 > 0);
        let av1_useable = decodings.len() > 0
            && decodings.iter().all(|(_, s)| s.ability_av1 > 0)
            && !disable_av1();
        let _all_support_h264_decoding =
            decodings.len() > 0 && decodings.iter().all(|(_, s)| s.ability_h264 > 0);
        let _all_support_h265_decoding =
            decodings.len() > 0 && decodings.iter().all(|(_, s)| s.ability_h265 > 0);
        #[allow(unused_mut)]
        let mut h264vram_encoding = false;
        #[allow(unused_mut)]
        let mut h265vram_encoding = false;
        #[cfg(feature = "vram")]
        if enable_vram_option(true) {
            if _all_support_h264_decoding {
                if VRamEncoder::available(CodecFormat::H264).len() > 0 {
                    h264vram_encoding = true;
                }
            }
            if _all_support_h265_decoding {
                if VRamEncoder::available(CodecFormat::H265).len() > 0 {
                    h265vram_encoding = true;
                }
            }
        }
        #[allow(unused_mut)]
        let mut h264hw_encoding: Option<String> = None;
        #[allow(unused_mut)]
        let mut h265hw_encoding: Option<String> = None;
        #[cfg(feature = "hwcodec")]
        if enable_hwcodec_option() {
            if _all_support_h264_decoding {
                h264hw_encoding =
                    HwRamEncoder::try_get(CodecFormat::H264).map_or(None, |c| Some(c.name));
            }
            if _all_support_h265_decoding {
                h265hw_encoding =
                    HwRamEncoder::try_get(CodecFormat::H265).map_or(None, |c| Some(c.name));
            }
        }
        let h264_useable =
            _all_support_h264_decoding && (h264vram_encoding || h264hw_encoding.is_some());
        let h265_useable =
            _all_support_h265_decoding && (h265vram_encoding || h265hw_encoding.is_some());
        #[cfg(feature = "hwcodec")]
        let h264_hw_i444 = h264hw_encoding
            .as_deref()
            .is_some_and(|name| HwRamEncoder::name_supports_i444(name, CodecFormat::H264));
        #[cfg(not(feature = "hwcodec"))]
        let h264_hw_i444 = false;
        #[cfg(feature = "hwcodec")]
        let h265_hw_i444 = h265hw_encoding
            .as_deref()
            .is_some_and(|name| HwRamEncoder::name_supports_i444(name, CodecFormat::H265));
        #[cfg(not(feature = "hwcodec"))]
        let h265_hw_i444 = false;
        let mut format = ENCODE_CODEC_FORMAT.lock().unwrap();
        let preferences: Vec<_> = decodings
            .iter()
            .filter(|(_, s)| {
                s.prefer == PreferCodec::VP9.into()
                    || s.prefer == PreferCodec::VP8.into() && vp8_useable
                    || s.prefer == PreferCodec::AV1.into() && av1_useable
                    || s.prefer == PreferCodec::H264.into() && h264_useable
                    || s.prefer == PreferCodec::H265.into() && h265_useable
            })
            .map(|(_, s)| s.prefer)
            .collect();
        *USABLE_ENCODING.lock().unwrap() = Some(SupportedEncoding {
            vp8: vp8_useable,
            av1: av1_useable,
            h264: h264_useable,
            h265: h265_useable,
            i444: Some(CodecAbility {
                vp9: !decodings.is_empty() && decodings.values().all(|s| s.i444.vp9),
                av1: av1_useable && decodings.values().all(|s| s.i444.av1),
                h264: _all_support_h264_decoding
                    && h264_hw_i444
                    && decodings.values().all(|s| s.i444.h264),
                h265: _all_support_h265_decoding
                    && h265_hw_i444
                    && decodings.values().all(|s| s.i444.h265),
                ..Default::default()
            })
            .into(),
            ..Default::default()
        });
        // find the most frequent preference
        let mut counts = Vec::new();
        for pref in &preferences {
            match counts.iter_mut().find(|(p, _)| p == pref) {
                Some((_, count)) => *count += 1,
                None => counts.push((pref.clone(), 1)),
            }
        }
        let max_count = counts.iter().map(|(_, count)| *count).max().unwrap_or(0);
        let (most_frequent, _) = counts
            .into_iter()
            .find(|(_, count)| *count == max_count)
            .unwrap_or((PreferCodec::Auto.into(), 0));
        let preference = most_frequent.enum_value_or(PreferCodec::Auto);

        // auto: i444 (hw h265/h264 -> vp9/av1) when requested & supported, else h265 > h264 > av1/vp9/vp8
        let av1_test = Config::get_option(base::config::keys::OPTION_AV1_TEST) != "N";
        let prefer_i444 = !decodings.is_empty()
            && decodings
                .values()
                .all(|s| s.prefer_chroma == Chroma::I444.into());
        let i444_h265 = prefer_i444
            && _all_support_h265_decoding
            && h265_hw_i444
            && decodings.values().all(|s| s.i444.h265);
        let i444_h264 = prefer_i444
            && _all_support_h264_decoding
            && h264_hw_i444
            && decodings.values().all(|s| s.i444.h264);
        let i444_vp9 = prefer_i444 && decodings.values().all(|s| s.i444.vp9);
        let i444_av1 =
            prefer_i444 && av1_useable && av1_test && decodings.values().all(|s| s.i444.av1);
        let mut auto_codec = if i444_h265 {
            CodecFormat::H265
        } else if i444_h264 {
            CodecFormat::H264
        } else if i444_vp9 {
            CodecFormat::VP9
        } else if i444_av1 {
            CodecFormat::AV1
        } else if av1_useable && av1_test {
            CodecFormat::AV1
        } else {
            CodecFormat::VP9
        };
        if !(i444_h265 || i444_h264 || i444_vp9 || i444_av1) {
            if h264_useable {
                auto_codec = CodecFormat::H264;
            }
            if h265_useable {
                auto_codec = CodecFormat::H265;
            }
            if auto_codec == CodecFormat::VP9 || auto_codec == CodecFormat::AV1 {
                let mut system = System::new();
                system.refresh_memory();
                if vp8_useable && system.total_memory() <= 4 * 1024 * 1024 * 1024 {
                    // 4 Gb
                    auto_codec = CodecFormat::VP8
                }
            }
        }

        *format = match preference {
            PreferCodec::VP8 => CodecFormat::VP8,
            PreferCodec::VP9 => CodecFormat::VP9,
            PreferCodec::AV1 => CodecFormat::AV1,
            PreferCodec::H264 => {
                if h264vram_encoding || h264hw_encoding.is_some() {
                    CodecFormat::H264
                } else {
                    auto_codec
                }
            }
            PreferCodec::H265 => {
                if h265vram_encoding || h265hw_encoding.is_some() {
                    CodecFormat::H265
                } else {
                    auto_codec
                }
            }
            PreferCodec::Auto => auto_codec,
        };
        if decodings.len() > 0 {
            log::info!(
                "usable: vp8={vp8_useable}, av1={av1_useable}, h264={h264_useable}, h265={h265_useable}",
            );
            log::info!(
                "connection count: {}, used preference: {:?}, encoder: {:?}",
                decodings.len(),
                preference,
                *format
            )
        }
    }

    #[inline]
    pub fn negotiated_codec() -> CodecFormat {
        ENCODE_CODEC_FORMAT.lock().unwrap().clone()
    }

    #[inline]
    pub fn set_target_fps(fps: u32) {
        if fps > 0 {
            TARGET_ENCODE_FPS.store(fps.clamp(1, 120), Ordering::Relaxed);
        }
    }

    pub fn supported_encoding() -> SupportedEncoding {
        #[cfg(feature = "hwcodec")]
        let (h264_hw_i444, h265_hw_i444) = if enable_hwcodec_option() {
            (
                HwRamEncoder::supports_i444(CodecFormat::H264),
                HwRamEncoder::supports_i444(CodecFormat::H265),
            )
        } else {
            (false, false)
        };
        #[cfg(not(feature = "hwcodec"))]
        let (h264_hw_i444, h265_hw_i444) = (false, false);

        #[allow(unused_mut)]
        let mut encoding = SupportedEncoding {
            vp8: true,
            av1: !disable_av1(),
            i444: Some(CodecAbility {
                vp9: true,
                av1: true,
                h264: h264_hw_i444,
                h265: h265_hw_i444,
                ..Default::default()
            })
            .into(),
            ..Default::default()
        };
        #[cfg(feature = "hwcodec")]
        if enable_hwcodec_option() {
            encoding.h264 |= HwRamEncoder::try_get(CodecFormat::H264).is_some();
            encoding.h265 |= HwRamEncoder::try_get(CodecFormat::H265).is_some();
        }
        #[cfg(feature = "vram")]
        if enable_vram_option(true) {
            encoding.h264 |= VRamEncoder::available(CodecFormat::H264).len() > 0;
            encoding.h265 |= VRamEncoder::available(CodecFormat::H265).len() > 0;
        }
        encoding
    }

    pub fn usable_encoding() -> Option<SupportedEncoding> {
        USABLE_ENCODING.lock().unwrap().clone()
    }

    pub fn set_fallback(config: &EncoderCfg) {
        let format = match config {
            EncoderCfg::VPX(vpx) => match vpx.codec {
                VpxVideoCodecId::VP8 => CodecFormat::VP8,
                VpxVideoCodecId::VP9 => CodecFormat::VP9,
            },
            EncoderCfg::AOM(_) => CodecFormat::AV1,
            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(hw) => {
                let name = hw.name.to_lowercase();
                if name.contains("vp8") {
                    CodecFormat::VP8
                } else if name.contains("vp9") {
                    CodecFormat::VP9
                } else if name.contains("av1") {
                    CodecFormat::AV1
                } else if name.contains("h264") {
                    CodecFormat::H264
                } else {
                    CodecFormat::H265
                }
            }
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(vram) => match vram.feature.data_format {
                hwcodec::common::DataFormat::H264 => CodecFormat::H264,
                hwcodec::common::DataFormat::H265 => CodecFormat::H265,
                _ => {
                    log::error!(
                        "should not reach here, vram not support {:?}",
                        vram.feature.data_format
                    );
                    return;
                }
            },
        };
        let current = ENCODE_CODEC_FORMAT.lock().unwrap().clone();
        if current != format {
            log::info!("codec fallback: {:?} -> {:?}", current, format);
            *ENCODE_CODEC_FORMAT.lock().unwrap() = format;
        }
    }

    pub fn prefer_i444_for_hw(format: CodecFormat) -> bool {
        #[cfg(not(feature = "hwcodec"))]
        {
            let _ = format;
            return false;
        }
        #[cfg(feature = "hwcodec")]
        {
            if !enable_hwcodec_option() || !HwRamEncoder::supports_i444(format) {
                return false;
            }
            let decodings = PEER_DECODINGS.lock().unwrap().clone();
            if decodings.is_empty()
                || !decodings
                    .iter()
                    .all(|d| d.1.prefer_chroma == Chroma::I444.into())
            {
                return false;
            }
            match format {
                CodecFormat::H264 => decodings
                    .iter()
                    .all(|d| d.1.ability_h264 > 0 && d.1.i444.h264),
                CodecFormat::H265 => decodings
                    .iter()
                    .all(|d| d.1.ability_h265 > 0 && d.1.i444.h265),
                _ => false,
            }
        }
    }

    pub fn use_i444(config: &EncoderCfg) -> bool {
        let decodings = PEER_DECODINGS.lock().unwrap().clone();
        let prefer_i444 = decodings
            .iter()
            .all(|d| d.1.prefer_chroma == Chroma::I444.into());
        let i444_useable = match config {
            EncoderCfg::VPX(vpx) => match vpx.codec {
                VpxVideoCodecId::VP8 => false,
                VpxVideoCodecId::VP9 => decodings.iter().all(|d| d.1.i444.vp9),
            },
            EncoderCfg::AOM(_) => decodings.iter().all(|d| d.1.i444.av1),
            #[cfg(feature = "hwcodec")]
            EncoderCfg::HWRAM(hw) => {
                let lower = hw.name.to_lowercase();
                if lower.contains("h264") {
                    HwRamEncoder::name_supports_i444(&hw.name, CodecFormat::H264)
                        && decodings
                            .iter()
                            .all(|d| d.1.ability_h264 > 0 && d.1.i444.h264)
                } else if lower.contains("hevc") || lower.contains("h265") {
                    HwRamEncoder::name_supports_i444(&hw.name, CodecFormat::H265)
                        && decodings
                            .iter()
                            .all(|d| d.1.ability_h265 > 0 && d.1.i444.h265)
                } else {
                    false
                }
            }
            #[cfg(feature = "vram")]
            EncoderCfg::VRAM(_) => false,
        };
        prefer_i444 && i444_useable && !decodings.is_empty()
    }
}

impl Decoder {
    pub fn supported_decodings(
        id_for_perfer: Option<&str>,
        _use_texture_render: bool,
        _luid: Option<i64>,
        mark_unsupported: &Vec<CodecFormat>,
    ) -> SupportedDecoding {
        let (prefer, prefer_chroma) = Self::preference(id_for_perfer);

        #[cfg(all(feature = "hwcodec", not(any(target_os = "android", target_os = "ios"))))]
        let (h264_i444_dec, h265_i444_dec) = (
            !mark_unsupported.contains(&CodecFormat::H264)
                && HwRamDecoder::try_get(CodecFormat::H264).is_some(),
            !mark_unsupported.contains(&CodecFormat::H265)
                && HwRamDecoder::try_get(CodecFormat::H265).is_some(),
        );
        #[cfg(not(all(feature = "hwcodec", not(any(target_os = "android", target_os = "ios")))))]
        let (h264_i444_dec, h265_i444_dec) = (false, false);

        #[allow(unused_mut)]
        let mut decoding = SupportedDecoding {
            ability_vp8: 1,
            ability_vp9: 1,
            ability_av1: if disable_av1() { 0 } else { 1 },
            i444: Some(CodecAbility {
                vp9: true,
                av1: true,
                h264: h264_i444_dec,
                h265: h265_i444_dec,
                ..Default::default()
            })
            .into(),
            prefer: prefer.into(),
            prefer_chroma: prefer_chroma.into(),
            ..Default::default()
        };
        #[cfg(feature = "hwcodec")]
        {
            decoding.ability_h264 |= if HwRamDecoder::try_get(CodecFormat::H264).is_some() {
                1
            } else {
                0
            };
            decoding.ability_h265 |= if HwRamDecoder::try_get(CodecFormat::H265).is_some() {
                1
            } else {
                0
            };
        }
        #[cfg(feature = "vram")]
        if enable_vram_option(false) && _use_texture_render {
            decoding.ability_h264 |= if VRamDecoder::available(CodecFormat::H264, _luid).len() > 0 {
                1
            } else {
                0
            };
            decoding.ability_h265 |= if VRamDecoder::available(CodecFormat::H265, _luid).len() > 0 {
                1
            } else {
                0
            };
        }
        #[cfg(feature = "mediacodec")]
        if enable_hwcodec_option() {
            decoding.ability_h264 =
                if H264_DECODER_SUPPORT.load(std::sync::atomic::Ordering::SeqCst) {
                    1
                } else {
                    0
                };
            decoding.ability_h265 =
                if H265_DECODER_SUPPORT.load(std::sync::atomic::Ordering::SeqCst) {
                    1
                } else {
                    0
                };
        }
        for unsupported in mark_unsupported {
            match unsupported {
                CodecFormat::VP8 => decoding.ability_vp8 = 0,
                CodecFormat::VP9 => decoding.ability_vp9 = 0,
                CodecFormat::AV1 => decoding.ability_av1 = 0,
                CodecFormat::H264 => decoding.ability_h264 = 0,
                CodecFormat::H265 => decoding.ability_h265 = 0,
                _ => {}
            }
        }
        decoding
    }

    pub fn new(format: CodecFormat, _luid: Option<i64>) -> Decoder {
        log::info!("try create new decoder, format: {format:?}, _luid: {_luid:?}");
        let (mut vp8, mut vp9, mut av1) = (None, None, None);
        #[cfg(feature = "hwcodec")]
        let (mut h264_ram, mut h265_ram) = (None, None);
        #[cfg(feature = "vram")]
        let (mut h264_vram, mut h265_vram) = (None, None);
        #[cfg(feature = "mediacodec")]
        let (mut h264_media_codec, mut h265_media_codec) = (None, None);
        let mut valid = false;

        match format {
            CodecFormat::VP8 => {
                match VpxDecoder::new(VpxDecoderConfig {
                    codec: VpxVideoCodecId::VP8,
                }) {
                    Ok(v) => vp8 = Some(v),
                    Err(e) => log::error!("create VP8 decoder failed: {}", e),
                }
                valid = vp8.is_some();
            }
            CodecFormat::VP9 => {
                match VpxDecoder::new(VpxDecoderConfig {
                    codec: VpxVideoCodecId::VP9,
                }) {
                    Ok(v) => vp9 = Some(v),
                    Err(e) => log::error!("create VP9 decoder failed: {}", e),
                }
                valid = vp9.is_some();
            }
            CodecFormat::AV1 => {
                match AomDecoder::new() {
                    Ok(v) => av1 = Some(v),
                    Err(e) => log::error!("create AV1 decoder failed: {}", e),
                }
                valid = av1.is_some();
            }
            CodecFormat::H264 => {
                #[cfg(feature = "vram")]
                if !valid && enable_vram_option(false) && _luid.clone().unwrap_or_default() != 0 {
                    match VRamDecoder::new(format, _luid) {
                        Ok(v) => h264_vram = Some(v),
                        Err(e) => log::error!("create H264 vram decoder failed: {}", e),
                    }
                    valid = h264_vram.is_some();
                }
                #[cfg(feature = "hwcodec")]
                if !valid {
                    match HwRamDecoder::new(format) {
                        Ok(v) => h264_ram = Some(v),
                        Err(e) => log::error!("create H264 ram decoder failed: {}", e),
                    }
                    valid = h264_ram.is_some();
                }
                #[cfg(feature = "mediacodec")]
                if !valid && enable_hwcodec_option() {
                    h264_media_codec = MediaCodecDecoder::new(format);
                    if h264_media_codec.is_none() {
                        log::error!("create H264 media codec decoder failed");
                    }
                    valid = h264_media_codec.is_some();
                }
            }
            CodecFormat::H265 => {
                #[cfg(feature = "vram")]
                if !valid && enable_vram_option(false) && _luid.clone().unwrap_or_default() != 0 {
                    match VRamDecoder::new(format, _luid) {
                        Ok(v) => h265_vram = Some(v),
                        Err(e) => log::error!("create H265 vram decoder failed: {}", e),
                    }
                    valid = h265_vram.is_some();
                }
                #[cfg(feature = "hwcodec")]
                if !valid {
                    match HwRamDecoder::new(format) {
                        Ok(v) => h265_ram = Some(v),
                        Err(e) => log::error!("create H265 ram decoder failed: {}", e),
                    }
                    valid = h265_ram.is_some();
                }
                #[cfg(feature = "mediacodec")]
                if !valid && enable_hwcodec_option() {
                    h265_media_codec = MediaCodecDecoder::new(format);
                    if h265_media_codec.is_none() {
                        log::error!("create H265 media codec decoder failed");
                    }
                    valid = h265_media_codec.is_some();
                }
            }
            CodecFormat::Unknown => {
                log::error!("unknown codec format, cannot create decoder");
            }
        }
        if !valid {
            log::error!("failed to create {format:?} decoder");
        } else {
            log::info!("create {format:?} decoder success");
        }
        Decoder {
            vp8,
            vp9,
            av1,
            #[cfg(feature = "hwcodec")]
            h264_ram,
            #[cfg(feature = "hwcodec")]
            h265_ram,
            #[cfg(feature = "vram")]
            h264_vram,
            #[cfg(feature = "vram")]
            h265_vram,
            #[cfg(feature = "vram")]
            vram_luid: _luid,
            #[cfg(feature = "vram")]
            vram_fallback_active: false,
            #[cfg(feature = "vram")]
            vram_fallback_seen_i444: false,
            #[cfg(feature = "vram")]
            vram_restore_on_keyframe: false,
            #[cfg(feature = "mediacodec")]
            h264_media_codec,
            #[cfg(feature = "mediacodec")]
            h265_media_codec,
            format,
            valid,
            #[cfg(feature = "hwcodec")]
            i420: vec![],
        }
    }

    pub fn format(&self) -> CodecFormat {
        self.format
    }

    pub fn valid(&self) -> bool {
        self.valid
    }

    pub fn is_mediacodec_ram_decoder(&self) -> bool {
        #[cfg(feature = "hwcodec")]
        if let Some(ram) = self.h264_ram.as_ref().or(self.h265_ram.as_ref()) {
            return ram.info.name.contains("mediacodec");
        }
        false
    }

    pub fn implementation_label(&self) -> String {
        #[cfg(feature = "vram")]
        if self.h264_vram.is_some() || self.h265_vram.is_some() {
            return "硬解 (VRAM)".to_owned();
        }
        #[cfg(feature = "hwcodec")]
        if let Some(ram) = self.h264_ram.as_ref().or(self.h265_ram.as_ref()) {
            return hwram_implementation_label(&ram.info, ram.is_hwaccel()).to_owned();
        }
        #[cfg(feature = "mediacodec")]
        if self.valid && matches!(self.format, CodecFormat::H264 | CodecFormat::H265) {
            return "硬解 (MediaCodec)".to_owned();
        }
        if self.vp8.is_some() || self.vp9.is_some() || self.av1.is_some() {
            return "软解".to_owned();
        }
        String::new()
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    pub fn handle_video_frame(
        &mut self,
        frame: &video_frame::Union,
        rgb: &mut ImageRgb,
        _texture: &mut ImageTexture,
        _pixelbuffer: &mut bool,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        match frame {
            video_frame::Union::Vp8s(vp8s) => {
                if let Some(vp8) = &mut self.vp8 {
                    Decoder::handle_vpxs_video_frame(vp8, vp8s, rgb, chroma)
                } else {
                    bail!("vp8 decoder not available");
                }
            }
            video_frame::Union::Vp9s(vp9s) => {
                if let Some(vp9) = &mut self.vp9 {
                    Decoder::handle_vpxs_video_frame(vp9, vp9s, rgb, chroma)
                } else {
                    bail!("vp9 decoder not available");
                }
            }
            video_frame::Union::Av1s(av1s) => {
                if let Some(av1) = &mut self.av1 {
                    Decoder::handle_av1s_video_frame(av1, av1s, rgb, chroma)
                } else {
                    bail!("av1 decoder not available");
                }
            }
            #[cfg(any(feature = "hwcodec", feature = "vram"))]
            video_frame::Union::H264s(h264s) => {
                *chroma = Some(Chroma::I420);
                let has_key = h264s.frames.iter().any(|f| f.key);
                #[cfg(feature = "vram")]
                if self.vram_restore_on_keyframe && has_key && enable_vram_option(false) {
                    if let Ok(v) = VRamDecoder::new(CodecFormat::H264, self.vram_luid) {
                        self.h264_vram = Some(v);
                        #[cfg(feature = "hwcodec")]
                        {
                            self.h264_ram = None;
                        }
                        self.vram_fallback_active = false;
                        self.vram_fallback_seen_i444 = false;
                        self.vram_restore_on_keyframe = false;
                    }
                }
                #[cfg(feature = "vram")]
                if let Some(decoder) = &mut self.h264_vram {
                    *_pixelbuffer = false;
                    match Decoder::handle_vram_video_frame(decoder, h264s, _texture) {
                        Ok(ret) => return Ok(ret),
                        Err(e) => {
                            if !has_key {
                                return Err(e);
                            }
                            log::warn!(
                                "H264 VRAM decoder failed on keyframe ({e}), falling back to RAM decoder"
                            );
                            self.h264_vram = None;
                            self.vram_fallback_active = true;
                            self.vram_fallback_seen_i444 = false;
                            self.vram_restore_on_keyframe = false;
                            *_pixelbuffer = true;
                            #[cfg(feature = "hwcodec")]
                            if self.h264_ram.is_none() {
                                match HwRamDecoder::new(CodecFormat::H264) {
                                    Ok(v) => self.h264_ram = Some(v),
                                    Err(ram_err) => {
                                        log::error!("create H264 ram fallback decoder failed: {ram_err}");
                                        self.valid = false;
                                        return Err(e);
                                    }
                                }
                            }
                        }
                    }
                }
                #[cfg(feature = "hwcodec")]
                if let Some(decoder) = &mut self.h264_ram {
                    let ret = Decoder::handle_hwram_video_frame(
                        decoder,
                        h264s,
                        rgb,
                        &mut self.i420,
                        chroma,
                    )?;
                    #[cfg(feature = "vram")]
                    if ret {
                        update_vram_restore_state(
                            self.vram_fallback_active,
                            &mut self.vram_fallback_seen_i444,
                            &mut self.vram_restore_on_keyframe,
                            *chroma,
                        );
                    }
                    return Ok(ret);
                }
                Err(anyhow!("don't support h264!"))
            }
            #[cfg(any(feature = "hwcodec", feature = "vram"))]
            video_frame::Union::H265s(h265s) => {
                *chroma = Some(Chroma::I420);
                let has_key = h265s.frames.iter().any(|f| f.key);
                #[cfg(feature = "vram")]
                if self.vram_restore_on_keyframe && has_key && enable_vram_option(false) {
                    if let Ok(v) = VRamDecoder::new(CodecFormat::H265, self.vram_luid) {
                        self.h265_vram = Some(v);
                        #[cfg(feature = "hwcodec")]
                        {
                            self.h265_ram = None;
                        }
                        self.vram_fallback_active = false;
                        self.vram_fallback_seen_i444 = false;
                        self.vram_restore_on_keyframe = false;
                    }
                }
                #[cfg(feature = "vram")]
                if let Some(decoder) = &mut self.h265_vram {
                    *_pixelbuffer = false;
                    match Decoder::handle_vram_video_frame(decoder, h265s, _texture) {
                        Ok(ret) => return Ok(ret),
                        Err(e) => {
                            if !has_key {
                                return Err(e);
                            }
                            log::warn!(
                                "H265 VRAM decoder failed on keyframe ({e}), falling back to RAM decoder"
                            );
                            self.h265_vram = None;
                            self.vram_fallback_active = true;
                            self.vram_fallback_seen_i444 = false;
                            self.vram_restore_on_keyframe = false;
                            *_pixelbuffer = true;
                            #[cfg(feature = "hwcodec")]
                            if self.h265_ram.is_none() {
                                match HwRamDecoder::new(CodecFormat::H265) {
                                    Ok(v) => self.h265_ram = Some(v),
                                    Err(ram_err) => {
                                        log::error!("create H265 ram fallback decoder failed: {ram_err}");
                                        self.valid = false;
                                        return Err(e);
                                    }
                                }
                            }
                        }
                    }
                }
                #[cfg(feature = "hwcodec")]
                if let Some(decoder) = &mut self.h265_ram {
                    let ret = Decoder::handle_hwram_video_frame(
                        decoder,
                        h265s,
                        rgb,
                        &mut self.i420,
                        chroma,
                    )?;
                    #[cfg(feature = "vram")]
                    if ret {
                        update_vram_restore_state(
                            self.vram_fallback_active,
                            &mut self.vram_fallback_seen_i444,
                            &mut self.vram_restore_on_keyframe,
                            *chroma,
                        );
                    }
                    return Ok(ret);
                }
                Err(anyhow!("don't support h265!"))
            }
            #[cfg(feature = "mediacodec")]
            video_frame::Union::H264s(h264s) => {
                *chroma = Some(Chroma::I420);
                if let Some(decoder) = &mut self.h264_media_codec {
                    Decoder::handle_mediacodec_video_frame(decoder, h264s, rgb)
                } else {
                    Err(anyhow!("don't support h264!"))
                }
            }
            #[cfg(feature = "mediacodec")]
            video_frame::Union::H265s(h265s) => {
                *chroma = Some(Chroma::I420);
                if let Some(decoder) = &mut self.h265_media_codec {
                    Decoder::handle_mediacodec_video_frame(decoder, h265s, rgb)
                } else {
                    Err(anyhow!("don't support h265!"))
                }
            }
            _ => Err(anyhow!("unsupported video frame type!")),
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    fn handle_vpxs_video_frame(
        decoder: &mut VpxDecoder,
        vpxs: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        let mut last_frame = vpxcodec::Image::new();
        for vpx in vpxs.frames.iter() {
            for frame in decoder.decode(&vpx.data)? {
                drop(last_frame);
                last_frame = frame;
            }
        }
        for frame in decoder.flush()? {
            drop(last_frame);
            last_frame = frame;
        }
        if last_frame.is_null() {
            Ok(false)
        } else {
            *chroma = Some(last_frame.chroma());
            last_frame.to(rgb);
            Ok(true)
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    fn handle_av1s_video_frame(
        decoder: &mut AomDecoder,
        av1s: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        let mut last_frame = aom::Image::new();
        for av1 in av1s.frames.iter() {
            for frame in decoder.decode(&av1.data)? {
                drop(last_frame);
                last_frame = frame;
            }
        }
        for frame in decoder.flush()? {
            drop(last_frame);
            last_frame = frame;
        }
        if last_frame.is_null() {
            Ok(false)
        } else {
            *chroma = Some(last_frame.chroma());
            last_frame.to(rgb);
            Ok(true)
        }
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    #[cfg(feature = "hwcodec")]
    fn handle_hwram_video_frame(
        decoder: &mut HwRamDecoder,
        frames: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
        i420: &mut Vec<u8>,
        chroma: &mut Option<Chroma>,
    ) -> ResultType<bool> {
        let mut ret = false;
        for h264 in frames.frames.iter() {
            for image in decoder.decode(&h264.data)? {
                // TODO: just process the last frame
                if image.to_fmt(rgb, i420).is_ok() {
                    *chroma = Some(image.chroma());
                    ret = true;
                }
            }
        }
        return Ok(ret);
    }

    #[cfg(feature = "vram")]
    fn handle_vram_video_frame(
        decoder: &mut VRamDecoder,
        frames: &EncodedVideoFrames,
        texture: &mut ImageTexture,
    ) -> ResultType<bool> {
        let mut ret = false;
        for h26x in frames.frames.iter() {
            for image in decoder.decode(&h26x.data)? {
                *texture = ImageTexture {
                    texture: image.frame.texture,
                    w: image.frame.width as _,
                    h: image.frame.height as _,
                };
                ret = true;
            }
        }
        return Ok(ret);
    }

    // rgb [in/out] fmt and stride must be set in ImageRgb
    #[cfg(feature = "mediacodec")]
    fn handle_mediacodec_video_frame(
        decoder: &mut MediaCodecDecoder,
        frames: &EncodedVideoFrames,
        rgb: &mut ImageRgb,
    ) -> ResultType<bool> {
        let mut ret = false;
        for h264 in frames.frames.iter() {
            return decoder.decode(&h264.data, rgb);
        }
        return Ok(false);
    }

    fn preference(id: Option<&str>) -> (PreferCodec, Chroma) {
        let id = id.unwrap_or_default();
        if id.is_empty() {
            return (PreferCodec::Auto, Chroma::I420);
        }
        let options = PeerConfig::load(id).options;
        let codec = options
            .get("codec-preference")
            .map_or("".to_owned(), |c| c.to_owned());
        let codec = if codec == "vp8" {
            PreferCodec::VP8
        } else if codec == "vp9" {
            PreferCodec::VP9
        } else if codec == "av1" {
            PreferCodec::AV1
        } else if codec == "h264" {
            PreferCodec::H264
        } else if codec == "h265" {
            PreferCodec::H265
        } else {
            PreferCodec::Auto
        };
        let chroma = if options.get("i444") == Some(&"Y".to_string()) {
            Chroma::I444
        } else {
            Chroma::I420
        };
        (codec, chroma)
    }
}

#[cfg(any(feature = "hwcodec", feature = "mediacodec"))]
pub fn enable_hwcodec_option() -> bool {
    use base::config::keys::OPTION_ENABLE_HWCODEC;

    if !cfg!(target_os = "ios") {
        return option2bool(
            OPTION_ENABLE_HWCODEC,
            &Config::get_option(OPTION_ENABLE_HWCODEC),
        );
    }
    false
}
#[cfg(feature = "vram")]
pub fn enable_vram_option(encode: bool) -> bool {
    use base::config::keys::OPTION_ENABLE_HWCODEC;

    if cfg!(windows) {
        let enable = option2bool(
            OPTION_ENABLE_HWCODEC,
            &Config::get_option(OPTION_ENABLE_HWCODEC),
        );
        if encode {
            enable && enable_directx_capture()
        } else {
            enable && allow_d3d_render()
        }
    } else {
        false
    }
}

#[cfg(windows)]
pub fn enable_directx_capture() -> bool {
    use base::config::keys::OPTION_ENABLE_DIRECTX_CAPTURE as OPTION;
    option2bool(OPTION, &Config::get_option(OPTION))
}

#[cfg(windows)]
pub fn allow_d3d_render() -> bool {
    use base::config::keys::OPTION_ALLOW_D3D_RENDER as OPTION;
    option2bool(OPTION, &hbb_common::config::LocalConfig::get_option(OPTION))
}

pub const BR_BEST: f32 = 1.6;
pub const BR_BALANCED: f32 = 1.0;
pub const BR_SPEED: f32 = 0.45;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Quality {
    Best,
    Balanced,
    Low,
    Custom(f32),
}

impl Default for Quality {
    fn default() -> Self {
        Self::Balanced
    }
}

impl Quality {
    pub fn is_custom(&self) -> bool {
        match self {
            Quality::Custom(_) => true,
            _ => false,
        }
    }

    pub fn ratio(&self) -> f32 {
        match self {
            Quality::Best => BR_BEST,
            Quality::Balanced => BR_BALANCED,
            Quality::Low => BR_SPEED,
            Quality::Custom(v) => *v,
        }
    }
}

pub fn base_bitrate(width: u32, height: u32) -> u32 {
    const RESOLUTION_PRESETS: &[(u32, u32, u32)] = &[
        (640, 480, 400),     // VGA, 307k pixels
        (800, 600, 500),     // SVGA, 480k pixels
        (1024, 768, 800),    // XGA, 786k pixels
        (1280, 720, 1000),   // 720p, 921k pixels
        (1366, 768, 1100),   // HD, 1049k pixels
        (1440, 900, 1800),   // WXGA+, 1296k pixels
        (1600, 900, 2600),   // HD+, 1440k pixels
        (1920, 1080, 4200),  // 1080p, 2073k pixels
        (2048, 1080, 4500),  // 2K DCI, 2211k pixels
        (2560, 1440, 7500),  // 2K QHD, 3686k pixels
        (3440, 1440, 10000), // UWQHD, 4953k pixels
        (3840, 2160, 14000), // 4K UHD, 8294k pixels
        (7680, 4320, 28000), // 8K UHD, 33177k pixels
    ];
    let pixels = width * height;

    let (preset_pixels, preset_bitrate) = RESOLUTION_PRESETS
        .iter()
        .map(|(w, h, bitrate)| (w * h, bitrate))
        .min_by_key(|(preset_pixels, _)| {
            if *preset_pixels >= pixels {
                preset_pixels - pixels
            } else {
                pixels - preset_pixels
            }
        })
        .unwrap_or(((1920 * 1080) as u32, &4200)); // default 1080p

    let bitrate = (*preset_bitrate as f32 * (pixels as f32 / preset_pixels as f32)).round() as u32;

    #[cfg(target_os = "android")]
    {
        let fix = crate::Display::fix_quality() as u32;
        log::debug!("Android screen, fix quality:{}", fix);
        bitrate * fix
    }
    #[cfg(not(target_os = "android"))]
    {
        bitrate
    }
}

pub fn codec_thread_num(limit: usize) -> usize {
    let max: usize = num_cpus::get();
    let mut res;
    let info;
    let mut s = System::new();
    s.refresh_memory();
    let memory = s.available_memory() / 1024 / 1024 / 1024;
    #[cfg(windows)]
    {
        res = 0;
        let percent = base::platform::windows::cpu_uage_one_minute();
        info = format!("cpu usage: {:?}", percent);
        if let Some(pecent) = percent {
            if pecent < 100.0 {
                res = ((100.0 - pecent) * (max as f64) / 200.0).round() as usize;
            }
        }
    }
    #[cfg(not(windows))]
    {
        s.refresh_cpu_usage();
        // https://man7.org/linux/man-pages/man3/getloadavg.3.html
        let avg = s.load_average();
        info = format!("cpu loadavg: {}", avg.one);
        res = (((max as f64) - avg.one) * 0.5).round() as usize;
    }
    res = std::cmp::min(res, max / 2);
    res = std::cmp::min(res, memory as usize / 2);
    //  Use common thread count
    res = match res {
        _ if res >= 64 => 64,
        _ if res >= 32 => 32,
        _ if res >= 16 => 16,
        _ if res >= 8 => 8,
        _ if res >= 4 => 4,
        _ if res >= 2 => 2,
        _ => 1,
    };
    // https://aomedia.googlesource.com/aom/+/refs/heads/main/av1/av1_cx_iface.c#677
    // https://aomedia.googlesource.com/aom/+/refs/heads/main/aom_util/aom_thread.h#26
    // https://chromium.googlesource.com/webm/libvpx/+/refs/heads/main/vp8/vp8_cx_iface.c#148
    // https://chromium.googlesource.com/webm/libvpx/+/refs/heads/main/vp9/vp9_cx_iface.c#190
    // https://github.com/FFmpeg/FFmpeg/blob/7c16bf0829802534004326c8e65fb6cdbdb634fa/libavcodec/pthread.c#L65
    // https://github.com/FFmpeg/FFmpeg/blob/7c16bf0829802534004326c8e65fb6cdbdb634fa/libavcodec/pthread_internal.h#L26
    // libaom: MAX_NUM_THREADS = 64
    // libvpx: MAX_NUM_THREADS = 64
    // ffmpeg: MAX_AUTO_THREADS = 16
    res = std::cmp::min(res, limit);
    // avoid frequent log
    let log = match THREAD_LOG_TIME.lock().unwrap().clone() {
        Some(instant) => instant.elapsed().as_secs() > 1,
        None => true,
    };
    if log {
        log::info!("cpu num: {max}, {info}, available memory: {memory}G, codec thread: {res}");
        *THREAD_LOG_TIME.lock().unwrap() = Some(Instant::now());
    }
    res
}

fn disable_av1() -> bool {
    // aom is very slow for x86 sciter version on windows x64
    // disable it for all 32 bit platforms
    std::mem::size_of::<usize>() == 4
}

#[cfg(not(target_os = "ios"))]
pub fn test_av1() {
    use base::config::keys::OPTION_AV1_TEST;
    use hbb_common::rand::Rng;
    use std::{sync::Once, time::Duration};

    if disable_av1() || !Config::get_option(OPTION_AV1_TEST).is_empty() {
        log::info!("skip test av1");
        return;
    }

    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let f = || {
            let (width, height, quality, keyframe_interval, i444) = (1920, 1080, 1.0, None, false);
            let frame_count = 10;
            let block_size = 300;
            let move_step = 50;
            let generate_fake_data =
                |frame_index: u32, dst_fmt: EncodeYuvFormat| -> ResultType<Vec<u8>> {
                    let mut rng = hbb_common::rand::thread_rng();
                    let mut bgra = vec![0u8; (width * height * 4) as usize];
                    let gradient = frame_index as f32 / frame_count as f32;
                    // floating block
                    let x0 = (frame_index * move_step) % (width - block_size);
                    let y0 = (frame_index * move_step) % (height - block_size);
                    // Fill the block with random colors
                    for y in 0..block_size {
                        for x in 0..block_size {
                            let index = (((y0 + y) * width + x0 + x) * 4) as usize;
                            if index + 3 < bgra.len() {
                                let noise = rng.gen_range(0..255) as f32 / 255.0;
                                let value = (255.0 * gradient + noise * 50.0) as u8;
                                bgra[index] = value;
                                bgra[index + 1] = value;
                                bgra[index + 2] = value;
                                bgra[index + 3] = 255;
                            }
                        }
                    }
                    let dst_stride_y = dst_fmt.stride[0];
                    let dst_stride_uv = dst_fmt.stride[1];
                    let mut dst = vec![0u8; (dst_fmt.h * dst_stride_y * 2) as usize];
                    let dst_y = dst.as_mut_ptr();
                    let dst_u = dst[dst_fmt.u..].as_mut_ptr();
                    let dst_v = dst[dst_fmt.v..].as_mut_ptr();
                    let res = unsafe {
                        crate::ARGBToI420(
                            bgra.as_ptr(),
                            (width * 4) as _,
                            dst_y,
                            dst_stride_y as _,
                            dst_u,
                            dst_stride_uv as _,
                            dst_v,
                            dst_stride_uv as _,
                            width as _,
                            height as _,
                        )
                    };
                    if res != 0 {
                        bail!("ARGBToI420 failed: {}", res);
                    }
                    Ok(dst)
                };
            let Ok(mut av1) = AomEncoder::new(
                EncoderCfg::AOM(AomEncoderConfig {
                    width,
                    height,
                    quality,
                    keyframe_interval,
                }),
                i444,
            ) else {
                return false;
            };
            let mut key_frame_time = Duration::ZERO;
            let mut non_key_frame_time_sum = Duration::ZERO;
            let pts = Instant::now();
            let yuvfmt = av1.yuvfmt();
            for i in 0..frame_count {
                let Ok(yuv) = generate_fake_data(i, yuvfmt.clone()) else {
                    return false;
                };
                let start = Instant::now();
                if av1
                    .encode(pts.elapsed().as_millis() as _, &yuv, super::STRIDE_ALIGN)
                    .is_err()
                {
                    log::debug!("av1 encode failed");
                    if i == 0 {
                        return false;
                    }
                }
                if i == 0 {
                    key_frame_time = start.elapsed();
                } else {
                    non_key_frame_time_sum += start.elapsed();
                }
            }
            let non_key_frame_time = non_key_frame_time_sum / (frame_count - 1);
            log::info!(
                "av1 time: key: {:?}, non-key: {:?}, consume: {:?}",
                key_frame_time,
                non_key_frame_time,
                pts.elapsed()
            );
            key_frame_time < Duration::from_millis(90)
                && non_key_frame_time < Duration::from_millis(30)
        };
        std::thread::spawn(move || {
            let v = f();
            Config::set_option(
                OPTION_AV1_TEST.to_string(),
                if v { "Y" } else { "N" }.to_string(),
            );
        });
    });
}

#[cfg(feature = "vram")]
fn update_vram_restore_state(
    vram_fallback_active: bool,
    vram_fallback_seen_i444: &mut bool,
    vram_restore_on_keyframe: &mut bool,
    chroma: Option<Chroma>,
) {
    if !vram_fallback_active {
        return;
    }
    match chroma {
        Some(Chroma::I444) => {
            *vram_fallback_seen_i444 = true;
            *vram_restore_on_keyframe = false;
        }
        Some(Chroma::I420) if *vram_fallback_seen_i444 => {
            *vram_restore_on_keyframe = true;
        }
        _ => {}
    }
}

#[cfg(feature = "hwcodec")]
fn hwram_implementation_label(
    info: &::hwcodec::ffmpeg_ram::CodecInfo,
    hwaccel: bool,
) -> &'static str {
    if info.name.contains("mediacodec") {
        "硬解 (MediaCodec)"
    } else if info.hwdevice != ::hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE && hwaccel {
        "硬解 (HW)"
    } else {
        "软解"
    }
}

#[cfg(test)]
pub(crate) static CODEC_TEST_MUTEX: Mutex<()> = Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decoder_implementation_label_reports_software_and_unknown() {
        assert_eq!(
            Decoder::new(CodecFormat::VP8, None).implementation_label(),
            "软解"
        );
        assert_eq!(
            Decoder::new(CodecFormat::VP9, None).implementation_label(),
            "软解"
        );
        assert_eq!(
            Decoder::new(CodecFormat::AV1, None).implementation_label(),
            "软解"
        );
        assert_eq!(
            Decoder::new(CodecFormat::Unknown, None).implementation_label(),
            ""
        );
    }

    #[cfg(feature = "hwcodec")]
    #[test]
    fn hwram_implementation_label_distinguishes_hw_soft_and_mediacodec() {
        let soft = ::hwcodec::ffmpeg_ram::CodecInfo::soft().h264.unwrap();
        assert_eq!(hwram_implementation_label(&soft, false), "软解");

        let hw = ::hwcodec::ffmpeg_ram::CodecInfo {
            name: "h264".to_owned(),
            format: ::hwcodec::common::DataFormat::H264,
            priority: ::hwcodec::ffmpeg_ram::Priority::Best as i32,
            hwdevice: ::hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_D3D11VA,
            ..Default::default()
        };
        assert_eq!(hwram_implementation_label(&hw, true), "硬解 (HW)");
        assert_eq!(hwram_implementation_label(&hw, false), "软解");

        let mc = ::hwcodec::ffmpeg_ram::CodecInfo {
            name: "h264_mediacodec".to_owned(),
            format: ::hwcodec::common::DataFormat::H264,
            priority: ::hwcodec::ffmpeg_ram::Priority::Best as i32,
            hwdevice: ::hwcodec::ffmpeg::AVHWDeviceType::AV_HWDEVICE_TYPE_NONE,
            ..Default::default()
        };
        assert_eq!(hwram_implementation_label(&mc, false), "硬解 (MediaCodec)");
        assert_eq!(hwram_implementation_label(&mc, true), "硬解 (MediaCodec)");
    }

    #[cfg(feature = "vram")]
    #[test]
    fn vram_restore_only_rearms_after_i444_fallback_returns_to_i420() {
        let mut seen_i444 = false;
        let mut restore = false;
        update_vram_restore_state(true, &mut seen_i444, &mut restore, Some(Chroma::I420));
        assert!(!seen_i444);
        assert!(!restore);

        update_vram_restore_state(true, &mut seen_i444, &mut restore, Some(Chroma::I444));
        assert!(seen_i444);
        assert!(!restore);

        update_vram_restore_state(true, &mut seen_i444, &mut restore, Some(Chroma::I420));
        assert!(seen_i444);
        assert!(restore);

        update_vram_restore_state(true, &mut seen_i444, &mut restore, Some(Chroma::I444));
        assert!(seen_i444);
        assert!(!restore);
    }

    #[test]
    fn auto_codec_prefers_i444_capable_codec_when_requested() {
        let _codec_test_guard = super::CODEC_TEST_MUTEX
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let decoding = SupportedDecoding {
            ability_vp8: 1,
            ability_vp9: 1,
            ability_av1: 1,
            ability_h264: 1,
            ability_h265: 1,
            i444: Some(CodecAbility {
                vp9: true,
                av1: true,
                ..Default::default()
            })
            .into(),
            prefer: PreferCodec::Auto.into(),
            prefer_chroma: Chroma::I444.into(),
            ..Default::default()
        };
        Encoder::update(EncodingUpdate::Update(9001, decoding));
        assert!(matches!(
            Encoder::negotiated_codec(),
            CodecFormat::VP9 | CodecFormat::AV1
        ));
        Encoder::update(EncodingUpdate::Remove(9001));
    }
}

#[cfg(all(test, feature = "hwcodec"))]
mod codec_negotiation_tests {
    use super::*;
    use base::config::keys::{
        OPTION_AV1_TEST, OPTION_ENABLE_DIRECTX_CAPTURE, OPTION_ENABLE_HWCODEC,
    };
    use hbb_common::config::OVERWRITE_SETTINGS;
    use hwcodec::{
        common::DataFormat,
        ffmpeg::AVHWDeviceType,
        ffmpeg_ram::{CodecInfo, Priority},
    };
    use std::{mem, sync::MutexGuard};

    struct CodecTestGuard {
        _lock: MutexGuard<'static, ()>,
        peer_decodings: HashMap<i32, SupportedDecoding>,
        encode_codec_format: CodecFormat,
        usable_encoding: Option<SupportedEncoding>,
        overwrite_settings: HashMap<String, String>,
    }

    impl CodecTestGuard {
        fn new() -> Self {
            let lock = super::CODEC_TEST_MUTEX
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let peer_decodings = mem::take(&mut *PEER_DECODINGS.lock().unwrap());
            let encode_codec_format =
                mem::replace(&mut *ENCODE_CODEC_FORMAT.lock().unwrap(), CodecFormat::VP9);
            let usable_encoding = mem::take(&mut *USABLE_ENCODING.lock().unwrap());
            let overwrite_settings = mem::take(&mut *OVERWRITE_SETTINGS.write().unwrap());
            HwCodecConfig::set_for_test(None);
            Self {
                _lock: lock,
                peer_decodings,
                encode_codec_format,
                usable_encoding,
                overwrite_settings,
            }
        }
    }

    impl Drop for CodecTestGuard {
        fn drop(&mut self) {
            *PEER_DECODINGS.lock().unwrap() = mem::take(&mut self.peer_decodings);
            *ENCODE_CODEC_FORMAT.lock().unwrap() = self.encode_codec_format.clone();
            *USABLE_ENCODING.lock().unwrap() = self.usable_encoding.take();
            HwCodecConfig::set_for_test(None);
            *OVERWRITE_SETTINGS.write().unwrap() = mem::take(&mut self.overwrite_settings);
        }
    }

    fn set_test_options(av1_test: &str) {
        let mut opts = OVERWRITE_SETTINGS.write().unwrap();
        opts.insert(OPTION_ENABLE_HWCODEC.into(), "Y".into());
        opts.insert(OPTION_ENABLE_DIRECTX_CAPTURE.into(), "Y".into());
        opts.insert(OPTION_AV1_TEST.into(), av1_test.into());
    }

    fn ram_codec(name: &str, format: DataFormat) -> CodecInfo {
        CodecInfo {
            name: name.to_owned(),
            format,
            priority: Priority::Best as i32,
            hwdevice: AVHWDeviceType::AV_HWDEVICE_TYPE_NONE,
            ..Default::default()
        }
    }

    fn all_codecs_auto_decoding() -> SupportedDecoding {
        SupportedDecoding {
            ability_vp8: 1,
            ability_vp9: 1,
            ability_av1: 1,
            ability_h264: 1,
            ability_h265: 1,
            prefer: PreferCodec::Auto.into(),
            prefer_chroma: Chroma::I420.into(),
            ..Default::default()
        }
    }

    #[test]
    fn auto_negotiation_prefers_h265_and_h264_hw_over_av1_sw() {
        let _guard = CodecTestGuard::new();
        set_test_options("Y");

        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![
                ram_codec("h264_nvenc", DataFormat::H264),
                ram_codec("hevc_nvenc", DataFormat::H265),
            ],
            ..Default::default()
        }));
        Encoder::update(EncodingUpdate::Update(1, all_codecs_auto_decoding()));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H265);
        let usable = Encoder::usable_encoding().unwrap();
        assert!(usable.h265 && usable.h264);

        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![ram_codec("h264_nvenc", DataFormat::H264)],
            ..Default::default()
        }));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H264);

        HwCodecConfig::set_for_test(Some(HwCodecConfig::default()));
        let expected_sw = if disable_av1() {
            CodecFormat::VP9
        } else {
            CodecFormat::AV1
        };
        assert_eq!(Encoder::negotiated_codec(), expected_sw);
    }

    #[test]
    fn hwcodec_apply_config_hot_switches_negotiated_codec_from_sw_to_h265() {
        let _guard = CodecTestGuard::new();
        set_test_options("Y");

        HwCodecConfig::set_for_test(Some(HwCodecConfig::default()));
        Encoder::update(EncodingUpdate::Update(1, all_codecs_auto_decoding()));
        let expected_sw = if disable_av1() {
            CodecFormat::VP9
        } else {
            CodecFormat::AV1
        };
        assert_eq!(Encoder::negotiated_codec(), expected_sw);

        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![
                ram_codec("h264_nvenc", DataFormat::H264),
                ram_codec("hevc_nvenc", DataFormat::H265),
            ],
            ..Default::default()
        }));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H265);
    }

    #[test]
    fn toggling_i444_off_with_auto_preference_returns_to_hw_h265_or_h264() {
        let _guard = CodecTestGuard::new();
        set_test_options("Y");

        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![
                ram_codec("h264_nvenc", DataFormat::H264),
                ram_codec("hevc_nvenc", DataFormat::H265),
            ],
            ..Default::default()
        }));
        let mut i444_decoding = all_codecs_auto_decoding();
        i444_decoding.prefer_chroma = Chroma::I444.into();
        i444_decoding.i444 = Some(CodecAbility {
            vp9: true,
            av1: true,
            ..Default::default()
        })
        .into();
        Encoder::update(EncodingUpdate::Update(1, i444_decoding.clone()));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::VP9);

        Encoder::update(EncodingUpdate::Update(1, all_codecs_auto_decoding()));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H265);

        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![ram_codec("h264_nvenc", DataFormat::H264)],
            ..Default::default()
        }));
        Encoder::update(EncodingUpdate::Update(1, i444_decoding));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::VP9);

        Encoder::update(EncodingUpdate::Update(1, all_codecs_auto_decoding()));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H264);
    }

    #[cfg(feature = "vram")]
    #[test]
    fn vram_init_failure_preserves_hwram_h265_instead_of_forcing_vp9() {
        let _guard = CodecTestGuard::new();
        set_test_options("Y");

        let vram_feature = hwcodec::vram::FeatureContext {
            driver: hwcodec::common::Driver::FFMPEG,
            vendor: hwcodec::common::Driver::NV,
            luid: 1,
            data_format: DataFormat::H265,
        };
        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![
                ram_codec("h264_nvenc", DataFormat::H264),
                ram_codec("hevc_nvenc", DataFormat::H265),
            ],
            vram_encode: vec![vram_feature.clone()],
            ..Default::default()
        }));
        Encoder::update(EncodingUpdate::Update(1, all_codecs_auto_decoding()));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H265);

        let vram_cfg = EncoderCfg::VRAM(VRamEncoderConfig {
            device: crate::AdapterDevice {
                luid: 1,
                ..Default::default()
            },
            width: 1,
            height: 1,
            quality: 0.67,
            feature: vram_feature,
            keyframe_interval: None,
        });
        assert!(Encoder::new(vram_cfg, false).is_err());

        let config = HwCodecConfig::get();
        assert!(config.vram_encode.is_empty());
        assert_eq!(config.ram_encode.len(), 2);
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H265);
        assert_eq!(
            HwRamEncoder::try_get(CodecFormat::H265).map(|c| c.name),
            Some("hevc_nvenc".to_owned())
        );
    }

    #[cfg(feature = "vram")]
    #[test]
    fn vram_init_failure_without_hwram_falls_back_to_vp9() {
        let _guard = CodecTestGuard::new();
        set_test_options("Y");

        let vram_feature = hwcodec::vram::FeatureContext {
            driver: hwcodec::common::Driver::FFMPEG,
            vendor: hwcodec::common::Driver::NV,
            luid: 1,
            data_format: DataFormat::H265,
        };
        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            vram_encode: vec![vram_feature.clone()],
            ..Default::default()
        }));
        Encoder::update(EncodingUpdate::Update(1, all_codecs_auto_decoding()));

        let vram_cfg = EncoderCfg::VRAM(VRamEncoderConfig {
            device: crate::AdapterDevice {
                luid: 1,
                ..Default::default()
            },
            width: 1,
            height: 1,
            quality: 0.67,
            feature: vram_feature,
            keyframe_interval: None,
        });
        Encoder::set_fallback(&vram_cfg);
        assert!(Encoder::new(vram_cfg, false).is_err());

        assert!(HwCodecConfig::get().vram_encode.is_empty());
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::VP9);
    }

    #[test]
    fn high_res_coding_bitrate_presets_scale_monotonically() {
        assert!(0.1 < BR_SPEED && BR_SPEED + 0.01 < BR_BALANCED && BR_BALANCED < BR_BEST);
        let br_1080p = base_bitrate(1920, 1080);
        let br_1440p = base_bitrate(2560, 1440);
        let br_4k = base_bitrate(3840, 2160);
        assert_eq!(br_1080p, 4200);
        assert_eq!(br_1440p, 7500);
        assert_eq!(br_4k, 14000);
        let hevc_best_1440p =
            crate::hwcodec::HwRamEncoder::calc_bitrate(2560, 1440, BR_BEST, false);
        let hevc_custom_150_1440p =
            crate::hwcodec::HwRamEncoder::calc_bitrate(2560, 1440, 3.0, false);
        let hevc_custom_200_1440p =
            crate::hwcodec::HwRamEncoder::calc_bitrate(2560, 1440, 4.0, false);
        let hevc_custom_300_1440p =
            crate::hwcodec::HwRamEncoder::calc_bitrate(2560, 1440, 6.0, false);
        assert!(
            hevc_best_1440p >= 12_000 && hevc_best_1440p <= 13_200,
            "unexpected 1440p Best HEVC sweet-spot bitrate: {} kbps",
            hevc_best_1440p
        );
        assert!(
            hevc_custom_150_1440p >= 22_000,
            "unexpected 1440p 150% HEVC bitrate: {} kbps",
            hevc_custom_150_1440p
        );
        assert!(
            hevc_custom_200_1440p >= 30_000,
            "unexpected 1440p 200% HEVC bitrate: {} kbps",
            hevc_custom_200_1440p
        );
        assert!(
            hevc_custom_300_1440p >= 45_000,
            "unexpected 1440p 300% HEVC bitrate: {} kbps",
            hevc_custom_300_1440p
        );
    }

    #[test]
    fn desktop_i444_negotiates_nvenc_h265_and_keeps_legacy_or_android_on_vp9() {
        let _guard = CodecTestGuard::new();
        set_test_options("Y");

        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![
                ram_codec("h264_nvenc", DataFormat::H264),
                ram_codec("hevc_nvenc", DataFormat::H265),
            ],
            ..Default::default()
        }));

        // Desktop client advertising i444.{h265, h264} gets hardware H265 4:4:4 instead of slow SW VP9.
        let mut desktop_i444 = all_codecs_auto_decoding();
        desktop_i444.prefer_chroma = Chroma::I444.into();
        desktop_i444.i444 = Some(CodecAbility {
            vp9: true,
            av1: true,
            h264: true,
            h265: true,
            ..Default::default()
        })
        .into();
        Encoder::update(EncodingUpdate::Update(1, desktop_i444));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H265);
        assert!(Encoder::prefer_i444_for_hw(CodecFormat::H265));
        let hw_cfg = EncoderCfg::HWRAM(crate::hwcodec::HwRamEncoderConfig {
            name: "hevc_nvenc".to_owned(),
            mc_name: None,
            width: 2560,
            height: 1440,
            quality: BR_BEST,
            keyframe_interval: None,
        });
        assert!(Encoder::use_i444(&hw_cfg));

        // If GPU marks H265 4:4:4 unsupported at runtime, negotiation falls back to H264 4:4:4 NVENC.
        HwRamEncoder::mark_i444_disabled(CodecFormat::H265);
        Encoder::update(EncodingUpdate::Check);
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::H264);
        assert!(Encoder::prefer_i444_for_hw(CodecFormat::H264));

        // Non-NVENC host (e.g. AMD AMF) keeps VP9 for 4:4:4 and H265 for 4:2:0.
        HwCodecConfig::set_for_test(Some(HwCodecConfig {
            ram_encode: vec![ram_codec("hevc_amf", DataFormat::H265)],
            ..Default::default()
        }));
        assert_eq!(Encoder::negotiated_codec(), CodecFormat::VP9);
        assert!(!Encoder::prefer_i444_for_hw(CodecFormat::H265));
    }
}
