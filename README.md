![极简TV EasyTV](docs/banner.webp)

[![English](https://img.shields.io/badge/Language-English-blueviolet?style=for-the-badge)](README-en.md)
[![简体中文](https://img.shields.io/badge/语言-简体中文-blueviolet?style=for-the-badge)](README.md)

# 极简TV

极简TV,一款轻量级，支持全平台及安卓电视大屏的IPTV播放器，简洁易用，欢迎下载体验！v3.0新增影视点播，直播与影视订阅统一管理，添加订阅后自动识别切换。频道与影视资源均来自用户自行添加的订阅源。

#### ⚠️破坏性变化
> 受限于使用的开发框架限制，从v3.0版本开始，安卓平台仅支持`Android 7.0`以上版本，iOS平台仅支持`iOS 15.6`以上版本，MacOS平台仅支持`macOS 12.0`以上版本,低于此版本请安装v2.9.9版本。 其他平台请自行尝试。
> 
> 由于v3.0版本的系统兼容性的改变，为了不对老版本进行覆盖，也为了区分旧版本，v3.0启用新的产品logo图，并且和旧版本可以共存。

#### 声明
> 本应用是一个 TV / 影视播放壳子，所有直播频道与影视内容均来自用户自行添加的订阅源，本应用不对第三方订阅源的可访问性与内容负责。

#### 功能

- [x] 全平台支持的IPTV/影视播放器
- [x] 增加对.m3u文件的解析支持
- [x] 增加对.txt文件的解析支持
- [x] 增加对Hghub-plugin的影视订阅协议支持
- [x] 支持切换字体和字体大小
- [x] 相同频道自动合并，自动分组
- [x] 支持数字换台
- [x] 支持[Basic认证](https://github.com/aiyakuaile/easy_tv_live?tab=readme-ov-file#User-Agent)
- [x] 支持添加本地文件为订阅源
- [x] 远程配置数据源
- [x] 支持自定义[User-Agent](https://github.com/aiyakuaile/easy_tv_live?tab=readme-ov-file#User-Agent)
- [x] 影视点播：插件订阅、分类/搜索/收藏/历史、选集/倍速/线路(v3.0新增)
- [x] AI助手 V仔（非TV端）：语音/文字对话找片、看直播、管订阅与设置

### AI助手 V仔

非TV端使用，悬浮窗入口，默认关闭，在设置「AI助手」中开启；可开启语音唤醒「你好V仔」，也可点悬浮窗后手动点麦克风说话或打字。

- 影视：在本地订阅源中多源搜索，卡片选播；本地没有时联网寻找公开影视订阅源临时搜索播放。支持热门推荐、换一波、收藏与续播。
- 直播：播放本地直播源的指定频道；本地没有直播源或没有该频道时，联网寻找公开直播源，检测合格后添加到订阅，切换到直播首页播放。
- 订阅：联网寻找影视订阅源候选，确认后添加；也可添加直播源、切换和刷新订阅。
- 应用操作：播放控制、打开应用页面、修改应用设置与远程配置。
- 模型自备：需自行填写模型 API Key。内置 OpenRouter、NVIDIA、DeepSeek、智谱 GLM（国内/国际）、MiniMax（国内/国际）、Kimi（国内/国际）、通义千问（国内/国际）和自定义接口，每家配置独立保存，模型可下拉选择或自定义填写。
- 语音识别：本地 Whisper（base/small，下载模型后离线识别）或阿里百炼实时流式识别（自备 API Key，模型下拉选择）。
- 语音播报：系统音色或 Edge TTS 神经音色。

### IPTV交互

⬆️上键：切换频道

⬇️下键：切换频道

⬅️左键：进入设置

➡️右键：进入线路切换

🆗ok键：确认操作、显示频道列表

### 非TV版交互
![image_4](https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/img_4.png)

### 影视交互
遵守主流的影视App的交互方式，请自行探索体验，同时为TV深度定制，TV观影新体验。

### 远程配置功能
>支持远程配置的字段，v2请前往[极简TV远程配置项 v2](https://aiyakuaile.github.io/tv-setting)页面进行设置，v3请前往[极简TV远程配置项 v3](https://aiyakuaile.github.io/tv-setting-v3)页面进行设置。
设置完成后，您可以点击页面下方的`下载数据`或者`复制Json`按钮。
> 
> 拿到Json数据后，您可以在Github或Gitee(码云)新建一个仓库，将Json数据上传到仓库后，获取到上传过文件的Raw链接。
>
> 在添加远程配置链接之前，请先在浏览器尝试，确定链接是可以正常请求和返回Json数据的。
>
> 之后在应用的设置页面，`远程配置`一栏中添加此链接。
>
> TV端可以通过扫码推送添加后，程序会自动应用配置。其他端粘贴链接后，点击`应用远程配置`按钮，即可完成。
> >直接修改Json数据是不会生效的，当需要覆盖应用的设置时，Json字段中的`dtaId`必须改变。如果你使用的是[极简TV远程配置项 v2](https://aiyakuaile.github.io/tv-setting)或[极简TV远程配置项 v3](https://aiyakuaile.github.io/tv-setting-v3)
来生成的Json数据的，则无需担心，程序会自动修改`dtaId`


### User-Agent
订阅源支持自定义User-Agent，程序会默认解析m3u文件中，如下格式的User-Agent设置
```
#UA-Hint: 请将 User-Agent 设置为 okHttp/Mod-1.0.0 ，否则无法观看
```
> 如果无法正常解析出User-Agent，请按照如何格式配置订阅源：
> ```
> https://xxxxxxxxxxxxx.m3u?ua=okHttp/Mod-1.0.0
> ```
> 如果订阅源已经有其他参数了，请按照如下格式添加：
> ```
> https://xxxxxxxxxxxxx.m3u?other=123&ua=okHttp/Mod-1.0.0
> ```
> 最后把修改后的订阅源添加到App中。应用解析到User-Agent后，会有一个toast提示，如：`User-Agent=okHttp/Mod-1.0.0`

### 自定义订阅源的显示标题
订阅源支持自定义显示标题，需要按照以下方式进行配置
 ```
 https://xxxxxxxxxxxxx.m3u?tl=自定义标题
  > 或者
 https://xxxxxxxxxxxxx.m3u?other=123&tl=自定义标题
 ```

### Basic认证
订阅源支持Basic认证请求，请求格式如下
```
https://username:password@xxxxxxxxx.m3u
例如：https://aiyakuaile:a123456@baidu.com/easy_tv_live/live.m3u
```
### 字体
支持切换的字体需要使用[easy_tv_font](https://github.com/aiyakuaile/easy_tv_font)这个项目,
您如果想要添加其他字体，请按照这个项目的提示进行操作。

> ios 支持15.6+以上版本，下载ipa后需要自行签名安装，例如：爱思助手,轻松签,巨魔等

> 如果添加的直播源是ipv6地址，请先确认您当前的网络是否可以正常访问ipv6地址
> [ipv6测试地址](https://v6t.ipip.net/)

## 预览
![image_1](https://raw.githubusercontent.com/aiyakuaile/easy_tv_live/main/img_1.jpg)


## 赞助
为了方便统计打赏名单，推荐使用微信扫一扫直接赞赏，感谢您的支持！

<img src="https://fastly.jsdelivr.net/gh/aiyakuaile/images/appreciate.png" alt="微信赞赏" width="300">


## 贡献

<a href="https://github.com/aiyakuaile/easy_tv_live/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=aiyakuaile/easy_tv_live" />
</a>

## Star History
<a href="https://trendshift.io/repositories/14718?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-14718" target="_blank" rel="noopener noreferrer">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/trendshift/repositories/14718/daily?language=Dart&amp;theme=dark"/>
    <img src="https://trendshift.io/api/badge/trendshift/repositories/14718/daily?language=Dart" alt="aiyakuaile%2Feasy_tv_live | Trendshift" width="250" height="55"/>
  </picture>
</a>

<a href="https://www.star-history.com/?repos=aiyakuaile%2Feasy_tv_live&type=date&legend=top-right">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=aiyakuaile/easy_tv_live&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=aiyakuaile/easy_tv_live&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=aiyakuaile/easy_tv_live&type=date&legend=top-left" />
 </picture>
</a>
