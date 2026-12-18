import Foundation

/// All relevance and association decisions use source data. Never feed an
/// assistant-written sentence back into the classifier.
extension JournalSignal {
    static func analyze(source: JournalSource, section: JournalSection, messages: [JournalEvent.Message],
                        links: [JournalEvidence.Link], conversationID: String?, threadID: String?,
                        isGroup: Bool?) -> Self {
        let text = messages.map(\.text).joined(separator: "\n").lowercased()
        let words = JournalEvent.words(in: text)
        func has(_ terms: String...) -> Bool { terms.contains(where: text.contains) }
        func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let mine = messages.contains { $0.speaker == "我" || $0.speaker.hasPrefix("我发送") }
        let calendar = messages.contains { $0.speaker == "仅日程安排" }
        let params = links.compactMap { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems }.flatMap { $0 }
        func field(_ names: [String]) -> String? {
            params.first { names.contains($0.name.lowercased()) && $0.value?.isEmpty == false }?.value
        }
        let chat = field(["openchatid", "open_chat_id"]) ?? conversationID
        let thread = field(["openthreadid", "open_thread_id"]) ?? threadID
        let scope = chat.flatMap { $0.isEmpty ? nil : fingerprint([source.rawValue, $0]) }
        let topic = thread.flatMap { $0.isEmpty ? nil : fingerprint([source.rawValue, scope ?? "", $0]) }
        var references = Set<String>()
        // Only exact references, never a customer name or an amount by itself.
        for pattern in [#"(?:订单号|合同号|工单号|项目编号|合同编号|报备编号)[：:\s#]*([a-z0-9][a-z0-9_-]{4,})"#,
                        #"https?://[a-z0-9.-]+/(?:docx|docs|wiki|sheets)/([a-z0-9_-]{8,})"#,
                        #"《([^《》\n]{5,60})》"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let raw = messages.map(\.text).joined(separator: "\n")
            for match in regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
                guard let range = Range(match.range, in: raw) else { continue }
                let value = String(raw[range])
                let key = value.hasPrefix("http") ? value : value.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                references.insert(fingerprint([key]))
            }
        }
        func result(_ importance: Importance, _ kind: Subject = .general, _ category: JournalSection? = nil) -> Self {
            let explicit = JournalSection.allCases.first { text.hasPrefix("【" + $0.rawValue + "】") }
            let business = has("小程序","备案","商户","运营账户","人事","hr沟通","合同","佣金","操作密码")
            return Self(conversation: scope, thread: topic, anchors: references.sorted(), kind: kind,
                        importance: importance, category: explicit ?? category ?? (business ? .work : section))
        }
        if calendar { return result(.aside, .schedule) }
        if words.isEmpty { return result(.aside) }

        let deadline = matches(#"\d{1,2}[./-]\d{1,2}|(?:\d{1,2}月)?\d{1,2}[日号]|(?:本|下|这)?周[一二三四五六日天]|今天|明天|后天|月底|下月|截止|截至|\d{1,2}[:：]\d{2}"#)
        let deliver = has("提交","交付","报送","上报","截止","截至","务必","完成","交稿","交齐","提供方案","发给我")
        let directive = has("提交","交付","报送","上报","交稿","交齐","提供方案","发给我","按时完成")
        let due = (deadline || has("明年规划","年度规划","年度计划")) && deliver &&
            (mine || directive || has("请你","请您","麻烦你","指派","负责人"))
        let contract = has("合同","协议","条款","签约","签署")
        let decision = has("已经完成","决定","同意","敲定","定下","通过了","已通过","达成","签订","确认采用","确认执行","确定了","定稿","拍板","拒绝","已完成","解决了","已解决","上线了","已上线","已交付","已发布","完成了","已签","已寄","寄出","确认收货","确认交付","确认订单","已发货","已付款","已到账","已退款","已批准")
        let review = has("审核","起草","审阅","拟定","送审","草拟","初稿","评审","拟了","审查","修订","帮看","帮忙看")
        if contract && (review || decision || has("合作","版本","专项","确认","签署","签约")) {
            return result(decision ? .outcome : .main, .review, .work)
        }
        let broadcast = !mine && has("全员","各位","大家","各部门","通知","提醒")
        if broadcast && !directive && !has("请你","请您","麻烦你") { return result(.aside) }
        if due || (directive && has("各部门","各组","各团队") && has("目标","规划","计划","考核")) {
            return result(.main, .deadline, .work)
        }
        if has("备案","用印","盖章") && has("提交","通过","小程序","承诺","上传","盖章","用印","申请","上架") {
            return result(has("备案成功","已通过","已完成","上传","用印","盖章") ? .outcome : .main, .filing, .work)
        }
        if has("商户","商家","子账号","子账户") && has("登录","登陆","子账号","子账户","开通","创建") {
            let setup = has("创建","开通","新建","子账号","子账户")
            let login = has("登录","登陆")
            return result(!setup && login ? .outcome : .main, .access, .work)
        }
        if !decision && has("文案","介绍语","简介","小程序介绍","产品介绍","短视频") &&
            !has("定稿","发布","上线","客户反馈","成交","延期","需求变更") { return result(.aside) }
        if has("佣金","回款","尾款","首付款","款项","欠款","未到账","没到账","还款","定金","收款","打款","还没付","逾期","对账","货款") ||
            (has("款","到账","付款") && has("没收","没有收","催","何时","未收","什么时候","延迟","卡在","不到账","还没")) {
            if !mine && has("全员","各位","大家","各部门","通知","提醒") && !due { return result(.aside) }
            return result(.main, .payment, .work)
        }
        // Preserve meaningful personal experiences even if there is no formal
        // work-style outcome. A casual mention of "公司" must not override them.
        if has("房贷","家庭开支","房租","家务","日常开销","家庭开销","看病","医院","手术","体检","就医","复诊","住院","生病","生日","纪念日","毕业","家长会","搬家","订婚","结婚","寒假","暑假","带孩子","照看","看娃","旅游","旅行","出游","散步","爬山","健身","跑步","烘干机","洗衣机","冰箱","装修","道歉","争吵","难过","开心","感动","睡不着","惊喜","失眠","失落","焦虑","担心","好累","心情") &&
            (section == .life || has("家里","妈妈","爸爸","孩子","老婆","老公","家人","宝宝","房贷","寒假","照看")) {
            return result(.main, .personal, .life)
        }
        if has("带娃","回家","家人","孩子","老婆","老公","接娃","放学","家里","晚饭","爸妈","父母","妈妈","爸爸") && !has("客户","项目","合同","订单") {
            return result(has("订好","一起","约好","准备","安排","商量","计划","决定","接娃","照顾","放学","辛苦","担心","晚饭") ? .main : .aside, .personal, .life)
        }
        if has("几楼","哪一层","几层","楼下","到门口","到楼下","电梯口","怎么走","我到了") && words.count < 50 {
            return result(.aside, .directions)
        }
        let meeting = has("约好","约定","见面","拜访","面谈","碰面","过来","来访","到访","公司见","到公司","开会","会议室","面试","见一下","约了","约在")
        let agreed = has("约好","约定","约了","约在","确定","没问题","就定","见面","碰面","好的","可以","那就","公司见","到时候见")
        if meeting && agreed && (mine || has("约好","约定","确定")) &&
            (deadline || has("下午","上午","晚上","点","约好","约定","确认","公司见","到时")) {
            return result(.main, .appointment, has("公司","客户","面试","会议室") ? .work : nil)
        }
        if has("成交","超预期","客单价","客单","中标","签单","商机保护","流失","续约","下单","客户反馈","客户投诉","已上线","上线失败","故障","延期","暂停合作") ||
            (has("价格","报价","涨价","降价","折扣","定价") && has("元","万","折","涨价","降价","报价单","版本","价格","调整")) ||
            (has("报备") && has("客户","公司","商家") && !has("保护期","机制")) ||
            (has("客户","案例","行业","商机","方案","合作") && has("介绍","演示","对接","拜访","推进","达成","落实","推荐","跟进","对方反馈","需求","约定","洽谈")) {
            return result(.main, .business, .work)
        }
        let version = has("版本","这一版","这版","这个版","按当前","按现有","按这个","按这","照这个","没问题了","执行","定稿")
        let reviewReply = version || has("看一下","看看","意见","评论","调整","改好","改了","修改","回复","没问题","有问题","问题了","保护期","是否需要","忘了","看下")
        if decision && (has("核对","确认","版本","报表","收货","订单","交付","测试","项目","清单") || words.count >= 10) { return result(.outcome) }
        if topic != nil && (decision || has("确认","缺少","库存","方案","招聘","完成","收货","交付","明确","结论")) { return result(.outcome) }
        if reviewReply && words.count < 80 || topic != nil && words.count < 24 {
            return result(version && (topic != nil || decision) ? .outcome : .aside, .reviewReply)
        }
        // An isolated “取消” may simply remove one line of copy. Require a
        // concrete commitment before recording a cancellation in the timeline.
        if has("取消","撤销") && has("会议","订单","约定","出行","签约","行程","预订","预定","预约","合同","合作","航班","面试","交易","订阅","演出","培训","活动安排") {
            return result(.main)
        }
        if decision || (mine && has("答应","承诺","负责","确认了","发版","交付","进展","定于","收到了","完成测试","解决方案","最终","修复","签署","计划于","安排了","来不及","推迟","复盘","发布了","决定了","入职","离职")) {
            return result(.main)
        }
        if !references.isEmpty && (mine || review) && !text.hasPrefix("[file") { return result(.main) }
        if mine && has("家人","周末","一起","去玩","聚餐","聚会","朋友","晚餐","吃饭","运动","锻炼","学校","老师") &&
            section == .life && words.count > 24 && !has("密码","扫码","用印","操作") { return result(.main, .personal, .life) }
        // Substantial bilateral discussion with a clear object. Exclude
        // process-only snippets, open-ended questions and group broadcasts.
        if mine && messages.count >= 3 && words.count >= 65 &&
            has("方案","预算","需求","产品","用户","客户","技术","接口","开发","修复") &&
            has("反馈","进度","问题","计划","结果","讨论","评估","风险","安排","无法","上线","延期","建议") &&
            !has("操作密码","扫码","测试充值","充值","验证码","发一下","随便") {
            return result(.main)
        }
        return result(.aside)
    }
}
