#[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
use super::Priority;
use crate::{
    common::{DataFormat::*, TEST_TIMEOUT_MS},
    ffmpeg::{
        init_av_log,
        AVHWDeviceType::{self, *},
        AVPixelFormat,
    },
    ffmpeg_ram::{
        ffmpeg_ram_decode, ffmpeg_ram_decoder_is_hwaccel, ffmpeg_ram_free_decoder,
        ffmpeg_ram_new_decoder, CodecInfo, AV_NUM_DATA_POINTERS,
    },
};
use log::error;
use std::{
    ffi::{c_void, CString},
    os::raw::c_int,
    slice::from_raw_parts,
    time::Instant,
    vec,
};

#[derive(Debug, Clone)]
pub struct DecodeContext {
    pub name: String,
    pub device_type: AVHWDeviceType,
    pub thread_count: i32,
}

pub struct DecodeFrame {
    pub pixfmt: AVPixelFormat,
    pub width: i32,
    pub height: i32,
    pub data: Vec<Vec<u8>>,
    pub linesize: Vec<i32>,
    pub key: bool,
}

impl std::fmt::Display for DecodeFrame {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let mut s = String::from("data:");
        for data in self.data.iter() {
            s.push_str(format!("{} ", data.len()).as_str());
        }
        s.push_str(", linesize:");
        for linesize in self.linesize.iter() {
            s.push_str(format!("{} ", linesize).as_str());
        }

        write!(
            f,
            "fixfmt:{}, width:{}, height:{},key:{}, {}",
            self.pixfmt as i32, self.width, self.height, self.key, s,
        )
    }
}

pub struct Decoder {
    codec: *mut c_void,
    frames: *mut Vec<DecodeFrame>,
    pub ctx: DecodeContext,
}

unsafe impl Send for Decoder {}
unsafe impl Sync for Decoder {}

impl Decoder {
    pub fn new(ctx: DecodeContext) -> Result<Self, ()> {
        init_av_log();
        unsafe {
            let codec = ffmpeg_ram_new_decoder(
                CString::new(ctx.name.as_str()).map_err(|_| ())?.as_ptr(),
                ctx.device_type as _,
                ctx.thread_count,
                Some(Decoder::callback),
            );

            if codec.is_null() {
                return Err(());
            }

            Ok(Decoder {
                codec,
                frames: Box::into_raw(Box::new(Vec::<DecodeFrame>::new())),
                ctx,
            })
        }
    }

    pub fn decode(&mut self, packet: &[u8]) -> Result<&mut Vec<DecodeFrame>, i32> {
        unsafe {
            (&mut *self.frames).clear();
            let ret = ffmpeg_ram_decode(
                self.codec,
                packet.as_ptr(),
                packet.len() as c_int,
                self.frames as *const _ as *const c_void,
            );

            if ret < 0 {
                Err(ret)
            } else {
                Ok(&mut *self.frames)
            }
        }
    }

    pub fn is_hwaccel(&self) -> bool {
        if self.codec.is_null() {
            return false;
        }
        unsafe { ffmpeg_ram_decoder_is_hwaccel(self.codec) != 0 }
    }

    unsafe fn copy_plane(
        ptr: *mut u8,
        linesize: c_int,
        min_stride: usize,
        rows: usize,
    ) -> Option<Vec<u8>> {
        if ptr.is_null() || linesize <= 0 || rows == 0 {
            return None;
        }
        let stride = linesize as usize;
        if stride < min_stride {
            return None;
        }
        let len = stride.checked_mul(rows)?;
        if len > isize::MAX as usize {
            return None;
        }
        Some(from_raw_parts(ptr, len).to_vec())
    }

    unsafe extern "C" fn callback(
        obj: *const c_void,
        width: c_int,
        height: c_int,
        pixfmt: c_int,
        linesizes: *mut c_int,
        datas: *mut *mut u8,
        key: c_int,
    ) {
        if obj.is_null() || datas.is_null() || linesizes.is_null() || width <= 0 || height <= 0 {
            error!("invalid decode callback arguments: width={width}, height={height}");
            return;
        }
        let pixel_format = match pixfmt {
            x if x == AVPixelFormat::AV_PIX_FMT_YUV420P as c_int => {
                AVPixelFormat::AV_PIX_FMT_YUV420P
            }
            x if x == AVPixelFormat::AV_PIX_FMT_YUV444P as c_int => {
                AVPixelFormat::AV_PIX_FMT_YUV444P
            }
            x if x == AVPixelFormat::AV_PIX_FMT_NV12 as c_int => AVPixelFormat::AV_PIX_FMT_NV12,
            _ => {
                error!("unsupported pixfmt {}", pixfmt);
                return;
            }
        };

        let frames = &mut *(obj as *mut Vec<DecodeFrame>);
        let datas = from_raw_parts(datas, AV_NUM_DATA_POINTERS as _);
        let linesizes = from_raw_parts(linesizes, AV_NUM_DATA_POINTERS as _);
        let w = width as usize;
        let h = height as usize;
        let chroma_w = w.saturating_add(1) / 2;
        let chroma_h = h / 2;

        let mut frame = DecodeFrame {
            pixfmt: pixel_format,
            width,
            height,
            data: vec![],
            linesize: vec![],
            key: key != 0,
        };

        match pixel_format {
            AVPixelFormat::AV_PIX_FMT_YUV420P => {
                if chroma_h == 0 {
                    error!("invalid YUV420P height {}", height);
                    return;
                }
                let (Some(y), Some(u), Some(v)) = (
                    Self::copy_plane(datas[0], linesizes[0], w, h),
                    Self::copy_plane(datas[1], linesizes[1], chroma_w, chroma_h),
                    Self::copy_plane(datas[2], linesizes[2], chroma_w, chroma_h),
                ) else {
                    error!("invalid YUV420P plane buffers or linesizes");
                    return;
                };
                frame.data = vec![y, u, v];
                frame.linesize = vec![linesizes[0], linesizes[1], linesizes[2]];
                frames.push(frame);
            }
            AVPixelFormat::AV_PIX_FMT_YUV444P => {
                let (Some(y), Some(u), Some(v)) = (
                    Self::copy_plane(datas[0], linesizes[0], w, h),
                    Self::copy_plane(datas[1], linesizes[1], w, h),
                    Self::copy_plane(datas[2], linesizes[2], w, h),
                ) else {
                    error!("invalid YUV444P plane buffers or linesizes");
                    return;
                };
                frame.data = vec![y, u, v];
                frame.linesize = vec![linesizes[0], linesizes[1], linesizes[2]];
                frames.push(frame);
            }
            AVPixelFormat::AV_PIX_FMT_NV12 => {
                if chroma_h == 0 {
                    error!("invalid NV12 height {}", height);
                    return;
                }
                let Some(uv_min_stride) = chroma_w.checked_mul(2) else {
                    error!("NV12 stride overflow for width {}", width);
                    return;
                };
                let (Some(y), Some(uv)) = (
                    Self::copy_plane(datas[0], linesizes[0], w, h),
                    Self::copy_plane(datas[1], linesizes[1], uv_min_stride, chroma_h),
                ) else {
                    error!("invalid NV12 plane buffers or linesizes");
                    return;
                };
                frame.data = vec![y, uv];
                frame.linesize = vec![linesizes[0], linesizes[1]];
                frames.push(frame);
            }
        }
    }

    pub fn available_decoders() -> Vec<CodecInfo> {
        use log::debug;

        #[allow(unused_mut)]
        let mut codecs: Vec<CodecInfo> = vec![];
        // windows disable nvdec to avoid gpu stuck
        #[cfg(target_os = "linux")]
        {
            let (nv, _, _) = crate::common::supported_gpu(false);
            debug!("Linux GPU support detected - NV: {}", nv);
            if nv {
                codecs.push(CodecInfo {
                    name: "h264".to_owned(),
                    format: H264,
                    hwdevice: AV_HWDEVICE_TYPE_CUDA,
                    priority: Priority::Good as _,
                    ..Default::default()
                });
                codecs.push(CodecInfo {
                    name: "hevc".to_owned(),
                    format: H265,
                    hwdevice: AV_HWDEVICE_TYPE_CUDA,
                    priority: Priority::Good as _,
                    ..Default::default()
                });
            }
        }

        #[cfg(target_os = "windows")]
        {
            codecs.append(&mut vec![
                CodecInfo {
                    name: "h264".to_owned(),
                    format: H264,
                    hwdevice: AV_HWDEVICE_TYPE_D3D11VA,
                    priority: Priority::Best as _,
                    ..Default::default()
                },
                CodecInfo {
                    name: "hevc".to_owned(),
                    format: H265,
                    hwdevice: AV_HWDEVICE_TYPE_D3D11VA,
                    priority: Priority::Best as _,
                    ..Default::default()
                },
            ]);
        }

        #[cfg(target_os = "linux")]
        {
            codecs.append(&mut vec![
                CodecInfo {
                    name: "h264".to_owned(),
                    format: H264,
                    hwdevice: AV_HWDEVICE_TYPE_VAAPI,
                    priority: Priority::Good as _,
                    ..Default::default()
                },
                CodecInfo {
                    name: "hevc".to_owned(),
                    format: H265,
                    hwdevice: AV_HWDEVICE_TYPE_VAAPI,
                    priority: Priority::Good as _,
                    ..Default::default()
                },
            ]);
        }

        #[cfg(target_os = "macos")]
        {
            let (_, _, h264, h265) = crate::common::get_video_toolbox_codec_support();
            debug!(
                "VideoToolbox decode support - H264: {}, H265: {}",
                h264, h265
            );
            if h264 {
                codecs.push(CodecInfo {
                    name: "h264".to_owned(),
                    format: H264,
                    hwdevice: AV_HWDEVICE_TYPE_VIDEOTOOLBOX,
                    priority: Priority::Best as _,
                    ..Default::default()
                });
            }
            if h265 {
                codecs.push(CodecInfo {
                    name: "hevc".to_owned(),
                    format: H265,
                    hwdevice: AV_HWDEVICE_TYPE_VIDEOTOOLBOX,
                    priority: Priority::Best as _,
                    ..Default::default()
                });
            }
        }

        let mut res = Vec::<CodecInfo>::new();
        let buf264 = &crate::common::DATA_H264_720P[..];
        let buf265 = &crate::common::DATA_H265_720P[..];

        for codec in codecs {
            // Skip if this format already exists in results
            if res
                .iter()
                .any(|existing: &CodecInfo| existing.format == codec.format)
            {
                continue;
            }

            debug!(
                "Testing decoder: {} (hwdevice: {:?})",
                codec.name, codec.hwdevice
            );

            let c = DecodeContext {
                name: codec.name.clone(),
                device_type: codec.hwdevice,
                thread_count: 4,
            };

            match Decoder::new(c) {
                Ok(mut decoder) => {
                    debug!("Decoder {} created successfully", codec.name);
                    let data = match codec.format {
                        H264 => buf264,
                        H265 => buf265,
                        _ => {
                            log::error!("Unsupported format: {:?}, skipping", codec.format);
                            continue;
                        }
                    };

                    let start = Instant::now();

                    match decoder.decode(data) {
                        Ok(_) => {
                            let elapsed = start.elapsed().as_millis();

                            if elapsed < TEST_TIMEOUT_MS as _ {
                                debug!("Decoder {} test passed", codec.name);
                                res.push(codec);
                            } else {
                                debug!(
                                    "Decoder {} test failed - timeout: {}ms",
                                    codec.name, elapsed
                                );
                            }
                        }
                        Err(err) => {
                            debug!("Decoder {} test failed with error: {}", codec.name, err);
                        }
                    }
                }
                Err(_) => {
                    debug!("Failed to create decoder {}", codec.name);
                }
            }
        }

        let soft = CodecInfo::soft();
        if let Some(c) = soft.h264 {
            res.push(c);
        }
        if let Some(c) = soft.h265 {
            res.push(c);
        }

        res
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        unsafe {
            ffmpeg_ram_free_decoder(self.codec);
            self.codec = std::ptr::null_mut();
            let _ = Box::from_raw(self.frames);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ptr;

    #[test]
    fn copy_plane_rejects_invalid_args_and_copies_valid_plane() {
        let mut buf = vec![1u8, 2, 3, 4, 5, 6];
        unsafe {
            assert!(Decoder::copy_plane(ptr::null_mut(), 4, 4, 1).is_none());
            assert!(Decoder::copy_plane(buf.as_mut_ptr(), 0, 0, 1).is_none());
            assert!(Decoder::copy_plane(buf.as_mut_ptr(), -4, 1, 1).is_none());
            assert!(Decoder::copy_plane(buf.as_mut_ptr(), 3, 4, 1).is_none());
            assert!(Decoder::copy_plane(buf.as_mut_ptr(), 4, 4, 0).is_none());
            assert!(Decoder::copy_plane(buf.as_mut_ptr(), c_int::MAX, 1, usize::MAX).is_none());
            assert!(
                Decoder::copy_plane(buf.as_mut_ptr(), 4, 1, (isize::MAX as usize) / 4 + 1)
                    .is_none()
            );
            assert_eq!(
                Decoder::copy_plane(buf.as_mut_ptr(), 3, 2, 2).as_deref(),
                Some(&[1u8, 2, 3, 4, 5, 6][..])
            );
        }
    }

    #[test]
    fn callback_rejects_null_negative_linesize_and_unknown_pixfmt() {
        let mut frames = Vec::<DecodeFrame>::new();
        let mut y = vec![10u8; 4 * 4];
        let mut u = vec![20u8; 2 * 2];
        let mut v = vec![30u8; 2 * 2];
        let mut datas = [ptr::null_mut(); AV_NUM_DATA_POINTERS as usize];
        datas[0] = y.as_mut_ptr();
        datas[1] = u.as_mut_ptr();
        datas[2] = v.as_mut_ptr();
        let mut linesizes = [4, 2, 2, 0, 0, 0, 0, 0];

        unsafe {
            Decoder::callback(
                ptr::null(),
                4,
                4,
                AVPixelFormat::AV_PIX_FMT_YUV420P as c_int,
                linesizes.as_mut_ptr(),
                datas.as_mut_ptr(),
                1,
            );
            Decoder::callback(
                (&mut frames as *mut Vec<DecodeFrame>).cast(),
                4,
                4,
                AVPixelFormat::AV_PIX_FMT_YUV420P as c_int,
                ptr::null_mut(),
                datas.as_mut_ptr(),
                1,
            );
            Decoder::callback(
                (&mut frames as *mut Vec<DecodeFrame>).cast(),
                4,
                4,
                AVPixelFormat::AV_PIX_FMT_YUV420P as c_int,
                linesizes.as_mut_ptr(),
                ptr::null_mut(),
                1,
            );
            Decoder::callback(
                (&mut frames as *mut Vec<DecodeFrame>).cast(),
                4,
                4,
                -999,
                linesizes.as_mut_ptr(),
                datas.as_mut_ptr(),
                1,
            );
            let mut bad_linesizes = [-4, 2, 2, 0, 0, 0, 0, 0];
            Decoder::callback(
                (&mut frames as *mut Vec<DecodeFrame>).cast(),
                4,
                4,
                AVPixelFormat::AV_PIX_FMT_YUV420P as c_int,
                bad_linesizes.as_mut_ptr(),
                datas.as_mut_ptr(),
                1,
            );
            Decoder::callback(
                (&mut frames as *mut Vec<DecodeFrame>).cast(),
                4,
                1,
                AVPixelFormat::AV_PIX_FMT_YUV420P as c_int,
                linesizes.as_mut_ptr(),
                datas.as_mut_ptr(),
                1,
            );
        }
        assert!(frames.is_empty());

        unsafe {
            Decoder::callback(
                (&mut frames as *mut Vec<DecodeFrame>).cast(),
                4,
                4,
                AVPixelFormat::AV_PIX_FMT_YUV420P as c_int,
                linesizes.as_mut_ptr(),
                datas.as_mut_ptr(),
                1,
            );
        }
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0].pixfmt, AVPixelFormat::AV_PIX_FMT_YUV420P);
        assert!(frames[0].key);
        assert_eq!(frames[0].data[0], y);
        assert_eq!(frames[0].data[1], u);
        assert_eq!(frames[0].data[2], v);
        assert_eq!(frames[0].linesize, vec![4, 2, 2]);
    }
}
