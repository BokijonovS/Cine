<p align="center"><img src="docs/icon.png" width="128" alt="Cine app icon"></p>

<h1 align="center">Cine</h1>

<p align="center">A pro video camera for iPhone, rebuilt from the iPhone camera system.<br>
Built in 10 days for the Apple Developer Academy challenge: <i>take a working thing, deconstruct it, rebuild it, and learn how it works.</i></p>

<p align="center"><img src="docs/bento.png" alt="Cine bento: components, frameworks, main screen"></p>

## The question

How far can an app push the iPhone camera, and what can a pro app do that the built-in Camera app can't?

My reference was **Blackmagic Camera**. I copied one idea on purpose: **hold the phone upright and record level 16:9 video.** I think the two-hand upright grip is steadier than holding the phone sideways. In Settings, the "Vertical video" switch records full 9:16 instead.

## What I deconstructed

| Component | How Cine does it |
|---|---|
| **Lens** | Uses each physical lens your iPhone has, directly. The automatic lens-switching camera refuses manual control. |
| **ISO** | Set by hand, kept inside the sensor's real range for the current format. |
| **Shutter** | Set as a shutter angle, like a cinema camera. 180° at 24 fps = 1/48 s. |
| **White balance** | Kelvin and tint, turned into the red, green and blue gains the sensor accepts. |
| **Focus** | Distance in metres, converted to dioptres, then to the lens position. |
| **Monitor** | One Metal shader draws the live picture with a LUT, false colour, zebra and focus peaking. |
| **Recorder** | `AVAssetWriter` writes ProRes, HEVC or H.264, in Rec.709, HLG or Apple Log where the iPhone supports them (otherwise it falls back to HEVC). VideoToolbox crops every frame to 16:9. |
| **Audio** | Live level meters, and the sound is recorded into the clip. If you say no to the mic, Cine still records video, without sound. |

Settings › **This iPhone's camera** shows what your phone's hardware allows, read live from each lens.

## Screens

<p>
<img src="docs/main.png" width="24%" alt="Main screen">
<img src="docs/falsecolor.png" width="24%" alt="False colour with its key">
<img src="docs/settings.png" width="24%" alt="Settings">
<img src="docs/recording.png" width="24%" alt="Recording settings">
</p>

## Built with

SwiftUI · AVFoundation · Metal · VideoToolbox · Photos. No third-party libraries.

Accessibility: VoiceOver actions for tap-to-focus and white balance, spoken record start and stop, Large Content Viewer on controls, and Reduce Motion support. Privacy: a privacy manifest, no tracking, and clips stay on your iPhone.

## Run it on your iPhone

You don't need a paid developer account. A free Apple ID works.

1. Clone this repo and open `Cine.xcodeproj` in Xcode 26 or later.
2. Select the **Cine** target › **Signing & Capabilities**. Pick your own team (your Apple ID), and change the bundle identifier to something unique, like `com.yourname.cine`.
3. On the iPhone (iOS 17 or later), turn on **Settings › Privacy & Security › Developer Mode**.
4. Plug in the iPhone and press Run. The first time, trust the developer on the phone in **Settings › General › VPN & Device Management**.

The camera needs a real iPhone. The simulator only shows a test picture.

With a free Apple ID, the app keeps working for 7 days, then you run it from Xcode again.
