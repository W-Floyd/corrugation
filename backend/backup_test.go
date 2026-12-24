package backend

import (
	"compress/gzip"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestBackup(t *testing.T) {
	now := time.Date(2026, 3, 10, 12, 0, 0, 0, time.Local)
	const made = "db.sqlite.20260310-120000.gz"
	for _, c := range []struct {
		name  string
		files []string
		build string // that made the newest of files
		keep  int
		want  []string
	}{
		{"first", nil, "", 5, []string{made}},
		{"recent", []string{"db.sqlite.20260310-110000.gz"}, "b1", 5, []string{"db.sqlite.20260310-110000.gz"}},
		{"a day old", []string{"db.sqlite.20260309-120000.gz"}, "b1", 5, []string{"db.sqlite.20260309-120000.gz", made}},
		{"recent, by another build", []string{"db.sqlite.20260310-110000.gz"}, "b0", 5, []string{"db.sqlite.20260310-110000.gz", made}},
		{"recent, by a build unknown", []string{"db.sqlite.20260310-110000.gz"}, "", 5, []string{"db.sqlite.20260310-110000.gz", made}},
		{"from the future", []string{"db.sqlite.20270101-000000.gz"}, "b1", 5, []string{made, "db.sqlite.20270101-000000.gz"}},
		{"oldest pruned", []string{"db.sqlite.20260301-000000.gz", "db.sqlite.20260302-000000.gz"}, "b1", 2, []string{"db.sqlite.20260302-000000.gz", made}},
		{"pruned though recent", []string{"db.sqlite.20260301-000000.gz", "db.sqlite.20260310-110000.gz"}, "b1", 1, []string{"db.sqlite.20260310-110000.gz"}},
		{
			"unfinished ones are removed and don't count",
			[]string{"db.sqlite.20260310-110000", "db.sqlite.20260310-110000-journal", "db.sqlite.20260310-110000.gz.tmp"},
			"b1", 5, []string{made},
		},
		{
			"other files are left alone",
			[]string{"db.sqlite.mine", "db.sqlite.20260301-000000.gz.bak", "notes.txt"},
			"b1", 5, []string{"db.sqlite.20260301-000000.gz.bak", made, "db.sqlite.mine", "notes.txt"},
		},
		{"disabled", []string{"db.sqlite.20260301-000000.gz"}, "b1", 0, []string{"db.sqlite.20260301-000000.gz"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			for _, f := range c.files {
				if err := os.WriteFile(filepath.Join(dir, f), []byte("old"), 0644); err != nil {
					t.Fatal(err)
				}
			}
			if c.build != "" {
				if err := os.WriteFile(filepath.Join(dir, ".build"), []byte(c.build), 0644); err != nil {
					t.Fatal(err)
				}
			}
			finish, err := startBackup(dir, c.keep, "b1", now)
			if err != nil {
				t.Fatal(err)
			}
			if finish != nil {
				if err := finish(); err != nil {
					t.Fatal(err)
				}
			}
			entries, err := os.ReadDir(dir)
			if err != nil {
				t.Fatal(err)
			}
			var got []string
			for _, e := range entries {
				if e.Name() != ".build" {
					got = append(got, e.Name())
				}
			}
			if !slices.Equal(got, c.want) {
				t.Errorf("left %q, want %q", got, c.want)
			}
			if !slices.Contains(c.want, made) {
				return
			}
			f, err := os.Open(filepath.Join(dir, made))
			if err != nil {
				t.Fatal(err)
			}
			defer f.Close()
			gz, err := gzip.NewReader(f)
			if err != nil {
				t.Fatal(err)
			}
			data, err := io.ReadAll(gz)
			if err != nil || !strings.HasPrefix(string(data), "SQLite format 3\x00") {
				t.Errorf("not a database: %.16q, %v", data, err)
			}
			// A restart straight after makes no other.
			if finish, err := startBackup(dir, c.keep, "b1", now.Add(time.Minute)); finish != nil || err != nil {
				t.Errorf("made another at once: %v", err)
			}
		})
	}
}
