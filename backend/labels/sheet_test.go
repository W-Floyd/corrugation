package labels

import (
	"bytes"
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
