# WCDuoStyle

WCDuoStyle 是适用于 iOS 微信的越狱插件。iOS 26 及以上使用系统原生液态玻璃，较早的系统使用仿液态样式。插件还调整了搜索、导航、底栏和安全区的显示。当前版本以微信 8.0.81 为开发基线。

## 安装

从 [Releases](https://github.com/5hux1n/WCDuoStyle/releases) 下载与你的越狱环境对应的 `.deb`，用包管理器安装后重启微信。已有相同插件时直接升级对应的包。

| 环境 | 安装包后缀 |
| --- | --- |
| RootHide | `_roothide.deb` |
| Rootless | `_rootless.deb` |
| Rootful | `_rootful.deb` |

## 底栏设置

安装后，在「插件收纳 → WCDuoStyle」打开设置页。支持隐藏底栏标题，以及分别修改微信、通讯录、发现和我的标题。名称留空恢复微信原有名称，隐藏标题后图标垂直居中。

开启「隐藏发现页」后，底栏显示微信、通讯录和我，三个入口重新排列。重新开启发现入口时会恢复原有布局。设置保存后即时刷新，配置使用 WCDuoStyle 独立偏好域。以上控制覆盖微信 8.0.81 的新版液态底栏及旧版仿液态底栏，其他微信版本会校验原生接口是否可用。

## 构建

需要 macOS、Xcode 和 Theos。RootHide 使用支持 RootHide 的 Theos。默认查找 `~/theos` 和 `~/theos-roothide`，可用 `WCD_THEOS` 和 `WCD_THEOS_ROOTHIDE` 指定安装路径。

```sh
WCD_OBFUSCATE=0 ./scripts/build-local.sh rootless
```

可传入 `roothide`、`rootless` 或 `rootful`，也可省略参数以构建三种包。产物输出到 `dist/<版本>/`。混淆构建需要兼容的 LLVM 和 Hikari 插件，可通过 `WCD_HIKARI_CLANG` 和 `WCD_HIKARI_PLUGIN` 指定路径。

## 许可证

[MIT](LICENSE)
