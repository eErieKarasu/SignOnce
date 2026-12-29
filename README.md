<h1 align="center">
  <picture>
    <source media="(max-width: 680px) and (prefers-color-scheme: dark)" srcset="assets/readme/hero-mobile-dark.webp">
    <source media="(max-width: 680px)" srcset="assets/readme/hero-mobile.webp">
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-dark.webp">
    <img src="assets/readme/hero.webp" width="100%" alt="SignOnce 在 Mac 菜单栏为 iPhone 应用续签。示例面板中，Harbor 可更新或续签，晨间日记只能续签。">
  </picture>
</h1>

**SignOnce** 是一款原生 macOS 菜单栏工具，为你用 Xcode 装到 iPhone 上的个人应用续签。你可以在菜单栏查看每个应用还有几天到期，随时点「一键续签」，也可以让 SignOnce 在后台自动处理。

**续签只用上次确认安装的源码。** 即使你正在开发新功能，也能先给手机上的版本续签，等代码写好再点「更新应用」。

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#核心功能">核心功能</a> ·
  <a href="#界面截图">界面截图</a> ·
  <a href="#为什么做这个项目">项目缘起</a>
</p>

## 快速开始

需要 **macOS 14 或更高版本**和完整的 **Xcode**。在仓库根目录运行以下命令，构建并打开 SignOnce。

```sh
Scripts/build.sh &&
  open dist/SignOnce.app
```

1. **选择工程**　点击菜单栏的[笔尖图标](Docs/Images/Icons.png)，在「自动发现项目」里找到自己的 iOS 应用，或按 <kbd>⌘O</kbd> 直接选择 `.xcodeproj`。
2. **添加项目**　核对路径和主应用的 Scheme。若 Release 未指定开发团队，选择团队或输入 10 位团队 ID。点「添加」后，应用就会出现在菜单栏面板中。
3. **连接 iPhone**　在 Xcode 登录 Apple 账户并配对 iPhone，在手机上开启开发者模式。确认工程的 Release 配置已启用自动签名。

> 目前在 iPhone 上只验证了设备识别和应用查询。真实账户签名、真机安装和延长有效期[仍待验证](Docs/Verification.md#仍需真机验收)，建议先用独立的测试应用。

添加项目不会自动安装。首次使用时，按手机上的安装状态选择操作。

- **尚未安装**　点「安装应用」，核对设备、团队和源码目录，再点「信任并安装」。
- **已用 Xcode 安装**　点「核对更新来源…」，确认要用本地源码覆盖手机上的版本后再更新。若有其他工具在续签，请先停止原任务。

只添加可信的工程。SignOnce 会复制 `.xcodeproj` 所在目录来保存快照，构建脚本会以你的身份运行。

## 核心功能

| 操作 | 构建来源 | 用途 |
| --- | --- | --- |
| **安装应用** | 本地源码 | 首次安装 |
| **一键续签** | 已确认的快照 | 延长有效期 |
| **更新应用** | 本地源码 | 带入新改动 |

- **自动续签**　运行时默认每小时检查一次，从到期前 **72 小时**开始尝试续签。手动和自动续签都只在有效期延长时覆盖安装。
- **源码快照**　安装或更新时保存你确认的工程文件。只有安装回执和设备版本都核对通过，后续续签才会使用这份快照。
- **多应用管理**　同一部 iPhone 上的应用可以分别暂停或恢复自动续签。在「版本历史与诊断」里查看每次操作的结果。
- **应用扩展**　小组件随主应用一起续签，按最早到期时间计算。主应用还剩 5 天、小组件还剩 2 天，就按 2 天安排续签。

## 界面截图

下面是使用示例项目截取的 Mac 界面。在「自动发现项目」中选择工程，更新前可以核对设备、版本和小组件。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/discovery-dark.png">
    <img src="assets/readme/discovery.png" width="390" alt="自动发现项目，列出 Harbor 和晨间日记的工程位置、开发团队及内嵌扩展">
  </picture> &emsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/update-dark.png">
    <img src="assets/readme/update.png" width="390" alt="更新应用，核对 Harbor 的当前版本、即将安装的版本、源码快照及 HarborWidget 小组件">
  </picture>
</p>

## 为什么做这个项目

一键续签最初是给一个自用的 iPhone 应用写的。整理续签脚本时，发现开发目录和续签副本的版本号、构建号完全一样，但 **13 个同名 Swift 文件的内容不同**。

手机上的应用快到期了，Mac 上的新功能可能才写到一半。这时直接用本地工程重新构建，就会把没写完的改动也装到手机上。

这就是 SignOnce 把「续签」和「更新」分成两个按钮的原因。把它做成独立的菜单栏应用后，其他个人项目也能共用这套续签流程。

---

[功能与工程要求](Docs/Features.md) · [实现与验证记录](Docs/Verification.md)
