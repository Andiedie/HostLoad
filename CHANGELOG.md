# Changelog

[English](README.md) · [简体中文](README.zh-CN.md)

## 2.1.0 · 2026-12-15

- Sort the overview and menu bar independently. Both offer the same ten options and remember your choices after a restart.
- Choose a fixed order, display name, memory alerts, or memory and load alerts together. To see the busiest hosts first, sort by load or load per core over 1, 5 or 15 minutes.
- Hover over the selected rule to see how it works. Hosts with equal readings keep their fixed order. When sorting by load, hosts without a valid current reading appear last.

主机概览和菜单栏现在提供相同的十种排序方式，分别保存，重启后仍然生效。可以选「固定顺序」「主机名称」「内存压力优先」「内存压力或高负载优先」，也可以按 1、5、15 分钟负载或每核负载从高到低排列。将鼠标停在选项上可查看规则说明。按负载排序时，读数相同的主机沿用固定顺序，缺少有效读数的主机排在最后。

## [2.0.0](https://github.com/Andiedie/HostLoad/releases/tag/v2.0.0) · 2026-12-14

- Stack three host readings per menu bar column. Set short labels, drag hosts into order and preview your changes. The horizontal and icon-only layouts remain available.
- Click a host for per-core load, memory details and the last sample time. Retry one host without refreshing the others. Right-click the menu bar item for quick actions.
- Set up monitoring in four tabs. Test SSH connections and optionally start HostLoad when you log in to macOS.
- New installations start with this Mac alone. Upgrades keep the previous selection, menu style and sampling settings.
- Added MIT licensing, bilingual documentation, a macOS test workflow and checksums for downloads.

新版支持纵向菜单栏、主机简称和排序。概览可以逐台展开、刷新或重试。设置新增登录启动和 SSH 连接测试。首次只监控本机，升级保留已有配置。

## [1.4.0](https://github.com/Andiedie/HostLoad/releases/tag/v1.4.0) · 2026-12-01

First public release. Monitor local and remote macOS and Linux hosts, prioritize hosts by pressure, and take a one-shot terminal snapshot.
