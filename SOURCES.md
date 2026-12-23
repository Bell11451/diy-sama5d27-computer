# 上游源码包

本仓库不提交 `src/` 下的源码树和源码压缩包。构建前把对应版本解压到 `src/`，目录名需与下表一致：

| 组件 | 源码包 | 解压后目录 | SHA256 |
|---|---|---|---|
| Linux | `linux-7.2.11.tar.xz` | `src/linux-7.2.11/` | `fd0fc479f983a8c05313f13e9c36330fe6651cf725396748c40d5cd93fa1e6a4` |
| U-Boot | `u-boot-2026.10.tar.gz` | `src/u-boot-2026.10/` | `f943a88389c8fd70a6b0d061a88267465e143c7ca6ea2b75837ab20f5b60c739` |
| at91bootstrap | `at91bootstrap-4.0.13.tar.gz` | `src/at91bootstrap-4.0.13/` | `d15c19af020b63f625d070a9f6f95e49898eae3810b5458861880c4d5bf776fe` |
| Buildroot | `buildroot-2026.08.tar.gz` | `src/buildroot-2026.08/` | `0d1aaec0dfd1272ccaea0084a03f9e5bff2018ea06bfd7cb61eaf3c5c7ca4027` |

来源：

- Linux: <https://www.kernel.org/>
- U-Boot: <https://www.denx.de/wiki/U-Boot/SourceCode>
- at91bootstrap: <https://github.com/linux4sam/at91bootstrap>
- Buildroot: <https://buildroot.org/download.html>

Alpine 的 `alpine-minirootfs-3.24.2-armv7.tar.gz` 不需要手动准备，
`alpine/build-alpine-rootfs.sh` 会在缺失时自动下载并校验 SHA256。
