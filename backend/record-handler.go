package backend

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"sort"
	"strconv"
	"strings"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/conditional"
	"gorm.io/gorm"
)

type ListRecordsInput struct {
	ID                  int     `query:"id" example:"1" doc:"Record ID; 0 = top-level (parent IS NULL); -1 = omitted (use global flag for all)" required:"false" default:"-1"`
	Global              bool    `query:"global" doc:"Return all records regardless of location" required:"false"`
	ChildrenDepth       int     `query:"childrenDepth" example:"2" doc:"Depth to search for children, negative values mean unlimited search" required:"false"`
	ParentDepth         int     `query:"parentDepth" example:"2" doc:"Depth to search for parents, negative values mean unlimited search" required:"false"`
	Search              string  `query:"search" example:"Lamp" doc:"String to search embeddings with" required:"false"`
	SearchImage         bool    `query:"searchImage" doc:"Use image embeddings in search" required:"false"`
	SearchTextEmbedded  bool    `query:"searchTextEmbedded" doc:"Use text embeddings in search" required:"false"`
	SearchTextSubstring bool    `query:"searchTextSubstring" doc:"Use substring matching in search" required:"false"`
	SearchSuggested     bool    `query:"searchSuggested" doc:"Use Ollama suggestion-derived text embeddings in search" required:"false"`
	MinImageScore       float64 `query:"minImageScore" doc:"Minimum image embedding score threshold" required:"false"`
	MinTextScore        float64 `query:"minTextScore" doc:"Minimum text score threshold" required:"false"`
}

type RecordOutput struct {
	Body Record
	ETag string `header:"ETag" yaml:"ETag"`
}

type RecordsOutput struct {
	Status int `yaml:"-"`
	Body   []Record
}

var GetRecordOperation = huma.Operation{
	Method: http.MethodGet,
	Path:   "/api/record/{id}",
}

func GetRecord(ctx context.Context, input *struct {
	conditional.Params
	ID uint `path:"id" example:"1" doc:"ID to get"`
}) (output *RecordOutput, err error) {
	// GetRecords treats ID 0 as the top level, not a record.
	if input.ID == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " 0")
		return
	}
	var records []Record
	records, _, err = GetRecords(ctx, &input.ID, nil, nil, nil, []struct {
		q string
		h func(db gorm.PreloadBuilder) error
	}{
		{
			q: "Artifacts",
			h: func(db gorm.PreloadBuilder) error {
				db.Select("id", "record_id")
				return nil
			},
		},
	}, nil)
	if err != nil {
		return
	}
	if len(records) == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(input.ID)))
		return
	}
	recordResp := records[0]
	output = &RecordOutput{Body: recordResp}

	jsonBytes, _ := json.Marshal(recordResp)
	etag := fmt.Sprintf(`"%x"`, sha256.Sum256(jsonBytes))
	output.ETag = etag
	return
}

var ListRecordsOperation = huma.Operation{
	Method: http.MethodGet,
	Path:   "/api/records",
}

func ListRecords(ctx context.Context, input *ListRecordsInput) (output *RecordsOutput, err error) {
	var records []Record
	s := NewRecordQuery(input.Search)
	search := &s
	s.SearchImages = input.SearchImage
	s.SearchTextEmbedded = input.SearchTextEmbedded
	s.SearchTextSubstring = input.SearchTextSubstring
	s.SearchSuggested = input.SearchSuggested
	s.ChildrenDepth = input.ChildrenDepth
	s.ParentDepth = input.ParentDepth
	if input.MinImageScore > 0 {
		s.MinTextToImageScore = input.MinImageScore
	}
	if input.MinTextScore > 0 {
		s.MinTextScore = input.MinTextScore
	}

	var ID *uint
	if !input.Global {
		if input.ID >= 0 {
			v := uint(input.ID)
			ID = &v
		} else {
			var zero uint = 0
			ID = &zero
		}
	}
	var childrenDepth, parentDepth *int
	if s.ChildrenDepth != 0 {
		childrenDepth = &s.ChildrenDepth
	}
	if s.ParentDepth != 0 {
		parentDepth = &s.ParentDepth
	}

	var partial bool
	records, partial, err = GetRecords(ctx, ID, childrenDepth, parentDepth, search, []struct {
		q string
		h func(db gorm.PreloadBuilder) error
	}{
		{q: "Artifacts", h: func(db gorm.PreloadBuilder) error { db.Select("id", "record_id"); return nil }},
	}, nil)
	if err != nil {
		return
	}
	status := http.StatusOK
	if partial {
		status = http.StatusMultiStatus
	}
	output = &RecordsOutput{Status: status, Body: records}
	return
}

var CreateRecordOperation = huma.Operation{
	Method: http.MethodPost,
	Path:   "/api/record",
}

func checkReferenceNumberAvailable(refNum string, ownerID *uint, excludeID *uint) error {
	var existing Record
	q := db.Where("reference_number = ?", refNum)
	if ownerID == nil {
		q = q.Where("owner_id IS NULL")
	} else {
		q = q.Where("owner_id = ?", *ownerID)
	}
	if excludeID != nil {
		q = q.Where("id != ?", *excludeID)
	}
	if err := q.First(&existing).Error; errors.Is(err, gorm.ErrRecordNotFound) {
		return nil
	} else if err != nil {
		return err
	}
	return huma.Error409Conflict("reference number is already in use")
}

func CreateRecord(ctx context.Context, input *struct {
	Body RecordInput
}) (output *RecordOutput, err error) {
	username, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}

	if input.Body.ReferenceNumber != nil {
		if err = checkReferenceNumberAvailable(*input.Body.ReferenceNumber, userID, nil); err != nil {
			return
		}
	}

	record, err := input.Body.Convert(userID)
	if err != nil {
		return
	}
	record.OwnerID = userID

	err = gorm.G[Record](db).Create(dbCtx, &record)
	if err != nil {
		return
	}

	// Auto-populate ReferenceNumber from the first scanned code on attached artifacts
	// when the caller didn't supply one.
	if record.ReferenceNumber == nil && len(record.Artifacts) > 0 {
		for _, a := range record.Artifacts {
			codes, codesErr := getScannedCodesForArtifact(a.ID)
			if codesErr == nil && len(codes) > 0 {
				if chkErr := checkReferenceNumberAvailable(codes[0].Value, userID, nil); chkErr == nil {
					record.ReferenceNumber = &codes[0].Value
					db.Model(&record).Update("reference_number", codes[0].Value)
				}
				break
			}
		}
	}

	textModel, _, _, _ := effectiveInfinityConfig(user)
	EnqueueEmbeddingJob(JobTypeRecord, record.ID, userID, username, textModel, "store", effectiveMaxEmbeddingDimensions(user))
	if len(record.Artifacts) > 1 {
		refreshRecordSuggestion(ctx, record.ID)
	}
	err = nil
	broadcastRecordChange(ctx)
	output = &RecordOutput{
		Body: record,
	}
	return
}

var UpdateRecordOperation = huma.Operation{
	Method: http.MethodPut,
	Path:   "/api/record/{id}",
}

func UpdateRecord(ctx context.Context, input *struct {
	ID   uint `path:"id"`
	Body RecordInput
}) (output *RecordOutput, err error) {
	username, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	if input.ID == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " 0")
		return
	}
	records, _, err := GetRecords(ctx, &input.ID, nil, nil, nil, []struct {
		q string
		h func(db gorm.PreloadBuilder) error
	}{
		{q: "Artifacts", h: func(db gorm.PreloadBuilder) error { db.Select("id", "record_id"); return nil }},
	}, nil)
	if err != nil {
		return
	}
	if len(records) == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(input.ID)))
		return
	}

	r := records[0]

	if input.Body.ReferenceNumber != nil {
		if err = checkReferenceNumberAvailable(*input.Body.ReferenceNumber, r.OwnerID, &r.ID); err != nil {
			return
		}
	}

	updated, err := input.Body.Convert(userID)
	if err != nil {
		return
	}
	if updated.ParentID != nil {
		if err = checkNoCycle(r.ID, *updated.ParentID); err != nil {
			return
		}
	}

	if updated.Artifacts != nil {
		r.Artifacts = updated.Artifacts
	}

	err = db.Model(&r).Updates(map[string]any{
		"quantity":                       updated.Quantity,
		"reference_number":               updated.ReferenceNumber,
		"title":                          updated.Title,
		"description":                    updated.Description,
		"parent_id":                      updated.ParentID,
		"exclude_from_suggestion_search": updated.ExcludeFromSuggestionSearch,
	}).Error
	if err != nil {
		return
	}

	textModel, _, _, _ := effectiveInfinityConfig(user)
	EnqueueEmbeddingJob(JobTypeRecord, r.ID, userID, username, textModel, "store", effectiveMaxEmbeddingDimensions(user))

	broadcastRecordChange(ctx)
	output = &RecordOutput{Body: r}
	return
}

var PatchRecordOperation = huma.Operation{
	Method: http.MethodPatch,
	Path:   "/api/record/{id}",
}

func PatchRecord(ctx context.Context, input *struct {
	ID   uint `path:"id"`
	Body RecordInput
}) (output *RecordOutput, err error) {
	_, _, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	if input.ID == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " 0")
		return
	}
	records, _, err := GetRecords(ctx, &input.ID, nil, nil, nil, []struct {
		q string
		h func(db gorm.PreloadBuilder) error
	}{
		{q: "Artifacts", h: func(db gorm.PreloadBuilder) error { db.Select("id", "record_id"); return nil }},
	}, nil)
	if err != nil {
		return
	}

	if len(records) == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(input.ID)))
		return
	}

	r := records[0]

	// Validate reference number if provided
	if input.Body.ReferenceNumber != nil {
		if err = checkReferenceNumberAvailable(*input.Body.ReferenceNumber, r.OwnerID, &r.ID); err != nil {
			return
		}
	}

	updates := make(map[string]any)

	// Only update non-nil fields
	if input.Body.Quantity != nil {
		updates["quantity"] = *input.Body.Quantity
	}
	if input.Body.ReferenceNumber != nil {
		updates["reference_number"] = *input.Body.ReferenceNumber
	}
	if input.Body.Title != nil {
		updates["title"] = *input.Body.Title
	}
	if input.Body.Description != nil {
		updates["description"] = *input.Body.Description
	}
	if input.Body.ParentID != nil {
		if *input.Body.ParentID == 0 {
			updates["parent_id"] = nil
		} else {
			if err = checkParentExists(*input.Body.ParentID, userID); err != nil {
				return
			}
			if err = checkNoCycle(r.ID, *input.Body.ParentID); err != nil {
				return
			}
			updates["parent_id"] = *input.Body.ParentID
		}
	}
	if input.Body.ExcludeFromSuggestionSearch != nil {
		updates["exclude_from_suggestion_search"] = *input.Body.ExcludeFromSuggestionSearch
	}

	// Update Artifacts if provided
	if len(input.Body.Artifacts) > 0 {
		var artifacts []*Artifact
		for _, artifactID := range input.Body.Artifacts {
			var foundArtifact Artifact
			foundArtifact, err = GetOwnedArtifactFromDB(userID, *artifactID)
			if err != nil {
				return
			}
			artifacts = append(artifacts, &foundArtifact)
		}
		// Persist artifacts to database
		err = db.Model(&r).Association("Artifacts").Replace(artifacts)
		if err != nil {
			return
		}
		r.Artifacts = artifacts
		refreshRecordSuggestion(ctx, r.ID)
	}

	// Perform the partial update
	if len(updates) > 0 {
		err = db.Model(&r).Updates(updates).Error
		if err != nil {
			return
		}
	}

	// Re-fetch the record with all associations after updates
	records, _, err = GetRecords(ctx, &input.ID, nil, nil, nil, []struct {
		q string
		h func(db gorm.PreloadBuilder) error
	}{
		{q: "Artifacts", h: func(db gorm.PreloadBuilder) error { db.Select("id", "record_id"); return nil }},
	}, nil)
	if err != nil {
		return
	}

	if len(records) == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(input.ID)))
		return
	}

	r = records[0]

	// Notify embedding service if text fields were updated
	if updates["title"] != nil || updates["description"] != nil || updates["reference_number"] != nil {
		var username string
		var user *User
		var userID *uint
		username, user, userID, err = UserFromContext(ctx)
		if err != nil {
			return
		}
		textModel, _, _, _ := effectiveInfinityConfig(user)

		EnqueueEmbeddingJob(JobTypeRecord, r.ID, userID, username, textModel, "store", effectiveMaxEmbeddingDimensions(user))
	}

	broadcastRecordChange(ctx)
	output = &RecordOutput{Body: r}
	return
}

var GetNextReferenceNumberOperation = huma.Operation{
	Method: http.MethodGet,
	Path:   "/api/records/nextref",
}

func GetNextReferenceNumber(ctx context.Context, input *struct {
	ExcludeIDs []uint `query:"excludeIDs"`
}) (output *UIntOutput, err error) {
	username := UsernameFromContext(ctx)
	var userID *uint
	if username != "" {
		var user User
		if user, err = loadUser(username); err != nil {
			return
		}
		userID = &user.ID
	}

	var refs []string
	q := db.Model(&Record{}).Where("reference_number NOT NULL")
	if len(input.ExcludeIDs) > 0 {
		q = q.Not("id IN ?", input.ExcludeIDs)
	}
	q = q.Order("CAST(reference_number AS unsigned)")
	if userID != nil {
		q = q.Where("owner_id = ?", userID)
	}
	if tx := q.Pluck("reference_number", &refs); tx.Error != nil {
		err = tx.Error
		return
	}

	nums := []int{}

	for _, ref := range refs {
		v, err := strconv.Atoi(strings.TrimSpace(ref))
		if err == nil {
			nums = append(nums, v)
		}
	}

	if len(nums) == 0 {
		output = &UIntOutput{Body: 1}
		return
	}

	sort.Ints(nums)

	low := 1
	for _, n := range nums {
		if n == low {
			low++
		} else if n > low {
			break
		}
	}

	output = &UIntOutput{Body: uint(low)}
	return
}

var DeleteRecordOperation = huma.Operation{
	Method: http.MethodDelete,
	Path:   "/api/record/{id}",
}

func DeleteRecord(ctx context.Context, input *struct {
	ID uint `path:"id" example:"1" doc:"ID to delete"`
}) (output *EmptyOutput, err error) {
	username := UsernameFromContext(ctx)
	chain := gorm.G[Record](db).Where("id = ?", input.ID)
	var user User
	if username != "" {
		user, err = loadUser(username)
		if err != nil {
			return
		}
		chain = chain.Where("owner_id = ?", user.ID)
	}

	records, err := chain.Find(dbCtx)
	if err != nil {
		return
	}
	if len(records) == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(input.ID)))
		return
	} else if len(records) > 1 {
		err = huma.Error500InternalServerError(errorMoreRecordsThanExpected)
		return
	}

	newParentID := records[0].ParentID

	// Children inherit parentID if available
	q := gorm.G[Record](db).Where("parent_id = ?", input.ID)
	if username != "" {
		q = q.Where("owner_id = ?", user.ID)
	}
	_, err = q.Update(dbCtx, "parent_id", newParentID)
	if err != nil {
		return
	}

	aq := gorm.G[Artifact](db).Where("record_id = ?", input.ID)
	if username != "" {
		aq = aq.Where("owner_id = ?", user.ID)
	}
	owned, err := aq.Find(dbCtx)
	if err != nil {
		return
	}
	for _, a := range owned {
		if err = DeleteArtifactFromDB(ctx, a.ID); err != nil {
			return
		}
	}
	if err = db.Unscoped().Where("record_id = ?", input.ID).Delete(&Embedding{}).Error; err != nil {
		return
	}
	if err = db.Unscoped().Where("job_type = ? AND target_id = ? AND status IN ?", JobTypeRecord, input.ID, []string{JobStatusPending, JobStatusFailed}).Delete(&EmbeddingJob{}).Error; err != nil {
		return
	}

	if err = db.Unscoped().Where("record_id = ?", input.ID).Delete(&ContentsName{}).Error; err != nil {
		return
	}
	if err = db.Where("record_id = ? AND status IN ?", input.ID, []string{JobStatusPending, JobStatusFailed}).Delete(&SuggestionJob{}).Error; err != nil {
		return
	}

	tx := db.Unscoped().Where("id = ?", input.ID).Delete(&Record{})
	if tx.Error != nil {
		err = tx.Error
		return
	}
	if tx.RowsAffected == 0 {
		err = huma.Error404NotFound(errorRecordNotFound + " " + strconv.Itoa(int(input.ID)))
		return
	}
	broadcastRecordChange(ctx)
	output = &EmptyOutput{}
	return
}

// broadcastRecordChange tells the caller's other open clients to reload.
func broadcastRecordChange(ctx context.Context) {
	BroadcastToUser(UsernameFromContext(ctx), "update")
}

var ResetStoreOperation = huma.Operation{
	Method:      http.MethodPost,
	Path:        "/api/reset",
	OperationID: "reset-store",
	Summary:     "Delete all records and artifacts owned by the current user",
}

func ResetStore(ctx context.Context, _ *struct{}) (output *EmptyOutput, err error) {
	_, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}

	var ownerFilter string
	var ownerArgs []any
	if user != nil {
		ownerFilter = "owner_id = ?"
		ownerArgs = []any{userID}
	} else {
		ownerFilter = "owner_id IS NULL"
	}

	if err = db.Unscoped().Where(ownerFilter, ownerArgs...).Delete(&Artifact{}).Error; err != nil {
		return
	}
	if err = db.Unscoped().Where(ownerFilter, ownerArgs...).Delete(&Record{}).Error; err != nil {
		return
	}

	broadcastRecordChange(ctx)
	output = &EmptyOutput{}
	return
}

var FlushStaleEmbeddingsOperation = huma.Operation{
	Method: http.MethodPost,
	Path:   "/api/embeddings/flush",
}

func FlushStaleEmbeddings(ctx context.Context, _ *struct{}) (output *struct {
	Body struct {
		RecordsFlushed   int64 `json:"recordsFlushed"`
		ArtifactsFlushed int64 `json:"artifactsFlushed"`
	}
}, err error) {
	stale := "embed_model != ? AND embed_model != ?"

	recordsFlushed, err := gorm.G[Embedding](db).Where("record_id IS NOT NULL AND "+stale, infinityTextModel, infinityImageModel).Delete(dbCtx)
	if err != nil {
		return
	}
	artifactsFlushed, err := gorm.G[Embedding](db).Where("artifact_id IS NOT NULL AND "+stale, infinityTextModel, infinityImageModel).Delete(dbCtx)
	if err != nil {
		return
	}

	output = &struct {
		Body struct {
			RecordsFlushed   int64 `json:"recordsFlushed"`
			ArtifactsFlushed int64 `json:"artifactsFlushed"`
		}
	}{Body: struct {
		RecordsFlushed   int64 `json:"recordsFlushed"`
		ArtifactsFlushed int64 `json:"artifactsFlushed"`
	}{
		RecordsFlushed:   int64(recordsFlushed),
		ArtifactsFlushed: int64(artifactsFlushed),
	}}
	return
}

var VisualizeGraphRecordsOperation = huma.Operation{
	Method: http.MethodGet,
	Path:   "/api/records/visualize",
}

func VisualizeGraphRecords(ctx context.Context, input *ListRecordsInput) (output *BytesOutput, err error) {

	var graph string
	var visID uint
	if input.ID > 0 {
		visID = uint(input.ID)
	}
	graph, err = GetRecordsGraphFriendlyNative(ctx, visID, input.ChildrenDepth, input.ParentDepth)
	if err != nil {
		return
	}

	output = &BytesOutput{ContentType: "text/html",
		Body: []byte(graph),
	}
	return
}
