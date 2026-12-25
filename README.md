<p align="center"><img src="icon/readme-icon.png" width="160" alt="PROLED Eyecandy icon"></p>

# PROLED Eyecandy

A small macOS menu bar app for the built-in PROLED XDR display on MacBook Pro. It has three independent jobs:

- **Full gamut colors:** stretch ordinary sRGB content out to the panel's wider gamut, for looks.
- **1,000-nit mode:** use the panel's HDR headroom to brighten the normal desktop.
- **Color-accurate mode:** turn all of that off and switch to an Apple reference preset, for real color work.

> [!WARNING]
> The app uses private macOS APIs, which can change or break in any update. It has only been tested on one machine: a MacBook Pro (M5 Pro) with a PROLED XDR display, running macOS 27.3.1. Results were checked by reading values back from macOS and the display driver, not with a colorimeter.

## Menu

| Item | What it does |
|---|---|
| Use 1,000-nit mode | Raises SDR white from the preset's 600-nit limit to a 1,000-nit target |
| Standard colors | No color change. This is normal macOS color |
| Full gamut colors (P3) | Maps sRGB red, green and blue onto the P3 primaries |
| Full gamut colors (P3 + Adobe RGB) | The same, but green goes to the Adobe RGB primary. Needs the *Apple XDR Display (P3 + Adobe RGB)* preset |
| Extra vivid colors | The P3 stretch at 160% strength |
| Color-accurate mode | Removes the stretch and the brightness boost, then selects a reference preset |
| Return to vivid settings | Restores the earlier preset, color option and 1,000-nit state |
| Open at login | Starts the app when you log in, using a LaunchAgent in `~/Library/LaunchAgents` |

Quitting removes the color stretch, restores your brightness and, if color-accurate mode is on, returns to your earlier preset.

## Background: how macOS handles color

### Color management

An sRGB red and a P3 red have the same numbers, `(255, 0, 0)`, but are different colors. macOS uses each image's or window's color space, together with the display's ICC profile, to show the color the author intended:

```
content (sRGB, P3, ...) -> converted using color profiles -> display pipeline -> panel
```

So on a wide-gamut screen, sRGB red is deliberately shown *less* saturated than the reddest red the panel can produce. In linear P3 it is about `(0.82, 0.03, 0.02)`. That is correct, but it can look muted if you expect content to use the whole gamut.

### Presets and reference modes

A display preset (System Settings > Displays > Preset) tells macOS how to drive the panel: gamut, white point, transfer curve, brightness limits, and which automatic adjustments are allowed.

The everyday **Apple XDR Display** presets adapt to your surroundings. Reference modes hold the display to a fixed standard so that color looks the same from one session to the next. These are the values macOS reports for the presets this app uses:

| Preset | SDR brightness | Auto brightness | True Tone | Night Shift |
|---|---|---|---|---|
| Apple XDR Display (P3 + Adobe RGB-2000 nits) | Up to 600 nits, adjustable | Allowed | Allowed | Allowed |
| Photography (P3-D65) | 160 nits | Off | Off | Off |
| Photography (Adobe RGB-D65) | 160 nits | Off | Off | Off |
| Internet & Web (sRGB) | 80 nits | Off | Off | Off |

A reference mode does not make content more vivid. It makes it predictable.

True Tone matters more than you might expect. In one warm-light reading, its matrix cut the panel's blue channel to about 74%. With True Tone off, that matrix was neutral.

## What full gamut changes

macOS has a per-display 3x3 color matrix that its Accessibility features can use. The app sets that matrix on the built-in display, after windows have been composited. There is no overlay window for color, so text and pixels stay sharp.

WindowServer reads the matrix in linear sRGB, then converts it to the panel's own color space. Each matrix is therefore `inverse(sRGB) x target primaries`. Each output channel is one row:

```
P3                           P3 + Adobe RGB
 1.2249  -0.2247  -0.0002     1.4179  -0.4179   0
-0.0420   1.0419   0.0001    -0.0486   1.0486   0
-0.0197  -0.0786   1.0983    -0.0227  -0.0450   1.0677
```

- The P3 matrix makes sRGB red land on P3 red, and likewise for green and blue.
- Every row adds up to 1, so white and gray stay neutral.
- The P3 + Adobe RGB version keeps the P3 red and blue primaries and uses Adobe RGB green, so the extra change is mostly in greens, cyans and yellow-greens.

### How closely the modes match

For each mode, the matrix was read back from the display driver and combined with the Mac's factory display profile. That gives the color sRGB red, green, blue and white should become. The results were compared with Apple's own ICC profiles in `/System/Library/ColorSync/Profiles`:

| Mode | Target | Largest error (u'v') |
|---|---|---|
| Standard colors | sRGB Profile | 0.0001 or less |
| Full gamut (P3) | Display P3 | 0.0001 or less |
| Full gamut (P3 + Adobe RGB) | Display P3 red and blue, AdobeRGB1998 green | 0.0001 or less |

This checks the math and the values sent to the panel, not the light it emits. The factory profile on the test Mac puts the panel's own green slightly beyond Adobe RGB, at about `(0.212, 0.737)` compared with `(0.210, 0.710)`, so the Adobe RGB green should be within its range.

**What you give up:**

- Colors are no longer accurate. Everything is more saturated than its author intended.
- Colors already near the edge of P3 have little room left, so they can clip and lose detail.
- Screenshots may not show the effect.

## What 1,000-nit mode changes

The everyday preset limits the brightness slider to 600 nits for normal (SDR) content but allows much brighter HDR highlights. The app sets the slider to maximum and places a transparent, click-through HDR layer over the desktop that multiplies its brightness by `1000 / 600 = 1.67`. Black stays black.

This is a target. macOS can lower it because of heat, power or how much of the screen is bright. Running an OLED at high brightness for long periods uses more power and may speed up panel wear.

## What color-accurate mode changes

1. Turns off 1,000-nit mode and restores the brightness slider.
2. Resets the color matrix to identity, so nothing is stretched.
3. Selects the chosen reference preset. The preset turns off auto brightness, True Tone and Night Shift.

The vivid options are disabled until you choose **Return to vivid settings**. If you pick another preset in System Settings in the meantime, the stretch stays off, and your preset is kept when you leave the mode.

The app never edits ICC profiles or Apple's factory calibration. For print proofing or client work, verify the display with a colorimeter, and always choose **Color-accurate mode** or **Standard colors** before calibrating.

## Install

Requires an Apple silicon Mac with macOS 27 or later. The color and brightness features need a built-in XDR display.

1. Download the zip from [Releases](../../releases/latest) and unzip it.
2. Move **PROLED Eyecandy** to your Applications folder *before* opening it. **Open at login** needs a permanent location.
3. Open it. The app is signed ad hoc and not notarized by Apple, so macOS blocks it the first time. Go to **System Settings > Privacy & Security**, scroll down and choose **Open Anyway**.

If you would rather not run an unnotarized download, build it yourself.

## Build from source

Requires the Xcode command line tools.

```sh
./build.sh
open "$HOME/Applications/PROLED Eyecandy.app"
```

This installs to `~/Applications`. Pass a path to install elsewhere: `./build.sh "/path/PROLED Eyecandy.app"`.

To change the icon, replace `icon/icon-master.png` (1024 x 1024, full-bleed), then run:

```sh
swift icon/make-icns.swift icon/icon-master.png icon/AppIcon.icns
```

## Limitations

- Built-in display only. External monitors are not targeted.
- The color matrix is shared with macOS Accessibility color filters, so don't use both.
- If the app is force-quit, the stretch may stay on. Reopen the app and choose **Standard colors**, or log out.
- Sleep and wake are implemented but not yet tested.
- Turn off **Open at login** before deleting the app, so its LaunchAgent file is removed too.

## Private APIs

| Framework | Used for |
|---|---|
| SkyLight | `SLSSetAccessibilityAdjustments`, the per-display color matrix |
| CoreDisplay | Reading and selecting display presets |
| DisplayServices | Reading and setting the brightness slider |

Because of these, the app isn't suitable for the Mac App Store.

## License

[MIT](LICENSE)
