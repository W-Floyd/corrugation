package backend

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
)

func TestLabelSheet(t *testing.T) {
	resp := newTestAPI(t).Get("/api/labels/sheet")
	var b LabelSheetBody
	if err := json.Unmarshal(resp.Body.Bytes(), &b); err != nil || resp.Code != http.StatusOK {
		t.Fatalf("%d %s", resp.Code, resp.Body)
	}
	want := LabelSheetBody{Columns: 3, Rows: 10, ByColumn: true, LabelWidth: 189, LabelHeight: 72, PageWidth: 612, PageHeight: 792,
		Left: 13.996062992125985, Top: 36, ColumnGap: 8.503937007874015, Corner: 7.2}
	if b != want {
		t.Errorf("got %+v, want %+v", b, want)
	}
}

func TestRenderLabels(t *testing.T) {
	const site = "https://box.example"
	type label = map[string]any
	for _, c := range []struct {
		name   string
		body   map[string]any
		status int
		sheets int
		warns  int
	}{
		{"one", map[string]any{"site": site, "labels": []label{{"code": "A1"}}}, 200, 1, 0},
		{"copies", map[string]any{"site": site, "labels": []label{{"code": "A1", "text": "Box"}}, "repeat": 31}, 200, 2, 0},
		{"unprintable", map[string]any{"site": site, "labels": []label{{"code": "A1", "text": "Café"}}}, 200, 1, 1},
		{"none", map[string]any{"site": site, "labels": []label{}}, 422, 0, 0},
		{"blank code", map[string]any{"site": site, "labels": []label{{"code": " "}}}, 422, 0, 0},
		{"bad site", map[string]any{"site": "javascript:alert(1)", "labels": []label{{"code": "A1"}}}, 422, 0, 0},
		{"bad skip", map[string]any{"site": site, "labels": []label{{"code": "A1"}}, "skip": "99"}, 422, 0, 0},
		{"too many", map[string]any{"site": site, "labels": make31(), "repeat": 100}, 422, 0, 0},
	} {
		t.Run(c.name, func(t *testing.T) {
			api := newTestAPI(t)
			resp, drawn := api.Post("/api/labels", c.body), api.Post("/api/labels/drawing?sheet=9", c.body)
			if resp.Code != c.status || drawn.Code != c.status {
				t.Fatalf("status %d, drawing %d, want %d: %s", resp.Code, drawn.Code, c.status, resp.Body)
			}
			if c.status != 200 {
				return
			}
			var b LabelsBody
			if err := json.Unmarshal(resp.Body.Bytes(), &b); err != nil {
				t.Fatal(err)
			}
			if b.Sheets != c.sheets || len(b.Warnings) != c.warns || !strings.HasPrefix(string(b.PDF), "%PDF-") {
				t.Errorf("%d sheets, warnings %q, PDF %.8q", b.Sheets, b.Warnings, b.PDF)
			}
			var d LabelsDrawingBody
			if err := json.Unmarshal(drawn.Body.Bytes(), &d); err != nil {
				t.Fatal(err)
			}
			if d.Sheet != c.sheets || d.Sheets != c.sheets || len(d.Warnings) != c.warns || len(d.Drawing.Codes) == 0 {
				t.Errorf("drew sheet %d of %d, %d codes, warnings %q", d.Sheet, d.Sheets, len(d.Drawing.Codes), d.Warnings)
			}
			if strings.Contains(resp.Body.String()+drawn.Body.String(), `"warnings":null`) {
				t.Error("warnings is null, not a list")
			}
		})
	}
}

func make31() []map[string]any {
	out := make([]map[string]any, 31)
	for i := range out {
		out[i] = map[string]any{"code": "A"}
	}
	return out
}
