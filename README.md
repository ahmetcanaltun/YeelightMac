![YeelightMac — Your lights, right in the menu bar. A Monitor Light Bar Pro with brightness, white temperature, backlight and favourite scenes.](docs/images/yeelightmac.png)

<p align="center">
  <a href="#will-it-work-with-my-light">Compatibility</a> &nbsp; · &nbsp;
  <a href="#get-yeelightmac">Get YeelightMac</a> &nbsp; · &nbsp;
  <a href="#connect-your-light">First connection</a> &nbsp; · &nbsp;
  <a href="#keyboard-shortcuts">Shortcuts</a>
</p>

Dim your desk light without leaving a call. Switch to a warm reading scene when the workday ends. Let the wall behind your monitor pick up the colours of a film.

**YeelightMac** controls compatible Yeelight lights directly over your local network. It runs on macOS 26 or later, speaks English and Turkish, and needs no account or cloud connection to control your lights.

## One click from whatever you’re doing

**Keep your favourites close.** Open the menu bar panel to switch lights, adjust brightness or change the warmth of the white light. Star your favourite scenes and effects in the main window. The first four appear in the menu bar panel.

**Light the desk and the wall separately.** On the Monitor Light Bar Pro, keep the light on your keyboard steady while you change the backlight. Choose one colour for the whole bar or set the left, centre and right sections individually.

**Match the screen.** YeelightMac samples the upper half of your main display and sends colours to your light. Adjust saturation and brightness response, or pick one of eight animated effects on lights that support live effects.

**Let the light follow your day.** Choose when you want cool daylight and when you prefer a warmer glow. YeelightMac adjusts the white temperature gradually between the two. You can also have your light switch off when your Mac sleeps and restore it when your Mac wakes.

## Will it work with my light?

You’ll need a Yeelight with **LAN Control** available and enabled. YeelightMac remembers multiple lights and controls one at a time.

| Tested hardware | What you can control |
| --- | --- |
| Monitor Light Bar Pro (`lamp15`) | White desk light, separate backlight and three colour zones |
| Yeelight colour bulb (`colore`) | Power, brightness, white temperature and colour |

Other LAN-enabled models may work. Available controls depend on the model and firmware.

## Get YeelightMac

YeelightMac is available from source. There’s no signed DMG yet. You can [check releases on GitHub](https://github.com/ahmetcanaltun/YeelightMac/releases).

<details>
<summary><strong>Build and run on your Mac</strong></summary>

Install Xcode with the macOS 26 SDK or later, and [Tuist](https://tuist.dev/). In a new folder, run:

```sh
git clone https://github.com/ahmetcanaltun/YeelightKit.git
git clone https://github.com/ahmetcanaltun/YeelightMac.git
cd YeelightMac
TUIST_DEVELOPMENT_TEAM="" tuist generate --no-open
./scripts/dev.sh build && ./scripts/dev.sh run
```

Keep both folders side by side. This local build uses ad hoc signing. The desktop widget needs a matching signed App Group and the app running in the background.

</details>

## Connect your light

1. Enable **LAN Control** for the light in the Yeelight mobile app.
2. Put your Mac and light on the same local network. Allow **Local Network** access when macOS asks.
3. Open **Devices** and select your light. If it doesn’t appear, try **Rescan** or add its IP address.

Screen matching needs **Screen Recording** permission. The app processes screen colours on your Mac. Global shortcuts need **Accessibility** permission to work while another app is active. Both features are optional.

## Keyboard shortcuts

Turn on global shortcuts in **Settings** (`⌘ ,`).

| Action | Keys |
| --- | --- |
| Switch the main light on or off | ⌃ ⌥ ⌘ L |
| Raise or lower brightness by 10 percentage points | ⌃ ⌥ ⌘ ↑ / ↓ |
| Replay the last live effect | ⌃ ⌥ ⌘ E |

---

Made by [Ahmet Altun](https://github.com/ahmetcanaltun) with [YeelightKit](https://github.com/ahmetcanaltun/YeelightKit). YeelightMac is an independent app and is not affiliated with Yeelight.
