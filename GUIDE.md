# DIY SAMA5D27 板 Bring-Up 与使用指南

这份文档是给后来接手的人看的“总入口”。目标是让你在**不阅读全部聊天记录**的情况下，
知道这块板是什么、怎么构建、怎么刷机、怎么加应用、出问题先查哪里。

更细的变更记录见：

- `README.md`：完整的硬件分析、构建步骤、启动链、QSPI/BCW、恢复流程
- `CHANGES.md`：按时间记录改了哪些文件、踩了哪些坑、为什么这么改

---

## 1. 这块板是什么

核心器件（来自网表）：

| 器件 | 型号 | 说明 |
|---|---|---|
| SoC | **ATSAMA5D27C-D1G-CU** | Cortex-A5 500 MHz，合封 1 Gbit DDR2（128 MiB） |
| PHY | **KSZ8081RNACA-TR** | RMII 10/100，25 MHz 晶振，PHY 地址 **0** |
| QSPI Flash | **W25Q128JVSIQ** | 16 MiB，QSPI1，JEDEC `ef4018` |
| SD | microSD | SDMMC1，4-bit，CD 在 PA30 |
| 串口 | **CH340E** | USB-C 转 UART，接 SoC UART1/DBGU |
| USB | 2 × USB-A | UHPHS 端口 A/B，host |
| LED | 3 个 GPIO | PA12/PA13/PA14，丝印 BEAT/BOOT/ACT |
| PMIC | 24-pin QFN | 无 I2C，上电自启动 |
| 按键 | 复位 | 接 NRST，不是 GPIO |

没有视频输出、没有音频、没有板载 WiFi。定位是**低功耗、无头、网络设备**。

---

## 2. 当前可用的两套系统

| 系统 | 镜像 | 用途 |
|---|---|---|
| **Buildroot** | `artifacts/sdcard.img`（321 MiB） | 固定用途、最小系统、回退镜像 |
| **Alpine Linux 3.24.2 armv7** | `artifacts/sdcard-alpine.img`（577 MiB） | 日常使用，`apk` 装软件、SSH、CUPS |

两套镜像共用同一套：

- at91bootstrap
- U-Boot
- Linux 7.2.11 内核
- 设备树
- SD 卡分区布局（p1 FAT32 + p2 ext4）

区别只在 p2 的 rootfs。

当前镜像校验（以 `artifacts/SHA256SUMS` 为准）：

```
artifacts/sdcard.img         74d478d1eeff4ebc04ecfde0d49ab6eb84f23dea9e4bfbb4a7cc97b54afc00fc
artifacts/sdcard-alpine.img  b5c715a917dd0f621805b1cfd7e5e113ef22be69d4c4f3182e1bdf6eb660addb
```

---

## 3. 五分钟上手

### 3.1 刷 Alpine（推荐日常使用）

```bash
cd /path/to/DIY_SAMA5
lsblk
sudo umount /dev/mmcblk0p1 /dev/mmcblk0p2 2>/dev/null
sudo dd if=artifacts/sdcard-alpine.img of=/dev/mmcblk0 bs=4M conv=fsync status=progress
sync
```

第一次启动会：

1. 自动把 p2 扩到整张 SD 卡；
2. 自动重启一次；
3. 第二次启动正常进入系统。

登录：

- 控制台：`root` / `root`
- SSH：`ssh root@sama5d27-diy.local`
- CUPS：`http://<board-ip>:631`

### 3.2 刷 Buildroot（固定用途/回退）

```bash
sudo dd if=artifacts/sdcard.img of=/dev/mmcblk0 bs=4M conv=fsync status=progress
```

Buildroot 的 rootfs 也是自动扩容的，第一次启动同样会重启一次。

### 3.3 串口

CH340E 在 USB-C（USB2）口。主机上：

```bash
sudo picocom -b 115200 /dev/ttyUSB0
```

退出：`Ctrl-A` 然后 `Ctrl-X`。

---

## 4. 启动链

```
上电
 └─ SAMA5D2 ROM (MRL C)
      └─ SDMMC1：从 FAT 分区读 BOOT.BIN
           └─ at91bootstrap（SDHC1，初始化 DDR2 / UART1）
                └─ 从 FAT 读 u-boot.bin
                     └─ U-Boot（mmc 1）
                          └─ 从 FAT 读 zImage + at91-sama5d27_diy.dtb
                               └─ Linux 挂载 /dev/mmcblk1p2
```

SD 卡布局：

| 偏移 | 内容 |
|---|---|
| 1 MiB – 65 MiB | FAT32：`BOOT.BIN`、`u-boot.bin`、`zImage`、DTB |
| 65 MiB – ... | ext4 rootfs（Buildroot 256 MiB 或 Alpine 512 MiB，首次启动自动扩到卡尾） |

---

## 5. 构建

### 5.1 依赖

```bash
sudo apt install -y \
  build-essential git make bc rsync cpio unzip file wget curl \
  gcc-arm-linux-gnueabihf g++-arm-linux-gnueabihf \
  binutils-arm-linux-gnueabihf cpp-arm-linux-gnueabihf \
  device-tree-compiler flex bison \
  libssl-dev libncurses-dev libelf-dev libgnutls28-dev uuid-dev \
  python3-dev python3-setuptools python3-pyelftools swig \
  dosfstools mtools parted e2fsprogs picocom
```

Alpine rootfs 额外需要（只需一次）：

```bash
sudo apt install -y qemu-user-binfmt
```

### 5.2 Buildroot 镜像

```bash
cd /path/to/DIY_SAMA5
export http_proxy=http://127.0.0.1:7897
export https_proxy=http://127.0.0.1:7897
./scripts/build-all.sh
```

产物在 `artifacts/`。

### 5.3 Alpine 镜像

```bash
cd /path/to/DIY_SAMA5
./alpine/build-alpine-rootfs.sh
```

脚本不需要 root：用 `unshare -r` + chroot + binfmt 跑 `apk`，用 `fakeroot` 生成
root 所有的 ext4 镜像。产物：

```
alpine/alpine-rootfs.ext4
artifacts/sdcard-alpine.img
```

### 5.4 只重新组装 SD 镜像

```bash
./scripts/make-sdcard.sh
```

Alpine：

```bash
ROOTFS_IMG=alpine/alpine-rootfs.ext4 \
OUT_IMG=artifacts/sdcard-alpine.img \
./scripts/make-sdcard.sh
```

---

## 6. 源码与板级文件

| 组件 | 版本 | 目录 |
|---|---|---|
| Linux | 7.2.11 主线 | `src/linux-7.2.11` |
| U-Boot | 2026.10 主线 | `src/u-boot-2026.10` |
| at91bootstrap | 4.0.13 | `src/at91bootstrap-4.0.13` |
| Buildroot | 2026.08 | `src/buildroot-2026.08` |
| Alpine | 3.24.2 armv7 | `alpine/` |

板级文件：

```
board/diy-sama5d27/
├── dts/at91-sama5d27_diy.dts                 # Linux DTS
├── linux/diy_sama5d27_defconfig              # Linux defconfig
├── linux/0001-mmc-disk-activity-led.patch     # MMC 硬盘灯补丁说明
├── uboot/at91-sama5d27_diy.dts                # U-Boot DTS
├── uboot/sama5d27_diy_mmc1_defconfig          # U-Boot defconfig
├── buildroot/diy_sama5d27_defconfig           # Buildroot defconfig
└── rootfs-overlay/
    ├── etc/network/interfaces                 # eth0 DHCP
    ├── etc/init.d/S00expand                   # 首次启动扩容
    ├── etc/init.d/S99leds                     # 启动完成后关 BOOT 灯
    └── root/
        ├── flash-qspi.sh                      # 板上写 QSPI bootloader
        └── disable-sd-boot.sh                 # 改名 BOOT.BIN，切 QSPI 启动
```

`scripts/install-board-files.sh` 会把这些文件复制进内核/U-Boot/Buildroot 源码树，
并打上 MMC LED 补丁。重新构建前先跑一次。

---

## 7. 关键硬件结论

### 7.1 引脚

| 功能 | SoC | PIO |
|---|---|---|
| GMAC TXCK/TXEN/RXDV/RXER/RXD0/RXD1/TXD0/TXD1/MDC/MDIO | PC10–PC19 | — |
| PHY IRQ | M8 | PD31 |
| PHY RST# | B3 | PB23（gpio-hog 保持高） |
| QSPI1 CLK/CS/IO0-3 | PB5–PB10 | — |
| SDMMC1 CLK/CMD/D0-D3/CD | PA22/PA28/PA18-PA21/PA30 | — |
| UART1 RX/TX | PD2/PD3 | — |
| USB Host A D+/D- | U10/T10 | — |
| USB Host B D+/D- | U11/T11 | — |
| LED BEAT/BOOT/ACT | PA12/PA13/PA14 | — |

### 7.2 必须知道的坑

1. **PHY 地址是 0，不是 7**。用 U-Boot `mii info` 确认；DTS 用 `ethernet-phy@0`。
2. **PB23 不要用 reset-gpios 去 toggle**。PHY 复位会重新采样 PHYAD，地址可能变。
   现在用 `gpio-hog` 保持高电平。
3. **晶振负载电容网表是 NAN**：
   - 24 MHz：C22/C23 建议 12 pF
   - 25 MHz PHY：C6/C7 建议 22 pF
   - 32.768 kHz：C24/C25 建议 8 pF
   板子不启动先查 24 MHz；以太网不通先查 25 MHz。
4. **SD 卡兼容性**：实测一张 APPSD 3.77 GiB 卡在高速/ADMA 下会导致
   `JBD2: no valid journal superblock found`。换 SanDisk/Samsung/Kingston 卡后正常。
   DTS 里 SD 时钟限制在 25 MHz。
5. **U-Boot 的 `/memory` 节点不能带 unit address**，否则 `DRAM: 0 Bytes`。
6. **TCB 定时器子节点**：SoC dtsi 只有父节点，板级 DTS 必须补
   `timer@0`/`timer@1`（`atmel,tcb-timer`），否则内核卡在 `sched_clock`。
7. **SD 卡扩容**：首次启动会 `sfdisk` 改分区表并重启，第二次 `resize2fs`。
   如果卡上已有 `mmcblk1p3`，脚本会跳过扩容。
8. **RTC 没有独立电池**：VDDBU 接 +3V3，掉电不保时间；BUREG0 的 BCW 覆盖也会丢。
9. **QSPI 默认不能启动**：BCW 默认 0，只尝试 SDMMC1/SDMMC0。
   要从 QSPI 启动必须用 SAM-BA 改 BCW（见 README 第 7.3 节）。
10. **PMIC 无 I2C**：不要去找 regulator 驱动，Linux 里也没建模。

---

## 8. 加应用

### 8.1 Alpine（推荐日常）

```bash
ssh root@sama5d27-diy.local
apk update
apk add nginx mosquitto python3 ...
```

服务用 OpenRC：

```bash
rc-service nginx start
rc-update add nginx default
```

### 8.2 主机交叉编译 + 部署

模板：

```
apps/hello/hello.c
apps/hello/Makefile
scripts/deploy.sh
```

用法：

```bash
./scripts/deploy.sh <board-ip> apps/hello/hello.c
```

脚本会：

1. `arm-linux-gnueabihf-gcc -static` 编译；
2. 通过 SSH 写到板子 `/opt/hello`；
3. 加执行权限并运行。

只想部署不运行：

```bash
RUN=0 ./scripts/deploy.sh <board-ip> apps/hello/hello.c
```

需要开机自启就在板上加 `/etc/init.d/S99myapp`（Buildroot）或
`/etc/init.d/myapp` + `rc-update add myapp default`（Alpine）。

### 8.3 开发期更快的做法

- **NFS root**：内核已支持 `CONFIG_ROOT_NFS`，U-Boot 有 DHCP/TFTP。
  板子从主机挂 rootfs，改完 `make` + `rsync` 即可，不写 SD 卡。
- **单独数据分区**：SD 卡有 13 GB，可建 p3 挂 `/data` 或 `/opt`，应用和数据放那里。
- **不要**在板子上跑 GCC；128 MB / 500 MHz 编译大项目不现实。

---

## 9. 更新组件

### 9.1 只换内核/DTB

```bash
sudo mount /dev/mmcblk0p1 /mnt
sudo cp artifacts/zImage /mnt/
sudo cp artifacts/at91-sama5d27_diy.dtb /mnt/
sync
sudo umount /mnt
```

### 9.2 只换 rootfs

- Buildroot：重新生成 `artifacts/rootfs.ext4`，刷 p2，或重新刷整卡。
- Alpine：`./alpine/build-alpine-rootfs.sh`，或直接在板上 `apk upgrade`。

### 9.3 更新 QSPI bootloader

板上（已从 SD 启动）：

```bash
mount /dev/mmcblk1p1 /mnt
cp /mnt/at91bootstrap-qspi.bin /root/
cp /mnt/u-boot.bin /root/
umount /mnt
/root/flash-qspi.sh
```

然后配置 BCW（本仓库不包含 SAM-BA 二进制，需要自行下载并设置 `SAMBA` 路径）：

```bash
SAMBA=${SAMBA:-/path/to/sam-ba/sam-ba}
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c readcfg:fuse
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c \
  writecfg:bureg0:EXT_MEM_BOOT,QSPI1_IOSET2,QSPI0_DISABLED,SPI0_DISABLED,SPI1_DISABLED,NFC_DISABLED,SDMMC0_DISABLED
$SAMBA -p serial:/dev/ttyUSB0 -b sama5d27-som1-ek -a bootconfig -c writecfg:bscr:bureg0,valid
```

BUREG0 掉电会丢；永久生效需要写 fuse：

```bash
$SAMBA ... -c writecfg:fuse:EXT_MEM_BOOT,QSPI1_IOSET2,QSPI0_DISABLED,SPI0_DISABLED,SPI1_DISABLED,NFC_DISABLED,SDMMC0_DISABLED
```

写 fuse 不可逆，确认后再做。保留 SDMMC1 使能，带 `BOOT.BIN` 的 SD 卡仍可恢复。

---

## 10. 故障排查速查

| 现象 | 先查 |
|---|---|
| 串口完全无输出 | USB-C 数据线、CH340E、24 MHz 晶振 C22/C23 |
| `RomBOOT` 循环 | at91bootstrap 没读完 u-boot.bin；重刷整卡、换卡 |
| `DRAM: 0 Bytes` | U-Boot DTS 的 `/memory` 节点 |
| 内核卡在 `sched_clock` | TCB `timer@0/1` 子节点 |
| 内核卡在 `Starting kernel` | 开 `DEBUG_LL`/`EARLY_PRINTK` 看早期日志 |
| `MDIO device at address 7 is missing` | PHY 实际地址 0，用 `mii info` 确认 |
| `JBD2: no valid journal superblock found` | 换 SD 卡；检查 25 MHz SD 时钟 |
| `PTY allocation request failed on channel 0` | Alpine 的 `devfs` 未在 sysinit；检查 `/proc/mounts` 是否有 devpts |
| `VFS: Unable to mount root fs` | 分区表/rootfs 是否完整；`b302` 单位是 1024 字节块 |
| 首次启动自动重启一次 | 正常，扩容流程 |
| `regulatory.db` 加载失败 | 不用 WiFi 可忽略 |
| `UDC core: g_serial` | 不用 USB device 可忽略 |

---

## 11. 安全/生产化提醒

当前是 bring-up 配置，正式使用前至少做：

1. 改 root 密码，禁用密码登录，改用 SSH key；
2. CUPS 的 `Allow all` 收窄到局域网/指定网段；
3. 关闭不需要的服务（cups/avahi/chrony 按需）；
4. 如果要远程升级，考虑 A/B 分区 + RAUC/swupdate；
5. 如果要安全启动，使用 SAMA5D2 的 OTP fuse + 签名固件。

---

## 12. 参考

- 本仓库 `README.md`：完整硬件/构建/启动链/QSPI/恢复
- 本仓库 `CHANGES.md`：变更记录与踩坑时间线
- SAMA5D2 Series Datasheet DS60001476H
- SAMA5D2 SiP Datasheet DS60001484E
- KSZ8081RNA/RND Datasheet DS00002199D
- Linux mainline: `arch/arm/boot/dts/microchip/at91-sama5d27_som1*.dts*`
- at91bootstrap: `sama5d27_som1_eksd1_uboot_defconfig` / `sama5d27_som1_ekqspi_uboot_defconfig`
- U-Boot: `sama5d27_som1_ek_mmc1_defconfig`
- Alpine: <https://alpinelinux.org/>
