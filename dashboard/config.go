package main

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Config comes from a small key=value file (dashboard.conf). Lines starting with # are comments.
type Config struct {
	City         string // a name for the log only
	Lat, Lon     float64
	WeatherEvery time.Duration // how often to fetch weather and air quality
	FontLight    string        // font files; empty = the built-in Outfit
	FontRegular  string
	FontMedium   string
	PowerButton  string // where the power button is when the Kindle stands on its side: "left" or "right"
	LowBattery   int    // below this (and not charging) the dashboard ends so the Kindle can sleep
	Frontlight   string // "off" (fully dark while running) or "keep" (leave the Kindle's level)
	Dir          string // folder for the log and the saved weather
	UTCOffset    int    // the place's offset from UTC in seconds, e.g. +05:30 = 19800
}

func defaultConfig() Config {
	return Config{
		WeatherEvery: 60 * time.Minute,
		PowerButton:  "left",
		LowBattery:   10,
		Frontlight:   "off",
		Dir:          ".",
	}
}

func loadConfig(path string) (Config, error) {
	c := defaultConfig()
	f, err := os.Open(path)
	if err != nil {
		return c, err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	haveOffset := false
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			return c, fmt.Errorf("%s line %d: expected key=value", path, n)
		}
		k, v = strings.TrimSpace(k), strings.TrimSpace(v)
		var perr error
		switch k {
		case "city":
			c.City = v
		case "latitude":
			c.Lat, perr = strconv.ParseFloat(v, 64)
		case "longitude":
			c.Lon, perr = strconv.ParseFloat(v, 64)
		case "weather_minutes":
			var m int
			m, perr = strconv.Atoi(v)
			c.WeatherEvery = time.Duration(m) * time.Minute
		case "font_light":
			c.FontLight = v
		case "font_regular":
			c.FontRegular = v
		case "font_medium":
			c.FontMedium = v
		case "power_button":
			if v != "left" && v != "right" {
				perr = fmt.Errorf("must be left or right")
			}
			c.PowerButton = v
		case "low_battery":
			c.LowBattery, perr = strconv.Atoi(v)
		case "frontlight":
			if v != "off" && v != "keep" {
				perr = fmt.Errorf("must be off or keep")
			}
			c.Frontlight = v
		case "dir":
			c.Dir = v
		case "utc_offset":
			c.UTCOffset, perr = parseOffset(v)
			haveOffset = true
		default:
			return c, fmt.Errorf("%s line %d: unknown setting %q", path, n, k)
		}
		if perr != nil {
			return c, fmt.Errorf("%s line %d (%s): %v", path, n, k, perr)
		}
	}
	// Font files are found next to the settings file, so the same settings work on the Mac and the Kindle.
	for _, f := range []*string{&c.FontLight, &c.FontRegular, &c.FontMedium} {
		if *f != "" && !filepath.IsAbs(*f) {
			*f = filepath.Join(filepath.Dir(path), *f)
		}
	}
	if c.Lat == 0 && c.Lon == 0 {
		return c, fmt.Errorf("%s: latitude and longitude are required", path)
	}
	if !haveOffset {
		return c, fmt.Errorf("%s: utc_offset is required (e.g. +05:30)", path)
	}
	if c.WeatherEvery < 15*time.Minute {
		c.WeatherEvery = 15 * time.Minute
	}
	return c, sc.Err()
}

// parseOffset reads "+05:30" or "-04:00" as seconds.
func parseOffset(v string) (int, error) {
	sign := 1
	switch {
	case strings.HasPrefix(v, "+"):
		v = v[1:]
	case strings.HasPrefix(v, "-"):
		sign, v = -1, v[1:]
	}
	h, m, ok := strings.Cut(v, ":")
	hh, err1 := strconv.Atoi(h)
	mm, err2 := 0, error(nil)
	if ok {
		mm, err2 = strconv.Atoi(m)
	}
	if err1 != nil || err2 != nil || hh > 14 || mm > 59 {
		return 0, fmt.Errorf("expected an offset like +05:30")
	}
	return sign * (hh*3600 + mm*60), nil
}
