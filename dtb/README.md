# NanoPi M1 Device Tree (DTB)

从运行中的 NanoPi M1（Allwinner H3, 主线内核 6.18.65-current-sunxi, Armbian trixie）提取的设备树，用于原生 Android / GloDroid 移植时的硬件描述参考。

## 文件说明

| 文件 | 来源 | 说明 |
|---|---|---|
| `boot_sun8i-h3-nanopi-m1.dtb` | `/boot/dtb-6.18.65-current-sunxi/sun8i-h3-nanopi-m1.dtb` | Armbian 镜像出厂自带的编译后 DTB（磁盘上的源文件） |
| `live_sun8i-h3-nanopi-m1.dtb` | `/sys/firmware/fdt` | **运行时生效的 DTB**——包含 bootloader/Armbian 应用的 fixup、`chosen/bootargs`、reserved-memory 等，是内核实际看到的硬件描述，移植时最有价值 |
| `sun8i-h3-nanopi-m1.dts` | `dtc -I dtb -O dts live_sun8i-h3-nanopi-m1.dtb` | live DTB 的反编译源码（可读），含完整节点：HDMI 显示管线、Mali-400 GPU、AXP209 PMIC、以太网 PHY 等 |
| `metadata.txt` | `/proc/device-tree/*`、`/proc/cmdline`、`/boot/armbianEnv.txt` | 内核版本、model、compatible、启动参数、Armbian 环境变量（cma=192M、disp_mode 等） |

## 关键硬件信息（来自 dts / metadata）

- **model**: `FriendlyArm NanoPi M1`
- **compatible**: `friendlyarm,nanopi-m1`, `allwinner,sun8i-h3`
- **内核**: `6.18.65-current-sunxi` armv7l
- **GPU**: `gpu@1c40000` — `allwinner,sun8i-h3-mali` / `arm,mali-400`（Mali-400 MP2，仅 GLES 2.0，无 Vulkan），带 `opp-table-gpu`
- **显示**: `mixer0-lcd0-hdmi` 管线：tcon0 (`lcd-controller@1c0c000`) → `hdmi@1ee0000` (`sun8i-h3-dw-hdmi`) → `hdmi-phy@1ef0000` → `hdmi-connector`；`sound_hdmi` (`sun8i-h3-hdmi-audio`)
- **cmdline 关键参数**: `cma=192M`、`video=HDMI-A-1:1920x1080@60`、`disp.screen0_output_mode=1920x1080p60`、`cgroup_enable=memory`
- **内存**: 板载 1GB DDR3（运行时约 965MB 可用）

## 提取命令（可复现）

```sh
# 磁盘出厂 dtb
cp /boot/dtb-$(uname -r)/sun8i-h3-nanopi-m1.dtb boot_sun8i-h3-nanopi-m1.dtb

# 运行时生效 dtb（含 bootloader fixup，推荐用于移植）
cp /sys/firmware/fdt live_sun8i-h3-nanopi-m1.dtb

# 反编译为可读 dts
dtc -I dtb -O dts live_sun8i-h3-nanopi-m1.dtb -o sun8i-h3-nanopi-m1.dts
```

> 注：`live` 与 `boot` 两个 dtb 大小不同（live 更大），因为运行时 dtb 包含了 U-Boot/Armbian 注入的 `chosen` 节点（bootargs）、内存检测结果等。移植时优先用 `live` 版本，因为它反映了硬件实际被识别的状态。
