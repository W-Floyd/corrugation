package backend

import (
	"github.com/danielgtaylor/huma/v2"
)

type EmptyOutput struct {
	Body struct{}
}

type PlaintextOutput struct {
	ContentType string `header:"Content-Type"`
	Body        string
}

type BytesOutput struct {
	ContentType        string `header:"Content-Type"`
	CacheControl       string `header:"Cache-Control"`
	ETag               string `header:"ETag"`
	ContentDisposition string `header:"Content-Disposition"`
	Body               []byte
}

func RegisterHandlers(api huma.API) {

	huma.Register(api, GetCapabilitiesOperation, GetCapabilities)

	huma.Register(api, GetAuthConfigOperation, GetAuthConfigHandler)
	huma.Register(api, LoginLocalOperation, LoginLocalHandler)
	huma.Register(api, GetMeOperation, GetMeHandler)
	huma.Register(api, ListAPIKeysOperation, ListAPIKeys)
	huma.Register(api, CreateAPIKeyOperation, CreateAPIKey)
	huma.Register(api, DeleteAPIKeyOperation, DeleteAPIKey)

	huma.Register(api, ImportOperation, Import)
	huma.Register(api, ResetStoreOperation, ResetStore)

	huma.Register(api, ListRecordsOperation, ListRecords)
	huma.Register(api, GetRecordOperation, GetRecord)
	huma.Register(api, CreateRecordOperation, CreateRecord)
	huma.Register(api, UpdateRecordOperation, UpdateRecord)
	huma.Register(api, PatchRecordOperation, PatchRecord)
	huma.Register(api, DeleteRecordOperation, DeleteRecord)
	huma.Register(api, GetNextReferenceNumberOperation, GetNextReferenceNumber)

	huma.Register(api, VisualizeGraphRecordsOperation, VisualizeGraphRecords)
	huma.Register(api, FlushStaleEmbeddingsOperation, FlushStaleEmbeddings)
	huma.Register(api, GetEmbeddingProgressOperation, GetEmbeddingProgress)
	huma.Register(api, GetSearchEmbeddingProgressOperation, GetSearchEmbeddingProgress)
	huma.Register(api, ListEmbeddingJobsOperation, ListEmbeddingJobs)
	huma.Register(api, DeletePendingEmbeddingJobsOperation, DeletePendingEmbeddingJobs)
	huma.Register(api, DeleteEmbeddingJobOperation, DeleteEmbeddingJob)
	huma.Register(api, ResetStuckEmbeddingJobsOperation, ResetStuckEmbeddingJobs)
	huma.Register(api, InvalidateUserEmbeddingsOperation, InvalidateUserEmbeddings)

	huma.Register(api, CreateArtifactOperation, CreateArtifact)
	huma.Register(api, GetArtifactOperation, GetArtifact)
	huma.Register(api, DeleteArtifactOperation, DeleteArtifact)
	huma.Register(api, GetArtifactScannedCodesOperation, GetArtifactScannedCodes)
	huma.Register(api, GetRecordScannedCodesOperation, GetRecordScannedCodes)

	huma.Register(api, GetGlobalConfigOperation, GetGlobalConfig)
	huma.Register(api, PutGlobalConfigOperation, PutGlobalConfig)
	huma.Register(api, GetUserConfigOperation, GetUserConfig)
	huma.Register(api, PutUserConfigOperation, PutUserConfig)

	huma.Register(api, ListUsersOperation, ListUsers)
	huma.Register(api, SetUserAdminOperation, SetUserAdmin)

	huma.Register(api, GetBackfillPreviewOperation, GetBackfillPreview)
	huma.Register(api, RunRecordBackfillOperation, RunRecordBackfill)
	huma.Register(api, RunArtifactBackfillOperation, RunArtifactBackfill)
	huma.Register(api, RunLegacyEmbeddingsBackfillOperation, RunLegacyEmbeddingsBackfill)

	// Image search endpoint
	huma.Register(api, SearchByImageOperation, SearchByImageHandler)
	huma.Register(api, SearchSimilarToRecordOperation, SearchSimilarToRecordHandler)

	huma.Register(api, GetLabelSheetOperation, GetLabelSheet)
	huma.Register(api, RenderLabelsOperation, RenderLabels)
	huma.Register(api, DrawLabelsOperation, DrawLabels)

	// Ollama endpoints
	huma.Register(api, ListOllamaModelsOperation, ListOllamaModels)
	huma.Register(api, PullOllamaModelOperation, PullOllamaModel)
	huma.Register(api, SuggestFromImageOperation, SuggestFromImage)
	huma.Register(api, GetArtifactSuggestionOperation, GetArtifactSuggestionHandler)
	huma.Register(api, RetryArtifactSuggestionOperation, RetryArtifactSuggestion)
	huma.Register(api, GetContentsNameOperation, GetContentsName)
	huma.Register(api, RetryContentsNameOperation, RetryContentsName)
	huma.Register(api, ListSuggestionJobsOperation, ListSuggestionJobs)
	huma.Register(api, DeletePendingSuggestionJobsOperation, DeletePendingSuggestionJobs)
	huma.Register(api, DeleteSuggestionJobOperation, DeleteSuggestionJob)
	huma.Register(api, ResetStuckSuggestionJobsOperation, ResetStuckSuggestionJobs)
	huma.Register(api, RunSuggestionsBackfillOperation, RunSuggestionsBackfill)
}
