<div align="center">

# Droidspaces_GKI_Buildin_Local

**GKI 内核本地编译工具**


</div>




## 简介

由GKI内核云端编译项目[zzh20188/GKI_KernelSU_SUSFS](https://github.com/zzh20188/GKI_KernelSU_SUSFS)项目修改而来，专注于本地编译Droidspaces内核，带有镜像源使用功能，可以在无直连github的环境下拉取并编译GKI-Droidspaces内核。

支持的内核版本：5.10-6.18（GKI）

注：脚本代码99%由claude code+deepseek生成，应该会有bug，有问题欢迎issues反馈

脚本截图：

<img width="999" height="509" alt="image" src="https://github.com/user-attachments/assets/18ceeef2-83c5-46ab-9a9a-ca43d9fecdc9" />


---

## 🚀 快速开始

1.克隆本项目到本地
```bash
git clone https://github.com/404-GCross/Droidspaces_GKI_Buildin_Local.git
```

2.进入项目文件夹
```bash
cd Droidspaces_GKI_Buildin_Local
```

3.给脚本授予运行权限
```bash
chmod +x build_kernel.sh
```

4.运行脚本
```bash
./build_kernel.sh
```

## 🛠 脚本功能

交互式脚本提供以下功能：

版本选择：支持 Android 12 ~ 17，内核版本 5.10 / 5.15 / 6.1 / 6.6 / 6.12 / 6.18

镜像加速：可以使用镜像源进行源码拉取以及编译中涉及的github项目拉取

自定义镜像：支持手动输入任意镜像 URL

源码拉取：菜单 `4` 调用 [GKI-Kernel-Source_Fetch](https://github.com/404-GCross/GKI-Kernel-Source_Fetch) 下载源码。菜单 `5` 可以重新选择 `~/kernel-sources/` 中的完整包 `kernel-full-source-android16-6.12-81-2026-06.tar.zst` 或旧包 `kernel-source-android16-6.12-81.tar.gz`。完整包需要 `zstd`（菜单 `3` 安装）。

选择压缩包后，脚本自动识别版本和补丁月份，构建结束时只清理本次解压的临时目录。自备源码请用菜单 `6` 选择包含 `common/` 的目录，再用菜单 `7` 指定版本。手动目录会被原地修改。

Droidspaces：菜单 `9` 中，6.12 以下可选择 `678`、`123`、`345` 槽位，6.12 及以上直接开关。切换内核时，已开启的容器支持会在 `on` 和 `678` 之间自动转换。若补丁与源码冲突，构建会停止，建议按设备适配情况更换槽位并使用干净的源码重试。

NTSync：菜单 `N` 可独立开关，无需先启用 Droidspaces。菜单 `9` 启用容器时也会询问是否同时启用。完整驱动会被保留，6.12 仅支持信号量的实现会被升级。6.18 直接使用已有完整驱动。

安全修复：启用 Droidspaces 时默认开启 GhostLock 修复链，可在菜单 `A` 调整。旧配置中的 `USE_CVE` 仍可读取。

内建 Root：菜单 `8` 可选 NoRoot、BakaSU（兼容旧配置 `ReSukiSU`）或官方 KernelSU，Stable 对应 `main`，Dev 对应 `dev`。复用手动源码时，已有的 `KernelSU/` 必须是所选仓库和分支的完整 Git 检出。KPM 仅在所选 BakaSU 源码声明 `CONFIG_KPM` 时提供。

菜单 `A` 还可配置新版多文件 Re-Kernel 驱动以及 ZRAM 增强（仅 5.10 至 6.6）。

自定义功能：可自定义内核版本名称，构建时间

### 构建产物与排错

每次编译使用独立的 `dist` 目录。脚本检查 ARM64 `Image` 文件头，并比对刷机包内的镜像与本次产物。完成校验后才替换输出目录下的 `Image` 和同名 AnyKernel3 包，不清空其他文件。失败后目录里可能仍有上一次成功构建的产物，请以本次退出码和日志为准。

`./build_kernel.sh --quick` 复用上次配置。日志保存在输出目录的 `logs/<时间戳.随机标识>/build.log`，补丁冲突时查看同目录下的 `patch-rejects/`。本地离线回归测试：`python3 tests/test_build.py`（使用模拟编译器和下载，不生成可刷入内核）。

## 📊 支持的内核版本
Android 12	5.10	43 / 66 / 81 / 101 / 198 / 246 / 256 等版本

Android 13	5.15	41 / 74 / 78 / 94 / 170 / 194 / 207 等版本

Android 14	6.1	25 / 43 / 57 / 68 / 129 / 162 / 172 / 173 / 176 / 182 等版本

Android 15	6.6	50 / 56 / 57 / 58 / 77 / 127 / 139 / 143 等版本。已接入三星 min_kdp 与小米 WiFi/蓝牙兼容处理，实际效果仍需设备验证。

Android 16	6.12	23 / 30 / 38 / 58 / 69 / 81 / 92 / 97 等版本。已加入 WiFi/蓝牙模块兼容处理和上游 EROFS LZ4 解压余量调整。HyperOS 4 循环重启问题仍待实机验证，暂不推荐米系设备刷入。

Android 17	6.18	21 / 32 / 39 等版本（新增适配，请先小范围测试）

菜单 `7` 标 `*` 的月度版本需要自备源码。`X` 是[下载脚本所用 Release](https://github.com/404-GCross/GKI-Kernel-Source_Fetch/releases/tag/all-full-kernel-sources-20260821-32436876080) 的 LTS 快照：5.10.264 / 5.15.211 / 6.1.176 / 6.6.142 / 6.12.92 / 6.18.32。同一子版本的月度包和 LTS 包按文件名后缀区分。


## 🔗 相关链接
原项目：[GKI_KernelSU_SUSFS - 自动化构建 GKI 内核 | 集成 KernelSU + SUSFS](https://github.com/zzh20188/GKI_KernelSU_SUSFS)

内核源码拉取项目：[GKI-Kernel-Source_Fetch](https://github.com/404-GCross/GKI-Kernel-Source_Fetch)

`min_kdp/` 源码及 ABI 符号补丁来自 [WildKernels/kernel_patches @ ea31ce9](https://github.com/WildKernels/kernel_patches/tree/ea31ce95ddeaaab38862b07ba021cdb412e127e0/samsung/min_kdp)。





## 许可证

本项目基于 [GPL v2](LICENSE) 开源。

内核源码、KernelSU等组件各自遵循其原始许可证。
