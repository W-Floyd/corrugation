package backend

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image/jpeg"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/boxes-ltd/imaging"
	"gorm.io/gorm"
)

// closed once the Ollama health check succeeds; workers block until then
var ollamaReady = make(chan struct{})

func isOllamaReady() bool {
	select {
	case <-ollamaReady:
		return true
	default:
		return false
	}
}

func waitForOllama() {
	addr, model, _, _, _ := effectiveOllamaConfig()
	Log.Infow("ollama: waiting for server and model", "url", addr, "model", model)
	for {
		addr, model, _, _, _ = effectiveOllamaConfig()
		resp, err := http.Get(addr + "/api/tags")
		if err != nil {
			Log.Infow("ollama: not ready, retrying in 2s", "error", err)
			time.Sleep(2 * time.Second)
			continue
		}

		var tagsResp struct {
			Models []struct {
				Name string `json:"name"`
			} `json:"models"`
		}
		err = json.NewDecoder(resp.Body).Decode(&tagsResp)
		resp.Body.Close()
		if err != nil || resp.StatusCode != http.StatusOK {
			Log.Infow("ollama: bad response, retrying in 2s", "status", resp.StatusCode)
			time.Sleep(2 * time.Second)
			continue
		}

		for _, m := range tagsResp.Models {
			if m.Name == model {
				Log.Infow("ollama: server up and model available", "model", model)
				close(ollamaReady)
				BroadcastAll("suggestion_server_online")
				return
			}
		}

		Log.Infow("ollama: server up but model not yet available, retrying in 5s", "model", model)
		time.Sleep(5 * time.Second)
	}
}

const maxSuggestionRetries = 5

// suggestionFailureRest is how long after its last retry a failed suggestion is
// left alone, unless asked for with RetryArtifactSuggestion. It ends by itself
// so that those which failed while Ollama was down needn't be retried one by one.
const suggestionFailureRest = 10 * time.Minute

type SuggestionJob struct {
	Model
	// The photo to suggest from; 0 if naming RecordID from what is in it.
	ArtifactID  uint   `gorm:"not null;index:idx_suggestion_job_dedup"`
	RecordID    uint   `gorm:"not null;default:0"`
	OllamaModel string `gorm:"not null;index:idx_suggestion_job_dedup"`
	OwnerID     *uint  `gorm:"index"`
	Username    string
	Status      string `gorm:"not null;index"`
	ErrorMsg    string
	RetryCount  int
	Source      string // "store", "backfill", "contents"…
	DurationMs  *int64
}

var suggestionRetryTrigger = make(chan struct{}, 1)

func triggerSuggestionRetry() {
	select {
	case suggestionRetryTrigger <- struct{}{}:
	default:
	}
}

func retryFailedSuggestionJobs() {
	var jobs []SuggestionJob
	db.Where("status = ? AND retry_count < ?", JobStatusFailed, maxSuggestionRetries).Find(&jobs)
	for _, j := range jobs {
		db.Model(&j).Updates(map[string]interface{}{
			"status":      JobStatusPending,
			"error_msg":   "",
			"retry_count": j.RetryCount + 1,
			"duration_ms": nil,
		})
		Log.Infow("retrying failed suggestion job", "jobID", j.ID, "attempt", j.RetryCount+1)
		select {
		case suggestionJobQueue <- j.ID:
		default:
		}
	}
}

var suggestionJobQueue = make(chan uint, 4096)

// activeSuggestionJobs tracks job IDs currently being executed by a worker goroutine.
var activeSuggestionJobs sync.Map // uint → struct{}

// EnqueueSuggestionJob creates a job if no pending/processing job exists for the same artifact+model.
func EnqueueSuggestionJob(artifactID uint, ownerID *uint, username, ollamaModel, source string) {
	enqueueSuggestion(SuggestionJob{
		ArtifactID:  artifactID,
		OllamaModel: ollamaModel,
		OwnerID:     ownerID,
		Username:    username,
		Source:      source,
	})
}

// jobsLike finds those about the same thing.
func jobsLike(job SuggestionJob) *gorm.DB {
	return db.Where("artifact_id = ? AND record_id = ? AND ollama_model = ?", job.ArtifactID, job.RecordID, job.OllamaModel)
}

func enqueueSuggestion(job SuggestionJob) {
	if db == nil {
		return
	}

	var count int64
	jobsLike(job).Model(&SuggestionJob{}).
		Where("status IN ?", []string{JobStatusPending, JobStatusProcessing}).
		Count(&count)
	if count > 0 {
		return
	}

	job.Status = JobStatusPending
	if err := db.Create(&job).Error; err != nil {
		Log.Errorw("failed to enqueue suggestion job", "error", err)
		return
	}
	if !isOllamaReady() {
		BroadcastToUser(job.Username, "suggestion_server_offline")
	}

	select {
	case suggestionJobQueue <- job.ID:
	default:
		Log.Warnw("suggestion job queue full; job saved to DB for recovery", "jobID", job.ID)
	}
}

// latestSuggestionJob returns nil if there has been none.
func latestSuggestionJob(artifactID uint, ollamaModel string) (*SuggestionJob, error) {
	return latestJobLike(SuggestionJob{ArtifactID: artifactID, OllamaModel: ollamaModel})
}

func latestJobLike(job SuggestionJob) (*SuggestionJob, error) {
	var jobs []SuggestionJob
	err := jobsLike(job).Order("id DESC").Limit(1).Find(&jobs).Error
	if err != nil || len(jobs) == 0 {
		return nil, err
	}
	return &jobs[0], nil
}

// restartSuggestionJob replaces failed jobs with one that has all its retries left.
func restartSuggestionJob(artifactID uint, ownerID *uint, username, ollamaModel string) error {
	if err := deleteFailedJobsLike(SuggestionJob{ArtifactID: artifactID, OllamaModel: ollamaModel}); err != nil {
		return err
	}
	EnqueueSuggestionJob(artifactID, ownerID, username, ollamaModel, "request")
	return nil
}

func deleteFailedJobsLike(job SuggestionJob) error {
	return jobsLike(job).Where("status = ?", JobStatusFailed).Delete(&SuggestionJob{}).Error
}

// StartSuggestionWorkers recovers pending DB jobs and starts worker goroutines.
func StartSuggestionWorkers() {
	go waitForOllama()

	go func() {
		db.Model(&SuggestionJob{}).Where("status = ?", JobStatusProcessing).Update("status", JobStatusPending)

		var jobs []SuggestionJob
		db.Where("status = ?", JobStatusPending).Find(&jobs)
		for _, j := range jobs {
			select {
			case suggestionJobQueue <- j.ID:
			default:
			}
		}

		for range time.Tick(30 * time.Second) {
			var pending []SuggestionJob
			db.Where("status = ?", JobStatusPending).Find(&pending)
			for _, j := range pending {
				select {
				case suggestionJobQueue <- j.ID:
				default:
				}
			}
		}
	}()

	go func() {
		<-ollamaReady
		ticker := time.NewTicker(10 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-suggestionRetryTrigger:
			case <-ticker.C:
			}
			retryFailedSuggestionJobs()
		}
	}()

	n := cap(suggestionSemaphore)
	for i := 0; i < n; i++ {
		go suggestionWorkerLoop()
	}
	Log.Infof("suggestion queue: started %d workers", n)
}

func broadcastSuggestionProgress(job SuggestionJob) {
	kind, id := "artifact", job.ArtifactID
	if job.RecordID != 0 {
		kind, id = "record", job.RecordID
	}
	BroadcastToUser(job.Username, fmt.Sprintf("suggestion_progress:%d:%s:%d", job.ID, kind, id))
}

// finishSuggestionJob is for once the job's outcome is saved.
func finishSuggestionJob(ctx context.Context, job SuggestionJob, failed bool) {
	broadcastSuggestionProgress(job)
	// Until it is given up on, containers wait for it.
	if job.ArtifactID == 0 || failed && job.RetryCount < maxSuggestionRetries {
		return
	}
	if err := nameContainersOf(ctx, job.ArtifactID); err != nil {
		Log.Errorw("naming containers failed", "jobID", job.ID, "error", err)
	}
}

func suggestionWorkerLoop() {
	<-ollamaReady
	for jobID := range suggestionJobQueue {
		processSuggestionJob(jobID)
	}
}

func processSuggestionJob(jobID uint) {
	var job SuggestionJob
	if err := db.First(&job, jobID).Error; err != nil {
		return
	}

	result := db.Model(&SuggestionJob{}).
		Where("id = ? AND status = ?", job.ID, JobStatusPending).
		Update("status", JobStatusProcessing)
	if result.RowsAffected == 0 {
		return
	}

	ctx := context.WithValue(dbCtx, usernameContextKey, job.Username)
	if job.RecordID != 0 {
		runSuggestionJob(ctx, job, processContentsNameJob)
		return
	}

	// Fast dedup: skip if a fresh suggestion (matching the job owner's prompt hash) already exists.
	var jobUser *User
	if job.Username != "" {
		if u, err := loadUser(job.Username); err == nil {
			jobUser = &u
		}
	}
	_, _, currentPrompt, _, _ := effectiveOllamaConfig(jobUser)
	promptHash := suggestionPromptHash(currentPrompt)
	// A missing artifact hashes to "" here and fails in processArtifactSuggestionJob.
	_, _, setHash, _ := suggestionPhotos(job.ArtifactID)
	var existing []ArtifactSuggestion
	db.Where("artifact_id = ? AND ollama_model = ? AND prompt_hash = ? AND photo_set_hash = ?", job.ArtifactID, job.OllamaModel, promptHash, setHash).
		Limit(1).Find(&existing)
	if len(existing) > 0 {
		// The text embedding can be missing (e.g. text model changed); rebuild it
		// from the stored suggestion instead of asking Ollama again.
		s := ItemSuggestions{Name: existing[0].Name, Description: existing[0].Description}
		status, problem := JobStatusDone, ""
		if err := ensureSuggestionTextEmbedding(job.ArtifactID, s, ctx); err != nil {
			Log.Errorw("suggestion embedding rebuild failed", "jobID", job.ID, "artifactID", job.ArtifactID, "error", err)
			status, problem = JobStatusFailed, err.Error()
		}
		db.Model(&job).Updates(map[string]interface{}{"status": status, "error_msg": problem})
		finishSuggestionJob(ctx, job, status == JobStatusFailed)
		return
	}
	runSuggestionJob(ctx, job, func(ctx context.Context, job SuggestionJob) error {
		return processArtifactSuggestionJob(job.ArtifactID, job.OllamaModel, ctx)
	})
}

func processContentsNameJob(ctx context.Context, job SuggestionJob) error {
	n, err := newContentsNamer(ctx)
	if err != nil {
		return err
	}
	_, user, _, _ := UserFromContext(ctx)
	address, _, _, numCtx, _ := effectiveOllamaConfig(user)
	n.model = job.OllamaModel
	return n.make(job.RecordID, address, numCtx)
}

func runSuggestionJob(ctx context.Context, job SuggestionJob, process func(context.Context, SuggestionJob) error) {
	activeSuggestionJobs.Store(job.ID, struct{}{})
	defer activeSuggestionJobs.Delete(job.ID)
	start := time.Now()
	genErr := process(ctx, job)
	ms := time.Since(start).Milliseconds()

	if genErr != nil {
		db.Model(&job).Updates(map[string]interface{}{
			"status":      JobStatusFailed,
			"error_msg":   genErr.Error(),
			"duration_ms": ms,
		})
		Log.Errorw("suggestion job failed", "jobID", job.ID, "artifactID", job.ArtifactID, "recordID", job.RecordID, "error", genErr)
	} else {
		db.Model(&job).Updates(map[string]interface{}{
			"status":      JobStatusDone,
			"duration_ms": ms,
		})
		triggerSuggestionRetry()
	}

	finishSuggestionJob(ctx, job, genErr != nil)
}

func toJPEG(data []byte, maxDim int) ([]byte, error) {
	img, err := imaging.Decode(bytes.NewReader(data), imaging.AutoOrientation(true))
	if err != nil {
		return nil, err
	}
	if maxDim > 0 && (img.Bounds().Dx() > maxDim || img.Bounds().Dy() > maxDim) {
		img = imaging.Fit(img, maxDim, maxDim, imaging.Lanczos)
	}
	var buf bytes.Buffer
	if err = jpeg.Encode(&buf, img, &jpeg.Options{Quality: 85}); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func processArtifactSuggestionJob(artifactID uint, ollamaModel string, ctx context.Context) error {
	artifact, err := GetArtifactFromDB(artifactID)
	if err != nil {
		return err
	}
	iface, err := artifact.GetInterface()
	if err != nil {
		return nil // unsupported type, skip silently
	}
	img, ok := iface.(*Image)
	if !ok {
		return nil
	}

	photos, targets, setHash, err := suggestionPhotos(img.ID)
	if err != nil {
		return err
	}

	_, user, _, _ := UserFromContext(ctx)
	addr, _, prompt, numCtx, imageMaxDim := effectiveOllamaConfig(user)

	images := make([][]byte, 0, len(photos))
	for _, id := range photos {
		photo, getErr := GetArtifactFromDB(id)
		if getErr != nil {
			return getErr
		}
		if photo.Data == nil {
			continue
		}
		jpegData, jpegErr := toJPEG(*photo.Data, imageMaxDim)
		if jpegErr != nil {
			return jpegErr
		}
		images = append(images, jpegData)
	}

	fitKey := photoFitKey{ollamaModel, numCtx, imageMaxDim}
	n := len(images)
	if fit, ok := photosThatFit.Load(fitKey); ok {
		n = min(n, fit.(int))
	}
	var suggestions ItemSuggestions
	for {
		fullPrompt := prompt
		if n > 1 {
			fullPrompt += fmt.Sprintf(multiPhotoPromptSuffix, n)
		}
		suggestions, err = generateItemSuggestions(addr, ollamaModel, fullPrompt, numCtx, images[:n]...)
		if n > 1 && err != nil && strings.Contains(err.Error(), ollamaContextOverflow) {
			n--
			photosThatFit.Store(fitKey, n)
			continue
		}
		break
	}
	if err != nil {
		return err
	}

	for _, id := range targets {
		if err = saveSuggestionForPhotos(id, ollamaModel, suggestionPromptHash(prompt), setHash, suggestions); err != nil {
			return err
		}
	}
	return saveSuggestionTextEmbedding(targets, suggestions, ctx)
}

// Upper bound on photos per suggestion; photosThatFit lowers it to what the
// context holds.
const maxSuggestionPhotos = 6

// Ollama rejects (HTTP 400) a prompt longer than num_ctx rather than truncating
// it. A 512px photo costs qwen2.5vl:3b ~1050 tokens, so a 4096 context holds 3.
const ollamaContextOverflow = "exceeds the available context size"

type photoFitKey struct {
	model          string
	numCtx, maxDim int
}

// photosThatFit remembers, per photoFitKey, the most photos a request held
// after Ollama rejected more, so later jobs don't repeat the rejection.
var photosThatFit sync.Map // photoFitKey → int

// suggestionGeneration changes the hash of every prompt, so bumping it marks
// all stored suggestions stale. Bump it when a change the prompt text doesn't
// show (Ollama options, multiPhotoPromptSuffix) should reach old suggestions.
// 2: repeat_penalty 1.3 → 1.1, which had left quantities like 1024583697.
const suggestionGeneration = "2"

func suggestionPromptHash(prompt string) string {
	return InputHash(suggestionGeneration + "\x00" + prompt)
}

// Some photos of an item show only its bag or box; without the packaging
// clause, qwen2.5vl:3b named the bag ("Silver-colored electronic module")
// instead of the amplifier board inside it.
const multiPhotoPromptSuffix = "\n\nThese %d photos show the same single item. Some may show only its packaging, a label or another angle. " +
	"Name and describe the item itself: if a photo shows it inside packaging, name what is inside, not the bag or box around it. " +
	"Base the name on the most specific identification any one photo supports; use text on packaging or labels for brand, model and specifications. " +
	"Count the item once, not once per photo."

// suggestionPhotos returns the photos a suggestion for artifactID is made from
// (the first maxSuggestionPhotos of its record's), every artifact the
// suggestion applies to (all the record's photos), and a hash naming the photo
// set: "" for a lone photo, so single-photo suggestions never go stale.
func suggestionPhotos(artifactID uint) (photos, targets []uint, setHash string, err error) {
	var a Artifact
	if err = db.Select("id", "record_id").First(&a, artifactID).Error; err != nil {
		return
	}
	if a.RecordID == nil {
		return []uint{artifactID}, []uint{artifactID}, "", nil
	}
	var siblings []Artifact
	if err = db.Select("id", "content_type", "original_filename").
		Where("record_id = ?", *a.RecordID).Order("id").Find(&siblings).Error; err != nil {
		return
	}
	for _, sib := range siblings {
		if iface, ifErr := sib.GetInterface(); ifErr == nil {
			if _, ok := iface.(*Image); ok {
				targets = append(targets, sib.ID)
			}
		}
	}
	if !slices.Contains(targets, artifactID) {
		targets = append(targets, artifactID)
	}
	photos = targets[:min(len(targets), maxSuggestionPhotos)]
	if len(photos) > 1 {
		setHash = InputHash(fmt.Sprint(photos))
	}
	return
}

// refreshRecordSuggestion queues a suggestion over the record's current photos,
// after photos are added or removed.
func refreshRecordSuggestion(ctx context.Context, recordID uint) {
	username, user, userID, err := UserFromContext(ctx)
	if err != nil {
		return
	}
	var ids []uint
	if err = db.Model(&Artifact{}).Where("record_id = ?", recordID).Order("id").Limit(1).Pluck("id", &ids).Error; err != nil || len(ids) == 0 {
		return
	}
	_, model, _, _, _ := effectiveOllamaConfig(user)
	EnqueueSuggestionJob(ids[0], userID, username, model, "photos")
}

// ensureSuggestionTextEmbedding embeds s only if the artifact has no text embedding for the current text model.
func ensureSuggestionTextEmbedding(artifactID uint, s ItemSuggestions, ctx context.Context) error {
	_, user, _, err := UserFromContext(ctx)
	if err != nil {
		return err
	}
	textModel, _, _, _ := effectiveInfinityConfig(user)
	var n int64
	if err = db.Model(&Embedding{}).Where("artifact_id = ? AND embed_model = ?", artifactID, textModel).Count(&n).Error; err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	return saveSuggestionTextEmbedding([]uint{artifactID}, s, ctx)
}

func saveSuggestionTextEmbedding(artifactIDs []uint, s ItemSuggestions, ctx context.Context) error {
	text := s.Name
	if s.Description != "" {
		if text != "" {
			text += " - "
		}
		text += s.Description
	}
	if text == "" {
		return nil
	}

	_, user, _, err := UserFromContext(ctx)
	if err != nil {
		return err
	}
	textModel, _, _, _ := effectiveInfinityConfig(user)

	vec, fullInput, err := GenerateTextDocumentEmbeddingsCtx(ctx, text)
	if err != nil {
		return err
	}
	for _, id := range artifactIDs {
		if err = saveEmbedding(nil, &id, vec, textModel, fullInput); err != nil {
			return err
		}
	}
	return nil
}

func backfillArtifactSuggestions() error {
	addr, model, prompt, _, _ := effectiveOllamaConfig()
	if addr == "" || model == "" {
		Log.Warn("ollama not configured, skipping suggestion backfill")
		return nil
	}
	promptHash := suggestionPromptHash(prompt)

	type artifactRow struct {
		ID      uint
		OwnerID *uint
	}
	var artifacts []artifactRow
	err := db.Model(&Artifact{}).
		Select("artifacts.id, artifacts.owner_id").
		Where("record_id IS NOT NULL").
		Where("record_id IN (SELECT id FROM records)").
		Where("id NOT IN (SELECT artifact_id FROM artifact_suggestions WHERE ollama_model = ? AND prompt_hash = ?)", model, promptHash).
		Where("id NOT IN (SELECT small_preview_id FROM artifacts WHERE small_preview_id IS NOT NULL)").
		Where("id NOT IN (SELECT large_preview_id FROM artifacts WHERE large_preview_id IS NOT NULL)").
		Scan(&artifacts).Error
	if err != nil {
		Log.Errorw("backfill: failed to fetch artifacts for suggestions", "error", err)
		return err
	}
	stale, err := staleRecordSuggestions(model, promptHash)
	if err != nil {
		Log.Errorw("backfill: failed to find suggestions with outdated photos", "error", err)
		return err
	}
	if len(stale) > 0 {
		var rows []artifactRow
		if err = db.Model(&Artifact{}).Select("id, owner_id").Where("id IN ?", stale).Scan(&rows).Error; err != nil {
			return err
		}
		artifacts = append(artifacts, rows...)
	}

	// Load usernames for owner IDs
	ownerIDSet := map[uint]bool{}
	for _, a := range artifacts {
		if a.OwnerID != nil {
			ownerIDSet[*a.OwnerID] = true
		}
	}
	ownerIDs := make([]uint, 0, len(ownerIDSet))
	for id := range ownerIDSet {
		ownerIDs = append(ownerIDs, id)
	}
	userByID := map[uint]User{}
	if len(ownerIDs) > 0 {
		var users []User
		if err = db.Where("id IN ?", ownerIDs).Find(&users).Error; err == nil {
			for _, u := range users {
				userByID[u.ID] = u
			}
		}
	}

	for _, a := range artifacts {
		var ownerID *uint
		username := ""
		if a.OwnerID != nil {
			ownerID = a.OwnerID
			if u, ok := userByID[*a.OwnerID]; ok {
				username = u.Username
			}
		}
		EnqueueSuggestionJob(a.ID, ownerID, username, model, "backfill")
	}

	Log.Infow("backfill: enqueued suggestion jobs", "count", len(artifacts))
	// After the photos, as they are named from those too.
	return backfillContentsNames()
}

// SuggestionBackfillCount returns the number of artifacts without a cached suggestion for the given model,
// and of untitled containers without a current name.
func SuggestionBackfillCount(model string) (int64, error) {
	_, _, prompt, _, _ := effectiveOllamaConfig()
	var count int64
	err := db.Model(&Artifact{}).
		Where("record_id IS NOT NULL").
		Where("id NOT IN (SELECT artifact_id FROM artifact_suggestions WHERE ollama_model = ? AND prompt_hash = ?)", model, suggestionPromptHash(prompt)).
		Where("id NOT IN (SELECT small_preview_id FROM artifacts WHERE small_preview_id IS NOT NULL)").
		Where("id NOT IN (SELECT large_preview_id FROM artifacts WHERE large_preview_id IS NOT NULL)").
		Count(&count).Error
	if err != nil {
		return count, err
	}
	stale, err := staleRecordSuggestions(model, suggestionPromptHash(prompt))
	if err != nil {
		return count, err
	}
	unnamed, err := missingContentsNames(true)
	return count + int64(len(stale)) + unnamed, err
}

// staleRecordSuggestions returns, per record with several photos, its first
// artifact if that artifact's suggestion was made from a different photo set.
// Artifacts with no suggestion at all are left to the main backfill query.
func staleRecordSuggestions(model, promptHash string) (artifactIDs []uint, err error) {
	var firstIDs []uint
	if err = db.Model(&Artifact{}).Select("MIN(id)").
		Where("record_id IS NOT NULL AND record_id IN (SELECT id FROM records)").
		Group("record_id").Having("COUNT(*) > 1").Pluck("MIN(id)", &firstIDs).Error; err != nil || len(firstIDs) == 0 {
		return
	}
	var stored []ArtifactSuggestion
	if err = db.Select("artifact_id", "photo_set_hash").
		Where("artifact_id IN ? AND ollama_model = ? AND prompt_hash = ?", firstIDs, model, promptHash).
		Find(&stored).Error; err != nil {
		return
	}
	for _, sug := range stored {
		_, _, setHash, photosErr := suggestionPhotos(sug.ArtifactID)
		if photosErr != nil {
			return nil, photosErr
		}
		if sug.PhotoSetHash != setHash {
			artifactIDs = append(artifactIDs, sug.ArtifactID)
		}
	}
	return
}
