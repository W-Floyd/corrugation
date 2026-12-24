package backend

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestServeRevalidated(t *testing.T) {
	path := filepath.Join(t.TempDir(), "main.dart.js")
	write := func(body string, at time.Time) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
	}
	first := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	// The start of `printf one | shasum -a 256`.
	const one = "7692c3ad3540bb803c020b3aee66cd88"

	for _, tt := range []struct {
		name, body string
		built      time.Time
		ifNone     string
		want       int
	}{
		{"first visit", "one", first, "", 200},
		{"unchanged", "one", first, `"` + one + `"`, 304},
		{"rebuilt the same", "one", first.Add(time.Hour), `"` + one + `"`, 304},
		{"compressed by a proxy", "one", first, `"` + one + `-zstd"`, 304},
		{"weakened by a proxy", "one", first, `W/"` + one + `-gzip"`, 304},
		{"several kept", "one", first, `"old-br", "` + one + `-br"`, 304},
		{"another file's", "one", first, `"` + one[1:] + `"`, 200},
		{"changed", "two", first.Add(2 * time.Hour), `"` + one + `"`, 200},
		{"changed, same size and seconds", "one", first.Add(2*time.Hour + 1), `"x"`, 200},
	} {
		t.Run(tt.name, func(t *testing.T) {
			write(tt.body, tt.built)
			r := httptest.NewRequest(http.MethodGet, "/app/main.dart.js", nil)
			if tt.ifNone != "" {
				r.Header.Set("If-None-Match", tt.ifNone)
			}
			w := httptest.NewRecorder()
			ServeRevalidated(w, r, path)
			if w.Code != tt.want {
				t.Errorf("status %d, want %d", w.Code, tt.want)
			}
			if got := w.Header().Get("Cache-Control"); got != "no-cache" {
				t.Errorf("Cache-Control %q", got)
			}
			if tt.want == 200 && w.Body.String() != tt.body {
				t.Errorf("body %q, want %q", w.Body, tt.body)
			}
		})
	}
}
