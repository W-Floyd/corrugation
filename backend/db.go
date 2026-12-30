package backend

import (
	"context"
	"errors"
	"time"

	"gorm.io/driver/sqlite"
	"gorm.io/gorm"
)

var (
	db    *gorm.DB
	dbCtx context.Context
)

func ConnectDB(dbFilePath string) (err error) {
	if dbCtx == nil {
		dbCtx = context.Background()
	}
	Log.Infow("connecting to DB", "path", dbFilePath)
	if db != nil {
		return errors.New("db is already defined, will not override")
	}

	sqliteDB, err := gorm.Open(sqlite.Open(dbFilePath), &gorm.Config{
		Logger: newGORMLogger(),
	})
	if err != nil {
		return err
	}

	db = sqliteDB

	// Optimize connection pool for concurrent reads
	if dbPool, err := sqliteDB.DB(); err == nil {
		dbPool.SetMaxIdleConns(10)
		dbPool.SetMaxOpenConns(10)
		dbPool.SetConnMaxLifetime(0) // Connection reuses indefinitely
	}

	// Enable WAL mode for better concurrent read performance
	if err = db.Exec("PRAGMA journal_mode=WAL").Error; err != nil {
		Log.Warnw("Could not enable WAL mode", "error", err)
	}

	// Optimize for concurrent reads
	if err = db.Exec("PRAGMA cache_size=-64000").Error; err != nil {
		Log.Warnw("Could not set cache size", "error", err)
	}

	return
}

// BackfillLegacyEmbeddingsOnStart deletes any JSON-encoded embedding rows so
// they are regenerated in binary format by the normal backfill process.
func BackfillLegacyEmbeddingsOnStart() error {
	result := db.Unscoped().Where("substr(data, 1, 1) = X'5B'").Delete(&Embedding{})
	if result.Error != nil {
		return result.Error
	}
	if result.RowsAffected > 0 {
		Log.Infow("purged legacy JSON embeddings for backfill", "count", result.RowsAffected)
	}
	return nil
}

func InitAndMigrateDB() error {
	Log.Info("running DB migrations")
	return db.AutoMigrate(
		&APIKey{},
		&Artifact{},
		&ArtifactSuggestion{},
		&ContentsName{},
		&EmbeddingJob{},
		&Embedding{},
		&GlobalConfig{},
		&Record{},
		&ScannedCode{},
		&SuggestionJob{},
		&User{},
	)
}

type Model struct {
	ID        uint           `gorm:"primarykey"`
	CreatedAt time.Time      `json:"-"`
	UpdatedAt time.Time      `json:"-"`
	DeletedAt gorm.DeletedAt `gorm:"index" json:"-"`
}
