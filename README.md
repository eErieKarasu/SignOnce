<h1 align="center">
  <picture>
    <source media="(max-width: 680px)" srcset="assets/readme/hero-mobile.webp">
    <img src="assets/readme/hero.webp" width="100%" alt="SignOnce 在 Mac 菜单栏为 iPhone 应用续签。示例面板中，Harbor 可以更新或续签，晨间日记只有续签按钮。">
  </picture>
</h1>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#续签与更新">续签与更新</a> ·
  <a href="#常见问题">常见问题</a> ·
  <a href="Docs/Verification.md">验证记录</a>
</p>

**SignOnce** 在 Mac 菜单栏管理你用 Xcode 装到 iPhone 上的个人应用。手动和自动续签都只用**上次确认安装的源码快照**。新功能写到一半也可以先续签，等改好后再点「更新应用」。

> **0.1 本机试用版**　已在 Apple Silicon Mac 上验证项目发现、真机只读查询和模拟器覆盖安装。使用真实开发账户签名、真机覆盖安装和提前延长有效期仍待验证。建议先用下方的独立测试工程。

## 快速开始

需要 macOS 14 或更高版本和完整的 Xcode。在项目根目录运行以下命令，构建并打开 SignOnce。

```sh
Scripts/build.sh &&
  open dist/SignOnce.app
```

1. **准备测试工程**　在 Xcode 登录 Apple 账户，配对 iPhone 并在手机上开启开发者模式。打开 [SignOnceProbe](Examples/SignOnceProbe/SignOnceProbe.xcodeproj)（需 iOS 17 或更高版本），为 Release 配置自动签名和独立的应用标识。
2. **添加项目**　点击菜单栏的[钢笔尖图标](Docs/Images/Icons.png)，在「自动发现项目」中搜索 SignOnceProbe。若工程没有设置开发团队，点「选择…」或输入 10 位团队 ID。核对路径和 Scheme 后点「添加」。这一步不会修改工程、构建或安装。
3. **安装应用**　SignOnce 确认目标 iPhone 上还没有这个应用后，点「安装应用」。核对设备、团队、版本和工程目录，再点「信任并安装」。打开测试应用，点几次「加一」，下次续签或更新后就能检查计数是否保留。

**只使用可信的工程。** SignOnce 会复制 `.xcodeproj` 所在目录来保存快照，构建脚本以当前用户身份运行。请为工程准备独立目录，移出无关文件和私密资料。

## 续签与更新

假设你改了示例项目 **Harbor** 里的一个 Swift 文件，版本号和构建号仍是 `2.1.0 (48)`。SignOnce 会比较文件内容，所以面板上同时显示两个按钮。

| 操作 | 构建来源 | 带入改动 |
| --- | --- | :---: |
| **一键续签** | 已确认的快照 | 否 |
| **更新应用** | 本地源码 | 是 |

图中的另一个示例「晨间日记」只有「一键续签」，因为本地工程与已确认的快照一致。

安装和更新时，SignOnce 先把你确认的本地源码保存为快照，再从快照构建。只有安装回执和设备版本都核对通过，SignOnce 才会用这份快照续签。

**自动续签**　SignOnce 运行时默认每小时检查一次，剩余有效期不超过 **72 小时** 就尝试续签。手动续签可以随时发起。两种方式都要求新签名的有效期更长，否则保留当前安装，稍后重试。

**应用扩展**　小组件、实时活动等内嵌扩展随主应用一起安装、更新和续签。SignOnce 分别检查每个签名和描述文件，以**最早到期时间**计算剩余有效期。比如主应用还有 5 天、小组件还有 2 天，面板会显示剩余 2 天，自动续签也会按 2 天判断。

## 常见问题

<details>
<summary>哪些工程可以添加？找不到项目怎么办？</summary>

SignOnce 可以管理同一部 iPhone 上的多个应用。每个 iOS 工程支持一个主应用、多个内嵌应用扩展和测试目标。主应用和扩展的 Release 须启用自动签名。应用标识、版本号和构建号可以写在工程构建设置或工程目录内的 `.xcconfig` 中。暂不支持独立 workspace、外部源码目录、符号链接或未锁定的远程 Swift 包。

请选主应用的 Scheme。扩展须由该主应用嵌入 `PlugIns` 目录，使用同一个开发团队和独立的应用标识，例如 `com.example.app.widget`。添加前可在发现页查看扩展名称，安装或更新前可核对扩展标识和版本。可用 [WidgetProbe](Examples/WidgetProbe/WidgetProbe.xcodeproj) 测试小组件。

**开发团队**　优先使用工程指定的团队。未指定时，可从本机开发证书或已管理项目提供的候选中选择，也可以手动输入。添加后，团队 ID 保存在 SignOnce 的项目记录中，可在「版本历史与诊断」中查看。工程改用其他团队时，SignOnce 会停止用本地源码安装或更新。

**配置提示**　「缺少」表示未找到所需的字段或文件。「暂不支持解析」表示 SignOnce 无法确定实际取值，例如签名或版本依赖条件设置、未解析的变量或工程外的配置文件。请在 Xcode 检查对应的 Release 构建设置。

SignOnce 启动时通过 Spotlight 查找已索引的 `.xcodeproj`，搜索结果只保存在内存中。按 <kbd>⌘F</kbd> 打开[发现页](Docs/Images/Discovery.png)，按名称、应用标识或路径筛选。若显示「暂不可添加」，按提示修正后按 <kbd>⌘R</kbd> 重新搜索。未被索引的工程可按 <kbd>⌘O</kbd> 手动选择。

</details>

<details>
<summary>手机上已有应用，为什么没有续签按钮？</summary>

设备离线或安装结果待核实时，SignOnce 会暂停覆盖。用 USB 或无线方式重新连接后，在项目的「…」里点「重新检查」。

对于其他工具安装的开发版，先停止原有续签任务，避免两个服务同时覆盖同一应用。再点「核对更新来源」，确认源码并完成更新后才能续签。

</details>

<details>
<summary>如何暂停续签或查看上次结果？</summary>

菜单栏的笔尖变成感叹号时，打开面板查看提示。在项目的「…」里可以暂停或恢复自动续签，打开「版本历史与诊断」查看每次操作的结果。退出 SignOnce 会停止后台检查。

登录时启动和系统通知默认关闭，仍待实测。建议先把应用放到固定位置，再从齿轮菜单开启。本地构建使用本机签名，未经 Developer ID 签名和公证。

</details>

<details>
<summary>快照存在哪里？移出管理会卸载应用吗？</summary>

项目记录、设备标识和快照保存在 `~/Library/Application Support/SignOnce/`。快照会跳过版本控制目录、Xcode 用户状态、常见构建缓存和顶层 `build`。移出管理会删除项目记录，保留已保存的快照和手机上的应用。Apple 账户登录和双重认证由 Xcode 处理。

</details>

[浅色面板](Docs/Images/Projects.png) · [深色面板](Docs/Images/ProjectsDark.png) · [功能说明](Docs/Features.md) · [实现与验证记录](Docs/Verification.md)
