<p align="center"><img src="docs/icon.png" width="128" alt=""></p>
<h1 align="center">Yod</h1>
<p align="center">A native iPhone app for your Anki cards.<br>Open source, free, and it works without the internet.</p>

Yod runs Anki's own engine on the phone, compiled into the app. Scheduling, FSRS, search, sync and file formats are therefore exactly Anki's, and your collection stays compatible with Anki on every other device. Everything you see around it is new and made for iOS 26.

*Yod* comes from Uzbek *yod olmoq*, “to learn by heart”.

<p align="center">
  <img src="docs/screens/home.png" width="24%" alt="The start screen with today's goal, the streak and the decks">
  <img src="docs/screens/answer.png" width="24%" alt="An Arabic card with its answer and the four buttons">
  <img src="docs/screens/goal.png" width="24%" alt="The daily goal is reached, under a night sky with one star for each card learned">
  <img src="docs/screens/stats.png" width="24%" alt="Statistics with the night sky and a year of study days">
  <img src="docs/screens/discover.png" width="24%" alt="Ready-made decks, sorted by subject">
  <img src="docs/screens/inside.png" width="24%" alt="A look at the cards of a deck before adding it">
  <img src="docs/screens/lookup.png" width="24%" alt="Looking up a word while writing a note">
  <img src="docs/screens/dark.png" width="24%" alt="The start screen in dark mode">
</p>

> Yod is an independent project. It is not made, supported or endorsed by Ankitects, the makers of [Anki](https://apps.ankiweb.net). Their official iPhone app is AnkiMobile; buying it pays for the development of Anki itself.

## What it does

**Study**
- Tap to see the answer, then answer with buttons or a swipe. Undo anything.
- Every card you learn becomes a star in your own night sky. It dims when the card is due and shines again once you review it.
- All card types: cloze, image occlusion, typed answers, MathJax, audio, video, custom HTML, CSS and scripts.
- Cards that still have Anki's plain standard page get a calmer one, if you like. Pages with a look of their own stay exactly as their author made them.
- Read aloud in the card's language, record your own voice and compare, write on the card with a finger or Pencil, auto advance.
- Study from the Home Screen: the widget shows a card, turns it over and takes your answer.

**Find cards**
- Discover lists open-licensed decks from GitHub and Zenodo. Look at real cards before you add a deck, and get a whole series at once, such as all 114 surahs of the Quran.
- Browse AnkiWeb's shared decks inside the app; a downloaded deck goes straight into your collection.
- Open `.apkg`, `.colpkg`, `.csv` and `.txt` files, or any link to one.

**Make cards**
- Rich text, photos, camera, drawings, recordings, spoken words, image occlusion.
- Look a word up in Wiktionary and Tatoeba, and add its meaning, sound and example with a tap.
- Paste a list, or scan a page of a textbook, and get one note per line.
- Send text, links and pictures from other apps with the Share button.

**Keep control**
- Sync with AnkiWeb or your own sync server, in the background too.
- Every deck option of Anki, including FSRS with optimisation and a workload simulator, easy days, filtered decks, custom study.
- Browser with full Anki search, bulk edits, find and replace, and a search for notes you have twice.
- Note types with a template editor and live preview.
- Statistics with a year at a glance, true retention, forecast and best hours.
- Automatic backups, database and media checks, export of everything. If the collection is ever damaged, Yod says so and offers the way back.
- Siri, Shortcuts, Control Center, Lock Screen widgets, reminders, keyboard shortcuts, VoiceOver.

## Put it on your iPhone

Yod is not in the App Store. You need a Mac with Xcode 26, an iPhone with iOS 26 and an Apple ID; a free one is enough, but then iOS asks for a fresh build every seven days. The installer offers to do that by itself whenever the iPhone is near your Mac, and Yod reminds you the day before. Your cards stay when you install again. An iPad works the same way.

```sh
brew install xcodegen protobuf && curl https://sh.rustup.rs -sSf | sh
git clone --recurse-submodules --shallow-submodules https://github.com/aziznizomofficial/yod
YOD_BUNDLE_ID=your.name.yod yod/deploy/install.sh
```

The first build compiles Anki's engine, which takes about ten minutes. Without a Mac, sign the `.ipa` from [Releases](https://github.com/aziznizomofficial/yod/releases) with a tool such as AltStore or Sideloadly.

**Bring your collection:** sign in to AnkiWeb in the app, open a `.colpkg` file, or copy `collection.anki2` and `collection.media` from another Anki into *Files › On My iPhone › Yod › Transfer*. That folder is there as long as Yod has no cards.

## Your data

Your cards, reviews and settings stay on your phone. There are no accounts, no analytics and no advertising. Yod talks to other computers only for these things:

| When | With whom |
| --- | --- |
| You turn on sync | AnkiWeb, or the server you enter |
| You open Discover or get a deck | GitHub, Zenodo, AnkiWeb, or the link you gave |
| You look up a word | Wiktionary, Wikimedia and Tatoeba |
| A card you study contains a web address | that address |

Cards from other people can contain scripts. They run in a web view that can only read your media folder, and they cannot reach the engine or your collection.

## How it is built

| Folder | What is in it |
| --- | --- |
| `vendor/anki` | Anki 26.11, unchanged, as a submodule |
| `engine` | A small C interface to Anki's Rust library |
| `app/Packages/YodCore` | Swift access to the engine: 219 generated, typed calls, and the logic that needs no screen |
| `app/Yod` | The app, in SwiftUI |
| `app/YodWidgets`, `app/YodShare` | Widgets and controls, and the Share sheet |
| `catalog` | The scripts that build the Discover list. They run every week |
| `tools` | Building the engine, generating the Swift calls, updating Anki's web files |
| `deploy` | Installing on an iPhone, and the `.ipa` for releases |

```sh
tools/build-engine.sh                 # engine for iPhone, Simulator and Mac
swift test --package-path app/Packages/YodCore
cd app && xcodegen && open Yod.xcodeproj    # ⌘U walks through every screen
deploy/test.sh                        # the installer, played through without an iPhone
```

To move to a newer Anki: check out its tag in `vendor/anki`, then run `tools/build-engine.sh`, `tools/gen-api.sh` and `tools/sync-web-assets.sh`.

**Your deck in Discover:** put an `.apkg` into a public GitHub repository with an open licence and give the repository the topic `anki-deck`. The next weekly run will find it.

## Licence

[GNU AGPL 3.0 or later](LICENSE), like Anki. Yod exists because of the work of Ankitects and [Anki's contributors](https://github.com/ankitects/anki/blob/main/CONTRIBUTORS). The star in the icon is a nod to Anki's logo by Alex Fraser. The app also contains [MathJax](https://www.mathjax.org) and [SwiftProtobuf](https://github.com/apple/swift-protobuf), both under the Apache 2.0 licence, and the libraries that Anki lists for its [engine](https://github.com/ankitects/anki/blob/26.11/cargo/licenses.json) and its [web parts](https://github.com/ankitects/anki/blob/26.11/ts/licenses.json). Decks in Discover belong to their authors, under the licence shown next to each one.
