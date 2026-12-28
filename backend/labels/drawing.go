package labels

import (
	"math"

	"github.com/makiuchi-d/gozxing"
)

// Drawing is the marks on one page, in points from its top left, all black but the outlines.
type Drawing struct {
	Codes    []Code    `json:"codes,omitempty"`
	Texts    []Text    `json:"texts,omitempty"`
	Outlines []Outline `json:"outlines,omitempty"`
	Ticks    []Tick    `json:"ticks,omitempty"`
}

// Code is a QR code or barcode.
type Code struct {
	X       float64 `json:"x"`
	Y       float64 `json:"y"`
	W       float64 `json:"w"`
	H       float64 `json:"h"`
	Columns int     `json:"columns"`
	Rows    int     `json:"rows"`
	Bits    []byte  `json:"bits" doc:"Which modules are black, row by row without padding, from each byte's highest bit"`
}

// Text is a line of Helvetica Bold.
type Text struct {
	Text  string  `json:"text"`
	CX    float64 `json:"cx" doc:"The point it is turned about, which X and Y are from"`
	CY    float64 `json:"cy"`
	Turn  int     `json:"turn" doc:"Clockwise, in degrees"`
	X     float64 `json:"x" doc:"Where its baseline starts"`
	Y     float64 `json:"y"`
	Width float64 `json:"width" doc:"What it is stretched to"`
	Size  float64 `json:"size"`
	Tall  float64 `json:"tall" doc:"How many times its height it is stretched to"`
}

// Outline is a label's edge.
type Outline struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
	W float64 `json:"w"`
	H float64 `json:"h"`
	R float64 `json:"r"`
}

// Tick is a line marking where copies of a label start.
type Tick struct {
	X1 float64 `json:"x1"`
	Y1 float64 `json:"y1"`
	X2 float64 `json:"x2"`
	Y2 float64 `json:"y2"`
}

func newCode(m *gozxing.BitMatrix, x, y, mw, mh float64) Code {
	w, h := m.GetWidth(), m.GetHeight()
	bits := make([]byte, (w*h+7)/8)
	for i := range w * h {
		if m.Get(i%w, i/w) {
			bits[i/8] |= 0x80 >> (i % 8)
		}
	}
	return Code{X: round(x), Y: round(y), W: round(mw * float64(w)), H: round(mh * float64(h)), Columns: w, Rows: h, Bits: bits}
}

// round keeps as much as the PDF does.
func round(v float64) float64 { return math.Round(v*1000) / 1000 }
