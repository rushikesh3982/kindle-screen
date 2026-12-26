package main

import (
	"flag"
	"fmt"
	"image"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// run is the live dashboard on the Kindle. dashboard.sh pauses the Kindle's own interface first,
// watches the power button, and gives the Kindle back when this exits. Exit codes:
// 0 = asked to stop, 2 = bad settings, 3 = battery low and not charging.
func run(args []string) {
	fs := flag.NewFlagSet("run", flag.ExitOnError)
	conf := fs.String("conf", "dashboard.conf", "settings file")
	fbink := fs.String("fbink", "/var/local/kmc/bin/fbink", "FBInk, which draws on the screen")
	fs.Parse(args)

	cfg, err := loadConfig(*conf)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	logPath := filepath.Join(cfg.Dir, "dashboard.log")
	if st, err := os.Stat(logPath); err == nil && st.Size() > 256<<10 {
		os.Rename(logPath, logPath+".old")
	}
	if lf, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644); err == nil {
		log.SetOutput(lf)
	}
	log.SetFlags(log.LstdFlags)
	log.Printf("start (%s, weather every %v)", cfg.City, cfg.WeatherEvery)

	fonts, err := loadFonts(cfg)
	if err != nil {
		log.Printf("fonts: %v", err)
		os.Exit(2)
	}
	l := newLayout(fonts)
	loc := time.FixedZone("local", cfg.UTCOffset)
	ccw := cfg.PowerButton == "left"

	// Weather: start from the saved copy, refresh in the background so the clock is never late.
	var mu sync.Mutex
	var weather *Weather
	fresh := make(chan struct{}, 1) // new weather: redraw now rather than at the next minute
	if w, ok := loadWeather(cfg.Dir); ok {
		weather = &w
	}
	go func() {
		for {
			mu.Lock()
			stale := weather == nil || time.Since(weather.Fetched) >= cfg.WeatherEvery-time.Minute
			mu.Unlock()
			if stale {
				ensureWifi()
				if w, err := fetchWeather(cfg); err != nil {
					log.Printf("weather: %v", err)
					time.Sleep(10 * time.Minute) // try again sooner than usual
					continue
				} else {
					log.Printf("weather: %d°, code %d, AQI %d", w.Temp, w.Code, w.AQI)
					saveWeather(cfg.Dir, w)
					mu.Lock()
					weather = &w
					mu.Unlock()
					select {
					case fresh <- struct{}{}:
					default:
					}
				}
			}
			time.Sleep(time.Minute)
		}
	}()

	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)

	var prev *image.Gray
	lastFull := time.Time{}
	for {
		now := time.Now().In(loc)
		if cfg.Frontlight == "off" {
			lightOff()
		}
		bat, charging := battery()
		if bat >= 0 && bat <= cfg.LowBattery && !charging {
			log.Printf("battery %d%% and not charging: giving the Kindle back", bat)
			os.Exit(3)
		}
		mu.Lock()
		w := weather
		if w != nil && time.Since(w.Fetched) > 12*time.Hour {
			w = nil // too old to trust: show dashes
		}
		mu.Unlock()

		pic := rotate(l.Draw(Frame{Now: now, Battery: bat, Weather: w}).Gray, ccw)
		// A full (flashing) refresh once an hour clears e-ink ghosting; otherwise update only
		// what changed, without a flash.
		if prev == nil || now.Hour() != lastFull.Hour() || now.YearDay() != lastFull.YearDay() {
			if err := show(*fbink, pic, pic.Bounds(), true); err != nil {
				log.Printf("draw: %v", err)
			}
			lastFull = now
		} else if r := changed(prev, pic); !r.Empty() {
			if err := show(*fbink, pic, r, false); err != nil {
				log.Printf("draw: %v", err)
			}
		}
		prev = pic

		next := now.Truncate(time.Minute).Add(time.Minute).Add(200 * time.Millisecond)
		select {
		case <-quit:
			log.Printf("stop")
			os.Exit(0)
		case <-fresh:
		case <-time.After(time.Until(next)):
		}
	}
}

// changed: the box around every pixel that differs between two pictures (empty if none).
func changed(a, b *image.Gray) image.Rectangle {
	r := image.Rectangle{}
	bw := b.Bounds().Dx()
	for y := 0; y < b.Bounds().Dy(); y++ {
		row := y * b.Stride
		for x := 0; x < bw; x++ {
			if a.Pix[row+x] != b.Pix[row+x] {
				r = r.Union(image.Rect(x, y, x+1, y+1))
			}
		}
	}
	if r.Empty() {
		return r
	}
	return r.Inset(-4).Intersect(b.Bounds())
}

// show draws part of the picture on the screen with FBInk.
func show(fbink string, pic *image.Gray, r image.Rectangle, full bool) error {
	path := "/tmp/dashboard-part.png"
	if err := writePNG(path, pic.SubImage(r)); err != nil {
		return err
	}
	args := []string{"-q"}
	wave := "GL16" // greys, no flash
	if full {
		args, wave = append(args, "-f"), "GC16"
	}
	args = append(args, "-g", fmt.Sprintf("file=%s,x=%d,y=%d", path, r.Min.X, r.Min.Y), "-W", wave)
	if out, err := exec.Command(fbink, args...).CombinedOutput(); err != nil {
		return fmt.Errorf("%v: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

func lipcGet(prop string) (string, bool) {
	parts := strings.SplitN(prop, " ", 2)
	out, err := exec.Command("lipc-get-prop", parts[0], parts[1]).Output()
	if err != nil {
		return "", false
	}
	return strings.TrimSpace(string(out)), true
}

// battery: percent (-1 if unknown) and whether it's charging.
func battery() (int, bool) {
	if v, ok := lipcGet("com.lab126.powerd battLevel"); ok {
		pct, err := strconv.Atoi(v)
		if err == nil {
			c, _ := lipcGet("com.lab126.powerd isCharging")
			return pct, c == "1"
		}
	}
	// Fallback: the kernel's battery driver.
	caps, _ := filepath.Glob("/sys/class/power_supply/*/capacity")
	for _, p := range caps {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		pct, err := strconv.Atoi(strings.TrimSpace(string(b)))
		if err != nil {
			continue
		}
		st, _ := os.ReadFile(filepath.Join(filepath.Dir(p), "status"))
		s := strings.TrimSpace(string(st))
		return pct, s == "Charging" || s == "Full"
	}
	return -1, false
}

// ensureWifi asks the Kindle to (re)connect to Wi-Fi and waits up to 90 s. While the Kindle's
// own interface is paused, nothing else asks, so after the Kindle has slept Wi-Fi stays off.
func ensureWifi() {
	if _, err := exec.LookPath("lipc-set-prop"); err != nil {
		return // not on a Kindle
	}
	if s, _ := lipcGet("com.lab126.wifid cmState"); s == "CONNECTED" {
		return
	}
	exec.Command("lipc-set-prop", "com.lab126.cmd", "ensureConnection", "wifi").Run()
	for i := 0; i < 90; i++ {
		time.Sleep(time.Second)
		if s, _ := lipcGet("com.lab126.wifid cmState"); s == "CONNECTED" {
			return
		}
	}
	log.Printf("wifi: not connected after 90 s")
}

// lightOff turns the front light fully off. Even at brightness 0 in the Kindle's settings the
// light stays at hardware level 1, a faint glow; the Kindle's own sleep hides that, but the
// dashboard keeps it awake. Checked every minute in case the Kindle sets it again.
// dashboard.sh saved the Kindle's level before starting and puts it back when the dashboard ends.
func lightOff() {
	paths, _ := filepath.Glob("/sys/class/backlight/*/brightness")
	for _, p := range paths {
		if b, err := os.ReadFile(p); err == nil && strings.TrimSpace(string(b)) != "0" {
			if err := os.WriteFile(p, []byte("0"), 0o644); err != nil {
				log.Printf("front light: %v", err)
			} else {
				log.Printf("front light off (was %s)", strings.TrimSpace(string(b)))
			}
		}
	}
}
