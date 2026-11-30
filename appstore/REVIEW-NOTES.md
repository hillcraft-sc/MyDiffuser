# App Review information

## Notes for the reviewer (paste into "Notes" in App Store Connect)

```
MyDiffuser is a remote control for a Wi-Fi/Bluetooth scent diffuser (a home appliance, Aromadd brand). In normal use it talks to the user's own MQTT broker at home (for example Home Assistant), which in turn talks to the diffuser, and to the diffuser directly over Bluetooth. There is no account, no sign-in, and no server run by us, so there are no credentials to give you.

HOW TO REVIEW WITHOUT A DIFFUSER
On a fresh install, the first screen (Control tab) shows a "Try the demo" button. Tap it. A pretend diffuser then lets you use every screen: the Diffuser and Fan switches, the Schedule tab (tap a card to edit it, swipe to delete, tap + to add one), the live spray/rest countdown on the Control tab, and "About this diffuser" in Settings. A banner says "Demo: a pretend diffuser", and "Leave the demo" returns to the normal first screen. The demo uses no network, no Bluetooth and saves nothing.

PERMISSIONS
The app asks for Bluetooth (to connect to the diffuser) and Local Network (to reach the user's broker at home). Both are explained in the permission prompts. You can decline both and still use the demo.

PRIVACY
The app collects no data and makes no internet requests of its own: it connects only to the broker address the user types in, and to the diffuser over Bluetooth. The password for the broker is stored in the iOS Keychain. No analytics, no ads, no third-party SDKs. Privacy policy: https://mydiffuser.hillcraft-sc.com/privacy

OPEN SOURCE AND SETUP
The app and the server-side bridge are open source (MIT): https://github.com/hillcraft-sc/MyDiffuser . Real use needs a compatible diffuser and a home server, which is why the demo exists.

Demo video (the full walkthrough on a real diffuser and the demo): <PASTE THE LINK, or attach the file>
```

## Contact information (the fields above the notes)

- First and last name, phone and email: yours (App Store Connect requires them; they are for Apple only and not shown to users).
- **Sign-in required:** leave it unticked.

## Why this should pass, and what is most likely to go wrong

- **Guideline 2.1 (the app must be testable).** This is the one most likely to come up for an app that needs hardware. The demo and the notes above answer it directly. If Apple still says they cannot test it, reply in the Resolution Center with the demo steps and the video, and offer a call.
- **Guideline 4.2 (minimum functionality).** The app is a real, working controller with a schedule editor, live status and two connection routes, not a web page. Keep that visible in the video.
- **Guideline 5.2 (intellectual property).** The name, subtitle and keywords do not use the vendor's names. The description names Aromadd once, to say which diffusers the app works with, and says the app is not affiliated with the maker. The support and privacy pages mention it the same way. If a reviewer asks, the explanation is that the app is an independent controller using the diffuser's published Bluetooth behavior, with no vendor code or assets.
- **Guideline 5.1.1 (privacy).** The privacy policy URL is set, the label is "Data Not Collected", and the permission texts explain their use.
- **Guideline 2.3 (accurate metadata).** The description says up front that a diffuser and a home server are needed, and that the demo exists.
- A first submission is often rejected once. A rejection costs nothing but a day or two, and the message says exactly what to fix.

## iPad

The app currently supports iPhone and iPad, so Apple wants iPad screenshots and tests it on an iPad. On iPad the layout is the phone layout stretched to full width, which leaves the lower half of the screen empty. Limiting the app to iPhone would drop the iPad screenshots and make review simpler.
To do that, set `TARGETED_DEVICE_FAMILY` to `1` in `ios/project.yml` (and raise the build number). Your decision: it is not changed yet.

## Before you submit (checklist)

1. Raise `CURRENT_PROJECT_VERSION` in `ios/project.yml` (it must be higher than the build already on TestFlight), run `./generate.sh`, archive, upload.
2. In App Store Connect, select that build for version 1.0 (builds with the demo are the ones that carry it).
3. Fill in the listing from `LISTING.md`, upload the screenshots, set the App Privacy answers and age rating.
4. Paste the notes above, add the demo video link or attachment, and untick "Sign-in required".
5. Make sure the Support and Privacy pages are live and load in a browser before you submit: Apple opens those URLs.
6. Choose "Manually release" if you want to control the day it goes live.
