package backend

const (
	errorRecordNotFound            = "record not found"
	errorMoreRecordsThanExpected   = "more records than expected"
	errorArtifactNotFound          = "artifact not found"
	errorMoreArtifactsThanExpected = "more artifacts than expected"
	topLevelName                   = "World"
)

// Built-in defaults. These apply when neither a CLI flag / env var nor a
// GlobalConfig row supplies a value; the CLI flags deliberately carry no
// `default:` tags so that an unset flag leaves the stored config alone.
var (
	infinityAddress            = "http://localhost:8002"
	infinityImageModel         = "openai/clip-vit-large-patch14"
	infinityTextModel          = "BAAI/bge-large-en-v1.5"
	infinityTextQueryPrefix    = "Represent this sentence for searching relevant passages: "
	infinityTextDocumentPrefix = ""

	ollamaAddress       = "http://localhost:11434"
	ollamaVisionModel   = "moondream"
	ollamaNumCtx        = 4096
	ollamaImageMaxDim   = 512
	ollamaSuggestPrompt = `/no_think You are analyzing a household inventory item photo. Return a JSON object with these fields:
- "name": Title Case noun phrase identifying the item. Prepend only the most relevant distinguishing adjectives in this order: color, material, purpose. The item type noun is always required — a color or adjective alone is not a name. No commas. If text is visible on the item, prefer that as the item name. (string)
- "description": one short sentence of additional features NOT already in the name. If you cannot add new information beyond the name, use an empty string. Do not restate the name. (string)
- "quantity": estimated visible quantity as a whole number, or null if unclear (number or null)

Respond with valid JSON only. No explanation, no markdown.`
	// Examples, as qwen2.5vl:3b copied any name the rules quoted, and used every word they forbade.
	ollamaContentsPrompt = `/no_think Name a box after what is in it, so that someone can tell from its label whether to open it. Return a JSON object with one field:
- "name": two to six words in Title Case saying what most of the contents are, as specifically as fits. If they are of different kinds, join the two or three main ones with "&". Leave out odd ones. (string)

Examples:
Contents: Trowel; Tomato seeds; Pruning shears; Basil seeds; Gloves
{"name": "Garden Tools & Seeds"}
Contents: Tent pegs; Camping stove; Sleeping mat; Playing cards
{"name": "Camping Gear"}
Contents: Watercolours; Paint brushes; Knitting needles; Wool; Bus ticket
{"name": "Painting & Knitting Supplies"}

Respond with valid JSON only. No explanation, no markdown.`

	embeddingSemaphore  = make(chan struct{}, 4)
	suggestionSemaphore = make(chan struct{}, 1)
)

// Raw CLI flag / env var values, empty or zero when unset. Kept separate from
// the effective values above so the admin UI can report which settings will be
// overwritten in the database on the next restart.
var (
	envInfinityTextModel          string
	envInfinityImageModel         string
	envInfinityTextQueryPrefix    string
	envInfinityTextDocumentPrefix string

	envOllamaAddress     string
	envOllamaVisionModel string
	envOllamaNumCtx      int
	envOllamaImageMaxDim int
)

func SetSuggestionConcurrency(n int) {
	if n < 1 {
		n = 1
	}
	suggestionSemaphore = make(chan struct{}, n)
}

// SetInfinityConfig records the CLI/env values and applies the ones that were
// actually supplied. Unset values leave the built-in defaults in place.
func SetInfinityConfig(address, textModel, imageModel, textQueryPrefix, textDocumentPrefix string) {
	envInfinityTextModel = textModel
	envInfinityImageModel = imageModel
	envInfinityTextQueryPrefix = textQueryPrefix
	envInfinityTextDocumentPrefix = textDocumentPrefix

	if address != "" {
		infinityAddress = address
	}
	if imageModel != "" {
		infinityImageModel = imageModel
	}
	if textModel != "" {
		infinityTextModel = textModel
	}
	if textQueryPrefix != "" {
		infinityTextQueryPrefix = textQueryPrefix
	}
	// An empty document prefix is a legitimate value, so it always applies.
	infinityTextDocumentPrefix = textDocumentPrefix
}

// EnvOllamaConfig returns the raw values sourced from CLI flags / env vars,
// empty or zero when unset (no DB, no built-in defaults).
func EnvOllamaConfig() (address, visionModel string, numCtx, imageMaxDim int) {
	return envOllamaAddress, envOllamaVisionModel, envOllamaNumCtx, envOllamaImageMaxDim
}

// EnvInfinityConfig returns the raw values sourced from CLI flags / env vars,
// empty when unset (no DB, no built-in defaults).
func EnvInfinityConfig() (text, image, queryPrefix, docPrefix string) {
	return envInfinityTextModel, envInfinityImageModel, envInfinityTextQueryPrefix, envInfinityTextDocumentPrefix
}

// SetOllamaConfig records the CLI/env values and applies the ones that were
// actually supplied. Unset values leave the built-in defaults in place.
func SetOllamaConfig(address, visionModel string, numCtx, imageMaxDim int, suggestPrompt string) {
	envOllamaAddress = address
	envOllamaVisionModel = visionModel
	envOllamaNumCtx = numCtx
	envOllamaImageMaxDim = imageMaxDim

	if address != "" {
		ollamaAddress = address
	}
	if visionModel != "" {
		ollamaVisionModel = visionModel
	}
	if numCtx > 0 {
		ollamaNumCtx = numCtx
	}
	if imageMaxDim > 0 {
		ollamaImageMaxDim = imageMaxDim
	}
	if suggestPrompt != "" {
		ollamaSuggestPrompt = suggestPrompt
	}
}

func SetEmbeddingConcurrency(n int) {
	if n < 1 {
		n = 1
	}
	embeddingSemaphore = make(chan struct{}, n)
}
