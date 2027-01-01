import Foundation

/// Fixed synthetic questions from the original load test. The expected
/// document predates every distractor. Compare IDs, not text in the answer.
@main enum RecallParaphraseTests {
    struct Sample {
        let title: String, body: String, direct: String, spoken: String
        init(_ title: String, _ body: String, _ direct: String, _ spoken: String) {
            self.title = title
            self.body = body
            self.direct = direct
            self.spoken = spoken
        }
    }

    static let samples = [
        Sample("地下车位", "蓝色区负二层 B116，靠近四号电梯。", "地下车位的编号是什么", "上次把车停在哪儿了"),
        Sample("新家无线网络", "路由器背后贴着二维码，访客请扫码。", "无线网络怎么连", "客人来了怎么上 WiFi"),
        Sample("租房合同", "续约前一个月通知房东，押金原路退。", "租房合同怎么续约", "房子继续住需要提前多久说"),
        Sample("宠物疫苗", "橘猫小麦，九月二日加强一针。", "宠物疫苗几号打", "家里的猫啥时去打预防针"),
        Sample("法兰绒外套洗护", "低温手洗，阴干，不能烘。", "法兰绒如何洗护", "那件绒衣能用烘干机吗"),
        Sample("护照续签", "准备白底照片和原证件，去市民中心。", "护照续签需要什么", "出入境证件到期了带什么材料去换"),
        Sample("成都住宿发票", "发给财务小夏，抬头按公司全称。", "住宿发票要发给谁", "出差酒店的票找哪个同事报销"),
        Sample("窗台薄荷", "表土干透再浇，每三天观察一次。", "窗台薄荷多久浇一次", "阳台的香草隔多久补水"),
        Sample("图书归还", "市民馆东门有自助还书箱，全天开放。", "图书归还的地点", "借的书夜里可以在哪退"),
        Sample("备份恢复演练", "选中侧栏的小云朵，再选择上一次快照。", "备份恢复演练的操作", "误删的资料怎么找回来"),
        Sample("咖啡手冲参数", "豆水比一比十五，水温九十一度。", "咖啡手冲参数是什么", "一克豆子应该倒多少克水"),
        Sample("膝关节康复", "周三去北区理疗室，带上检查单。", "膝关节康复去哪里", "腿疼去做理疗的地方"),
        Sample("泳池入场须知", "泳帽、拖鞋和储物柜硬币都要带。", "泳池入场要带什么", "周末去游泳要准备哪些东西"),
        Sample("离线地图", "在市区先下载山区路网，导航时关闭移动数据。", "离线地图如何下载", "山里没信号了怎么看路线"),
        Sample("门禁卡挂失", "联系物业前台，补办需要二十元。", "门禁卡挂失找谁", "进楼那张卡弄丢了怎么办"),
        Sample("孩子的身高", "在医院测量过，一米三六。", "孩子身高多少", "小朋友现在多高了"),
        Sample("露营灯电池", "用三节五号电池，不支持直接充电。", "露营灯用什么电池", "帐篷里那盏灯可以直接插电吗"),
        Sample("书桌尺寸", "宽一百二十厘米，深六十厘米。", "书桌尺寸是多少", "在家办公的桌子有多宽"),
        Sample("火车票改签规则", "列车出发前去服务台办理，可以更换到晚一班。", "火车票能改签吗", "高铁能换到晚一点那趟吗"),
        Sample("车库充电费率", "晚上十一点以后每度四毛，选低谷模式。", "车库充电费率如何", "汽车几点补电最划算"),
        Sample("收件地址", "桂花园西门放在快递架上。", "收件地址怎么写", "包裹要寄去哪儿"),
        Sample("打印机耗材", "办公室激光机用的是 B236 型的硒鼓。", "打印机耗材的型号", "办公室里换硒鼓买哪一种"),
        Sample("健身会员续费", "年卡到四月底，提前续订享八折。", "健身会员续费折扣", "办的健身卡还能用多久"),
        Sample("家庭版糖醋汁", "白糖、米醋和酱油按二比三比一配。", "糖醋汁要放多少米醋", "做酸甜口的排骨怎么调味"),
    ]

    static let now = Date(timeIntervalSince1970: 1799519400)

    static func source(_ i: Int, _ kind: RecallSource.Kind, _ title: String, _ detail: String, age: Int) -> RecallSource {
        let date = now.addingTimeInterval(-Double(age) * 60)
        let id = UUID(uuidString: String(format: "21000000-0000-4000-8000-%012d", i))!
        return .init(id: id, kind: kind, day: RecallSearch.day(date), title: title, detail: detail,
                     topic: "", status: "", revision: date, done: false)
    }

    static func main() {
        let n = 10_000
        let topics = ["项目站会", "花市随想", "家庭相册", "产品设计", "排期讨论", "学习资料",
                      "财务清单", "设计回顾", "阅读摘抄", "健康记录", "周末行程", "发布计划"]
        let details = ["会议要求记录讨论过程。", "看过的信息需要保存原文。", "查看方案和附件的最新内容。",
                       "已经结束，没有变更。", "下次沟通前再次核对。", "活动时间和地点由同事统一通知。",
                       "小区和家里的事情周末处理。"]
        var records = (samples.count..<n).map { i in
            source(i, [.note, .task, .bookmark, .diary][i % 4], topics[i % topics.count] + " \(i)",
                   details[i % details.count], age: i + 30)
        }
        let targets = samples.enumerated().map { i, pair in
            source(i, [.note, .bookmark, .task, .diary][i % 4], pair.title, pair.body, age: n + 100 + i)
        }
        records += targets
        var top = 0
        for (sample, expected) in zip(samples, targets) {
            for question in [sample.direct, sample.spoken] {
                let r = RecallSearch(question, sources: records, previous: [], now: now)
                precondition(r.evidence.contains(expected), question)
                if r.evidence.first == expected { top += 1 }
            }
        }
        print("PASS 10k records, \(samples.count) direct and spoken pairs, first \(top)/\(samples.count * 2)")

        let decoys = records + [source(n, .note, "天文社报名资料", "展览课程报名，市民中心领取。", age: 10)]
        for q in ["找一下月球背面的矿石资料", "阿根廷旅行签证", "国际象棋比赛报名链接", "滑翔伞教练的电话",
                  "显微镜多少钱", "卫星发射场在哪里", "草原音乐节", "火山岩温泉的门票", "海底隧道多长", "海豚救援中心"] {
            let r = RecallSearch(q, sources: decoys, previous: [], now: now)
            precondition(r.total == 0 && r.evidence.isEmpty && r.dependencies.isEmpty, q)
        }

        let archived = source(n + 1, .bookmark, "接入指南", String(repeating: "第七章。", count: 250) + "无线网络用访客码", age: n)
        let filing = source(n + 2, .note, "接入指南", "账号管理", age: 1)
        let set = [archived, filing]
        let focus = RecallFocus(title: "当前分类", ids: [filing.id], selectedID: filing.id, kind: .note)
        let query = "怎么连 Wi-Fi"
        func ask(_ q: String, _ rows: [RecallSource], _ past: [RecallTurn] = [], _ scope: RecallScope = .all) -> RecallSearch {
            RecallSearch(q, sources: rows, previous: past, focus: focus, scope: scope, now: now)
        }
        let answer = ask(query, set)
        precondition(answer.evidence == [archived] && answer.prompt(local: true).contains("访客码"))
        let last = RecallTurn(question: query, answer: answer.fallback, evidence: answer.evidence,
                              dependencies: answer.dependencies, provider: "test", context: answer.context)
        precondition(ask("其中有几条收藏", set, [last]).total == 1)
        precondition(ask("「Wi-Fi」", set).total == 0 && ask("Wi-Fi 有几条记录", set).total == 0)
        for scope: RecallScope in [.page, .selection, .kind(.note)] {
            let narrowed = ask(query, set, [last], scope)
            precondition(narrowed.evidence.isEmpty && !narrowed.prompt(local: false).contains("访客码"))
        }
        let deleted = ask("第一条呢", [filing], [last])
        precondition(deleted.evidence.isEmpty && deleted.history.isEmpty && deleted.dependencies.isEmpty)
        let projector = source(n + 3, .bookmark, "投影培训", "投影接口在左侧", age: 10)
        precondition(ask("笔记本连投影用哪个接口", [projector]).evidence == [projector])
        print("PASS no-match, literal, follow-up count, long-body excerpts, scope, stale citations and compound nouns")
    }
}
