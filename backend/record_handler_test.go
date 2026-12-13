package backend

import (
	"encoding/json"
	"fmt"
	"net/http"
	"slices"
	"testing"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/humatest"
)

// recUser is the username injected by recAPI's middleware; reset per test.
var recUser string

// recAPI is newTestAPI plus a stand-in for the auth middleware: requests run
// as recUser, so owner-scoped behaviour (per-owner ref uniqueness) is reachable.
func recAPI(t *testing.T, user string) humatest.TestAPI {
	t.Helper()
	resetDB(t)
	recUser = user
	t.Cleanup(func() { recUser = "" })
	_, api := humatest.New(t)
	api.UseMiddleware(func(ctx huma.Context, next func(huma.Context)) {
		if recUser != "" {
			ctx = huma.WithValue(ctx, usernameContextKey, recUser)
		}
		next(ctx)
	})
	RegisterHandlers(api)
	return api
}

type recBody = map[string]any

func recMustCode(t *testing.T, want int, _ any, code int, body string) {
	t.Helper()
	if code != want {
		t.Fatalf("status %d, want %d: %s", code, want, body)
	}
}

func recCreate(t *testing.T, api humatest.TestAPI, b recBody) Record {
	t.Helper()
	resp := api.Post("/api/record", b)
	recMustCode(t, http.StatusOK, nil, resp.Code, resp.Body.String())
	var r Record
	if err := json.Unmarshal(resp.Body.Bytes(), &r); err != nil {
		t.Fatal(err)
	}
	if r.ID == 0 {
		t.Fatalf("created record has no ID: %s", resp.Body.String())
	}
	return r
}

func recGet(t *testing.T, api humatest.TestAPI, id uint) Record {
	t.Helper()
	resp := api.Get(fmt.Sprintf("/api/record/%d", id))
	recMustCode(t, http.StatusOK, nil, resp.Code, resp.Body.String())
	var r Record
	if err := json.Unmarshal(resp.Body.Bytes(), &r); err != nil {
		t.Fatal(err)
	}
	return r
}

func recList(t *testing.T, api humatest.TestAPI, query string) []Record {
	t.Helper()
	resp := api.Get("/api/records?" + query)
	recMustCode(t, http.StatusOK, nil, resp.Code, resp.Body.String())
	var rs []Record
	if err := json.Unmarshal(resp.Body.Bytes(), &rs); err != nil {
		t.Fatal(err)
	}
	return rs
}

func recIDs(rs []Record) []uint {
	ids := make([]uint, 0, len(rs))
	for _, r := range rs {
		ids = append(ids, r.ID)
	}
	slices.Sort(ids)
	return ids
}

func recNextRef(t *testing.T, api humatest.TestAPI, q string) uint {
	t.Helper()
	resp := api.Get("/api/records/nextref" + q)
	recMustCode(t, http.StatusOK, nil, resp.Code, resp.Body.String())
	var n uint
	if err := json.Unmarshal(resp.Body.Bytes(), &n); err != nil {
		t.Fatal(err)
	}
	return n
}

func recStr(s string) *string { return &s }

func TestRecordCreateGet(t *testing.T) {
	api := newTestAPI(t)
	cr := recCreate(t, api, recBody{"Title": "Box", "Description": "d", "Quantity": 3, "ReferenceNumber": "7"})
	got := recGet(t, api, cr.ID)
	if got.Title == nil || *got.Title != "Box" || got.Description == nil || *got.Description != "d" ||
		got.Quantity == nil || *got.Quantity != 3 || got.ReferenceNumber == nil || *got.ReferenceNumber != "7" {
		t.Fatalf("round-trip mismatch: %+v", got)
	}
	if got.ParentID != nil {
		t.Fatalf("expected top-level, got parent %d", *got.ParentID)
	}

	resp := api.Get("/api/record/" + fmt.Sprint(cr.ID))
	if resp.Header().Get("ETag") == "" {
		t.Fatal("missing ETag")
	}

	// empty body is a valid record
	recCreate(t, api, recBody{})
}

func TestRecordCreateErrors(t *testing.T) {
	tests := []struct {
		name string
		body recBody
		want int
	}{
		{"missing parent", recBody{"Title": "x", "ParentID": 9999}, http.StatusNotFound},
		{"missing artifact", recBody{"Artifacts": []uint{9999}}, http.StatusNotFound},
		{"duplicate ref", recBody{"ReferenceNumber": "5"}, http.StatusConflict},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := recAPI(t, "alice")
			recCreate(t, api, recBody{"ReferenceNumber": "5"})
			resp := api.Post("/api/record", tc.body)
			if resp.Code != tc.want {
				t.Fatalf("status %d want %d: %s", resp.Code, tc.want, resp.Body.String())
			}
			// failed create must not leave a row behind
			if n := len(recList(t, api, "global=true")); n != 1 {
				t.Fatalf("expected 1 record, have %d", n)
			}
		})
	}
}

func TestRecordGetNotFound(t *testing.T) {
	api := newTestAPI(t)
	if resp := api.Get("/api/record/12345"); resp.Code != http.StatusNotFound {
		t.Fatalf("status %d", resp.Code)
	}
}

func TestRecordReplaceVsPatch(t *testing.T) {
	tests := []struct {
		name    string
		method  string
		body    recBody
		title   *string
		desc    *string
		qty     *uint
		wantRef *string
	}{
		{"PUT clears omitted fields", http.MethodPut, recBody{"Title": "new"}, recStr("new"), nil, nil, nil},
		{"PATCH keeps omitted fields", http.MethodPatch, recBody{"Title": "new"}, recStr("new"), recStr("desc"), func() *uint { v := uint(4); return &v }(), recStr("11")},
		{"PATCH description only", http.MethodPatch, recBody{"Description": "x"}, recStr("title"), recStr("x"), func() *uint { v := uint(4); return &v }(), recStr("11")},
		{"PATCH quantity only", http.MethodPatch, recBody{"Quantity": 9}, recStr("title"), recStr("desc"), func() *uint { v := uint(9); return &v }(), recStr("11")},
		{"PUT replaces all", http.MethodPut, recBody{"Title": "t2", "Description": "d2", "Quantity": 5, "ReferenceNumber": "12"}, recStr("t2"), recStr("d2"), func() *uint { v := uint(5); return &v }(), recStr("12")},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := newTestAPI(t)
			r := recCreate(t, api, recBody{"Title": "title", "Description": "desc", "Quantity": 4, "ReferenceNumber": "11"})
			path := fmt.Sprintf("/api/record/%d", r.ID)
			var code int
			var raw string
			if tc.method == http.MethodPut {
				resp := api.Put(path, tc.body)
				code, raw = resp.Code, resp.Body.String()
			} else {
				resp := api.Patch(path, tc.body)
				code, raw = resp.Code, resp.Body.String()
			}
			recMustCode(t, http.StatusOK, nil, code, raw)
			got := recGet(t, api, r.ID)
			eq := func(a, b *string) bool { return (a == nil && b == nil) || (a != nil && b != nil && *a == *b) }
			if !eq(got.Title, tc.title) || !eq(got.Description, tc.desc) || !eq(got.ReferenceNumber, tc.wantRef) {
				t.Fatalf("persisted mismatch: %+v", got)
			}
			if (got.Quantity == nil) != (tc.qty == nil) || (got.Quantity != nil && *got.Quantity != *tc.qty) {
				t.Fatalf("quantity mismatch: %v want %v", got.Quantity, tc.qty)
			}
		})
	}
}

func TestRecordUpdateErrors(t *testing.T) {
	tests := []struct {
		name   string
		method string
		id     string // "" = the second record
		body   recBody
		want   int
	}{
		{"PUT missing record", http.MethodPut, "9999", recBody{"Title": "x"}, http.StatusNotFound},
		{"PATCH missing record", http.MethodPatch, "9999", recBody{"Title": "x"}, http.StatusNotFound},
		{"PUT duplicate ref", http.MethodPut, "", recBody{"ReferenceNumber": "1"}, http.StatusConflict},
		{"PATCH duplicate ref", http.MethodPatch, "", recBody{"ReferenceNumber": "1"}, http.StatusConflict},
		{"PUT missing parent", http.MethodPut, "", recBody{"ParentID": 9999}, http.StatusNotFound},
		{"PATCH missing parent", http.MethodPatch, "", recBody{"ParentID": 9999}, http.StatusNotFound},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := recAPI(t, "alice")
			recCreate(t, api, recBody{"ReferenceNumber": "1"})
			b := recCreate(t, api, recBody{"ReferenceNumber": "2"})
			id := tc.id
			if id == "" {
				id = fmt.Sprint(b.ID)
			}
			var code int
			var raw string
			if tc.method == http.MethodPut {
				resp := api.Put("/api/record/"+id, tc.body)
				code, raw = resp.Code, resp.Body.String()
			} else {
				resp := api.Patch("/api/record/"+id, tc.body)
				code, raw = resp.Code, resp.Body.String()
			}
			if code != tc.want {
				t.Fatalf("status %d want %d: %s", code, tc.want, raw)
			}
			// rejected update must leave the record untouched
			got := recGet(t, api, b.ID)
			if got.ReferenceNumber == nil || *got.ReferenceNumber != "2" || got.ParentID != nil {
				t.Fatalf("record mutated by failed update: %+v", got)
			}
		})
	}
}

func TestRecordSameRefOnSelfAllowed(t *testing.T) {
	api := recAPI(t, "alice")
	r := recCreate(t, api, recBody{"ReferenceNumber": "3"})
	for _, m := range []string{http.MethodPut, http.MethodPatch} {
		path := fmt.Sprintf("/api/record/%d", r.ID)
		body := recBody{"ReferenceNumber": "3", "Title": m}
		var code int
		if m == http.MethodPut {
			code = api.Put(path, body).Code
		} else {
			code = api.Patch(path, body).Code
		}
		if code != http.StatusOK {
			t.Fatalf("%s re-saving own ref: %d", m, code)
		}
	}
}

func TestRecordReparent(t *testing.T) {
	// chain: a -> b -> c, plus sibling root d.
	tests := []struct {
		name   string
		method string
		move   string // record to move
		toKey  string // "" omits ParentID
		wantOK bool
		// wantParent: "" top-level, else key
		wantParent string
	}{
		{"PATCH b under d", http.MethodPatch, "b", "d", true, "d"},
		{"PUT c under a", http.MethodPut, "c", "a", true, "a"},
		{"PUT omitting ParentID moves to top level", http.MethodPut, "b", "", true, ""},
		{"PATCH omitting ParentID keeps parent", http.MethodPatch, "b", "", true, "a"},
		{"PATCH under own descendant", http.MethodPatch, "a", "c", false, ""},
		{"PUT under own descendant", http.MethodPut, "a", "c", false, ""},
		{"PATCH under itself", http.MethodPatch, "b", "b", false, "a"},
		{"PUT under itself", http.MethodPut, "b", "b", false, "a"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := newTestAPI(t)
			a := recCreate(t, api, recBody{"Title": "a"})
			b := recCreate(t, api, recBody{"Title": "b", "ParentID": a.ID})
			c := recCreate(t, api, recBody{"Title": "c", "ParentID": b.ID})
			d := recCreate(t, api, recBody{"Title": "d"})
			ids := map[string]uint{"a": a.ID, "b": b.ID, "c": c.ID, "d": d.ID}

			body := recBody{}
			if tc.toKey != "" {
				body["ParentID"] = ids[tc.toKey]
			}
			path := fmt.Sprintf("/api/record/%d", ids[tc.move])
			var code int
			var raw string
			if tc.method == http.MethodPut {
				resp := api.Put(path, body)
				code, raw = resp.Code, resp.Body.String()
			} else {
				resp := api.Patch(path, body)
				code, raw = resp.Code, resp.Body.String()
			}
			if tc.wantOK {
				recMustCode(t, http.StatusOK, nil, code, raw)
			} else {
				if code < 400 || code >= 500 {
					t.Fatalf("expected 4xx, got %d: %s", code, raw)
				}
			}
			got := recGet(t, api, ids[tc.move])
			switch {
			case tc.wantParent == "" && got.ParentID != nil:
				t.Fatalf("expected top-level, parent=%d", *got.ParentID)
			case tc.wantParent != "" && (got.ParentID == nil || *got.ParentID != ids[tc.wantParent]):
				t.Fatalf("parent=%v want %s", got.ParentID, tc.wantParent)
			}
		})
	}
}

func TestRecordPatchParentZeroToWorld(t *testing.T) {
	api := newTestAPI(t)
	p := recCreate(t, api, recBody{"Title": "p"})
	c := recCreate(t, api, recBody{"Title": "c", "ParentID": p.ID})
	resp := api.Patch(fmt.Sprintf("/api/record/%d", c.ID), recBody{"ParentID": 0})
	recMustCode(t, http.StatusOK, nil, resp.Code, resp.Body.String())
	if got := recGet(t, api, c.ID); got.ParentID != nil {
		t.Fatalf("parent=%d", *got.ParentID)
	}
}

func TestRecordPutParentZero(t *testing.T) {
	api := newTestAPI(t)
	p := recCreate(t, api, recBody{"Title": "p"})
	c := recCreate(t, api, recBody{"Title": "c", "ParentID": p.ID})
	resp := api.Put(fmt.Sprintf("/api/record/%d", c.ID), recBody{"ParentID": 0})
	if resp.Code >= 500 {
		t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
	}
	if resp.Code == http.StatusOK {
		if got := recGet(t, api, c.ID); got.ParentID != nil {
			t.Fatalf("parent=%d, want top-level", *got.ParentID)
		}
	}
}

func TestRecordListScopes(t *testing.T) {
	// root1 -> mid -> leaf -> deep ; root2 standalone
	build := func(t *testing.T) (humatest.TestAPI, map[string]uint) {
		api := newTestAPI(t)
		r1 := recCreate(t, api, recBody{"Title": "root1"})
		r2 := recCreate(t, api, recBody{"Title": "root2"})
		mid := recCreate(t, api, recBody{"Title": "mid", "ParentID": r1.ID})
		leaf := recCreate(t, api, recBody{"Title": "leaf", "ParentID": mid.ID})
		deep := recCreate(t, api, recBody{"Title": "deep", "ParentID": leaf.ID})
		return api, map[string]uint{"r1": r1.ID, "r2": r2.ID, "mid": mid.ID, "leaf": leaf.ID, "deep": deep.ID}
	}
	tests := []struct {
		name  string
		query func(ids map[string]uint) string
		want  []string
	}{
		{"default is top level", func(map[string]uint) string { return "" }, []string{"r1", "r2"}},
		{"id=0 is top level", func(map[string]uint) string { return "id=0" }, []string{"r1", "r2"}},
		{"global", func(map[string]uint) string { return "global=true" }, []string{"r1", "r2", "mid", "leaf", "deep"}},
		{"global ignores id", func(ids map[string]uint) string { return fmt.Sprintf("global=true&id=%d", ids["mid"]) }, []string{"r1", "r2", "mid", "leaf", "deep"}},
		{"id only", func(ids map[string]uint) string { return fmt.Sprintf("id=%d", ids["r1"]) }, []string{"r1"}},
		{"childrenDepth=1", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&childrenDepth=1", ids["r1"]) }, []string{"r1", "mid"}},
		{"childrenDepth=2", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&childrenDepth=2", ids["r1"]) }, []string{"r1", "mid", "leaf"}},
		{"childrenDepth=3", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&childrenDepth=3", ids["r1"]) }, []string{"r1", "mid", "leaf", "deep"}},
		{"childrenDepth=-1 unlimited", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&childrenDepth=-1", ids["r1"]) }, []string{"r1", "mid", "leaf", "deep"}},
		{"childrenDepth on leaf", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&childrenDepth=-1", ids["deep"]) }, []string{"deep"}},
		{"parentDepth=1", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&parentDepth=1", ids["deep"]) }, []string{"deep", "leaf"}},
		{"parentDepth=-1 unlimited", func(ids map[string]uint) string { return fmt.Sprintf("id=%d&parentDepth=-1", ids["deep"]) }, []string{"deep", "leaf", "mid", "r1"}},
		{"parent+children", func(ids map[string]uint) string {
			return fmt.Sprintf("id=%d&parentDepth=1&childrenDepth=2", ids["leaf"])
		}, []string{"leaf", "deep", "mid"}},
		{"id=0 childrenDepth=-1", func(map[string]uint) string { return "id=0&childrenDepth=-1" }, []string{"r1", "r2", "mid", "leaf", "deep"}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api, ids := build(t)
			got := recIDs(recList(t, api, tc.query(ids)))
			var want []uint
			for _, k := range tc.want {
				want = append(want, ids[k])
			}
			slices.Sort(want)
			if !slices.Equal(got, want) {
				t.Fatalf("got %v want %v (ids %v)", got, want, ids)
			}
		})
	}
}

func TestRecordListMissingID(t *testing.T) {
	api := newTestAPI(t)
	if resp := api.Get("/api/records?id=9999"); resp.Code != http.StatusNotFound {
		t.Fatalf("status %d: %s", resp.Code, resp.Body.String())
	}
}

func TestRecordListNoDuplicates(t *testing.T) {
	api := newTestAPI(t)
	p := recCreate(t, api, recBody{"Title": "p"})
	for i := 0; i < 3; i++ {
		recCreate(t, api, recBody{"ParentID": p.ID})
	}
	ids := recIDs(recList(t, api, fmt.Sprintf("id=%d&childrenDepth=-1", p.ID)))
	if len(ids) != 4 || len(slices.Compact(slices.Clone(ids))) != 4 {
		t.Fatalf("ids %v", ids)
	}
}

func TestRecordNextRef(t *testing.T) {
	api := newTestAPI(t)
	if n := recNextRef(t, api, ""); n != 1 {
		t.Fatalf("empty: %d", n)
	}
	a := recCreate(t, api, recBody{"ReferenceNumber": "1"})
	b := recCreate(t, api, recBody{"ReferenceNumber": "2"})
	recCreate(t, api, recBody{"ReferenceNumber": "4"})
	recCreate(t, api, recBody{"ReferenceNumber": "ABC-1"}) // non-numeric ignored
	recCreate(t, api, recBody{"Title": "no ref"})
	if n := recNextRef(t, api, ""); n != 3 {
		t.Fatalf("gap at 3: got %d", n)
	}
	if n := recNextRef(t, api, fmt.Sprintf("?excludeIDs=%d", b.ID)); n != 2 {
		t.Fatalf("excludeIDs: got %d", n)
	}
	if n := recNextRef(t, api, fmt.Sprintf("?excludeIDs=%d&excludeIDs=%d", a.ID, b.ID)); n != 1 {
		t.Fatalf("exclude both: got %d", n)
	}

	// delete A: lowest gap becomes 1; fill 3 and 1, next is 5
	if resp := api.Delete(fmt.Sprintf("/api/record/%d", a.ID)); resp.Code >= 300 {
		t.Fatal(resp.Body.String())
	}
	if n := recNextRef(t, api, ""); n != 1 {
		t.Fatalf("after delete: %d", n)
	}
	recCreate(t, api, recBody{"ReferenceNumber": "1"})
	recCreate(t, api, recBody{"ReferenceNumber": "3"})
	if n := recNextRef(t, api, ""); n != 5 {
		t.Fatalf("contiguous run: %d", n)
	}
}

func TestRecordNextRefIgnoresWhitespaceAndLeadingZeros(t *testing.T) {
	api := newTestAPI(t)
	recCreate(t, api, recBody{"ReferenceNumber": " 1 "})
	recCreate(t, api, recBody{"ReferenceNumber": "2"})
	if n := recNextRef(t, api, ""); n != 3 {
		t.Fatalf("got %d", n)
	}
}

func TestRecordRefUniquePerOwner(t *testing.T) {
	api := recAPI(t, "alice")
	r := recCreate(t, api, recBody{"ReferenceNumber": "1"})
	if resp := api.Post("/api/record", recBody{"ReferenceNumber": "1"}); resp.Code != http.StatusConflict {
		t.Fatalf("dup create: %d", resp.Code)
	}

	recUser = "bob"
	b := recCreate(t, api, recBody{"ReferenceNumber": "1"})
	if got := recIDs(recList(t, api, "global=true")); !slices.Equal(got, []uint{b.ID}) {
		t.Fatalf("bob sees %v", got)
	}
	if resp := api.Get(fmt.Sprintf("/api/record/%d", r.ID)); resp.Code != http.StatusNotFound {
		t.Fatalf("cross-owner GET: %d", resp.Code)
	}
	if resp := api.Delete(fmt.Sprintf("/api/record/%d", r.ID)); resp.Code != http.StatusNotFound {
		t.Fatalf("cross-owner DELETE: %d", resp.Code)
	}

	// freed by delete
	recUser = "alice"
	if resp := api.Delete(fmt.Sprintf("/api/record/%d", r.ID)); resp.Code >= 300 {
		t.Fatal(resp.Body.String())
	}
	recCreate(t, api, recBody{"ReferenceNumber": "1"})
}

func TestRecordRefUniqueAnonymous(t *testing.T) {
	api := newTestAPI(t)
	recCreate(t, api, recBody{"ReferenceNumber": "1"})
	if resp := api.Post("/api/record", recBody{"ReferenceNumber": "1"}); resp.Code != http.StatusConflict {
		t.Fatalf("POST dup: %d", resp.Code)
	}
	other := recCreate(t, api, recBody{"ReferenceNumber": "2"})
	path := fmt.Sprintf("/api/record/%d", other.ID)
	if resp := api.Put(path, recBody{"ReferenceNumber": "1"}); resp.Code != http.StatusConflict {
		t.Fatalf("PUT dup: %d", resp.Code)
	}
	if resp := api.Patch(path, recBody{"ReferenceNumber": "1"}); resp.Code != http.StatusConflict {
		t.Fatalf("PATCH dup: %d", resp.Code)
	}
}

func TestRecordDelete(t *testing.T) {
	// gp -> p -> {c1, c2 -> gc}
	tests := []struct {
		name       string
		del        string
		wantParent map[string]string // survivor -> expected parent key ("" top-level)
	}{
		{"middle reparents children to grandparent", "p", map[string]string{"gp": "", "c1": "gp", "c2": "gp", "gc": "c2"}},
		{"root promotes children to top level", "gp", map[string]string{"p": "", "c1": "p", "c2": "p", "gc": "c2"}},
		{"leaf", "gc", map[string]string{"gp": "", "p": "gp", "c1": "p", "c2": "p"}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			api := newTestAPI(t)
			gp := recCreate(t, api, recBody{"Title": "gp"})
			p := recCreate(t, api, recBody{"Title": "p", "ParentID": gp.ID})
			c1 := recCreate(t, api, recBody{"Title": "c1", "ParentID": p.ID})
			c2 := recCreate(t, api, recBody{"Title": "c2", "ParentID": p.ID})
			gc := recCreate(t, api, recBody{"Title": "gc", "ParentID": c2.ID})
			ids := map[string]uint{"gp": gp.ID, "p": p.ID, "c1": c1.ID, "c2": c2.ID, "gc": gc.ID}

			resp := api.Delete(fmt.Sprintf("/api/record/%d", ids[tc.del]))
			if resp.Code >= 300 {
				t.Fatalf("delete: %d %s", resp.Code, resp.Body.String())
			}
			if r := api.Get(fmt.Sprintf("/api/record/%d", ids[tc.del])); r.Code != http.StatusNotFound {
				t.Fatalf("deleted record still readable: %d", r.Code)
			}
			// hard delete: reference number must be reusable, row gone even when unscoped
			var n int64
			db.Unscoped().Model(&Record{}).Where("id = ?", ids[tc.del]).Count(&n)
			if n != 0 {
				t.Fatal("row not hard-deleted")
			}
			for k, wantParent := range tc.wantParent {
				got := recGet(t, api, ids[k])
				switch {
				case wantParent == "" && got.ParentID != nil:
					t.Fatalf("%s parent=%d want top-level", k, *got.ParentID)
				case wantParent != "" && (got.ParentID == nil || *got.ParentID != ids[wantParent]):
					t.Fatalf("%s parent=%v want %s", k, got.ParentID, wantParent)
				}
			}
			if got := len(recList(t, api, "global=true")); got != len(tc.wantParent) {
				t.Fatalf("remaining %d want %d", got, len(tc.wantParent))
			}
		})
	}
}

func TestRecordDeleteNonExistent(t *testing.T) {
	api := newTestAPI(t)
	r := recCreate(t, api, recBody{})
	for _, id := range []string{"9999", fmt.Sprint(r.ID)} {
		resp := api.Delete("/api/record/" + id)
		if id == "9999" {
			if resp.Code != http.StatusNotFound {
				t.Fatalf("status %d", resp.Code)
			}
			continue
		}
		if resp.Code >= 300 {
			t.Fatalf("status %d", resp.Code)
		}
		if resp = api.Delete("/api/record/" + id); resp.Code != http.StatusNotFound {
			t.Fatalf("second delete: %d", resp.Code)
		}
	}
}

func TestRecordIDZeroNotAddressable(t *testing.T) {
	api := newTestAPI(t)
	recCreate(t, api, recBody{"Title": "top"})
	// id 0 means "World" in list queries; as a path id it must not resolve to an arbitrary top-level record.
	tests := []struct {
		name string
		do   func() int
	}{
		{"GET", func() int { return api.Get("/api/record/0").Code }},
		{"PATCH", func() int { return api.Patch("/api/record/0", recBody{"Title": "hijack"}).Code }},
		{"PUT", func() int { return api.Put("/api/record/0", recBody{"Title": "hijack"}).Code }},
		{"DELETE", func() int { return api.Delete("/api/record/0").Code }},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			code := tc.do()
			if code != http.StatusNotFound {
				t.Fatalf("status %d", code)
			}
		})
	}
}

func TestRecordNestedLifecycle(t *testing.T) {
	api := newTestAPI(t)
	p := recCreate(t, api, recBody{"Title": "Parent"})
	c := recCreate(t, api, recBody{"Title": "Child", "ParentID": p.ID})
	g := recCreate(t, api, recBody{"Title": "Grandchild", "ParentID": c.ID})

	if got := recIDs(recList(t, api, fmt.Sprintf("id=%d&childrenDepth=1", p.ID))); !slices.Equal(got, []uint{p.ID, c.ID}) {
		t.Fatalf("depth 1: %v", got)
	}
	if got := recIDs(recList(t, api, fmt.Sprintf("id=%d&childrenDepth=-1", p.ID))); !slices.Equal(got, []uint{p.ID, c.ID, g.ID}) {
		t.Fatalf("recursive: %v", got)
	}
	// top-level only sees the parent
	if got := recIDs(recList(t, api, "")); !slices.Equal(got, []uint{p.ID}) {
		t.Fatalf("top-level: %v", got)
	}
	for _, r := range []Record{g, c, p} {
		if resp := api.Delete(fmt.Sprintf("/api/record/%d", r.ID)); resp.Code >= 300 {
			t.Fatal(resp.Body.String())
		}
	}
	if got := recList(t, api, "global=true"); len(got) != 0 {
		t.Fatalf("leftovers: %v", recIDs(got))
	}
}

func TestRecordResetStore(t *testing.T) {
	api := newTestAPI(t)
	p := recCreate(t, api, recBody{"Title": "p"})
	recCreate(t, api, recBody{"ParentID": p.ID})
	if resp := api.Post("/api/reset"); resp.Code >= 300 {
		t.Fatalf("%d %s", resp.Code, resp.Body.String())
	}
	if got := recList(t, api, "global=true"); len(got) != 0 {
		t.Fatalf("leftovers: %v", recIDs(got))
	}
}
