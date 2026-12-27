![极简TV EasyTV](docs/banner.webp)

[![English](https://img.shields.io/badge/Language-English-blueviolet?style=for-the-badge)](README-en.md)
[![简体中文](https://img.shields.io/badge/语言-简体中文-blueviolet?style=for-the-badge)](README.md)

# EasyTV

EasyTV is a lightweight IPTV player for all platforms, including Android TV big screens. Simple and easy to use — download it and give it a try! v3.0 adds video on demand: live and VOD subscriptions are managed in one place, and the app detects the type and switches automatically when you add a subscription. Channels and videos all come from subscriptions you add yourself.

#### ⚠️ Breaking Changes
> Due to framework limitations, starting with v3.0 the Android version requires `Android 7.0` or later, the iOS version requires `iOS 15.6` or later, and the macOS version requires `macOS 12.0` or later. On older systems, please install v2.9.9. Other platforms: please try it yourself.
>
> Because of this compatibility change, v3.0 uses a new logo so it does not overwrite older versions, and it can coexist with them.

#### Disclaimer
> This app is a TV / video player shell. All live channels and video content come from subscriptions added by the user. This app is not responsible for the availability or content of third-party subscription sources.

#### Features

- [x] Cross-platform IPTV player
- [x] Parses .m3u files
- [x] Parses .txt files
- [x] Switchable fonts and font sizes
- [x] Duplicate channels merged and grouped automatically
- [x] Channel switching by number keys
- [x] [Basic authentication](https://github.com/aiyakuaile/easy_tv_live/blob/main/README-en.md#basic-authentication) for subscription requests (new in v2.9.1)
- [x] Local files as subscription sources (new in v2.9.5)
- [x] Remote configuration (new in v2.9.6)
- [x] Custom [User-Agent](https://github.com/aiyakuaile/easy_tv_live/blob/main/README-en.md#user-agent) (new in v2.9.7)
- [x] Video on demand: plugin subscriptions, categories / search / favorites / history, episodes / speed / lines (new in v3.0)
- [x] Phone assist: scan a QR code with your phone to push content, add subscriptions, apply remote config, and type search queries for the TV (new in v3.0)
- [x] Theme colors and TV focus sounds (new in v3.0)
- [x] AI assistant V仔 (non-TV): voice/text chat to find videos, watch live TV, and manage subscriptions and settings

### AI Assistant V仔

Available on non-TV devices through a floating-window entry. It is off by default; enable it under Settings → AI Assistant. Optional voice wake-up with “你好V仔”, or tap the floating window and then tap the microphone to speak, or type instead.

- Videos: searches across local subscription sources and shows cards to pick from; if nothing is found locally, it looks for public video subscription sources online and searches them temporarily. Hot recommendations, another batch, favorites, and continue watching are supported.
- Live TV: plays a named channel from local live sources; if there is no local live source or the channel is missing, it finds public live sources online, adds the ones that pass checks to subscriptions, switches to the live home, and plays the channel.
- Subscriptions: finds video subscription candidates online for you to confirm and add; can also add live sources, switch subscriptions, and refresh them.
- App actions: playback control, opening app pages, and changing app settings and remote configuration.
- Bring your own model: you provide the model API key. Built-in providers are OpenRouter, NVIDIA, DeepSeek, Zhipu GLM (China/International), MiniMax (China/International), Kimi (China/International), Qwen (China/International), and a custom endpoint. Each provider's settings are saved separately; models can be picked from a dropdown or entered manually.
- Speech recognition: local Whisper (base/small, offline after downloading the model) or Alibaba Bailian realtime streaming recognition (your own API key, model selectable from a dropdown).
- Speech output: system voice or Edge TTS neural voices.

### TV Controls

⬆️ Up: previous channel

⬇️ Down: next channel

⬅️ Left: open settings

➡️ Right: switch line

🆗 OK: confirm / show channel list

### Non-TV Controls
![image_4](https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/img_4.png)

### Remote Configuration
> Fields that support remote configuration can be set on the [EasyTV Remote Configuration v2](https://aiyakuaile.github.io/tv-setting) page for v2, or the [EasyTV Remote Configuration v3](https://aiyakuaile.github.io/tv-setting-v3) page for v3. When you are done, click the `Download Data` or `Copy JSON` button at the bottom of the page.
>
> With the JSON data in hand, create a repository on GitHub or Gitee, upload the JSON file, and get the raw link to the uploaded file.
>
> Before adding the remote configuration link, open it in a browser first to make sure it loads and returns JSON data correctly.
>
> Then add the link under `Remote Configuration` in the app's settings.
>
> On TV, push the link by scanning the QR code and the app applies the configuration automatically. On other platforms, paste the link and tap `Apply Remote Configuration`.
> > Editing the JSON directly does not take effect: to override the app's settings, the `dtaId` field in the JSON must change. If you generate the JSON with the [EasyTV Remote Configuration v2](https://aiyakuaile.github.io/tv-setting) or [EasyTV Remote Configuration v3](https://aiyakuaile.github.io/tv-setting-v3) page, this is handled for you — the page updates `dtaId` automatically.


### User-Agent
Subscriptions support a custom User-Agent. The app parses User-Agent settings in m3u files in the following format by default:
```
#UA-Hint: 请将 User-Agent 设置为 okHttp/Mod-1.0.0 ，否则无法观看
```
> If the User-Agent cannot be parsed, configure the subscription like this:
> ```
> https://xxxxxxxxxxxxx.m3u?ua=okHttp/Mod-1.0.0
> ```
> If the subscription already has other parameters, add it like this:
> ```
> https://xxxxxxxxxxxxx.m3u?other=123&ua=okHttp/Mod-1.0.0
> ```
> Then add the modified subscription to the app. Once the app parses the User-Agent, it shows a toast such as `User-Agent=okHttp/Mod-1.0.0`.

### Custom Subscription Title
Subscriptions support a custom display title, configured like this:
 ```
 https://xxxxxxxxxxxxx.m3u?tl=Custom Title
  > or
 https://xxxxxxxxxxxxx.m3u?other=123&tl=Custom Title
 ```

### Basic Authentication
Subscriptions support Basic authentication requests, in this format:
```
https://username:password@xxxxxxxxx.m3u
Example: https://aiyakuaile:a123456@baidu.com/easy_tv_live/live.m3u
```
### Fonts
Switchable fonts are provided through the [easy_tv_font](https://github.com/aiyakuaile/easy_tv_font) project. To add more fonts, follow the instructions in that project.

> iOS 15.6+ is supported. After downloading the IPA, sign and install it yourself with a signing tool.

> If a live source uses an IPv6 address, first make sure your network can reach IPv6 addresses.
> [IPv6 test](https://v6t.ipip.net/)

## Preview

![image_2](https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/img_2.jpeg)

![image_1](https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/img_1.jpeg) | ![image_3](https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/img_3.jpeg)
---|---


## Sponsorship
To make it easier to keep track of sponsors, WeChat Pay tips via QR code are recommended. Thank you for your support!

<img src="https://fastly.jsdelivr.net/gh/aiyakuaile/images/appreciate.png" alt="WeChat tip" width="300">


## Contributors

<a href="https://github.com/aiyakuaile/easy_tv_live/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=aiyakuaile/easy_tv_live" />
</a>

## Star History
<picture>
  <source
    media="(prefers-color-scheme: dark)"
    srcset="
      https://api.star-history.com/svg?repos=aiyakuaile/easy_tv_live&type=Date&theme=dark
    "
  />
  <source
    media="(prefers-color-scheme: light)"
    srcset="
      https://api.star-history.com/svg?repos=aiyakuaile/easy_tv_live&type=Date
    "
  />
  <img
    alt="Star History Chart"
    src="https://api.star-history.com/svg?repos=aiyakuaile/easy_tv_live&type=Date"
  />
</picture>
