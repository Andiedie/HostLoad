# Using HostLoad

[Home](../README.md) · [简体中文](usage.zh-CN.md)

## Set up a host

On a new installation only this Mac is selected. Click the menu bar item and choose **设置 → 主机**. Check **监控本机** for local sampling. The list includes explicit SSH aliases from `~/.ssh/config` and supported `Include` files. Use **重新读取配置** after editing the files. If your alias is missing, add it manually with **添加并勾选**. You can also enter an address or `user@host`. Configure ports and jump hosts in SSH config.

Selecting a host starts sampling it. HostLoad uses the system SSH client, requires a trusted host key and needs authentication that works without a terminal prompt. It reuses a connection for later samples and pauses on sleep. The remote host runs system commands to collect metrics. No remote package or permanent service is required.

In **设置 → SSH**, select a monitored destination and choose **测试连接** to try one sample. Leave the agent socket blank for automatic discovery. The optional field accepts a socket path starting with `/` or `~/`. It is never a place to paste a private key or password.

## Read the menu bar

In **设置 → 菜单栏**, choose a load window and set **最多显示** to the number of hosts you want to see. The stacked layout shows up to three rows per column. A `+N` counts additional monitored hosts. Two horizontal layouts and an icon-only option are also available. Drag a row or use its arrows to move it. A short label changes the display only.

The bar shows average load divided by logical core count. Its midpoint is 1 per core and the bar fills at 2. The number alongside is the original load average. Load is a measure of work on the system and can exceed the core count. It does not give CPU utilization. Colors change at 0.7, 1 and 1.5 per core by default. Edit those three thresholds under **采样**. A change of at most 0.10 or 5% of the previous value, whichever is larger, counts as steady.

## Sort hosts

Choose the menu bar order under **设置 → 菜单栏 → 排序**. Click the menu bar reading and use the dropdown beside **主机概览** to sort all monitored hosts. Both dropdowns offer the same choices and save them independently. Changes take effect immediately. Hover over the selection for an explanation.

- **固定顺序** uses the list you arrange under **设置 → 菜单栏**. **主机名称** sorts by display name, including short labels.
- **内存压力优先** puts hosts with memory alerts first. **内存压力或高负载优先** also checks per-core load over the current display interval. Critical memory pressure or very high load comes first, followed by memory warnings or high load. Ties keep the fixed order.
- Pick a 1, 5 or 15 minute load to see the highest readings in that column first. To compare machines with different core counts, choose **每核负载** for the same interval. This divides load by the number of logical cores. The order updates with new samples. Ties keep the fixed order and hosts without a valid current reading come last.

## Inspect a reading

Click a row for platform, core count, last sample and per-core load. Hover over readings for details. Use the circular arrow to retry a single host. When a sample fails, previous readings stay visible in gray. A reading older than 1.5 sampling intervals is stale. At a 30-second interval, that means more than 45 seconds.

| Symbol | Memory status |
| --- | --- |
| ● | Normal |
| ▲ | macOS warning or Linux memory stalls at or above 10% |
| ◆ | Critical macOS memory pressure |
| ◌ | Unknown, waiting, stale or offline. Check the row for the reason. |

macOS reports the pressure level. Compressed memory shows the physical space used by the compressor. The swap-out rate needs consecutive samples, so a dash is expected at first or after a gap. Linux shows available and total memory. PSI is the percentage of time when at least one task stalled on memory, using the kernel’s `some avg60` figure. Systems without that metric show unknown pressure.

## Shortcuts

With the overview open, press **⌘R** to refresh the expanded host or all hosts if none is expanded. **⇧⌘R** always refreshes all. **⌘,** opens settings and **Esc** closes the overview. Right-click the menu bar item for **退出 HostLoad**.

## Troubleshooting

- **Offline**. Confirm that you can sign in to the same destination normally and that its host key matches your trusted record. Check the selected agent, network access and any macOS Local Network permission prompt. The default timeout is 8 seconds. Adjust it under **采样** for a slow connection. HostLoad spaces out retries after failures. Click the row’s arrow to try immediately.
- **Missing in the menu bar**. Check the display limit, priority and available space. Reopen the app or run `open -a HostLoad --args --settings` after quitting it. General changes apply immediately. Commit text fields with Return or by moving to another field.
- **Open at login**. Move the app to Applications first. Select **设置 → 菜单栏 → 开机启动**. If macOS asks for approval, click **打开登录项**. The checkbox follows the system setting. Turn it off here to unregister.

## Terminal snapshot

```sh
/Applications/HostLoad.app/Contents/MacOS/HostLoad --snapshot
```

Adjust the path if you installed the app elsewhere. This command samples the selected hosts once in their original selection order, prints the actual destinations, load averages and memory status, then exits. A failed host produces exit status 1. Remove hostnames, addresses and diagnostics before sharing output.
