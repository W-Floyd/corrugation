package labels

import (
	"bytes"
	"compress/zlib"
	"fmt"
	"io"
	"math"
	"strings"
)

// Helvetica-Bold advance widths (1/1000 em) for ASCII 32..126.
var helvBoldWidths = [95]int{
	278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278,
	556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611,
	975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778,
	667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556,
	333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
	611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584,
}

const (
	capHeight = 0.718 // em
	descender = 0.207 // em
)

// textWidth is the width in points of s (ASCII only) at the given size.
func textWidth(s string, size float64) float64 {
	w := 0
	for _, r := range s {
		w += glyphWidth(r)
	}
	return float64(w) * size / 1000
}

func glyphWidth(r rune) int {
	if r < 32 || r > 126 {
		r = '?'
	}
	return helvBoldWidths[r-32]
}

// page accumulates one PDF content stream. Coordinates are points, origin top-left, y down.
// It keeps the same marks in drawing, for showing without a PDF reader.
type page struct {
	h       float64
	buf     bytes.Buffer
	drawing Drawing
}

func (p *page) f(format string, a ...any) { fmt.Fprintf(&p.buf, format+"\n", a...) }

func (p *page) save()    { p.f("q") }
func (p *page) restore() { p.f("Q") }

func (p *page) rect(x, y, w, h float64) { p.f("%.3f %.3f %.3f %.3f re", x, p.h-y-h, w, h) }

func (p *page) fill()   { p.f("f") }
func (p *page) stroke() { p.f("S") }

func (p *page) gray(g float64)            { p.f("%.2f g %.2f G", g, g) }
func (p *page) lineWidth(w float64)       { p.f("%.3f w", w) }
func (p *page) rgbStroke(r, g, b float64) { p.f("%.2f %.2f %.2f RG", r, g, b) }

// line strokes from (x1, y1) to (x2, y2).
func (p *page) line(x1, y1, x2, y2 float64) {
	p.drawing.Ticks = append(p.drawing.Ticks, Tick{round(x1), round(y1), round(x2), round(y2)})
	p.f("%.3f %.3f m %.3f %.3f l", x1, p.h-y1, x2, p.h-y2)
	p.stroke()
}

// roundRect appends a rounded-rectangle path.
func (p *page) roundRect(x, y, w, h, r float64) {
	p.drawing.Outlines = append(p.drawing.Outlines, Outline{round(x), round(y), round(w), round(h), round(r)})
	r = math.Min(r, math.Min(w, h)/2)
	k := r * (1 - 0.5522847498)
	b := p.h - y - h // bottom edge in PDF space
	t := b + h
	p.f("%.3f %.3f m", x+r, b)
	p.f("%.3f %.3f l", x+w-r, b)
	p.f("%.3f %.3f %.3f %.3f %.3f %.3f c", x+w-k, b, x+w, b+k, x+w, b+r)
	p.f("%.3f %.3f l", x+w, t-r)
	p.f("%.3f %.3f %.3f %.3f %.3f %.3f c", x+w, t-k, x+w-k, t, x+w-r, t)
	p.f("%.3f %.3f l", x+r, t)
	p.f("%.3f %.3f %.3f %.3f %.3f %.3f c", x+k, t, x, t-k, x, t-r)
	p.f("%.3f %.3f l", x, b+r)
	p.f("%.3f %.3f %.3f %.3f %.3f %.3f c", x, b+k, x+k, b, x+r, b)
	p.f("h")
}

// textBlock draws lines of text centred on (cx, cy), rotated clockwise by deg.
// Lines are laid out in an unrotated frame of the given line pitch.
func (p *page) textBlock(lines []string, size, pitch, cx, cy float64, deg int, align string, boxW, boxH, maxStretch, maxStretchY float64) {
	n := len(lines)
	block := float64(n-1)*pitch + (capHeight+descent(lines))*size
	v := 1.0 // vertical stretch: taller glyphs when width, not height, limits the size
	if maxStretchY > 1 && block > 0 {
		v = math.Max(1, math.Min(maxStretchY, boxH/block))
	}
	th := float64(deg) * math.Pi / 180
	c, s := math.Cos(th), math.Sin(th)
	p.save()
	p.f("%.5f %.5f %.5f %.5f %.3f %.3f cm", c, -s, s, c, cx, p.h-cy)
	p.f("BT /F1 %.3f Tf", size)
	for i, ln := range lines {
		w := textWidth(ln, size)
		sc := 1.0
		if maxStretch > 1 && w > 0 { // widen glyphs to fill the box
			sc = math.Min(maxStretch, boxW/w)
			sc = math.Max(sc, 1)
		}
		w *= sc
		x := -w / 2
		switch align {
		case "left":
			x = -boxW / 2
		case "right":
			x = boxW/2 - w
		}
		y := v * (block/2 - capHeight*size - float64(i)*pitch)
		if ln != "" {
			p.drawing.Texts = append(p.drawing.Texts, Text{
				Text: printable(ln), CX: round(cx), CY: round(cy), Turn: deg,
				X: round(x), Y: round(-y), Width: round(w), Size: round(size), Tall: round(v),
			})
		}
		p.f("%.2f Tz 1 0 0 %.4f %.3f %.3f Tm (%s) Tj", sc*100, v, x, y, pdfEscape(ln))
	}
	p.f("ET")
	p.restore()
}

// printable is s with what the font lacks as "?".
func printable(s string) string {
	return strings.Map(func(r rune) rune {
		if r < 32 || r > 126 {
			return '?'
		}
		return r
	}, s)
}

func pdfEscape(s string) string {
	var b strings.Builder
	for _, r := range printable(s) {
		if r == '(' || r == ')' || r == '\\' {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// writePDF serialises pages (all of size w×h points) to out.
func writePDF(out io.Writer, w, h float64, pages []*page) error {
	var buf bytes.Buffer
	var offsets []int
	obj := func(body string) int {
		offsets = append(offsets, buf.Len())
		id := len(offsets)
		fmt.Fprintf(&buf, "%d 0 obj\n%s\nendobj\n", id, body)
		return id
	}
	buf.WriteString("%PDF-1.4\n")
	// 1 catalog, 2 pages, 3 font, then per page: content, page.
	obj("<< /Type /Catalog /Pages 2 0 R >>")
	kids := make([]string, len(pages))
	for i := range pages {
		kids[i] = fmt.Sprintf("%d 0 R", 5+2*i)
	}
	obj(fmt.Sprintf("<< /Type /Pages /Kids [%s] /Count %d >>", strings.Join(kids, " "), len(pages)))
	obj("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
	for _, pg := range pages {
		var z bytes.Buffer
		zw := zlib.NewWriter(&z)
		zw.Write(pg.buf.Bytes())
		zw.Close()
		offsets = append(offsets, buf.Len())
		content := len(offsets)
		fmt.Fprintf(&buf, "%d 0 obj\n<< /Filter /FlateDecode /Length %d >>\nstream\n", content, z.Len())
		buf.Write(z.Bytes())
		buf.WriteString("\nendstream\nendobj\n")
		obj(fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.3f %.3f] /Contents %d 0 R /Resources << /Font << /F1 3 0 R >> >> >>", w, h, content))
	}
	xref := buf.Len()
	fmt.Fprintf(&buf, "xref\n0 %d\n0000000000 65535 f \n", len(offsets)+1)
	for _, o := range offsets {
		fmt.Fprintf(&buf, "%010d 00000 n \n", o)
	}
	fmt.Fprintf(&buf, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(offsets)+1, xref)
	_, err := out.Write(buf.Bytes())
	return err
}

// descent is the em fraction below the baseline the lines actually use, so text without
// descenders (e.g. all caps) is centred on its ink rather than on reserved space.
func descent(lines []string) float64 {
	for _, l := range lines {
		if strings.ContainsAny(l, "gjpqy,;()[]{}|_@Q") {
			return descender
		}
	}
	return 0
}
