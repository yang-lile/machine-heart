"""造训练数据：按待办录入需要的字段，用「任务库 + 句式 + 时间表达 + 噪声」组合出带标注的句子。

每条样本：
  text    原话
  labels  句级标签（None 表示这一项对该样本无意义，训练时不计损失）
  spans   片段 [start, end, type]，type ∈ TITLE / TIME / PER / LOC
  seg     每件事的起始字符位置（一句话里说了几件事）

用法：python gen_data.py  →  data/train.jsonl, data/dev.jsonl
"""
import json
import random
import re
from pathlib import Path

INTENTS = ["add", "done", "cancel", "reschedule", "query", "mark"]
ACTS = ["actionable", "reference", "someday"]
CTXS = ["无", "电脑", "电话", "外出", "家里"]
ESTS = [2, 10, 30, 60, 120, 240]
DOMAINS = ["work", "life"]
IMPS = ["low", "normal", "high"]

# ---------------------------------------------------------------- 词表
WORK_P = "张总 李经理 王工 老板 客户 小刘 小陈 产品经理 设计师 HR 财务 法务 运营 测试 前端 后端 老王 Kevin Lisa 领导 组长 主管 同事 甲方 供应商 实习生 陈总 赵工 刘姐 小周 Tony 总监 老李 行政 采购 乙方 合伙人 投资人 徐老师 孙工 助理".split()
LIFE_P = "妈妈 我妈 老婆 老公 爸爸 我爸 儿子 女儿 房东 朋友 老同学 医生 物业 外婆 奶奶 表哥 姐姐 弟弟 室友 女朋友 男朋友 中介 教练 小明 阿姨 师傅 爷爷 舅舅 闺蜜 邻居 班主任 小美 阿杰 大伯 媳妇 孩子 对象 我哥 嫂子 发小".split()
LOCS = "公司 会议室 3楼会议室 星巴克 楼下咖啡店 医院 银行 超市 机场 火车站 学校 幼儿园 健身房 客户公司 总部 万达 派出所 社区医院 营业厅 车管所 邮局 公园 图书馆 4S店 菜市场 药店 南山 国贸 西湖边 高铁站 2号楼 前台 食堂 楼下 小区门口 宜家 山姆 市民中心 体育馆 B座 园区".split()
V = dict(
    doc="周报 月报 方案 PPT 合同 报价单 需求文档 设计稿 测试报告 会议纪要 简历 发票 报销单 数据报表 技术方案 复盘文档 排期表 预算表 PR 接口文档 标书 OKR 述职报告 竞品分析 调研报告 上线计划 日报 原型图 验收单 对账单 培训材料 用户手册 发布说明 招聘JD 采购单".split(),
    topic="项目进度 上线时间 预算 排期 合同细节 需求 报价 接口 验收 续约 面试安排 发布计划 数据口径 权限 付款 人手 方案 版本 交付时间 尾款 改版 活动 物流 账号".split(),
    meeting="周会 例会 晨会 站会 评审会 需求评审 复盘会 项目启动会 全员大会 季度总结会 培训 分享会 技术分享 面试 述职 部门会议 客户会议 设计评审 kickoff 一对一 双周会 年会".split(),
    form="工时 报销 请假单 绩效自评 OKR 周报模板 入职表 出差申请 加班申请".split(),
    item="牛奶 鸡蛋 水果 猫粮 纸巾 洗衣液 菜 充电线 生日礼物 感冒药 电池 灯泡 大米 咖啡豆 尿不湿 口罩 垃圾袋 牙膏 机票 火车票 电影票 狗粮 面包 洗发水 打印纸 花 蛋糕 矿泉水 雨伞 耳机 书包 月饼 肉 酱油".split(),
    biz="业务 手续 证明 卡 挂失 开户 转账 过户 登记 年审".split(),
    room="客厅 卧室 厨房 书房 阳台 卫生间 储物间 房间 桌面 衣柜 车库".split(),
    svc="保洁 家政 空调清洗 搬家公司 开锁 维修师傅 月嫂 宽带安装".split(),
    module="登录模块 支付模块 订单系统 首页 推荐服务 网关 消息中心 后台 搜索 数据层 播放器 CI 流水线".split(),
    system="监控系统 数据看板 知识库 测试环境 官网 内部工具 埋点平台 自动化测试".split(),
    feature="会员 分享 评论 搜索 暗黑模式 多语言 离线 推送 支付 直播".split(),
    role="前端 后端 设计师 产品 实习生 测试 运营".split(),
    skill="Python 英语 日语 吉他 游泳 做饭 摄影 Rust 开车 画画 剪辑 钢琴 滑雪 理财 机器学习 Flutter 法语 书法".split(),
    cert="雅思 PMP 驾照 教资 CPA 研究生 公务员 软考 托福 日语N2".split(),
    exam="期末 雅思 考研 驾照 四级 六级 PMP 面试 教资".split(),
    book="三体 人类简史 原则 活着 百年孤独 思考快与慢 置身事内 代码大全 小王子 毛选 重构 被讨厌的勇气".split(),
    place="日本 云南 成都 新疆 西藏 三亚 大理 冰岛 泰国 北京 厦门 青岛 重庆 欧洲".split(),
    bigevent="发布会 年会 团建 客户答谢会 新品上线 双十一活动 校招 路演 季度汇报 展会".split(),
    flow="报销 采购 入职 合同 请假 付款 退款 签证 贷款 立项".split(),
    bigitem="车 房子 相机 新电脑 钢琴 投影仪 摩托 游艇".split(),
    thing="冥想 攀岩 潜水 写小说 做播客 露营 冲浪 陶艺 跳伞 开咖啡店 养猫 学做蛋糕 骑行川藏线".split(),
)
SHOWS = "狂飙 繁花 三体 漫长的季节 黑镜 绝命毒师 请回答1988 奥本海默 沙丘2 流浪地球2 进击的巨人 葬送的芙莉莲 权力的游戏 老友记 星际穿越 隐秘的角落 鱿鱼游戏 奥本海默 周处除三害 孤独摇滚 怪奇物语 白色巨塔 觉醒年代 灌篮高手 你的名字 寄生虫 瞬息全宇宙 庆余年 长安三万里 奇葩说".split()
ARTICLES = ["如何高效阅读", "Rust 异步编程指南", "2026 年前端趋势", "一篇讲 GTD 的文章", "Flutter 渲染原理", "大模型微调入门", "费曼学习法", "这篇讲时间管理的", "番茄工作法详解", "怎么写好技术文档", "那个讲睡眠的播客", "B站讲编译原理的视频", "一个做减脂餐的视频", "关于复利的长文", "年终总结怎么写", "ONNX 量化教程", "讲亲密关系的那本书", "一个不错的咖啡店", "深圳周边徒步路线", "火锅店推荐"]
INFO = [
    "wifi密码是{n8}", "{P}的手机号是{phone}", "公司税号{n12}", "发票抬头：某某科技有限公司", "车停在B2层{n3}号", "快递柜取件码{n6}",
    "会议号 {n9}", "门禁密码{n6}", "护照号E{n8}", "宽带账号是{n8}", "{P}说他们地址在科技园{n3}号", "这个方案的结论是先不做",
    "验证码{n6}", "{P}的生日是{mon}月{day}号", "社保卡号{n12}", "工号{n6}", "服务器IP是10.0.{n2}.{n2}", "测试账号 test{n3} 密码{n6}",
    "{P}的邮箱是 abc{n3}@qq.com", "车牌号粤B{n4}", "停车位{n3}", "房租每月{n4}", "{P}对花生过敏", "孩子班级是三年级{n1}班", "体检结果一切正常",
    "酒店订单号{n9}", "航班号CA{n4}", "储物柜{n2}号", "{P}喜欢喝美式", "保单号{n12}", "物业电话{phone}", "公司地址是南山区科苑路{n2}号",
    "上次理发是{mon}月{day}号", "医保余额{n4}", "这台电脑的序列号{n9}", "<老板>说预算上限是{n2}万", "新版本号是{n1}.{n1}.{n1}",
]
EST_CUES = [("两分钟就行", 0), ("一两分钟的事", 0), ("很快，两分钟", 0), ("十分钟", 1), ("大概十分钟", 1), ("十来分钟", 1), ("一刻钟", 1),
            ("大概半小时", 2), ("半个小时", 2), ("30分钟左右", 2), ("要一个小时", 3), ("大概1小时", 3), ("估计一小时", 3), ("估计两小时", 4),
            ("要2个小时", 4), ("得两三个小时", 4), ("得半天", 5), ("要一整天", 5), ("估计要大半天", 5)]
HIGH_CUES = ["很重要", "比较急", "紧急", "务必", "老板催了", "优先", "千万别忘", "非常重要", "十万火急", "这个最要紧", "必须搞定", "客户在催"]
LOW_CUES = ["不急", "不着急", "优先级不高", "慢慢来", "顺手的事", "不重要", "晚点也行", "不赶时间"]
FILLERS = ["嗯", "那个", "对了", "哦对了", "啊", "就是", "呃", "然后", "还有", "另外", "诶", "话说", "哦", "嗯嗯", "我想想"]
CONNECT = ["", "", "，", "，", "，", " ", "、", "，然后", "，还有", "；", " ", "。", "，另外", "，再", "，顺便", "\n", "，对了还要", "，以及", "。然后", "，同时", "，还要", "、", "。还有", "，完了"]

# ---------------------------------------------------------------- 任务库
# (模板, 领域 w/l/None=看人, 情境, 预估档, 额外)；额外：s=False 项目，q=True 两分钟，a=True 约定类（有时间就算特定时间）
def G(dom, ctx, est, items, **kw):
    out = []
    for it in items:
        t, o = (it, {}) if isinstance(it, str) else it
        d = dict(d=dom, c=ctx, e=est, s=True, q=False, a=False)
        d.update(kw)
        d.update(o)
        out.append((t, d))
    return out

Q = dict(q=True, e=0)
ACTIONS = (
    G(None, 2, 1, ["给{P}打个电话", "给{P}回个电话", ("打电话给{P}确认{topic}", Q), "给{P}打电话说一下{topic}", "电话联系{P}", "跟{P}通个电话",
                   "call 一下{P}", ("给{P}回电话", Q), "打电话问{P}{topic}怎么样了", "打给{P}", "致电{P}沟通{topic}"])
    + G("l", 2, 1, ["给{PL}打个电话", "打电话给<物业>报修", "打电话订餐厅", "打电话约{svc}", "打给{PL}问问周末回不回家", "给{PL}报个平安", "打电话问{PL}身体怎么样"])
    + G(None, 2, 0, ["回{P}的消息", "回一下{P}微信", "给{P}发个微信", "给{P}发消息说{topic}的事", "把地址发给{P}", "回复{P}", "给{P}回个信息", "微信上跟{P}说一声"], q=True)
    + G("w", 2, 0, ["在群里回复一下", "回复{PW}的钉钉", "飞书上回{PW}", "把{doc}转给{PW}", "群里@一下{PW}", "把会议链接发群里", "钉钉上审批一下"], q=True)
    + G("l", 2, 0, ["给{PL}发个红包", "给{PL}转账", "交物业费", "交电费", "还信用卡", "充话费", "抢票", "记账", "交水费", "续一下视频会员", "点个外卖", "签收一下快递", "给{PL}点个生日祝福"], q=True)
    + G("w", 1, 1, [("回{PW}的邮件", Q), "给{PW}发邮件确认{topic}", "发邮件给{PW}", "写邮件跟{PW}同步{topic}", "把{doc}邮件发给{PW}", ("把{doc}发给{PW}", Q), "邮件抄送{PW}"])
    + G("w", 1, 3, ["写{doc}", "改{doc}", "更新{doc}", "整理{doc}", ("提交{doc}", dict(e=1)), "完成{doc}", ("review {PW}的代码", dict(e=2)),
                   ("看一下{PW}的 PR", dict(e=2)), "修{topic}的 bug", "fix 登录页的 bug", "写单元测试", ("部署测试环境", dict(e=2)), ("发版", dict(e=2)),
                   ("合并代码", dict(e=1)), "跑一下回归测试", "准备{meeting}的材料", ("填{form}", dict(e=1)), ("做{doc}", dict(e=4)), "核对{doc}",
                   ("对一下账", dict(e=2)), ("审批{PW}的请假", Q), ("更新 Jira 状态", Q), ("写今天的日报", dict(e=1)), ("备份数据库", dict(e=2)),
                   ("查一下线上日志", dict(e=2)), ("升级依赖", dict(e=2)), ("优化首页加载速度", dict(e=4)), "出一版{doc}", "把{doc}过一遍", "整理昨天的{doc}", "补上周的{doc}", "把上个月的{doc}发给{PW}", "填这个月的{form}", "看一下昨天{PW}发的{doc}", "把今年的{doc}归档", "汇总上季度的{doc}",
                   ("排查{topic}的问题", dict(e=4)), "补{doc}", ("打印{doc}", dict(e=1)), ("给{doc}盖章", dict(e=1, c=0)), "画流程图", "写接口",
                   ("提测", dict(e=1)), ("开发票", dict(e=1)), ("走一下{flow}流程", dict(e=2)), "把{doc}翻译成英文", ("校对{doc}", dict(e=2)), ("提个需求单", dict(e=1))])
    + G("w", 0, 3, ["和{PW}开会", "跟{PW}对一下{topic}", "参加{meeting}", "和{PW}过一下{doc}", "{meeting}", "面试候选人", "跟{PW}一对一",
                   ("和{PW}在{L}碰一下", dict(e=2)), ("去{L}见{PW}", dict(c=3)), ("跟{PW}吃饭", dict(c=3)), "给{PW}演示 demo", ("和<客户>开视频会议", dict(c=1)),
                   "跟{PW}同步{topic}", "和{PW}讨论{topic}", "开{meeting}", ("陪{PW}去{L}", dict(c=3, e=4)), ("去{L}出差", dict(c=3, e=5)), "向{PW}汇报{topic}",
                   ("拜访{PW}", dict(c=3, e=4)), "主持{meeting}", ("和{PW}约了喝咖啡", dict(c=3))], a=True)
    + G("l", 3, 2, [("取快递", dict(e=1)), "去[超市]买{item}", "买{item}", "去{L}办{biz}", "去[银行]办卡", "去[医院]拿报告", "去[药店]买{item}", ("寄快递", dict(e=1)),
                   ("给车加油", dict(e=1)), "洗车", ("去[4S店]保养", dict(e=4)), ("去拿干洗的衣服", dict(e=1)), "遛狗", ("退货", dict(e=1)), "去配钥匙",
                   ("办护照", dict(e=4)), ("去[车管所]换驾照", dict(e=4)), "去[营业厅]换卡", "去{L}买{item}", "给{PL}买{item}", "把{item}带给{PL}", ("修手机", dict(e=3)),
                   ("去{L}取{item}", dict(e=1)), "去[菜市场]买菜", "买明天的{item}", "抢元旦的火车票", "订国庆的酒店", "把上周的衣服洗了", ("换轮胎", dict(e=3)), ("去[打印店]打印照片", dict(e=1)), ("还书", dict(e=1)), "给自行车打气"])
    + G("l", 2, 1, ["订机票", "订酒店", "订餐厅", "买火车票", "网上买{item}", "查一下社保", "清理手机内存", ("报税", dict(e=2)), "挂个号", "约个体检", "下单{item}", "预约{svc}"])
    + G("l", 4, 2, [("洗衣服", dict(e=1)), ("晾衣服", dict(e=1)), ("打扫卫生", dict(e=3)), "收拾{room}", ("做饭", dict(e=3)), ("洗碗", dict(e=1)), ("倒垃圾", Q),
                   ("给花浇水", Q), ("喂猫", Q), "拖地", ("换床单", dict(e=1)), ("整理衣柜", dict(e=3)), "修水龙头", "擦窗户", "清理冰箱", ("铲猫砂", dict(e=1)),
                   ("换灯泡", dict(e=1)), "打扫{room}", ("给{PL}做早饭", dict(e=2)), ("把衣服收进来", Q), ("给鱼换水", dict(e=1)), "熨衬衫", ("收拾行李", dict(e=3)),
                   ("辅导<孩子>作业", dict(e=3)), ("给<孩子>洗澡", dict(e=2)), ("吃药", Q), ("关煤气", Q), ("把空调滤网洗了", dict(e=2))])
    + G("l", 3, 3, ["看牙医", ("体检", dict(e=4)), "去[医院]复查", "理发", "健身", "上瑜伽课", ("接<孩子>放学", dict(e=2)), "家长会", ("看电影", dict(e=4)),
                   "和{PL}吃饭", "和{PL}聚餐", ("{PL}生日聚会", dict(e=4)), "打疫苗", "看房", "面签", "考科目二", "上英语课", "去{L}跑步",
                   ("和{PL}视频", dict(c=2, e=2)), ("陪{PL}去[医院]", dict(e=4)), ("同学聚会", dict(e=4)), "相亲", ("看演唱会", dict(e=4)), "赶飞机",
                   ("坐高铁去[上海]", dict(e=4)), "带猫去[宠物医院]打疫苗", "去{L}接{PL}", "送{PL}去{L}", "和{PL}逛街", "去{L}打球", ("带{PL}去{L}玩", dict(e=5)),
                   "和{PL}约了见面", "去{L}做核酸", "带<孩子>上兴趣班", "和{PL}看房", "约了{PL}喝茶", "去{L}拔牙"], a=True)
    + G("l", 0, 2, ["背单词", "看书", ("写日记", dict(e=1)), ("冥想", dict(e=1)), ("练琴", dict(e=3)), ("跑步", dict(c=3)), "复习英语", ("做一套真题", dict(e=4)),
                   ("写博客", dict(c=1, e=4)), ("更新简历", dict(c=1, e=3)), ("续费域名", dict(c=1, **Q)), ("备份照片", dict(c=1)), ("整理相册", dict(c=1, e=3)),
                   "拉伸", ("做个月度预算", dict(e=3)), ("看完那节网课", dict(c=1, e=3)), "练字", ("想想给{PL}送什么礼物", dict(e=1)), ("列个购物清单", dict(e=1)), "听一期播客"])
    + G("w", 1, 5, ["做{bigevent}方案", "准备{bigevent}", "重构{module}", "搭建{system}", "上线{feature}功能", "完成{feature}的开发", "招一个{role}", "做竞品调研",
                   "策划{bigevent}", "迁移数据库", "申请专利", "准备晋升答辩", "考{cert}", "把官网改版", "接入支付", "搞定融资BP", "做明年的规划", "落地{feature}项目",
                   "推进{system}建设", "组织{bigevent}", "把{module}迁到新架构", "写完年度总结", "带新人熟悉业务", "整个{system}重做一遍", "把{feature}从零做出来"], s=False)
    + G("w", 1, 3, ["把{doc}写完", "把{doc}改一下", "把{doc}写了", "把{doc}弄出来", "把{doc}整理出来", "把{doc}整理出来发群里", ("把{doc}发出去", Q),
                   ("把{doc}交了", dict(e=1)), ("把{doc}打印出来", dict(e=1)), "把{topic}的问题解决掉", ("把{topic}的事跟{PW}说一下", Q), ("把代码合了", dict(e=1)),
                   ("把测试环境重新部署一下", dict(e=2)), "把线上那个 bug 修掉", ("把{doc}同步给{PW}", Q), "把{doc}更新了", ("把{form}填一下", dict(e=1)),
                   ("把{form}填了", dict(e=1)), ("把{doc}导出来给{PW}看", dict(e=2)), ("把{doc}扫描件发给{PW}", Q), "把{feature}功能测一遍",
                   ("review一下{PW}提的那个 PR", dict(e=2)), "看一下{doc}", "改一下{doc}", ("填一下{form}", dict(e=1)), ("确认一下{topic}", dict(c=0, **Q)),
                   ("跟进一下{topic}", dict(e=1)), ("问一下{PW}{topic}", dict(c=2, **Q)), ("催一下{PW}的{doc}", dict(c=2, **Q)), ("查一下{topic}的数据", dict(e=2)),
                   "测一下{feature}功能", ("写个脚本统计一下{topic}", {}), "{doc}该写了", "{doc}要交了", "{doc}还没写", "{doc}得更新一下", ("{form}还没填", dict(e=1)),
                   ("找{PW}问一下{topic}", dict(c=0, **Q)), ("给{PW}一个答复", dict(c=0, e=1)), ("订出差的机票和酒店", dict(c=2, e=1)), ("{topic}要跟{PW}确认", dict(c=0, **Q))])
    + G("l", 4, 1, ["把衣服洗了", "把碗洗了", ("把垃圾倒了", Q), ("把{room}收拾一下", dict(e=2)), ("把{room}打扫了", dict(e=3)), "把猫砂换了", "把床单换了",
                   ("把阳台上的衣服收一下", Q), ("把快递取了", dict(c=3)), ("把{item}买了", dict(c=3, e=2)), ("把水电费交一下", dict(c=2, **Q)),
                   ("把房租转给<房东>", dict(c=2, **Q)), ("把快递寄了", dict(c=3)), ("把药吃了", Q), ("把车洗了", dict(c=3, e=2)), ("把花浇了", Q), ("把{item}退了", dict(c=3)),
                   ("取一下快递", dict(c=3)), ("去[医院]取一下体检报告", dict(c=3, e=2)), "洗一下床单被套", ("找<物业>修一下楼道的灯", dict(c=2)), "擦一下桌子",
                   ("约一下{svc}", dict(c=2)), ("问一下{PL}几点到", dict(c=2, **Q)), ("{item}没了，记得买", dict(c=3, e=2)), ("{item}快用完了，要买", dict(c=3, e=2)),
                   ("房租该交了", dict(c=2, **Q)), ("车该保养了", dict(c=3, e=4)), ("头发该剪了", dict(c=3, e=3)), ("话费该充了", dict(c=2, **Q)),
                   ("猫该打疫苗了", dict(c=3, e=3)), ("信用卡该还了", dict(c=2, **Q)), ("家里没{item}了", dict(c=3, e=2)), ("{room}该收拾了", dict(e=2)),
                   ("驾照快到期了，要换", dict(c=3, e=4)), ("电费要交了", dict(c=2, **Q)), ("帮{PL}把快递寄了", dict(c=3)), ("给{PL}订一束花", dict(c=2)),
                   ("给猫买点罐头", dict(c=3, e=2)), ("下班顺路去拿快递", dict(c=3)), ("回去把{room}收拾了", dict(e=2)), ("大扫除", dict(e=4)), ("跑五公里", dict(c=3, e=2))])
    + G("l", 0, 5, ["装修{room}", "准备{exam}考试", "学{skill}", "读完《{book}》", "减肥十斤", "找工作", "换工作", "写毕业论文", "买房", "办签证", "筹备婚礼",
                   "搬家", "规划{place}旅行", "考驾照", "给<孩子>找幼儿园", "准备年夜饭", "学会{skill}", "整理全屋收纳", "办理落户", "准备马拉松", "考{cert}",
                   "把{skill}学起来", "安排{place}的行程", "给{PL}办生日派对", "换一台车", "把房子租出去", "备孕", "申请留学"], s=False)
)
WAITS = [  # 等别人：mine=False。{help} 是对方要做的事
    "等{P}回复{topic}", "等{P}的{doc}", "等{P}确认{topic}", "{P}说会把{doc}发我", "{P}答应帮我看{doc}", "已经让{P}去处理{topic}了", "{doc}已经发给{P}了，等他反馈",
    "{P}在处理{topic}，等结果", "{P}那边在走{flow}流程", "等{P}回电话", "等{flow}审批下来", "{topic}交给{P}了", "拜托{P}帮忙订票了", "{P}负责{topic}，我等结果",
    "等{P}把钱转过来", "等{P}回消息", "{P}说他来搞定{topic}", "让{P}出{doc}了，等他给", "{doc}在{P}那审着", "等{P}给报价", "{P}会帮我带{item}", "等{P}签字",
    "{P}说会联系我", "已经催过{P}了，等回复", "{topic}的事{P}在跟", "等{P}那边排期", "{P}答应把{item}寄过来", "委托{P}去办{biz}了",
]
WAITS_NOP = ["等快递到", "等退款到账", "等面试结果", "等体检报告出来", "等审批结果", "等offer", "等发票寄过来", "等<维修师傅>上门", "等银行回电", "等签证出签"]
WAIT_TAILS = ["，{T}问一下", "，{T}跟进", "，{T}催一下", "，他说{T}给", "，{T}前应该有结果", " {T}再确认", "，{T}没消息就催", "，{T}看看进展"]
SOMEDAYS = ["以后想{big}", "有空{act}", "哪天去{place}玩", "将来想学{skill}", "有机会试试{thing}", "想{big}，以后再说", "等有钱了买{bigitem}", "退休以后去{place}",
            "也许可以{act}", "有时间的话{big}", "以后有机会{big}", "想去{place}看看", "哪天试试{thing}", "有空了学学{skill}", "将来也许{big}", "什么时候去趟{place}",
            "一直想{big}", "改天{act}", "闲了可以{act}", "以后再考虑{big}", "回头有空{act}", "想过要不要{big}", "或许哪天{big}", "有朝一日{big}", "考虑一下{big}"]
QUERIES = ["还有什么没做", "今天要干嘛", "现在该干嘛", "接下来做什么", "这周做完了什么", "{doc}那件事到哪了", "{T}有什么安排", "我有哪些等别人的事", "还剩几件事",
           "有什么快到期的", "今天完成了多少", "{P}那边有什么要跟进的", "下一步做什么", "有什么可以做的", "无聊了，有什么好看的", "有空了干点啥", "最近收藏了啥",
           "{T}忙不忙", "这周还有多少事", "哪些事拖最久了", "帮我看看{doc}交了没", "今天还有几个会", "{T}要交什么", "有什么两分钟能搞定的", "{topic}进展如何",
           "我现在手上有几个项目", "列一下工作上的事", "生活上还有啥没办", "今天的任务", "看下清单", "有没有过期的", "{P}的事处理了吗", "{T}几点开会",
           "我是不是忘了什么", "现在做哪件最合适", "还有多少待办", "收集箱里有什么", "{doc}是哪天截止", "最近都忙了些啥", "上周完成了几件", "有什么在等回复的吗",
           "{T}有空吗", "帮我找一下{topic}相关的", "哪件最急", "先做哪个", "今天还剩多少时间的活", "我跟{P}约的是什么时候", "有啥好看的推荐", "可以做点什么"]
URL_HOSTS = ["mp.weixin.qq.com/s/", "www.bilibili.com/video/BV", "zhuanlan.zhihu.com/p/", "github.com/foo/", "juejin.cn/post/", "www.xiaohongshu.com/explore/", "b23.tv/", "movie.douban.com/subject/", "youtu.be/", "sspai.com/post/"]

CN = "零一二三四五六七八九十"
SURNAMES = "张王李赵刘陈杨黄周吴徐孙马朱胡郭何林罗高郑梁谢宋唐许韩冯邓曹彭曾肖田董袁潘于蒋蔡余杜叶程苏魏吕丁任沈姚卢"
W_TITLES = "总 经理 工 老师 姐 哥 主任 律师 总监 主管 组长 博士 会计 秘书 老板 医生 护士长 校长 所长 队长 师傅 教授 店长 厂长".split()
L_TITLES = "阿姨 叔叔 医生 老师 师傅 教练 大爷 奶奶 姐 哥 大姐 大哥 婆婆".split()
EN_NAMES = "Amy Jack Lucy David Emma Leo Nina Sam Eric Cindy Frank Ivy Jason Mia Owen Ruby Vince Zoe".split()
KIN = "二姨 三叔 姑姑 岳母 丈母娘 公公 婆婆 堂弟 表妹 外甥 侄子 干妈 同桌 学长 师兄 导师 辅导员 宿管 小姨 舅妈 姥姥 姥爷 老妈 老爸 我姐 我弟 娃 闺女 小孩 爸妈 父母 丈夫 妻子".split()
ORGS = "厂家 快递员 保险公司 装修公司 中介 卖家 客服 银行 学校 居委会 社区 物流 平台 审核 运维 市场部 人事 技术部 售后 代理商 合作方 房管局 税务局".split()
PLACE_PRE = ["", "", "", "市", "区", "人民", "第一", "中心", "东门", "南山", "朝阳", "西湖", "高新", "万象", "星河", "和平", "解放路", "中山路", "科技园", "大学城", "楼下的", "公司附近的", "小区里的", "对面的", "老", "新", "附近的"]
PLACE_TYPE = "医院 银行 公园 小学 商场 地铁站 咖啡馆 餐厅 酒店 大厦 广场 图书馆 体育馆 健身房 菜市场 派出所 机场 车站 药店 书店 工厂 仓库 门店 营业厅 办事处 会议室 办公室 实验室 食堂 宿舍 游泳馆 理发店 修车行 快递站 政务大厅 电影院 幼儿园 中学 诊所 驾校 民政局 码头 展厅".split()
CITIES = "杭州 上海 北京 深圳 广州 成都 武汉 南京 西安 苏州 长沙 香港 东京 老家 天津 厦门 昆明 郑州".split()
DOC_PRE = "年度 季度 Q1 Q2 Q3 Q4 上线前的 客户要的 新版 最终版 第二版 下一版 那个 这周的 项目 部门 春节活动的 新品 内部 对外 昨天的 上个月的 去年的".split()
NV = [("快递", "取"), ("快递", "拿回来"), ("牛奶", "买"), ("水电费", "交"), ("房租", "转"), ("衣服", "洗"), ("周报", "发"), ("周报", "写"), ("邮件", "回"), ("电话", "打"),
      ("PPT", "做"), ("合同", "签"), ("票", "订"), ("机票", "买"), ("作业", "检查"), ("药", "吃"), ("垃圾", "倒"), ("代码", "合"), ("bug", "修"), ("文档", "更新"),
      ("报销", "提"), ("体检", "做"), ("车", "洗"), ("猫砂", "换"), ("钱", "转"), ("发票", "开"), ("会", "开"), ("材料", "交"), ("头发", "剪"), ("疫苗", "打"),
      ("菜", "买"), ("被子", "晒"), ("地", "拖"), ("方案", "改"), ("数据", "导"), ("简历", "投"), ("酒店", "订"), ("礼物", "寄"), ("论文", "交"), ("驾照", "换")]


def person(r, work):
    k = r.random()
    if k < 0.45:
        return r.choice(WORK_P if work else LIFE_P)
    sur = r.choice(SURNAMES)
    if k < 0.7:
        return sur + r.choice(W_TITLES if work else L_TITLES)
    if k < 0.82:
        return r.choice(["小", "老"]) + sur
    if k < 0.9:
        return r.choice(EN_NAMES) if work else r.choice(KIN)
    return r.choice(ORGS if work else KIN)


def place(r):
    k = r.random()
    if k < 0.4:
        return r.choice(LOCS)
    if k < 0.52:
        return r.choice(CITIES)
    return r.choice(PLACE_PRE) + r.choice(PLACE_TYPE)


def cn_num(n):
    if n <= 10:
        return CN[n]
    if n < 20:
        return "十" + CN[n - 10]
    return CN[n // 10] + "十" + (CN[n % 10] if n % 10 else "")


def gen_time(r):
    """返回 (文字, 是否带钟点)。"""
    wd = r.choice(["周", "星期", "礼拜", "这周", "本周", "下周", "下下周", "下星期", "下礼拜"]) + r.choice("一二三四五六日天")
    mon, day = r.randint(1, 12), r.randint(1, 28)
    days = [
        (6, ["今天", "明天", "后天", "大后天"]), (5, [wd]), (2, ["周末", "这周末", "下周末", "月底", "下个月初", "这个月底", "年底", "下个月", "下周", "这周"]),
        (2, [f"{day}号", f"{mon}月{day}号", f"{mon}月{day}日", f"下个月{day}号", f"{mon}.{day}", f"{mon}/{day}", f"{cn_num(day)}号", f"{cn_num(mon)}月{cn_num(day)}号"]),
        (1, [f"{r.choice(['两', '三', '3', '5', '十', '2'])}天后", "过两天", "过几天", f"{r.choice(['一', '两', '2'])}周后", "下个月中旬", "元旦", "国庆", "春节前后", "明年", "月初"]),
    ]
    h = r.randint(1, 12)
    hs = r.choice([str(h), cn_num(h)]) if h != 2 else r.choice(["2", "两"])
    part = r.choice(["上午", "下午", "晚上", "早上", "中午", "傍晚", "", "", ""])
    clock = part + hs + r.choice(["点", "点", "点", "点半", "点一刻", f"点{r.choice(['十', '二十', '15', '30', '45', '四十'])}", "点钟", "点整"])
    if r.random() < 0.2:
        clock = f"{r.randint(7, 22)}:{r.choice(['00', '30', '15', '45'])}"
    k = r.random()
    pool = r.choices([p for _, p in days], weights=[w for w, _ in days])[0]
    d = r.choice(pool)
    if k < 0.38:
        return d, False
    if k < 0.50:
        return r.choice(["今天", "明天", "后天", wd]) + r.choice(["上午", "下午", "晚上", "早上", "中午"]), False
    if k < 0.58:
        return r.choice(["今晚", "明早", "明晚", "今早", "今天晚上", "明天一早", "今天下班前", "明天下班后", "午饭后", "下班后", "睡前"]), False
    if k < 0.84:
        return r.choice([d, d, "今天", "明天", wd, "今晚" if "晚" not in clock and "午" not in clock and "早" not in clock else "明天"]) + r.choice(["", "", " "]) + clock, True
    if k < 0.94:
        return clock, True
    return r.choice(["半小时后", "一小时后", "两小时后", "10分钟后", "一个小时以后", "待会儿", "等会", "过会儿", "马上", "一会儿"]), True


class Sent:
    """拼句子并记录片段位置。"""

    def __init__(self):
        self.s, self.spans, self._t = "", [], None

    def add(self, text, tag=None):
        if tag and text:
            self.spans.append([len(self.s), len(self.s) + len(text), tag])
        self.s += text
        return self

    def title_begin(self):
        self._t = len(self.s)

    def title_end(self):
        if self._t is not None and len(self.s) > self._t:
            self.spans.append([self._t, len(self.s), "TITLE"])
        self._t = None


def fill(r, sent, tpl, dom=None, time=None):
    """把模板写进句子。返回这句话的领域（看人时由选到的人决定）。"""
    for lit, slot, loc, per in re.findall(r"([^{\[<]*)(?:\{(\w+)\}|\[([^\]]+)\]|<([^>]+)>)?", tpl):
        sent.add(lit)
        if loc:
            sent.add(loc, "LOC")
        if per:
            sent.add(per, "PER")
        if not slot:
            continue
        if slot in ("P", "PW", "PL"):
            if slot == "P" and dom is None:
                dom = r.choice(["w", "l"])
            pool = WORK_P if slot == "PW" or (slot == "P" and dom == "w") else LIFE_P
            sent.add(person(r, pool is WORK_P), "PER")
        elif slot == "L":
            sent.add(place(r), "LOC")
        elif slot == "T":
            sent.add(time or gen_time(r)[0], "TIME")
        elif slot.startswith("n") and slot[1:].isdigit():
            sent.add("".join(r.choice("0123456789") for _ in range(int(slot[1:]))))
        elif slot == "phone":
            sent.add("1" + r.choice("3589") + "".join(r.choice("0123456789") for _ in range(9)))
        elif slot == "mon":
            sent.add(str(r.randint(1, 12)))
        elif slot == "day":
            sent.add(str(r.randint(1, 28)))
        elif slot in ("act", "big"):
            pool = [a for a in ACTIONS if a[1]["s"] == (slot == "act") and "{T}" not in a[0]]
            t, d = r.choice(pool)
            dom = fill(r, sent, t, d["d"]) or dom
        elif slot == "doc" and r.random() < 0.35:
            sent.add(r.choice(DOC_PRE) + r.choice(V["doc"]))
        else:
            sent.add(r.choice(V[slot]))
    return dom


def masked(intent, **kw):
    lab = dict(intent=intent, act=None, single=None, two=None, mine=None, spec=None, ctx=None, est=None, domain=None, imp=None)
    lab.update(kw)
    return lab


def punct(r, sent):
    sent.add(r.choices(["", "。", "！", "~", "…", "吧", "哈"], weights=[70, 12, 5, 2, 2, 5, 4])[0])


def comma(r):
    return r.choices(["，", " ", ",", "", "。"], weights=[60, 18, 8, 8, 6])[0]


def gen_add(r):
    s = Sent()
    if r.random() < 0.12:
        s.add(r.choice(FILLERS) + r.choice(["", "，", " "]))
    if r.random() < 0.14:  # 等别人
        nop = r.random() < 0.2
        s.title_begin()
        dom = fill(r, s, r.choice(WAITS_NOP if nop else WAITS))
        s.title_end()
        if r.random() < 0.4:
            fill(r, s, r.choice(WAIT_TAILS))
        punct(r, s)
        return s, masked("add", act=0, single=1, two=0, mine=0, spec=0, ctx=0, est=1, domain=DOMAINS.index("work" if dom == "w" else "life") if dom else None, imp=1)
    tpl, d = r.choice(ACTIONS)
    d = dict(d)
    has_t = r.random() < 0.62
    ttext, clock = gen_time(r) if has_t else (None, False)
    deadline = has_t and r.random() < (0.15 if d["a"] else 0.5)
    imp = 1
    if r.random() < 0.1:
        imp = 2
        if r.random() < 0.5:
            s.add(r.choice(HIGH_CUES) + r.choice(["，", "！", "："]))
            imp_done = True
        else:
            imp_done = False
    elif r.random() < 0.07:
        imp, imp_done = 0, False
    else:
        imp_done = True

    def action():
        s.title_begin()
        nonlocal d
        d["d"] = fill(r, s, tpl, d["d"])
        s.title_end()

    def time():
        s.add(ttext, "TIME")

    if not has_t:
        s.add(r.choices(["", "要", "记得", "别忘了", "得", "需要", "提醒我", "待办：", "todo ", "想起来还要", "还得", "该", "要去", "帮我记一下", "记个事，", "我要", "得去", "抽空", "尽快", "找时间"],
                        weights=[40, 6, 6, 5, 4, 3, 4, 2, 2, 2, 3, 2, 2, 3, 2, 3, 2, 3, 3, 3])[0])
        action()
        s.add(r.choices(["", "了", "一下"], weights=[85, 8, 7])[0] if not s.s.endswith("一下") else "")
    elif deadline:
        k = r.randrange(9)
        dl = r.choice(["前", "之前", "以前", "前"])
        if k == 0:
            time(); s.add(dl); s.add(r.choice(["", "要", "得", "必须", "需要", "把事情做了："][:5])); action()
        elif k == 1:
            action(); s.add(comma(r)); time(); s.add(dl + r.choice(["", "交", "搞定", "完成", "要", "给到", "弄好"]))
        elif k == 2:
            action(); s.add(" "); time(); s.add(r.choice(["截止", " deadline", "到期", "是死线"]))
        elif k == 3:
            action(); s.add(comma(r) + r.choice(["ddl是", "截止时间", "最晚", "deadline ", "期限是"])); time()
        elif k == 4:
            s.add(r.choice(["最晚", "最迟", "务必在"])); time(); s.add(r.choice(["", "前"])); action()
        elif k == 5:
            time(); s.add(dl + r.choice(["记得", "别忘了", "一定要"])); action()
        elif k == 6:
            s.add(r.choice(["提醒我", "记得", "别忘了"])); time(); s.add(dl); action()
        elif k == 7:
            action(); s.add("，要在"); time(); s.add(dl + r.choice(["做完", "完成", "搞定"]))
        else:
            s.add("赶在"); time(); s.add(dl); action()
    else:
        k = r.randrange(12)
        if k <= 2:
            time(); s.add(r.choice(["", "", " "])); action()
        elif k == 3:
            time(); s.add(r.choice(["要", "得", "需要", "记得", "要去", "别忘了", "该"])); action()
        elif k == 4:
            s.add(r.choice(["提醒我", "记得", "别忘了", "帮我记一下", "记一下"])); time(); action()
        elif k == 5:
            action(); s.add(comma(r)); time()
        elif k == 6:
            time(); s.add(comma(r)); action()
        elif k == 7:
            time(); s.add(r.choice(["有个", "有", "约了", "安排了"]) if d["a"] else r.choice(["要", "得"])); action()
        elif k == 8:
            action(); s.add(r.choice(["，时间是", "，定在", " 时间", "，约的"])); time()
        elif k == 9 and "{P" in tpl and tpl.startswith(("和", "跟", "给")):  # 时间插在动作中间：标题里嵌着时间
            m = re.match(r"((?:和|跟|给)\{\w+\})(.*)", tpl)
            s.title_begin(); d["d"] = fill(r, s, m.group(1), d["d"]); time(); fill(r, s, m.group(2), d["d"]); s.title_end()
        elif k == 10:
            time(); s.add(r.choice(["的时候", "那会儿", "左右", "开始"])); action()
        else:
            s.add(r.choice(["", "我", "咱们"])); time(); s.add(r.choice(["", "去", "要"])); action()
    est = d["e"]
    two = int(d["q"])
    if d["s"] and r.random() < 0.1:
        cue, est = r.choice(EST_CUES)
        s.add(comma(r) + cue)
        two = int(est == 0)
    if not imp_done:
        s.add(r.choice(["，", " ", "，这个"]) + r.choice(HIGH_CUES if imp == 2 else LOW_CUES))
    punct(r, s)
    single = int(d["s"])
    spec = int(has_t and not deadline and (clock or d["a"]))
    return s, masked("add", act=0, single=single, two=two if single else 0, mine=1, spec=spec, ctx=d["c"], est=est,
                     domain=DOMAINS.index("work" if d["d"] == "w" else "life"), imp=imp)


def gen_info(r):
    s = Sent()
    if r.random() < 0.6:  # 资料
        s.add(r.choices(["", "记一下，", "备忘：", "记录：", "记下来 ", "存个信息：", "备注一下，"], weights=[50, 15, 8, 6, 7, 6, 8])[0])
        s.title_begin(); dom = fill(r, s, r.choice(INFO)); s.title_end()
        act = 1
    else:  # 以后也许
        s.title_begin(); dom = fill(r, s, r.choice(SOMEDAYS)); s.title_end()
        act = 2
    punct(r, s)
    return s, masked("add", act=act, domain=None if dom is None else DOMAINS.index("work" if dom == "w" else "life"))


def gen_mark(r):
    s = Sent()
    media = r.random() < 0.75
    if media:
        thing = r.choice(SHOWS) if r.random() < 0.55 else r.choice(ARTICLES)
        if r.random() < 0.4:
            thing = "《" + thing + "》"
        thing += r.choice(["", "", "", " 第二季", " 第三集", "，听说不错", " 豆瓣9.2", " 电影", "，" + r.choice(LIFE_P) + "推荐的"])
    else:
        thing = "https://" + r.choice(URL_HOSTS) + "".join(r.choice("abcdefghijkmnpqrstuvwxyz0123456789") for _ in range(r.randint(6, 12)))
        if r.random() < 0.4:
            thing = r.choice(ARTICLES) + " " + thing
    k = r.random()
    if k < 0.5:
        s.add(r.choice(["mark一下：", "mark ", "收藏 ", "收藏一下", "稍后看 ", "存一下", "记一下这个 ", "马克：", "稍后再看：", "先存着 ", "想看 ", "待看：", "加到想看 ", "种草 ", "回头看 "]))
        s.title_begin(); s.add(thing); s.title_end()
    elif k < 0.65 and media:
        s.title_begin(); s.add(thing); s.title_end(); s.add(r.choice([" 有空看", "，mark", " 收藏", " 稍后看", "，先存着", " 回头看看", " 想看"]))
    else:
        s.title_begin(); s.add(thing); s.title_end()
    return s, masked("mark", act=2)


def gen_ref(r, intent):
    """做完了 / 取消 / 改时间：标题片段指向已有的那件事。"""
    s = Sent()
    tpl, d = r.choice([a for a in ACTIONS if "{T}" not in a[0]])
    noun = r.random() < 0.35

    def target():
        s.title_begin()
        if noun:
            s.add(r.choice(V["doc"] + V["meeting"] + ["快递", "电话", "体检", "机票", "房租", "衣服", "作业", "牙医", "发票", "材料", "那个 bug", "邮件", "报告"]))
        else:
            fill(r, s, tpl, d["d"])
        s.title_end()

    if intent in ("done", "cancel") and r.random() < 0.3:
        n, v = r.choice(NV)
        forms = (["{n}{v}了", "{n}{v}好了", "{n}已经{v}了", "{n}{v}完了", "刚把{n}{v}了", "{n}{v}过了", "{n}我{v}了", "{n}{v}掉了", "已经把{n}{v}了", "{n}都{v}好了", "{n}{v}完交上去了", "{n}搞定"]
                 if intent == "done" else ["{n}不用{v}了", "不{v}{n}了", "{n}先不{v}了", "{n}不{v}了", "不用{v}{n}了", "{n}别{v}了", "把{v}{n}那条删掉", "{n}那个先搁置，不{v}了"])
        f = r.choice(forms)
        at = f.index("{n}")
        s.add(f[:at].format(v=v)); s.title_begin(); s.add(n); s.title_end(); s.add(f[at + 3:].format(v=v))
        punct(r, s)
        return s, masked(intent)
    if intent == "done":
        k = r.randrange(8)
        if k == 0 and not noun:
            s.add(r.choice(["已经", "刚", "刚刚", "我已经", "早上已经"])); target(); s.add(r.choice(["了", "完了", "过了"]))
        elif k == 1:
            s.add(r.choice(["√ ", "done ", "完成：", "搞定：", "已完成 "])); target()
        elif k == 2:
            s.add("把"); target(); s.add(r.choice(["划掉", "勾掉", "标成完成", "标记为已完成"]))
        else:
            target()
            s.add(r.choice(["做完了", "搞定了", "完成了", "弄好了", "那件事做完了", "已经搞定", " done", "ok了", "好了", "办完了", "处理完了", "结束了", "已完成", "弄完了", "解决了", "搞定"]
                           + (["交了", "写完了", "已提交", "发了", "开完了", "取了", "打过了", "买了"] if noun else [])))
    elif intent == "cancel":
        k = r.randrange(6)
        if k == 0 and not noun:
            s.add(r.choice(["算了，不", "不用", "先不", "不打算", "决定不"])); target(); s.add(r.choice(["了", ""]))
        elif k == 1:
            s.add(r.choice(["删掉", "取消", "去掉", "删除", "撤销"])); target()
        else:
            target(); s.add(r.choice(["不用做了", "取消了", "不用弄了", "先不做了", "不做了", "作废", "不需要了", "黄了", "不搞了", "算了", "取消", "不用管了", "没必要了", "不去了" if not noun else "取消了"]))
    else:
        t = gen_time(r)[0]
        k = r.randrange(5)
        if k == 0:
            s.add("把"); target(); s.add(r.choice(["改到", "推到", "挪到", "延到", "提前到", "调到"])); s.add(t, "TIME")
        elif k == 1:
            target(); s.add(r.choice(["改成", "改为"])); s.add(t, "TIME"); s.add(r.choice(["", "交", "了", "再做"]))
        elif k == 2:
            target(); s.add(r.choice(["的时间改成", "的截止日期改为", "时间调整到", "的日期换成"])); s.add(t, "TIME")
        else:
            target(); s.add(r.choice(["改到", "推到", "延期到", "挪到", "延后到", "提前到", "推迟到", "顺延到", "往后推到"])); s.add(t, "TIME"); s.add(r.choice(["", "", "了", "吧"]))
    punct(r, s)
    return s, masked(intent)


def gen_query(r):
    s = Sent()
    if r.random() < 0.18:
        n, v = r.choice(NV)
        s.add(r.choice(["{n}{v}了吗", "{n}{v}了没", "{n}{v}没{v}", "我是不是还有{n}没{v}", "{n}是不是还没{v}", "{n}{v}了没有", "我{n}{v}了吗", "还有{n}要{v}吗"]).format(n=n, v=v))
        return s, masked("query")
    fill(r, s, r.choice(QUERIES))
    s.add(r.choices(["", "？", "?", "啊", "呢", "呀"], weights=[40, 35, 8, 5, 8, 4])[0])
    return s, masked("query")


def gen_single(r):
    k = r.random()
    if k < 0.56:
        return gen_add(r)
    if k < 0.66:
        return gen_info(r)
    if k < 0.73:
        return gen_mark(r)
    if k < 0.80:
        return gen_ref(r, "done")
    if k < 0.85:
        return gen_ref(r, "cancel")
    if k < 0.90:
        return gen_ref(r, "reschedule")
    return gen_query(r)


def strip_tail(text):
    while text and text[-1] in "。！~…":
        text = text[:-1]
    return text


def gen_multi(r):
    """一句话里说了几件事：记录每件事的起点。句级标签不参与训练（切开后逐件再判）。"""
    n = r.choices([2, 3, 4, 5], weights=[55, 28, 12, 5])[0]
    text, spans, seg = "", [], []
    if r.random() < 0.4:
        sep = r.choice(["，", "，", "、", " ", "；", "\n", "", ",", "。", "，然后", "，再"])
        singles = [a for a in ACTIONS if a[1]["s"] and "{T}" not in a[0] and "，" not in a[0]]
        for i in range(n):
            s = Sent()
            if r.random() < (0.35 if i == 0 or sep else 0.9):
                s.add(gen_time(r)[0], "TIME")
                s.add(r.choice(["", "", "要", " "]))
            s.title_begin(); fill(r, s, *[(t, d["d"]) for t, d in [r.choice(singles)]][0]); s.title_end()
            if i:
                text += sep
            seg.append(len(text))
            spans += [[a + len(text), b + len(text), ty] for a, b, ty in s.spans]
            text += s.s
        return dict(text=text, labels=masked(None), spans=spans, seg=seg)
    for i in range(n):
        while True:
            s, lab = (gen_add(r) if r.random() < 0.8 else gen_single(r))
            if lab["intent"] != "query":
                break
        t = strip_tail(s.s)
        if i:
            text += r.choice(CONNECT)
        seg.append(len(text))
        spans += [[a + len(text), b + len(text), ty] for a, b, ty in s.spans if b <= len(t)]
        text += t
    return dict(text=text, labels=masked(None), spans=spans, seg=seg)


def make(n_single, n_multi, seed):
    r = random.Random(seed)
    out, seen = [], set()
    while len(out) < n_single:
        s, lab = gen_single(r)
        if s.s in seen or not (2 <= len(s.s) <= 90):
            continue
        seen.add(s.s)
        out.append(dict(text=s.s, labels=lab, spans=s.spans, seg=[0]))
    for _ in range(n_multi):
        out.append(gen_multi(r))
    r.shuffle(out)
    return out


if __name__ == "__main__":
    Path("data").mkdir(exist_ok=True)
    for name, ns, nm, seed in [("train", 36000, 9000, 1), ("dev", 1600, 400, 2)]:
        rows = make(ns, nm, seed)
        Path(f"data/{name}.jsonl").write_text("\n".join(json.dumps(x, ensure_ascii=False) for x in rows) + "\n")
        print(name, len(rows))
    r = random.Random(7)
    for _ in range(40):
        s, lab = gen_single(r)
        print(s.s, "|", {k: v for k, v in lab.items() if v is not None}, [(s.s[a:b], t) for a, b, t in s.spans])
    for _ in range(6):
        m = gen_multi(r)
        print(repr(m["text"]), m["seg"])
