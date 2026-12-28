package labels

import (
	"bytes"
	"fmt"
	"strings"
	"testing"
)

func qrData(l *Layout) string {
	for _, e := range l.Label {
		if e.Type == "qr" {
			return e.Data
		}
	}
	return ""
}

func TestLinkTo(t *testing.T) {
	for _, c := range []struct{ site, want string }{
		{"https://box.example", "https://box.example/?l={code}"},
		{" http://10.0.0.2:8083/ ", "http://10.0.0.2:8083/?l={code}"},
		{"box.example", ""},
		{"", ""},
		{"javascript://x", ""},
		{"https://", ""},
		{"https://me:pw@box.example", ""},
		{"https://box.example/app", ""},
		{"https://box.example/?r=1", ""},
		{"https://box.example/#x", ""},
	} {
		l, err := DefaultLayout()
		if err != nil {
			t.Fatal(err)
		}
		err = l.LinkTo(c.site)
		if (err != nil) != (c.want == "") {
			t.Errorf("LinkTo(%q) = %v", c.site, err)
		}
		if err == nil && qrData(l) != c.want {
			t.Errorf("LinkTo(%q): %q, want %q", c.site, qrData(l), c.want)
		}
	}
}

func TestExpandQR(t *testing.T) {
	for _, c := range []struct{ tpl, code, want string }{
		{"https://x/?l={code}", "CZM1", "https://x/?l=CZM1"},
		{"https://x/?l={code}", "A&r=2", "https://x/?l=A%26r%3D2"},
		{"https://x/?l={code}", "a b#c", "https://x/?l=a+b%23c"},
		{"https://x/?l={code}", "50%", "https://x/?l=50%25"},
		{"{code}", "A&B", "A&B"},
	} {
		if got := expandQR(c.tpl, Item{Code: c.code}); got != c.want {
			t.Errorf("expandQR(%q, %q) = %q, want %q", c.tpl, c.code, got, c.want)
		}
	}
}

func TestPDF(t *testing.T) {
	items := func(n int) []Item {
		out := make([]Item, n)
		for i := range out {
			out[i] = Item{Code: "A1", Text: "A1"}
		}
		return out
	}
	for _, c := range []struct {
		name   string
		items  []Item
		opts   Options
		sheets int
		warns  string
		err    string
	}{
		{"one", items(1), Options{}, 1, "", ""},
		{"full sheet", items(30), Options{}, 1, "", ""},
		{"spills over", items(30), Options{Skip: "1"}, 2, "", ""},
		{"copies", items(11), Options{Repeat: 3}, 2, "", ""},
		{"copies warn once", []Item{{Code: "A1", Text: "Café"}}, Options{Repeat: 3}, 1, `"Café": characters outside plain ASCII print as ?`, ""},
		{"copies of a long code warn once", []Item{{Code: "BOX-LONG-CODE-12345678", Text: "A1"}}, Options{Repeat: 3}, 1, `label "BOX-LONG-CODE-12345678": barcode "BOX-LONG-CODE-12345678" module is 0.092mm (< 0.190mm), may not scan; shorten the code`, ""},
		{"none", nil, Options{}, 0, "", "no labels given"},
		{"all skipped", items(1), Options{Skip: "1-"}, 0, "", "the whole first sheet is skipped"},
		{"bad skip", items(1), Options{Skip: "31"}, 0, "", `bad skip "31": want positions 1..30 like 6, 1-4, -4 or 8-`},
	} {
		t.Run(c.name, func(t *testing.T) {
			l, err := DefaultLayout()
			if err != nil {
				t.Fatal(err)
			}
			pdf, sheets, warnings, err := l.PDF(c.items, c.opts)
			if got := ""; err != nil {
				if got = err.Error(); got != c.err {
					t.Fatalf("error %q, want %q", got, c.err)
				}
				return
			}
			if c.err != "" {
				t.Fatalf("no error, want %q", c.err)
			}
			if sheets != c.sheets || strings.Join(warnings, "\n") != c.warns {
				t.Errorf("%d sheets, warnings %q; want %d, %q", sheets, warnings, c.sheets, c.warns)
			}
			if !bytes.HasPrefix(pdf, []byte("%PDF-")) {
				t.Errorf("not a PDF: %.10q", pdf)
			}
		})
	}
}

func TestDraw(t *testing.T) {
	for _, c := range []struct {
		name  string
		opts  Options
		sheet int
		at    int
		codes int
		texts int
		top   float64
		edges string
		ticks string
	}{
		{"one", Options{}, 1, 1, 2, 4, 36, "[]", "[]"},
		{"past the last", Options{Repeat: 31}, 3, 2, 2, 4, 36, "[]", "[]"},
		{"before the first", Options{Repeat: 31}, 0, 1, 60, 121, 36, "[]", "[{6.492 36 12.996 36}]"},
		{"outlined, past a used one", Options{Skip: "1", Outline: true}, 1, 1, 2, 4, 108, "[{13.996 108 189 72 7.2}]", "[]"},
	} {
		t.Run(c.name, func(t *testing.T) {
			l, err := DefaultLayout()
			if err != nil {
				t.Fatal(err)
			}
			d, at, _, _, err := l.Draw([]Item{{Code: "A1", Text: "Café"}}, c.opts, c.sheet)
			if err != nil {
				t.Fatal(err)
			}
			if at != c.at || len(d.Codes) != c.codes || len(d.Texts) != c.texts {
				t.Fatalf("sheet %d with %d codes, %d texts; want %d with %d, %d", at, len(d.Codes), len(d.Texts), c.at, c.codes, c.texts)
			}
			if e, ti := fmt.Sprint(d.Outlines), fmt.Sprint(d.Ticks); e != c.edges || ti != c.ticks {
				t.Errorf("outlines %s, ticks %s; want %s, %s", e, ti, c.edges, c.ticks)
			}
			if got, want := d.Texts[c.texts-2*c.codes], (Text{Text: "Caf?", CX: 97.606, CY: c.top + 36, Turn: 90, X: -32.4, Y: 8.01, Width: 64.8, Size: 22.312, Tall: 1}); got != want {
				t.Errorf("text %+v, want %+v", got, want)
			}
			if q := d.Codes[0]; q.X != 18.316 || q.Y != c.top+4.32 || q.W != 63.36 || q.H != 63.36 || q.Columns != 29 || q.Rows != 29 {
				t.Errorf("QR code at %v,%v is %vx%v of %dx%d modules", q.X, q.Y, q.W, q.H, q.Columns, q.Rows)
			}
			// Code 128: start B, A, 1, check, stop.
			b := d.Codes[1]
			if got := fmt.Sprintf("%08b", b.Bits); b.Rows != 1 || b.Columns != 57 || got != "[11010010 00010100 01100010 01110011 01000010 01101100 01110101 10000000]" {
				t.Errorf("barcode %dx%d %s", b.Columns, b.Rows, got)
			}
		})
	}
}
