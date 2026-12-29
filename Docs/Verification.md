# SignOnce 0.1 实现与验证记录

2026 年 12 月 29 日 · 本机 macOS 27.3.1、Apple Silicon、Xcode 27.2

## 实现入口

| 文件 | 责任 |
| --- | --- |
| [App.swift](../Sources/SignOnce/App.swift) | 菜单栏图标、面板生命周期、后台检查、睡眠唤醒、通知和登录项 |
| [AppIcon.icon](../Resources/AppIcon.icon)、[SignOnceIcon.swift](../Sources/SignOnce/SignOnceIcon.swift) | App 图标的矢量图层、菜单栏的两种单色状态和面板标志 |
| [Panel.swift](../Sources/SignOnce/Panel.swift)、[ProjectsUI.swift](../Sources/SignOnce/ProjectsUI.swift)、[Settings.swift](../Sources/SignOnce/Settings.swift) | 项目列表、剩余时间、发现、更新确认、诊断、历史与设置 |
| [Model.swift](../Sources/SignOnce/Model.swift) | 安装状态、操作可用性、外部冲突与 72 小时决策 |
| [ProjectSearch.swift](../Sources/SignOnce/ProjectSearch.swift) | Spotlight 全局查询、后台刷新与并发查询合并 |
| [Projects.swift](../Sources/SignOnce/Projects.swift) | 静态解析工程、Scheme 选择、输入摘要、快照保存与完整性检查 |
| [Engine.swift](../Sources/SignOnce/Engine.swift) | 串行任务、进程锁、持久化、安装前复查、回执和中断恢复 |
| [Toolchain.swift](../Sources/SignOnce/Toolchain.swift) | 超时与错误归类、Xcode 和设备命令、代码签名与描述文件检查 |

## 本次结果

| 验证方式 | 结果与范围 |
| --- | --- |
| Release 打包 | 生成 arm64 应用，Info.plist 与本机签名校验通过。实际启动后菜单栏可操作，未开启登录项或系统通知 |
| macOS 交互 | 实际打开主面板、设置页、文件选择器，验证扫描文件夹和直接选择工程两条路径。未设置团队的工程有明确提示 |
| 界面渲染 | 以示例项目渲染首次使用、浅色与深色列表、设置、发现及更新确认。检查了控件的辅助功能名称。尚未用 VoiceOver 全流程操作 |
| [Swift 测试](../Tests/SignOnceTests) | 启用界面渲染和只读设备检查后 27 项通过，0 失败，0 跳过。安装、更新、续签和签名异常测试使用替身或构造数据 |
| 只读真机查询 | 由 SignOnce 的命令封装识别了已配对的无线 iPhone，排除模拟器，并查询独立测试标识。未调用真机安装或签发命令 |
| iOS 构建 | SignOnceProbe 通过通用 iOS 设备的无签名 Release 构建 |
| iOS 模拟器 | 在独立的 iOS 18.4 模拟器上用 simctl 依次安装构建 1 和 2，回读构建号，验证首版 Documents 中的测试文件完整保留。测试后清理该模拟器 |

## 全局发现补充验证

启用 `SIGNONCE_RENDER=1 SIGNONCE_SPOTLIGHT=1` 后，36 项通过、0 失败，跳过单独启用的只读真机查询。启动路径通过本机 Spotlight 索引发现了未配置开发团队的 SignOnceProbe。独立临时工程覆盖多位置搜索、重复结果、忽略缓存和快照、名称与路径筛选、手动选择、索引失败、刷新间隔和添加前复查。界面渲染使用示例数据，测试没有接管任何项目。

在打包应用中实际打开「自动发现项目」，按名称筛选 SignOnceProbe、重新搜索并清空筛选，验证列表恢复。应用与测试进程能访问的 Spotlight 范围可能不同。本次应用看到了 4 个 iOS 工程，测试进程还看到了「文稿」中的 50 个工程。没有更改系统权限。未被索引或授权的目录可通过「选择项目」另行扫描。

## 图标验证

<img src="Images/Icons.png" width="560" alt="浅色和深色外观。每组从左到右为 App 图标、菜单栏常态和需要处理的状态。">

用 Icon Composer 检查了默认、深色、透明和着色外观。已从打包结果回读 10 个 ICNS 尺寸，确认系统可以识别新图标。旧版 Xcode 的打包脚本复用相同的 SVG 图层，在本机验证了导出，未在旧系统实测。

原生菜单栏按钮使用 18 点模板图像。渲染测试核对了 1×、2× 下的透明背景、两种状态的图形差异和辅助功能名称。

## 如何复验

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
SIGNONCE_RENDER=1 SIGNONCE_SPOTLIGHT=1 swift test
SIGNONCE_RENDER=1 SIGNONCE_LIVE_PROBE=1 swift test
Scripts/check-probe.sh
Scripts/check-simulator.sh
Scripts/build.sh
codesign --verify --deep --strict dist/SignOnce.app
```

普通测试会跳过界面渲染、Spotlight 实际查询和真机查询。界面预览写入 `.build/Previews/`。Spotlight 实测要求测试工程所在目录已被索引。真机查询要求一部配对、开发者模式可用且当前在线的 iPhone。模拟器脚本需要本机已安装支持 iPhone 16 的 iOS 模拟器运行时。两个脚本都使用工程副本和独立构建目录。

## 仍需真机验收

1. 在 Xcode 中为 [SignOnceProbe](../Examples/SignOnceProbe/SignOnceProbe.xcodeproj) 选择测试团队和独立应用标识。首次安装前确认设备、账户配额和来源。避免使用已由其他续签服务维护的标识。
2. 用 SignOnce 安装，核对应用版本、安装回执与签名日期。打开测试应用增加计数。只修改文案，保持版本号不变，确认「一键续签」和「更新应用」同时出现。
3. 在到期前测试手动和自动续签。核对新包有效期确实延长、文案未引入开发改动、计数保留。若 Xcode 沿用旧日期，预期不覆盖且不更新上次续签时间。记录跨到期窗口的结果。
4. 确认更新，验证新文案生效，计数仍保留。下一次续签应使用更新后的快照。测试断线、锁屏、登录失效、唤醒及待核实状态恢复。
5. 在固定安装位置单独验证登录启动和系统通知，观察后台任务至少两个七天周期后再评估是否接管已有应用。

## 边界

- 本版不移动或删除共享描述文件缓存。提前换签取决于 Xcode 的实际签发结果，尚无 SignOnce 真机延长期限的证据。
- 签名核验使用系统 codesign 和 security cms，并核对应用标识、团队、开发权限、目标设备及到期时间。描述文件结构可能变化，无法核对时停止安装。参见 [Apple TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)。
- 检测外部更新依赖设备返回的开发版标志、版本、构建号和安装位置。若外部操作未改变任何可见字段，无法据此证明手机源码相同。安装结果不明时先检查，缺失可信回执时需人工结束核实并重新确认来源。
- 快照保证复用已保存的工程文件，不保证跨工具链的二进制一致性。自定义脚本仍可能访问工程外的文件或网络。只管理可信的自包含工程。
