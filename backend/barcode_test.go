package backend

import (
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"net/http"
	"testing"

	"github.com/makiuchi-d/gozxing"
	"github.com/makiuchi-d/gozxing/oned"
	zqr "github.com/makiuchi-d/gozxing/qrcode"
)

func barEnable(t *testing.T, formats string) {
	t.Helper()
	cfg, err := loadGlobalConfig()
	if err != nil {
		t.Fatal(err)
	}
	cfg.EnabledBarcodeFormats = formats
	if err := saveGlobalConfig(cfg); err != nil {
		t.Fatal(err)
	}
}

// barImage renders a quiet-zone-padded barcode as a PNG-able image.
func barImage(t *testing.T, format gozxing.BarcodeFormat, content string, w, h int) image.Image {
	t.Helper()
	var (
		m   *gozxing.BitMatrix
		err error
	)
	switch format {
	case gozxing.BarcodeFormat_QR_CODE:
		m, err = zqr.NewQRCodeWriter().EncodeWithoutHint(content, format, w, h)
	case gozxing.BarcodeFormat_CODE_128:
		m, err = oned.NewCode128Writer().EncodeWithoutHint(content, format, w, h)
	case gozxing.BarcodeFormat_EAN_13:
		m, err = oned.NewEAN13Writer().EncodeWithoutHint(content, format, w, h)
	case gozxing.BarcodeFormat_CODE_39:
		m, err = oned.NewCode39Writer().EncodeWithoutHint(content, format, w, h)
	default:
		t.Fatalf("no writer for %v", format)
	}
	if err != nil {
		t.Fatal(err)
	}
	const pad = 20
	img := image.NewGray(image.Rect(0, 0, m.GetWidth()+2*pad, m.GetHeight()+2*pad))
	for i := range img.Pix {
		img.Pix[i] = 255
	}
	for y := 0; y < m.GetHeight(); y++ {
		for x := 0; x < m.GetWidth(); x++ {
			if m.Get(x, y) {
				img.SetGray(x+pad, y+pad, color.Gray{0})
			}
		}
	}
	return img
}

func barPNG(t *testing.T, format gozxing.BarcodeFormat, content string, w, h int) []byte {
	t.Helper()
	img := barImage(t, format, content, w, h)
	b := artImagePNG(t, img)
	return b
}

func TestBarcodeScan(t *testing.T) {
	tests := []struct {
		name    string
		enabled string
		format  gozxing.BarcodeFormat
		content string
		w, h    int
		want    []string // "FORMAT:value", nil means no codes
	}{
		{"qr", "QR_CODE", gozxing.BarcodeFormat_QR_CODE, "https://example.com/x?y=1", 300, 300, []string{"QR_CODE:https://example.com/x?y=1"}},
		{"code128", "CODE_128", gozxing.BarcodeFormat_CODE_128, "ABC-123", 300, 100, []string{"CODE_128:ABC-123"}},
		{"ean13", "EAN_13", gozxing.BarcodeFormat_EAN_13, "5901234123457", 300, 100, []string{"EAN_13:5901234123457"}},
		{"code39", "CODE_39", gozxing.BarcodeFormat_CODE_39, "HELLO42", 400, 100, []string{"CODE_39:HELLO42"}},
		{"format list with spaces and lowercase", " qr_code , code_128 ", gozxing.BarcodeFormat_QR_CODE, "hi", 200, 200, []string{"QR_CODE:hi"}},
		{"unknown format ignored", "BOGUS,QR_CODE", gozxing.BarcodeFormat_QR_CODE, "hi", 200, 200, []string{"QR_CODE:hi"}},
		{"format not enabled", "CODE_128", gozxing.BarcodeFormat_QR_CODE, "hi", 200, 200, nil},
		{"detection disabled", "", gozxing.BarcodeFormat_QR_CODE, "hi", 200, 200, nil},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetDB(t)
			barEnable(t, tt.enabled)
			codes, err := scanBarcodes(7, nil, nil, barPNG(t, tt.format, tt.content, tt.w, tt.h))
			if err != nil {
				t.Fatal(err)
			}
			var got []string
			for _, c := range codes {
				if c.ArtifactID != 7 {
					t.Errorf("artifact id %d", c.ArtifactID)
				}
				got = append(got, c.Format+":"+c.Value)
			}
			if fmt.Sprint(got) != fmt.Sprint(tt.want) {
				t.Errorf("got %v, want %v", got, tt.want)
			}
		})
	}
}

func TestBarcodeScanNonImage(t *testing.T) {
	resetDB(t)
	barEnable(t, "QR_CODE")
	// Undecodable data must not error: a scan failure never fails an upload.
	codes, err := scanBarcodes(1, nil, nil, []byte("garbage"))
	if err != nil || len(codes) != 0 {
		t.Errorf("codes=%v err=%v", codes, err)
	}
}

func TestBarcodeUserOverride(t *testing.T) {
	resetDB(t)
	barEnable(t, "QR_CODE")
	img := barPNG(t, gozxing.BarcodeFormat_QR_CODE, "hi", 200, 200)
	empty, other := "", "CODE_128"
	tests := []struct {
		name string
		user *User
		want int
	}{
		{"nil user uses global", nil, 1},
		{"unset override uses global", &User{}, 1},
		{"explicit empty disables", &User{EnabledBarcodeFormats: &empty}, 0},
		{"override replaces global", &User{EnabledBarcodeFormats: &other}, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			codes, _ := scanBarcodes(1, nil, tt.user, img)
			if len(codes) != tt.want {
				t.Errorf("got %d codes, want %d", len(codes), tt.want)
			}
		})
	}
}

func TestBarcodeReaderForFormat(t *testing.T) {
	for _, f := range KnownBarcodeFormats {
		fr, ok := readerForFormat(f.Value)
		if !ok || fr.reader == nil {
			t.Errorf("%s: no reader", f.Value)
		} else if fr.format.String() != f.Value {
			t.Errorf("%s: reader format %s", f.Value, fr.format)
		}
		if f.Label == "" {
			t.Errorf("%s: empty label", f.Value)
		}
	}
	if _, ok := readerForFormat("NOPE"); ok {
		t.Error("unknown format accepted")
	}
}

func TestBarcodeUploadAndEndpoints(t *testing.T) {
	api := newTestAPI(t)
	barEnable(t, "QR_CODE,CODE_128")
	qr := barPNG(t, gozxing.BarcodeFormat_QR_CODE, "box-42", 300, 300)
	plain := artPNG(t, 50, 50)

	withCode := artUploadOK(t, api, qr)
	without := artUploadOK(t, api, plain)
	rid := artCreateRecord(t, api, withCode, without)

	type codes []struct {
		ArtifactID uint
		Format     string
		Value      string
	}
	get := func(path string) (c codes) {
		t.Helper()
		resp := api.Get(path)
		if resp.Code != http.StatusOK {
			t.Fatalf("%s: %d %s", path, resp.Code, resp.Body.String())
		}
		if err := json.Unmarshal(resp.Body.Bytes(), &c); err != nil {
			t.Fatal(err)
		}
		return
	}

	tests := []struct {
		name, path string
		want       int
	}{
		{"artifact with code", fmt.Sprintf("/api/artifact/%d/codes", withCode), 1},
		{"artifact without code", fmt.Sprintf("/api/artifact/%d/codes", without), 0},
		{"record aggregates artifacts", fmt.Sprintf("/api/record/%d/codes", rid), 1},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			c := get(tt.path)
			if len(c) != tt.want {
				t.Fatalf("got %+v, want %d", c, tt.want)
			}
			for _, x := range c {
				if x.Format != "QR_CODE" || x.Value != "box-42" || x.ArtifactID != withCode {
					t.Errorf("unexpected %+v", x)
				}
			}
		})
	}

	t.Run("missing artifact", func(t *testing.T) {
		if resp := api.Get("/api/artifact/99999/codes"); resp.Code != http.StatusNotFound {
			t.Errorf("got %d", resp.Code)
		}
	})
	t.Run("missing record", func(t *testing.T) {
		if resp := api.Get("/api/record/99999/codes"); resp.Code != http.StatusNotFound {
			t.Errorf("got %d", resp.Code)
		}
	})
	t.Run("deleted artifact drops out of record codes", func(t *testing.T) {
		api.Delete(fmt.Sprintf("/api/artifact/%d", withCode))
		if c := get(fmt.Sprintf("/api/record/%d/codes", rid)); len(c) != 0 {
			t.Errorf("got %+v", c)
		}
	})
}
