# Z-Browser

> Z-Browser is a personal fork of [Z-Sync](https://github.com/Kjell6/Z-Sync) by Kjell Behrends. It is not affiliated with, endorsed by, or an official product of Zen Browser, Z-Sync, Proton or Raindrop.io.

Z-Browser is a private iOS browser that stays in sync with [Zen Browser](https://zen-browser.app). It keeps Z-Sync's Firefox Sync core (your Zen spaces, tabs and essentials on the phone) and grows the quick browser into a full browser.

There is no App Store build. CI builds an **unsigned `.ipa`** on every push, and you sign and sideload it yourself. See [Installing](#installing).

<img src=".github/assets/z-browser/overview.webp" alt="Z-Browser at a glance: the Essentials bar, the page menu, the browser-only VPN, the screen recorder with its quality options and area picker, and Raindrop bookmarks" width="880">

## A look around

### Your Zen, on the phone

This part comes from Z-Sync and works the same: Z-Browser syncs your **spaces, tabs and essentials** with Zen Browser over Firefox Sync. Sign in with your Mozilla account and your Zen spaces show up on the phone, each with its tabs, and you can open any of them in the browser.

<img src=".github/assets/spaces.png" alt="Zen spaces synced to the phone" width="512">

*Screenshot from Z-Sync, which shares this part. Z-Sync also has an Android app; Z-Browser is iOS only.*

### Essentials and the tab overview

The tab overview has Safari-size cards you can drag to rearrange, with separate Private and normal sections. Above them sits the **Essentials** bar: the browser's own pinned sites, separate from Zen's. Tap a tile to open its page, use ⟳ to put it back to its saved address, and they all reset when you quit the app. Up to 20 fit, four to a row on iPhone and more on iPad, paging row by row. Turn the iPhone sideways and the Essentials become a column on the left that pages up and down, with the buttons in a column on the right and the cards three across between them.

### Browser-only VPN

WireGuard servers grouped into profiles, for example one per country. The servers in the profile in use are tried in order: if one stops answering, the next takes over, and if none answers the VPN turns off and tells you. Only Z-Browser's pages go through the VPN; the rest of the phone doesn't. Configs stay on the device, in the Keychain.

### The page menu

The ☰ button in the address bar opens everything for the current page:
- **Translate page**, **Dark mode for websites** (with a per-site switch), **Copy Link**, **Reader**, **Request Desktop Site** and **Page Zoom**.
- **Browsing History**, **Downloads** and **Add to Home Screen**.
- **Site Settings** for this site's blocking switches, and the **VPN** profile switch.
- **Open links in apps**: off by default, so pages never open apps. On, tapping a link or a button opens the app that claims it, as in Safari.
- **Record screen**, with its quality options (see below).
- **Ring light** and **Back flash** for the camera, **Forget in history** for the site on screen, and in private tabs **Stay signed in**.
- The row at the bottom: **Find** on the page, **Share**, **Open** in another browser, **Send** to your computer, and **Pin** to Essentials.

### Screen recorder

☰ › **Record screen** records Z-Browser itself, more smoothly than iOS's own recorder: by default 720p at 30 frames a second in HEVC, and you can pick 1080p or the screen's own size, 60 fps, or H.264. Before it starts, you drag a box over the part you want to keep, or choose **Whole screen**. A small red button with a timer stops it, and in a fullscreen tab a swipe in from the left edge brings the record button back. Videos go straight to Photos.

It records the page's sound, including a web call's, which iOS's recorder leaves silent: Z-Browser takes the call's sound from inside the page, so the other person is in the video, in sync. **Include call sound** turns that off. **Include microphone** adds your own voice and is off by default.

### Languages

Z-Browser speaks English, German, Spanish, French, Italian, Brazilian Portuguese, Russian and Simplified Chinese. It follows the iPhone's language, or you pick one in **Settings › Language** (the same choice as iOS's Settings › Z-Browser › Language). The new language shows the next time the app opens.

### Share from any app

This changed from Z-Sync. Z-Sync's share sheet saved a link into a Zen space. In Z-Browser, sharing a link from another app gives you two choices: **Open in Z-Browser**, or **Send to device** to send it to Firefox or Zen on your computer.

<img src=".github/assets/z-browser/share.webp" alt="Share sheet with Open in Z-Browser and Send to device" width="300">

## What it does that most browsers don't

**Privacy and blocking**
- **Browser-only VPN.** Only the browser's traffic goes through your WireGuard servers (Proton VPN configs, added from Files, the clipboard or a QR code). The rest of the phone stays on your normal connection. Servers are grouped in profiles, each with automatic fallbacks, and you switch profiles from the page menu. If no server answers, the VPN turns off and tells you, instead of letting traffic out unprotected. While it's on, pages can't use WebRTC, the feature behind video calls in web pages: its connections go straight out, around the VPN, and could show a page your real IP. Calls in pages don't connect while the VPN is on; turn off **Block WebRTC** in the VPN settings to allow them. Pages' clocks also switch to the server's time zone: a page that sees an address in Vienna and a clock set to Rome can tell the address isn't where you are. Z-Browser asks Proton's location service, through the tunnel, where the server is, and Apple's maps for that place's time zone. Calendars and booking sites then show times in that zone too; turn off **Use the server's time zone** to keep the phone's.
- **uBlock Origin-grade ad blocking on WebKit.** It uses uBlock Origin's own lists, EasyList, EasyPrivacy, Peter Lowe's and HaGeZi's lists, all converted to WebKit content rules. Hiding rules and uBO's scriptlets run through [Brave's adblock-rust](https://github.com/brave/adblock-rust). The lists update daily in the background.
- **Popup and redirect blocking.** It blocks windows and redirects that a page opens without a tap, ad popups matched by the lists, and app links that would open another app without asking. Those ask first, in a small notice that's easy to ignore. If you'd rather have links and store buttons open their apps, turn on ☰ › **Open links in apps**: only your own taps open an app, and ads the lists catch stay blocked.
- **Per-site switches** for ads, trackers and cookie banners, and a count of what was blocked on the page.
- **Fingerprint protection.** A fingerprint is what a page can read about your phone without asking, combined into something that recognises you on other sites, even without cookies. Z-Browser's approach is to look like every other iPhone, not to look unusual:
  - **Already done by iOS:** canvas drawings, WebGL images, audio tests and the CPU core count come back slightly different on each site, in normal and private tabs alike. These are the readings that could tell one iPhone from another, and WebKit scrambles them for every app's browser, Z-Browser included. Test sites such as Cover Your Tracks show them as "randomized".
  - **Changed by Z-Browser:** pages can't read the graphics chip's name, which iOS leaves readable. It's the same on every iPhone, so hiding it costs nothing.
  - **Extra fingerprint noise, off by default** (**Settings › Privacy & blocking**): Z-Browser's own tiny changes to canvas, WebGL and audio, on top of Apple's, different for each site and launch. It's off because Apple's protection already does the job, and adding a second layer has costs: a careful page can sometimes tell the functions were changed, which makes you stand out from Safari users, and pages that read pixels, like photo editors or "are you human" checks, have two layers of changes that might trip them. Turn it on as a backup in case a site gets around Apple's protection or a future iOS changes it.
  - **Left as in Safari:** screen size, language, CPU cores, fonts, the features the browser supports, and the time zone while the VPN is off. They're the same for everyone with the same iPhone and iOS version, so they say little about you. Faking them would make Z-Browser the odd one out and easier to pick out of the crowd, and could break sites that adjust to your screen or language.
  - **Privacy signals, off by default** (**Settings › Privacy & blocking**): Do Not Track and Global Privacy Control (asking sites not to track you or sell your data; GPC is a legal opt-out in some places, such as California), and a common core count (4) instead of your iPhone's own. Pages see them in their scripts; iOS doesn't let a browser add them to every request. They're off because Safari sends neither signal: the few browsers that do are easier to pick out, and blending in protects you more than asking politely. Privacy test sites count them as wins, so your score there is a little worse with them off than what you're actually exposing.
  - **Not changeable from a browser:** every site sees an IP address (the VPN's, when it's on), and cookies stay on because signing in needs them. Private tabs keep cookies apart and forget them.
- **Private tabs** with their own section, separate website data for each tab, and an optional lock (Face ID or the Z-Browser code). **Stay signed in** (☰ in a private tab) keeps one site's sign-in for later private tabs, and only that. It stays on the phone, never in a backup, and **Settings › Browsing data › Forget private sign-ins** removes all of them.
- **Its own passkeys and passwords.** Sideloaded browsers can't use the passkeys and password suggestions in Apple Passwords, because iOS keeps them for apps Apple has granted a special entitlement. So Z-Browser keeps its own.
  - **Passkeys that work on Google and every major site.** You choose where the key lives: in the iPhone's Secure Enclave (it never leaves the chip) or in the Keychain (it can go into a password-protected backup). Both stay on the phone, never in iCloud, and ask for Face ID or the passcode on every use. A site only ever gets its own passkeys, so look-alike sites get nothing.
  - **Sign-ins in three modes.** **Off**; **Hybrid**, which keeps only your usernames, fills them, and copies the site's name so you can find the password in Apple Passwords; and **Full**, which keeps the password too and fills it after Face ID. Z-Browser asks with a small notice, never a popup.
  - **New logins can go to Apple Passwords.** **Keep for export** keeps new logins in a **To move** list. On iOS 26 or later they move to Apple Passwords or another password app with Apple's Credential Exchange, never as a file.
  - **Contact info:** name, email, phone and address, filled from the keyboard bar, with an optional Face ID lock.
  - See [Passkeys and passwords](#passkeys-and-passwords) for how it works and why.
- **Z-Browser code.** A 6-digit code of Z-Browser's own (**Settings › Z-Browser code**), asked instead of the iPhone passcode wherever Z-Browser checks it's you: private tabs, saved passwords, passkeys, contact info and backups. Face ID can go first, with the code as the fallback. After 5 wrong tries it waits longer each time; **Forgot code?** erases saved passwords, passkeys and contact info, closes private tabs and turns the code off.

**Your Zen, on the phone**
- **Firefox Sync** for Zen spaces, tabs and essentials, inherited from Z-Sync.
- **Send to Device.** Send a page to Firefox or Zen on your computer, and receive tabs sent from them.
- **Share from any app:** open a link in Z-Browser, or send it to your computer.

**Browsing**
- **Essentials:** the browser's own pinned sites, in a bar at the top of the tab overview. A tile opens its page, ⟳ puts it back to its saved address, and they reset when the app quits. Up to 20, paging row by row.
- **Safari-style tab overview** that you can rearrange by dragging, with live animations that follow the display's refresh rate.
- **Add to Home Screen** as a fullscreen web app, without Apple's browser entitlement, through a Web Clip profile.
- **Landscape on iPhone.** The browser and the tab overview turn with the phone; the spaces sidebar stays upright. Sideways, a page runs edge to edge, behind the Dynamic Island. Turn off **Settings › Browser › Appearance › Page behind the Dynamic Island** to keep it clear of the island, with the strips beside it in the page's own colour, as in Safari.
- **Fullscreen mode**, and on iPad desktop sites by default, keyboard shortcuts and pointer hover.
- **iPhone Duo compatible.** Layouts follow the window, and on iOS 27.1 the tab grid lays its columns out around the fold. This is built from Apple's iOS 27.1 layout APIs but hasn't been tried on a real iPhone Duo: there was no device to test it on, so how it behaves around the fold is untested. The rest of the app runs the same on any iPhone.
- **Translate pages** with Apple's on-device translation, **dark mode for websites** with Dark Reader, a reader view, page zoom and history.
- **Screen recorder that hears web calls.** It records just the browser, or a box you drag over part of the screen, at the quality you pick, straight to Photos. Unlike iOS's own recorder, it keeps the other person's voice in a web call. See [Screen recorder](#screen-recorder).
- **Eight languages**, chosen in **Settings › Language** or following the iPhone. See [Languages](#languages).
- **Videos keep playing in the background.** Videos and live streams keep going with the app closed or the phone locked, and you can pause them from the lock screen. Sites that pause themselves when you leave are told the page is still on screen, while it plays.
- **Pages stay open when you switch apps.** iOS normally freezes a browser as soon as you leave it, and may end the page to free memory, so you come back to a reload. Z-Browser stays awake for a while instead, so the page is exactly as you left it. You choose how long in **Settings › Browser › Keep pages open**: Off, 5 to 30 minutes, or an hour (20 minutes by default). It uses a little battery meanwhile.
- **Ring light.** I got this idea from a camera app I use (I think Snapchat does something similar) and wanted to improve the experience of in-browser camera use, since it usually sucks. ☰ › **Ring light** lights your face on the front camera with a white ring around the screen, at full brightness. You can set its thickness and opacity, and pop the slider out onto the page.
- **Back flash.** For the same reason I added a back flash toggle, since you often can't turn the flash on. In web video calls, the back camera's flash is greyed out in Control Center. ☰ › **Back flash** turns it on, and can pop out as a small floating button over the page (white when on, dark when off).
- **Requested feature: userscripts.** Tampermonkey-style scripts that change how sites look and work. Tap **Install** on a script's page at [Greasy Fork](https://greasyfork.org) and confirm in the small notice, or add one from a link or a file in **Settings › Browser › Userscripts**. Scripts get the usual `GM_*` functions (saved values, `GM_xmlhttpRequest`, `GM_addStyle` and more); scripts that use them run apart from the page and from each other. They update from where they came from. Their saved values go in the locked part of a backup.
- **Requested feature: browser extensions** (iOS 18.4 and later). Chrome and Firefox extensions run in Z-Browser through WebKit's own extension support. In **Settings › Browser › Extensions**, paste a Chrome Web Store or Firefox Add-ons page (or a direct link to the file), or add a `.zip`, `.xpi` or `.crx` file or an unpacked folder from Files. Before anything is installed, a review shows the extension's name, version, where it came from, the permissions it asks for and the sites it wants to reach; they're granted only when you tap **Install**. Each extension has its own switch, its permissions and sites, its options page and **Remove**. Extensions with a button show it in the ☰ menu, where a tap opens its popup. As it installs an extension, Z-Browser adds a small compatibility layer: features WebKit doesn't have (an offscreen page, a side panel, update events) get harmless stand-ins, and listeners that would block or change requests only watch them, so more Chrome and Firefox extensions start instead of stopping at the first missing piece. Each extension's page lists the errors it ran into, to read or copy. Extensions installed before this get the layer when installed again. They run in normal tabs, and in private tabs only for those you allow there. When an extension asks for more while it runs, the small notice asks you. Extension pages use the same website data as normal tabs, so the Browser VPN covers their requests too. Backups carry the installed extensions and their switches; from a backup without a password they come back turned off. Extensions bought for Safari on the App Store can't be used: iOS keeps them inside Safari and their own apps. Many of them also publish a Chrome or Firefox version, which works here. Picking a file needs FlareStore's "Fix Files import (App ID)" (see [step 6](#step-6-sign-z-browser-with-the-required-settings)); a store link works without it.
- **Requested feature: Forget in history.** ☰ › **Forget in history** removes a site's pages from your history once its tabs close, subdomains included.
- **Raindrop.io:** one-tap bookmark into a chosen collection, and your Raindrop bookmarks inside the browser. See [Linking Raindrop.io](#linking-raindropio).
- **Requested feature: a smarter downloader.** Every download shows its percentage, MB of MB, speed in Mbps and time left, in the panel and in the small capsule. Files from https sites download over several connections at once, pause and resume (also after a relaunch), wait their turn in a queue, and retry by themselves after a dropped connection. ☰ › **Videos and links** lists the page's videos (HLS streams in your choice of quality, saved as one MP4) and its file links, to download several at once; live streams record until you tap Stop. On iOS 26 and later, downloads keep going after you leave the app, with their progress on the Lock Screen and in the Dynamic Island (allow **Live Activities** when you sign the app, see [step 6](#step-6-sign-z-browser-with-the-required-settings)); on earlier versions they pause a short while after you leave and resume when you come back. The **+** in Downloads adds links you paste. How many at once, connections per file and the rest are in **Settings › Downloads**, with the default save folder you choose in Files. Videos protected with DRM can't be downloaded.
- **Backups:** export, import, and automatic daily, weekly or monthly backups to a folder. With a password, a backup also includes sign-ins, VPN configs, cookies, history and private tabs, encrypted with AES-GCM.

## Installing

Z-Browser isn't on the App Store. Releases are unsigned `.ipa` files, so you sign and install them yourself with a sideloading tool (see [Sideloading](#sideloading)).

1. Download `Z-Browser-<version>-unsigned.ipa` from the latest [release](../../releases/latest). Newer, untested builds are in [Actions](../../actions) under **iOS unsigned IPA**.
2. Sign and install it with a sideloading tool. [Sideloading](#sideloading) walks through every step with FlareStore, from getting a certificate to updating.

To get updates in your sideloading app instead, add this address as a source (repo) in FlareStore or any app that reads AltStore-style sources (see [Or add the Z-Browser source](#or-add-the-z-browser-source)):

```
https://github.com/Leo9481/Iris-Browser/releases/latest/download/source.json
```

The app needs iOS 17 or later. CI builds with Xcode 27.1.

## Sideloading

This is a complete walkthrough for installing Z-Browser with **FlareStore**, starting from nothing. It takes about 15 minutes the first time. Updates later take a minute.

### What sideloading is

iOS only runs apps that are signed with an Apple certificate. App Store apps are signed by Apple. Apps from anywhere else, like Z-Browser, have to be signed by you with a **certificate** that Apple issued for your device. That's sideloading. It doesn't need a jailbreak and doesn't change anything on your device.

A certificate has two files, plus usually a password:
- **`.p12`**: the signing identity. It tells iOS who signed the app.
- **`.mobileprovision`**: the provisioning profile. It lists which devices (by **UDID**) may run apps signed with that certificate, and which capabilities those apps may use.

### What FlareStore is

[FlareStore](https://flarestore.app) is a sideloading service with three parts:
- **A certificate store** ([flarestore.vip](https://flarestore.vip)), where you buy a certificate registered to your device.
- **A web signer** ([flarestore.app/signer](https://flarestore.app/signer/)), which signs an `.ipa` in the browser.
- **The FlareStore app**, an on-device app store and signer. Once it's installed, you import, sign and install apps directly on your iPhone or iPad, with no computer.

Other signers (SideStore, AltStore, Sideloadly, ESign and similar) also work, with the same settings under similar names (see [step 6](#step-6-sign-z-browser-with-the-required-settings)).

### Step 1: Get your device's UDID

The UDID (Unique Device Identifier) is the ID Apple uses to register your device to a certificate. You need it before buying, and you only do this once per device.

1. On the iPhone or iPad you'll install Z-Browser on, open **Safari** and go to [flarestore.app/udid](https://flarestore.app/udid/) (the FlareStore **UDID Grabber**).
2. Tap **iPhone • iPad • iPod**.
3. Tap **Tap to Install Profile**, and allow the download when Safari asks.
4. Open **Settings → General → VPN & Device Management**.
5. Tap the **FlareStore UDID Grabber** profile, then tap **Install** in the top right and **Install** again to confirm. Enter your passcode if asked.
6. Safari opens again and shows your UDID. Copy it and keep it somewhere safe.

The profile is only used to read the UDID. It doesn't change any settings.

### Step 2: Buy a certificate

1. Go to [flarestore.vip](https://flarestore.vip).
2. Choose a plan. Each plan is a one-time payment that covers **one device for one year**, with no subscription. At the time of writing (November 2026) the plans are:

   | Plan | Certificate | Choose it if |
   | --- | --- | --- |
   | Basic | PPQ Distribution | You want the cheapest option. It's enough for Z-Browser. |
   | Standard | PPQ JIT / Development | You also want emulators, which need JIT. |
   | Pro | PPQLess Distribution | You want the most private and most stable option. |
   | Premium | PPQLess + PPQ JIT | You want both. |

   Z-Browser doesn't need JIT, so **Basic** or **Pro** is enough. *PPQLess* means the certificate doesn't report to Apple which apps you install and open, which FlareStore says also makes it less likely to be revoked.
3. Pay at checkout. You'll get a receipt email from Stripe, and the page sends you to the **redemption page**.
4. Paste the **UDID from step 1** and confirm. **Double-check it: registering a UDID can't be undone, and a certificate can't be moved to another device later.** If you're buying for someone else, use the UDID of *their* device.
5. Download your certificate files: the **`.p12`**, the **`.mobileprovision`** and the **p12 password**. Save them in the Files app (for example in **On My iPhone**), and keep a copy somewhere safe.

If you closed the page before redeeming, go back to [flarestore.vip](https://flarestore.vip) and use **Claim With Receipt** with the receipt number from the email. To download your files again later, use **Check Existing Order** with your UDID.

You can check a certificate's status and expiry date at any time with FlareStore's certificate checker.

### Step 3: Install the FlareStore app

The FlareStore app has to be signed with your certificate too.

1. On your iPhone or iPad, open [flarestore.app/app](https://flarestore.app/app/) in Safari.
2. Choose **iPhone & iPad (iOS / iPadOS)**.
3. Upload your **`.p12`** and **`.mobileprovision`**, enter the **p12 password**, and sign.
4. When Safari asks something like *"localhost.flarestore.vip would like to install FlareStore"*, tap **Install**. Go to the Home Screen and wait for FlareStore to finish installing.
5. Open FlareStore.
   - If iOS says **Untrusted Developer**, go to **Settings → General → VPN & Device Management**, tap the certificate's profile and trust it.
   - If iOS says **Developer Mode is required** (this happens with JIT / Development certificates), turn it on in **Settings → Privacy & Security → Developer Mode**. The device restarts; confirm **Turn On** afterwards.

If the install prompt never appears or you get a domain lookup error, an ad blocker, VPN or DNS filter is probably blocking `*.flarestore.vip` or `localhost.flarestore.vip`. Allow those domains, or switch the system-wide blocker off while installing. Z-Browser's own VPN and blocker only affect pages inside Z-Browser, so they never get in the way.

### Step 4: Add your certificate to FlareStore

If you installed FlareStore with the web signer in step 3, it usually imports the certificate by itself. Check under **Settings → Certificates** in FlareStore. If it's missing:

1. In FlareStore, go to **Settings → Certificates → Add Certificate**.
2. Pick your **`.p12`** and **`.mobileprovision`** from Files.
3. Enter the **p12 password**.

### Step 5: Download Z-Browser and import it

1. On your iPhone or iPad, open the [latest release](../../releases/latest) and download **`Z-Browser-<version>-unsigned.ipa`**. Safari saves it to **Downloads** in Files.
2. In FlareStore, go to the home page, tap **+ Import**, and choose the `.ipa`. You can also open the `.ipa` in Files and share it to FlareStore.
3. Z-Browser appears in FlareStore's **Library** tab.

### Step 6: Sign Z-Browser with the required settings

1. In **Library**, tap Z-Browser.
2. Tap **Edit** before signing, so you can change the signing settings.
3. In the **Capabilities** section, tick **Document Browser**.
4. Also in **Capabilities**, allow **Live Activities** (iOS 26 and later).
5. In the **Signing options** section, turn on **Fix Files import (App ID)**.
6. Leave the Bundle ID, name and the rest as they are. Keeping the same Bundle ID is what lets future updates install over the old version and keep your data.
7. Make sure your certificate is selected, then tap **Sign**.

**Why these two settings matter.** Z-Browser opens files and folders you pick in the Files app: a custom download folder, VPN configs added from Files, and backups you import. iOS only hands a picked file or folder back to an app that is signed for it.
- **Document Browser** gives Z-Browser the capability to browse and open documents from Files.
- **Fix Files import (App ID)** corrects the app ID Z-Browser is signed with, which iOS checks before it hands the picked file or folder back. Without it, the file picker opens, but tapping **Open** does nothing.

Without them, Z-Browser still works, but those features don't. Saving downloads to Z-Browser's own folder works either way.

**Why Live Activities.** On iOS 26 and later, downloads keep going after you leave Z-Browser, and iOS shows their progress as a Live Activity on the Lock Screen and in the Dynamic Island, where you can also stop them. Allow Live Activities when you sign so iOS can show it. Without it, downloads still work; they pause a short while after you leave the app and resume when you come back.

**Background downloads and Fix Files import.** iOS only runs downloads in the background for an app signed with its own App ID. **Fix Files import (App ID)** changes that ID, so with it on, iOS refuses background downloads: downloads pause a short while after you leave the app and resume when you come back, and the bottom of the Downloads list says why. You choose which matters more to you:
- **Fix Files import on** (recommended): picking files and folders in the Files app works; downloads stop in the background.
- **Fix Files import off**: downloads keep going in the background with their Live Activity; picking files and folders from the Files app doesn't work (saving to Z-Browser's own folder still does).

### Step 7: Install

1. When signing finishes, tap **Install**.
2. Accept the prompt (*"Open this page in iTunes"* or *"localhost.flarestore.vip would like to install..."*).
3. Go to the Home Screen. Z-Browser appears there once it finishes installing.
4. Open Z-Browser. If iOS asks you to trust the developer, do the same as in step 3.

### Updating to a new version

1. **Back up first.** In Z-Browser, open **Settings → Backup** and export a backup. Set a password if you want sign-ins, VPN configs, cookies and private tabs included.
2. Download the new `.ipa` from [Releases](../../releases), then import it into FlareStore and sign it exactly as in steps 5 and 6, with **Document Browser**, **Live Activities** and **Fix Files import (App ID)** on again.
3. Install it. With the same certificate and Bundle ID, it replaces the old version and keeps all your data.

Don't delete Z-Browser before updating: deleting the app deletes its data.

#### Or add the Z-Browser source

Instead of downloading each `.ipa` by hand, add this address as a source (repo) in FlareStore, or in any sideloading app that reads AltStore-style sources:

```
https://github.com/Leo9481/Iris-Browser/releases/latest/download/source.json
```

Z-Browser then shows up in the app's list of sources, and each new release appears there as an update. Sign it with the same two settings as in step 6, and back up first as above.

### Troubleshooting

- **Downloads stop soon after leaving the app (iOS 26 and later):** re-sign with **Live Activities** allowed (step 6), then install again. Your data stays.
- **The Files picker opens but "Open" does nothing:** re-sign with **Document Browser** and **Fix Files import (App ID)** on (step 6), then install again. Your data stays.
- **Z-Browser or FlareStore suddenly won't open:** the certificate may have expired (after one year) or been revoked by Apple. Check it with FlareStore's certificate checker. With a new certificate, re-sign and reinstall; your data stays as long as you don't delete the app.
- **The install prompt doesn't appear:** allow `*.flarestore.vip` and `localhost.flarestore.vip` in any system-wide ad blocker, VPN or DNS filter (step 3).
- **"Unable to install" right after signing:** check that the certificate is registered to *this* device's UDID. A certificate bought for another device won't install here.
- **New device:** certificates can't be moved. A new iPhone or iPad needs its own certificate. iOS updates, restores and resets keep the same UDID, so they don't.

### Limits of sideloading

- **Default browser:** sideloaded apps can't get Apple's browser entitlement, so Z-Browser can't be set as the default browser. Add to Home Screen works anyway, from the ☰ menu.
- **Passkeys and password suggestions:** the same entitlement decides whether iOS hands a browser the passkeys and logins in Apple Passwords or another password app. Z-Browser works around it with its own; see [Passkeys and passwords](#passkeys-and-passwords).
- **Certificate expiry:** your apps keep working for the certificate's whole year. After that, buy a new one and re-sign.

## Passkeys and passwords

### Why Z-Browser keeps its own

iOS gives a browser two things only if Apple has granted it the **web-browser entitlement** (`com.apple.developer.web-browser`):

- **Passkeys on any site.** Without it, iOS refuses every passkey request a page makes, so passkey sign-ins fail or the option never shows.
- **Password suggestions for the site on screen.** Without it, the keyboard only offers the **Passwords** key, which opens Apple Passwords (or Proton Pass, 1Password and the like) to pick a login by hand.

Apple grants the entitlement by hand, to one app on one paid developer account, and it has to be inside the signing profile. A sideloading certificate belongs to the seller's account, so it can't carry it, and no seller offers it. An app that claims it without a matching profile doesn't even start. Password apps such as Proton Pass reach a browser through the same iOS AutoFill, so they hit the same wall, and none of them offers an API another app could use instead.

### What Z-Browser does instead

- **Its own passkeys.** Z-Browser answers a site's passkey request itself, the way the browser extensions of password managers do on computers. Sites see an ordinary passkey (ES256, attestation "none"), which every major site accepts. Your passkeys in Apple Passwords or Proton Pass can't be used here, because iOS won't give them to any app without the entitlement. Sign in once another way, then add a Z-Browser passkey in the account's security settings; your other passkeys keep working everywhere else.
- **No borrowing from another device.** Safari, Chrome and Android can use a passkey that lives on another device: they show a QR code, and you approve on the phone that holds it. Z-Browser can't, because iOS doesn't let apps send the Bluetooth signal that this needs. It only ever uses the passkeys it saved itself. That matters once, for the first Z-Browser passkey on an account that already has passkeys elsewhere:
  - Some sites, Google among them, want one of the account's existing passkeys before they add a new one, and may offer no other way. Z-Browser then says it has no passkey for the site, and the site asks again.
  - On Google, turn off **Skip password when possible** (Security & sign-in) from a device that can sign in, or turn on 2-Step Verification. Then the password is enough to add the Z-Browser passkey, and you can switch the setting back afterwards. Nothing needs to be removed.
  - From then on Z-Browser answers with its own passkey, and every device keeps its own.
- **Where the key lives is your choice** (Settings > Autofill):
  - **Secure Enclave:** the key is made inside the iPhone's security chip and can never leave it, not to Z-Browser, a backup or another phone. The chip asks for Face ID or the passcode on every use. A new phone needs new passkeys.
  - **Keychain:** the key is encrypted by iOS on the phone and read only after Face ID or the passcode. It can go into a password-protected backup made by hand.
- **Both kinds** stay on the phone only (never in iCloud) and are erased if the phone's passcode is removed. A site only ever gets its own passkeys: which site is asking comes from the address Z-Browser loaded, not from the page, so look-alike sites get nothing. Only secure (https) pages qualify, and only the page itself, not frames embedded from other sites. The code makes no network requests; the only thing that leaves the phone is the signed answer to the site that asked.
- **Sign-ins, three ways** (Settings > Autofill > Sign-ins). Off by default. Z-Browser asks with a small notice, never a popup, and the **Passwords** key keeps working in every mode, so a password app stays usable too.
  - **Off:** Z-Browser never asks to save anything.
  - **Hybrid:** Z-Browser keeps only usernames; the passwords stay in Apple Passwords. After you sign in with a new username, it offers to save it. Next time, the keyboard bar fills the username and copies the site's name (for example "google"), so you can paste it into the search in the Passwords sheet and pick the password. The copy stays on this phone and is cleared after two minutes; both it and an optional Face ID check before filling have their own switch.
  - **Full:** Z-Browser keeps the password too, in the phone's Keychain, and fills it from the keyboard bar after Face ID or the passcode.
  - Hybrid and Full each have their own list, so switching modes loses nothing. **Copy to saved passwords** turns Hybrid's usernames into Full logins that ask for their password at the next sign-in.
- **New logins for Apple Passwords.** Z-Browser can't tell which logins Apple Passwords already has, so the Hybrid notice has a second button, **Keep for export**. It saves the username and keeps the whole login in a **To move** list (behind Face ID, never filled). On iOS 26 or later, **Move to another app** hands the list to Apple Passwords or another password app with Apple's Credential Exchange: iOS shows the apps that can take them, and the logins go straight there, never as a file. That needs an AutoFill extension, which Z-Browser includes for this only; it doesn't offer Z-Browser's logins to other apps.
- **Contact info:** name, email, phone and an address that follows your country's format, filled from the keyboard bar. An optional lock asks for Face ID or the passcode to open it and before every fill.
- **Backups:** Keychain passkeys, saved passwords and the To move list go only into backups you export by hand, with a backup password, after Face ID, each kind by its own switch. Automatic backups run unattended, so they never include them. Saved usernames and contact info are no secret to the phone, so every password-protected backup carries them.

If Apple ever grants Z-Browser the entitlement on a developer account, the iOS passkeys and password suggestions would work alongside these.

## Linking Raindrop.io

Z-Browser can save pages to your [Raindrop.io](https://raindrop.io) account and show your Raindrop bookmarks inside the browser. It connects with a **test token**: a personal key that Raindrop lets you create for your own account. You need a free Raindrop account. There's no sign-in page and no redirect URL to set up.

### Step 1: Create a test token on raindrop.io

Do this once, in any browser: on your computer, or in Z-Browser itself.

1. Sign in at [app.raindrop.io](https://app.raindrop.io).
2. Open **Settings → Integrations** ([direct link](https://app.raindrop.io/settings/integrations)).
3. Scroll to **For Developers** and tap **Create new app**.
4. Give it any name, for example `Z-Browser`. Accept Raindrop's API terms if asked, then create it. You can leave the description, site and **Redirect URI** empty; Z-Browser doesn't use them.
5. Open the app you just created and tap **Create test token**.
6. Copy the token.

Treat the token like a password: anyone who has it can read and change your bookmarks. Don't post it anywhere or put it in a screenshot.

### Step 2: Connect it in Z-Browser

1. Open the tab overview (the tabs button at the bottom right) and tap **⚙ Settings**.
2. Tap **Raindrop**.
3. Paste the token into **Test token** and tap **Connect**.
4. When it shows **Connected** with your account name, pick where saved pages go under **Save to**: **Unsorted** or any of your collections.

The token stays on the device, in the Keychain. It's only included in backups that have a password, and then it's encrypted.

### Using it

- **Save a page:** tap **☁** in the address bar. The cloud turns solid once the page is saved, into the collection chosen under **Save to**. Tap it again to remove the page from Raindrop.
- **Save into a different collection:** press and hold **☁**, then pick **Unsorted** or a collection.
- **Browse your bookmarks:** in the tab overview, tap the **☁** button at the bottom left. Your collections open as folders; tap a bookmark to open it.
- **Private tabs:** ☁ is greyed out there, so nothing from a private tab ends up in Raindrop.

### More devices

The same token works on every device: paste it into Z-Browser on your iPad too. If you restore a password-protected backup on a new device, Raindrop is already connected.

### Disconnecting

In **Settings → Raindrop**, tap **Remove token**. That only removes it from this device. To revoke it for good, delete the app (or its token) on raindrop.io under **Settings → Integrations**.

## Repo

| Path | What |
| --- | --- |
| `ios/` | The SwiftUI app (`ios/project.yml` → XcodeGen). |
| `rust/zb-adblock/` | A small C interface to Brave's adblock-rust, built by CI as a static library. |
| `go/zbwg/` | wireguard-go in user space behind a local SOCKS5 proxy (the browser VPN), built by CI as a static library. |
| `scripts/` | Build helpers, such as converting uBlock Origin's scriptlets for adblock-rust. |
| `shared/contract/` | The sync spec and its golden JSON, from Z-Sync. |
| `android/`, `docs/`, `store-listings/` | Z-Sync's Android app, website and store listings, left as they were. Z-Browser's changes are iOS only. |

Dependencies are pinned and updated on purpose: uBlock Origin, adblock-rust, Dark Reader, wireguard-go, and the Xcode version used by CI.

## License

Z-Browser keeps Z-Sync's license: copyright (c) 2026 Kjell Behrends, [MIT License](LICENSE). Z-Browser's own changes are released under the same license.

Bundled or built-in third-party parts:
- [adblock-rust](https://github.com/brave/adblock-rust) by Brave: [MPL 2.0](https://www.mozilla.org/MPL/2.0/).
- [uBlock Origin](https://github.com/gorhill/uBlock) scriptlets and filter lists: [GPLv3](https://www.gnu.org/licenses/gpl-3.0.html). CI converts them from a pinned release.
- [EasyList](https://easylist.to) and EasyPrivacy: GPLv3 and [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/).
- [HaGeZi's DNS blocklists](https://github.com/hagezi/dns-blocklists): GPLv3.
- [Peter Lowe's list](https://pgl.yoyo.org/adservers/), under its own terms.
- [Dark Reader](https://github.com/darkreader/darkreader): MIT.
- [wireguard-go](https://git.zx2c4.com/wireguard-go): MIT. Its gVisor network stack is Apache 2.0.
- DuckDuckGo's [autoconsent](https://github.com/duckduckgo/autoconsent) for cookie banners: MPL 2.0.
- Icons from Zen Browser: MPL 2.0.

[Privacy](docs/privacy.md)
