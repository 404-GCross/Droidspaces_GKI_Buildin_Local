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

镜像加速：菜单 `2` 可选直连（默认）、固定镜像、自定义 HTTP(S) 前缀或自动回退。自动模式依次尝试预设镜像和直连。支持全部测速和分别检查 Git、HTTP、GitHub API。个人设置写入 `.mirrors.conf`，优先于 `config/mirrors.conf`。

遇到临时网络错误时，Git 克隆最多重试 3 次，下载最多重试 5 次。带 SHA256 的文件支持本次下载内断点续传，不支持 Range 的服务器会从头下载。

源码拉取：菜单 `4` 从 [GKI-Kernel-Source_Fetch](https://github.com/404-GCross/GKI-Kernel-Source_Fetch) 的下载脚本读取 Release 标签，按实际可用的分卷列出版本。下载后逐卷校验，合并并核对 SHA256，复用菜单 `2` 的镜像设置。菜单 `5` 可以重新选择 `~/kernel-sources/` 中的完整包 `kernel-full-source-android16-6.12-81-2026-06.tar.zst` 或旧包 `kernel-source-android16-6.12-81.tar.gz`。需要 Python 3、`zstd` 等依赖（菜单 `3` 安装）。

选择压缩包后，脚本自动识别版本和补丁月份，构建结束时只清理本次解压的临时目录。自备源码请用菜单 `6` 选择包含 `common/` 的目录，再用菜单 `7` 指定版本。手动目录会被原地修改。

Droidspaces：菜单 `9` 中，6.12 以下可选择 `678`、`123`、`345` 槽位，6.12 及以上直接开关。切换内核时，已开启的容器支持会在 `on` 和 `678` 之间自动转换。若补丁与源码冲突，构建会停止，建议按设备适配情况更换槽位并使用干净的源码重试。

NTSync：菜单 `N` 可独立开关，无需先启用 Droidspaces。菜单 `9` 启用容器时也会询问是否同时启用。完整驱动会被保留，6.12 仅支持信号量的实现会被升级。6.18 直接使用已有完整驱动。

安全修复：启用 Droidspaces 时默认开启 GhostLock 修复链，可在菜单 `A` 调整。旧配置中的 `USE_CVE` 仍可读取。

内建 Root：菜单 `8` 可选 NoRoot、BakaSU（兼容旧配置 `ReSukiSU`）、[SukiSU-Nova](https://github.com/SukiSU-Nova/SukiSU-Nova)（兼容 `SukiSU`、`SukiSU-Ultra`）或官方 KernelSU。Stable 对应 `main`，Dev 对应 `dev`。复用手动源码时，已有的 `KernelSU/` 必须是所选仓库和分支的完整 Git 检出。Nova 的 `dev` 也需要 `main` 或 `origin/main` 的历史用于计算版本；编译日志可识别版本号时优先采用实际值。菜单 `A` 可预选 Nova 的 KPM，默认关闭，集成后根据 Kconfig 复核。

选择非 NoRoot 变体后可以设置管理器下载模式（`.build_config` 中的 `MANAGER_MODE`）：

- `links`（默认）：仅显示官方 Release 和 Actions 链接。
- `match`：按版本号匹配公开 Release，未匹配时用已登录的 GitHub CLI 查询同一提交的成功 Actions 构建。需要认证的请求直接访问 GitHub。找不到对应 APK 时显示手动下载链接。
- `latest`：下载最新正式版；版本号不同时会给出提示。

脚本检查 APK 文件结构、ARM64 动态库、ZIP 完整性及 Release 提供的 SHA256。管理器单独保存在 `manager/` 下，下载失败不影响内核产物。

菜单 `A` 还可配置新版多文件 Re-Kernel 驱动以及 ZRAM 增强（仅 5.10 至 6.6）。

菜单 `0` 可设置构建时间和内核名。版本名可输入后缀（如 `-GCross`）或完整版本，支持中英文、数字及 `_.+@-`。完整版本最多 64 个 UTF-8 字节，超限可重新输入、截断后缀或恢复默认。构建前按源码实际子版本复核，使用自定义名称时还会核对 Image 中的版本。

### 构建产物与排错

每次编译使用独立的 `dist` 目录。脚本检查 ARM64 `Image` 文件头，并比对刷机包内的镜像与本次产物。完成校验后才替换输出目录下的 `Image` 和同名 AnyKernel3 包，不清空其他文件。失败后目录里可能仍有上一次成功构建的产物，请以本次退出码和日志为准。

`./build_kernel.sh --quick` 复用上次配置。每次构建在输出目录的 `logs/<时间戳.随机标识>/` 保存 `build.log`、`build-info.json` 和 `build-info.txt`。报告记录阶段、退出码、版本、依赖提交、功能配置、补丁状态和产物信息。已进入配置阶段的构建还会保留 `config.diff`，补丁冲突时查看 `patch-rejects/`。

成功构建会同时更新输出目录的两份报告和 `SHA256SUMS`。在输出目录执行 `sha256sum -c SHA256SUMS` 即可校验本次产物。失败构建的报告只保存在当次日志目录，避免把旧文件计入本次结果。

本地离线回归测试：`python3 -B -m unittest discover -s tests -v`（使用模拟编译器和下载，不生成可刷入内核）。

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
