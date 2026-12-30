package backend

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"gorm.io/gorm"
)

// ContentsName is the AI's name for a record, made from what is directly in it.
type ContentsName struct {
	Model
	RecordID    uint   `gorm:"not null;uniqueIndex:idx_contents_name"`
	OllamaModel string `gorm:"not null;uniqueIndex:idx_contents_name"`
	// Of the prompt and the contents it was made from.
	Hash string `gorm:"not null"`
	Name string
}

// contentsNameGeneration does for contents names what suggestionGeneration does for photos.
const contentsNameGeneration = "1"

const maxContentsLine = 100

// contentsNamer names records as one user has it set up.
type contentsNamer struct {
	model, prompt, username string
	ownerID                 *uint
	maxRunes                int
	// Queues nothing.
	dry bool
}

func newContentsNamer(ctx context.Context) (n contentsNamer, err error) {
	username, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	_, model, _, numCtx, _ := effectiveOllamaConfig(user)
	// A token is about 4 characters, and the prompt and the answer need room too.
	return contentsNamer{model: model, prompt: effectiveContentsPrompt(user), username: username, ownerID: userID, maxRunes: numCtx * 2}, nil
}

func effectiveContentsPrompt(user *User) string {
	if user != nil && user.OllamaContentsPrompt != nil && *user.OllamaContentsPrompt != "" {
		return *user.OllamaContentsPrompt
	}
	if cfg, err := loadGlobalConfig(); err == nil && cfg.OllamaContentsPrompt != "" {
		return cfg.OllamaContentsPrompt
	}
	return ollamaContentsPrompt
}

func (n contentsNamer) hash(contents string) string {
	return InputHash(contentsNameGeneration + "\x00" + n.prompt + "\x00" + contents)
}

func isBlank(s *string) bool { return s == nil || strings.TrimSpace(*s) == "" }

// takesContentsName tells whether the AI's name stands in for one the record lacks.
func takesContentsName(r Record) bool {
	return isBlank(r.Title) && !r.ExcludeFromSuggestionSearch
}

type contents struct {
	// One thing per line.
	list string
	// The name of everything there is, if the same. The AI would only embellish it.
	only string
	// The AI's names for some of it are still on their way.
	waiting bool
}

// contents is of what is directly in the record. Untitled things go by the AI's name for them,
// which this queues if need be.
func (n contentsNamer) contents(recordID uint, depth int) (c contents, err error) {
	if depth > maxSearchDepth {
		return
	}
	var children []Record
	if err = db.Where("parent_id = ?", recordID).Order("id").Find(&children).Error; err != nil {
		return
	}
	var lines []string
	count := map[string]int{}
	for _, child := range children {
		name, childWaiting, nameErr := n.childName(child, depth)
		if nameErr != nil {
			return c, nameErr
		}
		c.waiting = c.waiting || childWaiting
		// Runs of spaces and line breaks would pass for more things.
		name = strings.Join(strings.Fields(name), " ")
		if runes := []rune(name); len(runes) > maxContentsLine {
			name = string(runes[:maxContentsLine])
		}
		if name == "" {
			continue
		}
		if count[name]++; count[name] == 1 {
			lines = append(lines, name)
		}
	}
	if len(lines) == 1 {
		c.only = lines[0]
	}
	var b strings.Builder
	left := n.maxRunes
	for _, name := range lines {
		line := "- " + name
		if count[name] > 1 {
			line += fmt.Sprintf(" (x%d)", count[name])
		}
		if left -= len([]rune(line)) + 1; left < 0 {
			break
		}
		b.WriteString(line + "\n")
	}
	c.list = strings.TrimSuffix(b.String(), "\n")
	return c, nil
}

// childName is "" if there is nothing to go by. A bare reference number says nothing.
func (n contentsNamer) childName(r Record, depth int) (name string, waiting bool, err error) {
	if !isBlank(r.Title) {
		return *r.Title, false, nil
	}
	if takesContentsName(r) {
		s, stateErr := n.state(r.ID, depth+1)
		if stateErr != nil {
			return "", false, stateErr
		}
		waiting = s.Status == "pending" || s.Status == "stale"
		if s.Name != "" || waiting {
			return s.Name, waiting, nil
		}
	}
	if !isBlank(r.Description) {
		return *r.Description, false, nil
	}
	if r.ExcludeFromSuggestionSearch {
		return "", false, nil
	}
	photos := db.Model(&Artifact{}).Select("id").Where("record_id = ?", r.ID)
	var jobs int64
	if err = db.Model(&SuggestionJob{}).
		Where("artifact_id IN (?) AND ollama_model = ? AND status IN ?", photos, n.model, []string{JobStatusPending, JobStatusProcessing}).
		Count(&jobs).Error; err != nil {
		return
	}
	var found []ArtifactSuggestion
	if err = db.Select("name").Where("artifact_id IN (?) AND ollama_model = ? AND name != ''", photos, n.model).
		Order("artifact_id").Limit(1).Find(&found).Error; err != nil {
		return
	}
	if len(found) > 0 {
		name = found[0].Name
	}
	return name, jobs > 0, nil
}

// state is how the record's name is coming along, having queued it if it is missing or out of date
// and nothing it is made from is still on its way. That leaves the innermost to go first;
// nameContainersOf goes on from there.
func (n contentsNamer) state(recordID uint, depth int) (body ArtifactSuggestionBody, err error) {
	c, err := n.contents(recordID, depth)
	if err != nil {
		return
	}
	if c.list == "" && !c.waiting {
		body.Status = "none"
		return
	}
	if c.only != "" && !c.waiting {
		body.Status, body.Name = "ready", c.only
		return
	}
	var stored []ContentsName
	if err = db.Where("record_id = ? AND ollama_model = ?", recordID, n.model).Limit(1).Find(&stored).Error; err != nil {
		return
	}
	body.OllamaModel = n.model
	body.Status = "pending"
	if len(stored) > 0 {
		body.Name = stored[0].Name
		body.Status = "stale"
	}
	if c.waiting {
		return
	}
	if len(stored) > 0 && stored[0].Hash == n.hash(c.list) {
		body.Status = "ready"
		return
	}
	target := SuggestionJob{RecordID: recordID, OllamaModel: n.model}
	job, err := latestJobLike(target)
	if err != nil {
		return
	}
	if job != nil && job.Status == JobStatusFailed {
		if job.RetryCount < maxSuggestionRetries {
			return
		}
		if time.Since(job.UpdatedAt) < suggestionFailureRest {
			body.Status, body.Error = "failed", job.ErrorMsg
			return
		}
	}
	if n.dry {
		return
	}
	if err = deleteFailedJobsLike(target); err != nil {
		return
	}
	target.OwnerID, target.Username, target.Source = n.ownerID, n.username, "contents"
	enqueueSuggestion(target)
	return
}

// make has the AI name the record, unless it has a current name or has to wait for one inside it.
func (n contentsNamer) make(recordID uint, address string, numCtx int) error {
	c, err := n.contents(recordID, 0)
	if err != nil || c.waiting || c.only != "" || c.list == "" {
		return err
	}
	hash := n.hash(c.list)
	var stored ContentsName
	err = db.Where("record_id = ? AND ollama_model = ?", recordID, n.model).First(&stored).Error
	if err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
		return err
	}
	if err == nil && stored.Hash == hash {
		return nil
	}
	answer, err := askOllama(address, n.model, n.prompt+"\n\nContents:\n"+c.list, numCtx, map[string]any{
		"type":       "object",
		"properties": map[string]any{"name": map[string]any{"type": "string"}},
		"required":   []string{"name"},
	})
	if err != nil {
		return err
	}
	var made struct {
		Name string `json:"name"`
	}
	if err = json.Unmarshal([]byte(answer), &made); err != nil {
		return errors.New("ollama returned non-JSON response: " + answer)
	}
	stored.RecordID, stored.OllamaModel, stored.Hash = recordID, n.model, hash
	stored.Name = strings.TrimSpace(made.Name)
	return db.Save(&stored).Error
}

// nameContainersOf has the containers of what a job was about named anew if that changed what they hold.
func nameContainersOf(ctx context.Context, job SuggestionJob) error {
	n, err := newContentsNamer(ctx)
	if err != nil {
		return err
	}
	id := job.RecordID
	if id == 0 {
		var ids []uint
		if err = db.Model(&Artifact{}).Where("id = ? AND record_id IS NOT NULL", job.ArtifactID).Pluck("record_id", &ids).Error; err != nil || len(ids) == 0 {
			return err
		}
		id = ids[0]
	}
	for range maxSearchDepth {
		var found []Record
		if err = db.Where("id = ?", id).Limit(1).Find(&found).Error; err != nil {
			return err
		}
		// Only through an AI's name does what is inside matter further out.
		if len(found) == 0 || !takesContentsName(found[0]) || found[0].ParentID == nil {
			return nil
		}
		id = *found[0].ParentID
		var parent []Record
		if err = db.Where("id = ?", id).Limit(1).Find(&parent).Error; err != nil {
			return err
		}
		if len(parent) == 0 || !takesContentsName(parent[0]) {
			return nil
		}
		s, stateErr := n.state(id, 0)
		if stateErr != nil || s.Status == "pending" || s.Status == "stale" {
			return stateErr
		}
		// Clients may have been told it was waiting.
		broadcastSuggestionProgress(SuggestionJob{RecordID: id, Username: n.username})
	}
	return nil
}

// --- /api/record/{id}/suggestion ---

var GetContentsNameOperation = huma.Operation{
	Method:      http.MethodGet,
	Path:        "/api/record/{id}/suggestion",
	OperationID: "get-contents-name",
	Summary:     "The AI's name for a record, from what is in it",
}

func GetContentsName(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (*artifactSuggestionOutput, error) {
	n, err := newContentsNamer(ctx)
	if err != nil {
		return nil, err
	}
	if err = checkParentExists(input.ID, n.ownerID); err != nil {
		return nil, err
	}
	body, err := n.state(input.ID, 0)
	return &artifactSuggestionOutput{Body: body}, err
}

var RetryContentsNameOperation = huma.Operation{
	Method:        http.MethodPost,
	Path:          "/api/record/{id}/suggestion",
	DefaultStatus: http.StatusAccepted,
	OperationID:   "retry-contents-name",
	Summary:       "Ask again for a name that failed",
}

func RetryContentsName(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (*struct{}, error) {
	n, err := newContentsNamer(ctx)
	if err != nil {
		return nil, err
	}
	if err = checkParentExists(input.ID, n.ownerID); err != nil {
		return nil, err
	}
	if err = deleteFailedJobsLike(SuggestionJob{RecordID: input.ID, OllamaModel: n.model}); err != nil {
		return nil, err
	}
	_, err = n.state(input.ID, 0)
	return nil, err
}

// --- Backfill ---

// untitledContainers is by their owners' usernames.
func untitledContainers() (map[string][]uint, error) {
	var rows []struct {
		ID       uint
		Username string
	}
	err := db.Model(&Record{}).Select("records.id, COALESCE(users.username, '') AS username").
		Joins("LEFT JOIN users ON users.id = records.owner_id").
		Where("TRIM(COALESCE(records.title, '')) = '' AND NOT COALESCE(records.exclude_from_suggestion_search, 0)").
		Where("records.id IN (SELECT parent_id FROM records WHERE parent_id IS NOT NULL AND deleted_at IS NULL)").
		Order("records.id").Scan(&rows).Error
	out := map[string][]uint{}
	for _, r := range rows {
		out[r.Username] = append(out[r.Username], r.ID)
	}
	return out, err
}

func backfillContentsNames() error {
	_, err := missingContentsNames(false)
	return err
}

// missingContentsNames counts the untitled containers without a current name, and has them made unless dry.
func missingContentsNames(dry bool) (missing int64, err error) {
	containers, err := untitledContainers()
	if err != nil {
		return
	}
	for username, ids := range containers {
		n, namerErr := newContentsNamer(context.WithValue(dbCtx, usernameContextKey, username))
		if namerErr != nil {
			return 0, namerErr
		}
		if n.model == "" {
			continue
		}
		n.dry = dry
		for _, id := range ids {
			s, stateErr := n.state(id, 0)
			if stateErr != nil {
				return 0, stateErr
			}
			if s.Status != "ready" && s.Status != "none" {
				missing++
			}
		}
	}
	return
}
