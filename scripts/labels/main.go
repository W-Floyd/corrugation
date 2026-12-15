// labels renders a list of labels onto a sheet layout (YAML) as a PDF.
//
//	go run ./scripts/labels -layout scripts/labels/layout.yaml -i labels.tsv -o labels.pdf
package main

import (
	"bufio"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

func main() {
	layoutPath := flag.String("layout", "scripts/labels/layout.yaml", "sheet layout YAML")
	inPath := flag.String("i", "", "labels TSV: one CODE[<TAB>TEXT] per line, TEXT defaults to CODE, blank lines and # comments skipped (default stdin)")
	out := flag.String("o", "labels.pdf", "output PDF")
	skip := flag.String("skip", "", "first-sheet cells (1-based, in fill order) to leave blank: 6, 1-4, -4, 8- ; comma-separated")
	printed := flag.String("printed", "", "labels already printed, dropped from the list (1-based, counted after -repeat): 6, 1-4, -4, 8- ; comma-separated")
	only := flag.String("only", "", "print only these labels (1-based, counted after -repeat): 6, 1-4, -4, 8- ; comma-separated")
	markers := flag.Bool("markers", true, "with -repeat, mark each group's start with its label text, left of its first label")
	repeat := flag.Int("repeat", 1, "print each label N times, consecutively")
	outline := flag.Bool("outline", false, "trace each label's rounded outline (to check alignment on plain paper)")
	guides := flag.Bool("guides", false, "outline plus element boxes (debug)")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "usage: labels [flags]")
		flag.PrintDefaults()
	}
	flag.Parse()
	if flag.NArg() > 0 {
		flag.Usage()
		os.Exit(2)
	}

	l, err := loadLayout(*layoutPath)
	if err != nil {
		fatal(err)
	}
	warn := func(f string, a ...any) { fmt.Fprintf(os.Stderr, "warning: "+f+"\n", a...) }
	gw, gh := l.gridSize()
	gx, gy := l.gridOrigin()
	if gx < 0 || gy < 0 || gx+gw > float64(l.Page.Width) || gy+gh > float64(l.Page.Height) {
		warn("grid runs off the page (origin %.1f,%.1f; page %.1fx%.1fpt); check margins/offsets", gx, gy, float64(l.Page.Width), float64(l.Page.Height))
	}
	in := os.Stdin
	if *inPath != "" && *inPath != "-" {
		if in, err = os.Open(*inPath); err != nil {
			fatal(err)
		}
		defer func() { _ = in.Close() }()
	}
	var items []Item
	sc := bufio.NewScanner(in)
	for sc.Scan() {
		line := strings.TrimRight(sc.Text(), "\r")
		if strings.TrimSpace(line) == "" || strings.HasPrefix(line, "#") {
			continue
		}
		code, text, _ := strings.Cut(line, "\t")
		if text == "" {
			text = code
		}
		items = append(items, Item{Code: strings.TrimSpace(code), Text: strings.TrimSpace(text)})
	}
	if err := sc.Err(); err != nil {
		fatal(err)
	}
	if *repeat < 1 {
		fatal(fmt.Errorf("-repeat must be >= 1"))
	}
	if *repeat > 1 {
		var rep []Item
		for g, it := range items {
			it.Group = g + 1
			for i := 0; i < *repeat; i++ {
				rep = append(rep, it)
			}
		}
		items = rep
	}
	done, err := parsePositions("-printed", *printed, len(items))
	if err != nil {
		fatal(err)
	}
	keep, err := parsePositions("-only", *only, len(items))
	if err != nil {
		fatal(err)
	}
	var left []Item
	for i, it := range items {
		if !done[i] && (*only == "" || keep[i]) {
			left = append(left, it)
		}
	}
	items = left
	if len(items) == 0 {
		fatal(fmt.Errorf("no labels given"))
	}

	skipped, err := parsePositions("-skip", *skip, l.Grid.Columns*l.Grid.Rows)
	if err != nil {
		fatal(err)
	}
	pages := l.render(items, skipped, *markers, *outline, *guides, warn)
	// Write to a temp file next to the target and rename, so a failure never leaves a
	// truncated PDF overwriting an existing one.
	tmp, err := os.CreateTemp(filepath.Dir(*out), "."+filepath.Base(*out)+"-*.tmp")
	if err != nil {
		fatal(err)
	}
	tmpName := tmp.Name()
	if err := writePDF(tmp, float64(l.Page.Width), float64(l.Page.Height), pages); err != nil {
		tmp.Close()
		os.Remove(tmpName)
		fatal(err)
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmpName)
		fatal(err)
	}
	if err := os.Chmod(tmpName, 0o644); err != nil { // CreateTemp defaults to 0600; os.Create gave 0644
		os.Remove(tmpName)
		fatal(err)
	}
	if err := os.Rename(tmpName, *out); err != nil {
		os.Remove(tmpName)
		fatal(err)
	}
	fmt.Fprintf(os.Stderr, "%d labels, %d sheet(s) -> %s\n", len(items), len(pages), *out)
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "error:", err)
	os.Exit(1)
}
