package backend

import (
	"context"
	"errors"
	"net/http"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"gorm.io/gorm"
)

// --- GET /api/artifact/{id}/suggestion ---

var GetArtifactSuggestionOperation = huma.Operation{
	Method:        http.MethodGet,
	Path:          "/api/artifact/{id}/suggestion",
	DefaultStatus: http.StatusOK,
	OperationID:   "get-artifact-suggestion",
}

type ArtifactSuggestionBody struct {
	// "ready", "pending", "stale" (being replaced), "failed" or "none" (nothing to go by)
	Status      string `json:"status"`
	Error       string `json:"error,omitempty"`
	Name        string `json:"name,omitempty"`
	Description string `json:"description,omitempty"`
	Quantity    *uint  `json:"quantity,omitempty"`
	OllamaModel string `json:"ollamaModel,omitempty"`
}

type artifactSuggestionOutput struct{ Body ArtifactSuggestionBody }

func GetArtifactSuggestionHandler(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (*artifactSuggestionOutput, error) {
	username, user, userID, _ := UserFromContext(ctx)
	_, ollamaModel, currentPrompt, _, _ := effectiveOllamaConfig(user)
	textModel, _, _, _ := effectiveInfinityConfig(user)

	image, err := suggestibleArtifact(input.ID)
	if err != nil {
		return nil, err
	}
	if !image {
		// Its jobs do nothing, so asking for one would go on for ever.
		return &artifactSuggestionOutput{Body: ArtifactSuggestionBody{Status: "none"}}, nil
	}

	s, err := GetArtifactSuggestion(input.ID, ollamaModel)
	if err != nil {
		return nil, err
	}
	var body ArtifactSuggestionBody
	current, embedded := false, true
	if s != nil {
		_, _, setHash, photosErr := suggestionPhotos(input.ID)
		if photosErr != nil {
			return nil, photosErr
		}
		current = s.PromptHash == suggestionPromptHash(currentPrompt) && s.PhotoSetHash == setHash
		body = ArtifactSuggestionBody{
			Name:        s.Name,
			Description: s.Description,
			Quantity:    s.Quantity,
			OllamaModel: s.OllamaModel,
		}
		// An empty suggestion has nothing to embed.
		if s.Name != "" || s.Description != "" {
			var n int64
			if err = db.Model(&Embedding{}).
				Where("artifact_id = ? AND embed_model = ?", input.ID, textModel).
				Count(&n).Error; err != nil {
				return nil, err
			}
			embedded = n > 0
		}
	}
	if current && embedded {
		body.Status = "ready"
		return &artifactSuggestionOutput{Body: body}, nil
	}

	job, err := latestSuggestionJob(input.ID, ollamaModel)
	if err != nil {
		return nil, err
	}
	if job != nil && job.Status == JobStatusFailed {
		if job.RetryCount >= maxSuggestionRetries && time.Since(job.UpdatedAt) < suggestionFailureRest {
			if current {
				// Only indexing it for search failed.
				body.Status = "ready"
			} else {
				body.Status, body.Error = "failed", job.ErrorMsg
			}
			return &artifactSuggestionOutput{Body: body}, nil
		}
		// Otherwise retryFailedSuggestionJobs gets to it.
		if job.RetryCount >= maxSuggestionRetries {
			err = restartSuggestionJob(input.ID, userID, username, ollamaModel)
		}
	} else {
		EnqueueSuggestionJob(input.ID, userID, username, ollamaModel, "request")
	}
	if err != nil {
		return nil, err
	}
	status := "stale"
	if s == nil {
		status = "pending"
	}
	return &artifactSuggestionOutput{Body: ArtifactSuggestionBody{Status: status}}, nil
}

// --- POST /api/artifact/{id}/suggestion ---

var RetryArtifactSuggestionOperation = huma.Operation{
	Method:        http.MethodPost,
	Path:          "/api/artifact/{id}/suggestion",
	DefaultStatus: http.StatusAccepted,
	OperationID:   "retry-artifact-suggestion",
	Summary:       "Ask again for a suggestion that failed",
}

func RetryArtifactSuggestion(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (*struct{}, error) {
	username, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return nil, err
	}
	image, err := suggestibleArtifact(input.ID)
	if err != nil {
		return nil, err
	}
	if !image {
		return nil, huma.Error422UnprocessableEntity("not a photo")
	}
	_, ollamaModel, _, _, _ := effectiveOllamaConfig(user)
	return nil, restartSuggestionJob(input.ID, userID, username, ollamaModel)
}

// suggestibleArtifact tells whether the artifact is a photo, the only kind suggestions are made from.
func suggestibleArtifact(id uint) (bool, error) {
	var a Artifact
	err := db.Select("id", "content_type", "original_filename").First(&a, id).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return false, huma.Error404NotFound("artifact not found")
	}
	if err != nil {
		return false, err
	}
	iface, err := a.GetInterface()
	if err != nil {
		return false, nil
	}
	_, ok := iface.(*Image)
	return ok, nil
}

// --- Suggestion jobs ---

type SuggestionJobInfo struct {
	ID          uint      `json:"id"`
	ArtifactID  uint      `json:"artifactID" doc:"0 when naming a record from what is in it"`
	RecordID    *uint     `json:"recordID,omitempty"`
	OllamaModel string    `json:"ollamaModel"`
	Username    string    `json:"username"`
	Status      string    `json:"status"`
	ErrorMsg    string    `json:"errorMsg,omitempty"`
	RetryCount  int       `json:"retryCount"`
	Source      string    `json:"source"`
	DurationMs  *int64    `json:"durationMs,omitempty"`
	CreatedAt   time.Time `json:"createdAt"`
	UpdatedAt   time.Time `json:"updatedAt"`
}

type SuggestionJobsPage struct {
	Jobs  []SuggestionJobInfo `json:"jobs"`
	Total int64               `json:"total"`
}

var ListSuggestionJobsOperation = huma.Operation{
	Method:        http.MethodGet,
	Path:          "/api/suggestions/jobs",
	DefaultStatus: http.StatusOK,
	OperationID:   "list-suggestion-jobs",
}

func ListSuggestionJobs(ctx context.Context, input *struct {
	All    bool   `query:"all" required:"false"`
	Status string `query:"status" required:"false"`
	Limit  int    `query:"limit" required:"false" default:"50"`
	Offset int    `query:"offset" required:"false" default:"0"`
}) (output *struct{ Body SuggestionJobsPage }, err error) {
	username := UsernameFromContext(ctx)
	uc, _ := loadUser(username)

	showAll := input.All && uc.IsAdmin

	q := db.Model(&SuggestionJob{})
	if !showAll && username != "" && uc.ID > 0 {
		q = q.Where("owner_id = ?", uc.ID)
	}
	if input.Status != "" {
		q = q.Where("status = ?", input.Status)
	}

	var total int64
	if err = q.Count(&total).Error; err != nil {
		return
	}

	var jobs []SuggestionJob
	order := "CASE status WHEN 'processing' THEN 0 WHEN 'pending' THEN 1 WHEN 'failed' THEN 2 ELSE 3 END, created_at DESC"
	if err = q.Order(order).Limit(input.Limit).Offset(input.Offset).Find(&jobs).Error; err != nil {
		return
	}

	// Resolve artifact → record mappings in one query.
	artifactIDs := make([]uint, len(jobs))
	for i, j := range jobs {
		artifactIDs[i] = j.ArtifactID
	}
	type artRecord struct {
		ID       uint
		RecordID *uint
	}
	var arts []artRecord
	db.Model(&Artifact{}).Select("id, record_id").Where("id IN ?", artifactIDs).Scan(&arts)
	recordByArtifact := make(map[uint]*uint, len(arts))
	for _, a := range arts {
		recordByArtifact[a.ID] = a.RecordID
	}

	infos := make([]SuggestionJobInfo, len(jobs))
	for i, j := range jobs {
		recordID := recordByArtifact[j.ArtifactID]
		if j.RecordID != 0 {
			recordID = &j.RecordID
		}
		infos[i] = SuggestionJobInfo{
			ID:          j.ID,
			ArtifactID:  j.ArtifactID,
			RecordID:    recordID,
			OllamaModel: j.OllamaModel,
			Username:    j.Username,
			Status:      j.Status,
			ErrorMsg:    j.ErrorMsg,
			RetryCount:  j.RetryCount,
			Source:      j.Source,
			DurationMs:  j.DurationMs,
			CreatedAt:   j.CreatedAt,
			UpdatedAt:   j.UpdatedAt,
		}
	}
	output = &struct{ Body SuggestionJobsPage }{Body: SuggestionJobsPage{Jobs: infos, Total: total}}
	return
}

var ResetStuckSuggestionJobsOperation = huma.Operation{
	Method:        http.MethodPost,
	Path:          "/api/suggestions/jobs/reset",
	DefaultStatus: http.StatusNoContent,
	OperationID:   "reset-stuck-suggestion-jobs",
}

func ResetStuckSuggestionJobs(ctx context.Context, _ *struct{}) (*struct{}, error) {
	if err := requireAdmin(ctx); err != nil {
		return nil, err
	}
	var jobs []SuggestionJob
	if err := db.Where("status = ?", JobStatusProcessing).Find(&jobs).Error; err != nil {
		return nil, err
	}
	for _, j := range jobs {
		if _, active := activeSuggestionJobs.Load(j.ID); !active {
			db.Model(&j).Update("status", JobStatusPending)
		}
	}
	return nil, nil
}

var DeletePendingSuggestionJobsOperation = huma.Operation{
	Method:        http.MethodDelete,
	Path:          "/api/suggestions/jobs",
	DefaultStatus: http.StatusNoContent,
	OperationID:   "delete-pending-suggestion-jobs",
}

func DeletePendingSuggestionJobs(ctx context.Context, input *struct {
	All    bool   `query:"all" required:"false"`
	Status string `query:"status" required:"false" default:"pending"`
}) (*struct{}, error) {
	username := UsernameFromContext(ctx)
	uc, _ := loadUser(username)

	status := input.Status
	if status == "" {
		status = JobStatusPending
	}

	q := db.Where("status = ?", status)
	if !(input.All && uc.IsAdmin) {
		q = q.Where("owner_id = ?", uc.ID)
	}
	return nil, q.Delete(&SuggestionJob{}).Error
}

var DeleteSuggestionJobOperation = huma.Operation{
	Method:        http.MethodDelete,
	Path:          "/api/suggestions/jobs/{id}",
	DefaultStatus: http.StatusNoContent,
	OperationID:   "delete-suggestion-job",
}

func DeleteSuggestionJob(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (*struct{}, error) {
	username := UsernameFromContext(ctx)
	uc, _ := loadUser(username)

	q := db.Where("id = ? AND status = ?", input.ID, JobStatusPending)
	if !uc.IsAdmin {
		q = q.Where("owner_id = ?", uc.ID)
	}

	result := q.Delete(&SuggestionJob{})
	if result.Error != nil {
		return nil, result.Error
	}
	if result.RowsAffected == 0 {
		return nil, huma.Error404NotFound("job not found or not deletable")
	}
	return nil, nil
}
