package labels

import (
	"fmt"
	"math"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/makiuchi-d/gozxing"
	"github.com/makiuchi-d/gozxing/oned"
	"github.com/makiuchi-d/gozxing/qrcode"
	"github.com/makiuchi-d/gozxing/qrcode/decoder"
	"gopkg.in/yaml.v3"
)

// Length is a distance in points, parsed from "2.625in", "3mm", "1cm", "12pt" or a bare number (points).
type Length float64

func (l *Length) UnmarshalYAML(n *yaml.Node) error {
	s := strings.TrimSpace(n.Value)
	mult := 1.0
	for suffix, m := range map[string]float64{"in": 72, "mm": 72 / 25.4, "cm": 72 / 2.54, "pt": 1} {
		if strings.HasSuffix(s, suffix) {
			mult, s = m, strings.TrimSpace(strings.TrimSuffix(s, suffix))
			break
		}
	}
	v, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return fmt.Errorf("line %d: bad length %q", n.Line, n.Value)
	}
	*l = Length(v * mult)
	return nil
}

type Layout struct {
	Page struct {
		Width, Height Length
	}
	Grid struct {
		Columns, Rows int
		LabelWidth    Length  `yaml:"label_width"`
		LabelHeight   Length  `yaml:"label_height"`
		CornerRadius  Length  `yaml:"corner_radius"`
		ColumnGap     Length  `yaml:"column_gap"`
		RowGap        Length  `yaml:"row_gap"`
		Fill          string  `yaml:"fill"`        // "rows" (default, left to right) or "columns" (top to bottom)
		MarginLeft    *Length `yaml:"margin_left"` // default: centred
		MarginTop     *Length `yaml:"margin_top"`  // default: centred
		OffsetX       Length  `yaml:"offset_x"`    // printer calibration
		OffsetY       Length  `yaml:"offset_y"`
	}
	Label []Element
}

// Element is one item on a label; x/y/w/h are relative to the label's top-left.
type Element struct {
	Type       string // qr | barcode | text
	X, Y, W, H Length
	Data       string // template: {code}, {text}
	Padding    Length

	ECC string `yaml:"ecc"` // qr: L M Q H (default M)

	QuietModules *int   `yaml:"quiet_modules"` // barcode: default 10, 0 = bars fill the box
	MinModule    Length `yaml:"min_module"`    // barcode: warn below this module width (default 0.19mm)

	Rotate      int     // text: clockwise degrees, 0/90/180/270
	Align       string  // text: left|center|right (default center)
	MaxSize     float64 `yaml:"max_size"`      // pt, default 18
	MinSize     float64 `yaml:"min_size"`      // pt, default 5
	MaxLines    int     `yaml:"max_lines"`     // default unlimited
	LineHeight  float64 `yaml:"line_height"`   // × font size, default 1.1
	Stretch     bool    `yaml:"stretch"`       // widen glyphs so each line fills the box width
	MaxStretch  float64 `yaml:"max_stretch"`   // horizontal stretch limit, default 1.5
	MaxStretchY float64 `yaml:"max_stretch_y"` // with stretch: taller glyphs to fill box height, limit default 1.6
}

type Item struct {
	Code, Text string
	Group      int // 1-based source line when repeated, else 0; drives margin markers
}

func loadLayout(path string) (*Layout, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return parseLayout(path, b)
}

// parseLayout reads a layout's YAML; errors name path.
func parseLayout(path string, b []byte) (*Layout, error) {
	var l Layout
	dec := yaml.NewDecoder(strings.NewReader(string(b)))
	dec.KnownFields(true)
	if err := dec.Decode(&l); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	g := &l.Grid
	if l.Page.Width <= 0 || l.Page.Height <= 0 || g.Columns < 1 || g.Rows < 1 || g.LabelWidth <= 0 || g.LabelHeight <= 0 {
		return nil, fmt.Errorf("%s: page size, grid columns/rows and label size are required", path)
	}
	if g.Fill != "" && g.Fill != "rows" && g.Fill != "columns" {
		return nil, fmt.Errorf("%s: grid.fill must be rows or columns", path)
	}
	for i, e := range l.Label {
		switch e.Type {
		case "qr", "barcode", "text":
		default:
			return nil, fmt.Errorf("%s: label[%d]: unknown type %q", path, i, e.Type)
		}
		if e.Rotate%90 != 0 {
			return nil, fmt.Errorf("%s: label[%d]: rotate must be a multiple of 90", path, i)
		}
		if e.Type == "qr" && e.ECC != "" {
			switch strings.ToUpper(e.ECC) {
			case "L", "M", "Q", "H":
			default:
				return nil, fmt.Errorf("%s: label[%d]: qr ecc must be L, M, Q or H, not %q", path, i, e.ECC)
			}
		}
		if e.Type == "text" && e.Align != "" {
			switch e.Align {
			case "left", "center", "right":
			default:
				return nil, fmt.Errorf("%s: label[%d]: text align must be left, center or right, not %q", path, i, e.Align)
			}
		}
		if bw, bh := float64(e.W)-2*float64(e.Padding), float64(e.H)-2*float64(e.Padding); bw <= 0 || bh <= 0 {
			return nil, fmt.Errorf("%s: label[%d]: %.3fx%.3fpt box with padding %v leaves no room (%.3fx%.3fpt)", path, i, float64(e.W), float64(e.H), e.Padding, bw, bh)
		}
		if e.Type == "text" {
			if e.MaxSize < 0 || e.MinSize < 0 {
				return nil, fmt.Errorf("%s: label[%d]: max_size/min_size must not be negative (0 = default)", path, i)
			}
			if e.MaxSize > 0 && e.MinSize > 0 && e.MinSize > e.MaxSize {
				return nil, fmt.Errorf("%s: label[%d]: min_size %.2fpt exceeds max_size %.2fpt", path, i, e.MinSize, e.MaxSize)
			}
		}
	}
	return &l, nil
}

// gridSize returns the whole grid's width and height in points.
func (l *Layout) gridSize() (w, h float64) {
	g := &l.Grid
	w = float64(g.Columns)*float64(g.LabelWidth) + float64(g.Columns-1)*float64(g.ColumnGap)
	h = float64(g.Rows)*float64(g.LabelHeight) + float64(g.Rows-1)*float64(g.RowGap)
	return
}

// gridOrigin returns the grid's top-left in points: margins (centred unless overridden)
// plus the printer-calibration offsets.
func (l *Layout) gridOrigin() (x, y float64) {
	g := &l.Grid
	gw, gh := l.gridSize()
	x, y = (float64(l.Page.Width)-gw)/2, (float64(l.Page.Height)-gh)/2
	if g.MarginLeft != nil {
		x = float64(*g.MarginLeft)
	}
	if g.MarginTop != nil {
		y = float64(*g.MarginTop)
	}
	return x + float64(g.OffsetX), y + float64(g.OffsetY)
}

// origin returns the top-left of cell (col,row) in points.
func (l *Layout) origin(col, row int) (x, y float64) {
	g := &l.Grid
	x, y = l.gridOrigin()
	return x + float64(col)*float64(g.LabelWidth+g.ColumnGap), y + float64(row)*float64(g.LabelHeight+g.RowGap)
}

// parsePositions parses a comma-separated list of 1-based positions in 1..per for flag
// `what` (named in errors): "6", "2-4", "-4" (1 to 4), "8-" (8 to per); ".." works in place of "-".
func parsePositions(what, spec string, per int) (map[int]bool, error) {
	out := map[int]bool{}
	for _, part := range strings.Split(spec, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		lo, hi, isRange := strings.Cut(strings.ReplaceAll(part, "..", "-"), "-")
		a, b := 1, per
		var err error
		if !isRange {
			if a, err = strconv.Atoi(lo); err == nil {
				b = a
			}
		} else {
			lo, hi = strings.TrimSpace(lo), strings.TrimSpace(hi)
			switch {
			case lo == "" && hi == "":
				err = fmt.Errorf("empty range") // a bare "-" would otherwise default to 1..per and mark everything
			case lo == "":
				b, err = strconv.Atoi(hi)
			case hi == "":
				a, err = strconv.Atoi(lo)
			default:
				if a, err = strconv.Atoi(lo); err == nil {
					b, err = strconv.Atoi(hi)
				}
			}
		}
		if err != nil || a < 1 || b > per || a > b {
			return nil, fmt.Errorf("bad %s %q: want positions 1..%d like 6, 1-4, -4 or 8-", what, part, per)
		}
		for i := a; i <= b; i++ {
			out[i-1] = true
		}
	}
	return out, nil
}

// render lays items out on pages in fill order; cells in skipped (0-based, first sheet only) stay blank.
func (l *Layout) render(items []Item, skipped map[int]bool, markers, outline, guides bool, warn func(string, ...any)) []*page {
	per := l.Grid.Columns * l.Grid.Rows
	var pages []*page
	n := 0 // absolute cell position
	prevGroup := 0
	for i, it := range items {
		for n < per && skipped[n] {
			n++
		}
		if n/per >= len(pages) {
			pages = append(pages, &page{h: float64(l.Page.Height)})
			pages[len(pages)-1].gray(0)
		}
		cell := n % per
		col, row := cell%l.Grid.Columns, cell/l.Grid.Columns
		if l.Grid.Fill == "columns" {
			col, row = cell/l.Grid.Rows, cell%l.Grid.Rows
		}
		x, y := l.origin(col, row)
		if markers && it.Group != 0 && it.Group != prevGroup {
			l.drawMarker(pages[len(pages)-1], x, y, it.Text, warn)
		}
		prevGroup = it.Group
		l.drawLabel(pages[len(pages)-1], x, y, it, i+1, outline, guides, warn)
		n++
	}
	return pages
}

// drawMarker marks where a repeated group starts: a tick, then the label's own text running
// down the gap (or page margin, for the first column) immediately left of its first label.
func (l *Layout) drawMarker(p *page, x, y float64, text string, warn func(string, ...any)) {
	const size = 5.0
	gap := math.Max(float64(l.Grid.ColumnGap), 4)
	if x-gap < 0 { // tick and margin text would fall off the page (e.g. first column, no margin)
		warn("marker %q omitted: not enough margin left of the column at x=%.1fpt", text, x)
		return
	}
	room := float64(l.Grid.LabelHeight) - 3 // stay clear of the next group's marker
	s := []rune(strings.Join(strings.Fields(text), " "))
	for len(s) > 4 && textWidth(string(s), size) > room { // len(s)-4 must stay >= 0
		s = append(s[:len(s)-4], []rune("...")...)
	}
	p.save()
	p.gray(0)
	p.lineWidth(0.75)
	p.f("%.3f %.3f m %.3f %.3f l", x-gap+1, p.h-y, x-1, p.h-y)
	p.stroke()
	p.textBlock([]string{string(s)}, size, size*1.1, x-gap/2, y+2+room/2, 90, "left", room, 0, 0, 0)
	p.restore()
}

func expand(tpl string, it Item) string {
	return strings.NewReplacer("{code}", it.Code, "{text}", it.Text).Replace(tpl)
}

// expandQR is expand for a QR payload, escaping what goes into a URL's query so that a code
// like "A&B" still leads to its own record.
func expandQR(tpl string, it Item) string {
	if strings.Contains(tpl, "://") {
		it.Code, it.Text = url.QueryEscape(it.Code), url.QueryEscape(it.Text)
	}
	return expand(tpl, it)
}

func (l *Layout) drawLabel(p *page, ox, oy float64, it Item, idx int, outline, guides bool, warn func(string, ...any)) {
	if outline || guides {
		p.save()
		p.rgbStroke(0.4, 0.4, 0.4)
		p.lineWidth(0.5)
		p.roundRect(ox, oy, float64(l.Grid.LabelWidth), float64(l.Grid.LabelHeight), float64(l.Grid.CornerRadius))
		p.stroke()
		p.restore()
	}
	if guides {
		p.save()
		p.lineWidth(0.25)
		p.rgbStroke(0.9, 0.5, 0.5)
		for _, e := range l.Label {
			p.rect(ox+float64(e.X), oy+float64(e.Y), float64(e.W), float64(e.H))
			p.stroke()
		}
		p.restore()
	}
	for _, e := range l.Label {
		bx, by, bw, bh := ox+float64(e.X), oy+float64(e.Y), float64(e.W), float64(e.H)
		pad := float64(e.Padding)
		bx, by, bw, bh = bx+pad, by+pad, bw-2*pad, bh-2*pad
		where := fmt.Sprintf("label %d (%q)", idx, it.Code)
		switch e.Type {
		case "qr":
			if err := drawQR(p, e, expandQR(e.Data, it), bx, by, bw, bh); err != nil {
				warn("%s: qr: %v", where, err)
			}
		case "barcode":
			if err := drawBarcode(p, e, expand(e.Data, it), bx, by, bw, bh, warn, where); err != nil {
				warn("%s: barcode: %v", where, err)
			}
		case "text":
			drawText(p, e, expand(e.Data, it), bx, by, bw, bh, warn, where)
		}
	}
}

func drawMatrix(p *page, m *gozxing.BitMatrix, x, y, mw, mh float64) {
	w, h := m.GetWidth(), m.GetHeight()
	for r := 0; r < h; r++ {
		for c := 0; c < w; c++ {
			if !m.Get(c, r) {
				continue
			}
			s := c
			for c+1 < w && m.Get(c+1, r) {
				c++
			}
			p.rect(x+float64(s)*mw, y+float64(r)*mh, float64(c-s+1)*mw, mh)
		}
	}
	p.fill()
}

func drawQR(p *page, e Element, data string, x, y, w, h float64) error {
	ecc := map[string]decoder.ErrorCorrectionLevel{"L": decoder.ErrorCorrectionLevel_L, "M": decoder.ErrorCorrectionLevel_M, "Q": decoder.ErrorCorrectionLevel_Q, "H": decoder.ErrorCorrectionLevel_H}[strings.ToUpper(e.ECC)]
	if e.ECC == "" {
		ecc = decoder.ErrorCorrectionLevel_M
	}
	m, err := qrcode.NewQRCodeWriter().Encode(data, gozxing.BarcodeFormat_QR_CODE, 1, 1, map[gozxing.EncodeHintType]any{
		gozxing.EncodeHintType_MARGIN:           0,
		gozxing.EncodeHintType_ERROR_CORRECTION: ecc,
	})
	if err != nil {
		return err
	}
	side := math.Min(w, h) // square, centred
	mod := side / float64(m.GetWidth())
	drawMatrix(p, m, x+(w-side)/2, y+(h-side)/2, mod, mod)
	return nil
}

func drawBarcode(p *page, e Element, data string, x, y, w, h float64, warn func(string, ...any), where string) error {
	m, err := oned.NewCode128Writer().Encode(data, gozxing.BarcodeFormat_CODE_128, 1, 1, map[gozxing.EncodeHintType]any{gozxing.EncodeHintType_MARGIN: 0})
	if err != nil {
		return err
	}
	q := 10
	if e.QuietModules != nil {
		q = *e.QuietModules
	}
	min := float64(e.MinModule)
	if min == 0 {
		min = 0.19 * 72 / 25.4
	}
	total := float64(m.GetWidth() + 2*q)
	mod := w / total
	if mod < min {
		warn("%s: barcode %q module is %.3fmm (< %.3fmm), may not scan; shorten the code", where, data, mod*25.4/72, min*25.4/72)
	}
	drawMatrix(p, m, x+float64(q)*mod, y, mod, h)
	return nil
}

func drawText(p *page, e Element, text string, x, y, w, h float64, warn func(string, ...any), where string) {
	lw, lh := w, h
	if e.Rotate%180 != 0 {
		lw, lh = h, w
	}
	maxS, minS, lhm := e.MaxSize, e.MinSize, e.LineHeight
	if maxS == 0 { // default: as large as the box height allows
		maxS = lh / (capHeight + descent([]string{text}))
	}
	if minS == 0 {
		minS = 5
	}
	if lhm == 0 {
		lhm = 1.1
	}
	lines, size, truncated := fitText(text, lw, lh, maxS, minS, e.MaxLines, lhm)
	if truncated {
		warn("%s: text %q truncated at %.1fpt", where, text, size)
	}
	align := e.Align
	if align == "" {
		align = "center"
	}
	stretch, stretchY := 0.0, 0.0
	if e.Stretch {
		if stretch = e.MaxStretch; stretch == 0 {
			stretch = 1.5
		}
		if stretchY = e.MaxStretchY; stretchY == 0 {
			stretchY = 1.6
		}
	}
	p.textBlock(lines, size, lhm*size, x+w/2, y+h/2, ((e.Rotate%360)+360)%360, align, lw, lh, stretch, stretchY)
}

func blockHeight(n int, size, lhm, desc float64) float64 {
	return float64(n-1)*lhm*size + (capHeight+desc)*size
}

// fitText picks the largest font size in [minSize,maxSize] at which text, word-wrapped,
// fits w×h. At minSize it truncates with "..." instead.
func fitText(text string, w, h, maxSize, minSize float64, maxLines int, lhm float64) (lines []string, size float64, truncated bool) {
	text = strings.Join(strings.Fields(text), " ")
	desc := descent([]string{text})
	for size = maxSize; size >= minSize-1e-9; size -= 0.25 {
		ls := wrap(text, w, size)
		if (maxLines == 0 || len(ls) <= maxLines) && blockHeight(len(ls), size, lhm, desc) <= h {
			return ls, size, false
		}
	}
	size = minSize
	ls := wrap(text, w, size)
	n := 1
	for blockHeight(n+1, size, lhm, desc) <= h && (maxLines == 0 || n+1 <= maxLines) {
		n++
	}
	if len(ls) > n {
		ls = ls[:n]
		last := []rune(ls[n-1])
		for len(last) > 0 && textWidth(string(last)+"...", size) > w {
			last = last[:len(last)-1]
		}
		ls[n-1] = strings.TrimSpace(string(last)) + "..."
	}
	return ls, size, true
}

// wrap greedily breaks text at spaces (and inside words wider than w).
func wrap(text string, w, size float64) []string {
	var lines []string
	cur := ""
	flush := func() {
		if cur != "" {
			lines = append(lines, cur)
			cur = ""
		}
	}
	for _, word := range strings.Fields(text) {
		for textWidth(word, size) > w { // hard-break an over-long word
			flush()
			rs := []rune(word) // cut on rune boundaries, not bytes
			cut := 1           // at least one rune, so the loop always makes progress
			for cut < len(rs) && textWidth(string(rs[:cut+1]), size) <= w {
				cut++
			}
			lines = append(lines, string(rs[:cut]))
			word = string(rs[cut:])
		}
		switch {
		case cur == "":
			cur = word
		case textWidth(cur+" "+word, size) <= w:
			cur += " " + word
		default:
			flush()
			cur = word
		}
	}
	flush()
	if len(lines) == 0 {
		lines = []string{""}
	}
	return lines
}
