# Contributing to HostLoad

[English](README.md) · [简体中文](README.zh-CN.md)

Check [open issues](https://github.com/Andiedie/HostLoad/issues) before filing a report. Include the HostLoad and macOS versions, architecture, local or remote platform, steps to reproduce and the result you expected. Use fictional labels. Omit usernames, hosts, IP addresses, SSH configuration, keys, agent paths, terminal snapshots and unredacted errors.

请先查阅已有问题。提交反馈时写明应用和系统版本、主机类型、操作步骤及预期结果。请使用虚构主机名，不要上传真实连接信息、密钥、配置或未处理的截图。

## Development

Use macOS with an up-to-date Swift toolchain and the macOS SDK. Keep the deployment target at macOS 13. The app uses Swift and AppKit with no external package dependencies.

```sh
sh scripts/check.sh
open build/HostLoad.app
```

The checks cover scheduling, collector fixtures and a reserved `.invalid` hostname, preferences, offscreen controls, long lists, and successive local samples through the real monitor. No configured remote hosts are required. Opening the application itself uses your saved preferences. Quit the installed copy before running the development build.

For a UI change, test both appearances with the menu bar and overview attached to a screen. Check keyboard actions, focus changes, scrolling and upgrade behavior. Use generated readings in public screenshots. Include a focused regression test and update both guides if the behavior changes.

## Release checklist

1. Update the version and build number in `Resources/Info.plist`, both READMEs and the changelog. Run `sh scripts/check.sh` and review the exact files to publish.
2. From a clean commit on the target Mac, run `sh scripts/package.sh`. It builds a Git archive of `HEAD`, signs the app locally, checks the extracted bundle and writes a ZIP plus SHA-256 file under `dist/`.
3. Match the tag to the tested commit, confirm macOS CI succeeded and attach both files. Download the release again, check the checksum, verify the signature and compare the executable against the tested build.
