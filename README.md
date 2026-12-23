# DIY SAMA5D27 板 Linux Bring-Up

> **接手/快速上手请先看 [`GUIDE.md`](GUIDE.md)。**
> 本文档保留完整的硬件分析、构建细节、QSPI/BCW 与恢复流程；
> `CHANGES.md` 是变更与踩坑记录。

本文档记录从网表分析到主线 Linux 启动的完整过程。目标板核心器件：

- **U1**: ATSAMA5D27C-D1G-CU（SAMA5D27 + 1 Gbit DDR2 SiP，128 MiB）
- **U2**: KSZ8081RNACA-TR（RMII 10/100 PHY，25 MHz 晶振）
- **U7**: W25Q128JVSIQ（16 MiB QSPI NOR）
- **U5**: CH340E（USB-UART，接 SoC UART1/DBGU）
- **CARD1**: microSD，接 SDMMC1（4-bit）
- **USB1**: 双联 USB-A，接 UHPHS 端口 A/B
- **USB2**: USB-C，仅用于 CH340E 和供电
- **U4**: 24-pin QFN 四路 Buck PMIC，无 I2C，上电自启动

> 结论：这块板可以完全用主线 Linux 启动。首次使用 **SD 卡启动**（at91bootstrap + U-Boot + kernel + rootfs 都在 SD 卡上），验证后再把 at91bootstrap/U-Boot 写入 QSPI，最终形成 **QSPI 引导 + SD 根文件系统**。

### 已实测通过（本板）

| 项目 | 状态 | 备注 |
|---|---|---|
| SD 卡启动 | ✅ | SDMMC1，mmcblk1 |
| DDR2 | ✅ | 128 MiB，`DRAM: 128 MiB` |
| 串口控制台 | ✅ | UART1/DBGU，ttyS0 115200 |
| 以太网 | ✅ | KSZ8081，PHY 地址 0，100Mbps/Full |
| USB Host A/B | ✅ | 两个 USB-A 口均枚举正常 |
| QSPI NOR | ✅ | W25Q128，JEDEC `ef4018`，7 个 MTD 分区 |
| LED | ✅ | beat（heartbeat）/ boot / act（SD disk-activity） |
| Alpine 镜像 | ✅ | 启动、自动扩容、SSH、mDNS、apk 已验证 |
| RTC / watchdog | ✅ | at91_rtc / sama5d4_wdt |
| QSPI 引导 + BCW | ⏳ 可选 | 见第 7 节 |

---

## 0. 上电前硬件检查（重要）

网表里三组晶振的负载电容都标成了 **NAN（未贴）**：

| 晶振 | 频率 | 负载电容 | 网表位号 | 建议值 |
|---|---|---|---|---|
| X2 / SoC 主晶振 | 24 MHz | C22, C23 | NAN | 12 pF（参考 SOM1） |
| X1 / PHY 晶振 | 25 MHz | C6, C7 | NAN | 22 pF（参考 SOM1） |
| X3 / RTC 晶振 | 32.768 kHz | C24, C25 | NAN | 8 pF（参考 SOM1） |

这不一定意味着板子不能工作（PCB 杂散电容 + 晶振自身电容有时足够），但属于高风险点：

- **完全无串口输出 / at91bootstrap 不启动**：优先检查 24 MHz 主晶振是否起振；必要时补 C22/C23 = 12 pF。
- **Linux 能启动但以太网 PHY 不工作**：检查 25 MHz 晶振是否起振；必要时补 C6/C7 = 22 pF。
- **RTC 走时不准或 32k 晶振不起振**：补 C24/C25 = 8 pF。

如果板子已经能正常启动，可以先不动；如果遇到上述现象，这是第一个要排查的硬件点。

**SD 卡兼容性**：实测一张标称 3.77 GiB 的 APPSD 卡在 25 MHz 下仍然出现 `JBD2: no valid journal superblock found`，换 SanDisk/Samsung/Kingston 卡后正常。遇到同样的 rootfs journal 错误，优先换一张正规品牌的 SDHC 卡，再怀疑 SDHCI 时序。

---

## 1. 网表分析与引脚映射

### 1.1 以太网（KSZ8081RNACA，RMII）

PHY 使用 25 MHz 晶振 X1，处于 **RMII 25 MHz 模式**，由 PHY 在 REF_CLK 引脚输出 50 MHz 给 SoC。

| 信号 | SoC BGA | PIO | 说明 |
|---|---|---|---|
| ETH_TXCK / REF_CLK | G4 | PC10 | GTXCK，PHY 输出 50 MHz |
| ETH_TXEN | A2 | PC11 | GTXEN |
| ETH_RXDV / CRS_DV | A1 | PC12 | GRXDV，兼 PHYAD[0] |
| ETH_RXER | B1 | PC13 | GRXER |
| ETH_RXD0 | G5 | PC14 | GRX0 |
| ETH_RXD1 | G2 | PC15 | GRX1 |
| ETH_TXD0 | G6 | PC16 | GTX0 |
| ETH_TXD1 | C1 | PC17 | GTX1 |
| ETH_MDC | G9 | PC18 | GMDC |
| ETH_MDIO | D1 | PC19 | GMDIO，R6 1 kΩ 上拉 |
| ETH_IRQ# | M8 | PD31 | PHY INTRP，低有效，R5 10 kΩ 上拉 |
| ETH_RST# | B3 | PB23 | PHY RST#，低有效，R8 10 kΩ 上拉 |

PHY 地址：实测通过 U-Boot `mii info` 扫描为 **0x00**（PHYAD[2:0] 在复位释放时被 latch 为 000）。Linux DTS 中 `ethernet-phy@0` 与此对应。

PHY 其他引脚：
- pin 1 `VDD_1.2`：内部 1.2 V 稳压输出，外接 2.2 µF
- pin 2 `VDDA_3.3`：+3V3 经 L1 磁珠
- pin 9 `REXT`：6.49 kΩ 到地
- pin 14 `VDDIO`：+3V3
- pin 23 `LED0/ANEN_SPEED`：R9 10 kΩ 上拉到 +3V3，自动协商/100M
- pin 24 `RST#`：PB23

### 1.2 QSPI Flash（W25Q128JVSIQ，QSPI1）

| Flash 引脚 | 信号 | SoC BGA | PIO |
|---|---|---|---|
| 6 CLK | FLASH_CLK | A10 | PB5 |
| 1 CS# | FLASH_CS# | A9 | PB6 |
| 5 DI/IO0 | FLASH_D0 | D5 | PB7 |
| 2 DO/IO1 | FLASH_D1 | E5 | PB8 |
| 3 WP#/IO2 | FLASH_D2 | C6 | PB9 |
| 7 HOLD#/IO3 | FLASH_D3 | A8 | PB10 |

### 1.3 microSD（SDMMC1，4-bit）

| SD 信号 | SoC BGA | PIO |
|---|---|---|
| CLK | T17 | PA22 |
| CMD | R14 | PA28 |
| D0 | T16 | PA18 |
| D1 | T15 | PA19 |
| D2 | P9 | PA20 |
| D3 | P10 | PA21 |
| CD | R13 | PA30 |

SD 卡座供电为 +3V3，`VDDIOP1` 也是 +3V3，因此 DTS 中使用 `no-1-8-v`，不启用 UHS 1.8 V 模式。

### 1.4 串口（CH340E，UART1/DBGU）

| 信号 | SoC BGA | PIO |
|---|---|---|
| UART1_RX | D8 | PD2 |
| UART1_TX | J1 | PD3 |

CH340E 的 USB 端接 USB-C（USB2），所以一根 USB-C 线到 PC 就能同时给板子供电并提供 `/dev/ttyUSB0` 控制台。UART1 也是 SAMA5D2 的 DBGU，ROM 的 SAM-BA 监视器同样使用它。

### 1.5 USB

| 端口 | SoC BGA | 信号 |
|---|---|---|
| USB-A 端口 A | U10 / T10 | HHSDPA / HHSDMA |
| USB-A 端口 B | U11 / T11 | HHSDPB / HHSDMB |

两个 USB-A 都是 **host**。端口 A 的 UTMI 收发器与 UDPHS device 共用，但板上没有独立的 device 口；USB-A 的 VBUS 直接接 VCC，因此不建议用 A-A 线做 USB SAM-BA（会倒灌 5 V）。优先使用 CH340E 的 UART SAM-BA。

### 1.6 LED、复位、晶振

| 功能 | SoC BGA | PIO | 说明 |
|---|---|---|---|
| BEAT（LED1 网络） | N17 | PA12 | `heartbeat` 触发器 |
| BOOT（LED2 网络） | P16 | PA13 | `default-state = on`，`S99leds` 在启动完成后关掉 |
| ACT（LED3 网络） | M17 | PA14 | `disk-activity` 触发器，随 MMC/SD 读写闪烁 |
| 复位按键 | T7 | NRST | 不是 GPIO，硬件复位 |
| 主晶振 24 MHz | U9 / U8 | XIN / XOUT | |
| 慢晶振 32.768 kHz | U2 / U1 | XIN32 / XOUT32 | |
| PHY 晶振 25 MHz | U2 pin 7/8 | XO / XI | |

### 1.7 电源

| 电源轨 | 主要负载 |
|---|---|
| +1V25 | VDDCORE、VDDUTMIC、VDDPLLA、VDDHSIC |
| +1V8 | VDDIODDR（DDR2） |
| +3V3 | VDDIOP0/1/2、VDDANA、VDDSDMMC、VDDOSC、VDDISC、VDDUTMII 等 |
| +2V5 | 仅 VDDFUSE |

U4 是 24-pin QFN 四路 Buck PMIC，没有 I2C/EN 控制，上电自动输出。Linux 不需要 PMIC 驱动；DTS 中不建模 regulator，直接使用固定电源。

---

## 2. 启动链设计

### 2.1 第一次：全部从 SD 卡启动

```
上电
  └─ SAMA5D2 ROM (MRL C)
       └─ SDMMC1 启动：从 FAT 分区读取 BOOT.BIN
            └─ at91bootstrap（SDHC1 版，初始化 DDR2、UART1）
                 └─ 从 FAT 读取 u-boot.bin
                      └─ U-Boot（mmc 1）
                           └─ 从 FAT 读取 zImage + at91-sama5d27_diy.dtb
                                └─ Linux 挂载 /dev/mmcblk1p2 (ext4)
```

SD 卡布局：

| 偏移 | 内容 |
|---|---|
| 1 MiB | FAT32 分区（64 MiB）：`BOOT.BIN`、`u-boot.bin`、`zImage`、`at91-sama5d27_diy.dtb` |
| 65 MiB | ext4 根文件系统 |

> SAMA5D2 ROM 会优先尝试 SDMMC1，因此空白板只要插入这张 SD 卡就能启动，不需要先烧 QSPI。

### 2.2 最终：QSPI 引导 + SD 根文件系统

把 QSPI 版 at91bootstrap 和 U-Boot 写入 W25Q128：

| QSPI 偏移 | 大小 | 内容 |
|---|---|---|
| 0x000000 | 0x040000 | at91bootstrap（QSPI1 版） |
| 0x040000 | 0x0c0000 | `u-boot.bin` |
| 0x100000 | 0x040000 | U-Boot 环境（冗余） |
| 0x140000 | 0x040000 | U-Boot 环境 |
| 0x180000 | 0x080000 | 预留 DTB |
| 0x200000 | 0x600000 | 预留 kernel |
| 0x800000 | 0x800000 | 数据区 |

然后把 SD 卡 FAT 分区里的 `BOOT.BIN` 删除/改名。这样 ROM 在 SDMMC1 找不到 BOOT.BIN，会继续尝试 QSPI1，从 QSPI 启动 at91bootstrap/U-Boot；U-Boot 仍然从 SD 卡加载 kernel/dtb。以后换 SD 卡只换根文件系统，不影响引导。

---

## 3. 源码版本与目录

| 组件 | 版本 | 目录 |
|---|---|---|
| Linux | 7.2.11 主线 | `src/linux-7.2.11` |
| U-Boot | 2026.10 主线 | `src/u-boot-2026.10` |
| at91bootstrap | 4.0.13 | `src/at91bootstrap-4.0.13` |
| Buildroot | 2026.08 | `src/buildroot-2026.08` |

板级文件：

```
board/diy-sama5d27/
├── dts/at91-sama5d27_diy.dts                 # Linux DTS
├── linux/diy_sama5d27_defconfig              # Linux defconfig
├── uboot/at91-sama5d27_diy.dts               # U-Boot DTS
├── uboot/sama5d27_diy_mmc1_defconfig         # U-Boot defconfig
├── buildroot/diy_sama5d27_defconfig          # Buildroot defconfig
├── rootfs-overlay/root/flash-qspi.sh         # 板上写 QSPI 的脚本
└── rootfs-overlay/root/disable-sd-boot.sh    # 改名 BOOT.BIN，切到 QSPI 启动
```

脚本：

```
scripts/build-all.sh      # 编译全部组件并生成 SD 镜像
scripts/make-sdcard.sh    # 只重新组装 SD 镜像
```

构建产物在 `artifacts/`。

> 仓库不包含 `src/` 源码树、构建产物和工具二进制。克隆后按上表版本准备源码并解压到 `src/`（源码包校验值见 [`SOURCES.md`](SOURCES.md)）；`alpine/build-alpine-rootfs.sh` 会自动下载 Alpine minirootfs。预编译 SD 镜像放在 GitHub Releases。

---

## 4. 构建

### 4.1 依赖

```bash
sudo apt install -y \
  build-essential git make bc rsync cpio unzip file wget curl \
  gcc-arm-linux-gnueabihf g++-arm-linux-gnueabihf \
  binutils-arm-linux-gnueabihf cpp-arm-linux-gnueabihf \
  device-tree-compiler flex bison \
  libssl-dev libncurses-dev libelf-dev libgnutls28-dev uuid-dev \
  python3-dev python3-setuptools python3-pyelftools swig \
  dosfstools mtools parted e2fsprogs picocom openocd
```

### 4.2 一键构建

```bash
cd /path/to/DIY_SAMA5
export http_proxy=http://127.0.0.1:7897
export https_proxy=http://127.0.0.1:7897
./scripts/build-all.sh
```

如果只想重新生成 SD 镜像：

```bash
./scripts/make-sdcard.sh
```

如果 QSPI 已经烧好，生成一张 **不带 BOOT.BIN** 的 SD 卡：

```bash
./scripts/make-sdcard.sh --without-bootbin
```

### 4.3 单独编译

先确保板级文件已经复制到源码树：

```bash
./scripts/install-board-files.sh
```

at91bootstrap（SD 版）：

```bash
cd src/at91bootstrap-4.0.13
make sama5d27_som1_eksd1_uboot_defconfig
make CROSS_COMPILE=arm-linux-gnueabihf- -j$(nproc)
# 结果：build/binaries/sama5d2-sdcardboot-uboot-4.0.13.bin
```

at91bootstrap（QSPI 版）：

```bash
make mrproper
make sama5d27_som1_ekqspi_uboot_defconfig
make CROSS_COMPILE=arm-linux-gnueabihf- -j$(nproc)
# 结果：build/binaries/sama5d2-dataflashboot-uboot-4.0.13.bin
```

U-Boot：

```bash
cd src/u-boot-2026.10
make sama5d27_diy_mmc1_defconfig
make CROSS_COMPILE=arm-linux-gnueabihf- -j$(nproc)
# 结果：u-boot.bin
```

Linux：

```bash
cd src/linux-7.2.11
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- diy_sama5d27_defconfig
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- -j$(nproc) zImage dtbs
# 结果：arch/arm/boot/zImage
#       arch/arm/boot/dts/microchip/at91-sama5d27_diy.dtb
```

Buildroot：

```bash
cd src/buildroot-2026.08
make diy_sama5d27_defconfig
make -j$(nproc)
# 结果：output/images/rootfs.ext4
```

Buildroot 使用 Bootlin 的预编译 ARMv7-A hard-float glibc toolchain（Cortex-A5 兼容），rootfs 里包含 BusyBox、mtd-utils（`flashcp`）、dosfstools、e2fsprogs、ethtool、iproute2、usbutils、mmc-utils、dropbear 等。

> 不能直接把 Ubuntu 的 `/usr/bin/arm-linux-gnueabihf-gcc` 作为 Buildroot external toolchain：Buildroot 会检测到它是发行版工具链并拒绝。内核/U-Boot/at91bootstrap 仍用 Ubuntu 的交叉编译器；只有 rootfs 用 Bootlin 工具链。

---

## 5. 写 SD 卡与首次启动

### 5.1 写卡

确认 SD 卡设备名（不要写错盘）：

```bash
lsblk
sudo dd if=artifacts/sdcard.img of=/dev/sdX bs=4M conv=fsync status=progress
sync
```

`/dev/sdX` 是整个 SD 卡设备，不是分区。

### 5.1.1 首次启动自动扩容（类似树莓派）

镜像的 rootfs 分区固定为 256 MiB，方便刷到不同容量的卡。首次启动时
`/etc/init.d/S00expand` 会：

1. 检查 SD 卡末尾是否还有未分配空间；
2. 如果有，用 `sfdisk` 把 `/dev/mmcblk1p2` 扩到卡末尾；
3. 自动重启一次（内核需要重新读取分区表）；
4. 第二次启动时用 `resize2fs` 在线扩展 ext4 文件系统；
5. 之后启动检测到分区已经占满，直接跳过。

所以第一次启动会看到板子自动重启一次，这是正常的。启动完成后：

```bash
df -h /
```

应该看到根文件系统接近整张卡的容量。

如果卡上已经有 `/dev/mmcblk1p3`，脚本会认为你想保留独立数据分区，跳过 p2 扩容。

### 5.2 串口控制台

把 USB-C 线接到板子的 **USB2**（CH340E）口，PC 上会出现 `/dev/ttyUSB0`：

```bash
picocom -b 115200 /dev/ttyUSB0
```

上电后应看到 at91bootstrap 的调试输出，然后是 U-Boot，最后是 Linux 启动日志。登录用户 `root`，密码 `root`。

> 如果 PC 没有识别到 CH340E，检查 USB-C 线是否支持数据（不是纯充电线），以及 `dmesg` 是否有 `ch341` 驱动加载。

### 5.3 启动预期

U-Boot 阶段：

```
U-Boot 2026.10 ...
DRAM:  128 MiB
MMC:   ...
Loading Environment from FAT...
...
```

Linux 阶段：

```
Booting Linux on physical CPU 0x0
...
mmc1: SDHCI controller on b0000000.sdio-host ...
mmcblk1: mmc1:... SD ...
EXT4-fs (mmcblk1p2): mounted filesystem ...
```

如果卡在 `Waiting for root device /dev/mmcblk1p2`，检查：

1. SD 卡第二分区是否真的写入了 `rootfs.ext4`；
2. DTS 的 `mmc1` alias 是否存在；
3. 内核是否启用了 `CONFIG_MMC_SDHCI_OF_AT91`（`sama5_defconfig` 已启用）。

---

## 6. 启动后验证

### 6.1 串口/控制台

```bash
cat /proc/cmdline
dmesg | grep -i tty
```

应看到 `console=ttyS0,115200`，`atmel_usart` 在 `f8020000.serial`。

### 6.2 SD 卡

```bash
lsblk
cat /proc/partitions
dmesg | grep -i mmc
```

SDMMC1 对应 `mmcblk1`，根文件系统在 `mmcblk1p2`。

### 6.3 以太网

```bash
ip link
dmesg | grep -i -E 'macb|phy|ksz'
ethtool eth0
```

实测正常输出（本板）：

```
macb f8008000.ethernet eth0: PHY [f8008000.ethernet-ffffffff:00] driver [Micrel KSZ8081 or KSZ8091] (irq=150)
macb f8008000.ethernet eth0: configuring for phy/rmii link mode
macb f8008000.ethernet eth0: Link is Up - 100Mbps/Full - flow control tx
```

即 PHY 在 MDIO 地址 **0**，100 Mbps 全双工。

镜像默认已经启用 DHCP：

- Buildroot 配置 `BR2_SYSTEM_DHCP="eth0"`
- rootfs overlay 中 `etc/network/interfaces` 写入了 `auto eth0` / `iface eth0 inet dhcp`
- 开机时 `/etc/init.d/S40network` 会自动 `ifup -a`，`udhcpc` 获取 IP

MAC 地址固定为本地管理地址 `02:00:00:00:00:01`（DTS `local-mac-address`）。如果网络里有多块板，记得改成不同地址。

如果 PHY 没探测到：

1. 确认 `ethernet-phy@0` 的地址。若硬件 strap 不同，把它改成 `mii info` 扫描到的地址；
2. 检查 `reset-gpios = <&pioA PIN_PB23 ...>` 是否让 PHY 正常复位；
3. 用 `mdio-tool` 或 `mii-diag` 扫描 MDIO 总线（rootfs 里可加 `mii-diag`）。

### 6.4 QSPI Flash

```bash
cat /proc/mtd
dmesg | grep -i -E 'spi-nor|qspi|w25q'
cat /sys/bus/spi/devices/spi0.0/spi-nor/jedec_id
```

W25Q128JV 的 JEDEC ID 应为 `ef4018`。分区应为 `mtd0`～`mtd6`，与 DTS 中的 7 个分区对应。

### 6.5 USB

```bash
lsusb
ls /sys/bus/usb/devices
dmesg | grep -i -E 'ehci|ohci|usb'
```

应看到 EHCI/OHCI 两个根 Hub。插入 U 盘或键鼠测试。

### 6.6 LED

```bash
ls /sys/class/leds
# beat  boot  act
echo 1 > /sys/class/leds/beat/brightness
echo 0 > /sys/class/leds/beat/brightness
```

默认配置：

- `beat`：`heartbeat` 触发器（PA12）
- `boot`：启动时点亮，`/etc/init.d/S99leds` 在用户态启动完成后关掉（PA13）
- `act`：`disk-activity` 触发器（PA14），SD 卡读写时闪烁

主线的 `disk-activity` 触发器原本只接在 libata 上，MMC 不会触发它。本项目在 `drivers/mmc/core/block.c` 里加了一次 `ledtrig_disk_activity()` 调用，并把 `LEDS_TRIGGER_DISK` 的依赖改成 `ATA || MMC`；补丁在 `board/diy-sama5d27/linux/0001-mmc-disk-activity-led.patch`。这是每个块请求一次函数调用，没有轮询，也没有用户态守护进程，CPU 开销可以忽略。

如果要求“完全零 CPU”的硬件指示灯，只有 RJ45 自带的 PHY LED（KSZ8081 直接驱动 link/activity）满足；PA12–PA14 没有 PWM/TCB 输出，无法纯硬件闪烁。

### 6.7 RTC / watchdog

```bash
dmesg | grep -i rtc
hwclock -r
ls /dev/watchdog
```

---

## 7. 把 bootloader 写入 QSPI

首次 SD 启动成功后，可以在 Linux 里直接把 QSPI 版 bootloader 写进 W25Q128。

### 7.1 把文件放到板上

把 `artifacts/at91bootstrap-qspi.bin` 和 `artifacts/u-boot.bin` 拷到 SD 卡根文件系统（或通过 `scp`/U 盘）：

```bash
scp artifacts/at91bootstrap-qspi.bin root@<board-ip>:/root/
scp artifacts/u-boot.bin root@<board-ip>:/root/
```

### 7.2 写入

```bash
cat /proc/mtd
# 预期 mtd0 = at91bootstrap, mtd1 = bootloader

flashcp -v /root/at91bootstrap-qspi.bin /dev/mtd0
flashcp -v /root/u-boot.bin /dev/mtd1
```

注意：

- `at91bootstrap-qspi.bin` 必须是 **QSPI 版**（`sama5d27_som1_ekqspi_uboot_defconfig` 编译），不是 SD 版；
- QSPI 版 at91bootstrap 会从 QSPI 偏移 `0x40000` 读取 `u-boot.bin`；
- 写入时板子仍从 SD 启动，QSPI 控制器不被占用，安全。

### 7.3 配置 Boot Configuration Word（关键）

SAMA5D2 的 Boot Configuration Word（BCW）默认值是 **0x00000000**：

- `EXT_MEM_BOOT_ENABLE`（bit 18）= 0：不启动 QSPI/NAND/SPI；
- `QSPI1[1:0]`（bits 3:2）= 0：QSPI1 使用 **IOSET1**（PA6/PA7…），不是我们板子的 PB5–PB10（IOSET2）。

所以 **只把 bootloader 写进 QSPI 还不够**，必须把 BCW 改成：

```
EXT_MEM_BOOT, QSPI1_IOSET2, QSPI0_DISABLED, SPI0_DISABLED, SPI1_DISABLED, NFC_DISABLED, SDMMC0_DISABLED
```

即 bit18=1、QSPI1=IOSET2、QSPI0/SPI0/SPI1/NFC 关闭、SDMMC0 关闭；SDMMC1 保持使能，方便用带 `BOOT.BIN` 的 SD 卡恢复。把不用的启动介质显式关掉可以减少启动时间，也避免在 NC 引脚上误检测。

可以先写到 **BUREG0**（易失，掉电可能丢失）做验证：

```bash
SAMBA=${SAMBA:-/path/to/sam-ba/sam-ba}

# 读当前 fuse / BUREG / BSCR
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c readcfg:fuse
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c readcfg:bureg0
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c readcfg:bscr

# 写 BUREG0 并让 ROM 在下次复位时使用它
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c \
  writecfg:bureg0:EXT_MEM_BOOT,QSPI1_IOSET2,QSPI0_DISABLED,SPI0_DISABLED,SPI1_DISABLED,NFC_DISABLED,SDMMC0_DISABLED
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c writecfg:bscr:bureg0,valid
```

验证没问题后，再写 **fuse**（永久，不可逆）：

```bash
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c \
  writecfg:fuse:EXT_MEM_BOOT,QSPI1_IOSET2,QSPI0_DISABLED,SPI0_DISABLED,SPI1_DISABLED,NFC_DISABLED,SDMMC0_DISABLED
```

> 写 fuse 前务必确认 `readcfg:fuse` 的当前值以及板子的恢复手段（SAM-BA/JTAG）。如果只想保持 SD 启动，不要写 fuse；默认 BCW 已经能让 MRL C 从 SDMMC1 启动。

### 7.4 让 ROM 从 QSPI 启动

把 SD 卡 FAT 分区里的 `BOOT.BIN` 删除或改名：

```bash
mkdir -p /mnt/boot
mount /dev/mmcblk1p1 /mnt/boot
mv /mnt/boot/BOOT.BIN /mnt/boot/BOOT.BIN.sd
sync
umount /mnt/boot
reboot
```

或者直接重新生成一张不带 BOOT.BIN 的卡：

```bash
./scripts/make-sdcard.sh --without-bootbin
```

重启后 ROM 在 SDMMC1 找不到 BOOT.BIN，会继续尝试 SDMMC0，最后到 QSPI1，从 W25Q128 启动 at91bootstrap/U-Boot；U-Boot 仍然从 SD 卡加载 kernel/dtb。

### 7.5 以后更新

- 更新 kernel/dtb：只替换 SD 卡 FAT 分区里的 `zImage` / `at91-sama5d27_diy.dtb`；
- 更新 U-Boot：在 Linux 里 `flashcp` 到 `/dev/mtd1`，或从 U-Boot 用 `sf` 命令；
- 更新 at91bootstrap：`flashcp` 到 `/dev/mtd0`（谨慎，写坏需要用 SAM-BA/JTAG 恢复）。

---

## 8. 空白板恢复：SAM-BA / JTAG

### 8.1 UART SAM-BA（推荐）

SAMA5D2 ROM 在找不到可启动介质时会进入 SAM-BA 监视器。DBGU 就是 UART1（PD2/PD3），也就是 CH340E 那一路。

1. 只插 USB-C（CH340E）给板子供电，PC 上出现 `/dev/ttyUSB0`；
2. 下载 Microchip SAM-BA 3.x Linux 版（GitHub `atmelcorp/sam-ba` releases）；本仓库不包含 SAM-BA 二进制，下载后把路径填到下面的 `SAMBA` 变量；
3. 用命令行连接：

```bash
SAMBA=${SAMBA:-/path/to/sam-ba/sam-ba}

# 擦除整片 QSPI（或先只擦前 1 MiB）
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a qspiflash -c erase:0

# at91bootstrap 必须用 writeboot（它会把 bootstrap 长度写进 ARM 异常向量）
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a qspiflash \
  -c writeboot:at91bootstrap-qspi.bin

# U-Boot 写到 0x40000
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a qspiflash \
  -c write:u-boot.bin:0x40000
```

这里借用了 SAM-BA 自带的 `sama5d27-som1-ek` 板级配置，因为它的关键参数与本板完全一致：

- `serial: UART1, IOSET1`（PD2/PD3）
- `qspiflash: QSPI1, IOSET2, 66 MHz`（PB5–PB10）
- `extram preset 8`（1 Gbit DDR2，用于 applet 缓冲区）

唯一不同的是 SDMMC（SOM1-EK 用 SDMMC0，本板用 SDMMC1），但 SAM-BA 写 QSPI 不需要 SD 卡。

核心就是：

- at91bootstrap → QSPI offset `0x0`，用 `writeboot`
- `u-boot.bin` → QSPI offset `0x40000`，用 `write`

### 8.2 USB SAM-BA（不推荐）

SoC 的 UHPHS 端口 A 可以切换成 UDPHS device，但板上端口 A 是 USB-A，VBUS 直接接 VCC。用 A-A 线连接 PC 会向板子的 5 V 倒灌，存在风险。除非你确认电源路径安全，否则优先用 UART SAM-BA。

### 8.3 JTAG

H1 是 6-pin JTAG：

| H1 | 信号 | SoC |
|---|---|---|
| 1 | TMS | PD17 |
| 2 | TCK | PD14 |
| 3 | TDO | PD16 |
| 4 | TDI | PD15 |
| 5 | GND | |
| 6 | nTRST | PD18 |

可以用 OpenOCD + CMSIS-DAP/J-Link 连接，直接写 QSPI 或加载 at91bootstrap 到 SRAM。JTAG 是最后的恢复手段。

---

## 9. 设备树要点

### 9.1 Linux DTS

文件：`board/diy-sama5d27/dts/at91-sama5d27_diy.dts`

关键点：

- `memory@20000000 { reg = <0x20000000 0x8000000>; }`：D1G SiP 是 128 MiB，覆盖 `sama5d2.dtsi` 默认的 512 MiB；
- `aliases { serial0 = &uart1; mmc1 = &sdmmc1; }`：保证控制台是 `ttyS0`、SD 是 `mmcblk1`；
- `macb0` 使用 PC10–PC19，PHY 地址 0，PB23 通过 gpio-hog 保持高电平，IRQ PD31；
- `qspi1` 使用 PB5–PB10，W25Q128 4-bit，66 MHz；
- `sdmmc1` 4-bit，PA18–PA22/PA28，`no-1-8-v`；
- `usb0` 关闭，`usb1`/`usb2` 打开，`num-ports = <2>`；
- `watchdog` 打开；
- 三个 GPIO LED：PA12/PA13/PA14。

### 9.2 U-Boot DTS

文件：`board/diy-sama5d27/uboot/at91-sama5d27_diy.dts`

U-Boot 只需要 SDMMC1、UART1、QSPI1、MACB 和 pinctrl。`mmc1` alias 让 `fatload mmc 1` 指向 SD 卡。U-Boot 的 `bootcmd`：

```
fatload mmc 1 0x22000000 at91-sama5d27_diy.dtb
fatload mmc 1 0x23000000 zImage
bootz 0x23000000 - 0x22000000
```

`bootargs`：

```
console=ttyS0,115200 earlyprintk root=/dev/mmcblk1p2 rw rootwait
```

---

## 10. 已知不确定点

1. **PHY 地址**：本板实测为 0，DTS 使用 `ethernet-phy@0`。如果换板或改变 strap，先用 U-Boot `mii info` 扫描，再改 `reg`。
2. **PMIC 型号**：U4 只标了 QFN-24，没有型号；网表显示无 I2C，上电自启动，因此 Linux 不建模。若以后需要调压/休眠，需要找到具体型号和 I2C 地址。
3. **ROM MRL 版本**：MRL C 才会自动尝试 SDMMC1/SDMMC0。若芯片是早期 MRL A/B，ROM 只进 SAM-BA，需要用 SAM-BA/JTAG 首次烧写。
4. **SD 卡检测**：当前使用轮询（`MMC_CAP_NEEDS_POLL`）。如果希望用 CD 中断，可改成 `cd-gpios = <&pioA PIN_PA30 GPIO_ACTIVE_LOW>`，但 SAMA5D2 有“使用 CD GPIO 时不驱动 CMD”的勘误，需实测。
5. **USB VBUS**：两个 USB-A 的 VBUS 直接接 5 V，没有 per-port 电源开关，Linux 无法软控。
6. **QSPI 写保护**：W25Q128 的 WP#/HOLD# 直接接 SoC，未做外部上拉；QSPI 控制器内部有上拉配置，DTS 中 IO2/IO3 使用 `bias-pull-up`。
7. **以太网 PHY 复位**：PB23 是 GPIO，DTS 中用 gpio-hog 保持高电平，**不要**在 PHY 驱动里 toggle，否则 PHY 会在 GMAC 引脚已经 mux 的情况下重新采样 PHYAD，地址可能从 7 变成 0。
8. **晶振负载电容**：C6/C7、C22/C23、C24/C25 在网表中是 NAN，见第 0 节。若板子不启动或 PHY 不工作，优先补电容。

---

## 11. Alpine Linux 可选镜像

Buildroot 镜像保留不变；另外提供一套 **Alpine Linux 3.24.2 armv7** rootfs，带
`apk`、SSH、mDNS、CUPS，适合“像发行版一样装软件”的用法。

### 构建

```bash
sudo apt install -y qemu-user-binfmt   # 只需一次；注册 ARM binfmt

cd /path/to/DIY_SAMA5
./alpine/build-alpine-rootfs.sh        # 不需要 root
```

脚本用 `unshare -r` + chroot + binfmt，并用 `fakeroot` 生成 root 所有的 ext4 镜像。

产物：

```
artifacts/sdcard-alpine.img     577 MiB（p1 64 MiB FAT + p2 512 MiB ext4）
alpine/alpine-rootfs.ext4       512 MiB
```

### 启动与使用

首次启动会像树莓派一样自动把 p2 扩到整张卡，并重启一次。之后：

- 控制台：`root` / `root`
- SSH：`ssh root@sama5d27-diy.local`
- CUPS：`http://<board-ip>:631`
- 安装软件：`apk add nginx mosquitto python3 ...`
- DHCP：`eth0` 自动获取
- mDNS：Avahi 发布 `sama5d27-diy.local`

已预装：

- `openssh`、`ifupdown-ng`、`avahi`、`dbus`
- `cups`、`cups-filters`
- `python3`、`py3-pip`
- `chrony`、`nano`、`curl`、`htop`
- `e2fsprogs`、`sfdisk`（首次启动扩容）

### 注意

- 内核和 DTB 与 Buildroot 镜像相同；内核已打开 `CONFIG_USB_PRINTER=y`。
- 镜像的 sysinit runlevel 已包含 `devfs`/`mdev`/`hwdrivers`/`sysfs` 等基础服务，启动时会挂载 `/dev/pts`、`/dev/shm` 和 `/sys`。如果缺少 `devfs`，SSH 会报 `PTY allocation request failed on channel 0`。
- Alpine 的 `apk` 源使用清华镜像，板子需要能访问外网。
- 为了 bring-up，CUPS 配置为允许局域网访问（`Allow all`）；正式使用请收紧。
- Buildroot 的 `artifacts/sdcard.img` 仍然保留，可作为固定用途/回退镜像。

---

## 12. 参考文档

- SAMA5D2 Series Datasheet DS60001476H
- SAMA5D2 SiP Datasheet DS60001484E（BGA289 ballout）
- KSZ8081RNA/RND Datasheet DS00002199D
- SAMA5D27 SOM1 Datasheet DS60001521D（电源/PHY 参考设计）
- Linux mainline: `arch/arm/boot/dts/microchip/at91-sama5d27_som1*.dts*`
- at91bootstrap: `configs/sama5d27_som1_eksd1_uboot_defconfig`、`configs/sama5d27_som1_ekqspi_uboot_defconfig`
- U-Boot: `configs/sama5d27_som1_ek_mmc1_defconfig`

---

## 13. 许可证与仓库内容

- 本仓库的文档、脚本、板级配置和补丁按 **GPL-2.0-only** 发布，见 [`LICENSE`](LICENSE)。
- `board/` 下的 DTS 文件保留原有 SPDX 声明：`GPL-2.0+ OR MIT`。
- 仓库不包含 Linux / U-Boot / Buildroot / at91bootstrap 源码树、SAM-BA 二进制、第三方数据手册和预编译 SD 镜像；这些内容遵循各自上游许可证，预编译镜像通过 GitHub Releases 发布。
