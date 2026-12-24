# Whereabouts

![Whereabouts: where does the internet think you are?](Branding/banner.webp)

A macOS menu-bar app that keeps checking where the internet thinks your Mac is, and warns you or cuts the network when that place is wrong.

Websites guess where you are from your IP address. A VPN changes that place, but it can drop or switch servers without telling you. Whereabouts doesn't ask whether your VPN is connected. It asks where you appear to be, over and over, and compares the answer with the countries you chose. The menu bar shows that place as a country code, a flag or a city. The main window says it in one sentence, with a map, and tells you what to do when something is wrong.

> [!TIP]
> **Pairs with [Alibi](https://github.com/doxigo/alibi), its companion browser extension.** Whereabouts covers the Mac: where your IP appears to be, and whether the Mac's time zone, region, DNS, IPv6 and UDP tell the same story. Alibi covers the browser: a Chrome extension that sets the time zone, geolocation and locale sites see to match your VPN, for every site or one at a time. Run both and the Mac and the browser agree with your connection. See what sites see on Alibi's [check page](https://doxigo.github.io/alibi/).

## Screenshots

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Branding/screenshots/menubar-dark.png">
  <img alt="Menu bar: an all-clear stamp next to PT and the home clock, a leak stamp, and the kill switch's Blocked stamp" src="Branding/screenshots/menubar.png" width="494">
</picture>

| Everything is fine | The internet is stopped, in dark mode |
|---|---|
| <img src="Branding/screenshots/status.png" alt="Main window: a map with Portugal highlighted and a check mark on Lisbon. It says: You appear to be in Portugal. Below it, nothing gives you away, bank.example sees Lisbon, and the internet stops if you slip." width="380"> | <img src="Branding/screenshots/blocked-dark.png" alt="Main window in dark mode: a map with the United States in red, where you'd appear, and Portugal, where you should be. It says: Your internet is stopped. The buttons are Go Online Anyway for 2 Minutes and Change Countries." width="380"> |

| The first start | Your rule in Settings |
|---|---|
| <img src="Branding/screenshots/setup.png" alt="First start: Where should you appear to be? Portugal is already chosen because you appear there now. You can add countries from a list or click them on the map." width="330"> | <img src="Branding/screenshots/settings-location.png" alt="Settings, Your Rule: Stay in Portugal, the Netherlands, or Germany. If you slip, stop the internet and tell me. The three countries are highlighted on a map you can click." width="430"> |

The screenshots use made-up data from the app's demo mode (`--demo`). `Branding/screenshots.sh` regenerates them. `--demo setup` walks you through the first start without changing anything on your Mac.

## What it does

- **First start.** The main window asks where you should appear to be, starting with where you appear now, and what should happen if you slip. Then you can see once what a slip looks like, without anything being stopped. Skip it if you'd rather look around first: **Choose Your Countries…** in the main window brings it back. If you've used Whereabouts before, it doesn't ask by itself.
- **Country rules.** Allow or block countries. Click them on a map, or pick them from a list.
- **Try your rules.** Click another country to see what would happen there, and why. It looks nothing up and changes nothing.
- **Per-site rules.** Give a site its own location rule: add it in **Settings > Websites** and click where it may see you. The list there shows whether you're in the right place for each one now. Whereabouts watches the active browser tab through Apple Events and checks that site's rule against where you appear to be. Firefox-family browsers don't support this, so they get a best-effort read through Accessibility instead.
- **ISP checks.** Keep an allowlist of expected ISPs, and get an alert when the ISP changes.
- **Leak checks.** It also checks the quieter ways a location leaks: the IPv6 exit, the address UDP leaves from, and the DNS resolvers. UDP is what WebRTC uses, so its address is one any page can read. When it's another address in the same place, as happens when a proxy sends some connections out a second address, Whereabouts flags it without calling it a leak: the place is right, but a site sees two addresses for one visitor. A leak sends a notification, but it never engages the kill switch.
- **Alerts.** Choose how a wrong location reaches you: a colored menu-bar item, a notification, a sound, a red line along the top of every screen. The notification says where you appear to be and whether your internet was stopped. When macOS has notifications from Whereabouts turned off, the main window and Settings say so. Turning the VPN off on purpose? **Pause for 1 Hour** in the menu holds the alerts and the kill switch.
- **Kill switch.** The app calls it **Stop the internet** (Settings > Your Rule). It cuts internet traffic on a country or ISP violation, or on a per-site rule that asks for it. If you unblock by hand, you get two minutes to reconnect your VPN: if the location still isn't allowed then, it blocks again. It re-arms sooner once every check is clear. Allowing the place you're in also brings the internet back, and so does removing the rule that stopped it. A change in Settings that would cut you off where you are asks first. When macOS can start the VPN that was up before, the main window offers to reconnect it. Until a check passes, only the VPN and Whereabouts' own lookups get through. With **Make sure first** on (Settings > Advanced) and the default services, a second provider cross-checks location violations. If the two disagree, the kill switch waits for the next check to agree.
- **Per-app kill switch.** In **Settings > Advanced > App Protection**, add sensitive apps and optionally pin the Mac's public IPv4 address. Enable app protection in a build with the signed network filter. Leave the Mac-wide kill switch off to block only selected apps. Local builds can save your list before signing. [Setup and limits](#per-app-protection)
- **Hold the network during sleep.** Apps reconnect the moment the Mac wakes, often before the VPN does, and that first connection goes out over your own ISP. With **Hold while waking up** on (Settings > Advanced, off by default, needs the kill switch), Whereabouts blocks traffic as the Mac goes to sleep and lifts the block once the first check after waking finds your location allowed. While it holds, only your VPN and Whereabouts' own lookups get through. See [the details](#holding-the-network-during-sleep).
- **Computer name.** The router and every device on the network you join can see your Mac's name, VPN or not, and macOS names it after you by default (Alice's MacBook Pro). Whereabouts warns while the name includes yours, and Settings › Blend In renames the Mac (and its `.local` name) after asking for your admin password once.
- **Time zone, region and home clock.** Match the time zone and region independently in **Settings > Blend In**. A confirmed direct connection uses your home settings. Unknown VPN detection follows your public IP. Turning either switch off restores its original value. The menu-bar clock can keep showing your home time. [Matching and recovery](#matching-and-recovery)
- **Temporary Firefox sessions.** Open a fresh private profile once every check passes, with WebRTC off, encrypted DNS and optional exit coordinates. [How it works](#temporary-firefox-sessions)
- **Your IP address.** The menu shows it, and one click there copies it. **Technical details** in the main window adds what each leak check found, and **Recent places** and the event log list the address you had each time.
- **Apps on home time.** Some apps should keep your own hours wherever the Mac is, like a chat app or a calendar. Add them in Settings › Blend In and Whereabouts opens them with your home time zone in `TZ`, as `open --env TZ=<zone>` would. One that starts on another zone (from the Dock, a login item or its own updater) is quit and opened again on home time. Apple's own apps hide their environment, so one of those that's already running when Whereabouts starts is caught the next time it opens.
- **History.** Past lookups are kept. **Recent places** in the main window lists where this Mac has appeared and when, and marks it all on the map. Click a place or use the arrow keys to see it there. An end time is only shown when the next place was seen the same day.
- **Alibi follows along.** With [Alibi](https://github.com/doxigo/alibi) on **Match my IP address**, Whereabouts tells it the moment the exit changes, so the browser's time zone, language and location move with your VPN without waiting for Alibi's own once-a-minute check.
- **git-ip-guard follows along.** [git-ip-guard](https://github.com/doxigo/git-ip-guard) stops git from reaching your remotes while your IP is in a sanctioned country. While Whereabouts runs, git-ip-guard reads the location from Whereabouts' status file instead of looking it up again, so git and the menu bar agree on where you are. Settings › Advanced shows whether it's installed, links to it if not, and has a switch to stop sharing.

### Switching networks and VPNs

When macOS reports a change to the network path, addresses, VPN service or DNS settings, Whereabouts clears the previous result immediately. It waits 300 milliseconds for related notifications to settle, then checks the new exit. A VPN on your router can change the public IP without changing anything on the Mac. Whereabouts can't see that VPN, so **Technical details** says it found none on this Mac. It names a VPN only while this Mac's traffic goes through it, not because its app is open. Choose **Settings > Checks > Check where you appear > Every 10 seconds** for the shortest polling interval. The lookup itself takes additional time.

The DNS check looks at the Mac's default resolvers. It skips domain-specific entries and recognizes resolvers configured or routed through a tunnel. For other resolvers it sends a diagnostic DNS query directly to each configured address. It uses `whoami.cloudflare` for Cloudflare and `o-o.myaddr.l.google.com` for other resolvers or an empty Cloudflare answer. A matching public IP or a matching [IPv4 client subnet](https://www.rfc-editor.org/rfc/rfc7871.html) of /24 or narrower can verify a router VPN's exit. With a detected VPN, an upstream resolver on the same provider can also count as evidence. These checks cover the tested DNS paths. Apps using their own encrypted DNS can take a different path.

Every default resolver must pass for DNS to count as fine. When a DNS reply identifies only an upstream resolver, Whereabouts looks up its public address with the configured location provider (by default, `ipwho.is`). **Technical details** in the main window then says **Not confirmed**, and opening that row names the resolver's network. That does not establish how the query got there, so an unconfirmed result still keeps **Check and Open** from opening an app.

### Matching and recovery

Time zone matching needs a one-time administrator approval to install its helper. Turn off automatic time zone in macOS Date & Time first. Region matching works on its own without administrator access. It preserves your language and format overrides. On upgrade, the previous combined switch sets the initial value of both switches.

Whereabouts checks supplied time zones against the Mac's country and zone data, including aliases such as Europe/Kiev and Europe/Kyiv. A contradictory pair or invalid coordinates leave the result unverified if another configured provider cannot resolve it. Missing coordinates are fine for location rules. Sharing a browser location requires both coordinates. **Check Now** and **Check and Open** also require a verified time zone.

Before changing a setting to follow the connection, Whereabouts checks the public IPv4 again. A time zone write gets a second check afterward. These checks use the usual IP echo services or your custom provider. An exit change cancels the remaining changes. If the helper already changed the zone, Whereabouts tries to undo it. With **Follow Alibi instead** on, a fixed place for all sites overrides the connection for the selected settings, even offline.

Whereabouts saves the original time zone and region separately from your editable home values in `system-restore.json` in its Application Support folder. For matching already enabled on upgrade, the saved home values are the best available originals. Turning off each switch stops matching that setting and checks its restoration. If this fails, open **Settings > Blend In > What you had before** to retry. Removing the time zone helper requires administrator approval after the zone is restored.

### How Alibi hears about a new exit

Unless privacy mode is on, Whereabouts registers itself at launch with Chrome and Brave as a native messaging host named `com.doxigo.whereabouts`. It writes `com.doxigo.whereabouts.json` into `~/Library/Application Support/Google/Chrome/NativeMessagingHosts` and `~/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts`, for whichever of the two is installed. The manifest points at the app's own binary and admits only Alibi's pinned extension ID, `dhlpjjenplighmpbogjpmljbahbnjpfa`. Moving the app is fine: the next launch rewrites the path.

Each completed check updates `alibi.json` in `~/Library/Application Support/Whereabouts`. A successful result includes the time zone, likely locale and coordinates. The host reports the check time and tells Alibi when a route changes, a check fails or the data is incomplete. Alibi can fall back to its own lookup. Chrome starts the Whereabouts binary in native messaging mode and the host exits when Chrome disconnects or Whereabouts quits.

Turn on **Follow Alibi instead** and either matching switch in **Settings > Blend In** to follow Alibi's **All sites** place for those settings. **Off** and **Match my IP address** leave the Mac following the connection. Per-site choices stay in the browser. If several browsers pick places, the most recently received place wins until that browser closes or stops sharing it.

The host advertises `{"hello":"whereabouts","accepts":["cover"]}` while following is enabled and an empty list otherwise. Alibi sends changes such as `{"cover":{"configuration":"tokyo","timezone":"Asia/Tokyo","locale":"ja-JP"}}`. Each host keeps its own `alibi-cover-<pid>.json`, which it deletes on exit. The app ignores files from hosts that stopped running. The host reports the managed time zone to Alibi's popup as `{"system":"Asia/Tokyo"}` or `{"system":null}` when it manages none.

Open Whereabouts once and load the Alibi version with the pinned ID. The Chrome Web Store build uses a different ID. Choose **Match my IP address** to follow the Mac's exit. Sending a place back to the Mac requires Alibi newer than 1.1.0.

With browser monitoring and site rules enabled, Whereabouts checks a supported browser when it becomes active. Polling stops when another app is in front. A companion can send `{"tabChanged":true}` on the existing native port after a tab switch or navigation. This triggers a fresh local tab read. Whereabouts accepts no URL from the notification. Older companions still work through the five-second foreground check. In the companion service worker, import [the optional listener](Scripts/alibi-tabs.mjs) and call `forwardTabChanges(port)` once per native connection.

### Reading the current location from other tools

When sharing is enabled and privacy mode is off, Whereabouts writes the result to `status.json` in `~/Library/Application Support/Whereabouts`, so local tools such as [git-ip-guard](https://github.com/doxigo/git-ip-guard) can use it instead of looking up the IP themselves. This is a stable interface: fields are only added, never renamed or removed.

```json
{"checkedAt":1761217200,"city":"Kista","country":"Sweden","countryCode":"SE","ip":"203.0.113.7","isVpn":true,"isp":"Example ISP","kind":"safe","pid":12345,"region":"Stockholm","version":1}
```

- `version` is `1`. `pid` is the running app's process ID. `checkedAt` is the time of the check, in whole Unix seconds.
- `kind` is Whereabouts' own verdict: `safe`, `violation`, `unknown`, `offline` or `checking`. Tools can apply their own rules to the location instead.
- `ip`, `countryCode`, `country`, `region`, `city`, `isp` and `isVpn` are left out when unknown, and always on `unknown`, `offline` and `checking`.

The file is replaced atomically. When the network changes or the Mac wakes, it says `checking` right away, so it never reports an old route's location while a new check is under way. It's deleted when the app quits, or when **Share with Git IP Guard** (Settings › Advanced, on by default) is turned off. If a write fails, Whereabouts tries to remove the previous result and reports the error. After a crash the file can remain, so treat it as current only if `pid` is still running and `checkedAt` is recent.

### How the kill switch works

It loads block rules into the macOS packet filter (`pf`), in the anchor `com.apple/100.Whereabouts`. Network interfaces are never touched, so Wi-Fi keeps its lease and the local network keeps working. Nothing persistent is written, so a reboot always restores traffic.

`pf` needs root. Turning on **Stop the internet** (Settings > Your Rule) asks for your admin password once. It installs a root-owned helper in `/Library/Application Support/Whereabouts` and a sudoers rule at `/etc/sudoers.d/whereabouts-killswitch` that allows only that helper's own subcommands. Later blocks and unblocks run without a prompt. Turning it off lifts any active block and removes the helper and the sudoers rule.

Helper version 7 distinguishes a failed operation from an active block, unverified rules and outstanding cleanup. Check **Settings > Your Rule** after upgrading. If setup is requested, update the helper before relying on it. Whereabouts serializes firewall changes and retries pending cleanup. The [Network Extension assessment](NETWORK-EXTENSION.md) describes the planned replacement and the tests required before retiring PF.

### Holding the network during sleep

When the Mac is about to sleep, the helper loads a second set of rules into the same anchor. It works like the kill switch block, with three exceptions:

- Traffic inside a VPN tunnel (`utun0` to `utun31`, `ipsec0` to `ipsec3`, `ppp0` to `ppp3`) passes. What goes into a tunnel still leaves through Wi-Fi or Ethernet, where only the next two pass.
- The addresses `api.ipify.org`, `ipv4.icanhazip.com`, `ipwho.is`, `ipapi.co` and `ipinfo.io` resolve to pass, so the app can check where you are. So does DNS (port 53 only) to the Mac's DNS servers, when they're public ones like `1.1.1.1`, so it can look those names up. DNS servers on your local network pass anyway.
- While a tunnel carries your connection, the public addresses the Mac reaches straight from Wi-Fi or Ethernet pass too. With every app inside the tunnel, those are the VPN's own server, plus anything that skips the VPN anyway. This lets the VPN reconnect.

After waking, the first check that finds your location allowed lifts the block. A check that finds it not allowed turns the hold into a normal kill switch block. **Go Online Anyway** lifts it by hand as usual.

The app prepares these addresses in the background before sleep. The sleep handler only loads the prepared rules. If no addresses are ready, it still holds the network; reconnecting may then need a manual unblock. A response started before a network change or sleep cannot lift the hold.

Some setups can't get through a hold, so you'd unblock by hand after waking:

- A VPN on an unconnected socket shows no server address (WireGuard apps built on wireguard-go do this).
- A VPN that picks a different server when it reconnects.

A VPN running on your router needs none of this: the Mac has nothing to reconnect, and the check goes out straight away.

The current app uses version 7 of the helper to verify firewall cleanup and retain any PF reference that fails to release. An older helper shows **Not set up yet** in Settings > Your Rule and asks for the admin password once more.

### Where lookups go

Every location request uses HTTPS, including redirects. By default each check reads the current IPv4 exit from `api.ipify.org`, with `ipv4.icanhazip.com` as a fallback. [ipwho.is](https://ipwho.is) geolocates that exact address, with [ipapi.co](https://ipapi.co) and then [ipinfo.io](https://ipinfo.io) as independent fallbacks. Location metadata is cached for that address for up to an hour to stay within the free providers' quotas; a new exit is looked up immediately. Disputed violations force a fresh metadata lookup on the next check. VPN names still come from macOS; the providers' free tiers do not supply VPN/proxy flags, so that field stays unknown.

The IPv6 exit is read from `api6.ipify.org` or `ipv6.icanhazip.com`, then from the dual-stack `api64.ipify.org` or `icanhazip.com`, which a proxy on the way may reach over IPv6 even when the Mac has none. The UDP exit comes from the STUN servers `stun.l.google.com` and `stun.cloudflare.com`. When only IPv4 answers, **Technical details** says **Not confirmed** for IPv6. It says **Not in use** only when macOS also reports that the current network path lacks IPv6. Probes that get no answer at all are **Not confirmed** either, since an unanswered probe cannot establish that a leak is impossible. These diagnostics run on an independent 60-second schedule. A changed IPv4 result can trigger an earlier refresh.

With **Check every day** on (Settings › General), the app asks `api.github.com` once a day for the latest release. Automatic installation requires an update that satisfies the running app's signing requirement and uses the same signing certificate. Ad-hoc builds have no publisher identity to verify, so they offer a manual download instead. Certificate changes also require a manual installation.

### Optional protection settings

**Advanced > Location Service** accepts an HTTPS URL on port 443 with no credentials, query or fragment. The endpoint must return the caller's IPv4 location for a bare GET. For address metadata, the app appends `?ip=<address>` and requires the same IP in the response. Responses use the ipwho.is format.

```json
{"success":true,"ip":"192.0.2.1","country_code":"NO","city":"Oslo","connection":{"isp":"Example","asn":64500},"timezone":{"id":"Europe/Oslo"}}
```

This provider is trusted to describe the connection. Redirects and responses over 1 MiB are rejected. There is no fallback to public location providers. With confirmation enabled, a custom provider violation needs two matching results. Enabled IPv6, UDP, DNS, domain checks, update checks and TCP connectivity checks can still contact other services.

**General > Privacy mode** pauses recording and disables status and Alibi sharing. Checks continue. Existing activity remains until it expires or you clear it. Choose a retention period or keep the latest 200 places and 500 events. Data lives in `~/Library/Application Support/Whereabouts`. Settings have a private backup. If both copies fail to load, repair them and reopen the app, or use **Reset Settings**. Monitoring waits for recovery.

The following features start disabled.

- **Advanced > Strict mode** requires the kill switch. It restricts internet traffic when the app starts, after detected route changes, across sleep/wake, and while location checks are unavailable or unconfirmed. Unlike the sleep hold, its rules do not pass all tunnel traffic. HTTPS to verification endpoints, DNS to configured resolvers, local networks and numeric VPN server addresses explicitly configured for connecting or connected macOS VPN services remain reachable. An unrelated direct connection never adds an exception in strict mode. A missed location check immediately restricts the connection, even after an allowed result. An allowed check releases the restriction; a confirmed violation fully blocks the internet. **Go Online Anyway** gives you the usual two minutes to recover. Disabling strict mode removes its verification hold, but does not disable the normal kill switch.
- **Advanced > Event Log** keeps the latest 500 route, check, rule and firewall events in `protection-timeline.sqlite`. The app imports the old JSON timeline and removes the original after a successful save. Events can contain IP addresses and checked domains. View or clear them on the same page. Turning recording off retains existing events and stops adding new ones.
- **Advanced > Connection Profiles** applies one selected named profile in addition to existing country, provider and site rules. Each profile requires an allowed country/city and an exact ASN match. Missing required ISP, city or ASN data makes a check unverified. Profiles remain saved when disabled.
- **Pick the right one by itself**, on that page, matches a full connected macOS VPN service name (case-insensitive), a trusted public IPv4 address, or both. An IP match identifies an exit, which may be shared. All specified conditions must match. Zero or multiple matching profiles leave the connection unverified. Multiple active VPN services cannot identify a single service.

Strict mode works while Whereabouts runs and reacts to observed route changes; it is not a boot-time network extension. Unknown VPN endpoints or encrypted DNS configurations can prevent verification through the restriction, requiring **Go Online Anyway**. Quitting normally or rebooting releases the firewall. Local networks and the listed exceptions remain accessible, so it is not per-application network isolation.

### Temporary Firefox sessions

Quit the chosen browser first. Open **Settings > Advanced > Temporary Firefox**. Choose Firefox, Developer Edition or Nightly and a DNS provider. The new profile requests DNS over HTTPS from [Quad9](https://docs.quad9.net/services/) or [Cloudflare](https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/) and disables WebRTC, which can break calls. [Firefox DNS exceptions](https://firefox-source-docs.mozilla.org/networking/dns/trr-skip-reasons.html) and managed browser policies can affect these preferences. The Mac's DNS settings stay unchanged.

Location sharing starts off. If enabled, sites you grant permission can receive the approximate coordinates associated with the public IP at launch. That can be your actual area on a direct connection. Quit and reopen the session after changing exits. The coordinates stay fixed for that session.

**Check and Open** checks once. For lasting protection, add this browser under **App Protection** and turn on **Only if every check is fine**. The temporary session then waits for the filter to confirm. The checks measure Whereabouts' route, which can differ from Firefox's.

Whereabouts creates a separate profile under `~/Library/Application Support/Whereabouts/Firefox Sessions` and removes it when that browser quits. If Whereabouts exits first, the profile can remain until Whereabouts next runs with all supported Firefox editions closed. Files saved outside the profile, including downloads, remain.

### Per-app protection

**Settings > Advanced > App Protection** shows the Mac firewall, the filter's last acknowledgement, selected apps and the evidence behind the current decision. While app protection is on, the main window has a row for it. **Check Now** refreshes the location and enabled leak checks. It requires a passing rule, known ASN, a matching time zone and clear enabled diagnostics. A passing result is a snapshot.

**Only if every check is fine** applies to all selected apps together. It caps the location interval at 60 seconds and refuses evidence older than 90 seconds. **Check and Open** requires the provisioned filter, an app that is fully quit, fresh passing checks and acknowledgement from the filter. Disabled leak checks do not contribute evidence. Normal app protection remains available without it.

Add the apps, set at least one country, ISP, connection-profile or exact IPv4 rule, then turn on **Protect these apps**. Approve the extension and network filter when macOS asks. Reopen newly selected apps once so connections opened before selection pass through the filter. The Settings status shows when the running filter has applied the selection.

Selected apps for the configuring user can connect once the Mac's observed IPv4 exit satisfies all configured rules. A missed check, an observed route change, sleep/wake, or a violation restricts their sockets until another successful check. The filter remains enabled across quits and restarts. If Whereabouts stops responding, its last approval expires within 15 seconds of the last heartbeat and the filter drops tracked sockets, including idle ones. Pausing and going online anyway apply to the Mac-wide switch. To release selected apps, turn off **Protect these apps** or disable the Whereabouts filter in macOS Network settings.

The filter covers sockets macOS attributes to the selected app or its bundled helpers. The IP check measures Whereabouts' route. A split tunnel, an app-specific proxy, or a separate IPv6 exit can give the selected app a different public IP. A local proxy making its own external connections can also have a different process identity.

To check a signed installation, leave the Mac-wide switch off and select one of two browsers. Reopen the selected browser and load the same uncached page in both. With a matching IP, start a download in the selected browser. Save a different required IPv4. The download and new requests in that browser should stop while the other browser can still reload. Restore the matching IP and retry after the next successful check.

## Reading the menu-bar glyph

The menu-bar item is a small entry stamp next to the place. Calm states are an outlined stamp. Alarms are a solid stamp with the mark cut out, so a problem always looks heavier than an all-clear.

| Glyph | Meaning |
| --- | --- |
| Outlined stamp with an arrow arriving at a point | Location allowed |
| Solid stamp with `!` | Location not allowed |
| Solid stamp with a drop | Location leak detected |
| Solid stamp with `×` | Network blocked by the kill switch |
| Outlined stamp with `?` | Location unknown |
| Empty dashed outline | Offline |
| Empty faded outline | Checking location |

The kill switch state outranks every other state, and the all-clear glyph never shows while a leak or a violation is active. The glyph is monochrome and follows the menu bar's appearance. It turns color when the menu-bar color alert is on.

## Install

Whereabouts needs an Apple silicon Mac on macOS 14 or later. Download `Whereabouts-<version>.dmg` and its `.sha256` file from [Releases](https://github.com/doxigo/whereabouts/releases/latest). [Verify the download](RELEASING.md#verify-the-download), open the disk image and drag **Whereabouts** to Applications.

Check the release notes for the signing method. **Ad-hoc builds** require manual updates and cannot activate the per-app filter. If macOS blocks an ad-hoc build on first launch, use **System Settings > Privacy & Security > Open Anyway** only after verifying the download and confirming you trust its source.

## Building

You only need Xcode's Command Line Tools. Full Xcode isn't required.

```bash
./build.sh
```

This builds a release binary for Apple silicon (arm64) and writes `build/Whereabouts.app`.

```bash
./build.sh install
```

This builds the app, quits any running copy, replaces `/Applications/Whereabouts.app` and launches it.

Both stamp the version of the newest `v*` tag in your checkout, so the in-app updater doesn't replace a local build with that release. Run `git fetch --tags` first if a release has come out since your last pull.

When only Command Line Tools are selected, the script builds against their macOS 26.5 SDK (`/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`) if it's installed. The macOS 27 SDK turns `@State` into a macro whose plugin ships only with full Xcode, so a Command Line Tools build needs the 26.5 SDK. With Xcode selected, the script uses Xcode's own SDK.

### Code signing

macOS keeps permission grants (Automation, notifications) across rebuilds only when the app is signed with the same identity each time. Set `SIGN_ID` to the name of a code-signing identity in your keychain:

```bash
SIGN_ID="Your Identity Name" ./build.sh
```

For a local build, if no matching identity is found, the script falls back to an ad-hoc signature. An ad-hoc signature changes on every build, so macOS may ask for those permissions again.

### Building the per-app network filter

Apple requires a Developer ID Application identity and provisioning profiles for both `com.doxigo.Whereabouts` and `com.doxigo.Whereabouts.AppFilter`. Enable the Content Filter Network Extension capability for both identifiers and System Extension installation for the host. The Mach service uses the macOS app group `TEAMID.com.doxigo.Whereabouts`. [Apple's deployment requirements](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment)

```bash
SIGN_ID="Developer ID Application: Your Name (TEAMID)" \
APP_PROFILE="/path/to/Whereabouts.provisionprofile" \
FILTER_PROFILE="/path/to/WhereaboutsFilter.provisionprofile" ./build.sh standalone
```

Every build embeds the filter inside `Whereabouts.app`. The standalone distribution build checks both profiles and signs the extension and host with the same Developer ID identity. A signing failure leaves the previous build in place. Notarize and staple the app before distribution. Users install Whereabouts in Applications and approve its built-in filter in macOS. Local and ad-hoc builds can save app selections, but macOS requires publisher provisioning to activate the filter. [Apple's system extension requirements](https://developer.apple.com/documentation/systemextensions/)

### Self-test

Run `./build.sh` first. The separate test executable exercises the app's production logic and the embedded filter metadata. The shipping binary excludes test entry points and live test scripts.

```bash
./Scripts/check.sh --selftest
```

This also covers protection transitions with fake lookups and firewall commands: restart, re-arm, failed commands, overlapping requests, stale responses, and sleep/wake holds. It does not change the live firewall or put the Mac to sleep.

Use disposable copies to check update authentication and installation.

```bash
./Scripts/check.sh --update-selftest
```

With a certificate-signed build, this creates and mounts a local disk image, verifies its signing identity, replaces a temporary app, and checks that an ad-hoc replacement is rejected without changing the installed fixture. An ad-hoc build tests rejection only, since automatic installation is unavailable. Neither mode replaces the app in Applications. Add `--require-signed` to fail when the success path cannot run.

`./Scripts/check.sh --network-selftest` runs one real location and leak-check cycle and prints timing, CPU time and peak memory, without IP addresses, saved settings, notifications or firewall changes. It requires an internet connection and is deliberately excluded from CI. It measures a check cycle, not battery drain or packet-filter enforcement.

`./Scripts/check.sh --firewall-selftest` requests administrator access and briefly interrupts internet traffic. It uses the production helper in a temporary PF anchor, checks working HTTPS and UDP DNS baselines against a full block and verification exceptions, then releases its own rules and PF token. An independent 40-second watchdog also releases them if the test stops. Existing PF connections are flushed, as they are during normal enforcement. IPv6 and application proxies need separate tests. Add `--dry-run` to print the script without running it.

`./Scripts/check.sh --sleep-selftest` requests administrator access, schedules one wake 40 seconds ahead and puts the Mac to sleep. Existing scheduled events are preserved. Inspect the event log for the wake and a fresh location result afterward. This checks recovery with the current protection settings; it does not enable a disabled kill switch. Add `--dry-run` to inspect the script.

Run `./Scripts/check.sh --storage-benchmark` to compare timeline persistence. It alternates 60 individual saves of 500 synthetic entries between the previous pretty-printed JSON writer and the current SQLite store, discards the initial fill, checks both final timelines and reports median milliseconds per save. It uses a temporary folder. This measures storage time only.

For an unplugged runtime sample, use `python3 Scripts/measure-runtime.py --pid <main-app-pid> --seconds 600 --output build/runtime-check/measurement.json`. It records app CPU, terminated-child CPU, wakeups, memory and whole-Mac battery readings. Other apps and the independent browser messaging host are outside the app CPU measurement; battery drain cannot be attributed to Whereabouts alone.

For a controlled filter comparison, run the same sustained transfer twice in a test app on an isolated Mac. Record one baseline without filtering and one with the provisioned filter enabled. Pass `--traffic-pid <test-app-pid>` to both runs and `--filter-pid <extension-pid>` to the second run. Keep the network, transfer, duration and other workloads fixed. Compare throughput, CPU and peak memory. The sampler reads existing traffic counters using `nettop` and creates no test traffic.

The [Build workflow](.github/workflows/build.yml) runs `./build.sh` and the self-test on a macOS 26 runner for every push to main and every pull request, so a break shows up before a release.

### Releasing

The [release workflow](.github/workflows/release.yml) publishes a disk image and SHA-256 checksum. Tag pushes default to ad-hoc signing when all eight Apple settings are absent. With all eight configured, the workflow signs with Developer ID and notarizes the app and disk image. Partial configuration or a signing or notarization failure stops the release. See [RELEASING.md](RELEASING.md) for setup and manual ad-hoc releases.

## Regenerating the icon

The app icon, its small variant and the wordmarks are all drawn from one geometry in `Branding/brand.py`. The lettering is built from strokes, so no font ships with the mark. To regenerate them:

```bash
Branding/build.sh
```

The script rewrites the SVGs in `Branding/`, then renders `Resources/AppIcon.icns` with `iconutil`, along with `Branding/icon.png`, `Branding/wordmark.png` and the README banner. It needs `python3` and `swiftc`, both included with Command Line Tools. The banner is encoded with `cwebp` (`brew install webp`); without it the script leaves `Branding/banner.webp` as it is. See [DESIGN.md](DESIGN.md) for the brand system.

The screenshots come from the demo mode, which shows made-up data and never looks anything up, saves settings or touches the firewall, so it can run beside your real copy:

```bash
./build.sh && Branding/screenshots.sh
```

`screencapture` needs Screen Recording permission for your terminal.

## Coming from GeoMeister

Whereabouts is the successor to GeoMeister. It uses the same settings and history format. On first launch, if Whereabouts has no settings yet, it copies GeoMeister's `settings.json` and `history.json` into `~/Library/Application Support/Whereabouts`. GeoMeister's own files are left untouched. The import runs only once.

## License

Whereabouts is free software under the [GNU General Public License v3.0](LICENSE).
