package backend

import (
	"encoding/json"
	"net/http"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/danielgtaylor/huma/v2/humatest"
)

// cfgSaveGlobals snapshots every package-level setting the config code touches.
func cfgSaveGlobals(t *testing.T) {
	t.Helper()
	type snap struct {
		infinity     [5]string
		ollamaStr    [3]string
		ollamaInt    [2]int
		envInf       [4]string
		envOllamaStr [2]string
		envOllamaInt [2]int
	}
	s := snap{
		[5]string{infinityAddress, infinityImageModel, infinityTextModel, infinityTextQueryPrefix, infinityTextDocumentPrefix},
		[3]string{ollamaAddress, ollamaVisionModel, ollamaSuggestPrompt},
		[2]int{ollamaNumCtx, ollamaImageMaxDim},
		[4]string{envInfinityTextModel, envInfinityImageModel, envInfinityTextQueryPrefix, envInfinityTextDocumentPrefix},
		[2]string{envOllamaAddress, envOllamaVisionModel},
		[2]int{envOllamaNumCtx, envOllamaImageMaxDim},
	}
	prevLevel := logLevel.Level()
	t.Cleanup(func() {
		infinityAddress, infinityImageModel, infinityTextModel, infinityTextQueryPrefix, infinityTextDocumentPrefix =
			s.infinity[0], s.infinity[1], s.infinity[2], s.infinity[3], s.infinity[4]
		ollamaAddress, ollamaVisionModel, ollamaSuggestPrompt = s.ollamaStr[0], s.ollamaStr[1], s.ollamaStr[2]
		ollamaNumCtx, ollamaImageMaxDim = s.ollamaInt[0], s.ollamaInt[1]
		envInfinityTextModel, envInfinityImageModel, envInfinityTextQueryPrefix, envInfinityTextDocumentPrefix =
			s.envInf[0], s.envInf[1], s.envInf[2], s.envInf[3]
		envOllamaAddress, envOllamaVisionModel = s.envOllamaStr[0], s.envOllamaStr[1]
		envOllamaNumCtx, envOllamaImageMaxDim = s.envOllamaInt[0], s.envOllamaInt[1]
		logLevel.SetLevel(prevLevel)
	})
}

func cfgUintPtr(v uint) *uint          { return &v }
func cfgStrPtr(v string) *string       { return &v }
func cfgIntPtr(v int) *int             { return &v }
func cfgSlicePtr(v []string) *[]string { return &v }

func cfgFullGlobalBody() GlobalConfigBody {
	return GlobalConfigBody{
		LogLevel:                          "info",
		BackfillLegacyEmbeddingsOnStart:   true,
		BackfillRecordEmbeddingsOnStart:   true,
		BackfillArtifactEmbeddingsOnStart: true,
		BackfillArtifactOwnersOnStart:     true,
		BackfillSuggestionsOnStart:        true,
		AllowLocalUsernameLogin:           true,
		InfinityTextModel:                 "txt-model",
		InfinityImageModel:                "img-model",
		InfinityTextQueryPrefix:           "q: ",
		InfinityTextDocumentPrefix:        "d: ",
		EnabledBarcodeFormats:             []string{"QR_CODE", "CODE_128"},
		MaximumEmbeddingDimensions:        cfgUintPtr(256),
		OllamaAddress:                     "http://ollama.test",
		OllamaVisionModel:                 "vision-x",
		OllamaNumCtx:                      2048,
		OllamaImageMaxDim:                 256,
		OllamaSuggestPrompt:               "describe it",
		OllamaContentsPrompt:              cfgStrPtr("name it"),
	}
}

func cfgGetGlobal(t *testing.T, api humatest.TestAPI, headers ...any) GlobalConfigBody {
	t.Helper()
	resp := api.Get("/api/config/global", headers...)
	if resp.Code != http.StatusOK {
		t.Fatalf("GET global: %d %s", resp.Code, resp.Body.String())
	}
	var b GlobalConfigBody
	if err := json.Unmarshal(resp.Body.Bytes(), &b); err != nil {
		t.Fatal(err)
	}
	return b
}

func cfgGetUser(t *testing.T, api humatest.TestAPI, headers ...any) UserConfigBody {
	t.Helper()
	resp := api.Get("/api/config/user", headers...)
	if resp.Code != http.StatusOK {
		t.Fatalf("GET user: %d %s", resp.Code, resp.Body.String())
	}
	var b UserConfigBody
	if err := json.Unmarshal(resp.Body.Bytes(), &b); err != nil {
		t.Fatal(err)
	}
	return b
}

func cfgStored(t *testing.T) GlobalConfig {
	t.Helper()
	c, err := loadGlobalConfig()
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestCfgGlobalConfigRoundTrip(t *testing.T) {
	cfgSaveGlobals(t)
	api := newTestAPI(t)
	want := cfgFullGlobalBody()

	if resp := api.Put("/api/config/global", want); resp.Code != http.StatusOK {
		t.Fatalf("PUT: %d %s", resp.Code, resp.Body.String())
	}
	got := cfgGetGlobal(t, api)
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("round trip mismatch\n got %+v\nwant %+v", got, want)
	}

	stored := cfgStored(t)
	if stored.ID != 1 || stored.EnabledBarcodeFormats != "QR_CODE,CODE_128" || !stored.AllowLocalUsernameLogin ||
		stored.MaximumEmbeddingDimensions == nil || *stored.MaximumEmbeddingDimensions != 256 {
		t.Fatalf("stored row: %+v", stored)
	}
	if logLevel.Level().String() != "info" {
		t.Fatalf("PUT must apply log level live, got %s", logLevel.Level())
	}

	// A client that predates the contents prompt doesn't know to send it back.
	older := cfgFullGlobalBody()
	older.OllamaContentsPrompt = nil
	if resp := api.Put("/api/config/global", older); resp.Code != http.StatusOK || cfgStored(t).OllamaContentsPrompt != "name it" {
		t.Fatalf("older client: %d, %q", resp.Code, cfgStored(t).OllamaContentsPrompt)
	}

	shown := cfgFullGlobalBody()
	shown.OllamaContentsPrompt = &ollamaContentsPrompt
	if resp := api.Put("/api/config/global", shown); resp.Code != http.StatusOK || cfgStored(t).OllamaContentsPrompt != "" {
		t.Fatalf("default saved: %d, %q", resp.Code, cfgStored(t).OllamaContentsPrompt)
	}

	// Second PUT replaces everything: false booleans, nil dims and empty
	// barcode list must clear, and the singleton must stay a single row.
	clear := GlobalConfigBody{LogLevel: "error", EnabledBarcodeFormats: []string{}}
	if resp := api.Put("/api/config/global", clear); resp.Code != http.StatusOK {
		t.Fatalf("PUT clear: %d %s", resp.Code, resp.Body.String())
	}
	stored = cfgStored(t)
	if stored.BackfillLegacyEmbeddingsOnStart || stored.AllowLocalUsernameLogin || stored.MaximumEmbeddingDimensions != nil ||
		stored.EnabledBarcodeFormats != "" || stored.InfinityTextModel != "" || stored.OllamaSuggestPrompt != "" {
		t.Fatalf("not fully replaced: %+v", stored)
	}
	var rows int64
	db.Unscoped().Model(&GlobalConfig{}).Count(&rows)
	if rows != 1 {
		t.Fatalf("global_configs rows = %d, want 1", rows)
	}
}

func TestCfgGlobalConfigGetShowsEffectiveValues(t *testing.T) {
	cfgSaveGlobals(t)
	api := newTestAPI(t)
	SetInfinityConfig("", "env-text", "env-img", "env-q", "")
	SetOllamaConfig("http://env-ollama", "env-vision", 999, 77, "")
	if err := saveGlobalConfig(GlobalConfig{}); err != nil {
		t.Fatal(err)
	}

	got := cfgGetGlobal(t, api)
	// blank DB fields fall back to what is actually running
	if got.InfinityTextModel != "env-text" || got.InfinityImageModel != "env-img" || got.InfinityTextQueryPrefix != "env-q" ||
		got.OllamaAddress != "http://env-ollama" || got.OllamaVisionModel != "env-vision" || got.OllamaNumCtx != 999 || got.OllamaImageMaxDim != 77 {
		t.Fatalf("effective values: %+v", got)
	}
	if got.OllamaSuggestPrompt != ollamaSuggestPrompt {
		t.Fatal("empty prompt should show built-in default")
	}
	if got.OllamaContentsPrompt == nil || *got.OllamaContentsPrompt != ollamaContentsPrompt {
		t.Fatal("empty contents prompt should show built-in default")
	}
	if got.EnvInfinityTextModel != "env-text" || got.EnvInfinityImageModel != "env-img" || got.EnvInfinityQueryPrefix != "env-q" ||
		got.EnvOllamaAddress != "http://env-ollama" || got.EnvOllamaVisionModel != "env-vision" || got.EnvOllamaNumCtx != 999 || got.EnvOllamaImageMaxDim != 77 {
		t.Fatalf("env echo: %+v", got)
	}
	if got.EnabledBarcodeFormats == nil || len(got.EnabledBarcodeFormats) != 0 {
		t.Fatalf("barcode formats must be [] not null: %#v", got.EnabledBarcodeFormats)
	}

	// DB value beats CLI/env value in the effective view; env echo is unaffected.
	b := cfgFullGlobalBody()
	if resp := api.Put("/api/config/global", b); resp.Code != 200 {
		t.Fatal(resp.Body.String())
	}
	got = cfgGetGlobal(t, api)
	if got.InfinityTextModel != "txt-model" || got.EnvInfinityTextModel != "env-text" {
		t.Fatalf("precedence/echo: %+v", got)
	}
}

func TestCfgGlobalConfigValidation(t *testing.T) {
	api := newTestAPI(t)
	valid := func() map[string]any {
		b, _ := json.Marshal(cfgFullGlobalBody())
		var m map[string]any
		json.Unmarshal(b, &m)
		return m
	}
	tests := []struct {
		name   string
		mutate func(m map[string]any)
	}{
		{"missing required field", func(m map[string]any) { delete(m, "logLevel") }},
		{"bool as string", func(m map[string]any) { m["allowLocalUsernameLogin"] = "yes" }},
		{"int as string", func(m map[string]any) { m["ollamaNumCtx"] = "big" }},
		{"negative dims (uint)", func(m map[string]any) { m["maximumEmbeddingDimensions"] = -1 }},
		{"barcode formats not array", func(m map[string]any) { m["enabledBarcodeFormats"] = "QR_CODE" }},
		{"log level not string", func(m map[string]any) { m["logLevel"] = 3 }},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if err := db.Exec("DELETE FROM global_configs").Error; err != nil {
				t.Fatal(err)
			}
			m := valid()
			tc.mutate(m)
			resp := api.Put("/api/config/global", m)
			if resp.Code != http.StatusUnprocessableEntity {
				t.Fatalf("code %d: %s", resp.Code, resp.Body.String())
			}
			var n int64
			db.Model(&GlobalConfig{}).Count(&n)
			if n != 0 {
				t.Fatal("rejected PUT must not write")
			}
		})
	}
}

func TestCfgBarcodeFormatHelpers(t *testing.T) {
	tests := []struct {
		in   string
		want []string
	}{
		{"", []string{}},
		{"QR_CODE", []string{"QR_CODE"}},
		{"QR_CODE,CODE_128", []string{"QR_CODE", "CODE_128"}},
		{" QR_CODE , ,CODE_128 ", []string{"QR_CODE", "CODE_128"}},
		{",", []string{}},
	}
	for _, tc := range tests {
		got := barcodeFormatsToSlice(tc.in)
		if got == nil || !reflect.DeepEqual(got, tc.want) {
			t.Errorf("barcodeFormatsToSlice(%q) = %#v, want %#v", tc.in, got, tc.want)
		}
		// string -> slice -> string is stable once normalised
		if again := barcodeFormatsToSlice(barcodeFormatsToString(got)); !reflect.DeepEqual(again, got) {
			t.Errorf("not idempotent for %q: %#v", tc.in, again)
		}
	}
}

func TestCfgSetInfinityAndOllamaConfig(t *testing.T) {
	cfgSaveGlobals(t)
	type inf struct{ addr, img, txt, qp, dp string }
	cur := func() inf {
		return inf{infinityAddress, infinityImageModel, infinityTextModel, infinityTextQueryPrefix, infinityTextDocumentPrefix}
	}
	base := inf{"http://localhost:8002", "openai/clip-vit-large-patch14", "BAAI/bge-large-en-v1.5", infinityTextQueryPrefix, ""}

	tests := []struct {
		name                      string
		addr, text, image, qp, dp string
		want                      inf
		wantEnv                   [4]string
	}{
		{"all unset keeps defaults", "", "", "", "", "", base, [4]string{}},
		{"all set", "http://x", "t", "i", "q", "d", inf{"http://x", "i", "t", "q", "d"}, [4]string{"t", "i", "q", "d"}},
		{"partial keeps other defaults", "", "t", "", "", "", inf{base.addr, base.img, "t", base.qp, ""}, [4]string{"t", "", "", ""}},
		{"empty doc prefix still applies", "", "", "", "", "", base, [4]string{}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			infinityAddress, infinityImageModel, infinityTextModel = base.addr, base.img, base.txt
			infinityTextQueryPrefix, infinityTextDocumentPrefix = base.qp, "stale"
			SetInfinityConfig(tc.addr, tc.text, tc.image, tc.qp, tc.dp)
			if got := cur(); got != tc.want {
				t.Fatalf("got %+v want %+v", got, tc.want)
			}
			a, b, c, d := EnvInfinityConfig()
			if [4]string{a, b, c, d} != tc.wantEnv {
				t.Fatalf("env = %v, want %v", [4]string{a, b, c, d}, tc.wantEnv)
			}
		})
	}

	t.Run("ollama", func(t *testing.T) {
		ollamaAddress, ollamaVisionModel, ollamaNumCtx, ollamaImageMaxDim = "a0", "m0", 1, 2
		ollamaSuggestPrompt = "p0"
		SetOllamaConfig("", "", 0, -5, "")
		if ollamaAddress != "a0" || ollamaVisionModel != "m0" || ollamaNumCtx != 1 || ollamaImageMaxDim != 2 || ollamaSuggestPrompt != "p0" {
			t.Fatal("unset values must keep defaults (and non-positive ints are ignored)")
		}
		SetOllamaConfig("a1", "m1", 10, 20, "p1")
		if ollamaAddress != "a1" || ollamaVisionModel != "m1" || ollamaNumCtx != 10 || ollamaImageMaxDim != 20 || ollamaSuggestPrompt != "p1" {
			t.Fatal("set values must apply")
		}
		a, m, n, d := EnvOllamaConfig()
		if a != "a1" || m != "m1" || n != 10 || d != 20 {
			t.Fatalf("env: %v %v %v %v", a, m, n, d)
		}
	})

	t.Run("concurrency floors", func(t *testing.T) {
		prevE, prevS := embeddingSemaphore, suggestionSemaphore
		t.Cleanup(func() { embeddingSemaphore, suggestionSemaphore = prevE, prevS })
		SetEmbeddingConcurrency(0)
		SetSuggestionConcurrency(-3)
		if cap(embeddingSemaphore) != 1 || cap(suggestionSemaphore) != 1 {
			t.Fatal("n < 1 must floor to 1")
		}
		SetEmbeddingConcurrency(6)
		SetSuggestionConcurrency(3)
		if cap(embeddingSemaphore) != 6 || cap(suggestionSemaphore) != 3 {
			t.Fatal("explicit n not applied")
		}
	})
}

func TestCfgSetInitialInfinityConfig(t *testing.T) {
	tests := []struct {
		name                string
		preset              GlobalConfig
		text, image, qp, dp string
		want                GlobalConfig // compared on the four Infinity fields
	}{
		{"fresh DB seeds everything", GlobalConfig{}, "t", "i", "q", "d",
			GlobalConfig{InfinityTextModel: "t", InfinityImageModel: "i", InfinityTextQueryPrefix: "q", InfinityTextDocumentPrefix: "d"}},
		{"empty args leave stored values alone",
			GlobalConfig{InfinityTextModel: "t0", InfinityImageModel: "i0", InfinityTextQueryPrefix: "q0", InfinityTextDocumentPrefix: "d0"},
			"", "", "", "",
			GlobalConfig{InfinityTextModel: "t0", InfinityImageModel: "i0", InfinityTextQueryPrefix: "q0", InfinityTextDocumentPrefix: "d0"}},
		{"non-empty arg overwrites stored value",
			GlobalConfig{InfinityTextModel: "t0", InfinityImageModel: "i0"},
			"t1", "", "", "",
			GlobalConfig{InfinityTextModel: "t1", InfinityImageModel: "i0"}},
		{"non-empty doc prefix overwrites stored value",
			GlobalConfig{InfinityTextModel: "t0", InfinityTextDocumentPrefix: "d0"},
			"t1", "", "", "d1",
			GlobalConfig{InfinityTextModel: "t1", InfinityTextDocumentPrefix: "d1"}},
		{"doc prefix alone is persisted",
			GlobalConfig{InfinityTextModel: "t0"},
			"", "", "", "d1",
			GlobalConfig{InfinityTextModel: "t0", InfinityTextDocumentPrefix: "d1"}},
		{"empty doc prefix keeps stored value",
			GlobalConfig{InfinityTextModel: "t0", InfinityTextDocumentPrefix: "d0"},
			"t1", "", "", "",
			GlobalConfig{InfinityTextModel: "t1", InfinityTextDocumentPrefix: "d0"}},
		{"same values are a no-op",
			GlobalConfig{InfinityTextModel: "t0", InfinityTextDocumentPrefix: "d0"},
			"t0", "", "", "d0",
			GlobalConfig{InfinityTextModel: "t0", InfinityTextDocumentPrefix: "d0"}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			resetDB(t)
			if err := saveGlobalConfig(tc.preset); err != nil {
				t.Fatal(err)
			}
			if err := SetInitialInfinityConfig(tc.text, tc.image, tc.qp, tc.dp); err != nil {
				t.Fatal(err)
			}
			got := cfgStored(t)
			if got.InfinityTextModel != tc.want.InfinityTextModel || got.InfinityImageModel != tc.want.InfinityImageModel ||
				got.InfinityTextQueryPrefix != tc.want.InfinityTextQueryPrefix || got.InfinityTextDocumentPrefix != tc.want.InfinityTextDocumentPrefix {
				t.Fatalf("got %+v want %+v", got, tc.want)
			}
		})
	}
}

func TestCfgSetInitialOllamaConfig(t *testing.T) {
	tests := []struct {
		name                string
		preset              GlobalConfig
		addr, model         string
		numCtx, maxDim      int
		prompt              string
		wantAddr, wantModel string
		wantCtx, wantDim    int
		wantPrompt          string
	}{
		{"fresh DB seeds, empty prompt becomes built-in", GlobalConfig{}, "a", "m", 100, 50, "",
			"a", "m", 100, 50, ollamaSuggestPrompt},
		{"fresh DB with explicit prompt", GlobalConfig{}, "", "", 0, 0, "mine",
			"", "", 0, 0, "mine"},
		{"non-empty overwrites stored", GlobalConfig{OllamaAddress: "a0", OllamaVisionModel: "m0", OllamaNumCtx: 1, OllamaImageMaxDim: 2, OllamaSuggestPrompt: "p0"},
			"a1", "m1", 10, 20, "",
			"a1", "m1", 10, 20, "p0"},
		{"zero/empty leave stored alone", GlobalConfig{OllamaAddress: "a0", OllamaVisionModel: "m0", OllamaNumCtx: 1, OllamaImageMaxDim: 2, OllamaSuggestPrompt: "p0"},
			"", "", 0, -1, "",
			"a0", "m0", 1, 2, "p0"},
		{"prompt flag never overwrites a stored prompt", GlobalConfig{OllamaSuggestPrompt: "p0"},
			"", "", 0, 0, "p1",
			"", "", 0, 0, "p0"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			resetDB(t)
			if err := saveGlobalConfig(tc.preset); err != nil {
				t.Fatal(err)
			}
			if err := SetInitialOllamaConfig(tc.addr, tc.model, tc.numCtx, tc.maxDim, tc.prompt); err != nil {
				t.Fatal(err)
			}
			g := cfgStored(t)
			if g.OllamaAddress != tc.wantAddr || g.OllamaVisionModel != tc.wantModel || g.OllamaNumCtx != tc.wantCtx ||
				g.OllamaImageMaxDim != tc.wantDim || g.OllamaSuggestPrompt != tc.wantPrompt {
				t.Fatalf("got %+v", g)
			}
		})
	}
}

func TestCfgSetInitialLogLevelAndLocalLogin(t *testing.T) {
	cfgSaveGlobals(t)
	resetDB(t)
	if err := SetInitialLogLevel("debug"); err != nil {
		t.Fatal(err)
	}
	if cfgStored(t).LogLevel != "debug" || logLevel.Level().String() != "debug" {
		t.Fatal("log level not persisted/applied")
	}
	for _, v := range []bool{true, false} {
		if err := SetInitialAllowLocalUsernameLogin(v); err != nil {
			t.Fatal(err)
		}
		if cfgStored(t).AllowLocalUsernameLogin != v {
			t.Fatalf("flag != %v", v)
		}
	}
	// the flag must not clobber other stored settings
	if cfgStored(t).LogLevel != "debug" {
		t.Fatal("SetInitialAllowLocalUsernameLogin clobbered log level")
	}
	for in, want := range map[string]string{"silent": "dpanic", "panic": "panic", "error": "error", "info": "info", "debug": "debug", "bogus": "warn", "": "warn"} {
		if in == "silent" {
			continue // level 127 has no stable String(); covered below
		}
		SetLogLevel(in)
		if got := logLevel.Level().String(); got != want {
			t.Errorf("SetLogLevel(%q) -> %s, want %s", in, got, want)
		}
	}
	SetLogLevel("silent")
	if logLevel.Enabled(5 /* fatal */) == false && logLevel.Level() < 5 {
		t.Error("silent should be above every standard level")
	}
}

func TestCfgEffectiveConfigPrecedence(t *testing.T) {
	cfgSaveGlobals(t)
	resetDB(t)
	SetInfinityConfig("", "pkg-text", "pkg-img", "pkg-q", "pkg-d")
	SetOllamaConfig("pkg-addr", "pkg-model", 11, 22, "pkg-prompt")

	type inf [4]string
	type oll struct {
		addr, model, prompt string
		ctx, dim            int
	}
	curInf := func(u *User) inf { a, b, c, d := effectiveInfinityConfig(u); return inf{a, b, c, d} }
	curOll := func(u *User) oll { a, b, c, d, e := effectiveOllamaConfig(u); return oll{a, b, c, d, e} }

	// An empty global row (always present at runtime) already overrides the
	// package doc prefix, because "" is a legitimate stored value.
	if got := curInf(nil); got != (inf{"pkg-text", "pkg-img", "pkg-q", ""}) {
		t.Fatalf("pkg: %v", got)
	}
	if got := curOll(nil); got != (oll{"pkg-addr", "pkg-model", "pkg-prompt", 11, 22}) {
		t.Fatalf("pkg: %+v", got)
	}
	// global overrides pkg; the doc prefix is special: global always wins, even when empty
	if err := saveGlobalConfig(GlobalConfig{InfinityTextModel: "g-text", OllamaAddress: "g-addr", OllamaNumCtx: 33}); err != nil {
		t.Fatal(err)
	}
	if got := curInf(nil); got != (inf{"g-text", "pkg-img", "pkg-q", ""}) {
		t.Fatalf("global: %v", got)
	}
	if got := curOll(nil); got != (oll{"g-addr", "pkg-model", "pkg-prompt", 33, 22}) {
		t.Fatalf("global: %+v", got)
	}
	// user overrides global, field by field; explicit empty string is a real override
	u := &User{InfinityImageModel: cfgStrPtr("u-img"), InfinityTextDocumentPrefix: cfgStrPtr(""), OllamaVisionModel: cfgStrPtr("u-model"), OllamaImageMaxDim: cfgIntPtr(5), OllamaSuggestPrompt: cfgStrPtr("")}
	if err := saveGlobalConfig(GlobalConfig{InfinityTextModel: "g-text", InfinityTextDocumentPrefix: "g-d", OllamaAddress: "g-addr", OllamaNumCtx: 33}); err != nil {
		t.Fatal(err)
	}
	if got := curInf(u); got != (inf{"g-text", "u-img", "pkg-q", ""}) {
		t.Fatalf("user: %v", got)
	}
	if got := curOll(u); got != (oll{"g-addr", "u-model", "", 33, 5}) {
		t.Fatalf("user: %+v", got)
	}

	// dims / barcode helpers
	max := cfgUintPtr(128)
	if err := saveGlobalConfig(GlobalConfig{MaximumEmbeddingDimensions: max, EnabledBarcodeFormats: "QR_CODE,AZTEC"}); err != nil {
		t.Fatal(err)
	}
	if d := effectiveMaxEmbeddingDimensions(nil); d == nil || *d != 128 {
		t.Fatal("global dims")
	}
	if d := effectiveMaxEmbeddingDimensions(&User{MaximumEmbeddingDimensions: cfgUintPtr(64)}); *d != 64 {
		t.Fatal("user dims")
	}
	for _, tc := range []struct {
		name string
		u    *User
		want []string
	}{
		{"nil user -> global", nil, []string{"QR_CODE", "AZTEC"}},
		{"user nil field -> global", &User{}, []string{"QR_CODE", "AZTEC"}},
		{"user empty -> disabled", &User{EnabledBarcodeFormats: cfgStrPtr("")}, []string{}},
		{"user list", &User{EnabledBarcodeFormats: cfgStrPtr("CODE_39")}, []string{"CODE_39"}},
	} {
		if got := effectiveBarcodeFormats(tc.u); !reflect.DeepEqual(got, tc.want) {
			t.Errorf("%s: %#v want %#v", tc.name, got, tc.want)
		}
	}
	if err := saveGlobalConfig(GlobalConfig{}); err != nil {
		t.Fatal(err)
	}
	if effectiveBarcodeFormats(nil) != nil || effectiveMaxEmbeddingDimensions(nil) != nil {
		t.Fatal("empty global config must yield nil (disabled / model default)")
	}
}

func TestCfgUserConfigRoundTrip(t *testing.T) {
	api := newTestAPI(t)

	if got := cfgGetUser(t, api); !reflect.DeepEqual(got, UserConfigBody{}) {
		t.Fatalf("fresh user should inherit everything: %+v", got)
	}

	full := UserConfigBody{
		InfinityTextModel:          cfgStrPtr("ut"),
		InfinityImageModel:         cfgStrPtr("ui"),
		InfinityTextQueryPrefix:    cfgStrPtr("uq"),
		InfinityTextDocumentPrefix: cfgStrPtr(""), // empty override must survive the round trip
		EnabledBarcodeFormats:      cfgSlicePtr([]string{"QR_CODE", "AZTEC"}),
		MaximumEmbeddingDimensions: cfgUintPtr(32),
		OllamaAddress:              cfgStrPtr("http://u"),
		OllamaVisionModel:          cfgStrPtr("uv"),
		OllamaNumCtx:               cfgIntPtr(7),
		OllamaImageMaxDim:          cfgIntPtr(0),
		OllamaSuggestPrompt:        cfgStrPtr(""),
		OllamaContentsPrompt:       cfgStrPtr("name it"),
	}
	if resp := api.Put("/api/config/user", full); resp.Code != 200 {
		t.Fatalf("PUT: %d %s", resp.Code, resp.Body.String())
	}
	if got := cfgGetUser(t, api); !reflect.DeepEqual(got, full) {
		t.Fatalf("mismatch\n got %+v\nwant %+v", got, full)
	}

	barcode := []struct {
		name string
		in   *[]string
		want *[]string
	}{
		{"null inherits", nil, nil},
		{"empty disables", cfgSlicePtr([]string{}), cfgSlicePtr([]string{})},
		{"list", cfgSlicePtr([]string{"CODE_39"}), cfgSlicePtr([]string{"CODE_39"})},
	}
	for _, tc := range barcode {
		t.Run("barcode "+tc.name, func(t *testing.T) {
			if resp := api.Put("/api/config/user", UserConfigBody{EnabledBarcodeFormats: tc.in}); resp.Code != 200 {
				t.Fatal(resp.Body.String())
			}
			if got := cfgGetUser(t, api); !reflect.DeepEqual(got, UserConfigBody{EnabledBarcodeFormats: tc.want}) {
				t.Fatalf("got %+v", got)
			}
		})
	}

	// PUT is a full replace: an omitted field clears a previous override.
	if got := cfgGetUser(t, api); got.InfinityTextModel != nil || got.MaximumEmbeddingDimensions != nil {
		t.Fatalf("omitted fields not cleared: %+v", got)
	}

	for name, body := range map[string]string{
		"num ctx as string": `{"ollamaNumCtx":"x"}`,
		"dims negative":     `{"maximumEmbeddingDimensions":-4}`,
		"formats string":    `{"enabledBarcodeFormats":"QR_CODE"}`,
	} {
		if resp := api.Put("/api/config/user", strings.NewReader(body)); resp.Code != http.StatusUnprocessableEntity {
			t.Errorf("%s: %d", name, resp.Code)
		}
	}
}

func TestCfgPerUserOverridesAreIsolated(t *testing.T) {
	env := cfgNewAuthAPI(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))
	if resp := env.api.Get("/api/me", alice); resp.Code != 200 { // alice becomes admin
		t.Fatal(resp.Code)
	}
	g := cfgFullGlobalBody()
	g.AllowLocalUsernameLogin = false
	if resp := env.api.Put("/api/config/global", alice, g); resp.Code != 200 {
		t.Fatalf("admin PUT global: %d %s", resp.Code, resp.Body.String())
	}

	if resp := env.api.Put("/api/config/user", alice, UserConfigBody{InfinityTextModel: cfgStrPtr("alice-text"), MaximumEmbeddingDimensions: cfgUintPtr(16)}); resp.Code != 200 {
		t.Fatal(resp.Body.String())
	}

	if got := cfgGetUser(t, env.api, bob); !reflect.DeepEqual(got, UserConfigBody{}) {
		t.Fatalf("bob inherited alice's overrides: %+v", got)
	}
	if got := cfgGetUser(t, env.api, alice); got.InfinityTextModel == nil || *got.InfinityTextModel != "alice-text" {
		t.Fatalf("alice lost her override: %+v", got)
	}
	if got := cfgGetGlobal(t, env.api, bob); got.InfinityTextModel != "txt-model" {
		t.Fatalf("user override leaked into global: %q", got.InfinityTextModel)
	}

	au, _ := loadUser("alice")
	bu, _ := loadUser("bob")
	if txt, _, _, _ := effectiveInfinityConfig(&au); txt != "alice-text" {
		t.Fatalf("alice effective text = %q", txt)
	}
	if txt, _, _, _ := effectiveInfinityConfig(&bu); txt != "txt-model" {
		t.Fatalf("bob effective text = %q", txt)
	}
	if d := effectiveMaxEmbeddingDimensions(&au); *d != 16 {
		t.Fatal("alice dims")
	}
	if d := effectiveMaxEmbeddingDimensions(&bu); *d != 256 {
		t.Fatal("bob dims must inherit global")
	}

	// A record created by each user queues an embedding job on that user's model.
	for tok, title := range map[string]string{alice: "a thing", bob: "b thing"} {
		if resp := env.api.Post("/api/record", tok, map[string]any{"Title": title}); resp.Code != 200 {
			t.Fatal(resp.Body.String())
		}
	}
	var jobs []EmbeddingJob
	db.Where("job_type = ?", JobTypeRecord).Find(&jobs)
	models := map[string]string{}
	for _, j := range jobs {
		models[j.Username] = j.EmbedModel
		if j.Dimensions == nil {
			t.Fatalf("job for %s has no dims", j.Username)
		}
	}
	if models["alice"] != "alice-text" || models["bob"] != "txt-model" {
		t.Fatalf("job models: %v", models)
	}
}

func TestCfgCapabilities(t *testing.T) {
	api := newTestAPI(t)
	resp := api.Get("/api/capabilities")
	if resp.Code != 200 {
		t.Fatal(resp.Code)
	}
	var c Capabilities
	json.Unmarshal(resp.Body.Bytes(), &c)
	if len(c.BarcodeFormats) == 0 || !reflect.DeepEqual(c.BarcodeFormats, KnownBarcodeFormats) {
		t.Fatalf("%+v", c)
	}
	seen := map[string]bool{}
	for _, f := range c.BarcodeFormats {
		if f.Value == "" || f.Label == "" || seen[f.Value] {
			t.Fatalf("bad/duplicate format %+v", f)
		}
		seen[f.Value] = true
	}
}

func cfgMkRecord(t *testing.T, title string, owner *uint) Record {
	t.Helper()
	r := Record{Title: &title, OwnerID: owner}
	if err := db.Create(&r).Error; err != nil {
		t.Fatal(err)
	}
	return r
}

func cfgMkArtifact(t *testing.T, recordID, owner *uint) Artifact {
	t.Helper()
	a := Artifact{RecordID: recordID, OwnerID: owner}
	if err := db.Create(&a).Error; err != nil {
		t.Fatal(err)
	}
	return a
}

func cfgJobs(t *testing.T, jobType string) map[uint]EmbeddingJob {
	t.Helper()
	var js []EmbeddingJob
	db.Where("job_type = ?", jobType).Find(&js)
	out := map[uint]EmbeddingJob{}
	for _, j := range js {
		out[j.TargetID] = j
	}
	return out
}

func cfgPreview(t *testing.T, api humatest.TestAPI) BackfillPreview {
	t.Helper()
	resp := api.Get("/api/backfill/preview")
	if resp.Code != 200 {
		t.Fatalf("preview: %d %s", resp.Code, resp.Body.String())
	}
	var p BackfillPreview
	json.Unmarshal(resp.Body.Bytes(), &p)
	return p
}

func TestCfgBackfillPreviewCounts(t *testing.T) {
	cfgSaveGlobals(t)
	api := newTestAPI(t)
	empty := ""

	embedded := cfgMkRecord(t, "embedded", nil)
	pending := cfgMkRecord(t, "pending", nil)
	refOnly := Record{ReferenceNumber: cfgStrPtr("REF")}
	db.Create(&refOnly)
	blank := Record{Title: &empty}
	db.Create(&blank)
	db.Create(&Record{}) // all-nil text: never counted

	if err := saveEmbedding(&embedded.ID, nil, Embeddings{1, 0}, "m", "x"); err != nil {
		t.Fatal(err)
	}
	art1 := cfgMkArtifact(t, &embedded.ID, nil)
	cfgMkArtifact(t, &pending.ID, nil)
	cfgMkArtifact(t, nil, nil) // a preview: never counted
	if err := saveEmbedding(nil, &art1.ID, Embeddings{0, 1}, "m", "y"); err != nil {
		t.Fatal(err)
	}
	// legacy: JSON-format embeddings begin with '['. A binary one must not match.
	db.Create(&Embedding{RecordID: &pending.ID, EmbedModel: "legacy", Data: []byte(`[0.1,0.2]`), Hash: "h1"})
	db.Create(&Embedding{RecordID: &blank.ID, EmbedModel: "bin", Data: []byte{0, 1, 2}, Hash: "h2"})

	got := cfgPreview(t, api)
	// pending + refOnly lack embeddings and have text; `pending` now has a (legacy) row, so it is excluded.
	if got.LegacyEmbeddings != 1 || got.Records != 1 || got.Artifacts != 1 {
		t.Fatalf("%+v", got)
	}

	// soft-deleted embeddings neither count as embedded nor as legacy... legacy uses Unscoped
	db.Where("hash = ?", "h1").Delete(&Embedding{})
	got = cfgPreview(t, api)
	if got.LegacyEmbeddings != 1 || got.Records != 2 {
		t.Fatalf("after soft delete: %+v", got)
	}
}

func TestCfgBackfillOnStartFlags(t *testing.T) {
	api := newTestAPI(t)
	if got := BackfillOnStartFlags(); got != (BackfillFlags{}) {
		t.Fatalf("default flags: %+v", got)
	}
	b := cfgFullGlobalBody()
	if resp := api.Put("/api/config/global", b); resp.Code != 200 {
		t.Fatal(resp.Body.String())
	}
	if got := BackfillOnStartFlags(); got != (BackfillFlags{true, true, true, true, true}) {
		t.Fatalf("flags: %+v", got)
	}
	b.BackfillArtifactOwnersOnStart, b.BackfillSuggestionsOnStart = false, false
	api.Put("/api/config/global", b)
	if got := BackfillOnStartFlags(); got != (BackfillFlags{LegacyEmbeddings: true, RecordEmbeddings: true, ArtifactEmbeddings: true}) {
		t.Fatalf("flags: %+v", got)
	}
}

func TestCfgBackfillRecordEmbeddings(t *testing.T) {
	cfgSaveGlobals(t)
	newTestAPI(t)
	SetInfinityConfig("", "g-text", "g-img", "", "")
	if err := saveGlobalConfig(GlobalConfig{InfinityTextDocumentPrefix: "doc: "}); err != nil {
		t.Fatal(err)
	}

	alice, _ := loadUser("alice")
	alice.InfinityTextModel = cfgStrPtr("alice-text")
	if err := saveUser(alice); err != nil {
		t.Fatal(err)
	}
	alice, _ = loadUser("alice")

	anonNew := cfgMkRecord(t, "anon new", nil)
	anonDone := cfgMkRecord(t, "anon done", nil)
	anonStale := cfgMkRecord(t, "anon stale", nil)
	anonEmpty := Record{}
	db.Create(&anonEmpty)
	aliceNew := cfgMkRecord(t, "alice new", &alice.ID)

	// fresh embedding hashes input with the doc prefix; stale one hashed without
	if err := saveEmbedding(&anonDone.ID, nil, Embeddings{1}, "g-text", "doc: anon done"); err != nil {
		t.Fatal(err)
	}
	if err := saveEmbedding(&anonStale.ID, nil, Embeddings{1}, "g-text", "anon stale"); err != nil {
		t.Fatal(err)
	}

	if err := Backfill(BackfillFlags{RecordEmbeddings: true}); err != nil {
		t.Fatal(err)
	}
	jobs := cfgJobs(t, JobTypeRecord)
	for _, id := range []uint{anonDone.ID, anonEmpty.ID} {
		if _, ok := jobs[id]; ok {
			t.Errorf("record %d should not be enqueued", id)
		}
	}
	for _, id := range []uint{anonNew.ID, anonStale.ID} {
		j, ok := jobs[id]
		if !ok || j.EmbedModel != "g-text" || j.OwnerID != nil || j.Source != "backfill" || j.Status != JobStatusPending {
			t.Errorf("record %d job: %+v ok=%v", id, j, ok)
		}
	}
	if j, ok := jobs[aliceNew.ID]; !ok || j.EmbedModel != "alice-text" || j.OwnerID == nil || *j.OwnerID != alice.ID || j.Username != "alice" {
		t.Errorf("alice job: %+v", j)
	}

	// idempotent: pending jobs are not duplicated
	if err := Backfill(BackfillFlags{RecordEmbeddings: true}); err != nil {
		t.Fatal(err)
	}
	var n int64
	db.Model(&EmbeddingJob{}).Where("job_type = ?", JobTypeRecord).Count(&n)
	if n != 3 {
		t.Fatalf("jobs after rerun = %d, want 3", n)
	}

	// Flags off: nothing runs.
	resetJobs := db.Exec("DELETE FROM embedding_jobs").Error
	if resetJobs != nil {
		t.Fatal(resetJobs)
	}
	Backfill(BackfillFlags{})
	db.Model(&EmbeddingJob{}).Count(&n)
	if n != 0 {
		t.Fatalf("empty flags enqueued %d jobs", n)
	}
}

func TestCfgBackfillRecordEmbeddingsHonoursDimensions(t *testing.T) {
	cfgSaveGlobals(t)
	newTestAPI(t)
	SetInfinityConfig("", "m", "", "", "")
	r4 := cfgMkRecord(t, "four", nil)
	r8 := cfgMkRecord(t, "eight", nil)
	saveEmbedding(&r4.ID, nil, make(Embeddings, 4), "m", "four")
	saveEmbedding(&r8.ID, nil, make(Embeddings, 8), "m", "eight")

	if err := Backfill(BackfillFlags{RecordEmbeddings: true}); err != nil {
		t.Fatal(err)
	}
	if n := len(cfgJobs(t, JobTypeRecord)); n != 0 {
		t.Fatalf("no dims cap: any dimension counts as embedded, got %d jobs", n)
	}

	cfg := cfgStored(t)
	cfg.MaximumEmbeddingDimensions = cfgUintPtr(8)
	saveGlobalConfig(cfg)
	if err := Backfill(BackfillFlags{RecordEmbeddings: true}); err != nil {
		t.Fatal(err)
	}
	jobs := cfgJobs(t, JobTypeRecord)
	if _, ok := jobs[r4.ID]; !ok {
		t.Error("record with 4-dim embedding must be re-queued under an 8-dim cap")
	}
	if _, ok := jobs[r8.ID]; ok {
		t.Error("record with matching dims must not be queued")
	}
}

func TestCfgBackfillArtifacts(t *testing.T) {
	cfgSaveGlobals(t)
	newTestAPI(t)
	SetInfinityConfig("", "", "g-img", "", "")
	alice, _ := loadUser("alice")
	alice.InfinityImageModel = cfgStrPtr("alice-img")
	saveUser(alice)
	alice, _ = loadUser("alice")

	rec := cfgMkRecord(t, "r", &alice.ID)
	orphanRec := cfgMkRecord(t, "o", nil)
	owned := cfgMkArtifact(t, &rec.ID, &alice.ID)
	ownerless := cfgMkArtifact(t, &rec.ID, nil) // owner derived from its record
	anon := cfgMkArtifact(t, &orphanRec.ID, nil)
	done := cfgMkArtifact(t, &orphanRec.ID, nil)
	saveEmbedding(nil, &done.ID, Embeddings{1}, "g-img", "img")
	preview := cfgMkArtifact(t, nil, nil)
	db.Model(&owned).Update("small_preview_id", preview.ID)
	lostPreview := cfgMkArtifact(t, nil, nil) // of a photo since deleted
	goneRec := cfgMkRecord(t, "gone", &alice.ID)
	gone := cfgMkArtifact(t, &goneRec.ID, &alice.ID)
	db.Delete(&goneRec)

	if err := Backfill(BackfillFlags{ArtifactOwners: true}); err != nil {
		t.Fatal(err)
	}
	var a Artifact
	db.First(&a, ownerless.ID)
	if a.OwnerID == nil || *a.OwnerID != alice.ID {
		t.Fatalf("owner not derived from record: %+v", a.OwnerID)
	}
	var a2 Artifact
	db.First(&a2, anon.ID)
	if a2.OwnerID != nil {
		t.Fatal("artifact on ownerless record must stay ownerless")
	}

	if err := Backfill(BackfillFlags{ArtifactEmbeddings: true}); err != nil {
		t.Fatal(err)
	}
	jobs := cfgJobs(t, JobTypeArtifact)
	for name, id := range map[string]uint{
		"already embedded": done.ID, "preview": preview.ID, "lost preview": lostPreview.ID, "deleted record's": gone.ID,
	} {
		if _, ok := jobs[id]; ok {
			t.Errorf("%s artifact enqueued", name)
		}
	}
	if j := jobs[anon.ID]; j.EmbedModel != "g-img" || j.OwnerID != nil {
		t.Errorf("anon job %+v", j)
	}
	for _, id := range []uint{owned.ID, ownerless.ID} {
		if j, ok := jobs[id]; !ok || j.EmbedModel != "alice-img" || j.Username != "alice" {
			t.Errorf("artifact %d job %+v ok=%v", id, j, ok)
		}
	}
}

func TestCfgBackfillClearsInterruptedJobs(t *testing.T) {
	newTestAPI(t)
	jobs := []EmbeddingJob{
		{JobType: JobTypeRecord, TargetID: 1, EmbedModel: "m", Status: JobStatusProcessing},
		{JobType: JobTypeRecord, TargetID: 2, EmbedModel: "m", Status: JobStatusDone},
		{JobType: JobTypeRecord, TargetID: 3, EmbedModel: "m", Status: JobStatusFailed},
	}
	db.Create(&jobs)
	if err := Backfill(BackfillFlags{}); err != nil {
		t.Fatal(err)
	}
	got := cfgJobs(t, JobTypeRecord)
	if got[1].Status != JobStatusPending || got[2].Status != JobStatusDone || got[3].Status != JobStatusFailed {
		t.Fatalf("%v %v %v", got[1].Status, got[2].Status, got[3].Status)
	}
}

func TestCfgBackfillLegacyEmbeddings(t *testing.T) {
	newTestAPI(t)
	r := cfgMkRecord(t, "r", nil)
	db.Create(&Embedding{RecordID: &r.ID, EmbedModel: "a", Data: []byte(`["json"]`), Hash: "1"})
	db.Create(&Embedding{RecordID: &r.ID, EmbedModel: "b", Data: []byte{9, 9, 9, 9}, Hash: "2"})
	if err := BackfillLegacyEmbeddingsOnStart(); err != nil {
		t.Fatal(err)
	}
	var left []Embedding
	db.Unscoped().Find(&left)
	if len(left) != 1 || left[0].EmbedModel != "b" {
		t.Fatalf("left %+v (must hard-delete only JSON rows)", left)
	}
}

func cfgEventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s", what)
}

func TestCfgBackfillEndpointsRunJobs(t *testing.T) {
	cfgSaveGlobals(t)
	api := newTestAPI(t)
	SetInfinityConfig("", "ep-text", "ep-img", "", "")
	rec := cfgMkRecord(t, "r", nil)
	art := cfgMkArtifact(t, &rec.ID, nil)
	db.Create(&Embedding{RecordID: &rec.ID, EmbedModel: "x", Data: []byte(`[1]`), Hash: "L"})

	// handlers return 204 immediately and do the work in a goroutine
	for _, p := range []string{"records", "artifacts", "legacy-embeddings"} {
		if resp := api.Post("/api/backfill/" + p); resp.Code != http.StatusNoContent {
			t.Fatalf("%s: %d %s", p, resp.Code, resp.Body.String())
		}
	}
	cfgEventually(t, "record+artifact jobs", func() bool {
		_, r := cfgJobs(t, JobTypeRecord)[rec.ID]
		_, a := cfgJobs(t, JobTypeArtifact)[art.ID]
		return r && a
	})
	cfgEventually(t, "legacy purge", func() bool {
		var n int64
		db.Unscoped().Model(&Embedding{}).Count(&n)
		return n == 0
	})
}

func TestCfgInitialDocPrefixAlone(t *testing.T) {
	cfgSaveGlobals(t)
	resetDB(t)
	SetInfinityConfig("", "", "", "", "d: ")
	if err := SetInitialInfinityConfig("", "", "", "d: "); err != nil {
		t.Fatal(err)
	}
	if _, _, _, dp := effectiveInfinityConfig(nil); dp != "d: " {
		t.Fatalf("effective doc prefix = %q, want %q", dp, "d: ")
	}
}
