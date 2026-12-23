# Christmas Scenes

_Code name: The Vibe. The internal names (`TheVibe` target and folders, `THEVIBE_*` debug variables) are kept on purpose, so the user-facing name can change later just by editing `PRODUCT_NAME`, `CFBundleDisplayName` and the bundle ID in `project.yml`._

Ambient-scene app for Apple TV, with iPhone, iPad and Mac builds from the same target. It boots to a vibe gallery, where the focused card plays live. Selecting a vibe opens it full screen, and swiping left or right changes the scene. Each scene has its own music.

## Run it

```sh
brew install xcodegen          # once
xcodegen generate              # regenerate TheVibe.xcodeproj from project.yml
open TheVibe.xcodeproj         # pick the "My Mac" / Apple TV / iPhone destination
```

Controls:

| | Apple TV | Mac | iPhone/iPad |
|---|---|---|---|
| Preview a vibe | focus a card | hover or ←/→ | tap once |
| Open | click | click or Return | tap again |
| Change scene | swipe ←/→ | ←/→ | swipe |
| Back | Menu | Esc | ✕ button |
| Music on/off | Play/Pause | Space | ♪ button |

Debug hooks for macOS builds:

- `THEVIBE_OPEN=christmas-cabin` opens a vibe directly.
- `THEVIBE_SNAPSHOT=/dir` renders each scene offscreen to PNG and then quits.

## Layout

```
TheVibe/App          app entry, root navigation, per-platform metrics
TheVibe/Views        gallery (VibeSelectView) and full-screen player (VibePlayerView)
TheVibe/Rendering    AmbientScene (SpriteKit): plate + masked layers + Ken Burns; particles; textures
TheVibe/Audio        AudioDirector: AVAudioEngine graph, crossfades between scene music
TheVibe/Model        scene manifest + catalog loading
TheVibe/Resources    vibes.json (gallery) and Scenes/<id>/ scene packs
VibeAudio/           DSP framework (synth + public-domain tunes), always built -O
tools/               plate generator, offline soundtrack renderer
exports/             rendered music tracks (.m4a)
```

## Scene packs

Each scene lives in `Resources/Scenes/<id>/`:

- `plate.jpg` is over-generated at 1.15× of 4K (4416×2484). The renderer slowly pans and zooms inside that margin, so nothing on screen ever stays still. That's the burn-in protection for plasma and OLED screens, and the UI chrome also fades away after 4 seconds.
- `mask_*.png` are alpha masks: the fire is clipped to the firebox and the snow to the window glass. Masks are children of the same node as the plate, so they move with the Ken Burns drift.
- `light_fire.png` maps how much firelight each pixel receives. An additive, flickering warm layer uses it to make the room breathe with the fire.
- Outdoor scenes stack several `snow` layers for depth. Each layer sets `depths` (0 is far, 1 is near), `top`/`bottom` (the spawn line and how far flakes fall), and optionally `parallax` (extra drift during the pan). Far layers can have a mask so near objects hide them. In `snowy-pines`, far flakes only show in the distant corridor and sky, while mid flakes and large out-of-focus near flakes fall over everything.
- `scene.json` lists the layers (`lightFlicker`, `fire`, `snow`, `candles`, `twinkle`) with normalized coordinates, and gives the audio spec.

The manifest format is platform-neutral on purpose. A web, Android TV or Roku renderer could read the same packs.

### Importing a real plate

`tools/import_scene.py` turns an existing image into a scene pack. Per-scene settings live in its `SCENES` table. You give it rough window polygons, and it separates the glass from the interior by color: outdoor night is blue and the room is warm. You can add hand-placed occluders where color can't decide, such as mullions or a lamp in front of the glass. The table also holds the firebox polygon, candle flame points, and regions in which to auto-detect twinkle lights. Source art is kept in `art/source/`.

```sh
.venv/bin/python tools/import_scene.py aframe-loft art/source/aframe-loft.png TheVibe/Resources/Scenes/aframe-loft
```

The two imported plates (`aframe-loft`, `cabin-bedroom`) are 2576×1444 and 256-color. The importer debands flat areas, but a full-color source at 4416×2484 or larger would look much better on a 4K TV.

**Art licensing:** the imported plates in `art/source/` were generated with Midjourney. Midjourney's terms grant ownership of generated images to subscribers on a paid plan. Companies with more than $1M in annual revenue need the Pro or Mega plan. Images made on the old free trial were licensed CC BY-NC. Check that the account used was on a qualifying plan, and re-read Midjourney's current terms before release. In the US, purely AI-generated images generally can't be copyrighted, so others could reuse them, but that doesn't stop you shipping them.

### Painting window masks by hand

Automatic window detection (color, divider detection, hand-placed occluders) gets most windows right. For exact control, paint the glass yourself:

1. Run the importer with `--export-window-mask`. It writes `art/masks/<scene>-window-start.png`: the scene's image with the current glass painted pure green (#00FF00).
2. In any image editor, paint or erase green so it covers exactly the glass where snow should fall. Leave frames, dividers and anything in front of the window unpainted.
3. Save it as `art/masks/<scene>-window.png` (any resolution, same aspect ratio) and run the importer again.

When `<scene>-window.png` exists it replaces automatic detection for that scene, including the scene's hand-placed occluders: the painting is the whole truth. Soft brush edges are fine: anything close to pure green counts.

```sh
.venv/bin/python tools/import_scene.py cabin-starlit art/source/cabin-starlit.png TheVibe/Resources/Scenes/cabin-starlit --export-window-mask
```

### Making a new plate

All scenes come from Midjourney plates imported with `tools/import_scene.py`. For a new one:

1. Generate at 16:9, ideally 4416×2484 or larger (Midjourney's upscaled export is 5824×3264). Leave about 7% of non-critical content at each edge, because the drift crops into it. For fireplaces, ask for an empty or ember-only firebox (or edit the flames out), so the animated fire isn't fighting a painted one.
2. Add a `SCENES` entry with the window polygons, fire opening and log outline, candle points, and snow layers, then run the importer.

The first two cabin scenes were procedural stand-ins drawn by `tools/generate_cabin.py` to prove the layer and mask pipeline. They've been removed. The script is still there and can recreate them if ever needed.

## App icons

The icons are a close crop of the Brick Hearth scene's own render, so they show the app's real animated fire. Rebuild them after changing the scene:

```sh
# Render stills: pan/zoom off; at six moments, the full frame, the fire alone, and the scene without fire.
THEVIBE_ICON=build/icon "build/dd/Build/Products/Debug/Christmas Scenes.app/Contents/MacOS/Christmas Scenes" -ApplePersistenceIgnoreState YES
# Build TheVibe/Assets.xcassets from one moment.
python3 tools/make_icons.py build/icon --frame 5
```

- **iPhone/iPad:** a 1024px square. The system applies the mask.
- **Mac:** the same art in a rounded square with a shadow, at every size, since macOS doesn't mask icons.
- **Apple TV:** a two-layer icon for the tilt effect when focused. The fire-lit brick and log are the back layer, and the flames are a transparent front layer. It comes in 400×240 @1x/@2x, plus 1280×768 for the App Store. There are also Top Shelf (1920×720) and Top Shelf Wide (2320×720) banners showing the whole decorated hearth.

Previews are in `exports/icon-previews/`.

## Music

`VibeAudio` synthesizes music live: a soft felt-piano voice with rolling left-hand arpeggios, a pad underneath, and an AVAudioUnitReverb hall. Each scene's `audio.music` is a pool of tunes, and `"christmas"` stands for every carol. The app shuffles the pool: songs play in random order, it reshuffles after each full pass, and the same song never plays twice in a row. All Christmas scenes share the pool, so swiping between them keeps the current song playing.

The library has 28 public-domain songs: Silent Night, What Child Is This (Greensleeves), O Holy Night, God Rest Ye Merry Gentlemen, Adeste Fideles, Hark! The Herald Angels Sing, Joy to the World, The First Noel, Angels We Have Heard on High, O Little Town of Bethlehem, It Came Upon the Midnight Clear, We Three Kings, Away in a Manger, Deck the Halls, Good King Wenceslas, O Christmas Tree, Coventry Carol, In the Bleak Midwinter, O Come, O Come, Emmanuel, Ding Dong Merrily on High, The Twelve Days of Christmas, Jingle Bells, Up on the Housetop, Jolly Old Saint Nicholas, Dance of the Sugar Plum Fairy, The Holly and the Ivy, Faith of Our Fathers, and Carol of the Bells (Shchedryk).

*Carol of the Bells* is Leontovych's *Shchedryk*, taken from a 1924 Kyiv edition of his works. Only the melody is used: the 1936 English words are still under copyright.

Each song is in `art/carols/` as a melody-only `.abc` file, with a `.json` file recording where it came from.

`VibeAudio/ABC.swift` reads the parts of ABC that hymn tunes use: key signatures and modes, accidentals, tuplets, broken rhythms, ties, repeats with endings, and inline key changes. Most source files carry no chord symbols. `Harmonizer` picks a chord for each beat with a Viterbi search: it scores how well each chord fits the melody, prefers the progressions hymns use, and holds chords through passing notes. Chord symbols in an `.abc` file override it.

To add a carol:

1. Transcribe the melody from a scan of a hymnal or carol book published before 1926.
2. Add the `.abc` file and its `.json` metadata (citation, scan URL, how it was transcribed) to `art/carols/`.
3. Add a row with the tune's name and tempo to `tools/build_carols.py`.
4. Run `python3 tools/build_carols.py`. It regenerates `VibeAudio/Carols.swift` and the sources table below.
5. Check it with `tools/render_soundtrack.sh --check-file <file.abc>`, which flags bars whose length doesn't match the meter.

**Settings** opens from the gear on the gallery screen, and on the Mac also from ⌘,. It has:
- **Playback:** *Normal*, or *Slowed*, which mimics "slowed + reverb" edits: 80% speed, which also lowers the pitch about 4 semitones, with longer note tails and a bigger, wetter cathedral reverb. Changing it crossfades to a new song in that style, and the choice is remembered.
- **Play music:** turns the generated music on or off.
- **Song sources:** every song's book, year and number, generated from `art/carols/*.json`, with links to the page scans on iPhone, iPad and Mac.

Render to a file, which is useful for other platforms:

```sh
tools/render_soundtrack.sh --all exports/songs        # one .m4a per carol, single pass
tools/render_soundtrack.sh --all exports/slowed --slowed   # the same, in the "Slowed" style
tools/render_soundtrack.sh christmas 600 exports/christmas-medley.m4a
tools/render_soundtrack.sh oHolyNight,joyToTheWorld 180 out.m4a
tools/render_soundtrack.sh --list
```

The DSP runs on the real-time audio thread, so it lives in its own framework that is always compiled with `-O`. A `-Onone` build can't keep up and the output breaks up.

Scene ambience such as fire crackle, wind or a chapel room tone is deliberately separate from the music. `audio.ambience` in `scene.json` is reserved for recorded soundscapes on their own bus.

### Sources

Every melody was transcribed for this project, note by note, directly from a page scan of a hymnal, carol book or songbook published before 1926. The melodies and those printed editions are public domain in the US, and we dedicate our melody-only transcriptions to the public domain. No third-party transcriptions are shipped: the Open Hymnal Project was used only to cross-check readings. Each `.abc` file's `S:` and `Z:` lines repeat its citation.

<!-- carol-sources:start -->
| Tune | Source (published before 1926) | Scan | Transcription |
|---|---|---|---|
| Silent Night (Stille Nacht) | *The Hymnal, as authorized and approved by the General Convention of the Protestant Episcopal Church in the USA*, Protestant Episcopal Church (Church Pension Fund / H. W. Gray), 1916, No. 546 'Holy Night' (Gruber, harm. Reinecke), printed p. 696 | [scan](https://hymnary.org/page/fetch/EH1916/771/high) | Ours, from the scan |
| What Child Is This (Greensleeves) | *The Methodist Sunday School Hymnal*, Eaton & Mains / Jennings & Graham (Methodist Episcopal Church), 1911, No. 67 'What Child is This' (Old English), printed p. 65 | [scan](https://hymnary.org/page/fetch/MSSH1911/78/high) | Ours, from the scan |
| O Holy Night (Cantique de Noel, Adam) | *De La Salle Hymnal for Catholic Schools and Choirs*, Christian Brothers; New York: La Salle Bureau, 1913, No. 8 'O Holy Night' (Adam), printed pp. 8-9 | [scan](https://archive.org/details/delasallehymnalf00chri/page/n19/mode/2up) | Ours, from the scan |
| God Rest Ye Merry, Gentlemen | *Carols Old and Carols New: for use at Christmas and other seasons of the Christian year*, Charles L. Hutchins; Boston: Parish Choir, 1916, Carol 722 (Traditional), printed p. 594 (songbook) | [scan](https://archive.org/details/carolsoldcarolsn00hutc/page/n627/mode/1up) | Ours, from the scan |
| O Come, All Ye Faithful (Adeste Fideles) | *The English Hymnal with Tunes*, Oxford University Press (music ed. R. Vaughan Williams), 1906, No. 28 'Adeste Fideles', printed p. 49 | [scan](https://hymnary.org/page/fetch/EH1906/49/high) | Ours, from the scan |
| Hark! The Herald Angels Sing (Mendelssohn) | *The Methodist Hymnal: official hymnal of the Methodist Episcopal Church and the Methodist Episcopal Church, South*, Eaton & Mains / Smith & Lamar, 1905, No. 111 'Mendelssohn' 7s D., printed p. 78 | [scan](https://hymnary.org/page/fetch/MHOH1905/78/high) | Ours, from the scan |
| Joy to the World (Antioch) | *The Methodist Hymnal: Official hymnal of the Methodist Episcopal Church and the Methodist Episcopal Church, South*, Eaton & Mains / Smith & Lamar, 1905, No. 107 (second tune, ANTIOCH), p. 75 | [scan](https://hymnary.org/page/fetch/MHOH1905/75/high) | Ours, from the scan |
| The First Noel | *The Hymnal: as authorized and approved by the General Convention of the Protestant Episcopal Church in the U.S.A. in the year of our Lord 1916*, Church Pension Fund (Episcopal Church), 1916, No. 551 (THE FIRST NOWELL), printed pp. 704-705 (hymnary scan pages 779-780) | [p1](https://hymnary.org/page/fetch/EH1916/779/high) [p2](https://hymnary.org/page/fetch/EH1916/780/high) | Ours, from the scan |
| Angels We Have Heard on High (Gloria) | *Carols Old and Carols New: for use at Christmas and other seasons of the Christian year*, Charles L. Hutchins (Boston: Parish Choir), 1916, Carol 181, printed p. 157 (hymnary scan page 159) (songbook) | [scan](https://hymnary.org/page/fetch/COCN1916/159/high) | Ours, from the scan |
| O Little Town of Bethlehem (St. Louis) | *The Methodist Hymnal: Official hymnal of the Methodist Episcopal Church and the Methodist Episcopal Church, South*, Eaton & Mains / Smith & Lamar, 1905, No. 121 (ST. LOUIS), p. 90 | [scan](https://hymnary.org/page/fetch/MHOH1905/90/high) | Ours, from the scan |
| It Came Upon the Midnight Clear (Carol, Willis) | *The Methodist Hymnal: Official hymnal of the Methodist Episcopal Church and the Methodist Episcopal Church, South*, Eaton & Mains / Smith & Lamar, 1905, No. 110 (CAROL, Richard S. Willis), p. 77 | [scan](https://hymnary.org/page/fetch/MHOH1905/77/high) | Ours, from the scan |
| We Three Kings (Three Kings of Orient, Hopkins) | *The Hymnal: as authorized and approved by the General Convention of the Protestant Episcopal Church in the U.S.A. in the year of our Lord 1916*, Church Pension Fund (Episcopal Church), 1916, No. 554 (THREE KINGS OF ORIENT), printed pp. 708-709 (hymnary scan pages 783-784) | [p1](https://hymnary.org/page/fetch/EH1916/783/high) [p2](https://hymnary.org/page/fetch/EH1916/784/high) | Ours, from the scan |
| Away in a Manger | *Hymnal for American Youth*, H. Augustine Smith, ed.; New York: The Century Co., 1919, No. 84, pp. 70-71 | [scan](https://archive.org/details/hymnalforamerica00smit/page/n97/mode/1up) | Ours, from the scan |
| Deck the Halls (Nos Galan) | *The National Song Book*, Charles Villiers Stanford, ed.; London: Boosey & Co., 1906, 'New Year's Eve (Nos Galan)', p. 199 (songbook) | [scan](https://archive.org/details/nationalsongbook00stan_0/page/n220/mode/1up) | Ours, from the scan |
| Good King Wenceslas | *Carols Old and Carols New*, Charles L. Hutchins, ed.; Boston: The Parish Choir, 1916, Carol 415, p. 345 (songbook) | [scan](https://archive.org/details/carolsoldcarolsn00hutc/page/n374/mode/1up) | Ours, from the scan |
| O Christmas Tree (O Tannenbaum) | *Deutsches Liederbuch fuer amerikanische Studenten*, Germanistische Gesellschaft, University of Wisconsin; Boston: D. C. Heath & Co., 1906, 'O Tannenbaum' (Volksweise), p. 32 (songbook) | [scan](https://archive.org/details/deutscheslieder00wiscgoog/page/n44/mode/1up) | Ours, from the scan |
| Coventry Carol | *The English Carol Book, Second Series*, Martin Shaw (music) & Percy Dearmer (words), eds.; London: A. R. Mowbray & Co.; Milwaukee: Morehouse, 1923, No. 38 'Coventry Carol' ('Tune 1591'), p. 83 (songbook) | [scan](https://archive.org/details/englishcarolbook00dear/page/n18/mode/1up) | Ours, from the scan |
| In the Bleak Midwinter (Cranham) | *The English Hymnal with Tunes*, Ralph Vaughan Williams (music ed.); London: Oxford University Press, 1906, No. 25 'Cranham' (G. Holst), p. 44 | [scan](https://archive.org/details/theenglishhymnal00milfuoft/page/n75/mode/1up) | Ours, from the scan |
| O Come, O Come, Emmanuel (Veni Emmanuel) | *The English Hymnal, with tunes*, Ed. Percy Dearmer & Ralph Vaughan Williams; London: Oxford University Press, 1906, Hymn 8 (tune VENI EMMANUEL, adapted by T. Helmore), p. 12 | [scan](https://archive.org/details/theenglishhymnal00milfuoft/page/n43/mode/1up) | Ours, from the scan |
| Ding Dong! Merrily on High (Branle de l'Official) | *The Cambridge Carol-Book, Being Fifty-two Songs for Christmas, Easter, and Other Seasons*, Ed. George Ratcliffe Woodward (harmony by Charles Wood); London: Society for Promoting Christian Knowledge, 1924, No. VIII 'Ding Dong! Merrily on High' (songbook) | [scan](http://www.hymnsandcarolsofchristmas.com/Hymns_and_Carols/Images/Woodward-Cambridge/007-b.jpg) | Ours, from the scan |
| The Twelve Days of Christmas | *The Twelve Days of Christmas: Traditional Song, arranged by Frederic Austin*, Frederic Austin (arr.); London: Novello & Co. (plate 13056), 1909, Voice part, p. 2 (verse 1) and p. 4 (verse 5 'Five Gold Rings' to 'Partridge in a Pear Tree') (songbook) | [scan](https://archive.org/details/twelvedaysofchri00aust/page/n5/mode/1up) | Ours, from the scan |
| Jingle Bells | *Heart Songs Dear to the American People ("Jingle, Bells")*, Joe Mitchell Chapple (ed.); Boston: Chapple Publishing Co. for World Syndicate Co., New York, 1909, pp. 148-149 (songbook) | [scan](https://archive.org/details/heartsongsdearto00chap/page/148/mode/2up) | Ours, from the scan |
| Up on the Housetop | *The Golden Book of Favorite Songs ("Up On The House-Top")*, John W. Beattie et al. (eds.); Chicago: Hall & McCreary, 1923, p. 75 (songbook) | [scan](https://archive.org/details/goldenbookoffavo00beat_0/page/75/mode/1up) | Ours, from the scan |
| Jolly Old Saint Nicholas | *The Golden Book of Favorite Songs ("Jolly Old Saint Nicholas")*, John W. Beattie et al. (eds.); Chicago: Hall & McCreary, 1923, p. 75 (songbook) | [scan](https://archive.org/details/goldenbookoffavo00beat_0/page/75/mode/1up) | Ours, from the scan |
| Dance of the Sugar Plum Fairy | *The Nutcracker Suite, Op. 71a (P. I. Tchaikovsky), arranged for piano solo: 'Dance of the Candy Fairy' (Danse de la Fee-Dragee)*, Stepan Esipoff (arr.), Carl Deis (ed.); New York: G. Schirmer, Schirmer's Library Vol. 1447 (plate 30537), 1922, No. 3 'Dance of the Candy Fairy', pp. 16-17 (bars 5-20) (songbook) | [p1](https://archive.org/details/nutcrackersuiteo00tcha/page/n21/mode/1up) [p2](https://archive.org/details/nutcrackersuiteo00tcha/page/n22/mode/1up) | Ours, from the scan |
| The Holly and the Ivy | *English Folk-Carols, with Pianoforte Accompaniment and an Introduction and Notes*, Cecil J. Sharp, collector and arranger; London: Novello & Co., 1911, No. VII 'The Holly and the Ivy', pp. 17-18 (songbook) | [p1](https://archive.org/details/englishfolkcarol00shar/page/n34/mode/1up) [p2](https://archive.org/details/englishfolkcarol00shar/page/n35/mode/1up) | Ours, from the scan |
| Faith of Our Fathers | *Hymnal for American Youth*, H. Augustine Smith, ed.; New York: The Century Co., 1919, No. 269, p. 227 | [p1](https://archive.org/details/hymnalforamerica00smit/page/n254/mode/1up) [p2](https://hymnary.org/page/fetch/HUCD1916/346/high) | Ours, from the scan |
| Carol of the Bells (Shchedryk) | *Muzychni tvory (Музичні твори), Zbirnyk 3*, M. Leontovych; Kyiv: Knyhospilka (Книгоспілка), printed by Trest 'Kyiv-Druk', 7th printing house, 1924, No. 25 'Shchedryk' (Щедрик), pp. 28-29 (bars 1-33) (songbook) | [p1](https://viewer.rsl.ru/rsl01004467463?page=28) [p2](https://viewer.rsl.ru/rsl01004467463?page=29) | Ours, from the scan |
<!-- carol-sources:end -->

### Apple Music

In Settings, *Music → Apple Music* plays an Apple Music playlist instead of our carols. The playlist can be one of Apple Music's own Christmas playlists, found with a catalog search, or one from your library. It plays shuffled and repeating through MusicKit's in-app player (`TheVibe/Audio/AppleMusic.swift`), continues across scenes, skips with Down on the remote, and pauses with Play/Pause. The choice is remembered.

One-time setup, since it can't be done from the project:
1. Go to developer.apple.com → Certificates, IDs & Profiles → Identifiers → `com.infantetech.christmasvibes` → **App Services** → enable **MusicKit**.
2. Build with your team selected in Signing & Capabilities. MusicKit's developer token is generated automatically for signed apps whose App ID has the service enabled.

Users need an Apple Music subscription to play catalog playlists. Playlists of music they own play without one.

### Bring your own music

The audio session uses `.mixWithOthers`. Turning generated music off fades it out so Spotify or Apple Music can play alongside. Integration options to explore:

- **Apple Music (MusicKit)** is native on tvOS, iOS and macOS. It's the cleanest way to get in-app "pick a playlist for this vibe".
- **Spotify** has no tvOS SDK. The iOS SDK (App Remote) controls the Spotify app. The Web API with Spotify Connect can start or transfer playback to a device, including the Spotify app on Apple TV, but on tvOS only the foreground app shows. Whether Spotify keeps playing in the background while The Vibe is in front needs testing on hardware. On iPhone and iPad it works via `mixWithOthers`.

## Other TVs

The scene-pack format plus pre-rendered music files are the portable pieces. Options, cheapest first:

1. **Pre-rendered loops.** Export each scene as a seamless 4K HEVC loop and play it in a thin native shell on Android/Google TV, Fire TV, Roku, Samsung Tizen or LG webOS. Burn-in drift is baked into the video.
2. **Web renderer.** WebGL/PixiJS reads `scene.json` and runs on Tizen and webOS, which are web-app platforms, and in a browser.
3. **Native Android TV.** Kotlin with a small OpenGL layer renderer.
