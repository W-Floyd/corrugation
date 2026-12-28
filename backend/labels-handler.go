package backend

import (
	"context"
	"net/http"
	"strings"

	"github.com/W-Floyd/corrugation/backend/labels"
	"github.com/danielgtaylor/huma/v2"
)

// maxLabels bounds one PDF, copies included.
const maxLabels = 3000

var GetLabelSheetOperation = huma.Operation{
	Method:  http.MethodGet,
	Path:    "/api/labels/sheet",
	Summary: "Describe the sheet labels are printed on",
}

type LabelSheetBody struct {
	Columns     int     `json:"columns"`
	Rows        int     `json:"rows"`
	ByColumn    bool    `json:"byColumn" doc:"Labels run down each column in turn, not along each row"`
	LabelWidth  float64 `json:"labelWidth" doc:"In points"`
	LabelHeight float64 `json:"labelHeight" doc:"In points"`
	PageWidth   float64 `json:"pageWidth" doc:"In points"`
	PageHeight  float64 `json:"pageHeight" doc:"In points"`
	Left        float64 `json:"left" doc:"Of the first label, in points"`
	Top         float64 `json:"top" doc:"Of the first label, in points"`
	ColumnGap   float64 `json:"columnGap" doc:"In points"`
	RowGap      float64 `json:"rowGap" doc:"In points"`
	Corner      float64 `json:"corner" doc:"Radius of a label's corners, in points"`
}

func GetLabelSheet(ctx context.Context, _ *struct{}) (*struct{ Body LabelSheetBody }, error) {
	l, err := labels.DefaultLayout()
	if err != nil {
		return nil, err
	}
	left, top := l.Origin()
	return &struct{ Body LabelSheetBody }{LabelSheetBody{
		Columns:     l.Grid.Columns,
		Rows:        l.Grid.Rows,
		ByColumn:    l.Grid.Fill == "columns",
		LabelWidth:  float64(l.Grid.LabelWidth),
		LabelHeight: float64(l.Grid.LabelHeight),
		PageWidth:   float64(l.Page.Width),
		PageHeight:  float64(l.Page.Height),
		Left:        left,
		Top:         top,
		ColumnGap:   float64(l.Grid.ColumnGap),
		RowGap:      float64(l.Grid.RowGap),
		Corner:      float64(l.Grid.CornerRadius),
	}}, nil
}

var RenderLabelsOperation = huma.Operation{
	Method:   http.MethodPost,
	Path:     "/api/labels",
	Metadata: map[string]any{readOnlySafe: true},
	Summary:  "Render labels as a PDF",
}

type LabelsInput struct {
	Site   string `json:"site" maxLength:"200" doc:"Where the QR codes lead, e.g. https://example.com"`
	Labels []struct {
		Code string `json:"code" minLength:"1" maxLength:"80" doc:"Reference number, for the QR code and barcode"`
		Text string `json:"text,omitempty" maxLength:"200" doc:"Printed beside them; default is the code"`
	} `json:"labels" minItems:"1" maxItems:"3000"`
	Repeat  int    `json:"repeat,omitempty" minimum:"1" maximum:"100" doc:"Copies of each label"`
	Skip    string `json:"skip,omitempty" maxLength:"1000" doc:"Cells of the first sheet to leave blank, from 1 in fill order: 6, 1-4, -4, 8-"`
	Outline bool   `json:"outline,omitempty" doc:"Trace each label, to check alignment on plain paper"`
}

type LabelsBody struct {
	PDF      []byte   `json:"pdf"`
	Sheets   int      `json:"sheets"`
	Warnings []string `json:"warnings" doc:"What may not print or scan well"`
}

// prepare gives what to render, or the error to answer with.
func (b LabelsInput) prepare() (*labels.Layout, []labels.Item, labels.Options, error) {
	o := labels.Options{Repeat: b.Repeat, Skip: b.Skip, Outline: b.Outline}
	if n := len(b.Labels) * max(b.Repeat, 1); n > maxLabels {
		return nil, nil, o, huma.Error422UnprocessableEntity("too many labels at once")
	}
	l, err := labels.DefaultLayout()
	if err != nil {
		return nil, nil, o, err
	}
	if err := l.LinkTo(b.Site); err != nil {
		return nil, nil, o, huma.Error422UnprocessableEntity(err.Error())
	}
	items := make([]labels.Item, len(b.Labels))
	for i, in := range b.Labels {
		items[i] = labels.Item{Code: strings.TrimSpace(in.Code), Text: strings.TrimSpace(in.Text)}
		if items[i].Code == "" {
			return nil, nil, o, huma.Error422UnprocessableEntity("a label has no code")
		}
		if items[i].Text == "" {
			items[i].Text = items[i].Code
		}
	}
	return l, items, o, nil
}

func RenderLabels(ctx context.Context, input *struct{ Body LabelsInput }) (*struct{ Body LabelsBody }, error) {
	l, items, o, err := input.Body.prepare()
	if err != nil {
		return nil, err
	}
	pdf, sheets, warnings, err := l.PDF(items, o)
	if err != nil {
		return nil, huma.Error422UnprocessableEntity(err.Error())
	}
	return &struct{ Body LabelsBody }{LabelsBody{PDF: pdf, Sheets: sheets, Warnings: append([]string{}, warnings...)}}, nil
}

var DrawLabelsOperation = huma.Operation{
	Method:   http.MethodPost,
	Path:     "/api/labels/drawing",
	Metadata: map[string]any{readOnlySafe: true},
	Summary:  "Describe the marks on one sheet of labels, to preview it without the PDF",
}

type LabelsDrawingBody struct {
	Drawing  labels.Drawing `json:"drawing"`
	Sheet    int            `json:"sheet" doc:"The one drawn: the last, if there are fewer than asked for"`
	Sheets   int            `json:"sheets"`
	Warnings []string       `json:"warnings" doc:"What may not print or scan well, on any sheet"`
}

func DrawLabels(ctx context.Context, input *struct {
	Sheet int `query:"sheet" default:"1" minimum:"1" doc:"From 1"`
	Body  LabelsInput
}) (*struct{ Body LabelsDrawingBody }, error) {
	l, items, o, err := input.Body.prepare()
	if err != nil {
		return nil, err
	}
	d, at, sheets, warnings, err := l.Draw(items, o, input.Sheet)
	if err != nil {
		return nil, huma.Error422UnprocessableEntity(err.Error())
	}
	return &struct{ Body LabelsDrawingBody }{LabelsDrawingBody{Drawing: d, Sheet: at, Sheets: sheets, Warnings: append([]string{}, warnings...)}}, nil
}
