package backend

import (
	"context"
	"errors"
	"strconv"
	"strings"

	"github.com/danielgtaylor/huma/v2"
	"gorm.io/gorm"
)

const maxSearchDepth = 100

type RecordInput struct {
	Quantity                    *uint   `required:"false"`
	ReferenceNumber             *string `required:"false"`
	Title                       *string `required:"false"`
	Description                 *string `required:"false"`
	ParentID                    *uint   `required:"false"`
	Artifacts                   []*uint `required:"false"`
	ExcludeFromSuggestionSearch *bool   `required:"false"`
}

type Record struct {
	Model

	Quantity        *uint   `json:",omitempty"`
	ReferenceNumber *string `json:",omitempty" gorm:"uniqueIndex:idx_owner_ref"`
	Title           *string `json:",omitempty" gorm:"index"`
	Description     *string `json:",omitempty"`

	Artifacts []*Artifact `json:",omitempty"`

	ParentID *uint   `json:",omitempty" gorm:"index"`
	Parent   *Record `gorm:"foreignKey:ParentID" json:"-"`

	OwnerID *uint `json:",omitempty" gorm:"uniqueIndex:idx_owner_ref"`
	Owner   *User `gorm:"foreignKey:OwnerID" json:"-"`

	ExcludeFromSuggestionSearch bool `json:",omitempty"`

	SearchConfidenceImage      *float64 `gorm:"-" json:",omitempty"`
	SearchConfidenceText       *float64 `gorm:"-" json:",omitempty"`
	SearchConfidenceSuggestion *float64 `gorm:"-" json:",omitempty"`
}

func (i *RecordInput) Convert(userID *uint) (o Record, err error) {
	o.Quantity = i.Quantity
	o.ReferenceNumber = i.ReferenceNumber
	o.Title = i.Title
	o.Description = i.Description
	if i.ExcludeFromSuggestionSearch != nil {
		o.ExcludeFromSuggestionSearch = *i.ExcludeFromSuggestionSearch
	}

	// 0 means top level.
	if i.ParentID != nil && *i.ParentID != 0 {
		if err = checkParentExists(*i.ParentID, userID); err != nil {
			return
		}
		o.ParentID = i.ParentID
	}

	for _, artifact := range i.Artifacts {
		var foundArtifact Artifact
		foundArtifact, err = GetOwnedArtifactFromDB(userID, *artifact)
		if err != nil {
			return
		}
		o.Artifacts = append(o.Artifacts, &foundArtifact)
	}

	return

}

// checkParentExists 404s unless the record exists and, with auth on, belongs to userID.
func checkParentExists(id uint, userID *uint) error {
	q := gorm.G[Record](db).Where("id = ?", id)
	if userID != nil {
		q = q.Where("owner_id = ?", *userID)
	}
	found, err := q.Find(dbCtx)
	if err != nil {
		return err
	} else if len(found) > 1 {
		return huma.Error500InternalServerError(errorMoreRecordsThanExpected)
	} else if len(found) == 0 {
		return huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(id)))
	}
	return nil
}

// checkNoCycle rejects moving record id under newParentID when newParentID is id or a descendant of it.
func checkNoCycle(id, newParentID uint) error {
	cur := &newParentID
	for depth := 0; cur != nil && depth <= maxSearchDepth; depth++ {
		if *cur == id {
			return huma.Error400BadRequest("cannot move a record under itself or its descendant")
		}
		var parent Record
		if err := db.Select("id", "parent_id").Where("id = ?", *cur).First(&parent).Error; err != nil {
			if errors.Is(err, gorm.ErrRecordNotFound) {
				return nil
			}
			return err
		}
		cur = parent.ParentID
	}
	return nil
}

func (record *Record) PrettyString() (output string) {
	output = strconv.FormatUint(uint64(record.ID), 10)
	if record.ReferenceNumber != nil && *record.ReferenceNumber != "" {
		output += " (" + *record.ReferenceNumber + ")"
	}
	return
}

// GetRecordEmbeddings returns text embeddings for the given record IDs filtered
// to the specified dimensions. dims=0 means no dimension filter (any stored dims).
func GetRecordEmbeddings(ctx context.Context, scopedIDs []uint, dims uint) (e map[uint][]float64, partial bool, err error) {
	_, user, _, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	textModel, _, _, _ := effectiveInfinityConfig(user)

	if len(scopedIDs) == 0 {
		return map[uint][]float64{}, false, nil
	}

	q := db.Where("record_id IN ? AND embed_model = ?", scopedIDs, textModel)
	if dims > 0 {
		q = q.Where("dimensions = ?", dims)
	}
	var embeddings []Embedding
	if err = q.Find(&embeddings).Error; err != nil {
		return
	}

	e = map[uint][]float64{}
	embeddedIDs := make(map[uint]bool, len(embeddings))

	for _, emb := range embeddings {
		if emb.RecordID == nil {
			continue
		}
		var vec []float64
		if cached, ok := embeddingsCache.Load(emb.Hash); ok {
			vec = cached.(Embeddings)
		} else {
			parsed, parseErr := UnmarshalEmbeddings(emb.Data)
			if parseErr != nil {
				err = parseErr
				return
			}
			vec = parsed
			embeddingsCache.Store(emb.Hash, Embeddings(vec))
		}
		e[*emb.RecordID] = vec
		embeddedIDs[*emb.RecordID] = true
	}

	missingIDs := make([]uint, 0, len(scopedIDs))
	for _, id := range scopedIDs {
		if !embeddedIDs[id] {
			missingIDs = append(missingIDs, id)
		}
	}

	enqueuedIDs, err := generateMissingRecordEmbeddings(ctx, missingIDs, nil, "search")
	if err != nil {
		return
	}
	partial = len(enqueuedIDs) > 0

	return
}

// generateMissingRecordEmbeddings enqueues embedding jobs for record IDs not in embeddedIDs.
// Returns the IDs that were enqueued.
func generateMissingRecordEmbeddings(ctx context.Context, recordIDs []uint, embeddedIDs map[uint]bool, source string) (enqueued []uint, err error) {
	username, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	textModel, _, _, _ := effectiveInfinityConfig(user)
	maxDims := effectiveMaxEmbeddingDimensions(user)

	var missing []uint
	for _, id := range recordIDs {
		if !embeddedIDs[id] {
			missing = append(missing, id)
		}
	}

	// Empty-text records can never be embedded; enqueueing them would report search as partial forever.
	var withText []Record
	if len(missing) > 0 {
		if err = db.Select("id", "title", "reference_number", "description").Where("id IN ?", missing).Find(&withText).Error; err != nil {
			return
		}
	}
	for _, r := range withText {
		if recordEmbeddingText(r) == "" {
			continue
		}
		EnqueueEmbeddingJob(JobTypeRecord, r.ID, userID, username, textModel, source, maxDims)
		enqueued = append(enqueued, r.ID)
	}
	Log.Infow("generateMissingRecordEmbeddings", "source", source, "username", username, "total", len(recordIDs), "enqueued", len(enqueued))
	return
}

func recordEmbeddingText(r Record) string {
	parts := []string{}
	if r.Title != nil && *r.Title != "" {
		parts = append(parts, *r.Title)
	}
	if r.ReferenceNumber != nil && *r.ReferenceNumber != "" {
		parts = append(parts, *r.ReferenceNumber)
	}
	if r.Description != nil && *r.Description != "" {
		parts = append(parts, *r.Description)
	}
	return strings.Join(parts, " - ")
}

func (r *Record) GenerateEmbeddings(ctx context.Context) (vec Embeddings, err error) {
	text := recordEmbeddingText(*r)
	if text == "" {
		return
	}

	_, user, _, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	textModel, _, _, _ := effectiveInfinityConfig(user)

	var fullInput string
	vec, fullInput, err = GenerateTextDocumentEmbeddingsCtx(ctx, text)
	if err != nil {
		return
	}

	id := r.ID
	err = saveEmbedding(&id, nil, vec, textModel, fullInput)
	if err == nil {
		Log.Infof("embedding: record %d indexed with model %s", id, textModel)
	}
	return
}
