# Whereabouts

![Whereabouts: where does the internet think you are?](Branding/banner.webp)

Whereabouts is a free Mac app that shows which country websites think you're in. If that isn't a country you chose, it tells you. If you want, it also stops your internet.

It's made for people who use a VPN. When a VPN drops, your Mac usually stays online, and websites can see where you really are.

| Everything is fine | Something is wrong |
|---|---|
| <img src="Branding/screenshots/status.png" alt="The main window. A map shows Lisbon with a check mark, and it says: You appear to be in Portugal." width="380"> | <img src="Branding/screenshots/blocked-dark.png" alt="The main window in dark mode. It says: Your internet is stopped, because WireGuard puts you in the United States, which isn't on your list. The buttons are Go Online Anyway for 2 Minutes and Change Countries." width="380"> |

## How it works

1. Choose the countries you want to appear in.
2. Choose what happens if you appear anywhere else: a warning, or a warning and no internet.
3. Leave it running. It sits in the menu bar and checks every minute, and again when your network changes.

When Whereabouts stops your internet, it stays off until you decide what to do. The main window shows where you would appear and lets you choose: go online for two minutes to turn your VPN back on, or change your countries. Some VPNs can be reconnected right there. If you're still in the wrong place after two minutes, your internet stops again. Your home network and printer keep working the whole time.

| The first start | Settings |
|---|---|
| <img src="Branding/screenshots/setup.png" alt="The first start asks: Where should you appear to be? Portugal is already chosen. You can add countries from a list or by clicking the map." width="330"> | <img src="Branding/screenshots/settings-location.png" alt="Your Rule in Settings. It says: Stay in Portugal, the Netherlands, or Germany. If you slip, stop the internet and tell me. Below it is a map you can click." width="430"> |

## What else it can do

- Find other things that give you away, like your Mac's time zone, your Mac's name or the address a video call uses.
- Set your Mac's time zone, dates and currency to fit where you appear. Turn that off and you get your own back.
- Watch single websites. It can warn you when you open your bank and don't appear in the right country.
- Show on a map where you appeared lately.
- Show what would happen in another country, without changing anything.
- Pause for an hour when you turn your VPN off on purpose.

There's more under **Settings > Advanced**. Most people never need it.

## Install

You need a Mac with an Apple chip (M1 or newer) and macOS 14 or newer.

1. Download the `.dmg` file from the [latest release](https://github.com/doxigo/whereabouts/releases/latest).
2. Open it and drag Whereabouts into Applications.
3. Open Whereabouts. macOS may block it the first time, because Apple hasn't checked it. If you trust it, go to **System Settings > Privacy & Security** and click **Open Anyway**.

The app tells you when there's a new version, which you install the same way. You can also [check that your download is intact](RELEASING.md#verify-the-download).

## Good to know

- It only works while it's open. Turn on **Open at login** in **Settings > General**.
- It notices a problem after it happens. Until then, websites can see your real location. That usually takes seconds, but up to a minute if the VPN runs on your router. With **Strict mode** in **Settings > Advanced**, every network change stops the internet first, until a check says it's fine.
- Stopping the internet needs your Mac's password once, to set it up.
- If you're ever stuck offline, quit Whereabouts or restart your Mac.

## Privacy

There's no account and no tracking. Your settings and history stay on your Mac.

To find out where you appear, Whereabouts asks public services such as ipify.org and ipwho.is. They see your IP address, like every website you visit. It also asks GitHub once a day if there's a new version, which you can turn off. Here are [all the services it uses](TECHNICAL.md#services).

## Goes well with

- [Alibi](https://github.com/doxigo/alibi), a browser extension. It makes the time zone, language and location that websites see fit your VPN.
- [Git IP Guard](https://github.com/doxigo/git-ip-guard), for developers. It keeps git from connecting while you're in the wrong country.

## The menu bar icon

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Branding/screenshots/menubar-dark.png">
  <img alt="Three examples from the menu bar: a green arrow and an orange drop, each next to PT and the time at home, and a red cross next to the word Blocked" src="Branding/screenshots/menubar.png" width="494">
</picture>

| Icon | Meaning |
|---|---|
| Arrow | You appear where you should |
| Exclamation mark | You appear somewhere else |
| Drop | Something else gives you away |
| Cross | Your internet is stopped |
| Question mark | It can't tell where you appear |
| Empty, dashed line | You're offline |
| Empty, faded | It's checking |

## For developers

`./build.sh` builds the app. You only need Apple's Command Line Tools. [TECHNICAL.md](TECHNICAL.md) explains how the app works, how to test it and what other tools can read from it. [RELEASING.md](RELEASING.md) covers releases.

Found a problem? [Report it on GitHub](https://github.com/doxigo/whereabouts/issues/new).

## License

[GNU General Public License v3.0](LICENSE). The pictures on this page show made-up data.
