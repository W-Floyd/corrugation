package backend

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"fmt"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"os"
	"testing"

	"github.com/danielgtaylor/huma/v2/humatest"
)

type impFile struct {
	name string
	data []byte
}

func impTarGz(t *testing.T, files ...impFile) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for _, f := range files {
		if err := tw.WriteHeader(&tar.Header{Name: f.name, Mode: 0o644, Size: int64(len(f.data))}); err != nil {
			t.Fatal(err)
		}
		tw.Write(f.data)
	}
	tw.Close()
	gz.Close()
	return buf.Bytes()
}

func impStore(t *testing.T, entities map[string]legacyEntity) impFile {
	t.Helper()
	b, err := json.Marshal(legacyStore{Entities: entities})
	if err != nil {
		t.Fatal(err)
	}
	return impFile{"data/store.json", b}
}

func impPost(t *testing.T, api humatest.TestAPI, query string, archive []byte) (int, ImportResult) {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	h := textproto.MIMEHeader{}
	h.Set("Content-Disposition", `form-data; name="file"; filename="x.tar.gz"`)
	h.Set("Content-Type", "application/gzip")
	p, _ := mw.CreatePart(h)
	p.Write(archive)
	mw.Close()
	resp := api.Post("/api/import"+query, "Content-Type: "+mw.FormDataContentType(), &body)
	var res ImportResult
	if resp.Code == http.StatusOK {
		if err := json.Unmarshal(resp.Body.Bytes(), &res); err != nil {
			t.Fatal(err)
		}
	}
	return resp.Code, res
}

func impRecord(t *testing.T, id uint) Record {
	t.Helper()
	var r Record
	if err := db.First(&r, id).Error; err != nil {
		t.Fatalf("record %d: %v", id, err)
	}
	return r
}

func TestImportLegacy(t *testing.T) {
	webp1 := []byte("RIFF-fake-1")
	webp2 := []byte("RIFF-fake-2")
	api := newTestAPI(t)
	archive := impTarGz(t,
		impStore(t, map[string]legacyEntity{
			"1": {ID: 1, Name: "Shelf", Description: "top"},
			"2": {ID: 2, Name: "Box", Location: 1, Artifacts: []int{10, 11, 999}, Metadata: legacyMetadata{Quantity: 3}},
			"3": {ID: 3, Name: "42", Metadata: legacyMetadata{IsLabeled: true}},
			"4": {ID: 4, Name: "17 - Screws", Metadata: legacyMetadata{IsLabeled: true}},
			"5": {ID: 5, Name: "17 - unlabeled", Metadata: legacyMetadata{IsLabeled: false}},
			"6": {ID: 6, Name: "abc - Nuts", Metadata: legacyMetadata{IsLabeled: true}},
			"7": {ID: 7, Name: "Washers", Metadata: legacyMetadata{IsLabeled: true}},
		}),
		impFile{"data/artifacts/10.webp", webp1},
		impFile{"data/artifacts/11.webp", webp2},
		impFile{"data/artifacts/notanumber.webp", []byte("x")},
		impFile{"data/artifacts/12.png", []byte("x")},
		impFile{"data/other/13.webp", []byte("x")},
	)

	code, res := impPost(t, api, "", archive)
	if code != http.StatusOK {
		t.Fatalf("status %d", code)
	}
	if res.EntitiesImported != 7 || res.ArtifactsImported != 2 {
		t.Fatalf("result %+v, want 7 entities / 2 artifacts", res)
	}

	str := func(p *string) string {
		if p == nil {
			return "<nil>"
		}
		return *p
	}
	tests := []struct {
		id         uint
		title, ref string
	}{
		{1, "Shelf", "<nil>"},
		{2, "Box", "<nil>"},
		{3, "<nil>", "42"},
		{4, "Screws", "17"},
		{5, "17 - unlabeled", "<nil>"},
		{6, "abc - Nuts", "<nil>"},
		{7, "Washers", "<nil>"},
	}
	for _, tt := range tests {
		t.Run(fmt.Sprintf("entity %d", tt.id), func(t *testing.T) {
			r := impRecord(t, tt.id)
			if str(r.Title) != tt.title || str(r.ReferenceNumber) != tt.ref {
				t.Errorf("title=%s ref=%s, want %s / %s", str(r.Title), str(r.ReferenceNumber), tt.title, tt.ref)
			}
		})
	}

	t.Run("fields and hierarchy", func(t *testing.T) {
		if r := impRecord(t, 1); str(r.Description) != "top" {
			t.Errorf("description %s", str(r.Description))
		}
		r := impRecord(t, 2)
		if r.ParentID == nil || *r.ParentID != 1 {
			t.Errorf("parent %v", r.ParentID)
		}
		if r.Quantity == nil || *r.Quantity != 3 {
			t.Errorf("quantity %v", r.Quantity)
		}
	})

	t.Run("artifacts stored under legacy ids and linked", func(t *testing.T) {
		var arts []Artifact
		db.Where("record_id = ?", 2).Order("id").Find(&arts)
		if len(arts) != 2 || arts[0].ID != 10 || arts[1].ID != 11 {
			t.Fatalf("linked artifacts %+v (dangling 999 must be skipped)", arts)
		}
		if !bytes.Equal(*arts[0].Data, webp1) || *arts[0].ContentType != "image/webp" || *arts[0].OriginalFilename != "10.webp" {
			t.Errorf("artifact 10 = %+v", arts[0])
		}
		if n := artCount(t, "artifacts"); n != 2 {
			t.Errorf("artifact rows %d, want 2 (non-numeric, non-webp and wrong-dir entries skipped)", n)
		}
	})

	t.Run("imported artifact is servable", func(t *testing.T) {
		resp := api.Get("/api/artifact/10?original=true")
		if resp.Code != http.StatusOK || !bytes.Equal(resp.Body.Bytes(), webp1) {
			t.Errorf("%d %q", resp.Code, resp.Body.String())
		}
	})

	t.Run("reimport without reset skips existing", func(t *testing.T) {
		code, res := impPost(t, api, "", archive)
		if code != http.StatusOK {
			t.Fatalf("status %d", code)
		}
		if res.EntitiesImported != 0 || res.ArtifactsImported != 0 {
			t.Errorf("result %+v, want all duplicates skipped", res)
		}
		if n := artCount(t, "records"); n != 7 {
			t.Errorf("records %d", n)
		}
	})

	t.Run("reimport with reset replaces data", func(t *testing.T) {
		pre := artCreateRecord(t, api)
		if code, res := impPost(t, api, "?reset=true", archive); code != http.StatusOK || res.EntitiesImported != 7 || res.ArtifactsImported != 2 {
			t.Fatalf("status %d result %+v", code, res)
		}
		if err := db.First(&Record{}, pre).Error; err == nil {
			t.Error("pre-existing record survived reset")
		}
		if n := artCount(t, "records"); n != 7 {
			t.Errorf("records %d", n)
		}
	})

	t.Run("import user owns records and artifacts", func(t *testing.T) {
		if _, err := ImportFromReader(context.Background(), bytes.NewReader(archive), true, "alice"); err != nil {
			t.Fatal(err)
		}
		alice, err := loadUser("alice")
		if err != nil {
			t.Fatal(err)
		}
		for _, table := range []string{"records", "artifacts"} {
			var unowned int64
			db.Table(table).Where("owner_id IS NULL OR owner_id != ?", alice.ID).Count(&unowned)
			if unowned != 0 {
				t.Errorf("%s: %d rows not owned by the import user", table, unowned)
			}
		}
	})
}

func TestImportInvalid(t *testing.T) {
	notGzip := []byte("plain text")
	badJSON := impTarGz(t, impFile{"store.json", []byte("{")})
	noEntities := impTarGz(t, impFile{"store.json", []byte("{}")})
	noStore := impTarGz(t, impFile{"data/artifacts/1.webp", []byte("x")})
	truncated := impTarGz(t, impFile{"store.json", bytes.Repeat([]byte("x"), 5000)})
	truncated = truncated[:len(truncated)/2]

	tests := []struct {
		name    string
		query   string
		archive []byte
		want    int
	}{
		{"not gzip", "", notGzip, http.StatusBadRequest},
		{"invalid store.json", "", badJSON, http.StatusBadRequest},
		{"empty entities", "", noEntities, http.StatusBadRequest},
		{"no store.json", "", noStore, http.StatusBadRequest},
		{"truncated archive", "", truncated, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			api := newTestAPI(t)
			keep := artCreateRecord(t, api)
			code, _ := impPost(t, api, tt.query, tt.archive)
			if code < 400 || (tt.want != 0 && code != tt.want) {
				t.Errorf("got %d, want %d", code, tt.want)
			}
			// Invalid archives fail before the reset step.
			if err := db.First(&Record{}, keep).Error; err != nil {
				t.Errorf("existing data lost: %v", err)
			}
		})
	}

	t.Run("reset with store-less archive keeps data", func(t *testing.T) {
		api := newTestAPI(t)
		keep := artCreateRecord(t, api)
		code, _ := impPost(t, api, "?reset=true", noStore)
		if code != http.StatusBadRequest {
			t.Fatalf("got %d", code)
		}
		if err := db.First(&Record{}, keep).Error; err != nil {
			t.Errorf("existing data lost: %v", err)
		}
	})
}

func TestImportBrunoFixture(t *testing.T) {
	data, err := os.ReadFile("../bruno/fixtures/corrugation.tar.gz")
	if err != nil {
		t.Skip("fixture missing")
	}
	api := newTestAPI(t)
	code, res := impPost(t, api, "?reset=true", data)
	if code != http.StatusOK {
		t.Fatalf("status %d", code)
	}
	if res.EntitiesImported == 0 || res.ArtifactsImported == 0 {
		t.Errorf("result %+v", res)
	}
	if n := artCount(t, "records"); int(n) != res.EntitiesImported {
		t.Errorf("records %d != imported %d", n, res.EntitiesImported)
	}
}
