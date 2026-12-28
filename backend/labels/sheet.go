// Package labels renders sheets of QR and barcode labels as PDFs.
package labels

import (
	"bytes"
	_ "embed"
	"errors"
	"fmt"
	"net/url"
	"strings"
)

//go:embed layout.yaml
var defaultLayout []byte

// DefaultLayout is the sheet the labels are printed on.
func DefaultLayout() (*Layout, error) {
	return parseLayout("layout.yaml", defaultLayout)
}

// PerSheet is how many labels one sheet holds.
func (l *Layout) PerSheet() int { return l.Grid.Columns * l.Grid.Rows }

// LinkTo has the QR codes lead to site, an origin like https://example.com, whatever address
// the layout names.
func (l *Layout) LinkTo(site string) error {
	u, err := url.Parse(strings.TrimSpace(site))
	if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") ||
		u.User != nil || strings.Trim(u.Path, "/") != "" || u.RawQuery != "" || u.Fragment != "" {
		return fmt.Errorf("%q is not a site address like https://example.com", site)
	}
	for i, e := range l.Label {
		scheme, rest, isURL := strings.Cut(e.Data, "://")
		if e.Type != "qr" || !isURL || strings.ContainsAny(scheme, "{}") {
			continue
		}
		path := ""
		if at := strings.IndexAny(rest, "/?#"); at >= 0 {
			path = rest[at:]
		}
		l.Label[i].Data = u.Scheme + "://" + u.Host + path
	}
	return nil
}

type Options struct {
	Repeat  int    // copies of each label, consecutive; 0 is 1
	Skip    string // cells of the first sheet to leave blank: 6, 1-4, -4, 8-
	Outline bool   // trace each label, to check alignment on plain paper
}

// PDF renders items, returning anything about them that may not print or scan well.
func (l *Layout) PDF(items []Item, o Options) (pdf []byte, sheets int, warnings []string, err error) {
	pages, warnings, err := l.pages(items, o)
	if err != nil {
		return nil, 0, nil, err
	}
	var out bytes.Buffer
	if err := writePDF(&out, float64(l.Page.Width), float64(l.Page.Height), pages); err != nil {
		return nil, 0, nil, err
	}
	return out.Bytes(), len(pages), warnings, nil
}

// Draw is what PDF puts on one sheet, counted from 1, or on the last if there are fewer.
func (l *Layout) Draw(items []Item, o Options, sheet int) (d Drawing, at, sheets int, warnings []string, err error) {
	pages, warnings, err := l.pages(items, o)
	if err != nil {
		return Drawing{}, 0, 0, nil, err
	}
	at = min(max(sheet, 1), len(pages))
	return pages[at-1].drawing, at, len(pages), warnings, nil
}

func (l *Layout) pages(items []Item, o Options) (pages []*page, warnings []string, err error) {
	if len(items) == 0 {
		return nil, nil, errors.New("no labels given")
	}
	skipped, err := parsePositions("skip", o.Skip, l.PerSheet())
	if err != nil {
		return nil, nil, err
	}
	if len(skipped) == l.PerSheet() {
		return nil, nil, errors.New("the whole first sheet is skipped")
	}
	seen := map[string]bool{}
	warn := func(format string, a ...any) {
		// Copies of a label all warn alike.
		if w := fmt.Sprintf(format, a...); !seen[w] {
			seen[w] = true
			warnings = append(warnings, w)
		}
	}
	repeat := max(o.Repeat, 1)
	all := make([]Item, 0, len(items)*repeat)
	for i, it := range items {
		if strings.IndexFunc(it.Text, func(r rune) bool { return r < 32 || r > 126 }) >= 0 {
			warn("%q: characters outside plain ASCII print as ?", it.Text)
		}
		if repeat > 1 {
			it.Group = i + 1
		}
		for range repeat {
			all = append(all, it)
		}
	}
	return l.render(all, skipped, true, o.Outline, false, warn), warnings, nil
}
