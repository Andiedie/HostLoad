# HostLoad

HostLoad 是一个用 Swift 和 AppKit 编写的 macOS 菜单栏应用。在一处查看本机和多台 SSH 主机的 1、5、15 分钟平均负载，以及每台机器的内存压力。远端支持 macOS 和 Linux，通过系统自带的命令采样。

## 安装与使用

1. 在 [Releases](https://github.com/Andiedie/HostLoad/releases/latest) 下载适用于 Apple Silicon 的 ZIP，解压后将 `HostLoad.app` 移到「应用程序」。预编译包支持 macOS 13 及以上，使用 ad hoc 签名。
2. 打开 HostLoad，点击菜单栏读数，再点设置。到「主机」勾选本机、`~/.ssh/config` 中的主机别名，或手动添加目标。远端需要已信任的主机密钥，以及可供 SSH 非交互登录的密钥或 SSH Agent。
3. 在「显示」设置菜单栏的主机台数、是否显示隐藏数量 `+N`，以及固定顺序或压力优先。「采样」可调整刷新间隔，默认为 15 秒。

负载数字的颜色取决于平均负载除以逻辑核心数，箭头表示同一周期的负载较上一次采样上升、平稳或下降。将指针停在数字或内存符号上可以查看判断依据。展开面板可查看全部主机。

macOS 的内存状态来自系统报告的压力等级，并附有压缩器占用和换出速率。Linux 使用内存 PSI `some avg60` 衡量至少一个任务因内存压力停顿的时间占比，HostLoad 在达到 10% 时提示吃紧。

## 命令行快照

下面的命令会按应用里勾选的主机采样一次，将结果写到终端后退出。

```sh
/Applications/HostLoad.app/Contents/MacOS/HostLoad --snapshot
```

## 从源码构建

在装有 Xcode Command Line Tools 的 Mac 上运行以下命令。构建产物位于 `build/HostLoad.app`。

```sh
git clone https://github.com/Andiedie/HostLoad.git
cd HostLoad
./build.sh
open build/HostLoad.app
```
