// Kindle dashboard: a clock, this month's calendar, the weather and the air quality, drawn on a
// jailbroken Kindle Paperwhite 3 standing on its side.
//
//	dashboard preview -conf dashboard.conf -o out.png [-at "2027-05-31 22:58"] [-battery 7] [-temp 44 -code 95 -aqi 312] [-kindle]
//	dashboard run -conf dashboard.conf        (on the Kindle, started by dashboard.sh)
package main

import (
	"flag"
	"fmt"
	"image"
	"image/png"
	"log"
	"os"
	"time"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	switch os.Args[1] {
	case "preview":
		preview(os.Args[2:])
	case "run":
		run(os.Args[2:])
	default:
		usage()
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: dashboard preview|run -conf dashboard.conf [options]  (-h for options)")
	os.Exit(2)
}

// preview draws one picture, for trying layouts and fonts on the Mac.
func preview(args []string) {
	fs := flag.NewFlagSet("preview", flag.ExitOnError)
	conf := fs.String("conf", "dashboard.conf", "settings file")
	out := fs.String("o", "preview.png", "picture to write")
	at := fs.String("at", "", `time to show, "2006-01-02 15:04" (default: now)`)
	battery := fs.Int("battery", 84, "battery percent to show")
	temp := fs.Int("temp", -100, "sample temperature (skips the internet)")
	code := fs.Int("code", 3, "sample WMO weather code, with -temp")
	aqi := fs.Int("aqi", 150, "sample AQI, with -temp")
	night := fs.Bool("night", false, "sample at night (moon icons), with -temp")
	kindle := fs.Bool("kindle", false, "turn the picture the way the Kindle's screen needs it")
	fs.Parse(args)

	cfg, err := loadConfig(*conf)
	if err != nil {
		log.Fatal(err)
	}
	fonts, err := loadFonts(cfg)
	if err != nil {
		log.Fatal(err)
	}
	var w *Weather
	if *temp > -100 {
		w = &Weather{Temp: *temp, Code: *code, AQI: *aqi, Day: !*night}
	} else if live, err := fetchWeather(cfg); err != nil {
		log.Printf("weather: %v (drawing without it)", err)
	} else {
		w = &live
	}
	loc := time.FixedZone("local", cfg.UTCOffset)
	now := time.Now().In(loc)
	if *at != "" {
		if now, err = time.ParseInLocation("2006-01-02 15:04", *at, loc); err != nil {
			log.Fatal(err)
		}
	}
	l := newLayout(fonts)
	pic := l.Draw(Frame{Now: now, Battery: *battery, Weather: w}).Gray
	if *kindle {
		pic = rotate(pic, cfg.PowerButton == "left")
	}
	if err := writePNG(*out, pic); err != nil {
		log.Fatal(err)
	}
	fmt.Printf("wrote %s (%dx%d) for %s; clock %.0f px\n", *out, pic.Bounds().Dx(), pic.Bounds().Dy(), now.Format("3:04 PM"), l.clock)
}

func writePNG(path string, img image.Image) error {
	f, err := os.Create(path + ".new")
	if err != nil {
		return err
	}
	enc := png.Encoder{CompressionLevel: png.BestSpeed}
	if err := enc.Encode(f, img); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(path+".new", path)
}
