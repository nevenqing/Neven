# 括号清单 · 公开版首发准备

括号清单是 AI 时代的个人上下文管理工具。第一次使用只需要一部 iPhone。先随手记一条，随时能找回，整理前由用户确认。手表、Mac 和 iCloud 都是可选项。

## 本次发行范围

开发使用 main，公开内测使用 beta/testflight，美区 1.0 使用 release/1.0。每条线使用单独的工作目录，提交和推送前先核对所在分支。个人设备更新只从 main 执行。发布线仅按修复项引入经过验证的改动，禁止整批合并开发中的功能。

iPhone 和手表共享版本号。已上传的公开内测为 1.0（1），美区首个候选为 1.0（2），下次内测预留 1.0（3）。内测和商店共用 Apple 应用记录与公开版云库，上传前须核对两条线已使用的最高构建号。先处理 2，再上传 3，构建号不可重复。个人版的标识与云库独立。

本目录只运行内测流程。下文原有大陆发行方案为历史参考，内测脚本不操作商店销售范围。美国商店的首发策略与资料以 release/1.0 为准。

| 能力 | 首发公开版 | 已安装的个人版 |
| --- | --- | --- |
| 记录和查找 | 本机保存，可直接编辑、搜索、查看分类建议 | 沿用现有资料 |
| 同步 | 默认关闭。用户选择开启后，只使用公开版专用的 CloudKit 私有库 | 原云库、历史同步设置保持不变 |
| 语音 | iPhone 本机中文转写。缺少资源时先提示，可手动下载或单独选择录音附件 | 沿用原来的转写和服务授权 |
| 网页 | 默认不自动请求链接或打开网页，可逐条预览，也可在隐私设置中开启 | 沿用原逻辑 |
| 智能助手 | 默认使用本机智能。iPhone 与 Mac 可分别连接用户自己的兼容 API，主动发起问答、回顾、分类或任务提取 | 保留用户已配置的 API 与桌面工具 |
| 日记 | iPhone 可以手写。自动回顾本机内容依赖另行提供的 Mac 版保持运行 | 原定时任务、微信、飞书和本机来源照常使用 |
| 手势 | 保留动作和设置说明。手动绑定到新应用，公开版不带个人版预签名模板 | 个人快捷指令及表盘不改动 |

正式销售前，用真实发行签名和独立测试账户完成文末验收。测试与截图只用虚构资料。

## 用户自带 API Key

在「设置 → 智能助手 → 连接自己的 API」填写 HTTPS 接口地址、模型名称和自己的 API Key。接口需支持 OpenAI 兼容的 Chat Completions 和 JSON 对象输出。可填基础地址或完整的 `/chat/completions` 地址。没有预设服务商、内置密钥、开发者中转服务或额度销售。用户与所选服务商自行结算。

1. 首次打开使用本机智能，无需填写任何配置。测试连接时只向指定服务发送认证信息、模型名称和固定测试指令，可能产生服务商费用。测试成功不会启动服务。
2. 在确认页面核对接收域名和数据范围。点「同意并启用」后，密钥写入本机独立钥匙串，配置不会通过记录同步复制到其他设备。修改地址后重新填写密钥，不跟随请求重定向。
3. 用户主动提问、整理和回顾时可能发送问题、近期对话、相关记录文字、分类名、链接及附件名称。智能分类每条最多发送 800 字，建议由用户确认后才写入。未连接时仍可使用本机查找与分类。
4. 公开版不将录音、附件文件、自动日记、剪贴板历史或最近删除列表提交给该 API。新建、同步、转写和语音任务整理不触发外部调用。已存入普通笔记的转写文字与其他笔记一样，可被用户主动选入问答范围。
5. 切回「本机智能」停止后续调用并保留已验证配置。点已存服务可重新启用，删除连接会同时移除密钥。之前已发送的内容由接收方按其规则处理。

## 版本与身份

[公开版方案](../iOS/PublicRelease.plist) 记录主体类型、地区、价格、版本和外部模型开关。公开版构建从受控源码复制到临时目录，在临时工程为下列组件设置身份、权限、资源和编译条件 `BRACKET_PUBLIC_CN`。个人版的 Xcode 工程、配置文件、安装路径与 `build/latest` 不参与替换。不要把个人版的快捷指令模板、配对资料、导出数据或私有云记录复制给公开版。

| 组件或用途 | 公开版拟用标识 |
| --- | --- |
| iPhone | `com.neven.bracketlist.mobile` |
| 系统分享 | `com.neven.bracketlist.mobile.share` |
| 今日与实时活动 | `com.neven.bracketlist.mobile.today` |
| Apple Watch | `com.neven.bracketlist.mobile.watchkitapp` |
| 表盘组件 | `com.neven.bracketlist.mobile.watchkitapp.widgets` |
| Mac | `com.neven.bracketlist.mac` |
| 手机和分享扩展的 App Group | `group.com.neven.bracketlist.mobile.capture` |
| 手表与表盘共享的钥匙串组 | `$(AppIdentifierPrefix)com.neven.bracketlist.mobile.watchkitapp.faces` |
| iPhone 与 Mac 的 CloudKit 容器 | `iCloud.com.neven.bracketlist` |
| 链接跳转 | `bracketlist`、`bracketlist-watch`、`bracketlist-mac` |
| Mac 本地资料目录名 | `BracketList` |
| 可选模型服务的独立钥匙串名称 | `com.neven.bracketlist.capture-model.v1` |

新标识须在开发者后台确认可用。若需要改名，构建脚本、跨端代码、授权配置、测试和本表一起更新。不能借用现有个人版的容器来通过验证。

## 本地检查

在项目根目录运行。常规开发、个人版设备更新和公开版准备使用不同命令。

```sh
python3 -B scripts/public_release.py plan
zsh scripts/test-public-release.zsh
python3 -B scripts/test-public-iphone.py
python3 -B scripts/public_release.py check
```

- `plan` 核对临时工程、组件、权限、公开版资源和隐私清单，不编译。
- `test-public-release.zsh` 使用临时资料目录、合成记录与模拟同步，验证无外部模型入口时的隔离、入口开启时的授权流程、模拟问答和分类预览，并运行发行检查的失败用例。
- `test-public-iphone.py` 在 Apple 芯片 Mac 上先编译，再临时创建一台空白 iPhone 模拟器，验证首次打开、设置、拒绝非 HTTPS 地址、取消配置、本机保存、重启和搜索。需要已安装的 iOS 26 或更高版本模拟器。测试后只清理本次新建的设备与临时目录。
- `check` 顺序检查 iPhone、手表、扩展和 Mac。可用 `--target phone` 或 `--target mac` 单独检查。移动端归档不签名，Mac 仅作本地临时签名验证，不启动应用、不安装、也不发布。
- 日常的 `scripts/release.py update` 继续更新个人设备。原来的 `scripts/testflight.py` 用于个人身份的内部测试，不用于公开首发。

## 数据与权限核对

iPhone 通过「设置 → 偏好 → 隐私与数据」，Mac 通过「设置 → 通用 → 隐私与数据」查看离线说明。每一端的链接预览选项独立。正式发行资料会把隐私政策、支持链接及公开主体信息带进应用。

| 用户操作 | 数据流和需要确认的行为 |
| --- | --- |
| 新建记录、添加附件、填写日记 | 使用本地资料目录。用户主动开启同步后，与其 Apple 账户下的公开版私有库合并。关闭同步保留既有副本，删除时要考虑回收站和离线设备。 |
| 长按加号、手表录音 | iPhone 从 iOS 17 起可安装，手表从 watchOS 10 起可安装。本机中文转写需要 iOS 26 和可用的系统语音资源。单次录音成功保存文字后清理临时音频，明确保留为附件的音频例外。资源缺失或转写失败时提供重试。 |
| 表盘、双指录音、轻点背面 | 手表录音开关动作需要 watchOS 26。系统是否显示动作要用公开版真机核对。背面轻点由用户在系统中绑定并按选择读取最近截图或剪贴板。 |
| 全天记录 | 手动开启，核对持续录音提示、暂停、停止、失败恢复、原音清理。说明可能录到旁人，须先征得同意。 |
| 照片、相机、日历、地点停留 | 逐项按需授权。区分仅在本机查看的相册、用户主动加入的附件、日记里的日程及地点。地图坐标另行选择。拒绝权限后仍应能手工记录。 |
| 网页和图片 | 自动预览默认关闭。访问原网页或加载外部图片会连接对应网站。需说明第三方网页可以加载自己的资源。 |
| Mac 快速收集 | 剪贴板历史默认关闭。选词、截图和录屏按需授权。公开版不带个人版的聊天提取、桌面智能体中转或后台启动助手。 |

[手机、手表及扩展的清单](../iOS/Privacy/) 和 [Mac 清单](../macOS/PrivacyInfo.xcprivacy) 按组件单独打包。清单记录不跟踪及受管 API 的使用理由，包括偏好设置、文件元数据、时间间隔与手表剩余空间检查。新增能力或依赖后，应对照[苹果允许的 API 使用理由](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons?language=objc)复核。App Store 的[隐私问卷](https://developer.apple.com/cn/app-store/app-privacy-details/)需另按最终数据流填写。逐项确认开发者和第三方是否能够访问所传数据。


## Apple 后台与大陆首发

1. 账户持有人审阅 [App Store Connect](https://appstoreconnect.apple.com/apps) 的待确认条款，核对付费个人团队。个人开发者的法定姓名会作为供应商显示。[Apple 会员说明](https://developer.apple.com/cn/help/account/membership/program-enrollment)
2. 核对「括号清单」名称可用性。注册独立标识和组，关联配套手表、推送和公开版专用 iCloud 容器。同步数据仅进入私有库。先在新容器的开发环境验证模拟资料，再核对并[部署记录结构](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)。不要修改现有个人容器或导入个人资料。
3. 确认中国大陆 APP 备案适用性、主体、名称、包标识和网络服务信息。若适用，应完成备案并使商店简体中文资料与备案一致。[工信部通知](https://www.miit.gov.cn/zwgk/zcwj/wjfb/tz/art/2023/art_920db564162e4312916a01bed6540ad8.html)和 [Apple 中国大陆信息](https://developer.apple.com/cn/help/app-store-connect/reference/app-information/app-and-compliance-information)可用于核对。具体情况按主管部门和平台的实际要求确认。
4. 发布可直接访问的中文隐私政策与技术支持页，核对联系方式、数据撤回和删除方式。对外部生成式 AI 另行核实服务范围、登记或备案、披露和标识义务。开启前仍需用户明确同意和撤回入口。[审核指南](https://developer.apple.com/cn/app-store/review/guidelines/)、[网信办公告](https://www.cac.gov.cn/2026-09/14/c_1791136833136332.htm)和[生成合成内容标识办法](https://www.cac.gov.cn/2025-03/14/c_1743654684782215.htm)
5. 核对公开版的独立应用记录。使用简体中文，[销售范围](https://developer.apple.com/cn/help/app-store-connect/manage-your-apps-availability/manage-availability-for-your-app-on-the-app-store/)仅选中国大陆，关闭自动加入未来新地区，[价格](https://developer.apple.com/cn/help/app-store-connect/manage-app-pricing/set-a-price)为免费，选择手动发布。准备用于 iPhone 和 Apple Watch 的真实界面截图，填写分级、隐私、出口合规与审核说明。
6. 在本机配置与该团队匹配的分发签名材料和所有目标的描述文件。Mac 单独准备 Developer ID、强化运行时、iCloud 授权与公证，另行验证全新 Mac 安装。[Mac 分发说明](https://developer.apple.com/macos/distribution/)

## 审核说明要点

向审核人员说明选填入口、支持的协议、密钥归属、可能收到资料的服务方、数据范围和关闭方式。可用「用本机示例试一试」查看离线体验。外部服务测试使用专用测试资料，不能提供个人密钥。在[中国大陆合规声明](https://developer.apple.com/cn/help/app-store-connect/manage-compliance-information/view-china-mainland-compliance-information/)中按实际提供的功能填写，保留使用自带密钥的说明，不将自带密钥视为已获豁免。各地区可用性以后台实际配置和审核结果为准。

## 独立内测流程

对外仅提供[隐私政策](beta-privacy.md)和[支持说明](beta-support.md)等已审核材料。不要上传测试设备标识、审核联系信息、签名文件或本机内测资料。内测信息不代表正式版的备案或模型服务审核结论。原有 `scripts/testflight.py` 绑定个人版，不用于此流程。

- 在仓库外准备内测 JSON，含 `teamID`、`operator`、`supportEmail`。测试阶段可暂不带网址，交付前同时填写 `privacyURL` 和 `supportURL`，核实两个 HTTPS 页面无需登录。用 `python3 -B -m unittest discover -s Tests -p 'test_public*.py'` 检查两种渠道。先完成公开版的独立同步实测和结构核查，再启用正式库。
- 仅在未安装同标识公开版的测试设备上使用 `python3 -B scripts/cloud-trial.py "$RUN" --public --team "$TEAM"`。核对签名、开发库和随机试验区后分别启动两端 Pilot，等待两端回执。Mac 端同一测试程序可用 `--audit` 复核。只在手机验证结束、两端通过和试验区内容符合预期后用 `--cleanup` 清理本次模拟数据。不得混用普通 App 和测试探针。开发环境验证不能替代最终测试包的正式库验收。
- iPhone 及配套手表用 `python3 -B scripts/public_testflight.py archive --metadata "$META" --package "$BETA"`。归档目录必须是新目录。用同一参数将 `archive` 换成 `export`，核对五个组件和正式签名。仅当明确需要上传时再调用 `upload`。上传后在 TestFlight 查看处理结果、出口合规和 Beta 审核，独立管理测试组和邀请。
- Mac 用 `python3 -B scripts/public_mac_beta.py check --metadata "$META"` 检查。提交并校验源码后，使用 `package --metadata "$META" --profile "$PROFILE" --identity "$IDENTITY" --package "$DMG_DIR"`，提供开发者 ID 应用证书指纹和专用描述文件。随后执行 `notarize --metadata "$META" --package "$DMG_DIR" --keychain-profile "$NOTARY_PROFILE"` 和 `verify --metadata "$META" --package "$DMG_DIR"`。只提供通过公证和系统检查的最终安装盘。按实际构建架构说明兼容性。

## 签名与上传分开执行

正式资料使用仓库外的 JSON 文件。以下字段只放已经核对的值，不提交真实发行资料、授权文件、认证密钥或构建包。

| 字段 | 用途 |
| --- | --- |
| `teamID` | 与现有受信的开发团队一致。仅用于签名检查。 |
| `operator` | 公开主体名称，会出现在隐私设置页。 |
| `privacyURL`、`supportURL` | 正式 HTTPS 链接。用一台没有登录过的设备确认能打开，不能带密钥或临时授权参数。 |
| `filing` | 如需备案，填写已核实的应用备案号。只有经核实不适用时，省略此项并记录 `filingNotApplicableConfirmed` 为布尔值 true。程序不会代办或判断法律适用性。 |
| `externalAIReviewed` | 导出包含可选 API 的正式包时，复核地区、数据范围及授权情况后如实填写。此项只记录发行方的复核状态。 |

在工程已提交、签名材料就绪后，将下列变量指向真实的仓库外路径。导出目录必须是新目录。命令按阶段单独执行。

| 阶段 | 命令 | 作用 |
| --- | --- | --- |
| 检查配置 | `python3 -B scripts/public_release.py plan --metadata "$META"` | 本地核对字段和临时工程，不能证明网页可达或备案有效。 |
| 本地导出 | `python3 -B scripts/public_release.py export --metadata "$META" --package "$PACKAGE"` | 用指定团队归档，导出 App Store 包并检查最终签名。不会安装或上传。 |
| 苹果校验 | `python3 -B scripts/public_release.py validate --metadata "$META" --package "$PACKAGE"` | 重新核验发行包后通过 Apple 工具向苹果提交校验。 |
| 上传构建 | `python3 -B scripts/public_release.py upload --metadata "$META" --package "$PACKAGE"` | 重新校验，成功后上传并等待处理。不会提交审核或自动上架。 |

本地团队读取 `DOT_TEAM_ID` 或本仓库的 `neven.cloudTeam`。远程校验和上传读取 `BRACKET_ASC_KEY_ID`、`BRACKET_ASC_ISSUER_ID`，私钥由 Apple 工具从本机受保护的位置读取。不要在代码、聊天或命令历史里粘贴私钥。该流程不自动注册身份或创建证书。仅在明确授权后执行联网校验和上传。

## 外部测试前的验收

- [ ] 在隔离的公开版真机上用专用测试接口，核对测试连接、确认启用、切回本机、重新选择和删除。用合成资料核对问答与分类的数据范围，确认手表录音和后台同步不触发外部请求。
- [ ] 用单独的测试 Apple 账户和公开版签名，确认首次打开没有个人记录、既有授权和旧版提醒。不启用 iCloud、不连接 Mac，也能写笔记、完成任务、收藏网页、手写日记和全局搜索。
- [ ] 拒绝相机、照片、麦克风、日历或位置后能继续使用其他功能。默认不访问收藏站点。单次预览只授权这一条，关闭自动预览后再打开另一条检查网络请求。
- [ ] 从系统分享带图内容，检查任务截止时间、附件和回到应用后的接收。检查今日组件、灵动岛和表盘跳转都只打开公开版。
- [ ] 分别检查旧系统、缺少中文语音资源、下载中断、无声和正常输入。验证表盘录音、离线保存、重连转写、清理音频与失败重试。确认双指录音与轻点背面的绑定目标。
- [ ] 验证 iPhone 与 Mac 公开版分别开关同步、并发编辑、断网重连、删除恢复、附件、切换 Apple 账户。现有个人版不能收到任何公开版测试记录。
- [ ] 使用公开版真机完成外部 TestFlight 验收后再单独决定提交审核与发布。保存每轮测试的构建号，不用内部测试专用包送审。
