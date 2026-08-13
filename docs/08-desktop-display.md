# Desktop mode on an external monitor

Pixel 8 (`shiba`) driving a **ViewSonic TD1656-2K** over USB-C DisplayPort alt
mode, in Android's experimental desktop mode.

**Result: a 2560x1600 desktop, correct geometry, no letterboxing, no camera-hole
padding.** The monitor still receives a 1920x1080 signal — the link cannot carry
more — so this is workspace, not sharpness. Read §4 before trusting it.

---

## 1. The hardware situation

| | |
|---|---|
| Phone panel | 1080x2400, 9:20, modes `1080x2400@60` and `@120` only |
| Monitor | ViewSonic TD1656-2K, native **2560x1600** (16:10), 340 × 220 mm |
| Link | USB-C DP alt mode, DSC **not** available |
| Highest mode the link offers | **2560x1080** |
| Mode actually used | `1920x1080 @ 60` |

The monitor is a **touch** panel, so it needs USB data alongside video. That
typically costs DP lanes, which is the most likely reason the link tops out
where it does — but see §3, the obvious cable explanation was tested and is
wrong.

---

## 2. ⚠️ The monitor advertises 1440p. Android drops it.

Decoding the raw EDID (`/sys/class/drm/card0-DP-1/edid`) shows the sink is not
the problem:

```
base DTD @54:  2560x1600 @ 60.00 Hz   pixclk=267.80 MHz   <- native
ext  DTD @34:  1920x1080 @ 60.00 Hz   pixclk=148.50 MHz
ext  DTD @52:  2560x1440 @ 59.95 Hz   pixclk=241.50 MHz   <- the 1440p you want
ext  DTD @70:  1920x1080 @ 50.00 Hz
ext  DTD @88:  1280x720  @ 60.00 Hz
ext  DTD @106: 1280x720  @ 50.00 Hz
```

But SurfaceFlinger's mode list for that display contains **neither**:

```
{id=0, resolution=2560x1080, vsyncRate=60.00 Hz}   <- highest available
{id=3, resolution=1792x1344, vsyncRate=60.00 Hz}
{id=4, resolution=2048x1152, vsyncRate=60.00 Hz}
{id=5, resolution=1920x1200, vsyncRate=59.88 Hz}   <- highest 16:10
{id=6, resolution=1920x1080, vsyncRate=60.00 Hz}   <- in use
... everything below 1080p
```

Every surviving mode sits at roughly **≤205 MHz** pixel clock. The two dropped
ones are 241.5 and 267.8 MHz. The driver's own counters explain why:

```
/sys/devices/platform/110f0000.drmdp/drm-displayport-stats/
  edid_read_failures        = 0    <- EDID read fine
  link_negotiation_failures = 0    <- link is healthy
  link_unstable_failures    = 0
  max_res_other             = 3    <- it correctly sees a 2560x1600 sink
  fec_dsc_not_supported     = 3    <- no Display Stream Compression
```

Nothing is broken and Android is not artificially capping anything. The driver
read the monitor correctly and filtered out the timings the link cannot carry
**uncompressed**. Without DSC there is no way to fit 241.5 MHz through.

**Decode the EDID yourself** rather than trusting the mode list — it is the only
way to tell "the monitor can't" from "the phone won't":

```bash
adb shell 'cat /sys/class/drm/card0-DP-1/edid' | xxd -p | tr -d '\n' > edid.hex
# then parse the 18-byte DTDs at base offsets 54/72/90/108 and in the CTA block
```

---

## 3. ⚠️ It is not the cable. That was tested.

The obvious hypothesis — a cheap cable negotiating fewer lanes — is wrong here,
and it is worth recording so nobody buys another one.

Swapping to a different USB-C cable produced an **identical** mode list. The
connection genuinely re-enumerated (every `hwcId` changed, 38–59 → 174–195), so
this was a fresh EDID read, not a cached result. Meanwhile
`fec_dsc_not_supported` incremented 1 → 3, proving DSC was re-tested on the new
cable and is still unavailable.

The remaining untested lever is the **monitor's own OSD**: some portable
monitors expose "USB 3.0" vs "USB 2.0 / high bandwidth", trading touch
responsiveness for DP lanes. That is a monitor-side setting, not a phone one.

---

## 4. The final configuration, and the honest caveat

```
Display 0 (mirrored source)
  override size    1600x2560 natural  ->  2560x1600 landscape   (16:10)
  override density 240
  rotation         locked landscape (user_rotation=1, accelerometer_rotation=0)

External display
  logical   1920x1200        (16:10)
  physical  1920x1080        full frame
  activeMode 1920x1080 @ 60

Overlays (these persist across reboot)
  com.android.internal.display.cutout.emulation.noCutout
  com.android.internal.systemui.navbar.threebutton

mirror_built_in_display = 1   (secure)   -> Display Groups: size=1
```

### Why this looks correct: three scalings that cancel

This is **not** a clean pipeline. It is a chain of three scale steps that happen
to multiply out to 1.0:

```
monitor stretches signal onto its panel   1.778 / 1.600 = 1.111   (16:9 -> 16:10)
Android squashes logical into signal      1080  / 1200  = 0.900
                                          net           = 1.000
```

Left uncorrected, the monitor scales the 16:9 signal to fill its 16:10 panel and
everything comes out **11% too tall** — app icons are visibly oval. Setting the
external's *logical* height to 1200 pre-compensates exactly.

**Then display 0 must also be 16:10.** Mirroring preserves aspect, so a 16:9
source into a 16:10 logical frame reintroduces letterbox bars — different cause,
same-looking symptom. Both ends have to be 16:10.

Diagnosing by symptom:

| Symptom | Cause |
|---|---|
| Fills screen, circles too tall | Monitor stretching 16:9 onto 16:10. Set external logical to 1920x1200. |
| Correct circles, bars top/bottom | Source aspect ≠ external logical aspect. Set display 0 to 16:10. |
| Bars and wrong shapes | Both of the above. |

**The caveat:** the real fix is a genuine 1920x1200 signal, which requires the
mode to change at display-connect (§5.1). This achieves the same *visual* result
while the link keeps carrying 1080p. It is stable until something
re-enumerates the display — and this monitor re-enumerated repeatedly on its own
(display IDs 2 → 4 → 5 → 8 across one session).

---

## 5. The traps

### 5.1 The user-preferred mode applies at connect, never live

`cmd display set-user-preferred-display-mode` stores the value and returns
success, but SurfaceFlinger's `activeMode` and `displayManagerPolicy
defaultModeId` do not move. This is true even for a mode SF definitely has.

It cost a lot of time because **everything reports success**:

```
$ cmd display set-user-preferred-display-mode 1920 1200 59.88 <id> true
$ cmd display get-user-preferred-display-mode <id>
User preferred display mode: 1920 1200 59.88     <- stored
$ dumpsys SurfaceFlinger --displays | grep activeMode
activeMode={id=6, resolution=1920x1080, ...}     <- unchanged
```

### 5.2 ⚠️ The external display ID changes on every reconnect

Observed IDs for the *same physical monitor* in one session: **2, 4, 5, 8**.

Since §5.1 means the preference is only consumed at connect, and the preference
is keyed to the numeric display ID, a persisted preference is **orphaned by the
very replug meant to apply it**. Set on ID 4, persisted, replugged — came back
as ID 5 at 1080p, preference silently ignored.

Worse, querying a dead ID does not error:

```
$ cmd display get-user-preferred-display-mode 2    # ID 2 no longer exists
User preferred display mode: null                  # reads as "unset", not "no such display"
```

**Always resolve the current ID first:**

```bash
ID=$(dumpsys display | grep -o 'DisplayViewport{type=EXTERNAL[^}]*}' \
     | grep -o 'displayId=[0-9]*' | cut -d= -f2 | head -1)
```

### 5.3 The global form silently refuses

Omitting the display ID is documented to apply globally, and looks like the
answer to §5.2. It stores nothing:

```
$ cmd display set-user-preferred-display-mode 1920 1200 59.88
$ cmd display get-user-preferred-display-mode
User preferred display mode: null
```

Almost certainly validated against the default display, which has only
`1080x2400` modes. No error, no warning — just `null`.

### 5.4 ⚠️ `wm size` takes NATURAL orientation, not what you see

The single most confusing one. `wm size WxH` sets the size in the display's
**natural** orientation. The phone's natural orientation is portrait, so:

```
wm size 2560x1440   ->  natural 2560x1440, rotated 90deg  ->  logical 1440x2560  (PORTRAIT!)
wm size 1440x2560   ->  natural 1440x2560, rotated 90deg  ->  logical 2560x1440  (landscape)
```

You must pass the **transpose** of the landscape resolution you want. Rotating
afterwards does not fix it — the rotation is already applied; the natural size
was simply wrong.

### 5.5 `dumpsys display` reports a stale cutout; `dumpsys window` is authoritative

After enabling the `noCutout` overlay, these disagree — permanently:

```
dumpsys display          cutout DisplayCutout{insets=Rect(0, 132 - 0, 0)}   <- unchanged
dumpsys window displays  mDisplayCutout=DisplayCutout{insets=Rect(0,0-0,0)  <- cleared
                         cutoutSpec={}
```

`dumpsys display` describes the **physical panel**, which really does still have
a hole in it; it will not clear until the display device is recreated on reboot.
`dumpsys window displays` is what governs app layout. Checking the wrong one
reads as "the overlay didn't work".

Side effect worth expecting: hiding the cutout **shortens the panel**, from
`1080x2400` to `1080x2268` — the 132 px inset is surrendered, not reclaimed.

### 5.6 Size overrides letterbox on the internal display but stretch on the external

Not a documented distinction, and it is load-bearing for §4:

- **Display 0**: a size override whose aspect differs from the panel produces a
  letterboxed sub-rectangle — `physicalFrame=(306,0 - 2226,1080)` inside a
  1080-tall panel. Aspect is **preserved**.
- **External**: a size override fills the whole frame —
  `logical=(0,0-1920,1200)` into `physical=(0,0-1920,1080)`. Aspect is **not**
  preserved; it stretches.

That asymmetry is exactly why pre-compensation works on the external and cannot
work on display 0.

### 5.7 Mirror vs extend decides whether display 0's geometry matters at all

Early experiments changing display 0's resolution had **zero** effect on the
monitor, because the displays were extending — two independent display groups.
Check before assuming a change should propagate:

```
Display Groups: size=2                  -> extending; display 0 is irrelevant to the monitor
Display Groups: size=1                  -> mirroring
mMirrorBuiltInDisplaySetting=true
Display 5:  mHasContent=false           -> renders nothing itself; mirrors display 0
```

### 5.8 Changing display config did not cause the USB drop

For the record, since the timing was suspicious. A `wm size` change coincided
with the monitor disconnecting, but the kernel log shows a physical link loss,
not a software mode change:

```
icl_work_item: ONLINE:0 USB_TYPE:5 CURRENT_MAX:0 VOLTAGE_MAX:0
sink_enabled: N
usb usb2: USB disconnect, device number 1
xhci-hcd-exynos: USB bus 2 deregistered
exynos-dwc3: role switched from host to none
```

Power delivery went offline and the XHCI buses deregistered. `wm size` runs
inside the framework and cannot do that.

---

## 6. Reproducing the setup

Nothing here needs root except reaching the device; all of it is `shell`-level.
`ssh pixelphone` already lands as root (see [06-remote-ssh.md](06-remote-ssh.md)).

```bash
# 1. current external display ID -- never assume (5.2)
ID=$(dumpsys display | grep -o 'DisplayViewport{type=EXTERNAL[^}]*}' \
     | grep -o 'displayId=[0-9]*' | cut -d= -f2 | head -1)

# 2. external logical frame to 16:10, pre-compensating the panel stretch (4)
cmd display set-user-preferred-display-mode 1920 1200 59.8846 "$ID" true

# 3. mirrored source to 16:10 -- NOTE the transpose (5.4)
wm size 1600x2560          # -> 2560x1600 landscape
wm density 240
wm user-rotation -d 0 lock 1

# 4. hide the camera hole (5.5)
cmd overlay enable-exclusive --category \
  com.android.internal.display.cutout.emulation.noCutout

# 5. 3-button navigation
cmd overlay enable-exclusive --category \
  com.android.internal.systemui.navbar.threebutton
```

`enable-exclusive --category` matters: these overlays are mutually exclusive
within a category, and enabling one without clearing the other leaves an
inconsistent state.

### Verify

```bash
dumpsys display | grep -o 'DisplayViewport{type=[A-Z]*[^}]*}'
# INTERNAL logical=(0,0 - 2560,1600)  physical=(402,0 - 2130,1080)
# EXTERNAL logical=(0,0 - 1920,1200)  physical=(0,0 - 1920,1080)

dumpsys window displays | grep -o 'mDisplayCutout=DisplayCutout{insets=Rect([^)]*)'
# both frames -> Rect(0, 0 - 0, 0)
```

### Revert

```bash
wm size reset; wm density reset; wm user-rotation -d 0 free
cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural
cmd overlay disable com.android.internal.display.cutout.emulation.noCutout
cmd display clear-user-preferred-display-mode "$ID"
```

---

## 7. ⚠️ None of the geometry survives a reboot

`wm size`, `wm density` and the rotation lock are **runtime overrides**. After
any restart the phone is back to a portrait 1080x2400 panel and the monitor to a
stretched 16:9 image. On a device whose whole purpose is running unattended,
that matters.

The two **overlays** (cutout, navigation) are package state and do persist.

Making the geometry persistent means adding it to the Magisk module's
`service.sh` alongside Docker and SSH ([05-docker-userland.md](05-docker-userland.md) §7).
It is not done yet, and it is not trivial: the external display must be
connected first, and it enumerates with a **different ID every time** (§5.2), so
the script has to poll for an `EXTERNAL` viewport and resolve the live ID rather
than hardcode one.

---

## 8. What would actually get real 1440p

In descending order of likelihood:

1. **The monitor's OSD USB-C / bandwidth setting**, if it has one — trading USB
   3.0 (touch) for DP lanes. Untested; the only remaining software-ish lever.
2. **A different monitor**, or the same one over a dock that presents a
   full 4-lane DP link.
3. **DSC**, which this pairing reports as unsupported and which is not
   something the phone side can enable.

What will **not** help, all tested and measured here: a different cable (§3),
mirroring, raising the phone's own resolution, or any `wm`/`cmd display`
incantation. The link is the wall; everything reachable from software sits on
the near side of it.
