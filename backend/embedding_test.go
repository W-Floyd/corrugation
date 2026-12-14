package backend

import (
	"cmp"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"image/color"
	"math"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/humatest"
)

// srchFailingInfinity points infinityAddress at a server that always answers
// 500 (or whatever handler is given) and returns a call counter.
func srchFailingInfinity(t *testing.T, h http.HandlerFunc) *atomic.Int64 {
	t.Helper()
	var calls atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if h != nil {
			h(w, r)
			return
		}
		http.Error(w, "model exploded", http.StatusInternalServerError)
	}))
	prev := infinityAddress
	infinityAddress = srv.URL
	t.Cleanup(func() { infinityAddress = prev; srv.Close() })
	return &calls
}

// srchCountingInfinity wraps srchVec and counts embed calls.
func srchCountingInfinity(t *testing.T) *atomic.Int64 {
	t.Helper()
	var n atomic.Int64
	fakeInfinity(t, func(in string) []float64 { n.Add(1); return srchVec(in) })
	return &n
}

// srchAuthedAPI is newTestAPI with requests attributed to username.
func srchAuthedAPI(t *testing.T, username string) humatest.TestAPI {
	t.Helper()
	resetDB(t)
	_, api := humatest.New(t)
	api.UseMiddleware(func(ctx huma.Context, next func(huma.Context)) {
		next(huma.WithValue(ctx, usernameContextKey, username))
	})
	RegisterHandlers(api)
	return api
}

func srchUser(t *testing.T, name string, admin bool) User {
	t.Helper()
	u := User{Username: name, IsAdmin: admin}
	if err := db.Create(&u).Error; err != nil {
		t.Fatal(err)
	}
	return u
}

func srchInsertEmbedding(t *testing.T, recordID, artifactID *uint, model string, vec []float64) {
	t.Helper()
	e := Embeddings(vec)
	hash, data, _ := e.MarshalEmbeddings(fmt.Sprintf("%v-%v-%s-%v", recordID, artifactID, model, vec))
	if err := db.Create(&Embedding{RecordID: recordID, ArtifactID: artifactID, EmbedModel: model, Dimensions: uint(len(vec)), Data: data, Hash: hash}).Error; err != nil {
		t.Fatal(err)
	}
}

func srchJob(t *testing.T, j EmbeddingJob) EmbeddingJob {
	t.Helper()
	if j.JobType == "" {
		j.JobType = JobTypeRecord
	}
	if j.EmbedModel == "" {
		j.EmbedModel = infinityTextModel
	}
	if j.Status == "" {
		j.Status = JobStatusPending
	}
	if err := db.Create(&j).Error; err != nil {
		t.Fatal(err)
	}
	return j
}

func srchReloadJob(t *testing.T, id uint) EmbeddingJob {
	t.Helper()
	var j EmbeddingJob
	if err := db.First(&j, id).Error; err != nil {
		t.Fatal(err)
	}
	return j
}

func TestSrchAverageEmbeddings(t *testing.T) {
	tests := []struct {
		name    string
		in      []Embeddings
		want    Embeddings
		wantErr bool
	}{
		{"empty", nil, nil, true},
		{"dimension mismatch", []Embeddings{{1, 2}, {1}}, nil, true},
		{"single is identity", []Embeddings{{1, 2, 3}}, Embeddings{1, 2, 3}, false},
		{"mean", []Embeddings{{1, 2}, {3, 6}}, Embeddings{2, 4}, false},
		{"opposites cancel", []Embeddings{{1, -1}, {-1, 1}}, Embeddings{0, 0}, false},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := AverageEmbeddings(tc.in)
			if (err != nil) != tc.wantErr {
				t.Fatalf("err = %v, wantErr %v", err, tc.wantErr)
			}
			if !tc.wantErr && !slices.Equal(got, tc.want) {
				t.Fatalf("got %v, want %v", got, tc.want)
			}
		})
	}
}

func TestSrchInputHash(t *testing.T) {
	h := InputHash("hello")
	sum := sha256.Sum256([]byte("hello"))
	if h != string(sum[:]) {
		t.Fatal("InputHash is not the raw SHA-256 of the input")
	}
	if len(h) != 32 || InputHash("hello") != h || InputHash("hellp") == h {
		t.Fatal("InputHash must be deterministic, 32 bytes, and input-sensitive")
	}
}

func TestSrchMarshalRoundTrip(t *testing.T) {
	tests := []struct {
		name string
		vec  Embeddings
	}{
		{"empty", Embeddings{}},
		{"single", Embeddings{0.5}},
		{"mixed signs and extremes", Embeddings{-1.5, 0, math.MaxFloat64, math.SmallestNonzeroFloat64, math.Inf(1), math.Inf(-1)}},
		{"long", func() Embeddings {
			v := make(Embeddings, 1024)
			for i := range v {
				v[i] = float64(i) / 7
			}
			return v
		}()},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			hash, data, err := tc.vec.MarshalEmbeddings("in-" + tc.name)
			if err != nil {
				t.Fatal(err)
			}
			if len(data) != 8*len(tc.vec) {
				t.Fatalf("data length %d, want %d", len(data), 8*len(tc.vec))
			}
			if hash != InputHash("in-"+tc.name) {
				t.Fatal("hash is not InputHash(input)")
			}
			got, err := UnmarshalEmbeddings(data)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(got, tc.vec) {
				t.Fatalf("round trip mismatch")
			}
		})
	}
}

func TestSrchUnmarshalLegacyAndInvalid(t *testing.T) {
	tests := []struct {
		name    string
		data    string
		want    Embeddings
		wantErr bool
	}{
		{"legacy JSON", "[0.5,0.25]", Embeddings{0.5, 0.25}, false}, // 10 bytes, not a multiple of 8
		{"garbage", "not-json!", nil, true},                         // 9 bytes
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := UnmarshalEmbeddings([]byte(tc.data))
			if (err != nil) != tc.wantErr || !slices.Equal(got, tc.want) {
				t.Fatalf("got %v, %v", got, err)
			}
		})
	}
}

func TestSrchGenerateEmbeddingsRequest(t *testing.T) {
	type req struct {
		Model      string   `json:"model"`
		Input      []string `json:"input"`
		Modality   string   `json:"modality"`
		Dimensions uint     `json:"dimensions"`
	}
	tests := []struct {
		name         string
		call         func() error
		wantModel    func(text, image string) string
		wantInput    string
		wantModality string
	}{
		{"text query gets query prefix", func() error { _, err := GenerateTextQueryEmbeddingsCtx(t.Context(), "hi"); return err },
			func(text, _ string) string { return text }, "Q:hi", "text"},
		{"text document gets document prefix", func() error { _, _, err := GenerateTextDocumentEmbeddingsCtx(t.Context(), "hi"); return err },
			func(text, _ string) string { return text }, "D:hi", "text"},
		{"image query uses image model with text modality", func() error { _, err := GenerateImageQueryEmbeddingsCtx(t.Context(), "hi"); return err },
			func(_, image string) string { return image }, "Q:hi", "text"},
	}
	for _, withDims := range []bool{false, true} {
		for _, tc := range tests {
			t.Run(fmt.Sprintf("%s/dims=%v", tc.name, withDims), func(t *testing.T) {
				resetDB(t)
				cfg := GlobalConfig{InfinityTextModel: "cfg/text", InfinityImageModel: "cfg/image", InfinityTextQueryPrefix: "Q:", InfinityTextDocumentPrefix: "D:"}
				if withDims {
					cfg.MaximumEmbeddingDimensions = srchPtr(uint(8))
				}
				if err := saveGlobalConfig(cfg); err != nil {
					t.Fatal(err)
				}
				var got req
				srchFailingInfinity(t, func(w http.ResponseWriter, r *http.Request) {
					json.NewDecoder(r.Body).Decode(&got)
					w.Write([]byte(`{"data":[{"embedding":[1,0],"index":0}]}`))
				})
				if err := tc.call(); err != nil {
					t.Fatal(err)
				}
				if got.Model != tc.wantModel("cfg/text", "cfg/image") || !slices.Equal(got.Input, []string{tc.wantInput}) || got.Modality != tc.wantModality {
					t.Fatalf("request %+v", got)
				}
				if (got.Dimensions == 8) != withDims || (!withDims && got.Dimensions != 0) {
					t.Fatalf("dimensions = %d, withDims %v", got.Dimensions, withDims)
				}
			})
		}
	}
}

func TestSrchGenerateEmbeddingsErrors(t *testing.T) {
	tests := []struct {
		name    string
		handler http.HandlerFunc
		wantSub string
	}{
		{"http 500 carries status and body", nil, "model exploded"},
		{"malformed JSON", func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte("{")) }, ""},
		{"empty data array", func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte(`{"data":[]}`)) }, "no embeddings"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srchFailingInfinity(t, tc.handler)
			req := infinityEmbeddingsRequest{Model: "m", Input: []string{"x"}}
			_, err := req.GenerateEmbeddings()
			if err == nil {
				t.Fatal("expected an error")
			}
			if !strings.Contains(err.Error(), tc.wantSub) {
				t.Fatalf("error %q lacks %q", err, tc.wantSub)
			}
		})
	}
}

func TestSrchSaveEmbedding(t *testing.T) {
	resetDB(t)
	rec, art := uint(1), uint(2)

	if err := saveEmbedding(nil, nil, Embeddings{1}, "m", "in"); err == nil {
		t.Fatal("expected error when both IDs are nil")
	}

	count := func() (n int64) { db.Model(&Embedding{}).Count(&n); return }
	steps := []struct {
		name      string
		rec, art  *uint
		vec       Embeddings
		model     string
		wantTotal int64
	}{
		{"new record embedding", &rec, nil, Embeddings{1, 0}, "m", 1},
		{"same key upserts", &rec, nil, Embeddings{0, 1}, "m", 1},
		{"other dimensions is a separate row", &rec, nil, Embeddings{0, 1, 0}, "m", 2},
		{"other model is a separate row", &rec, nil, Embeddings{0, 1}, "m2", 3},
		{"artifact is independent of record", nil, &art, Embeddings{0, 1}, "m", 4},
		{"artifact upserts", nil, &art, Embeddings{1, 1}, "m", 4},
	}
	for _, s := range steps {
		if err := saveEmbedding(s.rec, s.art, s.vec, s.model, "in:"+s.name); err != nil {
			t.Fatalf("%s: %v", s.name, err)
		}
		if got := count(); got != s.wantTotal {
			t.Fatalf("%s: %d rows, want %d", s.name, got, s.wantTotal)
		}
	}

	var e Embedding
	db.Where("record_id = ? AND embed_model = ? AND dimensions = ?", rec, "m", 2).First(&e)
	got, _ := UnmarshalEmbeddings(e.Data)
	if !slices.Equal(got, Embeddings{0, 1}) || e.Hash != InputHash("in:same key upserts") {
		t.Fatalf("upsert kept stale data/hash: %v", got)
	}
}

// The cache must not hand one model's (or dims') vector to another for the same input text.
func TestSrchVectorsByRowID(t *testing.T) {
	resetDB(t)
	rec := uint(1)
	saves := []struct {
		model string
		vec   Embeddings
	}{
		{"m", Embeddings{1, 0}},
		{"m2", Embeddings{0, 1}},
		{"m", Embeddings{0, 0, 1}},
	}
	for _, s := range saves {
		if err := saveEmbedding(&rec, nil, s.vec, s.model, "same text"); err != nil {
			t.Fatal(err)
		}
	}
	var rows []Embedding
	if err := db.Select(embeddingMetaColumns).Order("id").Find(&rows).Error; err != nil {
		t.Fatal(err)
	}
	for _, pass := range []string{"cold cache", "warm cache"} {
		vecs, err := vectorsByRowID(rows)
		if err != nil {
			t.Fatal(err)
		}
		for i, s := range saves {
			if got := vecs[rows[i].ID]; !slices.Equal(got, s.vec) {
				t.Fatalf("%s: %s/%d dims got %v, want %v", pass, s.model, len(s.vec), got, s.vec)
			}
		}
	}
}

func TestSrchEnqueueEmbeddingJob(t *testing.T) {
	d256, d8 := uint(256), uint(8)
	tests := []struct {
		name      string
		pre       []EmbeddingJob
		typ       string
		target    uint
		model     string
		dims      *uint
		wantTotal int
		wantNew   bool
		source    string // default "store"
	}{
		{"first job", nil, JobTypeRecord, 1, "m", nil, 1, true, ""},
		{"duplicate pending", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m"}}, JobTypeRecord, 1, "m", nil, 1, false, ""},
		{"duplicate processing", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Status: JobStatusProcessing}}, JobTypeRecord, 1, "m", nil, 1, false, ""},
		{"previous job done", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Status: JobStatusDone}}, JobTypeRecord, 1, "m", nil, 2, true, ""},
		{"other target", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m"}}, JobTypeRecord, 2, "m", nil, 2, true, ""},
		{"other type", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m"}}, JobTypeArtifact, 1, "m", nil, 2, true, ""},
		{"other model", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m"}}, JobTypeRecord, 1, "m2", nil, 2, true, ""},
		{"dims vs unset", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m"}}, JobTypeRecord, 1, "m", &d256, 2, true, ""},
		{"unset vs dims", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Dimensions: &d256}}, JobTypeRecord, 1, "m", nil, 2, true, ""},
		{"same dims", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Dimensions: &d256}}, JobTypeRecord, 1, "m", &d256, 1, false, ""},
		{"different dims", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Dimensions: &d256}}, JobTypeRecord, 1, "m", &d8, 2, true, ""},
		{"search after failure", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Status: JobStatusFailed, RetryCount: maxEmbeddingRetries}}, JobTypeRecord, 1, "m", nil, 1, false, "search"},
		{"edit after failure", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Status: JobStatusFailed, RetryCount: maxEmbeddingRetries}}, JobTypeRecord, 1, "m", nil, 2, true, "store"},
		{"search after other model failed", []EmbeddingJob{{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Status: JobStatusFailed}}, JobTypeRecord, 1, "m2", nil, 2, true, "search"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srchSetup(t)
			for _, j := range tc.pre {
				srchJob(t, j)
			}
			source := cmp.Or(tc.source, "store")
			pending := EnqueueEmbeddingJob(tc.typ, tc.target, nil, "alice", tc.model, source, tc.dims)

			var jobs []EmbeddingJob
			db.Order("id").Find(&jobs)
			if len(jobs) != tc.wantTotal {
				t.Fatalf("%d jobs, want %d", len(jobs), tc.wantTotal)
			}
			// a matching non-failed job means one is pending even when none was created
			wantPending := tc.wantNew || slices.ContainsFunc(tc.pre, func(j EmbeddingJob) bool { return j.Status != JobStatusFailed })
			if pending != wantPending {
				t.Fatalf("pending = %v, want %v", pending, wantPending)
			}
			queued := len(embeddingJobQueue)
			if tc.wantNew {
				last := jobs[len(jobs)-1]
				if last.Status != JobStatusPending || last.Username != "alice" || last.Source != source || last.RetryCount != 0 ||
					last.JobType != tc.typ || last.TargetID != tc.target || last.EmbedModel != tc.model {
					t.Fatalf("new job %+v", last)
				}
				if (last.Dimensions == nil) != (tc.dims == nil) || (tc.dims != nil && *last.Dimensions != *tc.dims) {
					t.Fatalf("dimensions %v, want %v", last.Dimensions, tc.dims)
				}
				if queued != 1 || <-embeddingJobQueue != last.ID {
					t.Fatalf("job %d not placed on queue (len %d)", last.ID, queued)
				}
			} else if queued != 0 {
				t.Fatalf("duplicate must not be queued, queue len %d", queued)
			}
		})
	}
}

func TestSrchEnqueueWhenQueueFull(t *testing.T) {
	srchSetup(t)
	for len(embeddingJobQueue) < cap(embeddingJobQueue) {
		embeddingJobQueue <- 0
	}
	EnqueueEmbeddingJob(JobTypeRecord, 1, nil, "", "m", "store", nil) // would block if it didn't fall through
	var n int64
	db.Model(&EmbeddingJob{}).Where("status = ?", JobStatusPending).Count(&n)
	if n != 1 {
		t.Fatalf("job not persisted for DB recovery when queue is full (%d)", n)
	}
}

func TestSrchProcessEmbeddingJob(t *testing.T) {
	tests := []struct {
		name      string
		infinity  string // "ok" or "fail"
		setup     func(t *testing.T) EmbeddingJob
		wantState string
		wantEmb   int64
		wantErr   string
		wantCalls int64
	}{
		{"record embeds", "ok", func(t *testing.T) EmbeddingJob {
			id := srchRecord(t, "Apple", nil)
			return srchJob(t, EmbeddingJob{TargetID: id})
		}, JobStatusDone, 1, "", 1},
		{"artifact embeds", "ok", func(t *testing.T) EmbeddingJob {
			id := srchArtifact(t, srchRecord(t, "x", nil), color.RGBA{255, 0, 0, 255})
			return srchJob(t, EmbeddingJob{JobType: JobTypeArtifact, TargetID: id, EmbedModel: infinityImageModel})
		}, JobStatusDone, 1, "", 1},
		{"existing embedding short-circuits Infinity", "ok", func(t *testing.T) EmbeddingJob {
			id := srchRecord(t, "Apple", nil)
			srchInsertEmbedding(t, &id, nil, infinityTextModel, []float64{1, 0})
			return srchJob(t, EmbeddingJob{TargetID: id})
		}, JobStatusDone, 1, "", 0},
		{"existing embedding for other dimensions does not short-circuit", "ok", func(t *testing.T) EmbeddingJob {
			id := srchRecord(t, "Apple", nil)
			srchInsertEmbedding(t, &id, nil, infinityTextModel, []float64{1, 0})
			return srchJob(t, EmbeddingJob{TargetID: id, Dimensions: srchPtr(uint(4))})
		}, JobStatusDone, 2, "", 1},
		{"empty-text record completes without embedding", "ok", func(t *testing.T) EmbeddingJob {
			return srchJob(t, EmbeddingJob{TargetID: srchRecord(t, "", nil)})
		}, JobStatusDone, 0, "", 0},
		{"non-image artifact is skipped", "ok", func(t *testing.T) EmbeddingJob {
			data := []byte("hello")
			a := Artifact{Data: &data, ContentType: srchPtr("text/plain"), OriginalFilename: srchPtr("a.txt")}
			db.Create(&a)
			return srchJob(t, EmbeddingJob{JobType: JobTypeArtifact, TargetID: a.ID, EmbedModel: infinityImageModel})
		}, JobStatusDone, 0, "", 0},
		{"Infinity error fails the job", "fail", func(t *testing.T) EmbeddingJob {
			return srchJob(t, EmbeddingJob{TargetID: srchRecord(t, "Apple", nil)})
		}, JobStatusFailed, 0, "model exploded", 1},
		{"missing record fails the job", "ok", func(t *testing.T) EmbeddingJob {
			return srchJob(t, EmbeddingJob{TargetID: 9999})
		}, JobStatusFailed, 0, "record not found", 0},
		{"missing artifact fails the job", "ok", func(t *testing.T) EmbeddingJob {
			return srchJob(t, EmbeddingJob{JobType: JobTypeArtifact, TargetID: 9999, EmbedModel: infinityImageModel})
		}, JobStatusFailed, 0, "artifact not found", 0},
		{"already claimed job is left alone", "ok", func(t *testing.T) EmbeddingJob {
			return srchJob(t, EmbeddingJob{TargetID: srchRecord(t, "Apple", nil), Status: JobStatusProcessing})
		}, JobStatusProcessing, 0, "", 0},
		{"finished job is not reprocessed", "ok", func(t *testing.T) EmbeddingJob {
			return srchJob(t, EmbeddingJob{TargetID: srchRecord(t, "Apple", nil), Status: JobStatusDone})
		}, JobStatusDone, 0, "", 0},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srchSetup(t)
			calls := srchCountingInfinity(t)
			if tc.infinity == "fail" {
				calls = srchFailingInfinity(t, nil)
			}
			job := tc.setup(t)
			processEmbeddingJob(job.ID)

			got := srchReloadJob(t, job.ID)
			if got.Status != tc.wantState {
				t.Fatalf("status %q, want %q", got.Status, tc.wantState)
			}
			if !strings.Contains(got.ErrorMsg, tc.wantErr) || (tc.wantErr == "" && got.ErrorMsg != "") {
				t.Fatalf("error %q, want containing %q", got.ErrorMsg, tc.wantErr)
			}
			if got.RetryCount != 0 {
				t.Fatalf("processing must not bump retry count, got %d", got.RetryCount)
			}
			if tc.wantState == JobStatusDone || tc.wantState == JobStatusFailed {
				if job.Status == JobStatusPending && got.DurationMs == nil && got.ErrorMsg != "record not found" && tc.wantCalls > 0 {
					t.Fatal("duration not recorded")
				}
			}
			var n int64
			db.Model(&Embedding{}).Where("embed_model = ?", job.EmbedModel).Count(&n)
			if n != tc.wantEmb {
				t.Fatalf("%d embeddings, want %d", n, tc.wantEmb)
			}
			if calls.Load() != tc.wantCalls {
				t.Fatalf("%d Infinity calls, want %d", calls.Load(), tc.wantCalls)
			}
			if _, active := activeEmbeddingJobs.Load(job.ID); active {
				t.Fatal("job left in activeEmbeddingJobs")
			}
		})
	}

	t.Run("unknown job id is a no-op", func(t *testing.T) {
		srchSetup(t)
		processEmbeddingJob(424242)
	})
}

func TestSrchRetryLimit(t *testing.T) {
	srchSetup(t)
	calls := srchFailingInfinity(t, nil)
	job := srchJob(t, EmbeddingJob{TargetID: srchRecord(t, "Apple", nil)})

	for i := 0; i < maxEmbeddingRetries+3; i++ {
		processEmbeddingJob(job.ID)
		retryFailedJobs()
	}

	got := srchReloadJob(t, job.ID)
	if got.Status != JobStatusFailed || got.RetryCount != maxEmbeddingRetries {
		t.Fatalf("status %q retry %d, want failed/%d", got.Status, got.RetryCount, maxEmbeddingRetries)
	}
	if want := int64(1 + maxEmbeddingRetries); calls.Load() != want {
		t.Fatalf("%d Infinity calls, want %d (initial + retries)", calls.Load(), want)
	}
}

func TestSrchRetryFailedJobs(t *testing.T) {
	tests := []struct {
		name       string
		job        EmbeddingJob
		wantStatus string
		wantRetry  int
		wantQueued bool
	}{
		{"failed under limit", EmbeddingJob{Status: JobStatusFailed, RetryCount: 2, ErrorMsg: "x", DurationMs: srchPtr(int64(5))}, JobStatusPending, 3, true},
		{"failed at limit", EmbeddingJob{Status: JobStatusFailed, RetryCount: maxEmbeddingRetries}, JobStatusFailed, maxEmbeddingRetries, false},
		{"done untouched", EmbeddingJob{Status: JobStatusDone}, JobStatusDone, 0, false},
		{"pending untouched", EmbeddingJob{Status: JobStatusPending}, JobStatusPending, 0, false},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			srchSetup(t)
			j := srchJob(t, tc.job)
			retryFailedJobs()
			got := srchReloadJob(t, j.ID)
			if got.Status != tc.wantStatus || got.RetryCount != tc.wantRetry {
				t.Fatalf("status %q retry %d", got.Status, got.RetryCount)
			}
			if tc.wantQueued {
				if got.ErrorMsg != "" || got.DurationMs != nil {
					t.Fatalf("retry must clear error and duration: %+v", got)
				}
			}
			if (len(embeddingJobQueue) == 1) != tc.wantQueued {
				t.Fatalf("queue len %d, wantQueued %v", len(embeddingJobQueue), tc.wantQueued)
			}
		})
	}
}

func TestSrchEmbeddingProgress(t *testing.T) {
	api := srchSetup(t)
	for status, n := range map[string]int{JobStatusPending: 3, JobStatusProcessing: 1, JobStatusDone: 4, JobStatusFailed: 2} {
		for i := 0; i < n; i++ {
			srchJob(t, EmbeddingJob{Status: status, TargetID: uint(i + 1)})
		}
	}
	resp := api.Get("/api/embeddings/progress")
	if resp.Code != http.StatusOK {
		t.Fatalf("status %d", resp.Code)
	}
	var p EmbeddingProgress
	json.Unmarshal(resp.Body.Bytes(), &p)
	if p != (EmbeddingProgress{Pending: 3, Processing: 1, Done: 4, Failed: 2, Total: 10}) {
		t.Fatalf("progress %+v", p)
	}
}

func TestSrchSearchProgress(t *testing.T) {
	api := srchSetup(t)
	tr := srchSeedTree(t)
	artA := srchArtifact(t, tr.A, color.RGBA{255, 0, 0, 255})
	artB := srchArtifact(t, tr.B, color.RGBA{0, 255, 0, 255})

	srchInsertEmbedding(t, &tr.A, nil, infinityTextModel, []float64{1, 0})
	srchInsertEmbedding(t, nil, &artA, infinityImageModel, []float64{1, 0})
	srchInsertEmbedding(t, &tr.C, nil, "stale/model", []float64{1, 0}) // other model does not count
	srchJob(t, EmbeddingJob{TargetID: tr.B})
	srchJob(t, EmbeddingJob{TargetID: tr.D, Status: JobStatusProcessing})
	srchJob(t, EmbeddingJob{TargetID: tr.E, Status: JobStatusFailed}) // failed is neither pending nor complete
	srchJob(t, EmbeddingJob{JobType: JobTypeArtifact, TargetID: artB, EmbedModel: infinityImageModel})
	srchJob(t, EmbeddingJob{TargetID: tr.C, Username: "someone-else"})

	tests := []struct {
		name  string
		query string
		want  SearchEmbeddingProgress
	}{
		{"global both", "global=true&searchTextEmbedded=true&searchImage=true", func() (p SearchEmbeddingProgress) {
			p.Record.Complete, p.Record.Pending = []uint{tr.A}, []uint{tr.B, tr.D}
			p.Artifact.Complete, p.Artifact.Pending = []uint{artA}, []uint{artB}
			return
		}()},
		{"text only", "global=true&searchTextEmbedded=true", func() (p SearchEmbeddingProgress) {
			p.Record.Complete, p.Record.Pending = []uint{tr.A}, []uint{tr.B, tr.D}
			return
		}()},
		{"no modes", "global=true", SearchEmbeddingProgress{}},
		{"scoped to B with depth", fmt.Sprintf("id=%d&childrenDepth=-1&searchTextEmbedded=true&searchImage=true", tr.B), func() (p SearchEmbeddingProgress) {
			p.Record.Pending = []uint{tr.B, tr.D}
			p.Artifact.Pending = []uint{artB}
			return
		}()},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			resp := api.Get("/api/embeddings/search-progress?" + tc.query)
			if resp.Code != http.StatusOK {
				t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
			}
			var got SearchEmbeddingProgress
			json.Unmarshal(resp.Body.Bytes(), &got)
			for _, s := range [][]uint{got.Record.Complete, got.Record.Pending, got.Artifact.Complete, got.Artifact.Pending} {
				slices.Sort(s)
			}
			if !srchSameSet(got.Record.Complete, tc.want.Record.Complete) || !srchSameSet(got.Record.Pending, tc.want.Record.Pending) ||
				!srchSameSet(got.Artifact.Complete, tc.want.Artifact.Complete) || !srchSameSet(got.Artifact.Pending, tc.want.Artifact.Pending) {
				t.Fatalf("got %+v, want %+v", got, tc.want)
			}
		})
	}
}

func srchSameSet(a, b []uint) bool {
	return slices.Equal(srchSorted(a), srchSorted(b))
}

func TestSrchListEmbeddingJobs(t *testing.T) {
	api := srchSetup(t)
	done := srchJob(t, EmbeddingJob{Status: JobStatusDone, TargetID: 1})
	failed := srchJob(t, EmbeddingJob{Status: JobStatusFailed, TargetID: 2, ErrorMsg: "boom"})
	pending := srchJob(t, EmbeddingJob{Status: JobStatusPending, TargetID: 3})
	processing := srchJob(t, EmbeddingJob{Status: JobStatusProcessing, TargetID: 4})

	list := func(q string) EmbeddingJobsPage {
		resp := api.Get("/api/embeddings/jobs?" + q)
		if resp.Code != http.StatusOK {
			t.Fatalf("status %d", resp.Code)
		}
		var p EmbeddingJobsPage
		json.Unmarshal(resp.Body.Bytes(), &p)
		return p
	}
	ids := func(p EmbeddingJobsPage) (out []uint) {
		for _, j := range p.Jobs {
			out = append(out, j.ID)
		}
		return
	}

	tests := []struct {
		name      string
		query     string
		want      []uint
		wantTotal int64
	}{
		{"active first, done last", "", []uint{processing.ID, pending.ID, failed.ID, done.ID}, 4},
		{"status filter", "status=failed", []uint{failed.ID}, 1},
		{"limit keeps full total", "limit=2", []uint{processing.ID, pending.ID}, 4},
		{"offset", "limit=2&offset=2", []uint{failed.ID, done.ID}, 4},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			p := list(tc.query)
			if got := ids(p); !slices.Equal(got, tc.want) || p.Total != tc.wantTotal {
				t.Fatalf("ids %v total %d, want %v/%d", got, p.Total, tc.want, tc.wantTotal)
			}
		})
	}
	if p := list("status=failed"); p.Jobs[0].ErrorMsg != "boom" {
		t.Fatalf("error message not exposed: %+v", p.Jobs[0])
	}
}

func TestSrchDeleteJobsAnonymous(t *testing.T) {
	api := srchSetup(t)
	keep := srchJob(t, EmbeddingJob{Status: JobStatusDone, TargetID: 1})
	p1 := srchJob(t, EmbeddingJob{TargetID: 2})
	p2 := srchJob(t, EmbeddingJob{TargetID: 3})

	count := func() (n int64) { db.Model(&EmbeddingJob{}).Count(&n); return }

	if resp := api.Delete(fmt.Sprintf("/api/embeddings/jobs/%d", keep.ID)); resp.Code != http.StatusNotFound {
		t.Fatalf("deleting a non-pending job: %d, want 404", resp.Code)
	}
	if resp := api.Delete(fmt.Sprintf("/api/embeddings/jobs/%d", p1.ID)); resp.Code != http.StatusNoContent {
		t.Fatalf("delete ownerless pending job: %d", resp.Code)
	}
	if resp := api.Delete("/api/embeddings/jobs"); resp.Code != http.StatusNoContent {
		t.Fatalf("bulk delete: %d", resp.Code)
	}
	if n := count(); n != 1 {
		t.Fatalf("bulk delete left ownerless job %d (%d jobs remain)", p2.ID, n)
	}
}

func TestSrchJobOwnership(t *testing.T) {
	api := srchAuthedAPI(t, "u1")
	u1, u2 := srchUser(t, "u1", false), srchUser(t, "u2", false)
	mine := srchJob(t, EmbeddingJob{OwnerID: &u1.ID, TargetID: 1})
	mineDone := srchJob(t, EmbeddingJob{OwnerID: &u1.ID, TargetID: 2, Status: JobStatusDone})
	theirs := srchJob(t, EmbeddingJob{OwnerID: &u2.ID, TargetID: 3})
	_ = mineDone

	var p EmbeddingProgress
	json.Unmarshal(api.Get("/api/embeddings/progress").Body.Bytes(), &p)
	if p.Total != 2 || p.Pending != 1 || p.Done != 1 {
		t.Fatalf("progress leaks other users' jobs: %+v", p)
	}
	var page EmbeddingJobsPage
	json.Unmarshal(api.Get("/api/embeddings/jobs").Body.Bytes(), &page)
	if page.Total != 2 {
		t.Fatalf("job list total %d, want 2", page.Total)
	}

	if resp := api.Delete(fmt.Sprintf("/api/embeddings/jobs/%d", theirs.ID)); resp.Code != http.StatusNotFound {
		t.Fatalf("deleting another user's job: %d, want 404", resp.Code)
	}
	if resp := api.Delete("/api/embeddings/jobs?status=pending"); resp.Code != http.StatusNoContent {
		t.Fatalf("bulk delete: %d", resp.Code)
	}
	var left []EmbeddingJob
	db.Find(&left)
	if len(left) != 2 || slices.ContainsFunc(left, func(j EmbeddingJob) bool { return j.ID == mine.ID }) {
		t.Fatalf("bulk delete should remove only the caller's pending jobs: %+v", left)
	}

	// ?all is honoured only for admins.
	api.Delete("/api/embeddings/jobs?all=true")
	db.Find(&left)
	if len(left) != 2 {
		t.Fatalf("non-admin all=true deleted others' jobs")
	}
	db.Model(&User{}).Where("id = ?", u1.ID).Update("is_admin", true)
	invalidateUserCache("u1")
	api.Delete("/api/embeddings/jobs?all=true")
	db.Find(&left)
	if len(left) != 1 || left[0].Status != JobStatusDone {
		t.Fatalf("admin all=true should clear every pending job: %+v", left)
	}
}

func TestSrchResetStuckJobs(t *testing.T) {
	api := srchSetup(t)
	stuck := srchJob(t, EmbeddingJob{Status: JobStatusProcessing, TargetID: 1})
	active := srchJob(t, EmbeddingJob{Status: JobStatusProcessing, TargetID: 2})
	activeEmbeddingJobs.Store(active.ID, struct{}{})
	t.Cleanup(func() { activeEmbeddingJobs.Delete(active.ID) })

	if resp := api.Post("/api/embeddings/jobs/reset"); resp.Code != http.StatusNoContent {
		t.Fatalf("status %d", resp.Code)
	}
	if got := srchReloadJob(t, stuck.ID).Status; got != JobStatusPending {
		t.Fatalf("stuck job status %q, want pending", got)
	}
	if got := srchReloadJob(t, active.ID).Status; got != JobStatusProcessing {
		t.Fatalf("active job status %q, want untouched", got)
	}
}

func TestSrchFlushStaleEmbeddings(t *testing.T) {
	api := srchSetup(t)
	r1, r2, a1, a2 := uint(1), uint(2), uint(3), uint(4)
	srchInsertEmbedding(t, &r1, nil, infinityTextModel, []float64{1})
	srchInsertEmbedding(t, &r1, nil, "old/text", []float64{1})
	srchInsertEmbedding(t, &r2, nil, "old/text", []float64{1})
	srchInsertEmbedding(t, nil, &a1, infinityImageModel, []float64{1})
	srchInsertEmbedding(t, nil, &a1, "old/image", []float64{1})
	srchInsertEmbedding(t, nil, &a2, "old/image", []float64{1})
	srchInsertEmbedding(t, nil, &a2, "older/image", []float64{1})

	resp := api.Post("/api/embeddings/flush")
	if resp.Code != http.StatusOK {
		t.Fatalf("status %d", resp.Code)
	}
	var out struct{ RecordsFlushed, ArtifactsFlushed int64 }
	json.Unmarshal(resp.Body.Bytes(), &out)
	if out.RecordsFlushed != 2 || out.ArtifactsFlushed != 3 {
		t.Fatalf("flushed %+v, want 2 records / 3 artifacts", out)
	}
	var left []Embedding
	db.Find(&left)
	for _, e := range left {
		if e.EmbedModel != infinityTextModel && e.EmbedModel != infinityImageModel {
			t.Fatalf("stale embedding survived: %+v", e)
		}
	}
	if len(left) != 2 {
		t.Fatalf("%d embeddings left, want the 2 current-model ones", len(left))
	}
}

func TestSrchInvalidateUserEmbeddings(t *testing.T) {
	api := srchAuthedAPI(t, "u1")
	u1, u2 := srchUser(t, "u1", false), srchUser(t, "u2", false)

	mk := func(owner uint) (rec, art uint) {
		r := Record{OwnerID: &owner, Title: srchPtr("t")}
		db.Create(&r)
		a := Artifact{OwnerID: &owner, RecordID: &r.ID}
		db.Create(&a)
		srchInsertEmbedding(t, &r.ID, nil, infinityTextModel, []float64{1})
		srchInsertEmbedding(t, nil, &a.ID, infinityImageModel, []float64{1})
		return r.ID, a.ID
	}
	mk(u1.ID)
	r2, a2 := mk(u2.ID)

	if resp := api.Delete("/api/embeddings/user"); resp.Code != http.StatusNoContent {
		t.Fatalf("status %d", resp.Code)
	}
	var left []Embedding
	db.Find(&left)
	if len(left) != 2 {
		t.Fatalf("%d embeddings left, want only u2's two", len(left))
	}
	for _, e := range left {
		if !(e.RecordID != nil && *e.RecordID == r2) && !(e.ArtifactID != nil && *e.ArtifactID == a2) {
			t.Fatalf("embedding %+v does not belong to u2", e)
		}
	}
}
