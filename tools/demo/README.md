# The demo videos

The videos show the real app, not a mock-up of it. A test copy of Lectern runs with a made-up student's lectures, clicks through the
window and films it. `compose.swift` then adds the pointer, the camera and the captions.

```
tools/demo/make.sh                  films everything and cuts every video, into app/build/demo
tools/demo/film.sh <folder> study   films one take
```

It needs a built app (`app/build.sh --build-only`), ffmpeg and the Xcode command line tools. `APP=…/Lectern.app` takes another build, `DARK=1` the dark look.

- **Nobody sees it happen.** The copy has no Dock icon, takes no focus and makes no sound. Its window is 30,000 points away from every
  screen, and see-through whenever it is not. The display is kept awake for the take, because macOS draws once a second while it sleeps.
  An app may take pictures of its own windows, so no permission is asked for and nothing else on the Mac can get into the film.
- **It is always Wednesday, November 4, 2026.** `clock.c` sets the clock of that copy, so a take looks the same whenever it is made.
- **What is staged:** the lectures (`fixtures.py`), the clock and the live transcript in the middle of a recording (`stage`), the microphone's
  name, its sound (a synthetic voice), and the draft, which is moved in instead of being transcribed. The recording that plays back is
  silent, and the times of its words are worked out from their length. The app draws all of it itself, as it would for real lectures.
- **It has settings of its own.** `film.sh` films a copy with another bundle ID, so the Lectern on this Mac keeps its settings and lectures.

## Takes

`record.txt` and `study.txt` are scripts of the test driver (`app/testbed/README.md` has its steps). The steps for filming are
in `app/demo.swift`: `film`, `cut`, `part`, `aim`, `move`, `keys`, `glide`, `seek` and `stage`. `aim` only moves the pointer; the step after it does
the thing.

## Edits

`tour.json` is the whole story, `short-record.json` and `short-search.json` are its two halves, and `readme.json` becomes the README's GIF.
In `docs/images` they are `lectern-tour.mp4` (with `lectern-tour-poster.jpg`), `lectern-record.mp4`, `lectern-search.mp4` and `lectern-search.gif`.
A shot is a title (`card`, `under`, `address`, `small`, `seconds`) or a piece of a take:

| Key | Meaning |
|---|---|
| `take`, `from`, `to` | What to show. A moment is a `part` of the take, `part+1.5`, `part-1.5`, seconds, or `end`. |
| `caption` | One line above the window. Shots in a row with the same words share it. |
| `captions` | `[moment, words]`, in order, when one shot needs more than one. |
| `camera` | `[moment, view]`, in order. The view is `all`, or `x y width` in the window's points. The moment `0` is the start of the shot. |
| `speed` | 2 is twice as fast. |
| `fade` | Seconds it takes to come in over the shot before it. 0.15 unless it says otherwise. |

For the whole video: `width`, `height` and `fps` (1920, 1080 and 60), `drift` (how much the camera creeps in a second, 0.006), `flat` (one
colour behind the window, for the GIF) and `loop` (seconds in which the end turns into the first picture again).

`unit` makes words, pointer and margins larger or smaller, for a frame that is not wide. `plain` on a card leaves out the icon.

`options/` has other versions to choose from: `question`, `sound`, `day`, `dark` (from takes filmed with `DARK=1`) and `phone`. `make.sh` does not cut them:
`compose options/day.json <takes> <out.mp4>`. `options/sound.sh` then puts the voice under `sound.mp4`; it says how the voice is made.

`story/` has the five clips that the website plays as it is scrolled, each `-wide` and, for a phone, `-tall` (`docs/images/story-*.mp4`). `bare` shows only
the window, without motion blur, and the page has the words. `record`, `mark` and `draft` come from the light takes, `search` and `hear` from the dark
ones, and `story/sound.sh` adds the voice. They have to be 60 pictures a second: Chrome slows the whole page down to the speed of a 30-picture film.
`crf` is how hard a video is pressed, and `whole` after how many pictures there is a complete one, so that scrolling up can wind it back.

**Sharpness.** The window is filmed with four pixels to a point, twice what a screen has (`FILM_PIXELS`), so a close view is as sharp as the window
itself. That gives about 38 pictures a second and a gigabyte for 15 seconds. `FILM_PIXELS=2` is the old way: 60 pictures, a quarter of the size.

## What makes a shot good

From the demos of other apps, compared picture by picture in December 2026:

- **The best moment comes first**, and the name last, with the address. Nobody waits for a title.
- **One line fills the view.** What the caption names is in a view of 560 points or less where the text allows it. Look at every cut at 390 pixels wide, as on a phone.
- **No waiting.** A shot is a beginning, one change and a second to see it.
- **The caption is true while it is there**, six or seven words at most.
- **The pointer comes, presses and goes.** It never lies on the words that matter.
- **One story.** The sentence that is marked in class is the one that the search finds and plays.
