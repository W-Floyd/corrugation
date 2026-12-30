package backend

import (
	"context"
	"encoding/json"
	"fmt"
	"slices"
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
		{what: "what doesn't fit is left out evenly", in: many(9), numCtx: 155, sent: "- 002 " + long[:96] + "\n- 005 " + long[:96] + "\n- 008 " + long[:96]},
		{what: "everything at any depth, nearest first", in: []namedThing{
			{desc: "Sterilite", ai: "Clear Box", in: []namedThing{{title: "Rope"}, {in: []namedThing{{title: "Peg"}, {title: "Tent"}}}}},
			{title: "Books", in: []namedThing{{title: "Atlas"}}},
			{excluded: true, in: []namedThing{{title: "Stove"}}},
			{title: "Tent"},
		}, sent: "- Books\n- Tent (x2)\n- Rope\n- Atlas\n- Stove\n- Peg"},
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

func TestContentsNamesKeptCurrent(t *testing.T) {
	f := cfgStartOllama(t)
	api := newTestAPI(t)
	cfgDrainSuggestionQueue(t)
	fakeInfinity(t, func(string) []float64 { return []float64{1, 2} })
	SetInfinityConfig("", "txt", "img", "", "")

	// The title in between doesn't cut the room off from what is deeper.
	room := mkThing(t, nil, nil, namedThing{})
	shelf := mkThing(t, &room.ID, nil, namedThing{title: "Shelf"})
	box := mkThing(t, &shelf.ID, nil, namedThing{in: []namedThing{{title: "Tent"}, {title: "Rope"}}})
	state := func(r Record) ArtifactSuggestionBody {
		var b ArtifactSuggestionBody
		json.Unmarshal(api.Get(fmt.Sprintf("/api/record/%d/suggestion", r.ID)).Body.Bytes(), &b)
		return b
	}
	answer := func(status int, name string) {
		f.mu.Lock()
		f.status, f.requests, f.response = status, nil, `{"name":"`+name+`","description":"","quantity":null}`
		f.mu.Unlock()
	}
	queued := func(want ...uint) {
		t.Helper()
		if got := pendingNamings(); !slices.Equal(got, want) {
			t.Fatalf("queued %v, want %v", got, want)
		}
	}
	expect := func(r Record, status, name string) {
		t.Helper()
		if b := state(r); b.Status != status || b.Name != name {
			t.Fatalf("%+v, want %s %q", b, status, name)
		}
	}

	if n, err := missingContentsNames(true); n != 2 || err != nil {
		t.Fatalf("%d %v missing", n, err)
	}
	queued()
	expect(room, "pending", "")
	queued(room.ID)
	answer(0, "Den")
	runPendingJobs()
	expect(room, "ready", "Den")
	expect(box, "pending", "")
	queued(box.ID)
	answer(0, "Camping")
	runPendingJobs()
	// The box's new name is nothing to the room.
	expect(room, "ready", "Den")
	expect(box, "ready", "Camping")
	queued()

	// A photo's name counts once it is made, not before, for all that it is in.
	lamp := mkThing(t, &box.ID, nil, namedThing{})
	photo := cfgImageArtifact(t, &lamp.ID, nil, 2, 2)
	EnqueueSuggestionJob(photo.ID, nil, "", "vision-m", "request")
	expect(room, "stale", "Den")
	expect(box, "stale", "Camping")
	queued()
	answer(0, "Lamp")
	runPendingJobs()
	queued(box.ID, room.ID)
	answer(0, "New")
	runPendingJobs()
	calls := f.generateCalls()
	if len(calls) != 2 || !strings.HasSuffix(calls[0].Prompt, "\nContents:\n- Tent\n- Rope\n- Lamp") ||
		!strings.HasSuffix(calls[1].Prompt, "\nContents:\n- Shelf\n- Tent\n- Rope\n- Lamp") {
		t.Fatalf("%+v", calls)
	}
	expect(room, "ready", "New")
	expect(box, "ready", "New")

	// The old name stays with a failure, which isn't retried for ever.
	db.Model(&Record{}).Where("title = 'Rope'").Update("title", "Axe")
	expect(box, "stale", "New")
	answer(500, "")
	for range maxSuggestionRetries {
		runPendingJobs()
		expect(box, "stale", "New")
		retryFailedSuggestionJobs()
	}
	runPendingJobs()
	if b := state(box); b.Status != "failed" || b.Error != "boom (http error 500 from Ollama)" || b.Name != "New" {
		t.Fatalf("%+v", b)
	}
	queued()
	if resp := api.Post(fmt.Sprintf("/api/record/%d/suggestion", box.ID)); resp.Code != 202 {
		t.Fatal(resp.Code)
	}
	queued(box.ID)
	answer(0, "Tools")
	runPendingJobs()
	expect(box, "ready", "Tools")
	if n, err := missingContentsNames(true); n != 1 || err != nil {
		t.Fatalf("%d %v missing", n, err)
	}

	// Never saved, but a loop must not hang it.
	db.Model(&room).Update("parent_id", box.ID)
	state(room)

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
	if err := nameContainersOf(context.WithValue(dbCtx, usernameContextKey, "alice"), 9999); err != nil {
		t.Fatal(err)
	}
}
