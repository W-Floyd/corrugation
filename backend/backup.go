package backend

import (
	"compress/gzip"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

const (
	backupPrefix   = "db.sqlite."
	backupTime     = "20060102-150405"
	backupInterval = 24 * time.Hour
	// backupBuildFile names the build that made the newest backup.
	backupBuildFile = ".build"
)

// BackupDB snapshots the database via VACUUM INTO, then compresses it and prunes old backups in
// the background. It does nothing if the last backup is recent and by this same build, so that
// restarts don't push out older ones. keep=0 disables. Must be called after ConnectDB.
func BackupDB(backupDir string, keep int) error {
	finish, err := startBackup(backupDir, keep, buildID(), time.Now())
	if finish != nil {
		go func() {
			if err := finish(); err != nil {
				Log.Warnw("failed to finish backup", "error", err)
			}
		}()
	}
	return err
}

// startBackup takes the snapshot; the rest is left to finish, which is nil if no backup is due.
func startBackup(backupDir string, keep int, build string, now time.Time) (finish func() error, err error) {
	if keep <= 0 {
		return nil, nil
	}
	if err := os.MkdirAll(backupDir, 0755); err != nil {
		return nil, fmt.Errorf("create backup dir: %w", err)
	}
	backups, err := sweepBackups(backupDir)
	if err != nil {
		return nil, fmt.Errorf("list backups: %w", err)
	}
	last, _ := os.ReadFile(filepath.Join(backupDir, backupBuildFile))
	recent := slices.ContainsFunc(backups, func(b backup) bool {
		// One from the future, after a clock change, says nothing about being recent.
		age := now.Sub(b.at)
		return age >= 0 && age < backupInterval
	})
	if recent && string(last) == build {
		pruneBackups(backups, keep)
		return nil, nil
	}

	raw := filepath.Join(backupDir, backupPrefix+now.Format(backupTime))
	dest := raw + ".gz"
	Log.Infow("backing up database", "dest", dest)
	if err := db.Exec("VACUUM INTO ?", raw).Error; err != nil {
		os.Remove(raw)
		return nil, fmt.Errorf("vacuum into: %w", err)
	}

	return func() error {
		defer os.Remove(raw)
		if err := gzipFile(raw, dest); err != nil {
			return fmt.Errorf("compress %s: %w", dest, err)
		}
		if err := os.WriteFile(filepath.Join(backupDir, backupBuildFile), []byte(build), 0644); err != nil {
			return err
		}
		pruneBackups(append(backups, backup{dest, now}), keep)
		return nil
	}, nil
}

type backup struct {
	path string
	at   time.Time
}

// sweepBackups returns the finished backups, oldest first, and deletes what interrupted ones left.
func sweepBackups(dir string) ([]backup, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var out []backup
	for _, e := range entries {
		rest, ok := strings.CutPrefix(e.Name(), backupPrefix)
		if !ok || len(rest) < len(backupTime) || !e.Type().IsRegular() {
			continue
		}
		at, err := time.ParseInLocation(backupTime, rest[:len(backupTime)], time.Local)
		if err != nil {
			continue
		}
		path := filepath.Join(dir, e.Name())
		switch rest[len(backupTime):] {
		case ".gz":
			out = append(out, backup{path, at})
		case "", "-journal", ".gz.tmp":
			Log.Infow("removing unfinished backup", "path", path)
			if err := os.Remove(path); err != nil {
				Log.Warnw("failed to remove unfinished backup", "path", path, "error", err)
			}
		}
	}
	slices.SortFunc(out, func(a, b backup) int { return a.at.Compare(b.at) })
	return out, nil
}

func pruneBackups(backups []backup, keep int) {
	for _, old := range backups[:max(0, len(backups)-keep)] {
		if err := os.Remove(old.path); err != nil {
			Log.Warnw("failed to remove old backup", "path", old.path, "error", err)
		}
	}
}

// buildID tells builds apart, as a new one may migrate the database. Docker builds have no VCS
// information to go by.
func buildID() string {
	path, err := os.Executable()
	if err != nil {
		return ""
	}
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return ""
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}

// gzipFile compresses src to dst, which appears only once complete.
func gzipFile(src, dst string) (err error) {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	tmp := dst + ".tmp"
	out, err := os.Create(tmp)
	if err != nil {
		return err
	}
	defer func() {
		if err != nil {
			os.Remove(tmp)
		}
	}()

	// The database is mostly photos, which better compression barely shrinks.
	gz, err := gzip.NewWriterLevel(out, gzip.BestSpeed)
	if err != nil {
		out.Close()
		return err
	}
	_, err = io.Copy(gz, in)
	// Closing writes too, so a full disk may only show here.
	if err = errors.Join(err, gz.Close(), out.Sync(), out.Close()); err != nil {
		return err
	}
	return os.Rename(tmp, dst)
}
