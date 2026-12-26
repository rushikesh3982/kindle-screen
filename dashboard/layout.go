package main

import (
	"fmt"
	"math"
	"strings"
	"time"
)

// The Kindle Paperwhite 3 screen on its side: 1448 x 1072 pixels, 300 ppi.
const (
	W, H   = 1448, 1072
	margin = 40
)

// Frame is everything one picture of the dashboard shows.
type Frame struct {
	Now     time.Time // local time to show
	Battery int       // percent; < 0 hides it
	Weather *Weather  // nil until the first successful fetch (shows dashes)
}

// Layout measurements that don't depend on the time or the weather, worked out once per font set.
type Layout struct {
	f     *Fonts
	clock float64 // clock digit size
	small float64 // battery and AM/PM size
	gap   float64 // between the clock digits and AM/PM
	band  float64 // battery baseline
	base  float64 // clock baseline
	btop  float64 // top of the bottom half
}

func newLayout(f *Fonts) *Layout {
	l := &Layout{f: f, small: 84, gap: 28}
	inner := float64(W - 2*margin)
	// Clock: the widest possible time, a gap and AM/PM together span the full width.
	ampm := math.Max(f.Medium.Width(l.small, "AM", 0), f.Medium.Width(l.small, "PM", 0))
	l.clock = math.Floor(100 * (inner - l.gap - ampm) / widestAt(f, 100))
	for l.clock > 8 && widestAt(f, l.clock)+l.gap+ampm > inner {
		l.clock--
	}
	l.band = 24 + f.Medium.Cap(l.small)
	l.base = l.band + 26 + f.Light.Cap(l.clock)
	l.btop = l.base + 50
	return l
}

func widestAt(f *Fonts, size float64) float64 {
	w := 0.0
	for h := 1; h <= 12; h++ {
		for m := 0; m < 60; m++ {
			w = math.Max(w, f.Light.Width(size, fmt.Sprintf("%d:%02d", h, m), 0))
		}
	}
	return w
}

// Draw renders a frame in landscape (W x H).
func (l *Layout) Draw(fr Frame) Canvas {
	f := l.f
	c := newCanvas(W, H, white)
	now := fr.Now

	// Top band: battery on the left. Below it the clock, with AM/PM to its right, the tops of
	// their letters level; the two together are centred.
	if fr.Battery >= 0 {
		c.Text(f.Medium, l.small, margin, l.band, fmt.Sprintf("%d%%", fr.Battery), 0, black)
	}
	hh := now.Hour() % 12
	if hh == 0 {
		hh = 12
	}
	hhmm := fmt.Sprintf("%d:%02d", hh, now.Minute())
	ampm := "AM"
	if now.Hour() >= 12 {
		ampm = "PM"
	}
	dw := f.Light.Width(l.clock, hhmm, 0)
	x := (W - (dw + l.gap + f.Medium.Width(l.small, ampm, 0))) / 2
	c.Text(f.Light, l.clock, x, l.base, hhmm, 0, black)
	top := l.base - f.Light.Cap(l.clock)
	c.Text(f.Medium, l.small, x+dw+l.gap, top+f.Medium.Cap(l.small), ampm, 0, black)

	// Bottom: [month strip] [calendar] | [weather, AQI]
	btop, bottom := l.btop, float64(H-margin)
	// Right column, stacked: weather icon over the temperature, then "AQI" over its number and
	// word. The size S is the largest that fills the height; the column is only as wide as the
	// widest item, and the calendar gets the rest.
	const fw = 40.0 // the AQI word (GOOD … SATISFACTORY)
	wcap := f.Medium.Cap(fw)
	stack := func(s float64) float64 { // height of the whole stack at size s
		return s*1.05 + s*0.22 + f.Light.Cap(s) + s*0.45 + f.Light.Cap(s) + s*0.22 + f.Light.Cap(s) + s*0.22 + wcap
	}
	S := 200.0
	for S > 40 && stack(S) > bottom-btop-28 {
		S--
	}
	isz, a, b := S*1.05, S*0.22, S*0.45 // icon size, gap within a group, gap between the two
	lw := 8 + math.Ceil(math.Max(math.Max(f.Light.Width(S, "AQI", 0), f.Light.Width(S, "488", 0)),
		math.Max(f.Light.Width(S, "48°", 0), f.Medium.Width(fw, "SATISFACTORY", 0.06))))
	const G = 60.0 // gap holding the vertical line
	rx := W - margin - lw
	c.Rect(rx-G/2, btop, rx-G/2+2, bottom, black)
	const SW = 118.0 // month strip width
	gx := margin + SW + 40.0
	colw := (rx - G - gx) / 7

	// Calendar, Monday first, today circled.
	first := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, now.Location())
	offset := (int(first.Weekday()) + 6) % 7
	days := first.AddDate(0, 1, -1).Day()
	rows := (offset + days + 6) / 7
	fh := 38.0
	for i, name := range []string{"MO", "TU", "WE", "TH", "FR", "SA", "SU"} {
		c.TextCentred(f.Medium, fh, gx+colw*(float64(i)+0.5), btop+f.Medium.Cap(fh), name, 0, black)
	}
	y0 := btop + f.Medium.Cap(fh) + 16
	rh := (bottom - y0) / float64(rows)
	fn := math.Floor(math.Min(72, rh*0.70))
	for d := 1; d <= days; d++ {
		cell := offset + d - 1
		cx := gx + colw*(float64(cell%7)+0.5)
		cy := y0 + rh*(float64(cell/7)+0.5)
		ink := uint8(black)
		if d == now.Day() { // today: white figures in a solid black circle
			rr := math.Min(math.Min(colw/2-2, rh/2-1), f.Regular.Width(fn, "28", 0)/2+16)
			c.Disc(cx, cy, rr, black)
			ink = white
		}
		c.TextCentred(f.Regular, fn, cx, cy+f.Regular.Cap(fn)/2, fmt.Sprint(d), 0, ink)
	}
	ybot := y0 + rh*(float64(rows)-0.5) + f.Regular.Cap(fn)/2 // bottom of the last row of dates

	// Month: white letters turned sideways in a black strip as tall as the vertical line.
	c.Rect(margin, btop, margin+SW, bottom, black)
	mon := strings.ToUpper(now.Month().String()[:3])
	const mt = 0.14
	fm := 300.0
	for fm > 8 && (f.Regular.Cap(fm) > SW-44 || f.Regular.Width(fm, mon, mt) > (bottom-btop)-80) {
		fm--
	}
	tw, th := int(f.Regular.Width(fm, mon, mt))+6, int(f.Regular.Cap(fm))+6
	t := newCanvas(tw, th, black)
	t.Text(f.Regular, fm, 3, f.Regular.Cap(fm)+3, mon, mt, white)
	r := rotate(t.Gray, true) // reads bottom to top
	c.Paste(r, int(margin+(SW-float64(r.Bounds().Dx()))/2), int((btop+bottom-float64(r.Bounds().Dy()))/2))

	// Right: the stack, centred between the top of the calendar and its last row.
	mid := rx + lw/2
	tcap := f.Light.Cap(S)
	y := btop + (ybot-btop-stack(S))/2

	deg, aqi, word := "--", "--", ""
	if w := fr.Weather; w != nil {
		deg, aqi, word = fmt.Sprint(w.Temp), fmt.Sprint(w.AQI), aqiWord(w.AQI)
		c.WeatherIcon(mid-isz/2, y, isz, w.Code, w.Day, math.Max(5, math.Round(S*0.055)))
	}
	y += isz + a + tcap
	// Centre the figures; the degree sign hangs after them.
	dx := mid - f.Light.Width(S, deg, 0)/2
	c.Text(f.Light, S, dx, y, deg, 0, black)
	c.Text(f.Light, S, dx+f.Light.Width(S, deg, 0), y, "°", 0, black)
	y += b + tcap
	c.TextCentred(f.Light, S, mid, y, "AQI", 0, black)
	y += a + tcap
	c.TextCentred(f.Light, S, mid, y, aqi, 0, black)
	y += a + wcap
	if word != "" {
		c.TextCentred(f.Medium, fw, mid, y, word, 0.06, black)
	}
	return c
}
