package backend

import (
	"bytes"
	"cmp"
	"context"
	"encoding/base64"
	"image"
	"io"
	"net/http"
	"slices"

	"github.com/danielgtaylor/huma/v2"
	"gorm.io/gorm"
)

// ImageSearchInput represents the input for the POST /api/search/image endpoint
type ImageSearchInput struct {
	RawBody huma.MultipartFormFiles[struct {
		File huma.FormFile `form:"file" required:"true"`
	}]
}

// SearchByImageOperation defines the POST /api/search/image endpoint for image-based record search
var SearchByImageOperation = huma.Operation{
	Method:      "POST",
	Path:        "/api/search/image",
	Metadata:    map[string]any{readOnlySafe: true},
	Summary:     "Upload an image and search for similar records",
	Description: `Accepts an image file via multipart form and searches the database for records with visually similar embeddings using the CLIP model. Returns matching records sorted by confidence score (dot product similarity). Images are processed through Infinity's embedding service and compared against existing record image embeddings.`,
	Responses: map[string]*huma.Response{
		"200": {
			Description: "Successful search results",
			Content:     map[string]*huma.MediaType{"application/json": {}},
		},
		"400": {
			Description: "Invalid image file or upload error",
			Content:     map[string]*huma.MediaType{"application/json": {}},
		},
		"500": {
			Description: "Server error during embedding or search",
			Content:     map[string]*huma.MediaType{"application/json": {}},
		},
	},
}

// SearchByImageHandler handles image upload and similarity search
func SearchByImageHandler(ctx context.Context, input *ImageSearchInput) (output *RecordsOutput, err error) {
	// Read the uploaded image file
	file := input.RawBody.Data().File
	imageData, err := io.ReadAll(file)
	if err != nil {
		return nil, huma.Error400BadRequest("failed to read image file", err)
	}

	// Validate image
	img, _, err := image.Decode(bytes.NewReader(imageData))
	if err != nil || img == nil {
		return nil, huma.Error400BadRequest("invalid image file", err)
	}

	// Perform the image search
	results, err := GetRecordsWithImageSimilarity(ctx, imageData)
	if err != nil {
		return nil, huma.Error500InternalServerError("search failed", err)
	}

	output = &RecordsOutput{
		Status: http.StatusOK,
		Body:   results,
	}

	return output, nil
}

// generateImageEmbeddingFromBytes creates an image embedding from raw image bytes
func generateImageEmbeddingFromBytes(user *User, imageData []byte) ([]float64, error) {
	// Create base64-encoded image for Infinity
	base64Image := base64.StdEncoding.EncodeToString(imageData)
	base64Image = "data:" + http.DetectContentType(imageData) + ";base64," + base64Image

	_, imageModel, _, _ := effectiveInfinityConfig(user)
	request := infinityEmbeddingsRequest{
		Model:          imageModel,
		EncodingFormat: "float",
		Input:          []string{base64Image},
		Modality:       "image",
	}

	embedding, err := request.GenerateEmbeddings()
	if err != nil {
		return nil, err
	}

	return embedding, nil
}

// GetRecordsWithImageSimilarity retrieves records with their image similarity scores
// Returns a list of RecordResponse objects with SearchConfidenceImage set
func GetRecordsWithImageSimilarity(ctx context.Context, imageData []byte) (results []Record, err error) {
	_, user, userID, err := UserFromContext(ctx)
	if err != nil {
		Log.Error(err)
		return
	}

	imageEmbeddings, err := generateImageEmbeddingFromBytes(user, imageData)
	if err != nil {
		Log.Error(err)
		return
	}
	_, imageModel, _, _ := effectiveInfinityConfig(user)
	return recordsMatchingImages(userID, imageModel, []Embeddings{imageEmbeddings}, 0)
}

// recordsMatchingImages scores each record by its best photo against the best
// of queries, all of which must share one dimension. excludeRecordID 0 excludes nothing.
func recordsMatchingImages(userID *uint, imageModel string, queries []Embeddings, excludeRecordID uint) (results []Record, err error) {
	if len(queries) == 0 {
		return
	}
	dims := len(queries[0])

	var recordEmbeddings []struct {
		RecordID      uint   `gorm:"column:record_id"`
		EmbeddingID   uint   `gorm:"column:embedding_id"`
		EmbeddingHash string `gorm:"column:embedding_hash"`
	}
	q := db.Table("embeddings").
		Select("artifacts.record_id, embeddings.id as embedding_id, embeddings.hash as embedding_hash").
		Joins("JOIN artifacts ON artifacts.id = embeddings.artifact_id").
		Joins("JOIN records ON records.id = artifacts.record_id").
		Where("embeddings.embed_model = ? AND embeddings.dimensions = ?", imageModel, dims).
		Where("embeddings.deleted_at IS NULL AND artifacts.deleted_at IS NULL AND records.deleted_at IS NULL").
		Where("records.id != ?", excludeRecordID)
	if userID != nil {
		q = q.Where("records.owner_id = ?", userID)
	}
	if err = q.Find(&recordEmbeddings).Error; err != nil {
		Log.Error(err)
		return
	}

	rows := make([]Embedding, len(recordEmbeddings))
	for i, r := range recordEmbeddings {
		rows[i] = Embedding{EmbedModel: imageModel, Dimensions: uint(dims), Hash: r.EmbeddingHash}
		rows[i].ID = r.EmbeddingID
	}
	vecs, err := vectorsByRowID(rows)
	if err != nil {
		Log.Error(err)
		return
	}

	// A record can match through several artifacts and queries; keep its best score.
	best := map[uint]float64{}
	for _, r := range recordEmbeddings {
		recordVec, ok := vecs[r.EmbeddingID]
		if !ok {
			continue
		}
		for _, query := range queries {
			var score float64
			score, err = compareEmbeddings(recordVec, query)
			if err != nil {
				Log.Error(err)
				return
			}
			if prev, seen := best[r.RecordID]; score >= minimumImageToImageSearchConfidence && (!seen || score > prev) {
				best[r.RecordID] = score
			}
		}
	}
	if len(best) == 0 {
		return
	}

	ids := make([]uint, 0, len(best))
	for id := range best {
		ids = append(ids, id)
	}
	results, err = gorm.G[Record](db).Where("id IN ?", ids).
		Preload("Artifacts",
			func(db gorm.PreloadBuilder) error {
				db.Select("id", "record_id")
				return nil
			},
		).Find(dbCtx)
	if err != nil {
		Log.Error(err)
		return
	}
	for i := range results {
		score := best[results[i].ID]
		results[i].SearchConfidenceImage = &score
	}
	slices.SortFunc(results, func(a, b Record) int {
		return cmp.Compare(*b.SearchConfidenceImage, *a.SearchConfidenceImage)
	})
	return
}

// SearchSimilarToRecordOperation defines GET /api/record/{id}/similar
var SearchSimilarToRecordOperation = huma.Operation{
	Method:      http.MethodGet,
	Path:        "/api/record/{id}/similar",
	Metadata:    map[string]any{readOnlySafe: true},
	Summary:     "Find records whose photos resemble this record's photos",
	Description: `Compares every stored image embedding of the record against every other record's, scoring each record by its best pair. Responds 207 with no results while the record's photos are still being embedded.`,
}

func SearchSimilarToRecordHandler(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (output *RecordsOutput, err error) {
	_, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	rq := gorm.G[Record](db).Where("id = ?", input.ID)
	if userID != nil {
		rq = rq.Where("owner_id = ?", *userID)
	}
	records, err := rq.Preload("Artifacts", func(db gorm.PreloadBuilder) error {
		db.Select("id", "record_id")
		return nil
	}).Find(dbCtx)
	if err != nil {
		return
	}
	if len(records) == 0 {
		return nil, huma.Error404NotFound("record not found")
	}

	artifactRecordMap := map[uint]*uint{}
	for _, a := range records[0].Artifacts {
		artifactRecordMap[a.ID] = &records[0].ID
	}
	var dims uint
	if maxDims := effectiveMaxEmbeddingDimensions(user); maxDims != nil {
		dims = *maxDims
	}
	// Enqueues jobs for any photo not embedded yet.
	stored, partial, err := GetArtifactEmbeddings(ctx, artifactRecordMap, dims)
	if err != nil {
		return
	}
	// Without a configured cap, stored vectors may differ in length; use the most common.
	byDims := map[int][]Embeddings{}
	var queries []Embeddings
	for _, e := range stored {
		n := len(e.embedding)
		byDims[n] = append(byDims[n], e.embedding)
		if len(byDims[n]) > len(queries) {
			queries = byDims[n]
		}
	}

	_, imageModel, _, _ := effectiveInfinityConfig(user)
	results, err := recordsMatchingImages(userID, imageModel, queries, input.ID)
	if err != nil {
		return nil, huma.Error500InternalServerError("search failed", err)
	}
	status := http.StatusOK
	if partial {
		status = http.StatusMultiStatus
	}
	return &RecordsOutput{Status: status, Body: results}, nil
}
