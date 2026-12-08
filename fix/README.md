# Snoopy flicker under Projectivy Launcher (Nvidia Shield): investigation, debugging, and fix

**Status:** not confirmed on the Shield yet. Two candidate fixes are ready, plus builds that
tell them apart (§5):

* **All-intra clips** (`reencode.sh`): the leading hypothesis, H4 below. On the Shield only the
  *static* parts of the video vanish, and that is the part VP9 codes as "copy from the
  previous frame".
* **Hardened playback page** (`index.html`): removes the element-swap race (H1).

## 0. Background: there is no app source in this repo

The upstream project (`avadhesh18/Snoozy`) is closed source. Its repo contains only the
README and a website; the app ships as APKs on the Releases page. Everything below comes
from taking the v1.0 `app-release.apk` apart (assets + strings from `classes.dex`). The fix
is delivered as a **patched copy of the upstream APK** (see §4).

## 1. How Snoozy draws Snoopy

* `SnoozyDreamService` (an Android `DreamService`) builds a `FrameLayout` with:
  * `bgImageView`: an `ImageView` showing a PNG from `assets/backgrounds/`
  * a **transparent `WebView`** on top, loading `file:///android_asset/index.html`
* The Kotlin side drives the page with `evaluateJavascript("playCharacterClip(...)")`,
  `playTransitionClip(...)`, `playExitSequence(...)`, and `setShowTime(...)`. The page calls back
  through `Android.onClipSequenceEnded(url)`.
* Every clip is a **VP9 WebM with an alpha channel** (`alpha_mode=1`), 1280×720 @ 24 fps.
  Android's hardware decoders can't do VP9 alpha, so Chromium decodes these **in software**
  and composites them over the background `ImageView`.
* The "loop" clips are tiny, **0.83–1.25 s** long, and each sequence plays them several times.
* `index.html` double-buffers two `<video>` elements (`v1`, `v2`). For **every** clip,
  **including every single loop iteration**, it:
  1. loads the next clip into the hidden element,
  2. on `canplay`, seeks it to 0 and calls `play()`,
  3. when `play()` resolves: makes it visible, **hides the other one in the same frame**,
     then **seeks the now-playing video back to 0 again** (`active.currentTime = 0`),
  4. 150 ms later unloads the old element (`src = ''`, `load()`), in an untracked timer.

So while Snoopy sits in a loop, one `<video>` element replaces another about once a second.

## 2. Hypotheses (H4, at the end of this section, is now the leading one)

### H1: swap race in `index.html` (an app bug; Projectivy only makes it lose more often)
At step 3, "`play()` resolved" does **not** mean that a frame of the new video has reached
the compositor. If the new element hasn't handed a frame over yet, the frame where it
becomes visible while the old one becomes invisible shows **no Snoopy, only the
background**. The extra `currentTime = 0` seek flushes the decoder on a video that just
became visible, which widens that window. Because of the reload-per-loop design, this
coin-flip happens about once a second, so occasional losses look like a *periodic* flicker.
The race is timing-sensitive. It gets worse when the CPU/GPU is busy, which matters on a
Shield where the alpha video is software-decoded. Anything else running in the background
(a launcher's services, accessibility service, wallpaper/idle work) pushes it toward losing.

*Evidence:* the code path is clearly racy (it relies on `play()` resolution, a
seek-after-play, and an unguarded hide timer). *Against:* in desktop Chromium the race
never produced a blank frame (§3), so if H1 is the cause, it is specific to the Android
WebView video/compositor path.

### H2: Projectivy interrupts the dream window
Projectivy has its own **idle mode** that can launch the system screensaver, and on Shield
it typically overrides the Home button through an **accessibility service**. If either one
periodically re-triggers the dream, steals focus, or shows a window over it, **the whole
screen** blinks (background and clock too), not just Snoopy.

### H3: accessibility-driven jank
While any accessibility service is enabled (Projectivy's, for example), the WebView keeps
an accessibility tree in sync with the DOM. Every clip swap and the 10 s clock update
create work on the renderer. That can show up as dropped or held frames. It looks more
like a stutter than a blank, but it's worth ruling out.

**The single most useful observation:** when it flickers, does **only Snoopy** vanish
(background stays)? That points to H1. Does **the whole screen** blink? That points to H2.

### Observation from the Shield (rules out H2)
Only Snoopy flickers. The doghouse and background colour (native `ImageView` under the
WebView) and the **clouds (drawn by the same WebView page)** never flicker. So the WebView
and the dream window are fine; only the `<video>` layer drops out. That fits **H1**,
not H2.

**If the fixed build still flickers:** the fix keeps one remaining seek, the native loop
restart (an internal seek back to 0). If the Shield's WebView drops the video layer
during *any* seek, flicker would line up with loop boundaries (about every 1 s while
Snoopy loops). Plan B is to play each loop iteration on alternating elements with the same
"hide the old one only after the new one presented a frame" guard, so no seek ever happens
on a visible video. Use `find_flicker.py` timings plus the probe's `load` lines to check.

### More observations from the Shield: only *static* parts of the video flicker → H4
* Snoopy, and anything touching him (e.g. the bird's nest on his head), flickers **only
  while not moving**. Moving parts never flicker.
* The doghouse (part of the background PNG, a native view) never flickers, even where
  Snoopy touches it.

### H4: static regions lose their alpha in the decode/reference path (now the leading theory)
All clips were inspected frame by frame (`5366` frames, 39 clips). The encoding is clean:
one keyframe per clip, then ordinary inter frames, with no hidden or alt-ref frames, no
show-existing frames, and alpha data on every frame. Static stretches are tiny
"nothing changed" frames of about 46 bytes, made of **skip blocks that copy from the
reference (previous) frame**. VP9 compresses the alpha stream the same way.

In Chromium (`media/filters/vpx_video_decoder.cc`), VP9 with alpha is decoded in software
by **two libvpx contexts (colour + alpha) sharing one zero-initialised frame-buffer pool**,
and the decoded buffers, which are also libvpx's reference frames, are handed to the
compositor **zero-copy**. So any slip in reference or buffer handling surfaces precisely
where pixels are copied from the previous frame, i.e. in static regions. Reading a
zero-filled buffer gives alpha 0, which is transparent. That matches the symptom exactly:
static parts vanish, moving parts (freshly coded every frame) and the native background
stay. It fits the swap race (H1) poorly: that would blank Snoopy as a whole,
including mid-motion.

**Fix for H4:** re-encode every clip as **all-intra** (every frame a keyframe in both
colour and alpha), so no frame ever copies from another. `reencode.sh` does this with
ffmpeg/libvpx. The result is visually lossless (about 70 dB PSNR vs the originals), the
same length and frame timing, about 2x the size (videos 26 MB → 54 MB, APK about 68 MB),
and needs no app code changes.

## 3. What was tested here (desktop Chromium, not a Shield)

`test/run.js` drives the real `index.html` with the real clips and checks every rendered
frame for "no visible video element has presented a frame". `test/cast.js` + `test/count.py`
capture the actual composited frames (page background painted magenta) and count Snoopy
pixels.

| page | blank frames (DOM check, 30 s) | composited frames without Snoopy | seeks after play | element swaps / 12 s |
|---|---|---|---|---|
| original | 0 | 0 of 589 | 14–20 | 13 |
| fixed | 0 | 0 of 595 | 0 | 8 |

Results were the same with the CPU throttled 4×. Loop counts and sequence lengths match
the original (e.g. 5.84 s vs 6.05 s for the same sequence; the fix is slightly shorter
because it no longer waits for a reload between loop iterations).

**Conclusion:** the desktop renderer tolerates the original race, so this harness can't prove
H1. It shows that the fix removes the racy operations without changing behaviour. The
Shield has to settle it.

## 4. What the fix changes (`index.html` vs `index.original.html`)

Only the playback block changed (`showVideo` through `playNextLoop`); the clock, clouds, and
the JS API that Kotlin calls are untouched.

1. **Never hide the old video before the new one is on screen.** The incoming element is
   made visible *behind* the outgoing one (z-index). The outgoing one is hidden only after
   `requestVideoFrameCallback` reports that the incoming video presented a frame, plus one
   animation frame. A 500 ms fallback means playback can never get stuck. Consecutive
   clips are designed to line up, so a frame of overlap is invisible, while a frame with
   nothing is a flicker.
2. **No seek after play.** Both `currentTime = 0` calls are gone; a freshly loaded video
   already starts at 0.
3. **Loops play natively on one element.** `video.loop = true`, the restarts are counted,
   and `loop` is cleared on the last pass so `ended` fires normally. A sequence with N loops
   now does 3 swaps instead of N + 2.
4. **Stale callbacks are ignored.** A generation counter drops `canplay`/`play()`/swap
   callbacks from a superseded load. The 150 ms unload timer is cancelled if the element
   is reused, and it unloads with `removeAttribute('src')` (which doesn't fire a spurious
   `error`) instead of `src = ''`.

## 5. Confirming on the Shield (needs a computer with `adb`)

### 5a. Build the APKs
```sh
# upstream release (720p). The 1080p variant (app-release-1080.apk) works the same way.
curl -LO https://github.com/avadhesh18/Snoozy/releases/download/v1.0/app-release.apk
./reencode.sh app-release.apk intra/                              # all-intra clips (needs ffmpeg w/ libvpx; ~3 min)
./repack.sh app-release.apk --html original --videos intra/       # A: ONLY the re-encode   -> snoozy-original-intra.apk
./repack.sh app-release.apk                                       # B: ONLY the page fix    -> snoozy-fixed.apk
./repack.sh app-release.apk --videos intra/                       # C: both                 -> snoozy-fixed-intra.apk
./repack.sh app-release.apk --html original --debug               # D: unchanged + probe    -> snoozy-original-debug.apk
```
**Test A first:** if the flicker is gone with *only* the re-encoded clips, H4 is confirmed.
If B alone also fixes it, H1 was involved. Keep C as the daily build.

These need Android SDK build-tools (`zipalign`, `apksigner`) and a JDK (`keytool`); see the
header of `repack.sh`. The APKs are signed with your own local key, so **uninstall the Play/
GitHub copy first** (this resets Snoozy's own settings):
```sh
adb connect <shield-ip>
adb uninstall com.overdevs.snoozy
adb install snoozy-original-intra.apk
adb shell settings put secure screensaver_components com.overdevs.snoozy/.SnoozyDreamService
```

### 5b. Run it with the probe
The debug builds draw a green overlay (bottom-left) with live counters and also log
`[snoozy ...]` lines:

* `blank(any)`: frames where no video element had a frame on screen (H1 in the DOM)
* `seek-after-play`: the original's extra seeks (should be 0 on the fixed build)
* `jank>50ms` / `maxGap`: renderer stalls (H3)
* `lifecycle`: the page was hidden/shown, blurred, or resized (H2: something touched the dream window)
* `decoded-alpha drops`: the probe draws every decoded frame into a canvas and counts opaque
  pixels; a one-frame dip that recovers means **the decoder output itself** lost alpha (H4).
  This readback may be blocked on the device, because the page is `file://` and the clips
  are `asset://`, which makes them cross-origin. The overlay then says
  `alpha readback unavailable`, and builds A/B/C are the test instead. If the readback
  works, stays at 0, and the screen still flickers, the fault is after decoding
  (GPU/compositor).

Start the screensaver the way you normally hit the bug (let Projectivy idle, or
`adb shell am start -n com.android.systemui/.Somnambulator` to start the dream now, if your build has it). In
parallel:
```sh
adb logcat -v time | grep -E '\[snoozy|DreamService|DreamController|DreamManager|ActivityTaskManager: (START|Displayed)|projectivy' | tee snoozy.log
```
and record the screen:
```sh
adb shell screenrecord --bit-rate 20000000 --time-limit 120 /sdcard/snoozy.mp4
adb pull /sdcard/snoozy.mp4 && python3 find_flicker.py snoozy.mp4 --dump flicker_frames
```
`find_flicker.py` lists the time of every single-frame flicker, plus before/during/after PNGs.

### 5c. How to read the results
| You see | Meaning |
|---|---|
| Flicker times match `BLANK frame` log lines / clip `load` lines | **H1.** Install `snoozy-fixed-debug.apk`; `blank` should stay 0 |
| Flicker times match `LIFECYCLE` / `WINDOW` lines, or `DreamService`/`ActivityTaskManager` START lines | **H2.** Projectivy is touching the dream; see 5d |
| `jank` spikes line up with the flicker | **H3.** Try disabling Projectivy's accessibility service (5d) |
| Visible flicker on the TV, but `find_flicker.py` finds nothing in `screenrecord` | Flicker happens after SurfaceFlinger composition (HW overlay/display level). Note it; that's a different bug class |

### 5d. Isolate Projectivy
Change one thing at a time and re-check:
```sh
adb shell settings get secure enabled_accessibility_services   # note the current value!
adb shell dumpsys window windows | grep -E 'Window #|mOwnerUid|isVisible'   # while the dream runs: windows above it?
adb shell dumpsys dreams                                        # which dream is active, and since when
```
1. In Projectivy settings, turn **idle mode** off (or point its idle action at "do nothing").
2. Temporarily disable Projectivy's **accessibility service** (Settings → Device Preferences →
   Accessibility), then re-enable it afterwards.
3. Compare with the stock launcher as home.

## 6. Files
| file | what |
|---|---|
| `index.original.html` | upstream page, byte-for-byte from the v1.0 APK |
| `index.html` | fixed page |
| `debug-probe.html` | on-device diagnostics, injected by `repack.sh --debug` |
| `repack.sh` | rebuild the upstream APK with either page (+ probe), align, and sign |
| `find_flicker.py` | find single-frame flickers in a screen recording |
| `reencode.sh` | re-encode all clips as all-intra VP9-alpha (H4 fix) |
| `test/` | desktop Chromium harness (`unzip app-release.apk 'assets/*'`, copy `assets/*` + the html files into `test/site/`, then `node test/run.js test/site/index.html 30 4`) |
