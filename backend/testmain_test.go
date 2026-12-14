package backend

import (
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/danielgtaylor/huma/v2/humatest"
)

// db is a package global, so tests in this package must not use t.Parallel.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "corrugation-test-*")
	if err != nil {
		panic(err)
	}
	if err := ConnectDB(filepath.Join(dir, "db.sqlite")); err != nil {
		panic(err)
	}
	if err := InitAndMigrateDB(); err != nil {
		panic(err)
	}
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

// resetDB hard-deletes every row so each test starts empty.
func resetDB(t *testing.T) {
	t.Helper()
	for _, table := range []string{
		"api_keys", "artifacts", "artifact_suggestions", "embedding_jobs", "embeddings",
		"global_configs", "records", "scanned_codes", "suggestion_jobs", "users",
	} {
		if err := db.Exec("DELETE FROM " + table).Error; err != nil {
			t.Fatalf("reset %s: %v", table, err)
		}
	}
	for _, m := range []*sync.Map{&userCache, &embeddingsCache} {
		m.Range(func(k, _ any) bool { m.Delete(k); return true })
	}
}

// newTestAPI returns a fresh API on an empty DB, auth disabled.
func newTestAPI(t *testing.T) humatest.TestAPI {
	t.Helper()
	resetDB(t)
	_, api := humatest.New(t)
	RegisterHandlers(api)
	return api
}

// fakeInfinity serves /embeddings and /health, returning embed(input) for each
// input, and points the backend at it for the duration of the test.
func fakeInfinity(t *testing.T, embed func(input string) []float64) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/health" {
			w.WriteHeader(http.StatusOK)
			return
		}
		var req struct {
			Input []string `json:"input"`
			Model string   `json:"model"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		type item struct {
			Embedding []float64 `json:"embedding"`
			Index     int       `json:"index"`
		}
		out := struct {
			Data  []item `json:"data"`
			Model string `json:"model"`
		}{Model: req.Model}
		for i, in := range req.Input {
			out.Data = append(out.Data, item{Embedding: normalize(embed(in)), Index: i})
		}
		json.NewEncoder(w).Encode(out)
	}))
	prev := infinityAddress
	infinityAddress = srv.URL
	t.Cleanup(func() {
		infinityAddress = prev
		srv.Close()
	})
}

func normalize(v []float64) []float64 {
	var sum float64
	for _, x := range v {
		sum += x * x
	}
	n := math.Sqrt(sum)
	if n == 0 {
		return v
	}
	out := make([]float64, len(v))
	for i, x := range v {
		out[i] = x / n
	}
	return out
}
