package main

import "math"

// cloudInside: is (x, y) inside a solid cloud of width cw whose flat bottom is at yb? (height ≈ 0.63·cw)
func cloudInside(x, y, x0, yb, cw, grow float64) bool {
	r1, r2, r3 := 0.21*cw, 0.17*cw, 0.27*cw
	xl, xr, xm := x0+r1, x0+cw-r2, x0+0.52*cw
	in := func(cx, cy, r float64) bool { return math.Hypot(x-cx, y-cy) <= r+grow }
	return in(xl, yb-r1, r1) || in(xr, yb-r2, r2) || in(xm, yb-0.36*cw, r3) ||
		(x >= xl && x <= xr && y >= yb-r2-grow && y <= yb+grow)
}

// cloudLine draws an outlined cloud (stroke st). With gap > 0 it first clears a white margin
// around it, so it can sit in front of a sun or moon.
func (c Canvas) cloudLine(x0, yb, cw, st, gap float64) {
	pad := int(st*2+gap) + 4
	bx, by := int(x0)-pad, int(yb-0.63*cw)-pad
	m := newMask(int(cw)+2*pad, int(0.63*cw)+2*pad)
	for y := 0; y < m.h; y++ {
		for x := 0; x < m.w; x++ {
			m.px[y*m.w+x] = cloudInside(float64(bx+x)+0.5, float64(by+y)+0.5, x0, yb, cw, 0)
		}
	}
	if gap > 0 {
		g := m.morph(int(gap), true)
		for i, v := range g.px {
			if v {
				c.set(bx+i%m.w, by+i/m.w, white)
			}
		}
	}
	inner := m.morph(int(st), false)
	for i, v := range m.px {
		if v && !inner.px[i] {
			c.set(bx+i%m.w, by+i/m.w, black)
		} else if v {
			c.set(bx+i%m.w, by+i/m.w, white)
		}
	}
}

func (c Canvas) sunLine(cx, cy, r, st float64) {
	c.Ring(cx, cy, r*0.42, st, black)
	for k := 0; k < 8; k++ {
		a := float64(k) * math.Pi / 4
		c.Line(cx+math.Cos(a)*r*0.64, cy+math.Sin(a)*r*0.64, cx+math.Cos(a)*r*0.94, cy+math.Sin(a)*r*0.94, st, black)
	}
}

func (c Canvas) moon(cx, cy, r float64) {
	c.Disc(cx, cy, r*0.8, black)
	c.Disc(cx+r*0.38, cy-r*0.28, r*0.68, white)
}

// WeatherIcon draws the icon for a WMO weather code in an s×s box at (x, y).
func (c Canvas) WeatherIcon(x, y, s float64, code int, day bool, st float64) {
	switch {
	case code == 0 || code == 1: // clear
		if day {
			c.sunLine(x+s/2, y+s/2, s/2, st)
		} else {
			c.moon(x+s/2, y+s/2, s/2)
		}
	case code == 2: // partly cloudy
		if day {
			c.sunLine(x+s*0.36, y+s*0.36, s*0.34, st)
		} else {
			c.moon(x+s*0.36, y+s*0.36, s*0.32)
		}
		c.cloudLine(x+s*0.2, y+s*0.88, s*0.8, st, st*1.5)
	case code == 45 || code == 48: // fog
		for k, ab := range [][2]float64{{0.1, 0.8}, {0.22, 0.95}, {0.05, 0.7}, {0.25, 0.9}} {
			yy := y + s*(0.22+float64(k)*0.19)
			c.Line(x+s*ab[0], yy, x+s*ab[1], yy, st, black)
		}
	case code >= 95: // thunderstorm
		c.cloudLine(x, y+s*0.64, s, st, 0)
		bolt := [][2]float64{{0.55, 0.5}, {0.36, 0.8}, {0.5, 0.8}, {0.4, 1.02}, {0.68, 0.7}, {0.54, 0.7}, {0.64, 0.5}}
		pts := make([][2]float64, len(bolt))
		for i, p := range bolt {
			pts[i] = [2]float64{x + s*p[0], y + s*p[1]}
		}
		c.Polygon(pts, white)
		for i := range pts {
			a, b := pts[i], pts[(i+1)%len(pts)]
			c.Line(a[0], a[1], b[0], b[1], st, black)
		}
	case code >= 51: // drizzle, rain, showers (snow shows as rain)
		c.cloudLine(x, y+s*0.64, s, st, 0)
		for k := 0; k < 3; k++ {
			bx := x + s*(0.27+float64(k)*0.23)
			c.Line(bx, y+s*0.78, bx-s*0.07, y+s*0.97, st, black)
		}
	default: // overcast
		c.cloudLine(x, y+s/2+s*0.315, s, st, 0)
	}
}
