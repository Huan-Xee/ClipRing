package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"image"
	"image/draw"
	_ "image/gif"
	_ "image/jpeg"
	"image/png"
	"math/bits"
	"unicode/utf16"
)

var hLE = binary.LittleEndian
var hInvalidBitmap = errors.New("不支持的位图格式或图像尺寸")

func hDims(w, h int) bool { return w > 0 && h > 0 && int64(w) <= int64(hMaxPixels)/int64(h) }

func hUTF16(data []byte) string {
	u := make([]uint16, 0, len(data)/2)
	for len(data) >= 2 {
		v := hLE.Uint16(data)
		if v == 0 {
			break
		}
		u = append(u, v)
		data = data[2:]
	}
	return string(utf16.Decode(u))
}

func hWide(s string) []byte {
	u := utf16.Encode([]rune(s))
	b := make([]byte, 2*(len(u)+1))
	for n, v := range u {
		hLE.PutUint16(b[n*2:], v)
	}
	return b
}

func hDrop(files []string) []byte {
	b := make([]byte, 20)
	hLE.PutUint32(b, 20)
	hLE.PutUint32(b[16:], 1)
	for _, f := range files {
		b = append(b, hWide(f)...)
	}
	return append(b, 0, 0)
}

func hChannel(v, mask uint32) uint8 {
	if mask == 0 {
		return 255
	}
	shift := bits.TrailingZeros32(mask)
	max := uint64(mask >> shift)
	return uint8((uint64((v&mask)>>shift)*255 + max/2) / max)
}

// Packed CF_DIB / CF_DIBV5: header, optional bit masks and palette, then
// DWORD-aligned pixel rows. Negative heights represent top-down rasters.
func hDecodeDIB(data []byte) (*image.NRGBA, error) {
	if len(data) < 40 {
		return nil, hInvalidBitmap
	}
	hdr := int(hLE.Uint32(data))
	switch hdr {
	case 40, 52, 56, 108, 124:
	default:
		return nil, hInvalidBitmap
	}
	if hdr > len(data) || hLE.Uint16(data[12:]) != 1 {
		return nil, hInvalidBitmap
	}
	w := int(int32(hLE.Uint32(data[4:])))
	signedHeight := int64(int32(hLE.Uint32(data[8:])))
	height := signedHeight
	if height < 0 {
		height = -height
	}
	if height > hMaxPixels || !hDims(w, int(height)) {
		return nil, hInvalidBitmap
	}
	h := int(height)
	depth := int(hLE.Uint16(data[14:]))
	comp := hLE.Uint32(data[16:])
	if (depth != 8 && depth != 16 && depth != 24 && depth != 32) || (comp != 0 && comp != 3 && comp != 6) {
		return nil, hInvalidBitmap
	}
	if (comp == 3 || comp == 6) && (depth != 16 && depth != 32) {
		return nil, hInvalidBitmap
	}
	offset := hdr
	masks := [4]uint32{0xff0000, 0xff00, 0xff, 0}
	if depth == 16 {
		masks = [4]uint32{0x7c00, 0x03e0, 0x001f, 0}
	}
	if comp != 0 {
		n := 3
		if hdr >= 56 || comp == 6 {
			n = 4
		}
		if 40+4*n > len(data) {
			return nil, hInvalidBitmap
		}
		if hdr == 40 {
			offset += n * 4
		} else if hdr < 40+n*4 {
			return nil, hInvalidBitmap
		}
		for i := 0; i < n; i++ {
			masks[i] = hLE.Uint32(data[40+i*4:])
		}
		if masks[0] == 0 || masks[1] == 0 || masks[2] == 0 {
			return nil, hInvalidBitmap
		}
	}
	count := uint64(hLE.Uint32(data[32:]))
	if depth == 8 && count == 0 {
		count = 256
	}
	if count > uint64(len(data)-offset)/4 {
		return nil, hInvalidBitmap
	}
	palette := data[offset : offset+int(count)*4]
	offset += len(palette)
	stride := ((int64(w)*int64(depth) + 31) / 32) * 4
	if stride*height > int64(len(data)-offset) {
		return nil, hInvalidBitmap
	}
	dst := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		row := y
		if signedHeight > 0 {
			row = h - 1 - y
		}
		src := data[offset+row*int(stride):]
		out := dst.Pix[y*dst.Stride:]
		for x := 0; x < w; x++ {
			var r, g, b, a uint8
			a = 255
			switch depth {
			case 8:
				i := int(src[x]) * 4
				if i+4 > len(palette) {
					return nil, hInvalidBitmap
				}
				b, g, r = palette[i], palette[i+1], palette[i+2]
			case 24:
				i := x * 3
				b, g, r = src[i], src[i+1], src[i+2]
			case 16, 32:
				var v uint32
				if depth == 16 {
					v = uint32(hLE.Uint16(src[x*2:]))
				} else {
					v = hLE.Uint32(src[x*4:])
				}
				r, g, b, a = hChannel(v, masks[0]), hChannel(v, masks[1]), hChannel(v, masks[2]), hChannel(v, masks[3])
			}
			i := x * 4
			out[i], out[i+1], out[i+2], out[i+3] = r, g, b, a
		}
	}
	return dst, nil
}

type hPNGBuffer struct{ bytes.Buffer }

func (b *hPNGBuffer) Write(data []byte) (int, error) {
	if len(data) > hMaxEntry-b.Len() {
		return 0, errors.New("图片超过历史容量")
	}
	return b.Buffer.Write(data)
}

func hEncodePNG(img image.Image) ([]byte, error) {
	var out hPNGBuffer
	encoder := png.Encoder{CompressionLevel: png.BestSpeed}
	if err := encoder.Encode(&out, img); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

func hNormalizeImage(b []byte) ([]byte, error) {
	if len(b) >= 14 && string(b[:2]) == "BM" {
		// BMP files use a file header and may have a gap before the DIB
		// pixels. Smooth over that gap using the explicit file offset.
		if len(b) < 54 {
			return nil, hInvalidBitmap
		}
		hdr := int(hLE.Uint32(b[14:]))
		if hdr < 40 || hdr > len(b)-14 {
			return nil, hInvalidBitmap
		}
		offset := uint64(hLE.Uint32(b[10:]))
		extra := uint64(hLE.Uint32(b[46:])) * 4
		depth := hLE.Uint16(b[28:])
		comp := hLE.Uint32(b[30:])
		if depth == 8 && extra == 0 {
			extra = 1024
		}
		if hdr == 40 && comp == 3 {
			extra += 12
		}
		if hdr == 40 && comp == 6 {
			extra += 16
		}
		headerEnd := 14 + uint64(hdr) + extra
		if offset < headerEnd || offset > uint64(len(b)) {
			return nil, hInvalidBitmap
		}
		raw := b[14:]
		if offset != headerEnd {
			raw = append(append([]byte(nil), b[14:headerEnd]...), b[offset:]...)
		}
		img, err := hDecodeDIB(raw)
		if err != nil {
			return nil, err
		}
		return hEncodePNG(img)
	}
	config, kind, err := image.DecodeConfig(bytes.NewReader(b))
	if err != nil || !hDims(config.Width, config.Height) {
		return nil, hInvalidBitmap
	}
	if kind == "png" && len(b) <= hMaxEntry {
		return b, nil
	}
	img, _, err := image.Decode(bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	return hEncodePNG(img)
}

func hDIBForPNG(b []byte) ([]byte, error) {
	cfg, err := png.DecodeConfig(bytes.NewReader(b))
	if err != nil || !hDims(cfg.Width, cfg.Height) {
		return nil, hInvalidBitmap
	}
	img, err := png.Decode(bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	rect := image.Rect(0, 0, cfg.Width, cfg.Height)
	rgba := image.NewNRGBA(rect)
	draw.Draw(rgba, rect, img, img.Bounds().Min, draw.Src)
	out := make([]byte, 124+len(rgba.Pix))
	hLE.PutUint32(out, 124)
	hLE.PutUint32(out[4:], uint32(cfg.Width))
	hLE.PutUint32(out[8:], uint32(-int32(cfg.Height)))
	hLE.PutUint16(out[12:], 1)
	hLE.PutUint16(out[14:], 32)
	hLE.PutUint32(out[16:], 3)
	hLE.PutUint32(out[20:], uint32(len(rgba.Pix)))
	for i, mask := range []uint32{0x00ff0000, 0x0000ff00, 0x000000ff, 0xff000000} {
		hLE.PutUint32(out[40+4*i:], mask)
	}
	hLE.PutUint32(out[56:], 0x73524742) // LCS_sRGB
	hLE.PutUint32(out[108:], 4)         // LCS_GM_IMAGES
	for i := 0; i < len(rgba.Pix); i += 4 {
		out[124+i], out[125+i], out[126+i], out[127+i] = rgba.Pix[i+2], rgba.Pix[i+1], rgba.Pix[i], rgba.Pix[i+3]
	}
	return out, nil
}
