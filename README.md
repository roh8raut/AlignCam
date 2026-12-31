# AlignCam

An iPhone camera that tells you how to frame the shot. Point it at anything, tap **Scan**, and Gemini picks the best shot. The app draws the target frame on the live view and tells you which way to move the phone and how far to zoom. When the frame lines up and the phone is level, the frame turns green and the phone taps. Press the shutter to save the photo to your Camera Roll, or switch to **VIDEO** and record a clip with the guide still on screen.

- SwiftUI, iOS 17+, iPhone only. Apple frameworks only, no third-party code.
- Gemini is called **only when you tap Scan**. After a scan, Apple Vision tracks the subject on the phone, so the frame follows the scene with no further network calls.

## How it works

1. **Scan** sends one 768 px JPEG to Gemini `generateContent`. Gemini returns the subject box, the ideal frame (3:4 in photo mode, 9:16 in video mode), the shot name, a tip and a composition guide (thirds, golden, diagonal, center or symmetry).
2. `VNTrackObjectRequest` tracks the subject at about 10 fps. The target frame moves and scales with it.
3. `Guidance.compute` turns the target frame into one instruction: zoom out, move or tilt, zoom in, or "take the shot". **Zoom to N×** applies the zoom for you.

## Tools

- **Liner** (no network): tap to draw composition lines on the live view. After a scan, the first tap uses the scan's guide, then it cycles thirds, golden, diagonal, center, symmetry, off.
- **Double-tap a subject** to make it the main subject. A yellow box tracks it, the camera focuses on it, and the next scan builds the frame around it. Double-tap it again to clear.
- **Green frame**: the angle is good. After a scan it means framed and level. With Liner on and no scan it means the phone is level.
- **Exposure chip**: after a scan, tap to apply Gemini's suggested EV. Tap again to reset.
- **Angle**: toggle a pill that shows how far the camera points up or down. It turns green within 3°, so vertical lines stay straight. While it is on, the green frame also needs the phone upright.
- **Person / Auto / Background** slider (right edge, before a scan): tap or drag to tell the next scan what to emphasize.
- **Filter chip**: after a scan, tap to apply Gemini's filter (vivid, warm, cool, film, fade, mono, noir) to the live view and the saved photo. Tap again to undo. Photo mode only. Clearing the scan removes the filter and the exposure change.
- **Tips**: up to 3 camera-operator tips for the scene (angle, light, composition rule). The bulb button hides them.

## Get a Gemini API key

A Gemini app subscription (Plus, Advanced or Pro) does **not** include API access. Create a free key at <https://aistudio.google.com/apikey>. In the app, open **Settings** (gear), paste the key and tap **Load models** to pick any model your key can use. The default is `gemini-helium` (fast, free tier). `gemini-3.5-flash-lite` is the fastest; `gemini-4-neon` and `gemini-4-carbon` give the best advice but are slower. The key is stored in the iOS Keychain on the phone only.

## Build the .ipa with Codemagic (no Xcode needed)

1. Create an empty GitHub repo, then push this folder to its `main` branch:
   ```sh
   git init -b main
   git add .
   git commit -m "AlignCam"
   git remote add origin git@github.com:<you>/AlignCam.git
   git push -u origin main
   ```
2. Sign in at <https://codemagic.io> with GitHub, choose a **personal account** (it includes 250 free Mac mini M2 minutes a month), then **Add application** → GitHub → pick the repo. When it asks for a project type, choose **Other**; Codemagic then reads `codemagic.yaml`.
3. Click **Start new build** → workflow **AlignCam unsigned IPA**. After that, every push to `main` builds automatically. Pushes that only change `.md` files are skipped.
4. When the build is green, download **AlignCam-unsigned.ipa** from the build's **Artifacts** section. One build takes about 3–5 minutes.

Backup: `.github/workflows/build-ipa.yml` runs the same build on GitHub Actions. Start it by hand from **Actions → Build unsigned IPA → Run workflow**, then download the artifact (GitHub wraps it in a zip).

## Install on the iPhone

- **SideStore:** open SideStore → **My Apps** → **+** → pick `AlignCam-unsigned.ipa`. SideStore signs it with your Apple ID. Refresh the app every 7 days.
- **LiveContainer:** open LiveContainer → **+** → pick the `.ipa` → tap AlignCam to run it.

On the first launch, allow Camera. On the first photo, allow "Add Photos Only".

## Self-check

The framing logic has a small check that runs on a Mac:

```sh
swiftc Sources/Models/CoachPlan.swift Scripts/GuidanceCheck/main.swift -o /tmp/gc && /tmp/gc
```

## Files

| Path | Purpose |
| --- | --- |
| `project.yml` | XcodeGen project (the `.xcodeproj` is generated in CI and git-ignored) |
| `codemagic.yaml` | Codemagic unsigned Release build and `.ipa` packaging (runs on push to `main`) |
| `.github/workflows/build-ipa.yml` | Same build on GitHub Actions, manual backup |
| `Sources/App` | App entry and `Info.plist` |
| `Sources/Models/CoachPlan.swift` | Gemini response model and the live guidance math |
| `Sources/Engine/CameraService.swift` | Capture session, zoom, focus, scan snapshot, Vision tracking, photo save |
| `Sources/Engine/GeminiClient.swift` | Gemini REST calls (scan and model list) |
| `Sources/Engine/Coach.swift` | Scan flow |
| `Sources/Engine/MotionService.swift` | Level line from gravity |
| `Sources/Engine/Keychain.swift` | API key storage |
| `Sources/Views` | Camera screen, overlays, settings |
