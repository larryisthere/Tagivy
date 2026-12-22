# AGENTS.md

Tagivy 是 AppKit 优先的 macOS 本地视频标签管理器。

## 事实在代码里

- 产品行为以当前代码和测试为准，不维护需求、设计、任务、验收或架构决策文档。
- 确认下来的行为用测试锁定（`Tests/`）；项目级规则用 `script/check_invariants.rb` 锁定。新增或改变规则时改这两处，不写文档或注释来说明。
- 用命名清楚的类型、常量和函数表达意图；注释只写代码无法表达的原因。
- 原型、调研和过程记录不进仓库。交互不确定时可以先做临时原型给用户看，确认后直接实现。

## 工程约定

- 主窗口、视频网格、标签树、多选、拖拽、菜单和窗口行为用 AppKit；SwiftUI 只用于设置、锁屏等辅助界面。
- 数据库用系统 SQLite3。
- 扫描、媒体解析和缩略图在后台执行，UI 更新回到 MainActor。
- 防御分支、fallback 和抽象要对应真实场景、已证实的故障或明确的安全风险。

## 改动范围

- 做用户要的事。过程中碰到的代码实现不理想，或不符合 macOS 原生规范，直接在同一个 PR 里改好，并写进 PR 描述。
- 不为此专门去翻无关的代码；想到的其他改进列在最后，由用户决定。
- 其他 agent 和审查工具的意见先对照代码核实，成立的才改。用户的建议不合理时，直接说明理由和替代方案。

## 界面文案

- 只给用户判断当前状态和完成下一步所需的最少信息，同一事实不重复表达。
- 不暴露 Bookmark、缓存、持续访问等实现概念，除非它影响用户的判断或恢复操作。

## 验证

```bash
# 项目级规则，会逐条列出
ruby script/check_invariants.rb
# 改动过程中：只跑相关的测试类
xcodebuild -project VideoTagManager.xcodeproj -scheme VideoTagManager -configuration Debug -derivedDataPath .build/DerivedData -only-testing:VideoTagManagerTests/<测试类> test
# 收尾：全部测试
xcodebuild -project VideoTagManager.xcodeproj -scheme VideoTagManager -configuration Debug -derivedDataPath .build/DerivedData test
```

- 全部测试在收尾时跑一次。PR 的 CI（GitHub Actions，Xcode 27 runner）会跑，算这一次；CI 排队或很慢时直接在 Mac 上跑。`github_release` 自己会跑全部测试，发布前不用另跑。
- 失败后只重跑失败的测试；已经通过、代码没变的不重跑。没有要求时不做基准测试或新旧对比。
- 数据格式迁移、文件访问和难复现的问题，按需要多查，不受上面两条限制。
- 自动化测试只用合成数据，不碰已安装的正式 App、真实资料库和用户原始文件。

## 用户验收

- 测试只证明它断言的内容。产品逻辑、交互和 UI 由用户验收。
- UI 和交互改动：在 Mac 上启动构建让用户自己试，并说明试哪几步，不用截图确认。启动前先退出其他测试构建，但不要打断用户正在试的那个。
- 用户要在真实资料库上试时，退出正式版，启动 Developer ID 签名的 Debug 版，不用提醒备份；只有数据格式变化会影响已安装版本时才先说明。

发布流程见 `docs/release.md`。

## 沟通

直接说结论，保持中立客观，从用户视角讨论产品问题。
