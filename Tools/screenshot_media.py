#!/usr/bin/env python3
"""Sample media for Sami's App Store screenshot scenes, named in one language.

    Tools/screenshot_media.py <locale> <photos-dir> <tag-media-dir>

<photos-dir> gets six photographs for the optimiser scenes (task preview,
before/after, convert). <tag-media-dir> gets six short videos for the tag
editor scene: three episodes of one series and three films, each already
carrying a title, its episode numbers and a poster, the way a tagged library
looks.

Both rigs (capture_screenshots.sh, capture_screenshots_mac.sh) call this once
per locale. A localized listing whose UI is translated but whose files are all
called "Canyon rim.jpg" still reads as English, so the names, titles and the
series name are written in the listing's language.

The pictures are the sample photographs Ari's showcase uses, enlarged so they
are the size of something worth optimising. Their embedded captions are
stripped: one of them carries an English description that the tag editor
showed as the file's title.
"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SHOWCASE = os.path.normpath(os.path.join(HERE, "../../../Ari/Ari/Ari/Showcase"))

ROCK = "showcase-beach_rock.jpg"
SUNSET = "showcase-beach_sunset.jpg"
CANYON = "showcase-grand_canyon.jpg"
EARTH = "showcase-earthrise.jpg"

# (source, width) in the order of the names below.
PHOTOS = [(ROCK, 6000), (SUNSET, 6000), (CANYON, 6000), (EARTH, 6000), (CANYON, 5200), (SUNSET, 5200)]

PHOTO_NAMES = {
    "en-US": ["Cove at low tide", "Sunset over the point", "Canyon rim", "Earthrise",
              "Canyon rim, wider", "The point again"],
    "de-DE": ["Bucht bei Ebbe", "Sonnenuntergang an der Landspitze", "Canyonrand", "Erdaufgang",
              "Canyonrand, weiter", "Nochmal die Landspitze"],
    "fr-FR": ["Crique à marée basse", "Coucher de soleil sur la pointe", "Bord du canyon", "Lever de Terre",
              "Bord du canyon, plus large", "Encore la pointe"],
    "es-ES": ["Cala con marea baja", "Atardecer sobre el cabo", "Borde del cañón", "Salida de la Tierra",
              "Borde del cañón, más amplio", "Otra vez el cabo"],
    "it": ["Caletta con la bassa marea", "Tramonto sul promontorio", "Bordo del canyon", "Sorgere della Terra",
           "Bordo del canyon, più ampio", "Ancora il promontorio"],
    "pt-BR": ["Enseada na maré baixa", "Pôr do sol na ponta", "Borda do cânion", "Nascer da Terra",
              "Borda do cânion, mais aberta", "A ponta de novo"],
    "ja": ["干潮の入り江", "岬の夕日", "峡谷の縁", "地球の出", "峡谷の縁（広角）", "もう一度岬"],
    "ko": ["썰물 때의 만", "곶의 일몰", "협곡 가장자리", "지구돋이", "협곡 가장자리 (넓게)", "다시 본 곶"],
    "zh-Hans": ["退潮时的海湾", "海角日落", "峡谷边缘", "地出", "峡谷边缘（广角）", "又见海角"],
}

# series name, three episode titles, three film titles
TAGS = {
    "en-US": ("Summer Road Trip", ["Leaving Home", "The Coast", "The Canyon"],
              ["Earthrise", "Canyon Light", "Low Tide"]),
    "de-DE": ("Sommer-Roadtrip", ["Aufbruch", "An der Küste", "Im Canyon"],
              ["Erdaufgang", "Canyonlicht", "Ebbe"]),
    "fr-FR": ("Road trip d’été", ["Le départ", "La côte", "Le canyon"],
              ["Lever de Terre", "Lumière du canyon", "Marée basse"]),
    "es-ES": ("Viaje de verano", ["La partida", "La costa", "El cañón"],
              ["Salida de la Tierra", "Luz del cañón", "Marea baja"]),
    "it": ("Viaggio d’estate", ["La partenza", "La costa", "Il canyon"],
           ["Sorgere della Terra", "Luce sul canyon", "Bassa marea"]),
    "pt-BR": ("Viagem de verão", ["A partida", "O litoral", "O cânion"],
              ["Nascer da Terra", "Luz do cânion", "Maré baixa"]),
    "ja": ("夏のドライブ旅行", ["出発", "海岸へ", "峡谷へ"], ["地球の出", "峡谷の光", "干潮"]),
    "ko": ("여름 로드 트립", ["출발", "해안", "협곡"], ["지구돋이", "협곡의 빛", "썰물"]),
    "zh-Hans": ("夏日公路旅行", ["出发", "海岸", "峡谷"], ["地出", "峡谷之光", "退潮"]),
}
EPISODE_ART = [SUNSET, ROCK, CANYON]
FILM_ART = [EARTH, CANYON, ROCK]


def run(*cmd):
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)  # nosemgrep: dangerous-subprocess-use-audit (fixed commands, no shell)


def fresh(path):
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(path)


def photos(locale, out):
    fresh(out)
    for (src, width), name in zip(PHOTOS, PHOTO_NAMES[locale]):
        dest = os.path.join(out, name + ".jpg")
        run("sips", "-s", "format", "jpeg", "-s", "formatOptions", "best",
            "--resampleWidth", str(width), os.path.join(SHOWCASE, src), "--out", dest)
        run("exiftool", "-q", "-all=", "-overwrite_original", dest)


def video(src, dest, work, meta):
    """A two-second clip of a still, with a 16:9 poster and iTunes tags."""
    art = os.path.join(work, "poster.jpg")
    crop = "scale=1280:720:force_original_aspect_ratio=increase,crop=1280:720"
    run("ffmpeg", "-y", "-loglevel", "error", "-i", os.path.join(SHOWCASE, src),
        "-vf", crop, "-q:v", "3", art)
    args = ["ffmpeg", "-y", "-loglevel", "error",
            "-loop", "1", "-t", "2", "-i", os.path.join(SHOWCASE, src), "-i", art,
            "-map", "0:v", "-map", "1:v",
            "-vf", "scale=960:540:force_original_aspect_ratio=increase,crop=960:540,format=yuv420p",
            "-r", "24", "-c:v:0", "libx264", "-preset", "veryfast", "-crf", "30",
            "-c:v:1", "mjpeg", "-disposition:v:1", "attached_pic"]
    for key, value in meta.items():
        args += ["-metadata", f"{key}={value}"]
    args += ["-f", "mp4", dest]
    run(*args)


def tag_media(locale, out):
    fresh(out)
    work = os.path.join(out, ".work")
    os.makedirs(work)
    series, episodes, films = TAGS[locale]
    for n, (title, src) in enumerate(zip(episodes, EPISODE_ART), start=1):
        video(src, os.path.join(out, f"{series} S01E{n:02d}.mp4"), work, {
            "title": title, "show": series, "season_number": "1", "episode_sort": str(n),
            "episode_id": f"S01E{n:02d}", "media_type": "10"})
    for title, src in zip(films, FILM_ART):
        video(src, os.path.join(out, f"{title}.mp4"), work, {"title": title, "media_type": "9"})
    shutil.rmtree(work)


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in PHOTO_NAMES:
        sys.exit(f"usage: {sys.argv[0]} <{'|'.join(PHOTO_NAMES)}> <photos-dir> <tag-media-dir>")
    locale, photos_dir, tags_dir = sys.argv[1:]
    try:
        photos(locale, photos_dir)
        tag_media(locale, tags_dir)
    except subprocess.CalledProcessError as e:
        sys.exit(f"✗ {' '.join(e.cmd[:2])}… failed: {e.stderr.decode(errors='replace').strip()}")
    print(f"  • {locale}: {len(os.listdir(photos_dir))} photographs, {len(os.listdir(tags_dir))} tagged videos")


if __name__ == "__main__":
    main()
