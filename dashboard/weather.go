package main

import (
	"crypto/tls"
	"crypto/x509"
	_ "embed"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// Public root certificates, copied in by build.sh, so HTTPS works whatever the Kindle's own
// (possibly old) certificate store contains.
//
//go:embed cacerts.pem
var caCerts []byte

// Weather is what the dashboard shows from the internet.
type Weather struct {
	Temp    int       `json:"temp"`    // °C, current
	Code    int       `json:"code"`    // WMO weather code
	Day     bool      `json:"day"`     // daylight (sun or moon icon)
	AQI     int       `json:"aqi"`     // India's national AQI
	Offset  int       `json:"offset"`  // the place's UTC offset in seconds, from the weather service
	Fetched time.Time `json:"fetched"` // when it was fetched
}

var client = func() *http.Client {
	pool := x509.NewCertPool()
	pool.AppendCertsFromPEM(caCerts)
	return &http.Client{
		Timeout:   30 * time.Second,
		Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool}},
	}
}()

func getJSON(url string, v any) error {
	resp, err := client.Get(url)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("%s: HTTP %d", url, resp.StatusCode)
	}
	return json.NewDecoder(resp.Body).Decode(v)
}

// fetchWeather asks Open-Meteo (free, no key) for the current weather and the last 24 hours of
// PM2.5 and PM10, from which it works out India's AQI.
func fetchWeather(c Config) (Weather, error) {
	q := fmt.Sprintf("latitude=%.4f&longitude=%.4f&timezone=auto", c.Lat, c.Lon)
	var w struct {
		Offset  int `json:"utc_offset_seconds"`
		Current struct {
			Temp  float64 `json:"temperature_2m"`
			Code  int     `json:"weather_code"`
			IsDay int     `json:"is_day"`
		} `json:"current"`
	}
	if err := getJSON("https://api.open-meteo.com/v1/forecast?"+q+"&current=temperature_2m,weather_code,is_day", &w); err != nil {
		return Weather{}, err
	}
	var a struct {
		Hourly struct {
			Time []string   `json:"time"`
			PM25 []*float64 `json:"pm2_5"`
			PM10 []*float64 `json:"pm10"`
		} `json:"hourly"`
	}
	if err := getJSON("https://air-quality-api.open-meteo.com/v1/air-quality?"+q+"&hourly=pm2_5,pm10&past_days=1&forecast_days=1", &a); err != nil {
		return Weather{}, err
	}
	// The hourly times are local to the place; find the current hour, then average the 24 before it.
	now := time.Now().UTC().Add(time.Duration(w.Offset) * time.Second).Format("2006-01-02T15")
	last := -1
	for i, t := range a.Hourly.Time {
		if len(t) >= 13 && t[:13] <= now {
			last = i
		}
	}
	if last < 0 {
		return Weather{}, fmt.Errorf("air quality: no data for %s", now)
	}
	avg := func(vals []*float64) (float64, error) {
		sum, n := 0.0, 0
		for i := max(0, last-23); i <= last && i < len(vals); i++ {
			if vals[i] != nil {
				sum += *vals[i]
				n++
			}
		}
		if n == 0 {
			return 0, fmt.Errorf("air quality: no readings")
		}
		return sum / float64(n), nil
	}
	pm25, err := avg(a.Hourly.PM25)
	if err != nil {
		return Weather{}, err
	}
	pm10, err := avg(a.Hourly.PM10)
	if err != nil {
		return Weather{}, err
	}
	return Weather{
		Temp:    int(math.Round(w.Current.Temp)),
		Code:    w.Current.Code,
		Day:     w.Current.IsDay == 1,
		AQI:     indianAQI(pm25, pm10),
		Offset:  w.Offset,
		Fetched: time.Now(),
	}, nil
}

// indianAQI: India's National AQI from 24-hour average PM2.5 and PM10 (CPCB breakpoints).
// The official index can also use other pollutants; these two decide it most of the time.
func indianAQI(pm25, pm10 float64) int {
	sub := func(c float64, bps [][2]float64) float64 {
		for i := 1; i < len(bps); i++ {
			if c <= bps[i][0] {
				c0, i0, c1, i1 := bps[i-1][0], bps[i-1][1], bps[i][0], bps[i][1]
				return i0 + (c-c0)*(i1-i0)/(c1-c0)
			}
		}
		return 500
	}
	a := sub(pm25, [][2]float64{{0, 0}, {30, 50}, {60, 100}, {90, 200}, {120, 300}, {250, 400}, {380, 500}})
	b := sub(pm10, [][2]float64{{0, 0}, {50, 50}, {100, 100}, {250, 200}, {350, 300}, {430, 400}, {510, 500}})
	return int(math.Round(math.Max(a, b)))
}

func aqiWord(v int) string {
	switch {
	case v <= 50:
		return "GOOD"
	case v <= 100:
		return "SATISFACTORY"
	case v <= 200:
		return "MODERATE"
	case v <= 300:
		return "POOR"
	case v <= 400:
		return "VERY POOR"
	}
	return "SEVERE"
}

func saveWeather(dir string, w Weather) error {
	b, _ := json.Marshal(w)
	tmp := filepath.Join(dir, "weather.json.new")
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, filepath.Join(dir, "weather.json"))
}

func loadWeather(dir string) (Weather, bool) {
	var w Weather
	b, err := os.ReadFile(filepath.Join(dir, "weather.json"))
	if err != nil || json.Unmarshal(b, &w) != nil {
		return Weather{}, false
	}
	return w, true
}
