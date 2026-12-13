package backend

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/textproto"
	"strings"
	"testing"

	"github.com/chai2010/webp"
	"github.com/danielgtaylor/huma/v2/humatest"
)

func artPNG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{uint8(x), uint8(y), uint8(x + y), 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// artMultipart builds a multipart body whose file part carries an explicit
// content type, which CreateFormFile does not allow.
func artMultipart(t *testing.T, filename, contentType string, data []byte) (string, *bytes.Buffer) {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	h := textproto.MIMEHeader{}
	h.Set("Content-Disposition", fmt.Sprintf(`form-data; name="file"; filename=%q`, filename))
	h.Set("Content-Type", contentType)
	p, err := mw.CreatePart(h)
	if err != nil {
		t.Fatal(err)
	}
	p.Write(data)
	mw.Close()
	return mw.FormDataContentType(), &body
}

func artUpload(t *testing.T, api humatest.TestAPI, filename, contentType string, data []byte) *httptest.ResponseRecorder {
	t.Helper()
	ct, body := artMultipart(t, filename, contentType, data)
	return api.Post("/api/artifact", "Content-Type: "+ct, body)
}

func artUploadOK(t *testing.T, api humatest.TestAPI, data []byte) uint {
	t.Helper()
	resp := artUpload(t, api, "a.png", "image/png", data)
	if resp.Code != http.StatusOK {
		t.Fatalf("upload: %d %s", resp.Code, resp.Body.String())
	}
	var id uint
	if err := json.Unmarshal(resp.Body.Bytes(), &id); err != nil || id == 0 {
		t.Fatalf("bad id %q: %v", resp.Body.String(), err)
	}
	return id
}

func artCount(t *testing.T, table string) (n int64) {
	t.Helper()
	if err := db.Table(table).Where("deleted_at IS NULL").Count(&n).Error; err != nil {
		t.Fatal(err)
	}
	return
}

func artCreateRecord(t *testing.T, api humatest.TestAPI, artifacts ...uint) uint {
	t.Helper()
	resp := api.Post("/api/record", map[string]any{"Title": "r"})
	if resp.Code != http.StatusOK {
		t.Fatalf("create record: %d %s", resp.Code, resp.Body.String())
	}
	var r struct{ ID uint }
	json.Unmarshal(resp.Body.Bytes(), &r)
	if len(artifacts) > 0 {
		resp = api.Patch(fmt.Sprintf("/api/record/%d", r.ID), map[string]any{"Artifacts": artifacts})
		if resp.Code != http.StatusOK {
			t.Fatalf("attach: %d %s", resp.Code, resp.Body.String())
		}
	}
	return r.ID
}

func TestArtifactUpload(t *testing.T) {
	good := artPNG(t, 32, 32)
	tests := []struct {
		name, filename, contentType string
		data                        []byte
		wantOK                      bool
		wantStatus                  int
	}{
		{"image content type", "a.png", "image/png", good, true, 0},
		{"extension only", "a.jpg", "application/octet-stream", good, true, 0},
		{"webp extension only", "a.webp", "application/octet-stream", good, true, 0},
		{"text file", "a.txt", "text/plain", []byte("hello"), false, http.StatusUnsupportedMediaType},
		{"pdf", "a.pdf", "application/pdf", []byte("%PDF-1.4"), false, http.StatusUnsupportedMediaType},
		{"no extension, octet-stream", "blob", "application/octet-stream", good, false, http.StatusUnsupportedMediaType},
		{"corrupt image", "a.png", "image/png", []byte("not an image"), false, 0},
		{"empty image", "a.png", "image/png", nil, false, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			api := newTestAPI(t)
			resp := artUpload(t, api, tt.filename, tt.contentType, tt.data)
			if tt.wantOK {
				if resp.Code != http.StatusOK {
					t.Fatalf("got %d %s", resp.Code, resp.Body.String())
				}
				// original + small + large preview rows
				if n := artCount(t, "artifacts"); n != 3 {
					t.Errorf("artifact rows = %d, want 3", n)
				}
				return
			}
			if resp.Code < 400 || (tt.wantStatus != 0 && resp.Code != tt.wantStatus) {
				t.Fatalf("got %d, want error %d: %s", resp.Code, tt.wantStatus, resp.Body.String())
			}
			// failed uploads must not leave rows behind
			if n := artCount(t, "artifacts"); n != 0 {
				t.Errorf("artifact rows = %d, want 0", n)
			}
		})
	}
}

func TestArtifactUploadMissingFile(t *testing.T) {
	api := newTestAPI(t)
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	mw.WriteField("other", "x")
	mw.Close()
	resp := api.Post("/api/artifact", "Content-Type: "+mw.FormDataContentType(), &body)
	if resp.Code < 400 || resp.Code >= 500 {
		t.Fatalf("got %d, want 4xx: %s", resp.Code, resp.Body.String())
	}
}

func TestArtifactPreviewSizes(t *testing.T) {
	const small, large = 625 * 1000, 1250 * 1000
	tests := []struct {
		name string
		w, h int
	}{
		{"tiny unchanged", 40, 30},
		{"under small limit", 700, 800},
		{"between limits", 1000, 1000},
		{"over both limits", 2000, 1500},
		{"wide panorama", 3000, 600},
		{"tall", 500, 3000},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			api := newTestAPI(t)
			id := artUploadOK(t, api, artPNG(t, tt.w, tt.h))
			a, err := GetArtifactFromDB(id)
			if err != nil {
				t.Fatal(err)
			}
			for _, p := range []struct {
				name  string
				art   *Artifact
				limit int
			}{{"small", a.SmallPreview, small}, {"large", a.LargePreview, large}} {
				if p.art == nil || p.art.Data == nil {
					t.Fatalf("%s preview missing", p.name)
				}
				cfg, err := webp.DecodeConfig(bytes.NewReader(*p.art.Data))
				if err != nil {
					t.Fatalf("%s preview not webp: %v", p.name, err)
				}
				px := cfg.Width * cfg.Height
				if px > p.limit {
					t.Errorf("%s %dx%d = %d px > %d", p.name, cfg.Width, cfg.Height, px, p.limit)
				}
				if tt.w*tt.h <= p.limit && (cfg.Width != tt.w || cfg.Height != tt.h) {
					t.Errorf("%s resized %dx%d -> %dx%d below limit", p.name, tt.w, tt.h, cfg.Width, cfg.Height)
				}
				if tt.w*tt.h > p.limit && px < p.limit*9/10 {
					t.Errorf("%s %d px shrunk far below limit %d", p.name, px, p.limit)
				}
				wantRatio := float64(tt.w) / float64(tt.h)
				if got := float64(cfg.Width) / float64(cfg.Height); got < wantRatio*0.97 || got > wantRatio*1.03 {
					t.Errorf("%s aspect %.3f, want %.3f", p.name, got, wantRatio)
				}
			}
			if a.Data == nil || len(*a.Data) == 0 {
				t.Error("original not stored")
			}
		})
	}
}

func TestArtifactGet(t *testing.T) {
	api := newTestAPI(t)
	data := artPNG(t, 64, 48)
	id := artUploadOK(t, api, data)
	path := fmt.Sprintf("/api/artifact/%d", id)

	t.Run("preview", func(t *testing.T) {
		resp := api.Get(path)
		if resp.Code != http.StatusOK {
			t.Fatalf("%d", resp.Code)
		}
		if ct := resp.Header().Get("Content-Type"); ct != "image/webp" {
			t.Errorf("content type %q", ct)
		}
		if resp.Header().Get("ETag") == "" || resp.Header().Get("Cache-Control") == "" {
			t.Errorf("missing cache headers: %v", resp.Header())
		}
		if bytes.Equal(resp.Body.Bytes(), data) {
			t.Error("preview equals original")
		}
	})

	t.Run("original", func(t *testing.T) {
		resp := api.Get(path + "?original=true")
		if resp.Code != http.StatusOK {
			t.Fatalf("%d", resp.Code)
		}
		if !bytes.Equal(resp.Body.Bytes(), data) {
			t.Error("original bytes differ")
		}
		if ct := resp.Header().Get("Content-Type"); ct != "image/png" {
			t.Errorf("content type %q", ct)
		}
		if cd := resp.Header().Get("Content-Disposition"); !strings.Contains(cd, `filename="a.png"`) {
			t.Errorf("content disposition %q", cd)
		}
	})

	t.Run("etag conditional", func(t *testing.T) {
		etag := api.Get(path).Header().Get("ETag")
		tests := []struct {
			name, header string
			want         int
		}{
			{"match", etag, http.StatusNotModified},
			{"wildcard", "*", http.StatusNotModified},
			{"mismatch", `"1"`, http.StatusOK},
		}
		for _, tt := range tests {
			t.Run(tt.name, func(t *testing.T) {
				resp := api.Get(path, "If-None-Match: "+tt.header)
				if resp.Code != tt.want {
					t.Errorf("got %d, want %d", resp.Code, tt.want)
				}
				if resp.Code == http.StatusNotModified && resp.Body.Len() != 0 {
					t.Error("304 with body")
				}
			})
		}
	})

	t.Run("not found", func(t *testing.T) {
		if resp := api.Get("/api/artifact/99999"); resp.Code != http.StatusNotFound {
			t.Errorf("got %d", resp.Code)
		}
	})
}

func TestArtifactDelete(t *testing.T) {
	api := newTestAPI(t)
	id := artUploadOK(t, api, artPNG(t, 20, 20))
	db.Create(&ScannedCode{ArtifactID: id, Format: "QR_CODE", Value: "x"})

	if resp := api.Delete(fmt.Sprintf("/api/artifact/%d", id)); resp.Code >= 300 {
		t.Fatalf("delete: %d %s", resp.Code, resp.Body.String())
	}
	if n := artCount(t, "artifacts"); n != 0 {
		t.Errorf("artifact rows = %d, want 0 (previews must go too)", n)
	}
	if n := artCount(t, "scanned_codes"); n != 0 {
		t.Errorf("scanned codes = %d, want 0", n)
	}
	if resp := api.Delete(fmt.Sprintf("/api/artifact/%d", id)); resp.Code != http.StatusNotFound {
		t.Errorf("second delete: %d", resp.Code)
	}
	if resp := api.Delete("/api/artifact/99999"); resp.Code != http.StatusNotFound {
		t.Errorf("missing delete: %d", resp.Code)
	}
}

func TestArtifactAttachToRecord(t *testing.T) {
	api := newTestAPI(t)
	id := artUploadOK(t, api, artPNG(t, 20, 20))
	rid := artCreateRecord(t, api, id)

	var a Artifact
	if err := db.First(&a, id).Error; err != nil {
		t.Fatal(err)
	}
	if a.RecordID == nil || *a.RecordID != rid {
		t.Fatalf("record_id = %v, want %d", a.RecordID, rid)
	}

	resp := api.Get(fmt.Sprintf("/api/record/%d", rid))
	var rec struct{ Artifacts []struct{ ID uint } }
	json.Unmarshal(resp.Body.Bytes(), &rec)
	if len(rec.Artifacts) != 1 || rec.Artifacts[0].ID != id {
		t.Errorf("record artifacts = %+v, want [%d]", rec.Artifacts, id)
	}

	t.Run("unknown artifact id", func(t *testing.T) {
		resp := api.Patch(fmt.Sprintf("/api/record/%d", rid), map[string]any{"Artifacts": []uint{99999}})
		if resp.Code != http.StatusNotFound {
			t.Errorf("got %d", resp.Code)
		}
	})

	t.Run("delete artifact detaches from record", func(t *testing.T) {
		api.Delete(fmt.Sprintf("/api/artifact/%d", id))
		resp := api.Get(fmt.Sprintf("/api/record/%d", rid))
		var rec struct{ Artifacts []struct{ ID uint } }
		json.Unmarshal(resp.Body.Bytes(), &rec)
		if len(rec.Artifacts) != 0 {
			t.Errorf("record artifacts = %+v, want none", rec.Artifacts)
		}
	})
}

func TestArtifactRecordDeleteCascade(t *testing.T) {
	api := newTestAPI(t)
	id := artUploadOK(t, api, artPNG(t, 20, 20))
	rid := artCreateRecord(t, api, id)
	db.Create(&Embedding{RecordID: &rid, EmbedModel: "m", Data: []byte("x"), Hash: "r"})
	db.Create(&Embedding{ArtifactID: &id, EmbedModel: "m", Data: []byte("x"), Hash: "a"})
	db.Create(&EmbeddingJob{JobType: JobTypeRecord, TargetID: rid, Status: JobStatusPending, EmbedModel: "m"})
	db.Create(&EmbeddingJob{JobType: JobTypeArtifact, TargetID: id, Status: JobStatusPending, EmbedModel: "m"})
	defer func() {
		var n int64
		db.Model(&Embedding{}).Count(&n)
		var j int64
		db.Model(&EmbeddingJob{}).Where("target_id IN ?", []uint{rid, id}).Where("status = ?", JobStatusPending).Count(&j)
		if n != 0 || j != 0 {
			t.Errorf("leftovers after cascade: embeddings=%d pending jobs=%d", n, j)
		}
	}()

	if resp := api.Delete(fmt.Sprintf("/api/record/%d", rid)); resp.Code >= 300 {
		t.Fatalf("delete record: %d %s", resp.Code, resp.Body.String())
	}
	// Artifacts must not outlive the record they were attached to.
	var a Artifact
	if err := db.First(&a, id).Error; err == nil {
		t.Fatalf("artifact %d survives record delete (record_id=%v)", id, a.RecordID)
	}
}

func artImagePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}
