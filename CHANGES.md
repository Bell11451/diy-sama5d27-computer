# DIY SAMA5D27 Bring-Up 变更记录

日期：2026-10-18

## 1. 使用的版本

| 组件 | 版本 | 目录 |
|---|---|---|
| Linux | 7.2.11 主线 | `src/linux-7.2.11` |
| U-Boot | 2026.10 主线 | `src/u-boot-2026.10` |
| at91bootstrap | 4.0.13 | `src/at91bootstrap-4.0.13` |
| Buildroot | 2026.08 | `src/buildroot-2026.08` |
| 交叉编译 | Ubuntu `arm-linux-gnueabihf-gcc` 15.2.0 | 内核/U-Boot/at91bootstrap |
| rootfs 工具链 | Bootlin ARMv7 EABIHF glibc stable | Buildroot external toolchain |

## 2. 新增的板级文件

```
board/diy-sama5d27/
├── dts/at91-sama5d27_diy.dts                  # Linux 设备树
├── linux/diy_sama5d27_defconfig               # Linux defconfig
├── linux/0001-mmc-disk-activity-led.patch     # MMC 硬盘灯补丁（说明用）
├── uboot/at91-sama5d27_diy.dts                # U-Boot 设备树
├── uboot/sama5d27_diy_mmc1_defconfig          # U-Boot defconfig
├── buildroot/diy_sama5d27_defconfig           # Buildroot defconfig
└── rootfs-overlay/
    ├── etc/network/interfaces                 # eth0 DHCP
    ├── etc/init.d/S00expand                   # 首次启动自动扩容 SD 卡
    ├── etc/init.d/S99leds                     # 启动完成后关 BOOT 灯
    └── root/
        ├── flash-qspi.sh                      # 板上写 QSPI bootloader
        └── disable-sd-boot.sh                 # 改名 BOOT.BIN，切 QSPI 启动
```

辅助脚本：

```
scripts/install-board-files.sh   # 把 board/ 下的文件装进 kernel/U-Boot/Buildroot 源码树
scripts/build-all.sh             # 一键编译全部组件并生成 SD 镜像
scripts/make-sdcard.sh           # 重新组装 SD 镜像
```

## 3. Linux 内核改动

### 3.1 新增板级 DTS

`arch/arm/boot/dts/microchip/at91-sama5d27_diy.dts`

关键内容：

- `model = "DIY SAMA5D27 Board"`
- `compatible = "diy,sama5d27-board", "atmel,sama5d27", "atmel,sama5d2", "atmel,sama5"`
- `memory@20000000` 改为 **128 MiB**（覆盖 `sama5d2.dtsi` 的 512 MiB 默认值）
- 24 MHz 主晶振、32.768 kHz RTC 晶振
- `serial0 = &uart1`，`mmc1 = &sdmmc1`，控制台 `ttyS0`，root `mmcblk1p2`
- 以太网：
  - GMAC 在 **PC10–PC19**
  - `phy-mode = "rmii"`
  - PHY 地址 **0**（实测，不是 7）
  - PHY IRQ **PD31**
  - PHY RST# **PB23**，用 `gpio-hog` 保持高电平（避免 PHY 驱动 reset 时重新采样 PHYAD）
  - `local-mac-address = [02 00 00 00 00 01]`
- QSPI1：**PB5–PB10**，W25Q128，4-bit，66 MHz，7 个分区
- SDMMC1：**PA18–PA22 / PA28 / PA30**，4-bit，`no-1-8-v`，`max-frequency = 25000000`
- USB：`usb0`（device）关闭；`usb1`（OHCI）/`usb2`（EHCI）打开，`num-ports = <2>`
- UART1：**PD2/PD3**，115200，DMA
- watchdog：`atmel,sama5d4-wdt`
- TCB 定时器：补了 `timer@0` / `timer@1` 子节点（`atmel,tcb-timer`），否则内核找不到 clocksource 会卡死
- LED：
  - `beat` = PA12，`heartbeat`
  - `boot` = PA13，`default-state = "on"`，`S99leds` 启动后关掉
  - `act` = PA14，`disk-activity`（SD 卡读写闪烁）

### 3.2 新增 defconfig

`arch/arm/configs/diy_sama5d27_defconfig`

在 `sama5_defconfig` 基础上增加/确认：

```
CONFIG_DEBUG_LL=y
CONFIG_DEBUG_AT91_SAMA5D2_UART1=y
CONFIG_EARLY_PRINTK=y
CONFIG_LEDS_TRIGGER_DISK=y
CONFIG_LEDS_TRIGGER_HEARTBEAT=y
```

`CONFIG_HID_GENERIC` 为默认 y；NFS root 所需的 `CONFIG_ROOT_NFS`、`CONFIG_IP_PNP`、`CONFIG_IP_PNP_DHCP` 已经启用。

### 3.3 本地内核补丁

1. `drivers/leds/trigger/Kconfig`

```
config LEDS_TRIGGER_DISK
-       depends on ATA
+       depends on ATA || MMC
```

2. `drivers/mmc/core/block.c`

- 增加 `#include <linux/leds.h>`
- 在 `mmc_blk_mq_issue_rq()` 的 read/write 路径调用：

```c
if (req_op(req) == REQ_OP_READ || req_op(req) == REQ_OP_WRITE)
    ledtrig_disk_activity(req_op(req) == REQ_OP_WRITE);
```

这样 SD 卡读写会触发 `disk-activity` LED，行为类似硬盘灯。补丁说明保存在
`board/diy-sama5d27/linux/0001-mmc-disk-activity-led.patch`。

## 4. U-Boot 改动

新增：

- `arch/arm/dts/at91-sama5d27_diy.dts`
- `configs/sama5d27_diy_mmc1_defconfig`
- `arch/arm/dts/Makefile` 增加 `at91-sama5d27_diy.dtb`

U-Boot DTS 关键点：

- `memory {}`（**不要带 unit address**；U-Boot `fdtdec_setup_mem_size_base()` 精确查找 `/memory`）
- `aliases { serial0 = &uart1; mmc1 = &sdmmc1; }`
- SDMMC1、UART1、QSPI1、MACB、pinctrl
- PHY 地址 0
- PB23 也用 gpio-hog 保持高电平

U-Boot defconfig 关键点：

```
CONFIG_DEFAULT_DEVICE_TREE="at91-sama5d27_diy"
CONFIG_BOOTARGS="console=ttyS0,115200 earlyprintk root=/dev/mmcblk1p2 rw rootwait"
CONFIG_BOOTCOMMAND="fatload mmc 1 0x22000000 at91-sama5d27_diy.dtb; fatload mmc 1 0x23000000 zImage; bootz 0x23000000 - 0x22000000"
CONFIG_SPI_FLASH_WINBOND=y
CONFIG_CMD_MII=y
# CONFIG_NET_RANDOM_ETHADDR is not set
```

同时去掉了本板没有的外设：I2C EEPROM、W1、LCD/VIDEO、USB gadget 等，减小 U-Boot 体积。

## 5. at91bootstrap

没有修改源码，直接使用上游配置：

- SD 启动：`sama5d27_som1_eksd1_uboot_defconfig`
  - SDHC1（PA18–PA22/PA28/PA30）
  - DDR `W971GG6SB_D2`
  - `CONFIG_BOARD_QUIRK_SAMA5D2_SIP=y`
  - UART1 调试输出
- QSPI 启动：`sama5d27_som1_ekqspi_uboot_defconfig`
  - QSPI1 / IOSET2 / PB5–PB10
  - `CONFIG_IMG_ADDRESS="0x00040000"`
  - `CONFIG_IMG_SIZE="0x000a0000"`

产物：

- `artifacts/BOOT.BIN`：SD 版 at91bootstrap
- `artifacts/at91bootstrap-qspi.bin`：QSPI 版 at91bootstrap

## 6. Buildroot / rootfs

自定义 defconfig：`board/diy-sama5d27/buildroot/diy_sama5d27_defconfig`

- Cortex-A5，NEON/VFP，Thumb2
- Bootlin ARMv7 EABIHF glibc external toolchain
- `BR2_SYSTEM_DHCP="eth0"`
- rootfs overlay：DHCP 配置、S99leds、flash-qspi.sh、disable-sd-boot.sh
- ext4 rootfs，256 MiB
- 包含：BusyBox、dropbear、bash、mtd-utils（`flashcp`）、dosfstools、e2fsprogs（`resize2fs`）、util-linux（`sfdisk`）、mmc-utils、iproute2、ethtool、usbutils

Buildroot 只负责 rootfs；内核、U-Boot、at91bootstrap 由 `scripts/build-all.sh` 单独编译。

## 7. SD 镜像布局

`artifacts/sdcard.img`：

| 偏移 | 内容 |
|---|---|
| 1 MiB – 65 MiB | FAT32，`BOOT.BIN`、`u-boot.bin`、`zImage`、`at91-sama5d27_diy.dtb` |
| 65 MiB – 321 MiB | ext4 rootfs，`/dev/mmcblk1p2` |

启动链：

```
ROM (MRL C) → SDMMC1 FAT 读 BOOT.BIN
  → at91bootstrap (SDHC1, DDR2, UART1)
  → FAT 读 u-boot.bin → U-Boot
  → FAT 读 zImage + DTB
  → Linux 挂载 /dev/mmcblk1p2
```

## 7.1 首次启动自动扩容

`/etc/init.d/S00expand` 在首次启动时把 p2 扩到 SD 卡末尾：

1. 从 sysfs 读取磁盘大小、p2 起始和当前大小；
2. 如果 p2 未占满磁盘，用 `sfdisk --no-reread --force -N 2` 改写分区表；
3. `sync` 后自动重启；
4. 第二次启动时内核看到新分区大小，执行 `resize2fs /dev/mmcblk1p2` 在线扩展 ext4；
5. 如果存在 `mmcblk1p3`，认为用户要独立数据分区，跳过扩容。

## 8. 硬件结论

- Ethernet：KSZ8081RNACA，RMII，25 MHz 晶振，PHY 地址 **0**，100M 全双工
- QSPI：W25Q128JVSIQ，JEDEC `ef4018`，16 MiB
- SD：SDMMC1，4-bit，CD PA30
- UART：UART1/DBGU，CH340E，115200
- USB：UHPHS 端口 A/B，两个 USB-A，host
- PMIC：24-pin QFN，无 I2C，上电自启动
- 晶振负载电容 C6/C7、C22/C23、C24/C25 网表为 NAN，必要时补 22 pF / 12 pF / 8 pF

## 9. 踩坑与修复

1. **U-Boot `DRAM: 0 Bytes`**
   - 原因：DTS 用了 `memory@20000000`，U-Boot 只找 `/memory`
   - 修复：U-Boot DTS 改成 `memory { ... }`

2. **内核卡在 `sched_clock`**
   - 原因：`timer_probe: no matching timers found`，TCB 子节点缺失
   - 修复：DTS 补 `timer@0` / `timer@1`（`atmel,tcb-timer`）

3. **看不到内核早期日志**
   - 修复：开启 `DEBUG_LL`、`DEBUG_AT91_SAMA5D2_UART1`、`EARLY_PRINTK`

4. **PHY 地址 7 找不到**
   - 实测 `mii info` 显示 PHY 在 **0**
   - 修复：DTS 改成 `ethernet-phy@0`，`reg = <0>`

5. **rootfs journal 读取失败**
   - 一张 APPSD 3.77 GiB 卡在 SDHCI 高速模式下不稳定
   - 修复：换正规品牌 SD 卡；同时把 `max-frequency` 降到 25 MHz

6. **DHCP 默认未启用**
   - 修复：`BR2_SYSTEM_DHCP="eth0"` + rootfs overlay `etc/network/interfaces`

7. **MAC 随机**
   - 修复：DTS `local-mac-address` + U-Boot 去掉 `NET_RANDOM_ETHADDR`

8. **LED 没有硬盘灯效果**
   - 修复：给 MMC block 层补 `ledtrig_disk_activity()` 调用，ACT 灯绑定 `disk-activity`

## 10. 已验证 / 未完成

已验证：

- SD 卡启动、DDR2 128 MiB
- UART1 控制台
- Ethernet 100M 全双工，PHY 地址 0
- 两个 USB-A Host
- W25Q128 QSPI、7 个 MTD 分区
- RTC、watchdog
- LED（beat/boot/act）

未完成/可选：

- QSPI 引导 + BCW（BUREG0 验证 / fuse 永久）
- 生产级 A/B 升级（RAUC/swupdate）
- 具体应用（MQTT/Modbus 网关、NAS、USB 摄像头等）

## 11. 重建方法

```bash
cd /path/to/DIY_SAMA5

# 1. 把 board/ 文件装进源码树
./scripts/install-board-files.sh

# 2. 一键编译
./scripts/build-all.sh

# 或只重新组装 SD 镜像
./scripts/make-sdcard.sh
```

当前镜像：

```
artifacts/sdcard.img  336,592,896 bytes (321 MiB)
SHA256                74d478d1eeff4ebc04ecfde0d49ab6eb84f23dea9e4bfbb4a7cc97b54afc00fc
```

刷新镜像：

```bash
sudo umount /dev/mmcblk0p1 /dev/mmcblk0p2 2>/dev/null
sudo dd if=artifacts/sdcard.img of=/dev/mmcblk0 bs=4M conv=fsync status=progress
sync
```


## 12. Alpine Linux 可选镜像

在 Buildroot 之外增加了一套 Alpine 3.24.2 armv7 rootfs：

```
alpine/
├── alpine-minirootfs-3.24.2-armv7.tar.gz
├── overlay/                         # hostname、interfaces、ttyS0、扩容服务
├── build-alpine-rootfs.sh           # 构建脚本（无需 root）
└── alpine-rootfs.ext4               # 512 MiB ext4

artifacts/sdcard-alpine.img          # 577 MiB，p1 FAT + p2 Alpine
SHA256 b5c715a917dd0f621805b1cfd7e5e113ef22be69d4c4f3182e1bdf6eb660addb
```

构建前置：`sudo apt install -y qemu-user-binfmt`（ARM binfmt 注册）。

构建脚本用 `unshare -r` + chroot + binfmt 运行 Alpine 的 `apk`，用 `fakeroot`
生成 root 所有的 ext4 镜像，不需要 root。

预装/配置：

- `openssh`、`ifupdown-ng`（eth0 DHCP）、`avahi`/`dbus`（`sama5d27-diy.local`）
- `cups`/`cups-filters`（监听 `0.0.0.0:631`）
- `python3`/`py3-pip`、`chrony`、`nano`、`curl`、`htop`
- `e2fsprogs`/`sfdisk` + `expand-rootfs` OpenRC 服务（首次启动扩容并重启一次）
- root 密码 `root`；SSH 允许 root 登录（bring-up 配置）

内核新增：

```
CONFIG_USB_PRINTER=y
```

这样 USB 打印机会出现 `/dev/usb/lp0`，CUPS 或后续的 p910nd 可以使用。

Buildroot 镜像保留为固定用途/回退镜像；Alpine 镜像用于可玩性更高的日常使用。

实测：Alpine 镜像首次启动自动扩容并重启一次，第二次正常启动；SSH、mDNS、apk 均已验证通过。

### 12.1 修复 SSH PTY 分配失败

`alpine/build-alpine-rootfs.sh` 之前只把 sshd 等业务服务加入 runlevel，没有注册
Alpine 的 sysinit 服务。minirootfs 本身不带任何 runlevel 链接，因此
`/dev/pts`、`/dev/shm` 和 `/sys` 启动后都不存在：

- SSH 交互登录报 `PTY allocation request failed on channel 0`（串口是真实
  UART 设备，不经过 PTY，所以串口一直正常）；
- 首次启动的 `expand-rootfs` 读不到 `/sys/class/block`，会静默跳过扩容。

现在构建时显式注册完整的基础 sysinit 服务：

```sh
rc-update add devfs sysinit
rc-update add dmesg sysinit
rc-update add mdev sysinit
rc-update add hwdrivers sysinit
rc-update add procfs sysinit
rc-update add sysfs sysinit
```

并在打包前检查 `devfs`/`mdev`/`hwdrivers`/`sysfs` 的 sysinit 链接是否存在，
避免以后回归。重新生成的镜像：

```
artifacts/sdcard-alpine.img  b5c715a917dd0f621805b1cfd7e5e113ef22be69d4c4f3182e1bdf6eb660addb
```
