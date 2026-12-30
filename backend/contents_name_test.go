package backend

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

type namedThing struct {
	title, desc, ai string // ai is the name from its photo
	excluded        bool
	in              []namedThing
}

func mkThing(t *testing.T, parent *uint, owner *uint, thing namedThing) Record {
	t.Helper()
	ref := fmt.Sprintf("REF%d", time.Now().UnixNano())
	r := Record{ReferenceNumber: &ref, Title: &thing.title, Description: &thing.desc, ParentID: parent, OwnerID: owner, ExcludeFromSuggestionSearch: thing.excluded}
	if err := db.Create(&r).Error; err != nil {
		t.Fatal(err)
	}
	if thing.ai != "" {
		photo := cfgImageArtifact(t, &r.ID, owner, 2, 2)
		if err := saveSuggestion(photo.ID, "vision-m", "h", ItemSuggestions{Name: thing.ai}); err != nil {
			t.Fatal(err)
		}
	}
	for _, inside := range thing.in {
		mkThing(t, &r.ID, owner, inside)
	}
	return r
}

func pendingNamings() (ids []uint) {
	db.Model(&SuggestionJob{}).Where("status = ? AND record_id != 0", JobStatusPending).Order("id").Pluck("record_id", &ids)
	return
}

func runPendingJobs() {
	var ids []uint
	db.Model(&SuggestionJob{}).Where("status = ?", JobStatusPending).Pluck("id", &ids)
	for _, id := range ids {
		processSuggestionJob(id)
	}
}

func TestContentsListed(t *testing.T) {
	long := strings.Repeat("x", 500)
	many := func(n int) (out []namedThing) {
		for i := range n {
			out = append(out, namedThing{title: fmt.Sprintf("%03d %s", i, long)})
		}
		return
	}
	for _, c := range []struct {
		what         string
		in           []namedThing
		numCtx       int
		status, name string
		sent         string // to the AI; "" if it isn't asked
	}{
		{what: "nothing", status: "none"},
		{what: "only bare reference numbers", in: []namedThing{{}, {title: " \n"}}, status: "none"},
		{what: "one thing", in: []namedThing{{title: " Tent "}, {}}, status: "ready", name: "Tent"},
		{what: "several of one thing", in: []namedThing{{title: "Tent"}, {title: "Tent"}}, status: "ready", name: "Tent"},
		{what: "what each goes by", in: []namedThing{
			{title: "Tent", desc: "green", ai: "Bag"}, {desc: "Sheets", ai: "Pile"}, {ai: "Lamp"}, {title: "Tent"}, {title: "tent"},
		}, sent: "- Tent (x2)\n- Sheets\n- Lamp\n- tent"},
		{what: "AI text turned off", in: []namedThing{{title: "Tent"}, {title: "Rope"}, {ai: "Lamp", excluded: true}, {desc: "Sheets", ai: "Pile", excluded: true}}, sent: "- Tent\n- Rope\n- Sheets"},
		{what: "lines can't be forged", in: []namedThing{{title: "Tent\n- Gun\r\n\n- Knife"}, {title: "Rope"}}, sent: "- Tent - Gun - Knife\n- Rope"},
		{what: "long names are cut", in: []namedThing{{title: strings.Repeat("é", 500)}, {title: "Rope"}}, sent: "- " + strings.Repeat("é", 100) + "\n- Rope"},
		{what: "no more than fits", in: many(9), numCtx: 105, sent: "- 000 " + long[:96] + "\n- 001 " + long[:96]},
		{what: "an only thing in the only box inside", in: []namedThing{{in: []namedThing{{title: "Tent"}}}}, status: "ready", name: "Tent"},
	} {
		t.Run(c.what, func(t *testing.T) {
			f := cfgStartOllama(t)
			api := newTestAPI(t)
			cfgDrainSuggestionQueue(t)
			f.response = `{"name":" Camping Gear "}`
			if c.numCtx > 0 {
				saveGlobalConfig(GlobalConfig{OllamaNumCtx: c.numCtx})
			}
			box := mkThing(t, nil, nil, namedThing{desc: "Sterilite, 6 Qt.", in: c.in})
			get := func() (b ArtifactSuggestionBody) {
				json.Unmarshal(api.Get(fmt.Sprintf("/api/record/%d/suggestion", box.ID)).Body.Bytes(), &b)
				return
			}
			if c.sent == "" {
				if b := get(); b.Status != c.status || b.Name != c.name || len(pendingNamings()) != 0 {
					t.Fatalf("%+v, queued %v", b, pendingNamings())
				}
				return
			}
			// Asking again changes nothing.
			for range 2 {
				if b := get(); b.Status != "pending" || len(pendingNamings()) != 1 {
					t.Fatalf("%+v, queued %v", b, pendingNamings())
				}
			}
			runPendingJobs()
			for range 2 {
				if b := get(); b.Status != "ready" || b.Name != "Camping Gear" || len(pendingNamings()) != 0 {
					t.Fatalf("%+v, queued %v", b, pendingNamings())
				}
			}
			calls := f.generateCalls()
			if len(calls) != 1 || len(calls[0].Images) != 0 || calls[0].Prompt != ollamaContentsPrompt+"\n\nContents:\n"+c.sent {
				t.Fatalf("%d calls: %+v", len(calls), calls)
			}
		})
	}
}

func TestContentsNamedInnermostFirst(t *testing.T) {
	f := cfgStartOllama(t)
	api := newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	fakeInfinity(t, func(string) []float64 { return []float64{1, 2} })
	SetInfinityConfig("", "txt", "img", "", "")

	room := mkThing(t, nil, nil, namedThing{})
	shelf := mkThing(t, &room.ID, nil, namedThing{})
	box := mkThing(t, &shelf.ID, nil, namedThing{in: []namedThing{{title: "Tent"}, {title: "Rope"}}})
	mkThing(t, &shelf.ID, nil, namedThing{title: "Books", in: []namedThing{{title: "Atlas"}, {title: "Novel"}}})
	mkThing(t, &room.ID, nil, namedThing{title: "Chair"})
	state := func(r Record) ArtifactSuggestionBody {
		var b ArtifactSuggestionBody
		json.Unmarshal(api.Get(fmt.Sprintf("/api/record/%d/suggestion", r.ID)).Body.Bytes(), &b)
		return b
	}
	// Answers the jobs waiting, which must be only that of the record.
	name := func(r Record, name, sent string) {
		t.Helper()
		if got := pendingNamings(); len(got) != 1 || got[0] != r.ID {
			t.Fatalf("queued %v, want [%d]", got, r.ID)
		}
		f.mu.Lock()
		f.response, f.requests = `{"name":"`+name+`"}`, nil
		f.mu.Unlock()
		runPendingJobs()
		if calls := f.generateCalls(); len(calls) != 1 || !strings.HasSuffix(calls[0].Prompt, "\nContents:\n"+sent) {
			t.Fatalf("%+v", calls)
		}
	}
	settled := func(want string) {
		t.Helper()
		if b := state(room); b.Status != "ready" || b.Name != want || len(pendingNamings()) != 0 {
			t.Fatalf("%+v, queued %v", b, pendingNamings())
		}
	}

	if n, err := missingContentsNames(true); n != 3 || err != nil || len(pendingNamings()) != 0 {
		t.Fatalf("%d %v missing, queued %v", n, err, pendingNamings())
	}
	if b := state(room); b.Status != "pending" {
		t.Fatalf("%+v", b)
	}
	name(box, "Camping", "- Tent\n- Rope")
	name(shelf, "Leisure", "- Camping\n- Books")
	name(room, "Den", "- Leisure\n- Chair")
	settled("Den")

	// A change deep inside is worked outwards, and the old names stay meanwhile.
	db.Model(&Record{}).Where("title = 'Rope'").Update("title", "Stove")
	if b := state(room); b.Status != "stale" || b.Name != "Den" {
		t.Fatalf("%+v", b)
	}
	// The box's name comes out the same, so nothing further out needs anew.
	name(box, "Camping", "- Tent\n- Stove")
	settled("Den")

	// A photo's name counts once it is made, not before.
	lamp := mkThing(t, &box.ID, nil, namedThing{})
	photo := cfgImageArtifact(t, &lamp.ID, nil, 2, 2)
	EnqueueSuggestionJob(photo.ID, nil, "", "vision-m", "request")
	if b := state(room); b.Status != "stale" || len(pendingNamings()) != 0 {
		t.Fatalf("%+v, queued %v", b, pendingNamings())
	}
	f.mu.Lock()
	f.response = `{"name":"Lamp","description":"","quantity":null}`
	f.mu.Unlock()
	runPendingJobs()
	name(box, "Camping & Lamps", "- Tent\n- Stove\n- Lamp")
	name(shelf, "Leisure", "- Camping & Lamps\n- Books")
	settled("Den")

	// What can't be named holds up the rest only until it is given up on.
	db.Model(&Record{}).Where("title = 'Stove'").Update("title", "Axe")
	state(room)
	f.mu.Lock()
	f.status = 500
	f.mu.Unlock()
	for range maxSuggestionRetries {
		runPendingJobs()
		if b := state(room); b.Status != "stale" {
			t.Fatalf("%+v", b)
		}
		retryFailedSuggestionJobs()
	}
	runPendingJobs()
	if b := state(box); b.Status != "failed" || b.Error != "boom (http error 500 from Ollama)" || b.Name != "Camping & Lamps" {
		t.Fatalf("%+v", b)
	}
	settled("Den")
	f.mu.Lock()
	f.status = 0
	f.mu.Unlock()
	if resp := api.Post(fmt.Sprintf("/api/record/%d/suggestion", box.ID)); resp.Code != 202 {
		t.Fatal(resp.Code)
	}
	name(box, "Tools", "- Tent\n- Axe\n- Lamp")
	name(shelf, "Mixed", "- Tools\n- Books")
	name(room, "Den", "- Mixed\n- Chair")
	settled("Den")

	// Its own title ends the need for one, and what is out of it is out of the name.
	db.Model(&shelf).Update("title", "Shelf")
	state(room)
	name(room, "Study", "- Shelf\n- Chair")
	settled("Study")
	if n, err := missingContentsNames(true); n != 0 || err != nil {
		t.Fatalf("%d %v missing", n, err)
	}

	if resp := api.Delete(fmt.Sprintf("/api/record/%d", box.ID)); resp.Code >= 300 {
		t.Fatal(resp.Code)
	}
	var left int64
	db.Unscoped().Model(&ContentsName{}).Where("record_id = ?", box.ID).Count(&left)
	if left != 0 {
		t.Fatalf("%d names left of a deleted record", left)
	}
}

func TestContentsNamesPerOwner(t *testing.T) {
	f := cfgStartOllama(t)
	env := cfgNewAuthAPI(t)
	cfgDrainSuggestionQueue(t)
	alice, bob := cfgBearer(env.token(t, "alice")), cfgBearer(env.token(t, "bob"))
	env.api.Get("/api/me", alice)
	env.api.Get("/api/me", bob)
	au, _ := loadUser("alice")
	au.OllamaContentsPrompt = cfgStrPtr("alice's prompt")
	if err := saveUser(au); err != nil {
		t.Fatal(err)
	}
	box := mkThing(t, nil, &au.ID, namedThing{in: []namedThing{{title: "Tent"}, {title: "Rope"}}})
	path := fmt.Sprintf("/api/record/%d/suggestion", box.ID)
	for _, code := range []int{
		env.api.Get(path, bob).Code, env.api.Post(path, bob).Code,
		env.api.Get("/api/record/9999/suggestion", alice).Code, env.api.Post("/api/record/9999/suggestion", alice).Code,
	} {
		if code != 404 {
			t.Fatalf("got %d", code)
		}
	}
	if got := pendingNamings(); len(got) != 0 {
		t.Fatalf("queued %v", got)
	}

	if err := backfillContentsNames(); err != nil {
		t.Fatal(err)
	}
	var jobs []SuggestionJob
	db.Find(&jobs)
	if len(jobs) != 1 || jobs[0].RecordID != box.ID || jobs[0].Username != "alice" || *jobs[0].OwnerID != au.ID {
		t.Fatalf("%+v", jobs)
	}
	runPendingJobs()
	if calls := f.generateCalls(); len(calls) != 1 || calls[0].Prompt != "alice's prompt\n\nContents:\n- Tent\n- Rope" {
		t.Fatalf("%+v", calls)
	}
	var page SuggestionJobsPage
	json.Unmarshal(env.api.Get("/api/suggestions/jobs", alice).Body.Bytes(), &page)
	if len(page.Jobs) != 1 || page.Jobs[0].RecordID == nil || *page.Jobs[0].RecordID != box.ID || page.Jobs[0].ArtifactID != 0 {
		t.Fatalf("%+v", page)
	}
	if err := nameContainersOf(context.WithValue(dbCtx, usernameContextKey, "alice"), SuggestionJob{ArtifactID: 9999}); err != nil {
		t.Fatal(err)
	}
}
