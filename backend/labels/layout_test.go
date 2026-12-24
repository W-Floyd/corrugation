package labels

import (
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"unicode/utf8"

	"gopkg.in/yaml.v3"
)

func TestFitText(t *testing.T) {
	for _, tc := range []struct {
		name, text string
		w, h       float64
		truncated  bool
	}{
		{"short", "LABEL", 66, 18, false},
		{"wraps", "Kitchen: pots, pans & big baking trays", 66, 18, false},
		{"long word", "Supercalifragilisticexpialidocious", 66, 18, false},
		{"overflow", "Supercalifragilisticexpialidocious Supercalifragilisticexpialidocious Supercalifragilisticexpialidocious", 66, 18, true},
		{"empty", "", 66, 18, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			lines, size, trunc := fitText(tc.text, tc.w, tc.h, tc.h/(capHeight+descent([]string{tc.text})), 5, 0, 1.1)
			if trunc != tc.truncated {
				t.Errorf("truncated = %v, want %v", trunc, tc.truncated)
			}
			if blockHeight(len(lines), size, 1.1, descent(lines)) > tc.h+1e-9 {
				t.Errorf("%d lines at %.2fpt overflow height %.1f", len(lines), size, tc.h)
			}
			for _, l := range lines {
				if textWidth(l, size) > tc.w+1e-9 {
					t.Errorf("line %q at %.2fpt overflows width %.1f", l, size, tc.w)
				}
			}
		})
	}
}

func TestParsePositions(t *testing.T) {
	for _, tc := range []struct {
		spec string
		per  int
		want []int // 1-based positions marked
	}{
		{"", 4, nil},
		{"6", 6, []int{6}},
		{"2-4", 6, []int{2, 3, 4}},
		{"2..4", 6, []int{2, 3, 4}},
		{"-4", 6, []int{1, 2, 3, 4}},
		{"8-", 10, []int{8, 9, 10}},
		{"1", 1, []int{1}},
		{"1,3, 5-6", 6, []int{1, 3, 5, 6}},
		{" 2 ", 4, []int{2}},
		{"1-1", 4, []int{1}},
	} {
		got, err := parsePositions("-skip", tc.spec, tc.per)
		if err != nil {
			t.Errorf("parsePositions(%q, %d): %v", tc.spec, tc.per, err)
			continue
		}
		if len(got) != len(tc.want) {
			t.Errorf("parsePositions(%q, %d): marked %d cells, want %d", tc.spec, tc.per, len(got), len(tc.want))
			continue
		}
		for _, p := range tc.want {
			if !got[p-1] {
				t.Errorf("parsePositions(%q, %d): missing %d", tc.spec, tc.per, p)
			}
		}
	}
}

func TestParsePositionsErrors(t *testing.T) {
	for _, tc := range []struct {
		spec string
		per  int
	}{
		{"-", 4},     // empty range would otherwise default to 1..per and mark everything
		{"0", 4},     // below 1
		{"5", 4},     // above per
		{"4-2", 4},   // reversed
		{"2-5", 4},   // upper bound above per
		{"a", 4},     // not a number
		{"2-a", 4},   // bad upper bound
		{"a-2", 4},   // bad lower bound
		{"1-2-3", 4}, // three parts
	} {
		if _, err := parsePositions("-skip", tc.spec, tc.per); err == nil {
			t.Errorf("parsePositions(%q, %d): want error", tc.spec, tc.per)
		}
	}
	// The error names the flag it came from.
	if _, err := parsePositions("-only", "9", 4); err == nil || !strings.Contains(err.Error(), "-only") {
		t.Errorf("parsePositions(-only): got %v, want error mentioning -only", err)
	}
}

func TestLengthUnmarshalYAML(t *testing.T) {
	for _, tc := range []struct {
		in   string
		want float64 // points
	}{
		{"72", 72},
		{"1in", 72},
		{"2.625in", 189},
		{"12pt", 12},
		{"25.4mm", 72},
		{"2.54cm", 72},
		{" 1in ", 72},
		{"0", 0},
	} {
		var l Length
		if err := yaml.Unmarshal([]byte(tc.in), &l); err != nil {
			t.Errorf("Length(%q): %v", tc.in, err)
			continue
		}
		if math.Abs(float64(l)-tc.want) > 1e-9 {
			t.Errorf("Length(%q) = %v pt, want %v", tc.in, float64(l), tc.want)
		}
	}
	for _, bad := range []string{"abc", "in", "12px", "1in2", "-"} {
		var l Length
		if err := yaml.Unmarshal([]byte(bad), &l); err == nil {
			t.Errorf("Length(%q): want error", bad)
		}
	}
}

func TestLoadLayoutValidation(t *testing.T) {
	const base = `page:
  width: 8.5in
  height: 11in
grid:
  columns: 3
  rows: 10
  label_width: 2.625in
  label_height: 1in
label:
  - type: text
    x: 0in
    y: 0in
    w: 1in
    h: 0.5in
    data: "{text}"
`
	write := func(t *testing.T, body string) string {
		t.Helper()
		p := filepath.Join(t.TempDir(), "layout.yaml")
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		return p
	}
	if _, err := loadLayout(write(t, base)); err != nil {
		t.Fatalf("valid layout rejected: %v", err)
	}
	// Valid variants: lowercase ecc (uppercased before use), explicit align.
	qr := strings.Replace(strings.Replace(base, "type: text", "type: qr", 1), "data:", "ecc: l\n    data:", 1)
	if _, err := loadLayout(write(t, qr)); err != nil {
		t.Errorf("valid qr ecc rejected: %v", err)
	}
	if _, err := loadLayout(write(t, strings.Replace(base, "data:", "align: right\n    data:", 1))); err != nil {
		t.Errorf("valid align rejected: %v", err)
	}

	cases := []struct{ name, body, want string }{
		{"unknown type", strings.Replace(base, "type: text", "type: gif", 1), "type"},
		{"bad rotate", strings.Replace(base, "h: 0.5in", "h: 0.5in\n    rotate: 45", 1), "rotate"},
		{"unknown ecc", strings.Replace(strings.Replace(base, "type: text", "type: qr", 1), "data:", "ecc: X\n    data:", 1), "ecc"},
		{"unknown align", strings.Replace(base, "data:", "align: middle\n    data:", 1), "align"},
		{"padding too big", strings.Replace(base, "h: 0.5in", "h: 0.5in\n    padding: 0.3in", 1), "padding"},
		{"zero-width box", strings.Replace(base, "w: 1in", "w: 0in", 1), "padding"},
		{"negative min_size", strings.Replace(base, "data:", "min_size: -1\n    data:", 1), "min_size"},
		{"min above max", strings.Replace(base, "data:", "max_size: 10\n    min_size: 20\n    data:", 1), "min_size"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := loadLayout(write(t, tc.body))
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Errorf("loadLayout: got %v, want error containing %q", err, tc.want)
			}
		})
	}
}

func TestShippedLayout(t *testing.T) {
	l, err := loadLayout("layout.yaml")
	if err != nil {
		t.Fatal(err)
	}
	per := l.Grid.Columns * l.Grid.Rows
	if per < 1 {
		t.Fatal("empty grid")
	}
	for _, n := range []int{1, per, per + 1, 2*per + 1} {
		items := make([]Item, n)
		for i := range items {
			items[i] = Item{Code: fmt.Sprintf("c%d", i), Text: fmt.Sprintf("label %d", i)}
		}
		pages := l.render(items, nil, false, false, false, func(f string, a ...any) {
			t.Errorf("render warning: "+f, a...)
		})
		if want := (n + per - 1) / per; len(pages) != want {
			t.Errorf("%d items: %d pages, want %d", n, len(pages), want)
		}
		for i, pg := range pages {
			if pg.buf.Len() == 0 {
				t.Errorf("page %d is empty", i)
			}
		}
	}
}

// testLayout returns a 2x2 grid of 200x100pt labels on a 612x792pt page at the origin,
// each holding one centred text element, so drawn anchors land exactly on label centres.
func testLayout(fill string) *Layout {
	l := &Layout{}
	l.Page.Width, l.Page.Height = 612, 792
	l.Grid.Columns, l.Grid.Rows = 2, 2
	l.Grid.LabelWidth, l.Grid.LabelHeight = 200, 100
	l.Grid.Fill = fill
	m := Length(0)
	l.Grid.MarginLeft, l.Grid.MarginTop = &m, &m
	l.Label = []Element{{
		Type: "text", X: 0, Y: 0, W: 200, H: 100,
		Data: "{text}",
	}}
	return l
}

type drawnText struct {
	text string
	x, y float64 // box centre in PDF space (y up from the page bottom)
}

// drawnTexts extracts every text block's anchor and string from a page's raw content
// stream: the cm translate is the block's box centre. Test texts must not contain
// parentheses (pdfEscape would confuse the Tm/Tj parsing).
func drawnTexts(p *page) []drawnText {
	var out []drawnText
	var cx, cy float64
	for _, line := range strings.Split(p.buf.String(), "\n") {
		if f := strings.Fields(line); len(f) == 7 && f[6] == "cm" {
			cx, _ = strconv.ParseFloat(f[4], 64)
			cy, _ = strconv.ParseFloat(f[5], 64)
			continue
		}
		if i := strings.Index(line, "Tm ("); i >= 0 && strings.HasSuffix(line, ") Tj") {
			out = append(out, drawnText{line[i+len("Tm (") : len(line)-len(") Tj")], cx, cy})
		}
	}
	return out
}

func anchorMap(ds []drawnText) map[string][2]float64 {
	m := map[string][2]float64{}
	for _, d := range ds {
		m[d.text] = [2]float64{d.x, d.y}
	}
	return m
}

func checkAnchors(t *testing.T, what string, got map[string][2]float64, want map[string][2]float64) {
	t.Helper()
	for text, w := range want {
		g := got[text]
		if math.Abs(g[0]-w[0]) > 0.01 || math.Abs(g[1]-w[1]) > 0.01 {
			t.Errorf("%s: %s at (%.1f,%.1f), want (%.1f,%.1f)", what, text, g[0], g[1], w[0], w[1])
		}
	}
}

func noWarn(string, ...any) {}

func TestRenderPlacement(t *testing.T) {
	items := []Item{{Code: "a", Text: "AAA"}, {Code: "b", Text: "BBB"}, {Code: "c", Text: "CCC"}, {Code: "d", Text: "DDD"}}
	for _, fill := range []string{"", "rows", "columns"} {
		l := testLayout(fill)
		pages := l.render(items, nil, false, false, false, noWarn)
		if len(pages) != 1 {
			t.Fatalf("fill=%q: %d pages, want 1", fill, len(pages))
		}
		got := anchorMap(drawnTexts(pages[0]))
		want := map[string][2]float64{}
		for i, it := range items {
			col, row := i%2, i/2 // fill: rows
			if fill == "columns" {
				col, row = i/2, i%2
			}
			want[it.Text] = [2]float64{float64(col*200 + 100), 792 - float64(row*100+50)}
		}
		checkAnchors(t, "fill="+fill, got, want)
	}
}

func TestRenderPagination(t *testing.T) {
	l := testLayout("rows")
	for n, want := range map[int]int{0: 0, 1: 1, 4: 1, 5: 2, 8: 2, 9: 3} {
		items := make([]Item, n)
		for i := range items {
			items[i] = Item{Code: strconv.Itoa(i), Text: "L" + strconv.Itoa(i)}
		}
		if pages := l.render(items, nil, false, false, false, noWarn); len(pages) != want {
			t.Errorf("%d items: %d pages, want %d", n, len(pages), want)
		}
	}
}

func TestRenderSkipsCells(t *testing.T) {
	l := testLayout("rows")
	items := []Item{{Code: "a", Text: "AAA"}, {Code: "b", Text: "BBB"}}
	// Cell 0 skipped: AAA lands in cell 1 (col 1, row 0), BBB in cell 2 (col 0, row 1).
	pages := l.render(items, map[int]bool{0: true}, false, false, false, noWarn)
	if len(pages) != 1 {
		t.Fatalf("%d pages, want 1", len(pages))
	}
	checkAnchors(t, "skip", anchorMap(drawnTexts(pages[0])), map[string][2]float64{
		"AAA": {300, 742},
		"BBB": {100, 642},
	})
}

func TestRenderSkipAcrossPages(t *testing.T) {
	l := testLayout("rows")
	items := []Item{{Text: "AAA"}, {Text: "BBB"}, {Text: "CCC"}, {Text: "DDD"}, {Text: "EEE"}}
	// Cell 3 skipped: the fourth item must roll over to the next page.
	pages := l.render(items, map[int]bool{3: true}, false, false, false, noWarn)
	if len(pages) != 2 {
		t.Fatalf("%d pages, want 2", len(pages))
	}
	checkAnchors(t, "page 1", anchorMap(drawnTexts(pages[0])), map[string][2]float64{
		"AAA": {100, 742},
		"BBB": {300, 742},
		"CCC": {100, 642},
	})
	checkAnchors(t, "page 2", anchorMap(drawnTexts(pages[1])), map[string][2]float64{
		"DDD": {100, 742},
		"EEE": {300, 742},
	})
}

func TestDrawMarkerMargin(t *testing.T) {
	l := testLayout("rows") // margin_left = 0
	var warned []string
	warn := func(f string, a ...any) { warned = append(warned, fmt.Sprintf(f, a...)) }

	// No room left of x=0: the marker must be omitted with a warning, drawing nothing.
	p := &page{h: 792}
	l.drawMarker(p, 0, 0, "GRP", warn)
	if len(warned) != 1 {
		t.Errorf("marker at x=0: %d warnings, want 1", len(warned))
	}
	if p.buf.Len() != 0 {
		t.Errorf("omitted marker drew %d bytes, want 0", p.buf.Len())
	}

	// With margin, the tick is drawn left of the label (gap = max(ColumnGap, 4) = 4).
	p2 := &page{h: 792}
	l.drawMarker(p2, 20, 0, "GRP", warn)
	if !strings.Contains(p2.buf.String(), "17.000 792.000 m 19.000 792.000 l") {
		t.Errorf("tick missing from %q", p2.buf.String())
	}
	if !strings.Contains(p2.buf.String(), "(GRP)") {
		t.Error("marker text missing")
	}
}

func TestDrawMarkerTruncation(t *testing.T) {
	l := testLayout("rows")
	// Tiny label height: even 3 wide runes overflow the marker room. Truncation must not
	// index below the start of the slice (regression: s[:len(s)-4] panicked for len(s) < 4).
	l.Grid.LabelHeight = 10 // room = 7pt
	p := &page{h: 792}
	l.drawMarker(p, 20, 0, "WWW", noWarn)
	if p.buf.Len() == 0 {
		t.Error("marker drew nothing")
	}

	// Long text truncates: at room=27pt only 4 W's + "..." fit (W=4.72pt, .=1.39pt at 5pt).
	l.Grid.LabelHeight = 30
	p2 := &page{h: 792}
	l.drawMarker(p2, 20, 0, strings.Repeat("W", 40), noWarn)
	if !strings.Contains(p2.buf.String(), "(WWWW...)") {
		t.Errorf("want truncated (WWWW...), got %q", p2.buf.String())
	}
}

func TestWrap(t *testing.T) {
	if lines := wrap("hello world", 100, 10); len(lines) != 1 || lines[0] != "hello world" {
		t.Errorf("wrap = %q, want [hello world]", lines)
	}
	// Hard-break an ASCII word: 'o' = 6.11pt at 10pt, two would be 12.22pt > 10pt.
	if lines := wrap("oooooo", 10, 10); len(lines) != 6 || strings.Join(lines, "") != "oooooo" {
		t.Errorf("ascii hard-break = %q", lines)
	}
	// Hard-break multi-byte runes: cuts must land on rune boundaries (regression: byte
	// slicing split runes, emitting invalid UTF-8 into the PDF). あ maps to '?' = 6.11pt
	// at 10pt; 10 fit in 65pt, so 13 runes break as 10 + 3.
	word := strings.Repeat("\u3042", 13)
	lines := wrap(word, 65, 10)
	if strings.Join(lines, "") != word {
		t.Errorf("wrap lost data: %q", lines)
	}
	if len(lines) != 2 {
		t.Errorf("wrap = %d lines %q, want 2 (10 + 3 runes)", len(lines), lines)
	}
	for _, l := range lines {
		if !utf8.ValidString(l) {
			t.Errorf("line %q is not valid UTF-8", l)
		}
		if textWidth(l, 10) > 65+1e-9 && len([]rune(l)) > 1 {
			t.Errorf("line %q overflows 29pt", l)
		}
	}
}
