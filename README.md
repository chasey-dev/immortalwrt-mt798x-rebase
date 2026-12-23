# ImmortalWrt - MT798x

```
This repository is worked on ImmortalWrt with MTK OpenWrt Feeds patches imported.
```

## Commit Cutoff Revisions

### ImmortalWrt: [8ad73ba](https://github.com/immortalwrt/immortalwrt/commit/8ad73ba681cad9344e94cd4ca2093d681fe28471)

```
projectsmirrors: drop dead kernel mirror

Signed-off-by: Tianling Shen <cnsztl@immortalwrt.org>
(cherry picked from commit 6e4641e185d08dc48298c32157fbcb12aa831d08)
```

### MTK OpenWrt Feeds: [fed7034](https://github.com/mediatek/mtk-openwrt-feeds/commit/fed7034f0330ac62f9777396f0dd14e4bbca7ce8)

```
[kernel-6.12][common][mmc][Add emmc support for mt7986]

[Description]
Add emmc support for mt7986 on OpenWrt25.12 kernel-6.12.
1) Add mt7986 emmc dtso
2) Add dtso compile option in filogic.mk

[Info to Customer]
N/A

Change-Id: I91cb3d72b4c7f19e3e94f0daea5f5a9bce3f6796
```

### l1parser: [081bb31](https://github.com/chasey-dev/l1parser/commit/081bb31211efc74594d25bfd1bb5811f3408a205)

```
feat(ucode): add get all device map support
```
## About External Devices HNAT
> [!WARNING]
> Current HNAT support for external devices is basic and lack of complete test for various types. Please use with caution.

> [!IMPORTANT]
> Please keep interface `rxppd` in your bridge device (e.g. `br-lan`) while using external device HNAT.

### Support Matrix:
|               |  Ext as WAN   | Ext as LAN                |
|   :----:      |   :----:      | :----:                    |
|  **Ethernet** |      ✔️       |   ❌                     |
| **AP/ApCli**  |      ✔️       |   ⚠️(**Untested**)       |

## Acknowledgements
HNAT support for external devices is adapted from [Padavanonly's repo](https://github.com/padavanonly/immortalwrt-mt798x-6.6). 