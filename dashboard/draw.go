package main

import (
	"embed"
	"image"
	"image/color"
	"image/draw"
	"math"
	"os"

	"golang.org/x/image/font"
	"golang.org/x/image/font/opentype"
	"golang.org/x/image/math/fixed"
)

//go:embed fonts/Outfit-Light.ttf fonts/Outfit-Regular.ttf fonts/Outfit-Medium.ttf
var builtinFonts embed.FS

const (
	black = 0
	white = 255
)

// Type is one font file at any size. Sizes are in pixels.
type Type struct {
	f     *opentype.Font
	faces map[float64]font.Face
	cap   float64 // cap height at 100 px
}

// Fonts are the three weights the layout uses: light for big numbers, regular, medium for small labels.
type Fonts struct{ Light, Regular, Medium *Type }

func loadType(path, builtin string) (*Type, error) {
	var b []byte
	var err error
	if path != "" {
		b, err = os.ReadFile(path)
	} else {
		b, err = builtinFonts.ReadFile(builtin)
	}
	if err != nil {
		return nil, err
	}
	f, err := opentype.Parse(b)
	if err != nil {
		return nil, err
	}
	t := &Type{f: f, faces: map[float64]font.Face{}}
	bb, _ := font.BoundString(t.face(100), "H")
	t.cap = -float64(bb.Min.Y) / 64
	return t, nil
}

func loadFonts(c Config) (*Fonts, error) {
	l, err := loadType(c.FontLight, "fonts/Outfit-Light.ttf")
	if err != nil {
		return nil, err
	}
	r, err := loadType(c.FontRegular, "fonts/Outfit-Regular.ttf")
	if err != nil {
		return nil, err
	}
	m, err := loadType(c.FontMedium, "fonts/Outfit-Medium.ttf")
	if err != nil {
		return nil, err
	}
	return &Fonts{l, r, m}, nil
}

func (t *Type) face(size float64) font.Face {
	size = math.Floor(size)
	if f, ok := t.faces[size]; ok {
		return f
	}
	f, err := opentype.NewFace(t.f, &opentype.FaceOptions{Size: size, DPI: 72, Hinting: font.HintingNone})
	if err != nil {
		panic(err)
	}
	t.faces[size] = f
	return f
}

// Cap height in px: from the baseline to the top of a capital letter or digit.
func (t *Type) Cap(size float64) float64 { return t.cap * math.Floor(size) / 100 }

// Width of text at a size, with extra letter spacing (track, as a fraction of the size).
func (t *Type) Width(size float64, text string, track float64) float64 {
	f := t.face(size)
	w, n := 0.0, 0
	for _, r := range text {
		a, _ := f.GlyphAdvance(r)
		w += float64(a) / 64
		n++
	}
	if n > 1 {
		w += math.Floor(size) * track * float64(n-1)
	}
	return w
}

// Fit: the largest whole size up to max at which text (with tracking) is no wider than w.
func (t *Type) Fit(max, w float64, text string, track float64) float64 {
	s := math.Floor(max)
	for s > 8 && t.Width(s, text, track) > w {
		s--
	}
	return s
}

// Canvas is a greyscale picture we draw on.
type Canvas struct{ *image.Gray }

func newCanvas(w, h int, bg uint8) Canvas {
	c := Canvas{image.NewGray(image.Rect(0, 0, w, h))}
	draw.Draw(c.Gray, c.Bounds(), image.NewUniform(color.Gray{bg}), image.Point{}, draw.Src)
	return c
}

// Text draws text with its left end at x and its baseline at y.
func (c Canvas) Text(t *Type, size, x, y float64, text string, track float64, ink uint8) {
	f := t.face(size)
	d := font.Drawer{Dst: c.Gray, Src: image.NewUniform(color.Gray{ink}), Face: f}
	for _, r := range text {
		d.Dot = fixed.Point26_6{X: fixed.Int26_6(math.Round(x * 64)), Y: fixed.Int26_6(math.Round(y * 64))}
		d.DrawString(string(r))
		a, _ := f.GlyphAdvance(r)
		x += float64(a)/64 + math.Floor(size)*track
	}
}

// TextCentred draws text centred on x, baseline at y.
func (c Canvas) TextCentred(t *Type, size, x, y float64, text string, track float64, ink uint8) {
	c.Text(t, size, x-t.Width(size, text, track)/2, y, text, track, ink)
}

func (c Canvas) set(x, y int, v uint8) {
	if image.Pt(x, y).In(c.Bounds()) {
		c.Pix[c.PixOffset(x, y)] = v
	}
}

func (c Canvas) Rect(x0, y0, x1, y1 float64, v uint8) {
	r := image.Rect(int(math.Round(x0)), int(math.Round(y0)), int(math.Round(x1)), int(math.Round(y1)))
	draw.Draw(c.Gray, r, image.NewUniform(color.Gray{v}), image.Point{}, draw.Src)
}

// fill sets every pixel in the box for which inside(x, y) is true (pixel centres).
func (c Canvas) fill(x0, y0, x1, y1 float64, v uint8, inside func(x, y float64) bool) {
	for y := int(math.Floor(y0)); y <= int(math.Ceil(y1)); y++ {
		for x := int(math.Floor(x0)); x <= int(math.Ceil(x1)); x++ {
			if inside(float64(x)+0.5, float64(y)+0.5) {
				c.set(x, y, v)
			}
		}
	}
}

// Disc fills a circle, with a one-pixel soft edge so it looks round rather than stepped.
func (c Canvas) Disc(cx, cy, r float64, v uint8) {
	for y := int(math.Floor(cy - r - 1)); y <= int(math.Ceil(cy+r+1)); y++ {
		for x := int(math.Floor(cx - r - 1)); x <= int(math.Ceil(cx+r+1)); x++ {
			cov := math.Max(0, math.Min(1, r+0.5-math.Hypot(float64(x)+0.5-cx, float64(y)+0.5-cy)))
			if cov > 0 && image.Pt(x, y).In(c.Bounds()) {
				i := c.PixOffset(x, y)
				c.Pix[i] = uint8(math.Round(float64(c.Pix[i])*(1-cov) + float64(v)*cov))
			}
		}
	}
}

// Ring: a circle outline of radius r (outer edge) and stroke w.
func (c Canvas) Ring(cx, cy, r, w float64, v uint8) {
	c.fill(cx-r, cy-r, cx+r, cy+r, v, func(x, y float64) bool {
		d := math.Hypot(x-cx, y-cy)
		return d <= r && d >= r-w
	})
}

// Line: a thick line with round ends.
func (c Canvas) Line(x1, y1, x2, y2, w float64, v uint8) {
	dx, dy := x2-x1, y2-y1
	l2 := dx*dx + dy*dy
	c.fill(math.Min(x1, x2)-w, math.Min(y1, y2)-w, math.Max(x1, x2)+w, math.Max(y1, y2)+w, v, func(x, y float64) bool {
		t := 0.0
		if l2 > 0 {
			t = math.Max(0, math.Min(1, ((x-x1)*dx+(y-y1)*dy)/l2))
		}
		return math.Hypot(x-(x1+t*dx), y-(y1+t*dy)) <= w/2
	})
}

// Polygon fills a polygon (even-odd rule).
func (c Canvas) Polygon(pts [][2]float64, v uint8) {
	x0, y0, x1, y1 := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for _, p := range pts {
		x0, y0, x1, y1 = math.Min(x0, p[0]), math.Min(y0, p[1]), math.Max(x1, p[0]), math.Max(y1, p[1])
	}
	c.fill(x0, y0, x1, y1, v, func(x, y float64) bool {
		in := false
		for i, j := 0, len(pts)-1; i < len(pts); j, i = i, i+1 {
			a, b := pts[i], pts[j]
			if (a[1] > y) != (b[1] > y) && x < (b[0]-a[0])*(y-a[1])/(b[1]-a[1])+a[0] {
				in = !in
			}
		}
		return in
	})
}

// Paste copies src onto the canvas with its top-left corner at (x, y).
func (c Canvas) Paste(src *image.Gray, x, y int) {
	draw.Draw(c.Gray, src.Bounds().Add(image.Pt(x, y)), src, src.Bounds().Min, draw.Src)
}

// rotate turns a picture a quarter turn: anticlockwise if ccw, else clockwise.
func rotate(src *image.Gray, ccw bool) *image.Gray {
	b := src.Bounds()
	w, h := b.Dx(), b.Dy()
	dst := image.NewGray(image.Rect(0, 0, h, w))
	for v := 0; v < h; v++ {
		for u := 0; u < w; u++ {
			p := src.Pix[src.PixOffset(b.Min.X+u, b.Min.Y+v)]
			if ccw {
				dst.Pix[dst.PixOffset(v, w-1-u)] = p
			} else {
				dst.Pix[dst.PixOffset(h-1-v, u)] = p
			}
		}
	}
	return dst
}

// Mask is a yes/no picture used to outline solid shapes (the cloud).
type Mask struct {
	w, h int
	px   []bool
}

func newMask(w, h int) *Mask { return &Mask{w, h, make([]bool, w*h)} }
func (m *Mask) at(x, y int) bool {
	return x >= 0 && y >= 0 && x < m.w && y < m.h && m.px[y*m.w+x]
}

// morph grows (grow=true) or shrinks a mask by r pixels (square neighbourhood, two passes).
func (m *Mask) morph(r int, grow bool) *Mask {
	pass := func(src *Mask, horiz bool) *Mask {
		out := newMask(src.w, src.h)
		for y := 0; y < src.h; y++ {
			for x := 0; x < src.w; x++ {
				v := !grow
				for k := -r; k <= r; k++ {
					var s bool
					if horiz {
						s = src.at(x+k, y)
					} else {
						s = src.at(x, y+k)
					}
					if grow && s {
						v = true
						break
					}
					if !grow && !s {
						v = false
						break
					}
				}
				out.px[y*src.w+x] = v
			}
		}
		return out
	}
	return pass(pass(m, true), false)
}
