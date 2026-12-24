package labels

import (
	"bytes"
	"compress/zlib"
	"fmt"
	"io"
	"strconv"
	"strings"
	"testing"
)

func TestPdfEscape(t *testing.T) {
	for _, tc := range []struct{ in, want string }{
		{"", ""},
		{"plain", "plain"},
		{`a(b)c`, `a\(b\)c`},
		{`a\b`, `a\\b`},
		{"café", "caf?"},
		{"a\x01b", "a?b"},
		{"\x7f", "?"},
	} {
		if got := pdfEscape(tc.in); got != tc.want {
			t.Errorf("pdfEscape(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestGlyphWidthBounds(t *testing.T) {
	if len(helvBoldWidths) != 95 {
		t.Errorf("helvBoldWidths has %d entries, want 95 (ASCII 32..126)", len(helvBoldWidths))
	}
	if glyphWidth(0) != glyphWidth('?') || glyphWidth(31) != glyphWidth('?') || glyphWidth(127) != glyphWidth('?') {
		t.Error("out-of-range runes must map to '?'")
	}
	if glyphWidth('W') != 944 {
		t.Errorf("glyphWidth('W') = %d, want 944", glyphWidth('W'))
	}
	if w := textWidth("WW", 1000); w != 1888 {
		t.Errorf("textWidth(\"WW\", 1000) = %v, want 1888", w)
	}
	if w := textWidth("", 10); w != 0 {
		t.Errorf("textWidth of empty = %v, want 0", w)
	}
}

func TestRoundRectClamps(t *testing.T) {
	p := &page{h: 100}
	p.roundRect(0, 0, 10, 10, 50) // radius clamped to half the smaller side
	if !strings.Contains(p.buf.String(), "\nh\n") {
		t.Errorf("roundRect path not closed: %q", p.buf.String())
	}
}

func TestWritePDFStructure(t *testing.T) {
	pages := []*page{{h: 792}, {h: 792}}
	pages[0].gray(0)
	pages[0].f("BT /F1 10 Tf (hello) Tj ET")
	pages[1].f("q Q")
	var buf bytes.Buffer
	if err := writePDF(&buf, 612, 792, pages); err != nil {
		t.Fatal(err)
	}
	b := buf.String()

	if !strings.HasPrefix(b, "%PDF-1.4\n") {
		t.Error("missing %PDF header")
	}
	if !strings.HasSuffix(b, "%%EOF\n") {
		t.Error("missing pdf EOF marker")
	}
	for _, want := range []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [5 0 R 7 0 R] /Count 2 >>",
		"/BaseFont /Helvetica-Bold",
		"/MediaBox [0 0 612.000 792.000]",
	} {
		if !strings.Contains(b, want) {
			t.Errorf("missing %q", want)
		}
	}

	// startxref must point at the xref table.
	si := strings.LastIndex(b, "startxref\n")
	if si < 0 {
		t.Fatal("no startxref")
	}
	xr := b[si+len("startxref\n"):]
	snl := strings.Index(xr, "\n")
	if snl < 0 {
		t.Fatalf("truncated startxref %q", xr)
	}
	off, err := strconv.Atoi(xr[:snl])
	if err != nil {
		t.Fatalf("bad startxref %q: %v", xr[:snl], err)
	}
	if !strings.HasPrefix(b[off:], "xref\n") {
		t.Fatalf("startxref %d does not point at xref", off)
	}

	// Every xref entry must point at its "<id> 0 obj".
	x := b[off:]
	if !strings.HasPrefix(x, "xref\n") {
		t.Fatalf("xref table malformed: %q", x[:min(20, len(x))])
	}
	table := x[len("xref\n"):]
	nl := strings.Index(table, "\n")
	var count int
	if _, err := fmt.Sscanf(table[:nl], "0 %d", &count); err != nil {
		t.Fatalf("bad xref header %q: %v", table[:nl], err)
	}
	entries := table[nl+1:]
	if free := entries[:20]; free != "0000000000 65535 f \n" {
		t.Errorf("bad free entry %q", free)
	}
	for id := 1; id < count; id++ {
		e := entries[20*id : 20*(id+1)]
		if !strings.HasSuffix(e, " 00000 n \n") {
			t.Errorf("entry %d malformed: %q", id, e)
			continue
		}
		o, err := strconv.Atoi(strings.TrimSpace(e[:10]))
		if err != nil {
			t.Errorf("entry %d: bad offset %q: %v", id, e[:10], err)
			continue
		}
		head := b[o:]
		if len(head) > 20 {
			head = head[:20]
		}
		if want := fmt.Sprintf("%d 0 obj", id); !strings.HasPrefix(head, want) {
			t.Errorf("entry %d points at %q, want %q", id, head, want)
		}
	}
	if !strings.Contains(b, fmt.Sprintf("trailer\n<< /Size %d /Root 1 0 R >>", count)) {
		t.Error("bad trailer")
	}

	// Every content stream must carry an exact /Length and inflate cleanly.
	rest := b
	streams := 0
	for {
		i := strings.Index(rest, "\nstream\n")
		if i < 0 {
			break
		}
		li := strings.LastIndex(rest[:i], "/Length ")
		if li < 0 {
			t.Fatal("stream without /Length")
		}
		var length int
		if _, err := fmt.Sscanf(rest[li:], "/Length %d", &length); err != nil {
			t.Fatalf("bad /Length: %v", err)
		}
		start := i + len("\nstream\n")
		zr, err := zlib.NewReader(strings.NewReader(rest[start : start+length]))
		if err != nil {
			t.Fatalf("stream %d: bad zlib: %v", streams, err)
		}
		data, err := io.ReadAll(zr)
		if err != nil {
			t.Fatalf("stream %d: inflate: %v", streams, err)
		}
		if len(data) == 0 {
			t.Errorf("stream %d decompressed to nothing", streams)
		}
		rest = rest[start+length:]
		if !strings.HasPrefix(rest, "\nendstream") {
			t.Fatalf("stream %d: missing endstream", streams)
		}
		rest = rest[len("\nendstream"):]
		streams++
	}
	if streams != len(pages) {
		t.Errorf("%d streams, want %d (one content stream per page)", streams, len(pages))
	}
}
