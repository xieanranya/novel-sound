//! Restores a raster stored as horizontal strips in reverse order.

use std::io::Cursor;

use image::{
    codecs::{
        jpeg::JpegEncoder,
        png::{CompressionType, FilterType, PngEncoder},
        webp::WebPEncoder,
    },
    ExtendedColorType, ImageEncoder, ImageFormat, ImageReader, Limits,
};
const MAX_DIMENSION: u32 = 16_384;
const MAX_PIXELS: u32 = 6_000_000;

fn restore_rows(bytes: &mut [u8], stride: usize, height: usize, count: usize) {
    // Reading order is the reverse of storage order. The final stored slice
    // includes the remainder rows, and the rows inside each slice keep their order.
    let block = height / count;
    let basic_rows = (count - 1) * block;
    bytes[..basic_rows * stride]
        .chunks_exact_mut(block * stride)
        .for_each(|slice| {
            reverse_rows(slice, stride);
        });
    reverse_rows(&mut bytes[basic_rows * stride..], stride);
    reverse_rows(bytes, stride);
}

fn reverse_rows(pixels: &mut [u8], stride: usize) {
    let rows = pixels.len() / stride;
    for row in 0..rows / 2 {
        let opposite = (rows - 1 - row) * stride;
        let (first, last) = pixels.split_at_mut(opposite);
        first[row * stride..][..stride].swap_with_slice(&mut last[..stride]);
    }
}

pub(crate) fn restore(bytes: &[u8], count: usize) -> Result<Vec<u8>, ()> {
    if !(2..=20).contains(&count) {
        return Err(());
    }
    let format = image::guess_format(bytes).map_err(|_| ())?;
    if !matches!(
        format,
        ImageFormat::Jpeg | ImageFormat::Png | ImageFormat::WebP
    ) {
        return Err(());
    }
    let reader = ImageReader::with_format(Cursor::new(bytes), format);
    let (width, height) = reader.into_dimensions().map_err(|_| ())?;
    if width == 0
        || width > MAX_DIMENSION
        || height > MAX_DIMENSION
        || height < count as u32
        || width.saturating_mul(height) > MAX_PIXELS
    {
        return Err(());
    }
    let mut reader = ImageReader::with_format(Cursor::new(bytes), format);
    let mut limits = Limits::default();
    limits.max_image_width = Some(width);
    limits.max_image_height = Some(height);
    limits.max_alloc = Some(u64::from(MAX_PIXELS) * 5);
    reader.limits(limits);
    let decoded = reader.decode().map_err(|_| ())?;
    let mut output = Vec::new();
    if format == ImageFormat::Jpeg || !decoded.color().has_alpha() {
        let mut rgb = decoded.into_rgb8().into_raw();
        restore_rows(&mut rgb, width as usize * 3, height as usize, count);
        if format == ImageFormat::Jpeg {
            JpegEncoder::new_with_quality(&mut output, 94)
                .encode(&rgb, width, height, ExtendedColorType::Rgb8)
                .map_err(|_| ())?;
        } else {
            if format == ImageFormat::WebP {
                WebPEncoder::new_lossless(&mut output)
                    .write_image(&rgb, width, height, ExtendedColorType::Rgb8)
                    .map_err(|_| ())?;
            } else {
                PngEncoder::new_with_quality(&mut output, CompressionType::Fast, FilterType::Sub)
                    .write_image(&rgb, width, height, ExtendedColorType::Rgb8)
                    .map_err(|_| ())?;
            }
        }
    } else {
        let mut rgba = decoded.into_rgba8().into_raw();
        restore_rows(&mut rgba, width as usize * 4, height as usize, count);
        if format == ImageFormat::WebP {
            WebPEncoder::new_lossless(&mut output)
                .write_image(&rgba, width, height, ExtendedColorType::Rgba8)
                .map_err(|_| ())?;
        } else {
            PngEncoder::new_with_quality(&mut output, CompressionType::Fast, FilterType::Sub)
                .write_image(&rgba, width, height, ExtendedColorType::Rgba8)
                .map_err(|_| ())?;
        }
    }
    Ok(output)
}

