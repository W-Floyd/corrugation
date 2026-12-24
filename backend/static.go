package backend

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"net/http"
	"os"
	"regexp"
	"sync"
	"time"
)

type fileVersion struct {
	size     int64
	modified time.Time
	etag     string
}

var fileVersions sync.Map // path to fileVersion

// Proxies that compress a response add its encoding to the ETag, and not all take it off again.
var encodedETag = regexp.MustCompile(`-(gzip|zstd|br)"`)

// ServeRevalidated serves a file for browsers to keep, but check for changes before each use. For files
// whose names stay the same from one release to the next.
//
// The ETag is of the contents, as every build changes the times of files it doesn't change.
func ServeRevalidated(w http.ResponseWriter, r *http.Request, path string) {
	if etag, err := fileETag(path); err == nil {
		w.Header().Set("ETag", etag)
		w.Header().Set("Cache-Control", "no-cache")
		if sent := r.Header.Get("If-None-Match"); sent != "" {
			r.Header.Set("If-None-Match", encodedETag.ReplaceAllString(sent, `"`))
		}
	}
	http.ServeFile(w, r, path)
}

func fileETag(path string) (string, error) {
	info, err := os.Stat(path)
	if err != nil {
		return "", err
	}
	if known, ok := fileVersions.Load(path); ok {
		if v := known.(fileVersion); v.size == info.Size() && v.modified.Equal(info.ModTime()) {
			return v.etag, nil
		}
	}
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return "", err
	}
	etag := `"` + hex.EncodeToString(hash.Sum(nil)[:16]) + `"`
	fileVersions.Store(path, fileVersion{info.Size(), info.ModTime(), etag})
	return etag, nil
}
