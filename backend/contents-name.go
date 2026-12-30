package backend

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"gorm.io/gorm"
)

// ContentsName is the AI's name for a record, made from what is in it.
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

type contents struct {
	// One thing per line.
	list string
	// The name of everything there is, if the same. The AI would only embellish it.
	only string
	// The AI's names for some photos in it are still on their way.
	waiting bool
}

// contents is of everything in the record at any depth, nearest first. An untitled box is left out in
// favour of what is in it: the AI's name for it would only blur that.
func (n contentsNamer) contents(recordID uint) (c contents, err error) {
	var lines []string
	count := map[string]int{}
	seen := map[uint]bool{recordID: true}
	for parents := []uint{recordID}; len(parents) > 0; {
		var level []Record
		if err = db.Where("parent_id IN ?", parents).Order("id").Find(&level).Error; err != nil {
			return
		}
		level = slices.DeleteFunc(level, func(r Record) bool { return seen[r.ID] })
		parents = nil
		for _, r := range level {
			seen[r.ID] = true
			parents = append(parents, r.ID)
		}
		var full []uint
		if err = db.Model(&Record{}).Distinct("parent_id").Where("parent_id IN ?", parents).Pluck("parent_id", &full).Error; err != nil {
			return
		}
		photoNames, waiting, photoErr := n.photoNames(parents)
		if photoErr != nil {
			return c, photoErr
		}
		for _, r := range level {
			var name string
			switch {
			case !isBlank(r.Title):
				name = *r.Title
			case slices.Contains(full, r.ID):
			case !isBlank(r.Description):
				name = *r.Description
			case !r.ExcludeFromSuggestionSearch:
				name = photoNames[r.ID]
				c.waiting = c.waiting || waiting[r.ID]
			}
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
	}
	if len(lines) == 1 {
		c.only = lines[0]
	}
	size := 0
	for i, name := range lines {
		lines[i] = "- " + name
		if count[name] > 1 {
			lines[i] += fmt.Sprintf(" (x%d)", count[name])
		}
		size += len([]rune(lines[i])) + 1
	}
	// What doesn't fit is left out evenly, so that no box in it goes unheard.
	var b strings.Builder
	used := 0
	for i, line := range lines {
		length := len([]rune(line)) + 1
		if size > n.maxRunes && used+length > n.maxRunes*(i+1)/len(lines) {
			continue
		}
		used += length
		b.WriteString(line + "\n")
	}
	c.list = strings.TrimSuffix(b.String(), "\n")
	return c, nil
}

// photoNames has the AI's names from the records' photos, and which are being made.
func (n contentsNamer) photoNames(recordIDs []uint) (names map[uint]string, waiting map[uint]bool, err error) {
	names, waiting = map[uint]string{}, map[uint]bool{}
	var found []struct {
		RecordID uint
		Name     string
	}
	if err = db.Model(&ArtifactSuggestion{}).Select("artifacts.record_id, artifact_suggestions.name").
		Joins("JOIN artifacts ON artifacts.id = artifact_suggestions.artifact_id AND artifacts.deleted_at IS NULL").
		Where("artifacts.record_id IN ? AND ollama_model = ? AND name != ''", recordIDs, n.model).
		Order("artifacts.id DESC").Scan(&found).Error; err != nil {
		return
	}
	for _, f := range found {
		names[f.RecordID] = f.Name
	}
	var busy []uint
	err = db.Model(&Artifact{}).Where("record_id IN ?", recordIDs).
		Where("id IN (?)", db.Model(&SuggestionJob{}).Select("artifact_id").
			Where("ollama_model = ? AND status IN ?", n.model, []string{JobStatusPending, JobStatusProcessing})).
		Pluck("record_id", &busy).Error
	for _, id := range busy {
		waiting[id] = true
	}
	return
}

// state is how the record's name is coming along, having queued it if it is missing or out of date
// and the AI is done with the photos in it. nameContainersOf goes on from there.
func (n contentsNamer) state(recordID uint) (body ArtifactSuggestionBody, err error) {
	c, err := n.contents(recordID)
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

// make has the AI name the record, unless it has a current name or has to wait for photos in it.
func (n contentsNamer) make(recordID uint, address string, numCtx int) error {
	c, err := n.contents(recordID)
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

// nameContainersOf has the untitled containers of a photo's record named anew once the AI is done with it.
func nameContainersOf(ctx context.Context, artifactID uint) error {
	n, err := newContentsNamer(ctx)
	if err != nil {
		return err
	}
	var records []Record
	if err = db.Where("id = (SELECT record_id FROM artifacts WHERE id = ?)", artifactID).Find(&records).Error; err != nil {
		return err
	}
	// Otherwise the photo isn't what it goes by.
	if len(records) == 0 || !isBlank(records[0].Title) || !isBlank(records[0].Description) {
		return nil
	}
	for range maxSearchDepth {
		if len(records) == 0 || records[0].ParentID == nil {
			return nil
		}
		parent := *records[0].ParentID
		records = nil
		if err = db.Where("id = ?", parent).Find(&records).Error; err != nil {
			return err
		}
		if len(records) == 0 || !isBlank(records[0].Title) || records[0].ExcludeFromSuggestionSearch {
			continue
		}
		s, stateErr := n.state(parent)
		if stateErr != nil {
			return stateErr
		}
		if s.Status != "pending" && s.Status != "stale" {
			// Clients may have been told it was waiting.
			broadcastSuggestionProgress(SuggestionJob{RecordID: parent, Username: n.username})
		}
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
	body, err := n.state(input.ID)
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
	_, err = n.state(input.ID)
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
			s, stateErr := n.state(id)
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
