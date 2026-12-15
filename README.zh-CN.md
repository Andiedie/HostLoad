<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>

<h1 align="center">
  <img src="docs/images/icon.png" width="76" alt=""><br>
  HostLoad
</h1>

<p align="center">在 Mac 菜单栏查看本机和多台远程主机的平均负载与内存压力。<br>HostLoad 通过 SSH 读取 macOS 和 Linux 的系统指标，远端无需另装软件。</p>

<p align="center">
  <a href="https://github.com/Andiedie/HostLoad/actions/workflows/ci.yml"><img alt="macOS CI" src="https://github.com/Andiedie/HostLoad/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Andiedie/HostLoad/commits/main/"><img alt="Last commit on main" src="https://img.shields.io/github/last-commit/Andiedie/HostLoad/main?label=updated&amp;color=276e78"></a>
  <a href="https://github.com/Andiedie/HostLoad/releases/latest"><img alt="Latest downloadable release" src="https://img.shields.io/github/v/release/Andiedie/HostLoad?label=zip&amp;color=286895"></a>
</p>

<p align="center"><a href="#安装"><strong>安装</strong></a> · <a href="#首次使用">首次使用</a> · <a href="#界面预览">界面预览</a> · <a href="https://github.com/Andiedie/HostLoad/issues">反馈问题</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img width="288" src="docs/images/menu.png" alt="菜单栏显示三台主机，另有三台可在概览中查看">
  </picture>
</p>

<p align="center">
  <img width="393" src="docs/images/overview.png" alt="六台主机按 1 分钟每核负载降序排列，Build 排在首位">
  <img width="326" src="docs/images/detail.png" alt="展开 Build 查看核心数、每核负载及 Linux 内存停顿占比">
</p>

<p align="center"><em>HostLoad 2.1.0 原生界面实拍，主机与读数均为模拟数据。</em></p>

**Build 的负载正在上升。** 它有 8 个逻辑核心，最近 1 分钟平均负载为 9.16，折合每核 1.15。箭头表示相对上一次采样的变化。展开这一行还能看到内存告警的原因。过去一分钟里，至少有一个任务因等待内存而停顿的时间占了 13.7%。

## 安装

1. 使用 Apple 芯片且系统为 macOS 13 或更高版本的 Mac，可在[发行页](https://github.com/Andiedie/HostLoad/releases/latest)下载 ZIP 和配套的 `.sha256` 文件。
2. 在下载目录运行 `shasum -a 256 -c HostLoad-2.1.0-arm64.zip.sha256`，确认显示 `OK` 后解压，将 `HostLoad.app` 移到「应用程序」。
3. 打开 HostLoad，在菜单栏查看读数。下载包使用本地签名，未经 Apple 公证。如果 macOS 阻止打开，请先阅读 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)。

**升级到 2.1.0** 时，先退出旧版，再替换应用。已有的主机选择、采样间隔和菜单栏样式都会保留。想用上图的布局，可在「设置 → 菜单栏 → 显示样式」选择「纵向紧凑」。

## 首次使用

- 新装后只监控本机，默认每 15 秒采样一次。在「设置 → 主机」勾选 `~/.ssh/config` 里的别名，或手动添加目标。请使用已经信任、可以通过 SSH 免交互登录的主机。
- 在「菜单栏」拖动排序、填写显示简称、切换负载周期或勾选「开机启动」。改简称不会改动 SSH 连接目标。监控六台、菜单栏只显示三台时，其余三台仍会采样。
- 点开菜单栏读数，在「主机概览」旁选择排序方式。要比较不同核心数的机器，可选「1 分钟每核负载 ↓」。菜单栏和概览提供相同的十种选项，各自保存。
- 点一行展开详情，点行末圆箭头只刷新该主机。右键点菜单栏读数，可以打开设置、刷新全部或退出。

[使用与排查指南](docs/usage.zh-CN.md)介绍了快捷键、内存指标、连接问题和 `--snapshot` 命令。

## 界面预览

<details>
<summary>macOS 内存与离线主机</summary>

<p align="center">
  <img width="368" src="docs/images/local.png" alt="Mac 的压缩器占用与换出速率">
  <img width="368" src="docs/images/offline.png" alt="超时后保留的上次读数与重试按钮">
</p>

</details>

<details>
<summary>菜单栏预览、显示简称与主机选择</summary>

<p align="center">
  <img width="368" src="docs/images/settings.png" alt="菜单栏样式、开机启动和自定义顺序">
  <img width="368" src="docs/images/hosts.png" alt="搜索 SSH 别名或手动添加主机">
</p>

</details>

<details>
<summary>采样与 SSH 设置</summary>

<p align="center">
  <img width="368" src="docs/images/sampling.png" alt="采样间隔、超时和颜色阈值">
  <img width="368" src="docs/images/ssh.png" alt="SSH 认证代理与测试连接">
</p>

</details>

## 从源码构建

在 Mac 上安装 Xcode 或命令行工具后，运行以下命令。

```sh
git clone https://github.com/Andiedie/HostLoad.git
cd HostLoad
sh build.sh
open build/HostLoad.app
```

运行 `sh scripts/check.sh` 可执行测试并构建签名应用。

[更新日志](CHANGELOG.md) · [参与贡献](CONTRIBUTING.md) · [反馈问题](https://github.com/Andiedie/HostLoad/issues/new/choose) · [MIT](LICENSE) · [致谢](NOTICE.md)
