package backend

import (
	"errors"

	"gorm.io/gorm"
)

type Embedding struct {
	Model

	RecordID   *uint  `gorm:"index:idx_composite,priority:1"`
	ArtifactID *uint  `gorm:"index:idx_composite,priority:1"`
	EmbedModel string `gorm:"not null;index:idx_composite,priority:2"`
	Dimensions uint   `gorm:"not null;default:0;index:idx_composite,priority:3"`
	Data       []byte `gorm:"not null"`
	Hash       string `gorm:"not null"`
}

func saveEmbedding(recordID *uint, artifactID *uint, e Embeddings, model string, input string) error {
	if recordID == nil && artifactID == nil {
		return errors.New("saveEmbedding: both recordID and artifactID are nil")
	}

	dims := uint(len(e))

	hash, data, err := e.MarshalEmbeddings(input)
	if err != nil {
		return err
	}

	var existing []Embedding
	if recordID != nil {
		existing, err = gorm.G[Embedding](db).Where("record_id = ? AND embed_model = ? AND dimensions = ?", *recordID, model, dims).Find(dbCtx)
	} else {
		existing, err = gorm.G[Embedding](db).Where("artifact_id = ? AND embed_model = ? AND dimensions = ?", *artifactID, model, dims).Find(dbCtx)
	}
	if err != nil {
		return err
	}

	if len(existing) > 0 {
		if _, err = gorm.G[Embedding](db).Where("id = ?", existing[0].ID).Update(dbCtx, "data", data); err != nil {
			return err
		}
		_, err = gorm.G[Embedding](db).Where("id = ?", existing[0].ID).Update(dbCtx, "hash", hash)
		return err
	}

	entry := Embedding{
		RecordID:   recordID,
		ArtifactID: artifactID,
		EmbedModel: model,
		Dimensions: dims,
		Data:       data,
		Hash:       hash,
	}
	return gorm.G[Embedding](db).Create(dbCtx, &entry)
}

// embeddingCacheKey includes model and dims: the hash covers only the input text,
// which is embedded once per model and dimension setting.
type embeddingCacheKey struct {
	model string
	dims  uint
	hash  string
}

func cacheKeyOf(e Embedding) embeddingCacheKey {
	return embeddingCacheKey{e.EmbedModel, e.Dimensions, e.Hash}
}

// embeddingMetaColumns selects everything but data, so scans skip the blobs; vectorsByRowID reads them on cache misses.
var embeddingMetaColumns = []string{"id", "record_id", "artifact_id", "embed_model", "dimensions", "hash"}

// stays well under SQLite's bound-parameter limit
const embeddingBlobBatch = 500

// vectorsByRowID returns decoded vectors keyed by embedding row ID for rows that need only
// ID and cache-key columns, reading data only for cache misses. Unparseable rows are skipped.
func vectorsByRowID(rows []Embedding) (map[uint]Embeddings, error) {
	vecs := make(map[uint]Embeddings, len(rows))
	var miss []uint
	for _, r := range rows {
		if v, ok := embeddingsCache.Load(cacheKeyOf(r)); ok {
			vecs[r.ID] = v.(Embeddings)
		} else {
			miss = append(miss, r.ID)
		}
	}
	for start := 0; start < len(miss); start += embeddingBlobBatch {
		var blobs []Embedding
		batch := miss[start:min(start+embeddingBlobBatch, len(miss))]
		if err := db.Select("id", "embed_model", "dimensions", "hash", "data").Where("id IN ?", batch).Find(&blobs).Error; err != nil {
			return nil, err
		}
		for _, b := range blobs {
			v, err := UnmarshalEmbeddings(b.Data)
			if err != nil {
				Log.Warnw("skipping unparseable embedding", "id", b.ID, "error", err)
				continue
			}
			embeddingsCache.Store(cacheKeyOf(b), v)
			vecs[b.ID] = v
		}
	}
	return vecs, nil
}
