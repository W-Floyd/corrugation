package backend

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type cfgFakeOllama struct {
	srv *httptest.Server

	mu        sync.Mutex
	requests  []ollamaGenerateRequest
	pulls     []string
	tags      []string
	status    int    // /api/generate status; 0 = 200
	maxImages int    // reject requests with more images, as Ollama does past num_ctx; 0 = no limit
	response  string // /api/generate "response" field
	rawBody   string // if set, sent verbatim instead of the JSON envelope
}

// cfgStartOllama starts a fake Ollama and points the package defaults at it.
func cfgStartOllama(t *testing.T) *cfgFakeOllama {
	t.Helper()
	cfgSaveGlobals(t)
	f := &cfgFakeOllama{response: `{"name":"Red Mug","description":"ceramic","quantity":2}`}
	f.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		defer f.mu.Unlock()
		switch r.URL.Path {
		case "/api/tags":
			type m struct {
				Name string `json:"name"`
			}
			out := struct {
				Models []m `json:"models"`
			}{}
			for _, n := range f.tags {
				out.Models = append(out.Models, m{n})
			}
			json.NewEncoder(w).Encode(out)
		case "/api/pull":
			var b struct{ Name string }
			json.NewDecoder(r.Body).Decode(&b)
			f.pulls = append(f.pulls, b.Name)
			w.Write([]byte(`{"status":"success"}`))
		case "/api/generate":
			var req ollamaGenerateRequest
			json.NewDecoder(r.Body).Decode(&req)
			f.requests = append(f.requests, req)
			if f.status != 0 {
				http.Error(w, "boom", f.status)
				return
			}
			if f.maxImages > 0 && len(req.Images) > f.maxImages {
				http.Error(w, `{"error":"request (4417 tokens) exceeds the available context size (4096 tokens), try increasing it"}`, http.StatusBadRequest)
				return
			}
			if f.rawBody != "" {
				w.Write([]byte(f.rawBody))
				return
			}
			json.NewEncoder(w).Encode(ollamaGenerateResponse{Response: f.response, Done: true})
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(f.srv.Close)
	SetOllamaConfig(f.srv.URL, "vision-m", 123, 64, "")
	return f
}

func (f *cfgFakeOllama) generateCalls() []ollamaGenerateRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]ollamaGenerateRequest(nil), f.requests...)
}

func cfgPNG(t *testing.T, w, h int) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, image.NewRGBA(image.Rect(0, 0, w, h))); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func cfgImageArtifact(t *testing.T, recordID, owner *uint, w, h int) Artifact {
	t.Helper()
	data, ct := cfgPNG(t, w, h), "image/png"
	a := Artifact{Data: &data, ContentType: &ct, RecordID: recordID, OwnerID: owner}
	if err := db.Create(&a).Error; err != nil {
		t.Fatal(err)
	}
	return a
}

func cfgDrainSuggestionQueue(t *testing.T) {
	t.Helper()
	drain := func() {
		for {
			select {
			case <-suggestionJobQueue:
			default:
				return
			}
		}
	}
	drain()
	t.Cleanup(drain)
}

func TestCfgGenerateItemSuggestions(t *testing.T) {
	tests := []struct {
		name     string
		status   int
		response string
		raw      string
		want     ItemSuggestions
		wantErr  string
	}{
		{"full", 0, `{"name":"Mug","description":"red","quantity":3}`, "", ItemSuggestions{Name: "Mug", Description: "red", Quantity: cfgUintPtr(3)}, ""},
		{"null quantity", 0, `{"name":"Mug","description":"","quantity":null}`, "", ItemSuggestions{Name: "Mug"}, ""},
		{"http error carries status and body", 500, "", "", ItemSuggestions{}, "http error 500"},
		{"empty response", 0, "", "", ItemSuggestions{}, "empty response"},
		{"non-JSON model output", 0, "sorry I cannot", "", ItemSuggestions{}, "non-JSON"},
		{"malformed envelope", 0, "", "not json", ItemSuggestions{}, ""},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			f := cfgStartOllama(t)
			f.status, f.response, f.rawBody = tc.status, tc.response, tc.raw
			img := []byte("fake-jpeg-bytes")
			got, err := generateItemSuggestions(f.srv.URL, "m1", "the prompt", 777, img)
			if tc.wantErr != "" || tc.raw != "" {
				if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
					t.Fatalf("err = %v, want containing %q", err, tc.wantErr)
				}
			} else if err != nil {
				t.Fatal(err)
			}
			if err == nil && (got.Name != tc.want.Name || got.Description != tc.want.Description ||
				(got.Quantity == nil) != (tc.want.Quantity == nil) || (got.Quantity != nil && *got.Quantity != *tc.want.Quantity)) {
				t.Fatalf("got %+v want %+v", got, tc.want)
			}

			reqs := f.generateCalls()
			if len(reqs) != 1 {
				t.Fatalf("requests = %d", len(reqs))
			}
			r := reqs[0]
			if r.Model != "m1" || r.Prompt != "the prompt" || r.Stream || len(r.Images) != 1 ||
				r.Images[0] != base64.StdEncoding.EncodeToString(img) || r.Options["num_ctx"] != float64(777) {
				t.Fatalf("bad request: %+v", r)
			}
			if r.Format == nil {
				t.Fatal("structured-output schema missing")
			}
		})
	}

	t.Run("server down", func(t *testing.T) {
		f := cfgStartOllama(t)
		url := f.srv.URL
		f.srv.Close()
		if _, err := generateItemSuggestions(url, "m", "p", 1, nil); err == nil {
			t.Fatal("expected connection error")
		}
	})
}

func TestCfgOllamaModelEndpoints(t *testing.T) {
	f := cfgStartOllama(t)
	api := newTestAPI(t)
	f.tags = []string{"vision-m", "other:7b"}

	resp := api.Get("/api/ollama/models")
	var names []string
	json.Unmarshal(resp.Body.Bytes(), &names)
	if resp.Code != 200 || len(names) != 2 || names[0] != "vision-m" {
		t.Fatalf("%d %s", resp.Code, resp.Body.String())
	}

	// per-endpoint config comes from the DB row when set
	if err := saveGlobalConfig(GlobalConfig{OllamaAddress: "http://127.0.0.1:1"}); err != nil {
		t.Fatal(err)
	}
	if resp := api.Get("/api/ollama/models"); resp.Code != http.StatusServiceUnavailable {
		t.Fatalf("unreachable: %d", resp.Code)
	}
	saveGlobalConfig(GlobalConfig{})

	f.srv.Config.Handler = http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte("<html>")) })
	if resp := api.Get("/api/ollama/models"); resp.Code != http.StatusServiceUnavailable {
		t.Fatalf("bad body: %d", resp.Code)
	}
}

func TestCfgPullOllamaModel(t *testing.T) {
	f := cfgStartOllama(t)
	api := newTestAPI(t)
	srv := cfgWSServer(t)
	c := cfgDial(t, srv, "", nil)

	if resp := api.Post("/api/ollama/pull", map[string]string{"model": "llava"}); resp.Code != http.StatusAccepted {
		t.Fatalf("%d %s", resp.Code, resp.Body.String())
	}
	if got, ok := cfgRecv(c, 3*time.Second); !ok || got != "ollama_pull_complete:llava" {
		t.Fatalf("broadcast: %q %v", got, ok)
	}
	f.mu.Lock()
	pulls := f.pulls
	f.mu.Unlock()
	if len(pulls) != 1 || pulls[0] != "llava" {
		t.Fatalf("pulls: %v", pulls)
	}

	if resp := api.Post("/api/ollama/pull", map[string]string{"model": ""}); resp.Code != http.StatusBadRequest {
		t.Fatalf("empty model: %d", resp.Code)
	}
}

func TestCfgEnsureOllamaModel(t *testing.T) {
	f := cfgStartOllama(t)
	newTestAPI(t)

	f.tags = []string{"vision-m"}
	EnsureOllamaModel()
	f.mu.Lock()
	n := len(f.pulls)
	f.mu.Unlock()
	if n != 0 {
		t.Fatalf("model present, pulled %d times", n)
	}

	f.tags = nil
	EnsureOllamaModel()
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.pulls) != 1 || f.pulls[0] != "vision-m" {
		t.Fatalf("pulls: %v", f.pulls)
	}
}

func TestCfgWaitForOllama(t *testing.T) {
	f := cfgStartOllama(t)
	newTestAPI(t)
	f.tags = []string{"vision-m"}

	prev := ollamaReady
	ollamaReady = make(chan struct{})
	t.Cleanup(func() { ollamaReady = prev })

	if isOllamaReady() {
		t.Fatal("fresh channel must not be ready")
	}
	done := make(chan struct{})
	go func() { waitForOllama(); close(done) }()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("waitForOllama did not return with the model available")
	}
	if !isOllamaReady() {
		t.Fatal("not ready after waitForOllama")
	}
}

func TestCfgSuggestFromImageEndpoint(t *testing.T) {
	f := cfgStartOllama(t)
	api := newTestAPI(t)

	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	fw, _ := mw.CreateFormFile("file", "x.png")
	fw.Write(cfgPNG(t, 4, 4))
	mw.Close()
	resp := api.Post("/api/suggest", "Content-Type: "+mw.FormDataContentType(), io.NopCloser(&body))
	if resp.Code != 200 {
		t.Fatalf("%d %s", resp.Code, resp.Body.String())
	}
	var s ItemSuggestions
	json.Unmarshal(resp.Body.Bytes(), &s)
	if s.Name != "Red Mug" || s.Quantity == nil || *s.Quantity != 2 {
		t.Fatalf("%+v", s)
	}
	if reqs := f.generateCalls(); len(reqs) != 1 || reqs[0].Model != "vision-m" || reqs[0].Prompt != ollamaSuggestPrompt {
		t.Fatalf("%+v", reqs)
	}

	f.mu.Lock()
	f.status = 500
	f.mu.Unlock()
	body.Reset()
	mw = multipart.NewWriter(&body)
	fw, _ = mw.CreateFormFile("file", "x.png")
	fw.Write([]byte("x"))
	mw.Close()
	if resp := api.Post("/api/suggest", "Content-Type: "+mw.FormDataContentType(), io.NopCloser(&body)); resp.Code != http.StatusServiceUnavailable {
		t.Fatalf("upstream failure: %d", resp.Code)
	}
}

func TestCfgSaveSuggestionUpserts(t *testing.T) {
	resetDB(t)
	if s, err := GetArtifactSuggestion(1, "m"); s != nil || err != nil {
		t.Fatalf("missing: %v %v", s, err)
	}
	if err := saveSuggestion(1, "m", "h1", ItemSuggestions{Name: "a", Quantity: cfgUintPtr(1)}); err != nil {
		t.Fatal(err)
	}
	if err := saveSuggestion(1, "m", "h2", ItemSuggestions{Name: "b"}); err != nil {
		t.Fatal(err)
	}
	saveSuggestion(1, "other", "h1", ItemSuggestions{Name: "c"})
	s, _ := GetArtifactSuggestion(1, "m")
	if s.Name != "b" || s.PromptHash != "h2" || s.Quantity != nil {
		t.Fatalf("not replaced: %+v", s)
	}
	var n int64
	db.Model(&ArtifactSuggestion{}).Count(&n)
	if n != 2 {
		t.Fatalf("rows = %d, want one per (artifact, model)", n)
	}
}

func TestCfgEnqueueSuggestionJobDedup(t *testing.T) {
	newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	count := func() (n int64) { db.Model(&SuggestionJob{}).Count(&n); return }

	EnqueueSuggestionJob(1, nil, "", "m", "store")
	EnqueueSuggestionJob(1, nil, "", "m", "store") // pending duplicate
	EnqueueSuggestionJob(1, nil, "", "other", "store")
	EnqueueSuggestionJob(2, nil, "", "m", "store")
	if count() != 3 {
		t.Fatalf("jobs = %d, want 3", count())
	}
	if len(suggestionJobQueue) != 3 {
		t.Fatalf("queued = %d, want 3", len(suggestionJobQueue))
	}

	db.Model(&SuggestionJob{}).Where("artifact_id = 1 AND ollama_model = ?", "m").Update("status", JobStatusDone)
	EnqueueSuggestionJob(1, nil, "", "m", "store")
	if count() != 4 {
		t.Fatalf("a finished job must not block re-enqueue; jobs = %d", count())
	}
}

func TestCfgRetryFailedSuggestionJobs(t *testing.T) {
	newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	jobs := []SuggestionJob{
		{ArtifactID: 1, OllamaModel: "m", Status: JobStatusFailed, RetryCount: 0, ErrorMsg: "e"},
		{ArtifactID: 2, OllamaModel: "m", Status: JobStatusFailed, RetryCount: maxSuggestionRetries},
		{ArtifactID: 3, OllamaModel: "m", Status: JobStatusDone},
	}
	db.Create(&jobs)
	retryFailedSuggestionJobs()
	var got []SuggestionJob
	db.Order("artifact_id").Find(&got)
	if got[0].Status != JobStatusPending || got[0].RetryCount != 1 || got[0].ErrorMsg != "" {
		t.Fatalf("retryable: %+v", got[0])
	}
	if got[1].Status != JobStatusFailed || got[2].Status != JobStatusDone {
		t.Fatalf("exhausted/done jobs touched: %+v %+v", got[1], got[2])
	}
	if len(suggestionJobQueue) != 1 {
		t.Fatalf("queued = %d", len(suggestionJobQueue))
	}
}

func cfgRunJob(t *testing.T, artifactID uint, owner *uint, username, model string) SuggestionJob {
	t.Helper()
	j := SuggestionJob{ArtifactID: artifactID, OllamaModel: model, OwnerID: owner, Username: username, Status: JobStatusPending, Source: "store"}
	if err := db.Create(&j).Error; err != nil {
		t.Fatal(err)
	}
	processSuggestionJob(j.ID)
	db.First(&j, j.ID)
	return j
}

func TestCfgProcessSuggestionJob(t *testing.T) {
	f := cfgStartOllama(t)
	newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	fakeInfinity(t, func(string) []float64 { return []float64{1, 2, 3} })
	SetInfinityConfig("", "txt", "img", "", "")

	alice, _ := loadUser("alice")
	alice.OllamaSuggestPrompt = cfgStrPtr("alice prompt")
	alice.OllamaNumCtx = cfgIntPtr(321)
	alice.OllamaImageMaxDim = cfgIntPtr(8)
	if err := saveUser(alice); err != nil {
		t.Fatal(err)
	}
	alice, _ = loadUser("alice")

	rec := cfgMkRecord(t, "r", &alice.ID)
	art := cfgImageArtifact(t, &rec.ID, &alice.ID, 40, 20)

	j := cfgRunJob(t, art.ID, &alice.ID, "alice", "vision-m")
	if j.Status != JobStatusDone || j.DurationMs == nil {
		t.Fatalf("job: %+v", j)
	}
	reqs := f.generateCalls()
	if len(reqs) != 1 {
		t.Fatalf("ollama calls = %d", len(reqs))
	}
	if reqs[0].Prompt != "alice prompt" || reqs[0].Options["num_ctx"] != float64(321) || reqs[0].Model != "vision-m" {
		t.Fatalf("per-user ollama config ignored: %+v", reqs[0])
	}
	raw, _ := base64.StdEncoding.DecodeString(reqs[0].Images[0])
	img, err := jpeg.Decode(bytes.NewReader(raw))
	if err != nil {
		t.Fatalf("image sent is not JPEG: %v", err)
	}
	if b := img.Bounds(); b.Dx() > 8 || b.Dy() > 8 || b.Dx() != 8 {
		t.Fatalf("image not fitted to 8px: %v", b)
	}

	s, _ := GetArtifactSuggestion(art.ID, "vision-m")
	if s == nil || s.Name != "Red Mug" || s.PromptHash != suggestionPromptHash("alice prompt") {
		t.Fatalf("suggestion: %+v", s)
	}
	var emb []Embedding
	db.Where("artifact_id = ?", art.ID).Find(&emb)
	if len(emb) != 1 || emb[0].EmbedModel != "txt" || emb[0].Dimensions != 3 {
		t.Fatalf("suggestion text embedding: %+v", emb)
	}

	// same prompt hash already cached: no second Ollama call
	j2 := cfgRunJob(t, art.ID, &alice.ID, "alice", "vision-m")
	if j2.Status != JobStatusDone || len(f.generateCalls()) != 1 {
		t.Fatalf("dedup failed: %+v calls=%d", j2, len(f.generateCalls()))
	}

	// a different user with the default prompt hash is not satisfied by alice's cache
	j3 := cfgRunJob(t, art.ID, nil, "", "vision-m")
	if j3.Status != JobStatusDone || len(f.generateCalls()) != 2 {
		t.Fatalf("default-prompt job should regenerate: calls=%d", len(f.generateCalls()))
	}
	if got := f.generateCalls()[1].Prompt; got != ollamaSuggestPrompt {
		t.Fatalf("anonymous job prompt = %q", got)
	}
}

func TestCfgProcessSuggestionJobFailures(t *testing.T) {
	f := cfgStartOllama(t)
	newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	fakeInfinity(t, func(string) []float64 { return []float64{1} })

	rec := cfgMkRecord(t, "r", nil)
	art := cfgImageArtifact(t, &rec.ID, nil, 4, 4)

	f.mu.Lock()
	f.status = 500
	f.mu.Unlock()
	j := cfgRunJob(t, art.ID, nil, "", "vision-m")
	if j.Status != JobStatusFailed || j.ErrorMsg != "boom (http error 500 from Ollama)" {
		t.Fatalf("%+v", j)
	}
	if s, _ := GetArtifactSuggestion(art.ID, "vision-m"); s != nil {
		t.Fatal("failed job must not cache a suggestion")
	}

	textArt := Artifact{ContentType: cfgStrPtr("application/pdf"), OriginalFilename: cfgStrPtr("a.pdf"), RecordID: &rec.ID}
	db.Create(&textArt)
	if j := cfgRunJob(t, textArt.ID, nil, "", "vision-m"); j.Status != JobStatusDone {
		t.Fatalf("unsupported types are skipped silently: %+v", j)
	}

	missing := SuggestionJob{ArtifactID: 9999, OllamaModel: "m", Status: JobStatusPending}
	db.Create(&missing)
	processSuggestionJob(missing.ID)
	db.First(&missing, missing.ID)
	if missing.Status != JobStatusFailed {
		t.Fatalf("missing artifact: %+v", missing)
	}

	// already-claimed job is a no-op
	claimed := SuggestionJob{ArtifactID: art.ID, OllamaModel: "m", Status: JobStatusProcessing}
	db.Create(&claimed)
	before := len(f.generateCalls())
	processSuggestionJob(claimed.ID)
	if len(f.generateCalls()) != before {
		t.Fatal("processing job was run twice")
	}
	processSuggestionJob(123456) // unknown ID: must not panic
}

func TestCfgBackfillSuggestionsCounts(t *testing.T) {
	cfgStartOllama(t)
	api := newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	model := "vision-m"

	alice, _ := loadUser("alice")
	rec := cfgMkRecord(t, "r", &alice.ID)
	needs := cfgImageArtifact(t, &rec.ID, &alice.ID, 2, 2)
	needsAnon := cfgImageArtifact(t, &rec.ID, nil, 2, 2)
	cached := cfgImageArtifact(t, &rec.ID, nil, 2, 2)
	stalePrompt := cfgImageArtifact(t, &rec.ID, nil, 2, 2)
	cfgImageArtifact(t, nil, nil, 2, 2) // no record: skipped
	preview := cfgImageArtifact(t, &rec.ID, nil, 2, 2)
	withPreview := cfgImageArtifact(t, &rec.ID, nil, 2, 2)
	db.Model(&withPreview).Update("small_preview_id", preview.ID) // previews are not user content

	saveSuggestion(cached.ID, model, suggestionPromptHash(ollamaSuggestPrompt), ItemSuggestions{Name: "x"})
	saveSuggestion(stalePrompt.ID, model, InputHash("old prompt"), ItemSuggestions{Name: "x"})

	// candidates: needs, needsAnon, stalePrompt, withPreview  (cached, previews and recordless excluded)
	want := int64(4)
	if n, err := SuggestionBackfillCount(model); err != nil || n != want {
		t.Fatalf("count = %d %v, want %d", n, err, want)
	}
	if p := cfgPreview(t, api); p.Suggestions != want {
		t.Fatalf("preview.suggestions = %d, want %d", p.Suggestions, want)
	}
	if n, _ := SuggestionBackfillCount("another-model"); n != 5 {
		t.Fatalf("a model with no cache counts every candidate, got %d", n)
	}

	if err := backfillArtifactSuggestions(); err != nil {
		t.Fatal(err)
	}
	var jobs []SuggestionJob
	db.Find(&jobs)
	got := map[uint]SuggestionJob{}
	for _, j := range jobs {
		got[j.ArtifactID] = j
	}
	if len(got) != int(want) {
		t.Fatalf("jobs for %d artifacts, want %d: %v", len(got), want, got)
	}
	if j := got[needs.ID]; j.Username != "alice" || j.OwnerID == nil || *j.OwnerID != alice.ID || j.Source != "backfill" || j.OllamaModel != model {
		t.Fatalf("owner job: %+v", j)
	}
	if j := got[needsAnon.ID]; j.Username != "" || j.OwnerID != nil {
		t.Fatalf("anon job: %+v", j)
	}

	// no configured model: skip quietly
	saveGlobalConfig(GlobalConfig{})
	ollamaVisionModel = ""
	db.Exec("DELETE FROM suggestion_jobs")
	if err := backfillArtifactSuggestions(); err != nil {
		t.Fatal(err)
	}
	var n int64
	db.Model(&SuggestionJob{}).Count(&n)
	if n != 0 {
		t.Fatalf("enqueued %d jobs without a vision model", n)
	}
}

func TestCfgSuggestionHandlerStates(t *testing.T) {
	cfgStartOllama(t)
	api := newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	fakeInfinity(t, func(string) []float64 { return []float64{1, 2} })
	SetInfinityConfig("", "txt-model", "img-model", "", "")

	rec := cfgMkRecord(t, "r", nil)
	art := cfgImageArtifact(t, &rec.ID, nil, 4, 4)
	path := "/api/artifact/" + strconv.Itoa(int(art.ID)) + "/suggestion"
	state := func() ArtifactSuggestionBody {
		resp := api.Get(path)
		if resp.Code != 200 {
			t.Fatalf("%d %s", resp.Code, resp.Body.String())
		}
		var b ArtifactSuggestionBody
		json.Unmarshal(resp.Body.Bytes(), &b)
		return b
	}
	jobCount := func() (n int64) { db.Model(&SuggestionJob{}).Count(&n); return }

	if b := state(); b.Status != "pending" || jobCount() != 1 {
		t.Fatalf("uncached: %+v jobs=%d", b, jobCount())
	}
	if b := state(); b.Status != "pending" || jobCount() != 1 {
		t.Fatalf("repeat poll must not stack jobs: %+v jobs=%d", b, jobCount())
	}

	// a suggestion generated under a different prompt is stale
	saveSuggestion(art.ID, "vision-m", InputHash("old"), ItemSuggestions{Name: "old"})
	db.Exec("DELETE FROM suggestion_jobs")
	if b := state(); b.Status != "stale" || jobCount() != 1 {
		t.Fatalf("stale prompt: %+v jobs=%d", b, jobCount())
	}

	// full pipeline output must read back as ready
	db.Exec("DELETE FROM suggestion_jobs")
	j := cfgRunJob(t, art.ID, nil, "", "vision-m")
	if j.Status != JobStatusDone {
		t.Fatalf("%+v", j)
	}
	b := state()
	if b.Status != "ready" {
		t.Fatalf("fresh suggestion reported %q", b.Status)
	}
	if b.Name != "Red Mug" || b.OllamaModel != "vision-m" || b.Quantity == nil || *b.Quantity != 2 {
		t.Fatalf("%+v", b)
	}
}

func TestSuggestionStatusAfterJobs(t *testing.T) {
	const model = "vision-m"
	fresh := suggestionPromptHash(ollamaSuggestPrompt)
	failed := func(retries int, age time.Duration) *SuggestionJob {
		return &SuggestionJob{Status: JobStatusFailed, RetryCount: retries, ErrorMsg: "boom",
			Model: Model{UpdatedAt: time.Now().Add(-age)}}
	}
	mug := ItemSuggestions{Name: "Mug"}
	for _, c := range []struct {
		what              string
		job               *SuggestionJob
		promptHash        string // of the stored suggestion; "" for none
		stored            ItemSuggestions
		pdf               bool
		status, err, name string
		pending           int64 // jobs waiting afterwards
	}{
		{what: "retries left", job: failed(4, 0), status: "pending"},
		{what: "retries used up", job: failed(5, 0), status: "failed", err: "boom"},
		{what: "just within the rest", job: failed(5, 9*time.Minute), status: "failed", err: "boom"},
		{what: "after the rest", job: failed(5, 11*time.Minute), status: "pending", pending: 1},
		{what: "an older one is there", job: failed(5, 0), promptHash: "old", stored: mug, status: "failed", err: "boom", name: "Mug"},
		{what: "an older one is there, retries left", job: failed(1, 0), promptHash: "old", stored: mug, status: "stale"},
		{what: "only indexing failed", job: failed(5, 0), promptHash: fresh, stored: mug, status: "ready", name: "Mug"},
		{what: "nothing to say", job: &SuggestionJob{Status: JobStatusDone}, promptHash: fresh, status: "ready"},
		{what: "not a photo", pdf: true, status: "none"},
	} {
		t.Run(c.what, func(t *testing.T) {
			cfgStartOllama(t)
			api := newTestAPI(t)
			cfgDrainSuggestionQueue(t)
			SetInfinityConfig("", "txt", "img", "", "")
			rec := cfgMkRecord(t, "r", nil)
			art := cfgImageArtifact(t, &rec.ID, nil, 4, 4)
			if c.pdf {
				db.Model(&art).Updates(map[string]any{"content_type": "application/pdf", "original_filename": "a.pdf"})
			}
			if c.promptHash != "" {
				saveSuggestion(art.ID, model, c.promptHash, c.stored)
			}
			if c.job != nil {
				c.job.ArtifactID, c.job.OllamaModel = art.ID, model
				if err := db.Create(c.job).Error; err != nil {
					t.Fatal(err)
				}
			}
			path := "/api/artifact/" + strconv.Itoa(int(art.ID)) + "/suggestion"
			pending := func() (n int64) {
				db.Model(&SuggestionJob{}).Where("status = ?", JobStatusPending).Count(&n)
				return
			}
			// Asking twice, as clients do on every progress message, changes nothing.
			for range 2 {
				var b ArtifactSuggestionBody
				resp := api.Get(path)
				json.Unmarshal(resp.Body.Bytes(), &b)
				if b.Status != c.status || b.Error != c.err || b.Name != c.name || pending() != c.pending {
					t.Fatalf("%d %+v, %d pending", resp.Code, b, pending())
				}
			}

			resp := api.Post(path)
			if c.pdf {
				if resp.Code != 422 || pending() != 0 {
					t.Fatalf("retry: %d, %d pending", resp.Code, pending())
				}
				return
			}
			if resp.Code != 202 || pending() != 1 {
				t.Fatalf("retry: %d, %d pending", resp.Code, pending())
			}
			var left int64
			db.Model(&SuggestionJob{}).Where("status = ?", JobStatusFailed).Count(&left)
			if left != 0 {
				t.Fatalf("%d failed jobs left", left)
			}
		})
	}

	api := newTestAPI(t)
	for _, resp := range []*httptest.ResponseRecorder{
		api.Get("/api/artifact/9999/suggestion"), api.Post("/api/artifact/9999/suggestion"),
	} {
		if resp.Code != 404 {
			t.Fatalf("unknown artifact: %d", resp.Code)
		}
	}
}

func TestCfgSuggestionJobEndpointsScopedByOwner(t *testing.T) {
	env := cfgNewAuthAPI(t)
	cfgDrainSuggestionQueue(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))
	env.api.Get("/api/me", alice) // alice becomes admin
	env.api.Get("/api/me", bob)
	au, _ := loadUser("alice")
	bu, _ := loadUser("bob")

	mk := func(artifact uint, owner uint, status string) SuggestionJob {
		o := owner
		j := SuggestionJob{ArtifactID: artifact, OllamaModel: "m", OwnerID: &o, Status: status}
		db.Create(&j)
		return j
	}
	aliceJob := mk(1, au.ID, JobStatusPending)
	bobJob := mk(2, bu.ID, JobStatusPending)
	bobFailed := mk(3, bu.ID, JobStatusFailed)

	list := func(h, q string) SuggestionJobsPage {
		resp := env.api.Get("/api/suggestions/jobs"+q, h)
		if resp.Code != 200 {
			t.Fatalf("%d %s", resp.Code, resp.Body.String())
		}
		var p SuggestionJobsPage
		json.Unmarshal(resp.Body.Bytes(), &p)
		return p
	}
	if p := list(bob, ""); p.Total != 2 {
		t.Fatalf("bob sees %+v", p)
	}
	if p := list(bob, "?all=true"); p.Total != 2 {
		t.Fatalf("non-admin all=true must not widen scope: %+v", p)
	}
	if p := list(alice, ""); p.Total != 1 || p.Jobs[0].ID != aliceJob.ID {
		t.Fatalf("alice own: %+v", p)
	}
	if p := list(alice, "?all=true"); p.Total != 3 {
		t.Fatalf("admin all: %+v", p)
	}
	if p := list(bob, "?status=failed"); p.Total != 1 || p.Jobs[0].ID != bobFailed.ID {
		t.Fatalf("status filter: %+v", p)
	}

	id := func(j SuggestionJob) string { return strconv.Itoa(int(j.ID)) }
	if resp := env.api.Delete("/api/suggestions/jobs/"+id(aliceJob), bob); resp.Code != http.StatusNotFound {
		t.Fatalf("bob deleting alice's job: %d", resp.Code)
	}
	if resp := env.api.Delete("/api/suggestions/jobs/"+id(bobFailed), bob); resp.Code != http.StatusNotFound {
		t.Fatalf("only pending jobs are deletable: %d", resp.Code)
	}
	if resp := env.api.Delete("/api/suggestions/jobs/"+id(bobJob), bob); resp.Code != http.StatusNoContent {
		t.Fatalf("bob deleting own: %d", resp.Code)
	}
	bobJob2 := mk(4, bu.ID, JobStatusPending)
	if resp := env.api.Delete("/api/suggestions/jobs/"+id(bobJob2), alice); resp.Code != http.StatusNoContent {
		t.Fatalf("admin deleting any: %d", resp.Code)
	}

	mk(5, bu.ID, JobStatusPending)
	if resp := env.api.Delete("/api/suggestions/jobs?all=true", bob); resp.Code != http.StatusNoContent {
		t.Fatal(resp.Code)
	}
	var left []SuggestionJob
	db.Find(&left)
	for _, j := range left {
		if j.ID != aliceJob.ID && j.ID != bobFailed.ID {
			t.Fatalf("bob's pending job survived bulk delete: %+v", j)
		}
	}
	if len(left) != 2 {
		t.Fatalf("bulk delete by non-admin touched others' jobs: %+v", left)
	}
	if resp := env.api.Delete("/api/suggestions/jobs?all=true", alice); resp.Code != http.StatusNoContent {
		t.Fatal(resp.Code)
	}
	db.Model(&SuggestionJob{}).Where("status = ?", JobStatusPending).Count(new(int64))
	var pending int64
	db.Model(&SuggestionJob{}).Where("status = ?", JobStatusPending).Count(&pending)
	if pending != 0 {
		t.Fatalf("admin all=true left %d pending", pending)
	}
}

func TestCfgResetStuckSuggestionJobs(t *testing.T) {
	env := cfgNewAuthAPI(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))
	env.api.Get("/api/me", alice)
	env.api.Get("/api/me", bob)

	stuck := SuggestionJob{ArtifactID: 1, OllamaModel: "m", Status: JobStatusProcessing}
	active := SuggestionJob{ArtifactID: 2, OllamaModel: "m", Status: JobStatusProcessing}
	db.Create(&stuck)
	db.Create(&active)
	activeSuggestionJobs.Store(active.ID, struct{}{})
	t.Cleanup(func() { activeSuggestionJobs.Delete(active.ID) })

	if resp := env.api.Post("/api/suggestions/jobs/reset", bob); resp.Code != http.StatusForbidden {
		t.Fatalf("non-admin: %d", resp.Code)
	}
	if resp := env.api.Post("/api/suggestions/jobs/reset", alice); resp.Code != http.StatusNoContent {
		t.Fatalf("admin: %d", resp.Code)
	}
	db.First(&stuck, stuck.ID)
	db.First(&active, active.ID)
	if stuck.Status != JobStatusPending || active.Status != JobStatusProcessing {
		t.Fatalf("stuck=%s active=%s", stuck.Status, active.Status)
	}
}

func TestCfgRecordSuggestionUsesAllPhotos(t *testing.T) {
	f := cfgStartOllama(t)
	api := newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	fakeInfinity(t, func(string) []float64 { return []float64{1, 2} })
	SetInfinityConfig("", "txt", "img", "", "")
	model := "vision-m"

	rec := cfgMkRecord(t, "r", nil)
	var arts []Artifact
	for range maxSuggestionPhotos + 1 {
		arts = append(arts, cfgImageArtifact(t, &rec.ID, nil, 4, 4))
	}
	suggestionOf := func(a Artifact) ArtifactSuggestionBody {
		resp := api.Get("/api/artifact/" + strconv.Itoa(int(a.ID)) + "/suggestion")
		var b ArtifactSuggestionBody
		json.Unmarshal(resp.Body.Bytes(), &b)
		return b
	}
	pendingJobs := func() (ids []uint) {
		db.Model(&SuggestionJob{}).Where("status = ?", JobStatusPending).Pluck("artifact_id", &ids)
		return
	}

	// Any photo's job describes the record from its first photos, for every photo.
	if j := cfgRunJob(t, arts[2].ID, nil, "", model); j.Status != JobStatusDone {
		t.Fatalf("%+v", j)
	}
	calls := f.generateCalls()
	if len(calls) != 1 || len(calls[0].Images) != maxSuggestionPhotos {
		t.Fatalf("want 1 call with %d images, got %d calls", maxSuggestionPhotos, len(calls))
	}
	if want := fmt.Sprintf(multiPhotoPromptSuffix, maxSuggestionPhotos); !strings.HasSuffix(calls[0].Prompt, want) {
		t.Fatalf("multi-photo prompt = %q", calls[0].Prompt)
	}
	for _, a := range arts {
		if b := suggestionOf(a); b.Status != "ready" || b.Name != "Red Mug" {
			t.Fatalf("artifact %d: %+v", a.ID, b)
		}
	}
	if j := cfgRunJob(t, arts[len(arts)-1].ID, nil, "", model); j.Status != JobStatusDone || len(f.generateCalls()) != 1 {
		t.Fatalf("sibling job must reuse the record's suggestion: calls=%d", len(f.generateCalls()))
	}
	if n, _ := SuggestionBackfillCount(model); n != 0 {
		t.Fatalf("backfill count %d with fresh suggestions", n)
	}

	// Removing a photo queues a refresh and makes the old suggestion stale.
	db.Exec("DELETE FROM suggestion_jobs")
	if err := DeleteArtifactFromDB(context.WithValue(dbCtx, usernameContextKey, ""), arts[0].ID); err != nil {
		t.Fatal(err)
	}
	if got := pendingJobs(); len(got) != 1 || got[0] != arts[1].ID {
		t.Fatalf("pending jobs after delete: %v, want [%d]", got, arts[1].ID)
	}
	if n, _ := SuggestionBackfillCount(model); n != 1 {
		t.Fatalf("backfill count %d, want the 1 record with changed photos", n)
	}
	if b := suggestionOf(arts[3]); b.Status != "stale" {
		t.Fatalf("after delete: %+v", b)
	}
	if j := cfgRunJob(t, arts[1].ID, nil, "", model); j.Status != JobStatusDone || len(f.generateCalls()) != 2 {
		t.Fatalf("refresh: %+v calls=%d", j, len(f.generateCalls()))
	}

	// Attaching photos through PATCH queues a refresh.
	db.Exec("DELETE FROM suggestion_jobs")
	other := cfgMkRecord(t, "o", nil)
	p1, p2 := cfgImageArtifact(t, nil, nil, 4, 4), cfgImageArtifact(t, nil, nil, 4, 4)
	if resp := api.Patch("/api/record/"+strconv.Itoa(int(other.ID)), map[string]any{"Artifacts": []uint{p1.ID, p2.ID}}); resp.Code != 200 {
		t.Fatalf("%d %s", resp.Code, resp.Body.String())
	}
	if got := pendingJobs(); len(got) != 1 || got[0] != p1.ID {
		t.Fatalf("pending jobs after attach: %v, want [%d]", got, p1.ID)
	}
	if j := cfgRunJob(t, p2.ID, nil, "", model); j.Status != JobStatusDone || len(f.generateCalls()[2].Images) != 2 {
		t.Fatalf("attached photos not sent together: %+v", j)
	}

	// Photos past the context are dropped until the request fits, and the fit is remembered.
	photosThatFit.Clear()
	t.Cleanup(photosThatFit.Clear)
	f.mu.Lock()
	f.maxImages, f.requests = 2, nil
	f.mu.Unlock()
	for _, name := range []string{"first", "second"} {
		big := cfgMkRecord(t, name, nil)
		var first Artifact
		for i := range 4 {
			a := cfgImageArtifact(t, &big.ID, nil, 4, 4)
			if i == 0 {
				first = a
			}
		}
		before := len(f.generateCalls())
		if j := cfgRunJob(t, first.ID, nil, "", model); j.Status != JobStatusDone {
			t.Fatalf("%s 4-photo record: %+v", name, j)
		}
		var sent []int
		for _, c := range f.generateCalls()[before:] {
			sent = append(sent, len(c.Images))
		}
		want := []int{4, 3, 2}
		if name == "second" {
			want = []int{2}
		}
		if !slices.Equal(sent, want) {
			t.Fatalf("%s 4-photo record: images per request %v, want %v", name, sent, want)
		}
		if last := f.generateCalls()[len(f.generateCalls())-1]; !strings.HasSuffix(last.Prompt, fmt.Sprintf(multiPhotoPromptSuffix, 2)) {
			t.Fatalf("prompt must count the photos actually sent: %q", last.Prompt)
		}
	}
}
