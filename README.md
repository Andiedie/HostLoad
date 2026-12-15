<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

<h1 align="center">
  <img src="docs/images/icon.png" width="76" alt=""><br>
  HostLoad
</h1>

<p align="center">See load averages and memory pressure for your Mac and remote hosts in the menu bar.<br>HostLoad reads macOS and Linux metrics over SSH. There’s nothing to install on the remote machines.</p>

<p align="center">
  <a href="https://github.com/Andiedie/HostLoad/actions/workflows/ci.yml"><img alt="macOS CI" src="https://github.com/Andiedie/HostLoad/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Andiedie/HostLoad/commits/main/"><img alt="Last commit on main" src="https://img.shields.io/github/last-commit/Andiedie/HostLoad/main?label=updated&amp;color=276e78"></a>
  <a href="https://github.com/Andiedie/HostLoad/releases/latest"><img alt="Latest downloadable release" src="https://img.shields.io/github/v/release/Andiedie/HostLoad?label=zip&amp;color=286895"></a>
</p>

<p align="center"><a href="#install"><strong>Install</strong></a> · <a href="#first-run">First run</a> · <a href="#screenshots">Screenshots</a> · <a href="https://github.com/Andiedie/HostLoad/issues">Issues</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img width="288" src="docs/images/menu.png" alt="Three lines of menu bar readings, with three more hosts in the popover">
  </picture>
</p>

<p align="center">
  <img width="393" src="docs/images/overview.png" alt="Six hosts sorted by one-minute load per core, with Build first">
  <img width="326" src="docs/images/detail.png" alt="Build expanded to show eight cores, per-core load and Linux memory stalls">
</p>

<p align="center"><em>HostLoad 2.1.0 on macOS with simulated hosts and readings. The interface is in Simplified Chinese.</em></p>

**Build is getting busier.** Its one-minute load is 9.16 across eight logical cores, or 1.15 per core. The arrow compares it with the previous sample. Click the row to see why the memory warning appeared. Over the last minute, at least one task was waiting for memory 13.7% of the time.

## Install

1. On an Apple silicon Mac running macOS 13 or later, download the ZIP and its `.sha256` file from [Releases](https://github.com/Andiedie/HostLoad/releases/latest).
2. In the download folder, run `shasum -a 256 -c HostLoad-2.1.0-arm64.zip.sha256`. Look for `OK`, unzip the archive and move `HostLoad.app` to Applications.
3. Open HostLoad and look in the menu bar. The download has an ad hoc signature and is not notarized by Apple. If macOS blocks it, read [Apple’s guidance](https://support.apple.com/en-us/102445) before proceeding.

**Upgrading to 2.1.0?** Quit the old app before replacing it. HostLoad keeps your selected hosts, interval and menu style. To switch to the layout pictured above, choose **设置 → 菜单栏 → 显示样式 → 纵向紧凑**.

## First run

- A new installation monitors this Mac every 15 seconds. In **设置 → 主机** (Hosts), select an alias from `~/.ssh/config` or add a destination manually. Use a host you already trust and can reach without an interactive SSH prompt.
- Open **菜单栏** (Menu bar) to drag hosts into order, edit short labels, select a time window or enable **开机启动** (Open at login). A label leaves the SSH destination unchanged. The menu can show three hosts while all six continue sampling.
- Click the menu bar reading and choose a sort order beside **主机概览** (Overview). To compare machines with different core counts, try **1 分钟每核负载 ↓** (one-minute load per core, highest first). The menu bar and overview share ten options and save their selections independently.
- Click a row to expand it. Click the circular arrow at the right to refresh only that machine. Right-click the menu bar item for settings, refresh all or quit.

[Read the guide](docs/usage.md) for shortcuts, memory metrics, connection troubleshooting and the `--snapshot` command.

## Screenshots

<details>
<summary>macOS memory and offline hosts</summary>

<p align="center">
  <img width="368" src="docs/images/local.png" alt="Compressed memory and swap-out rate on a Mac">
  <img width="368" src="docs/images/offline.png" alt="Last known values and a retry button after a timeout">
</p>

</details>

<details>
<summary>Menu preview, display names and host selection</summary>

<p align="center">
  <img width="368" src="docs/images/settings.png" alt="Menu style, login item and custom order">
  <img width="368" src="docs/images/hosts.png" alt="Search for SSH aliases or enter a host">
</p>

</details>

<details>
<summary>Sampling and SSH settings</summary>

<p align="center">
  <img width="368" src="docs/images/sampling.png" alt="Interval, timeout and color thresholds">
  <img width="368" src="docs/images/ssh.png" alt="SSH agent and connection test">
</p>

</details>

## Build from source

Install Xcode or its Command Line Tools on macOS, then run the following commands.

```sh
git clone https://github.com/Andiedie/HostLoad.git
cd HostLoad
sh build.sh
open build/HostLoad.app
```

Run `sh scripts/check.sh` for the test suite and a signed build.

[Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Report an issue](https://github.com/Andiedie/HostLoad/issues/new/choose) · [MIT](LICENSE) · [Acknowledgments](NOTICE.md)
