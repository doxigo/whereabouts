# How Whereabouts works

Notes for developers and for anyone who wants to know exactly what the app does. The [README](README.md) explains what it's for.

- [Services](#services)
- [Checks](#checks)
- [Stopping the internet](#stopping-the-internet)
- [Matching the clock and region](#matching-the-clock-and-region)
- [Status file](#status-file)
- [Alibi](#alibi)
- [App protection](#app-protection)
- [Temporary Firefox](#temporary-firefox)
- [Other advanced settings](#other-advanced-settings)
- [Building and testing](#building-and-testing)

## Services

| To find out | Whereabouts asks |
|---|---|
| Your IPv4 address | `api.ipify.org`, then `ipv4.icanhazip.com` |
| Its country, city and provider | `ipwho.is`, then `ipapi.co`, then `ipinfo.io` |
| Your IPv6 address | `api6.ipify.org` or `ipv6.icanhazip.com`, then `api64.ipify.org` or `icanhazip.com` |
| The address video calls use (UDP, WebRTC) | `stun.l.google.com` and `stun.cloudflare.com` |
| Who answers your DNS lookups | Your Mac's DNS servers, unless they're reached through the VPN, with a test query for `whoami.cloudflare` or `o-o.myaddr.l.google.com` |
| If a stop really works | A connection to `1.1.1.1` and `8.8.8.8`, which has to fail |
| If there's a new version | `api.github.com`, once a day |

It also connects to the websites you add under **Settings > Checks > Websites you test**.

Location requests use HTTPS. Under **Settings > Advanced > Location Service** you can use your own service instead, and then the public ones aren't asked where you are. The other checks still use the services above. Your service needs an HTTPS address on port 443, without a login or query. Asked without parameters, it returns the location of the caller's IPv4 address. Asked with `?ip=<address>`, it returns the location of that address. Redirects aren't followed.

```json
{"success":true,"ip":"192.0.2.1","country_code":"NO","city":"Oslo","connection":{"isp":"Example","asn":64500},"timezone":{"id":"Europe/Oslo"}}
```

## Checks

- **Your location** is checked every minute by default. You can choose anything from 10 seconds to a day. A network change starts a new check after 300 milliseconds.
- The location of an address is kept for up to an hour. A new address is always looked up.
- With **Make sure first** on, which is the default, a second service has to agree before your internet is stopped. If the two disagree, the next check decides.
- **IPv6, UDP and DNS** are checked every 60 seconds. A problem there sends a notification. It never stops your internet.
- **Not confirmed** means that a check got no answer, or one that doesn't prove anything. For example, a DNS server can name its owner without showing which way your question got there.
- Only the Mac's default DNS servers are checked. Apps with their own encrypted DNS can use others.
- A VPN is named only while your traffic goes through it. A VPN on your router is invisible to the Mac, but the location check still sees the result.
- **Website rules** read the address of the tab in front, through Apple Events. Firefox and browsers based on it don't support that, so Whereabouts reads their window through Accessibility, which works less reliably.

## Stopping the internet

Whereabouts adds rules to the macOS packet filter (`pf`), in the anchor `com.apple/100.Whereabouts`. Your home network and DHCP keep working. Everything else is blocked, including VPN tunnels.

Changing `pf` needs root. Turning on **Stop the internet** installs a helper in `/Library/Application Support/Whereabouts` and a sudoers rule in `/etc/sudoers.d/whereabouts-killswitch`, which allows only that helper's own commands. Turning it off removes both.

A stop ends when you go online for two minutes, reconnect the VPN, change the rule that caused it, quit the app or restart the Mac. After a crash it stays. Then open the app again, restart, or run the command shown under **Settings > Advanced > If you're ever stuck offline**.

Two optional modes let some traffic through until a check is fine:

| | Hold while waking up | Strict mode |
|---|---|---|
| Starts | When the Mac goes to sleep | When the app opens, after a network change, around sleep, and when a check gets no answer |
| VPN tunnels | Allowed | Blocked |
| VPN servers | Allowed: the addresses the VPN was using | Allowed: numeric addresses in the VPN settings of macOS |
| The location services | Allowed | Allowed, HTTPS only |
| Your DNS servers | Allowed, port 53 | Allowed, port 53 |

While one of them is active, some VPNs can't reconnect: WireGuard apps built on wireguard-go, VPNs that choose another server each time, and in strict mode those whose server macOS knows only by name. In that case, click **Go Online Anyway**.

All of this works only while the app runs. It doesn't protect the Mac while it starts up. [NETWORK-EXTENSION.md](NETWORK-EXTENSION.md) describes a possible replacement.

## Matching the clock and region

**Settings > Blend In** changes the Mac's time zone and region to fit where you appear. Without a VPN, your home settings are used.

- The time zone needs a helper, which asks for your password once. Turn off the automatic time zone in macOS first. The region needs neither, and your language stays.
- Whereabouts checks your address again right before a change, and after a time zone change. If the address changed, it stops, and undoes the time zone if it can.
- If a service gives a time zone that doesn't fit the country, the next one is asked. If none gives a match, the result is unknown.
- Your original settings are saved in `system-restore.json` and put back when you turn matching off. If that fails, try again under **What you had before**.
- Apps that stay on home time are opened with `TZ` set to your home time zone. One that opened in another time zone is closed and opened again. Apple's own apps hide their time zone, so they're only handled when they open.

## Status file

Unless privacy mode is on or sharing is off (**Settings > Advanced**), every result is saved to `~/Library/Application Support/Whereabouts/status.json`. Other tools on the Mac can read it, and [Git IP Guard](https://github.com/doxigo/git-ip-guard) does. Fields may be added, but never renamed or removed.

```json
{"checkedAt":1761217200,"city":"Kista","country":"Sweden","countryCode":"SE","ip":"203.0.113.7","isVpn":true,"isp":"Example ISP","kind":"safe","pid":12345,"region":"Stockholm","version":1}
```

- `kind` is `safe`, `violation`, `unknown`, `offline` or `checking`.
- `checkedAt` is in Unix seconds. `pid` is the process ID of the app.
- `ip`, `countryCode`, `country`, `region`, `city`, `isp` and `isVpn` are missing when they aren't known, and always for `unknown`, `offline` and `checking`.
- The file is replaced in one step, says `checking` as soon as the network changes, and is deleted when the app quits. After a crash it can stay behind, so trust it only if `pid` is still running and `checkedAt` is recent.

## Alibi

Whereabouts registers with Chrome and Brave as a native messaging host named `com.doxigo.whereabouts`. Only the extension ID `dhlpjjenplighmpbogjpmljbahbnjpfa` may use it. The version of Alibi in the Chrome Web Store has a different ID.

- **Mac to browser:** with **Match my IP address** on in Alibi, Whereabouts sends the time zone, likely language and coordinates after each check, and says when a check fails.
- **Browser to Mac:** with **Follow Alibi instead** and a matching switch on in **Settings > Blend In**, the Mac takes the place Alibi uses for all sites. This needs a version of Alibi newer than 1.1.0. If several browsers send a place, the latest one counts.

The messages:

| From | Message |
|---|---|
| Whereabouts | `{"hello":"whereabouts","accepts":["cover"]}`. The list is empty when it doesn't follow Alibi. |
| Whereabouts | `{"system":"Asia/Tokyo"}`, the time zone it set, or `null` |
| Alibi | `{"cover":{"configuration":"tokyo","timezone":"Asia/Tokyo","locale":"ja-JP"}}` |
| Alibi | `{"tabChanged":true}`, so that website rules are checked right away. [alibi-tabs.mjs](Scripts/alibi-tabs.mjs) sends it. Without it, the tab in front is read every five seconds. |

## App protection

**Settings > Advanced > App Protection** blocks only the apps you choose, using a macOS network filter. macOS runs that filter only in a build signed with an Apple Developer ID and the right provisioning profiles. The downloads on GitHub don't have that so far. They can save your list, but not enforce it.

- The chosen apps can connect only while your IPv4 address passes your rules. If Whereabouts stops responding, they're blocked within 15 seconds.
- **Only if every check is fine** also requires a matching time zone and clean IPv6, UDP and DNS checks that are at most 90 seconds old.
- Restart an app after you add it, so its open connections go through the filter too.
- The checks measure the connection of Whereabouts. An app that uses its own proxy or a split tunnel can have another address.

To test a signed build, turn off the stop for the whole Mac and choose one of two browsers. Restart that browser and load the same page in both. Start a download in the chosen browser, then require a different IPv4 address. Its download has to stop, while the other browser still loads pages. Set the right address again, and it has to work after the next check.

## Temporary Firefox

**Settings > Advanced > Temporary Firefox** opens a new Firefox profile after all checks pass, and deletes it when that Firefox quits. If Whereabouts quits first, it deletes the profile the next time it runs and Firefox is closed. WebRTC is off, which can break video calls. DNS is encrypted, through Quad9 or Cloudflare. Quit Firefox before you start it. Downloads are kept.

You can let websites ask for a location. They then get the approximate place of your IP address at the start, which is near your real one if you don't use a VPN.

## Other advanced settings

- **Internet Providers** limits the providers you may appear with.
- **Connection Profiles** adds a rule for a country or city together with an exact network number (ASN). It can pick the profile by the name of the VPN, by your address or by both. If none or several fit, the result is unknown.
- **Event Log** keeps the last 500 events in `protection-timeline.sqlite`, with addresses and websites. It's off by default.
- **Privacy mode** (**Settings > General**) saves no history and shares nothing with other tools. The checks go on.

Everything is stored in `~/Library/Application Support/Whereabouts`. If the app finds no settings there on the first start, it copies them from GeoMeister, its predecessor.

## Building and testing

```bash
./build.sh
```

This writes `build/Whereabouts.app` for Apple silicon. `./build.sh install` also replaces the copy in Applications and opens it. You need Apple's Command Line Tools with the macOS 26.5 SDK, or Xcode. The 27 SDK alone needs Xcode, because it turns `@State` into a macro that only comes with it.

macOS remembers permissions only for an app that is always signed the same way. To sign with your own certificate, set its name:

```bash
SIGN_ID="Your Identity Name" ./build.sh
```

For a build with app protection, see [Developer ID setup](RELEASING.md#optional-developer-id-setup). It also needs the paths of the two profiles in `APP_PROFILE` and `FILTER_PROFILE`, and `./build.sh standalone`.

| Test | What it does |
|---|---|
| `./Scripts/check.sh --selftest` | Checks the app's logic with made-up answers. Changes nothing on the Mac. |
| `./Scripts/check.sh --update-selftest` | Checks that a tampered update is refused. Uses copies. |
| `./Scripts/check.sh --network-selftest` | Runs one real check and measures time, CPU and memory. |
| `./Scripts/check.sh --firewall-selftest` | Blocks the real internet for a moment. Asks for your password. Add `--dry-run` to only read the script. |
| `./Scripts/check.sh --sleep-selftest` | Puts the Mac to sleep and wakes it after 40 seconds. Asks for your password. `--dry-run` works too. |
| `./Scripts/check.sh --storage-benchmark` | Measures how fast the event log is saved. |
| `python3 Scripts/measure-runtime.py --pid <pid> --seconds 600 --output <file>` | Measures CPU, memory and battery of the running app. |

GitHub runs the build and the first two tests for every push to `main` and every pull request.

`open -n build/Whereabouts.app --args --demo` starts the app with made-up data. It looks nothing up and changes nothing, so it can run next to your own copy. Add `setup` to see the first start. The pictures in the README come from `Branding/screenshots.sh`, and the icon and banner from `Branding/build.sh`. [DESIGN.md](DESIGN.md) describes the design.
