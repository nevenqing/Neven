# Neven 更新与构建保留

以下设备更新流程仅供 main 个人版使用。公开内测请切到 beta/testflight 目录，正式送审请切到 release/1.0 目录。美区 App Store 首发使用[独立的公开版准备与验收流程](public-release.md)。两者的应用标识、云库、共享组、快捷入口及版本分别管理。

日常在项目根目录运行 `python3 scripts/release.py`。触发时机是一次改动通过验证、准备交付时。普通编辑、临时测试和 Xcode 的 Run 操作不会推送代码。

| 场景 | 命令 |
| --- | --- |
| 检查项目状态及已保留的构建 | `python3 scripts/release.py check` |
| 仅发布代码 | `python3 scripts/release.py publish -m "修复输入框定位"` |
| 更新 Mac | `python3 scripts/release.py update mac` |
| 更新 iPhone 与 Apple Watch | `python3 scripts/release.py update iphone watch` |
| 三端一起更新 | `python3 scripts/release.py update mac iphone watch` |
| 只编译留存，暂不安装 | `python3 scripts/release.py update iphone watch --build-only` |
| 推送中断后继续 | `python3 scripts/release.py retry` |

## 图标设计与验收

新功能从现有图标中选择。同一个功能在 Mac、iPhone、Apple Watch、分享扩展、小组件和菜单里采用相同的轮廓，选中时沿用该模块的选中版。历史文件名中的 Neven 保持兼容。

| 用途 | 统一入口 | 设计要求 |
| --- | --- | --- |
| 品牌 | `BrandMark` / `BrandMarkArt` | 石墨色括号、蓝色笔触。深色背景提亮括号。菜单栏和单色表盘保留笔触轮廓。AI 专用 `AIEyeGlyph` 保留双眼。 |
| 笔记、任务、收藏、日记 | `NevenModule` | 同步更新 Mac 与 iOS 的常态、选中态共八张模板。任务列表的勾选框表示完成状态，不能代替模块图标。 |
| 速览、分类、日记来源 | `SidebarIcon` | 日期图标显示当天，复用同一套时间范围图标。保留用户自选符号、表情和颜色。 |
| 工具栏、菜单与操作 | `NevenActionIcon` | 优先使用枚举的 `image`、`control`、`label`。扩充共享库时使用 24 × 24 坐标、约 2 单位留白、1.95 基准线宽、圆端圆角，颜色由控件决定。截图专有标注工具沿用 `SnipIcon`。 |

Mac 常规图标 18 pt、菜单 16 pt、工具按钮热区 28 pt。iPhone 对应 22、19、44 pt。手表、紧凑菜单和状态栏按实际空间调整，保留可读的操作名称和辅助功能标签。系统强制指定符号名的快捷指令和控制中心、用户自选分类以及第三方来源标识按平台要求处理。不要在业务页面直接写 `Image(systemName:)` 或把固定图标名交给动态回退方法。

- 预览共享图标用 `ICON_PREVIEW="$TMPDIR/bracket-icons.png" zsh scripts/test-icons.zsh`。检查明暗两套、不同尺寸、遮挡和光学居中。修改笔触后用 `zsh scripts/test-icons.zsh --write` 重新生成品牌图标和表盘动作图标的三档资源，再运行普通检查。表盘使用命名图片，更新后在真机表盘核对声波、麦克风和括号图标。
- 改动截图工具时用 `SNIP_ICON_PREVIEW="$TMPDIR/bracket-snip.png" zsh scripts/test-screen-snip.zsh`。再用对应平台的界面测试查看真实上下文，特别是深色、禁用、选中和窄窗口。
- `release.py` 在发布前运行 `scripts/check_icons.py` 检查 Swift 调用、废弃资源和跨端模板。共享图标或品牌图形变动时自动加跑渲染测试。移动端构建后检查主应用、手表、分享、今日和表盘扩展中实际打包的图标。出现缺失、裁切或回退违规时先修正再发布。

## 发布流程

1. 先检查本次差异，运行相关测试。工作区内其他人尚未完成的改动应先分开。发布脚本检查分支、远端、暂存区、文件范围及常见私密信息，并记录源码树。构建和提交之间出现其他修改时会停止。
2. 在临时目录编译、验证签名。Mac 由原安装脚本替换并确认进程启动。移动设备由 Xcode 安装并回读应用标识、版本和构建号。多台设备时可以传 `--iphone-id` 或 `--watch-id`，不要把设备 ID 写入仓库。
3. 仅为有变化的源码创建提交，正常推送到 [nevenqing/Neven](https://github.com/nevenqing/Neven) 的当前分支，回读同一远端分支的提交号。公开范围包括三端源码、资源、工程、测试、发布脚本和列入清单的文档。新增的第三方依赖或其他未识别的工程文件先单独审查。不要把数据导出、敏感配置或签名材料放进源码。
4. 只替换本次核验成功的平台。最新构建由各自的 `.neven-release.json` 记录版本、提交和文件摘要。手机包内嵌的手表应用、扩展及调试符号随对应构建保存。

| 平台 | 唯一保留的发布构建 |
| --- | --- |
| Mac | `build/latest/mac/括号清单.app` |
| iPhone | `build/latest/iphone/SuishouJi.app` |
| Apple Watch | `build/latest/watch/SuishouWatch.app` |

请勿把个人文件放进这三个目录。发现未接管的目录、符号链接、额外文件或降级时，脚本会停止覆盖。测试资料、历史源码归档、已安装应用和用户数据不参与轮换。

## 失败处理

- 所有设备均安装失败时，保留上次成功构建。部分成功时，已核验的平台照常发布，失败平台保留旧版并单独报告。重新连接后只更新缺失的平台。
- 手机与手表换开发团队时，需要在同一个团队分别登记两台设备。手机能装上仍可能缺少手表的签名。联合更新时，脚本会根据明确指定或唯一配对的手表，先核对手机内嵌的手表应用和表盘扩展是否包含该设备。若缺少，刷新 Xcode 中对应的描述文件，重新构建后再安装。通过 iPhone 的 Watch 应用安装时，还要到新版「设置 → 手表录音」确认已配对。同名图标或单独编译成功都不能作为验收依据。
- 推送中断时，保留本地提交、`build/.neven-pending` 和上次成功构建。下次发布前会自动重试上次推送，也可以在网络恢复后执行 `retry`，无需再次安装。出现远端分叉时停止，先检查双方差异，将待处理目录另存到安全位置，协调合并后再从合并结果发布。禁止强推。
- 并行发布由本仓库的文件锁串行保护。普通预检不会提交代码或操作设备。

## 本地设置

使用 Python 3.9 及以上版本、Git 和已签名的 Xcode 环境。远端为 `https://github.com/nevenqing/Neven.git`，使用已登录且有推送权限的 GitHub 账号和 GitHub noreply 提交邮箱。用 `git config --local neven.autoPublish true` 启用旧版 Mac 脚本的发布联动。旧入口会在编译时记录源码树和安装包摘要，在本地应用启动验证通过后调用统一发布流程。单独编译不会触发推送。

流程本身的离线测试可用 `python3 -B -m unittest discover -s Tests -p 'test_release*.py'` 执行。测试使用临时 Git 仓库和模拟设备响应。

## 验证独立配置

Mac 个人版和两个日记辅助程序默认使用本机 Apple Development 证书。若有多个身份，可通过环境变量 `NEVEN_MAC_SIGN_IDENTITY` 指定原来的签名身份。安装时会核对原有团队和代码签名要求，发现不兼容或临时签名会在退出旧应用之前停止。首次从临时签名切换时，若系统询问已启用服务的钥匙串访问权限，请确认请求来自「此刻」后选择「始终允许」。无需重新填写密钥或切换日记授权。

可运行 `zsh scripts/test-mac-signing.zsh` 检查跨版本读取。这项测试在登录钥匙串中创建独立的随机测试项，验证未授权的签名被拒绝、匹配的新版可静默读取，然后由创建程序删除测试项。

日常发布仍使用个人配置。独立配置用于在无本机账号、无聊天导出、无 Codex 的场景中测试。使用全新临时目录运行 `zsh scripts/build-macos.zsh "$out" --standalone`，输出的应用使用独立的 bundle ID 和数据目录，不注册个人版日记代理，不包含日记数据库和后台启动辅助程序。此构建只供测试，不进入安装或正式构建轮换。

验证 AI 服务时，用 `zsh scripts/test-capture-model.zsh` 检查服务切换、密钥保存和连接验证。每台设备默认在本机处理。Mac 和 iPhone 需分别验证并启用 API。工作区对话和智能整理共用这项选择，旧版连接需更新授权才能用于工作区对话。自动日记沿用原计划和来源，只有在 Mac 的「自动日记」单独授权后才会使用已选 API，其他情况使用本机摘录。桌面智能体只用于用户主动提交的任务。

修改接入层时运行 `zsh scripts/test-workspace-intelligence.zsh`，同时核对两种配置的内容提供方、权限及剪贴板行为。运行 `zsh scripts/test-diary-flow.zsh` 和 `zsh scripts/test-codex-tasks.zsh`，再分别附加 `--standalone` 验证断开外部连接后的行为。测试使用隔离的替代服务，不向真实对话发送任务。

## Mac 本地 MCP

在「设置 → 任务与连接 → 外部 AI 访问」分别连接 Codex 或 WorkBuddy。应用会在对应客户端的用户配置中新增一个名为 nowdot 的 stdio 服务，不更改默认执行工具。若对话没有加载工具，请新建对话或重启客户端。WorkBuddy 还可以在输入框的连接器里选择 nowdot。保持 Mac 上的 NowDot 可运行，本地连接不支持远程客户端。

初次连接只允许新增、访问此连接新增的记录和回传已交接任务的结果。授权后可查询指定模块、读取小型本地图片或文本附件、追加正文、移动分类和完成单条任务。日记只读已保存的摘要，不提供原始来源或仅本机条目。客户端可将获准读取的内容交给远程模型处理。断开后，当前访问和未使用的回执立即失效。连接凭据保存在本机，勿分享客户端配置。应用仅记录最近 40 次访问的操作和状态。

执行 `zsh scripts/test-nowdot-mcp.zsh` 可在隔离的临时目录测试两套客户端配置、标准输入输出、编辑冲突、越权拦截和回执去重。测试不需要真实账号。

### TestFlight 内部测试

移动端正式安装和内部测试共用 com.neven.dotlist.mobile 及配套 App Group。由 TestFlight 安装同一标识的版本会替换新签名的开发版，沿用同一个正式私有库。旧个人版的标识不同，两者可并存，系统权限、钥匙串、表盘与快捷指令绑定不会自动转移。先确认付费团队和对应 App Store Connect 记录、内部测试组及自动分发设置。首次验证前不要打开自动上传。

- python3 scripts/testflight.py check 在临时目录进行无签名归档，核对五个组件。
- python3 scripts/testflight.py archive --team TEAMID 试签并验证，结束后清理归档。
- python3 scripts/testflight.py upload --team TEAMID 自动归档并仅上传内部测试。用真实团队编号替换 TEAMID。可不连接设备。上传后在后台检查处理状态和出口合规。
- 给 release.py update 进程设置 DOT_TESTFLIGHT_TEAM，成功安装移动端、核对 GitHub 并保留构建后会触发一次上传。未设置时保持原行为。仅编译、仅发布源码或仅安装 Mac 不触发。若云端上传失败，先核实后台，再单独重跑 upload。

签名与上传依赖本机 Xcode 账户。临时内测归档不替代 build/latest。Mac 个人版继续校验原团队与钥匙串访问，不能直接覆盖为不同团队的发行包。

## 正式 iCloud 同步

- 先在 Xcode 登录有权限的开发团队，在仓库本地运行 `git config --local neven.cloudTeam TEAMID` 或设置环境变量 `DOT_TEAM_ID`。请勿将账号、证书、描述文件或真实用户数据提交到仓库。
- 正式应用启用 `BRACKET_CLOUD` 和 `DOT_CLOUD`。Mac 主程序沿用原签名和资料目录。内嵌的 CloudRelay 与 iPhone 使用同一付费团队、同一容器 `iCloud.com.neven.dotlist` 的 Production 私有库及 `Bracket-v1` 区域。手表通过配对的 iPhone 中转。共享同一应用资料库的构建必须使用同一套环境和变更令牌。
- 首次启用前，核对 CloudKit Console 中生产环境已有 `DotPart`，字段为 `body`（Bytes）和 `blob`（Asset）。结构变更需先在独立开发环境验收、逐项审阅并单独确认。发布脚本不会自动部署结构、重置容器或发布到 App Store。
- 已用文件夹的用户升级后继续沿用旧设置。新用户可先在本机使用。在两端登录同一 Apple 账户后，通过「设置 → iCloud 同步」开启。旧版切换前应先让两端同步完成，备份本机资料、草稿和原同步文件夹，核对记录、删除标记、分类顺序、日记及附件。新手机签名与旧版并存时，只在新版继续录入，手表、分享扩展和快捷指令需对应新版。
- 验收时先从空目录拉取，逐项比对内容及附件摘要，再确认双方已收到本轮连接回执。回执仅说明对端读到测试标记。手机静默推送由系统调度，前台及回到应用时也会核对。设备离线时保留本地修改，切换 Apple 账户会停止合并。
- 暂停 iCloud 同步会保留本机资料和云端记录，原文件夹不会自动恢复。回退前备份最新资料，在已保存原位置的设备上选「旧版同步 → 恢复文件夹同步」，确认合并后再让旧版读取。原书签失效时需重新选取原来的私人文件夹。避免同时编辑两个版本。

## CloudKit 隔离验收

独立验证包仅启用 `BRACKET_CLOUD`，连接 Development 环境。两端从空白的应用资料库和同一次构建生成的随机验证区域开始，使用同一 iCloud 账号，测试内容全部由程序生成。请勿用真实资料库替代示例。

- 运行 `zsh scripts/test-cloud-replica.zsh` 检查本地合并和 CloudKit 记录格式。这个测试使用模拟传输，无法证明苹果服务器接受读写。
- 运行 `python3 -B scripts/cloud-trial.py "$临时目录/验证" --team "$开发团队" --phone "$手机UDID"`。目标路径必须尚不存在。Xcode 自动签名可能登记开发设备。省略两个参数可只检查未签名构建。
- 两端分别启动同一轮构建的独立 Pilot.app，保持前台。只有 iPhone 确认笔记、任务、收藏、附件和日记并写回，Mac 确认任务修改和分类排序，随后 Mac 删除并恢复同一条示例笔记，手机依次确认并回传，两端均显示 PASS 才算通过。每次重建都会分配新的验证区域，不要混用不同轮次。
- 隔离验证覆盖前台拉取、变更上传和本地恢复，正式切换需另测真机往返。苹果服务报错时，记录失败阶段和错误码，保留原同步路径，不要删除用户记录、重置容器或向生产环境发布结构。
