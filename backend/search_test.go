package backend

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/textproto"
	"slices"
	"strings"
	"testing"

	"github.com/danielgtaylor/huma/v2/humatest"
)

// srchVec maps text keywords and image pixel colour onto shared axes
// (apple|red, banana|green, cherry|blue, none) so cosine scores are predictable.
func srchVec(in string) []float64 {
	in = strings.TrimPrefix(in, infinityTextQueryPrefix)
	if rest, ok := strings.CutPrefix(in, "data:"); ok {
		_, b64, _ := strings.Cut(rest, ";base64,")
		raw, _ := base64.StdEncoding.DecodeString(b64)
		img, _, err := image.Decode(bytes.NewReader(raw))
		if err != nil {
			return []float64{0, 0, 0, 1}
		}
		r, g, b, _ := img.At(0, 0).RGBA()
		if r|g|b == 0 {
			return []float64{0, 0, 0, 1}
		}
		return []float64{float64(r >> 8), float64(g >> 8), float64(b >> 8), 0}
	}
	l := strings.ToLower(in)
	v := []float64{0, 0, 0, 0}
	for i, ws := range [][]string{{"apple", "red"}, {"banana", "green"}, {"cherry", "blue"}} {
		for _, w := range ws {
			if strings.Contains(l, w) {
				v[i] = 1
			}
		}
	}
	if v[0]+v[1]+v[2] == 0 {
		v[3] = 1
	}
	return v
}

func srchPtr[T any](v T) *T { return &v }

// srchSetup returns an empty-DB API with the fake Infinity wired in and the
// global job queues drained, since workers don't run in tests.
func srchSetup(t *testing.T) humatest.TestAPI {
	t.Helper()
	api := newTestAPI(t)
	fakeInfinity(t, srchVec)
	srchDrainQueue()
	t.Cleanup(srchDrainQueue)
	return api
}

func srchDrainQueue() {
	for _, q := range []chan uint{embeddingJobQueue, suggestionJobQueue} {
	drain:
		for {
			select {
			case <-q:
			default:
				break drain
			}
		}
	}
}

func srchRecord(t *testing.T, title string, parent *uint) uint {
	t.Helper()
	r := Record{ParentID: parent}
	if title != "" {
		r.Title = &title
	}
	if err := db.Create(&r).Error; err != nil {
		t.Fatal(err)
	}
	return r.ID
}

func srchPNG(c color.RGBA) []byte {
	img := image.NewRGBA(image.Rect(0, 0, 4, 4))
	for x := 0; x < 4; x++ {
		for y := 0; y < 4; y++ {
			img.Set(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		panic(err)
	}
	return buf.Bytes()
}

func srchArtifact(t *testing.T, recordID uint, c color.RGBA) uint {
	t.Helper()
	data := srchPNG(c)
	a := Artifact{Data: &data, ContentType: srchPtr("image/png"), OriginalFilename: srchPtr("x.png"), RecordID: &recordID}
	if err := db.Create(&a).Error; err != nil {
		t.Fatal(err)
	}
	return a.ID
}

// srchRunJobs processes every pending job synchronously, as a worker would.
func srchRunJobs(t *testing.T) {
	t.Helper()
	var ids []uint
	if err := db.Model(&EmbeddingJob{}).Where("status = ?", JobStatusPending).Order("id").Pluck("id", &ids).Error; err != nil {
		t.Fatal(err)
	}
	for _, id := range ids {
		processEmbeddingJob(id)
	}
}

func srchRecords(t *testing.T, resp *httptest.ResponseRecorder) []Record {
	t.Helper()
	var out []Record
	if err := json.Unmarshal(resp.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode %q: %v", resp.Body.String(), err)
	}
	return out
}

func srchIDs(rs []Record) []uint {
	ids := make([]uint, len(rs))
	for i, r := range rs {
		ids[i] = r.ID
	}
	return ids
}

func srchSorted(ids []uint) []uint {
	out := slices.Clone(ids)
	slices.Sort(out)
	return out
}

type srchTree struct{ A, B, C, D, E uint }

// A "Apple pie", B "Banana bread", C "Cherry tart" are top-level;
// D "Applesauce" is a child of B and E "Apple" a child of D.
func srchSeedTree(t *testing.T) srchTree {
	t.Helper()
	var tr srchTree
	tr.A = srchRecord(t, "Apple pie", nil)
	tr.B = srchRecord(t, "Banana bread", nil)
	tr.C = srchRecord(t, "Cherry tart", nil)
	tr.D = srchRecord(t, "Applesauce", &tr.B)
	tr.E = srchRecord(t, "Apple", &tr.D)
	return tr
}

func TestSrchCompareEmbeddings(t *testing.T) {
	tests := []struct {
		name    string
		a, b    []float64
		want    float64
		wantErr bool
	}{
		{"identical", []float64{1, 2, 3}, []float64{1, 2, 3}, 1, false},
		{"scaled is identical", []float64{1, 2, 3}, []float64{10, 20, 30}, 1, false},
		{"orthogonal", []float64{1, 0}, []float64{0, 1}, 0, false},
		{"opposite", []float64{1, 0}, []float64{-1, 0}, -1, false},
		{"length mismatch", []float64{1, 0}, []float64{1, 0, 0}, 0, true},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := compareEmbeddings(tc.a, tc.b)
			if (err != nil) != tc.wantErr {
				t.Fatalf("err = %v, wantErr %v", err, tc.wantErr)
			}
			if !tc.wantErr && (got < tc.want-1e-9 || got > tc.want+1e-9) {
				t.Fatalf("got %v, want %v", got, tc.want)
			}
		})
	}
}

func TestSrchTextSearchModes(t *testing.T) {
	tests := []struct {
		name  string
		query string
		want  []uint // keys of srchTree, in expected result order; nil = unordered set check
		order bool
	}{
		{name: "substring ranks whole > word > substring", query: "global=true&searchTextSubstring=true&search=apple", want: []uint{4, 0, 3}, order: true},
		{name: "substring is case-insensitive", query: "global=true&searchTextSubstring=true&search=APPLE", want: []uint{4, 0, 3}, order: true},
		{name: "substring no match", query: "global=true&searchTextSubstring=true&search=zzz"},
		{name: "no search mode set matches nothing", query: "global=true&search=apple"},
		{name: "embedded exact keyword", query: "global=true&searchTextEmbedded=true&search=apple", want: []uint{0, 3, 4}},
		{name: "substring and embedded union without dups", query: "global=true&searchTextEmbedded=true&searchTextSubstring=true&search=banana", want: []uint{1}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := srchSetup(t)
			tr := srchSeedTree(t)
			ids := []uint{tr.A, tr.B, tr.C, tr.D, tr.E}
			srchEmbedAllRecords(t, api)

			resp := api.Get("/api/records?" + tc.query)
			if resp.Code != http.StatusOK {
				t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
			}
			got := srchIDs(srchRecords(t, resp))
			var want []uint
			for _, k := range tc.want {
				want = append(want, ids[k])
			}
			if !tc.order {
				got, want = srchSorted(got), srchSorted(want)
			}
			if !slices.Equal(got, want) {
				t.Fatalf("got %v, want %v", got, want)
			}
		})
	}
}

// srchEmbedAllRecords triggers record embedding via a search (which enqueues
// missing jobs), runs them, and checks the follow-up search is complete.
func srchEmbedAllRecords(t *testing.T, api humatest.TestAPI) {
	t.Helper()
	api.Get("/api/records?global=true&searchTextEmbedded=true&search=warmup")
	srchRunJobs(t)
	if resp := api.Get("/api/records?global=true&searchTextEmbedded=true&search=warmup"); resp.Code != http.StatusOK {
		t.Fatalf("records still pending after jobs ran: %d", resp.Code)
	}
}

func TestSrchTextScoreThresholds(t *testing.T) {
	// "apple banana" is cos 1/sqrt2 ~ 0.7071 from both axis vectors.
	tests := []struct {
		name     string
		minScore string
		wantN    int
	}{
		{"default 0.9 excludes partial matches", "", 0},
		{"below cosine includes", "&minTextScore=0.7", 4},
		{"just above cosine excludes", "&minTextScore=0.71", 0},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := srchSetup(t)
			srchSeedTree(t)
			srchEmbedAllRecords(t, api)

			resp := api.Get("/api/records?global=true&searchTextEmbedded=true&search=apple+banana" + tc.minScore)
			if resp.Code != http.StatusOK {
				t.Fatalf("status %d", resp.Code)
			}
			rs := srchRecords(t, resp)
			if len(rs) != tc.wantN {
				t.Fatalf("got %d results, want %d", len(rs), tc.wantN)
			}
			threshold := minimumTextSearchConfidence
			if tc.minScore != "" {
				fmt.Sscanf(tc.minScore, "&minTextScore=%f", &threshold)
			}
			for i, r := range rs {
				if r.SearchConfidenceText == nil || *r.SearchConfidenceText < threshold {
					t.Fatalf("result %d score %v below threshold %v", r.ID, r.SearchConfidenceText, threshold)
				}
				if i > 0 && *rs[i-1].SearchConfidenceText < *r.SearchConfidenceText {
					t.Fatalf("results not sorted by score descending")
				}
			}
		})
	}
}

func TestSrchExactReferenceMatch(t *testing.T) {
	api := srchSetup(t)
	ref := "REF-42"
	exact := Record{ReferenceNumber: &ref}
	other := Record{Title: srchPtr("ref-42 widget")}
	for _, r := range []*Record{&other, &exact} {
		if err := db.Create(r).Error; err != nil {
			t.Fatal(err)
		}
	}

	// Exact reference matches need no search mode and sort before fuzzy hits.
	resp := api.Get("/api/records?global=true&search=REF-42")
	if got := srchIDs(srchRecords(t, resp)); !slices.Equal(got, []uint{exact.ID}) {
		t.Fatalf("exact-only: got %v", got)
	}
	resp = api.Get("/api/records?global=true&searchTextSubstring=true&search=REF-42")
	got := srchRecords(t, resp)
	if len(got) < 1 || got[0].ID != exact.ID || *got[0].SearchConfidenceText != 1.0 {
		t.Fatalf("exact match not first with score 1: %+v", got)
	}
}

func TestSrchScope(t *testing.T) {
	tests := []struct {
		name  string
		scope func(tr srchTree) string
		want  func(tr srchTree) []uint
	}{
		{"global", func(srchTree) string { return "global=true" }, func(tr srchTree) []uint { return []uint{tr.A, tr.D, tr.E} }},
		{"id without depth is only that record", func(tr srchTree) string { return fmt.Sprintf("id=%d", tr.B) }, func(srchTree) []uint { return nil }},
		{"childrenDepth 1 is direct children", func(tr srchTree) string { return fmt.Sprintf("id=%d&childrenDepth=1", tr.B) }, func(tr srchTree) []uint { return []uint{tr.D} }},
		{"childrenDepth unlimited", func(tr srchTree) string { return fmt.Sprintf("id=%d&childrenDepth=-1", tr.B) }, func(tr srchTree) []uint { return []uint{tr.D, tr.E} }},
		{"id=0 is top level only", func(srchTree) string { return "id=0" }, func(tr srchTree) []uint { return []uint{tr.A} }},
		{"id=0 with unlimited depth reaches descendants", func(srchTree) string { return "id=0&childrenDepth=-1" }, func(tr srchTree) []uint { return []uint{tr.A, tr.D, tr.E} }},
	}
	for _, mode := range []string{"searchTextSubstring", "searchTextEmbedded"} {
		for _, tc := range tests {
			t.Run(mode+"/"+tc.name, func(t *testing.T) {
				api := srchSetup(t)
				tr := srchSeedTree(t)
				srchEmbedAllRecords(t, api)

				resp := api.Get(fmt.Sprintf("/api/records?%s&%s=true&search=apple", tc.scope(tr), mode))
				if resp.Code != http.StatusOK {
					t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
				}
				got, want := srchSorted(srchIDs(srchRecords(t, resp))), srchSorted(tc.want(tr))
				if !slices.Equal(got, want) {
					t.Fatalf("got %v, want %v", got, want)
				}
			})
		}
	}
}

func TestSrchPartialWhenEmbeddingsPending(t *testing.T) {
	api := srchSetup(t)
	tr := srchSeedTree(t)
	srchRecord(t, "", nil) // empty text can never embed; must not keep search partial forever

	// Nothing embedded yet: 207, no results, jobs enqueued for every embeddable record.
	resp := api.Get("/api/records?global=true&searchTextEmbedded=true&search=apple")
	if resp.Code != http.StatusMultiStatus {
		t.Fatalf("status %d, want 207", resp.Code)
	}
	var jobs []EmbeddingJob
	db.Where("status = ?", JobStatusPending).Find(&jobs)
	if len(jobs) != 5 {
		t.Fatalf("got %d jobs, want 5", len(jobs))
	}
	for _, j := range jobs {
		if j.JobType != JobTypeRecord || j.Source != "search" || j.EmbedModel != infinityTextModel {
			t.Fatalf("unexpected job %+v", j)
		}
	}

	// Repeated searches must not stack duplicate jobs.
	api.Get("/api/records?global=true&searchTextEmbedded=true&search=apple")
	var n int64
	db.Model(&EmbeddingJob{}).Count(&n)
	if n != 5 {
		t.Fatalf("jobs after repeat search = %d, want 5", n)
	}

	// Embed only A: still partial globally, but results already include A.
	processEmbeddingJob(jobIDFor(t, tr.A))
	resp = api.Get("/api/records?global=true&searchTextEmbedded=true&search=apple")
	if resp.Code != http.StatusMultiStatus {
		t.Fatalf("status %d, want 207", resp.Code)
	}
	if got := srchIDs(srchRecords(t, resp)); !slices.Equal(got, []uint{tr.A}) {
		t.Fatalf("partial results %v, want [A]", got)
	}

	// Scoped to the embedded record alone there is nothing pending.
	if resp = api.Get(fmt.Sprintf("/api/records?id=%d&searchTextEmbedded=true&search=apple", tr.A)); resp.Code != http.StatusOK {
		t.Fatalf("scoped status %d, want 200", resp.Code)
	}

	srchRunJobs(t)
	if resp = api.Get("/api/records?global=true&searchTextEmbedded=true&search=apple"); resp.Code != http.StatusOK {
		t.Fatalf("status %d after jobs, want 200", resp.Code)
	}
}

func jobIDFor(t *testing.T, target uint) uint {
	t.Helper()
	var j EmbeddingJob
	if err := db.Where("target_id = ?", target).First(&j).Error; err != nil {
		t.Fatal(err)
	}
	return j.ID
}

func TestSrchImageTextSearch(t *testing.T) {
	red, green := color.RGBA{255, 0, 0, 255}, color.RGBA{0, 255, 0, 255}
	// "red green" is cos ~0.7071 from each solid-colour image.
	tests := []struct {
		name     string
		query    string
		minScore string
		want     func(a, b uint) []uint
	}{
		{"exact colour", "red", "", func(a, b uint) []uint { return []uint{a} }},
		{"default 0.2 keeps both partial matches", "red+green", "", func(a, b uint) []uint { return []uint{a, b} }},
		{"minImageScore below cosine", "red+green", "&minImageScore=0.7", func(a, b uint) []uint { return []uint{a, b} }},
		{"minImageScore above cosine", "red+green", "&minImageScore=0.71", func(a, b uint) []uint { return nil }},
		{"unrelated query", "blue", "", func(a, b uint) []uint { return nil }},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := srchSetup(t)
			a, b := srchRecord(t, "one", nil), srchRecord(t, "two", nil)
			srchArtifact(t, a, red)
			srchArtifact(t, b, green)

			url := "/api/records?global=true&searchImage=true&search=" + tc.query + tc.minScore
			if resp := api.Get(url); resp.Code != http.StatusMultiStatus {
				t.Fatalf("status %d before artifacts embedded, want 207", resp.Code)
			}
			srchRunJobs(t)
			resp := api.Get(url)
			if resp.Code != http.StatusOK {
				t.Fatalf("status %d, want 200", resp.Code)
			}
			rs := srchRecords(t, resp)
			if got, want := srchSorted(srchIDs(rs)), srchSorted(tc.want(a, b)); !slices.Equal(got, want) {
				t.Fatalf("got %v, want %v", got, want)
			}
			for _, r := range rs {
				if r.SearchConfidenceImage == nil || *r.SearchConfidenceImage <= 0 {
					t.Fatalf("record %d missing image confidence", r.ID)
				}
			}
		})
	}
}

func TestSrchRecordKeepsBestArtifactScore(t *testing.T) {
	api := srchSetup(t)
	rec := srchRecord(t, "one", nil)
	srchArtifact(t, rec, color.RGBA{255, 0, 0, 255})
	srchArtifact(t, rec, color.RGBA{0, 255, 0, 255})
	api.Get("/api/records?global=true&searchImage=true&search=red")
	srchRunJobs(t)

	rs := srchRecords(t, api.Get("/api/records?global=true&searchImage=true&search=red"))
	if len(rs) != 1 || *rs[0].SearchConfidenceImage < 0.99 {
		t.Fatalf("want one record scored by its best artifact (~1), got %+v", rs)
	}
}

func TestSrchSuggestionSearch(t *testing.T) {
	api := srchSetup(t)
	hit := srchRecord(t, "hit", nil)
	miss := srchRecord(t, "miss", nil)
	excluded := srchRecord(t, "excluded", nil)
	pending := srchRecord(t, "pending", nil)
	db.Model(&Record{}).Where("id = ?", excluded).Update("exclude_from_suggestion_search", true)

	embedFor := func(rec uint, text string) {
		aid := srchArtifact(t, rec, color.RGBA{1, 1, 1, 255})
		e := Embeddings(normalize(srchVec(text)))
		hash, data, _ := e.MarshalEmbeddings("suggest:" + text + fmt.Sprint(aid))
		if err := db.Create(&Embedding{ArtifactID: &aid, EmbedModel: infinityTextModel, Dimensions: uint(len(e)), Data: data, Hash: hash}).Error; err != nil {
			t.Fatal(err)
		}
	}
	embedFor(hit, "apple")
	embedFor(miss, "banana")
	embedFor(excluded, "apple")
	srchArtifact(t, pending, color.RGBA{1, 1, 1, 255})

	resp := api.Get("/api/records?global=true&searchSuggested=true&search=apple")
	if resp.Code != http.StatusMultiStatus {
		t.Fatalf("status %d, want 207 for artifact without suggestion embedding", resp.Code)
	}
	rs := srchRecords(t, resp)
	if got := srchIDs(rs); !slices.Equal(got, []uint{hit}) {
		t.Fatalf("got %v, want only %d (miss below 0.2, excluded opted out)", got, hit)
	}
	if rs[0].SearchConfidenceSuggestion == nil || *rs[0].SearchConfidenceSuggestion < 0.99 {
		t.Fatalf("suggestion score = %v", rs[0].SearchConfidenceSuggestion)
	}
	var n int64
	db.Model(&SuggestionJob{}).Count(&n)
	if n == 0 {
		t.Fatal("no suggestion job enqueued for artifact lacking a text embedding")
	}
}

func srchUpload(api humatest.TestAPI, filename string, content []byte) *httptest.ResponseRecorder {
	var body bytes.Buffer
	w := multipart.NewWriter(&body)
	h := textproto.MIMEHeader{}
	h.Set("Content-Disposition", fmt.Sprintf(`form-data; name="file"; filename=%q`, filename))
	h.Set("Content-Type", "application/octet-stream")
	part, _ := w.CreatePart(h)
	part.Write(content)
	w.Close()
	return api.Post("/api/search/image", "Content-Type: "+w.FormDataContentType(), &body)
}

func TestSrchImageSearchEndpoint(t *testing.T) {
	setup := func(t *testing.T) (humatest.TestAPI, uint, uint) {
		api := srchSetup(t)
		a, b := srchRecord(t, "red one", nil), srchRecord(t, "green one", nil)
		srchArtifact(t, a, color.RGBA{255, 0, 0, 255})
		srchArtifact(t, b, color.RGBA{0, 255, 0, 255})
		api.Get("/api/records?global=true&searchImage=true&search=x")
		srchRunJobs(t)
		return api, a, b
	}

	tests := []struct {
		name string
		c    color.RGBA
		want func(a, b uint) []uint // in expected order
	}{
		{"same colour", color.RGBA{255, 0, 0, 255}, func(a, b uint) []uint { return []uint{a} }},
		{"close colour above 0.6", color.RGBA{255, 128, 0, 255}, func(a, b uint) []uint { return []uint{a} }},
		{"ranked by similarity", color.RGBA{200, 255, 0, 255}, func(a, b uint) []uint { return []uint{b, a} }},
		{"dissimilar below 0.6", color.RGBA{0, 0, 255, 255}, func(a, b uint) []uint { return nil }},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api, a, b := setup(t)
			resp := srchUpload(api, "q.png", srchPNG(tc.c))
			if resp.Code != http.StatusOK {
				t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
			}
			rs := srchRecords(t, resp)
			if got, want := srchIDs(rs), tc.want(a, b); !slices.Equal(got, want) {
				t.Fatalf("got %v, want %v", got, want)
			}
			for i, r := range rs {
				if *r.SearchConfidenceImage < minimumImageToImageSearchConfidence {
					t.Fatalf("score %v below minimum", *r.SearchConfidenceImage)
				}
				if i > 0 && *rs[i-1].SearchConfidenceImage < *r.SearchConfidenceImage {
					t.Fatal("not sorted descending")
				}
			}
		})
	}

	t.Run("not an image", func(t *testing.T) {
		api, _, _ := setup(t)
		if resp := srchUpload(api, "q.png", []byte("definitely not an image")); resp.Code != http.StatusBadRequest {
			t.Fatalf("status %d, want 400", resp.Code)
		}
	})

	t.Run("embedding dimension mismatch is ignored", func(t *testing.T) {
		api, _, _ := setup(t)
		db.Model(&Embedding{}).Where("1 = 1").Update("dimensions", 7)
		resp := srchUpload(api, "q.png", srchPNG(color.RGBA{255, 0, 0, 255}))
		if resp.Code != http.StatusOK || len(srchRecords(t, resp)) != 0 {
			t.Fatalf("status %d body %s", resp.Code, resp.Body.String())
		}
	})

	t.Run("infinity failure is 500", func(t *testing.T) {
		api, _, _ := setup(t)
		srchFailingInfinity(t, nil)
		resp := srchUpload(api, "q.png", srchPNG(color.RGBA{255, 0, 0, 255}))
		if resp.Code != http.StatusInternalServerError {
			t.Fatalf("status %d, want 500", resp.Code)
		}
	})

	t.Run("record with several matching artifacts appears once", func(t *testing.T) {
		api, a, _ := setup(t)
		srchArtifact(t, a, color.RGBA{255, 0, 0, 255})
		srchArtifact(t, a, color.RGBA{255, 0, 0, 255})
		api.Get("/api/records?global=true&searchImage=true&search=x")
		srchRunJobs(t)
		rs := srchRecords(t, srchUpload(api, "q.png", srchPNG(color.RGBA{255, 0, 0, 255})))
		seen := map[uint]int{}
		for _, r := range rs {
			seen[r.ID]++
		}
		if seen[a] != 1 {
			t.Fatalf("record %d returned %d times", a, seen[a])
		}
	})

	t.Run("similar to record: best pair over all its photos, itself excluded", func(t *testing.T) {
		similar := []struct {
			name   string
			photos []color.RGBA
			want   func(a, b uint) []uint
		}{
			{"one matching photo", []color.RGBA{{255, 0, 0, 255}}, func(a, b uint) []uint { return []uint{a} }},
			{"matches through its second photo", []color.RGBA{{0, 0, 255, 255}, {0, 255, 0, 255}}, func(a, b uint) []uint { return []uint{b} }},
			{"each photo matches a different record", []color.RGBA{{255, 0, 0, 255}, {0, 255, 0, 255}}, func(a, b uint) []uint { return []uint{a, b} }},
			{"no photo matches", []color.RGBA{{0, 0, 255, 255}}, func(a, b uint) []uint { return nil }},
		}
		for _, tc := range similar {
			t.Run(tc.name, func(t *testing.T) {
				api, a, b := setup(t)
				src := srchRecord(t, "source", nil)
				for _, c := range tc.photos {
					srchArtifact(t, src, c)
				}
				if resp := api.Get(fmt.Sprintf("/api/record/%d/similar", src)); resp.Code != http.StatusMultiStatus {
					t.Fatalf("unembedded source: status %d, want 207", resp.Code)
				}
				srchRunJobs(t)
				resp := api.Get(fmt.Sprintf("/api/record/%d/similar", src))
				if resp.Code != http.StatusOK {
					t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
				}
				got := srchIDs(srchRecords(t, resp))
				slices.Sort(got)
				if want := tc.want(a, b); !slices.Equal(got, want) {
					t.Fatalf("got %v, want %v", got, want)
				}
			})
		}
	})

	t.Run("similar to unknown record is 404", func(t *testing.T) {
		api, _, _ := setup(t)
		if resp := api.Get("/api/record/9999/similar"); resp.Code != http.StatusNotFound {
			t.Fatalf("status %d, want 404", resp.Code)
		}
	})

	t.Run("soft-deleted record is not returned", func(t *testing.T) {
		api, a, _ := setup(t)
		db.Delete(&Record{}, a)
		if rs := srchRecords(t, srchUpload(api, "q.png", srchPNG(color.RGBA{255, 0, 0, 255}))); len(rs) != 0 {
			t.Fatalf("got %v", srchIDs(rs))
		}
	})

	t.Run("scoped to the caller's records", func(t *testing.T) {
		_, a, b := setup(t)
		u1, u2 := User{Username: "u1"}, User{Username: "u2"}
		db.Create(&u1)
		db.Create(&u2)
		db.Model(&Record{}).Where("id = ?", a).Update("owner_id", u1.ID)
		db.Model(&Record{}).Where("id = ?", b).Update("owner_id", u2.ID)
		ctx := context.WithValue(context.Background(), usernameContextKey, "u1")
		rs, err := GetRecordsWithImageSimilarity(ctx, srchPNG(color.RGBA{255, 255, 0, 255}))
		if err != nil {
			t.Fatal(err)
		}
		if got := srchIDs(rs); !slices.Equal(got, []uint{a}) {
			t.Fatalf("got %v, want only the caller's record %d", got, a)
		}
	})
}

// Searching again after all indexing work has settled must not queue more:
// the frontend re-runs searches and loads every result's thumbnail.
func TestSrchRepeatSearchSettles(t *testing.T) {
	red := color.RGBA{255, 0, 0, 255}
	const q = "/api/records?global=true&searchImage=true&searchTextEmbedded=true&searchSuggested=true&search=apple"
	tests := []struct {
		name  string
		setup func(t *testing.T, o *cfgFakeOllama)
	}{
		{"records with images", func(t *testing.T, o *cfgFakeOllama) {
			srchArtifact(t, srchRecord(t, "apple", nil), red)
		}},
		{"image model overridden in global config", func(t *testing.T, o *cfgFakeOllama) {
			cfg, _ := loadGlobalConfig()
			cfg.InfinityImageModel = "custom/clip"
			if err := saveGlobalConfig(cfg); err != nil {
				t.Fatal(err)
			}
			srchArtifact(t, srchRecord(t, "apple", nil), red)
		}},
		{"record opted out of suggestion search", func(t *testing.T, o *cfgFakeOllama) {
			r := srchRecord(t, "apple", nil)
			db.Model(&Record{}).Where("id = ?", r).Update("exclude_from_suggestion_search", true)
			srchArtifact(t, r, red)
		}},
		{"suggestion with no text", func(t *testing.T, o *cfgFakeOllama) {
			o.response = `{"name":"","description":""}`
			srchArtifact(t, srchRecord(t, "apple", nil), red)
		}},
		{"suggestion stored without its text embedding", func(t *testing.T, o *cfgFakeOllama) {
			a := srchArtifact(t, srchRecord(t, "apple", nil), red)
			_, model, prompt, _, _ := effectiveOllamaConfig()
			if err := saveSuggestion(a, model, suggestionPromptHash(prompt), ItemSuggestions{Name: "Red Apple"}); err != nil {
				t.Fatal(err)
			}
		}},
		{"ollama failing", func(t *testing.T, o *cfgFakeOllama) {
			o.status = http.StatusInternalServerError
			srchArtifact(t, srchRecord(t, "apple", nil), red)
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			api := srchSetup(t)
			o := cfgStartOllama(t)
			tt.setup(t, o)

			counts := func() [3]int64 {
				var e, s int64
				db.Model(&EmbeddingJob{}).Count(&e)
				db.Model(&SuggestionJob{}).Count(&s)
				return [3]int64{e, s, int64(len(o.generateCalls()))}
			}
			var code int
			searchAndSettle := func() {
				resp := api.Get(q)
				code = resp.Code
				for _, r := range srchRecords(t, resp) {
					for _, a := range r.Artifacts {
						api.Get(fmt.Sprintf("/api/artifact/%d", a.ID))
					}
				}
				srchRunJobs(t)
				var ids []uint
				db.Model(&SuggestionJob{}).Where("status = ?", JobStatusPending).Pluck("id", &ids)
				for _, id := range ids {
					processSuggestionJob(id)
				}
				srchRunJobs(t)
				srchDrainQueue()
			}

			for range 3 {
				searchAndSettle()
			}
			before := counts()
			searchAndSettle()
			if after := counts(); after != before {
				t.Errorf("repeat search queued work: [embedding jobs, suggestion jobs, ollama calls] %v -> %v", before, after)
			}
			if code != http.StatusOK {
				t.Errorf("settled search status %d, want 200", code)
			}
		})
	}
}
