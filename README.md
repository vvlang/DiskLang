<p align="center">
  <img src="Assets/AppIcon-1024.png" width="112" height="112" alt="DiskLang Icon" />
</p>

<h1 align="center">DiskLang</h1>

<p align="center">
  专为 <strong>macOS 14+</strong> 打造的原生 Swift + SwiftUI 硬盘分区管理、数据恢复、坏道检测与磁盘性能基准测试工具
</p>

<p align="center">
  <a href="https://github.com/vvlang/DiskLang/releases/latest"><strong>📦 下载最新 macOS .dmg 发布版</strong></a>
</p>

---

## 📸 软件截图

### 1. 磁盘与分区管理（彩色分区布局条 + 右键菜单 + GPT / 扇区检查器）
![DiskLang 分区管理](Assets/screenshots/01-partitions.png)

### 2. 数据恢复（文件签名雕刻恢复 & 丢失分区扫描）
![DiskLang 数据恢复](Assets/screenshots/02-recovery.png)

### 3. 坏道检测与表面测速网格（& S.M.A.R.T. 健康监测）
![DiskLang 坏道与 S.M.A.R.T. 诊断](Assets/screenshots/03-diagnostics.png)

### 4. 磁盘测试（顺序 / 4KB~4MB 十一档梯级 / 4K QD1 & QD32 / 扩容检测 / 老化测试）
![DiskLang 磁盘测试](Assets/screenshots/04-disk-test.png)

---

## ✨ 核心功能

1. **🗂 磁盘与分区管理（仿 DiskGenius 交互）**
   - 物理磁盘、APFS 容器/宗卷、虚拟磁盘完整拓扑树 + **彩色比例分区布局条**
   - 全位置**右键上下文菜单**（分区条、分区表格、左侧设备树均支持右键直接操作）
   - 支持 **快速多分区（1~8 分区一键划分）**、拆分/新建分区、格式化（APFS / ExFAT / FAT32 / HFS+）、无损调整大小、删除分区、挂载/卸载、更改卷标、文件系统校验与急救（Verify/Repair）、安全扇区清零、整盘重建 GPT/MBR 分区表
   - 内置 **系统启动盘防误删保护** 与 **操作前底层命令预览**

2. **🔍 数据恢复与丢失分区搜索**
   - **按文件类型雕刻恢复**：原始扇区扫描提取 JPEG / PNG / GIF / PDF / ZIP·Office / MP4 / MP3 / SQLite，一键导出恢复
   - **丢失分区搜索**：扫描 APFS 容器超级块（`NXSB`）、ExFAT / FAT32 / NTFS 引导扇区、HFS+ 卷头与备份 GPT 表头

3. **🩺 坏道检测与 S.M.A.R.T. 健康监测**
   - 仿 DiskGenius **彩色块状表面测速网格**（实时绿/黄/橙/红状态与平均吞吐速度）
   - **S.M.A.R.T. 硬盘健康报告**：原生 `diskutil` + 自动联动 `smartctl`（`brew install smartmontools`）读取温度、通电时长、SSD 寿命损耗与介质错误

4. **🚀 磁盘测试（完整合并 MyDiskTest 核心引擎）**
   - **Direct I/O 防作弊引擎**：macOS `F_NOCACHE` + `F_RDAHEAD=0` + `F_FULLFSYNC` 绕过系统缓存直达物理介质
   - **全项读写基准测速**：顺序 1MB 持续读写 + **4KB~4MB 十一档传输块梯级测速** + **4K 随机 QD1 / QD32 并发 IOPS 与延迟**
   - **⚡ 扩容与完整性校验**：写入带批次 ID、逻辑偏移与 64 位校验和的非压缩数据，绕过缓存回读比对，精准识别扩容回绕（🟣）与全零黑洞（🔴）
   - **🔥 多轮老化 / 拷机测试** + **一键导出 Markdown 测试报告**

5. **🧬 底层扇区十六进制、GPT 分区表与镜像克隆**
   - 完整解析 **MBR (LBA 0)**、**GPT Header (LBA 1)** 与 **128 项 GPT 分区表（Type GUID 名称 + UTF-16LE 分区名）**
   - 支持 LBA 翻页跳转、**Hex / ASCII 扇区关键词搜索**、`.ptbak.json` 分区表备份
   - 内置 **虚拟磁盘沙盒（`.dmg` 创建/挂载/销毁）**、外部 `.dmg`/`.img`/`.iso` 镜像加载、磁盘/分区镜像备份与 `asr` 卷克隆

---

## 🛠 本地构建与打包

```bash
# 运行单元测试
swift test

# 直接运行开发版
swift run DiskLangApp

# 一键打包 DiskLang.app 与发布版 .dmg
CREATE_DMG=1 ./scripts/build_app.sh
open dist/DiskLang.app
```

---

## 📄 开发者与开源协议

- **开发者**：AIYeon
- **GitHub**：[https://github.com/vvlang/DiskLang](https://github.com/vvlang/DiskLang)
- **版权所有**：Copyright © 2026 AIYeon. All rights reserved.
- **开源协议**：[CC BY-NC-SA 4.0（署名-非商业性使用-相同方式共享 4.0 国际许可协议）](LICENSE)
  - ✅ **必须保留署名**：任何分发或二次开发均不得去除原作者 **AIYeon** 署名与版权声明
  - 🚫 **严禁商业用途**：未经作者书面授权，禁止用于任何商业销售、收费分发或盈利性服务
  - 🔁 **相同方式共享**：衍生修改版本必须沿用相同协议开源
