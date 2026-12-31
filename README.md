<p align="center">
  <a href="https://wemiller.com/apps/sami/"><img src="docs/readme/icon.png" width="128" height="128" alt="Sami's app icon"></a>
</p>

<h1 align="center">Sami</h1>

<p align="center"><b>Get your storage back. Keep every photo.</b></p>

<p align="center">
  <a href="https://apps.apple.com/app/id6758907995"><img src="docs/readme/app-store.png" height="44" alt="Get Sami on the App Store"></a>&nbsp;
  <a href="https://wemiller.com/apps/sami/"><img src="docs/readme/website.png" height="44" alt="See more on the website"></a>
</p>

<p align="center">
  <img src="docs/readme/hero.webp" width="100%" alt="Four Sami screens on an iPhone: the task list, a photo compared before and after, the quality settings, and the tag editor">
</p>

Your phone is full. Again. Sami finds the photos, videos and PDFs that take up more room than they need, makes them smaller, and shows you the difference before you keep anything.

It works on iPhone, iPad and Mac, and it does the work right there on your device. Your photos aren't uploaded anywhere.

## What Sami does

- **Shows you first.** Slide between the original and the smaller copy. The photo up there went from 15.8 MB to 1.3 MB.
- **Finds the sweet spot.** Turn on Visually Lossless, and Sami picks the smallest size that still looks the same.
- **Runs itself.** Point a task at an album or a folder, choose every day, week or month, and get on with your life. Shortcuts can start it too.
- **Looks after the originals.** Turn on backups, and Sami copies and checks each original before it replaces anything.
- **Brings a toolbox.** Convert files, tag films and shows with artwork and chapters, take Live Photos apart, and play old Flash movies.

## Free, and Pro

| Free | Sami Pro |
|---|---|
| 10 photos, videos or files a month | As many as you like |
| Side-by-side preview | Schedules and watched folders |
| No account, no ads | The full toolbox: tags, Live Photos, Flash, WebP and AV1 |

Pro is optional. You can pay monthly, yearly, or once for good, and it's also part of the Miller Suite and Ultimate plans. [Prices are here](https://wemiller.com/apps/sami/pricing/). If you bought Sami before Pro existed, you keep every feature.

## Get it

[Download Sami from the App Store](https://apps.apple.com/app/id6758907995). You need iOS, iPadOS or macOS 26 or later.

## Build it yourself

You need a Mac with a current version of Xcode.

```sh
git clone https://github.com/blaineam/Sami.git
cd Sami
echo '{}' > Sami/Suite/MillerSuiteRegistry.json
open Sami.xcodeproj
```

The third line makes an empty stand-in for a file that isn't in this repository. Everything but the shared Miller Suite plans works without the real one. Choose your own team under Signing, then press Run.

Curious how it all fits together? [How Sami works](docs/HOW-IT-WORKS.md) walks through the tasks, the backup checks and the encoders. The heavy lifting is done by [Lathe](https://github.com/blaineam/Lathe), an open-source media engine you can use in your own apps.

## Lend a hand

Bugs, ideas and pull requests are all welcome. [Open an issue](https://github.com/blaineam/Sami/issues), or read [how to contribute](CONTRIBUTING.md) first. We keep things friendly here, and the [code of conduct](CODE_OF_CONDUCT.md) says how. For a security problem, please use **Report a vulnerability** on the Security tab.

## License

Sami's code is free software under the [GNU AGPL, version 3 or later](LICENSE). Read it, learn from it, change it and share it, as long as you pass the same freedoms on.

The name, icon and artwork stay with Sami, and [TRADEMARKS.md](TRADEMARKS.md) explains what that means for a fork. Parts made by other people keep [their own licenses](THIRD-PARTY-NOTICES.md).

<p align="center"><sub>Made by <a href="https://wemiller.com">Blaine Miller</a>, along with <a href="https://wemiller.com/apps/">a whole family of apps</a>.</sub></p>
