# DeskPet — macOS 桌宠猫咪提醒器

macOS 菜单栏常驻桌宠应用。一只像素猫住在你的桌面上，会走路、趴下、睡觉、被你拎起来，到时间了提醒你喝水、休息。

## 技术栈

- Swift 5 + AppKit，macOS 13+
- 纯代码构建，无 Storyboard/XIB
- 入口：`main.swift` → `AppDelegate`
- 菜单栏 App，透明无边框悬浮窗口
- ServiceManagement 框架实现开机自启动

## 项目结构

```
DeskPet/
├── main.swift              # App 入口
├── AppDelegate.swift       # 菜单栏、猫窗口、提醒逻辑、拖拽、行为循环、窗口缩放
├── Models.swift            # CatState, ReminderItem, AlarmItem, GlobalMode, AppLanguage 数据模型
├── CatFrames.swift         # Unicode 动画帧 + PNG sprite 加载（含动作组）+ 自定义图标
├── CatView.swift           # DraggableCatView — 鼠标拖拽处理 + CatWindow/OverlayWindow
├── CatRenderer.swift       # Core Graphics 猫绘制（当前未使用，保留备用）
├── CatWindowController.swift # 旧窗口控制器（当前未使用）
├── SettingsManager.swift   # UserDefaults 存储：模式、声音、语言、开机启动、提醒列表、闹钟列表、猫大小
├── ReminderManager.swift   # 定时器管理，按 GlobalMode 决定提醒强度
├── FocusManager.swift      # 番茄钟打卡：会话开始/结束/取消、计划时长到点回调、持久化恢复
├── DutyManager.swift       # 上/下班 envelope + 休息/私人时间段管理
├── AlarmManager.swift      # 闹钟管理，定时检查、按时触发、贪睡
├── Info.plist
├── DeskPet.entitlements
├── Assets.xcassets/        # AppIcon（像素猫图标，全套 10 尺寸）
└── Sprites/                # 内置「default」皮肤：PNG 帧（按文件夹分状态，支持动作组）
    ├── icon/               # App 图标（同步到 Assets.xcassets）
    ├── idle/               # 待机（支持动作组子文件夹，如 blink/, tail/）
    ├── lying_down/         # 趴下 + 睡觉共用的姿势池（动作组：front/, side/, curl/ …）；趴着无 zzZ，入睡后同一姿势叠加 zzZ
    ├── sleeping/           # 内置皮肤留空（姿势都放 lying_down/）；外部皮肤想要「只在睡着时出现」的姿势才用它
    ├── yawn/               # 过渡：入睡前播一遍（skin.json when=before_sleep）
    ├── stretch/            # 过渡：醒来后播一遍（skin.json when=after_sleep）
    ├── walk_right/         # 右走侧面视角
    ├── walk_left/          # 左走侧面视角
    ├── reminder/           # 提醒动画
    ├── dragged/            # 被拎起（支持动作组，如 front/, side/）
    ├── attacking/          # 攻击/挥爪（点击多次触发）
    ├── playing/            # 玩耍
    ├── chasing_tail/       # 追尾巴
    ├── belly_up/           # 翻肚皮
    ├── grooming/           # 舔毛（舔爪子、舔毛）
    └── paw_print/          # 爪印
DeskPet/Sounds/             # 顶层音频 = 随机猫叫池（多放几个就随机播）
    └── yawn/               # 子文件夹 = 同名额外动作的专属音效（动作开始时随机播一个）

~/Library/Application Support/DeskPet/Skins/<name>/   # 外部皮肤（不入仓库，无需重新编译）
    ├── skin.json           # 可选：aliases（自有文件夹名 → 核心状态）+ extras（额外动作参数）
    ├── idle/               # 必需：至少一个 idle 帧，否则皮肤菜单不列出
    ├── lying_down/ walk_left/ walk_right/ reminder/ dragged/ attacking/   # 核心状态，可省略
    ├── icon/0.png          # 可选，缺则用 default 的
    ├── paw_print/0.png     # 可选，缺则用 default 的
    └── <其他任意文件夹>/    # 额外动作：待机时随机播放（coding/、loading/ …）
```

## 当前功能

### 猫咪行为
- **待机** → 像素猫坐姿，支持多动作组随机切换（如眨眼组、尾巴组）
- **趴下** → 安静 30~50s 后趴下，从 `lying_down/` 的动作组里随机选一个姿势（front / side / curl …），不冒 zzZ
- **睡觉** → 趴下和睡觉是两个状态、共用一个姿势池：趴着 1.5~5 分钟后 70% 入睡（30% 直接起来），入睡**沿用趴着时的那个姿势**并叠加浮动 zzZ（只有深睡冒 zzZ），深睡 4~10 分钟后醒。新睡姿 = 在 `lying_down/` 里加一个动作组文件夹。（皮肤若另有 `sleeping/` 帧，则入睡时改从那里随机选）
- **过渡动作** → 自己入睡前播 `when: before_sleep` 的额外动作（内置 yawn），醒来播 `when: after_sleep`（内置 stretch），都只播一遍；没有对应文件夹帧时直接切状态
- **猫不看人的工作状态**（设计原则）→ 人在上班、休息还是 Deep Focus，猫都照常睡觉、玩、走动；行为循环不读 duty 状态，上班/下班打卡都不改变猫在干什么（只叫一声）。切换提醒模式（含超级免打扰）也不动猫的状态。不要加「工作时猫就 X」「下班猫就 Y」「免打扰猫就睡」这类联动；猫只按自己的行为循环来，外部只有拖拽、点击和提醒动画会打断它
- **走路** → 侧面视角像素猫，留爪印，每次随机速度 + 加速/减速曲线
- **额外动作（皮肤定义）** → 随机从 idle 触发，播放皮肤里任意非核心文件夹的帧，到时长后恢复 idle。内置皮肤通过 `Sprites/skin.json` 提供四个，每次 1~2 分钟：玩耍 playing（权重3/90s/0.5s 帧/左右小碎步）、追尾巴 chasing_tail（2/75s/0.25s）、翻肚皮 belly_up（2/90s/0.6s）、舔毛 grooming（3/90s/0.7s）
- **提醒** → 像素猫提醒动画
- **被拎** → 拖拽时窗口拉高 1.3x，支持多动作组（正面/侧面）
- **攻击** → 点击猫咪 5-15 次（随机阈值）后挥爪攻击动画，~2.5s 后恢复（无素材时回退显示 "!"）

### 窗口自适应
- 猫窗口根据 sprite 实际宽高比自动调整大小
- 不同状态的 sprite 尺寸不同时（如坐姿 vs 趴下），窗口跟着变
- 菜单栏滑条可调节猫咪大小（0.5x ~ 3.0x），设置持久保存

### 动作组系统
- 每个状态文件夹支持子文件夹作为"动作组"
- 切换状态时随机选择一个动作组，组内帧按 0.png, 1.png 顺序播放
- 兼容旧的扁平布局（无子文件夹时直接读 0.png, 1.png）
- 动作组在状态切换时选定，动画期间保持不变

### 强提醒 — 窗口缩放动画
1. 猫走到屏幕中央（侧面行走）
2. 窗口等比放大 3x（8 步 smoothstep 缓动）
3. 全屏半透明遮罩 + 白底圆角卡片（猫正下方）
4. 提醒期间猫不可拖拽，必须通过对话框按钮结束
5. 点击关闭后窗口缩回原始大小（6 步缓动）

### 提醒系统
- 默认两个提醒：喝水(30min)、休息眼睛(25min)
- 可添加/编辑/删除/开关任意提醒（文本和间隔均可自定义）
- 提醒强度由「当前模式」全局控制：
  - **正常模式** → 强提醒：窗口放大 + 遮罩 + 必须操作
  - **安静模式** → 软提醒：猫头上方气泡 + OK 按钮，点掉才消失（不会自动消失）；多条软提醒往上叠成一栈（旧的贴近猫、新的在上，上方放不下就往猫下方叠），同一提醒重复触发合并显示「×N」而不是再加一条；软气泡不设 isReminding，猫照常活动、可拖拽，气泡跟着猫走，也不阻塞其他提醒；强提醒期间整栈暂时隐藏，结束后恢复；按钮文字默认「OK」，Deep Focus 到点那条传「收到！/Nice!」
  - **超级免打扰** → 不提醒、猫不出声（猫叫和动作音效都静音），猫照常活动，不会被强制睡觉

### 工作状态系统（state-first，2026-08 重构）
- **打卡上班 → 自动计时**，不再需要开计时器证明"在工作"；Clock in / Break / Clock out 三状态
- 活跃工作段（WorkSegment）自动累计：上班或从休息回来 → stretch 开始；休息/下班 → stretch 结束并落一段记录
- **区块先定（事前声明 + 事后确认）**：上班打卡、休息回来（含工作时间窗到点的上班提示）都先弹 `askBlockIntent`「这段时间主要做什么」——5 个单选（`WorkKind.plannable`，不含待定）+ 可选一句话备注，默认选中 Mixed 回车即开始，数字键 1–5 / ↑↓ 直接选（`BlockPickerView` 是对话框 first responder，Tab 才进备注框），取消 = 不打卡/继续休息。声明存 `activeBlockKind` / `activeBlockNote`（`DutyManager.blockKind/blockNote/setBlock`），开始时猫头出一条 toast「这段：📚 …」
- **切换区块**（菜单「🔀 切换区块…」，在班且未休息时显示）：同一个选择框；旧段按声明的类别直接落记录（不再追问），新段从现在计；声明不到 1 分钟就切 = 改正，不落 0 分钟段。中途不做任何「还在做 X 吗」的打断
- **结束时**（切休息 / 下班，`closeStretchWithPrompt`）：声明了具体类别 → 只问「这段按计划做了吗？」（回车 = 是；「跑偏了…」再弹分类框选实际类别）；声明 Mixed 或没声明 → 原来的事后分类框（默认 Mixed）。`WorkSegment.plannedKind`（可选，旧数据为 nil）记计划类别，`kind` 记实际类别，`drifted` = 声明了具体类别但实际不同；统计多一行「预定区块：按计划 N 段 · 跑偏 M 段」，跑偏的段在记录里标「（计划 📚）」
- `closeStretch(at:kind:note:keepBlock:)`：kind/note 缺省用声明值；默认关段即清掉区块声明，idle 回来「算休息」是打断不是换事，传 `keepBlock: true` 沿用原区块；Deep Focus 开始（未上班/休息中直接开）和「休息中其实一直在工作」不问，区块为 nil 按 Mixed 显示
- 粗分类 WorkKind：🌀混合/统筹（默认）/ 📚研究写作 / 📮行政 / 🧑‍🏫教学 / 📦其他 / ❓待定（仅事后）
- **Deep Focus 降级为可选工具**（openDeepFocus）：只选时长（25/40/50/90/不限/自定义）+ 备注，不选类别，是区块里的计时叠加层——结束/到点不再弹分类框、不切段，区块继续计；开始 = 软 toast（无按钮，8s 自动消失）+猫叫（永远轻），到点 = 跟随全局模式提醒；HUD 显示 🎯 剩余/已用时间；软气泡/toast 不设 isReminding 所以猫可拖拽，只有普通强提醒锁定拖拽
- **上班轻快**（猫叫一声即开始）、**final 下班**：猫叫 + 自动弹出工作统计窗口（今日页）作为收工仪式（猫不再跟着睡觉），不走动画（动画曾导致 isReminding 卡死、拦截所有 idle 弹窗）
- 所有对话框走 runAlertFront（NSApp.activate + window.level = .floating）保证置顶置前——菜单栏 app 直接 runModal 会沉底
- **Idle 检测**（CGEventSource.secondsSinceLastEventType 多事件类型取 min，无需权限，30s 轮询）：
  - 键鼠 30+ 分钟无活动 → 标记 idle candidate，不自动动数据；回来时问「刚才 X 分钟算休息吗？」→ 算休息则 stretch 在离开时刻截断、补插 BreakPeriod、从现在重新计
  - 2 小时+ 无活动 → 问「结束今天吗？」（下班时间记为离开时刻）/ 算休息 / 还在工作；永不自动下班
  - 反向保护：休息中但键鼠持续活跃且已休息 30+ 分钟 → 问「还在休息吗？」（其实一直在工作=整段回溯转工作 / 现在回来 / 还在休息），每 30 分钟最多问一次
- 心跳 workHeartbeat 每 30s 更新（在班时）；启动时 reconcileStretchOnLaunch 把陈旧 stretch 按最后心跳收尾；在班但无 stretch（迁移/恢复）则从现在开始计
- 菜单：状态行 🟢 📚 研究 / 写作「备注」· 这段 47 分钟（当前区块）/ 🟡 休息中 / ⚪️ 已下班；第二行 今日工作+在岗粗略+下次提醒 ETA；主操作蓝色加粗（上班打卡 / 回来继续工作 / 下班打卡）
- 顶栏：工作中 `🌀 47m | 3.5h`（区块 emoji + 这段已做多久，精确到分钟 | 今日累计，半小时制不跳秒）、Deep Focus 🎯mm:ss 秒表、休息 ☕️、下班无
- 统计：Active work / 🎯 Deep Focus / 休息 / 最长连续在线 / 段数·平均 / duty blocks / 宣布下班后又开工 + 日形状条；周/月/年有平均实际工作、平均 duty span、平均下班时间等（2 小时强制休息提醒已移除，休息节奏交给可自定义的间隔提醒）
- **一句话记录，逐级打包**（成果留存，不是绩效；每天的东西不带着走）：四级各一句——天 `daySummaries[yyyy-MM-dd]`（5 点日界的 workday）、周/月/年 `periodSummaries`（键 `W:周一日期` / `M:yyyy-MM` / `Y:yyyy`）。`DutyManager.summary/setSummary`、`periodSummary/setPeriodSummary/isPeriodWrapped/markWrapped`
  - **写**：下班打卡确认框带可选输入框（今天那句，预填已有内容）；菜单「📝 今日一句…」只写今天；工作统计窗口右上角按钮跟着当前页变——今日页写今日一句、本周/本月/今年页写当期那一句（`editStatsSummary` → `editPeriodSummary`），当期的句子在打包前随时可改
  - **看**：统计每页顶部先是本页自己那句，再列下一级：本周页列每天、本月页列每周、今年页列每月（`summaryChildLines`）。月页不出现每天、年页不出现每周。只罗列，不打分、不统计填写率
  - **打包**（`checkWrapUps`，挂 30s idle 定时器，有其他弹窗/强提醒时让路；顺序固定 周→月→年）：周一 5 点后弹「打包上周」= 列上周每天 + 一个输入框写上周一句；每月 1 号弹「打包上个月」= 列该月各周的一句 + 写月一句；元旦弹「打包 X 年」= 列各月 + 写年一句。「打包收下」后下一级和这一句都定稿（setter 拒写）；「稍后再看」保留草稿、1 小时后再弹；周打包多一个「先补写每天…」（`runSummaryEditor`，只列上周未定稿的日子）；平时回头改前几天走统计「本周」页的「补写每天…」按钮（只在本周页显示，列所有未定稿的日子，最多回溯 14 天）。没开 app 就顺延到下次运行；该期下一级没有任何句子（周还要求没上班记录）则静默定稿不弹
  - **归属**：周固定周一→周日（`DutyManager.weekInterval`，不跟系统 locale——en_CN 默认周日起；统计「本周」页也用它）；一周算进它**周日**所在的月，这样 1 号时上个月的每一周都已完整并打包过
  - **坑**：summary API 收「workday 内任意时刻」再过 `workdayKey`；裸的 workday key（00:00）在 5 点前，会被算成前一天——日期列表一律给当天正午（`DutyManager.noon(ofWorkday:)`）。定稿标记：天 `summaryLockedThrough`（= 周打包线）、`monthWrappedThrough`、`yearWrappedThrough`
- 数据：workSegments / activeStretchStart / workHeartbeat / daySummaries / periodSummaries 及定稿标记存 UserDefaults；worklog.json 导出 {segments, deepFocus, daySummaries, periodSummaries} 四组
- **5 点日界**（DutyManager.workdayKey/workdayInterval）：凌晨 5 点前算前一天——跨夜加班归前一晚、凌晨 final 下班不影响当天上午打卡、日/周/月/年统计按 5 点边界分组；「下次提醒」ETA 由 ReminderManager 自维护 nextFires（显示时按间隔自愈推进，睡眠唤醒后不再显示 ~0分）
- 生活提醒（喝水/眼睛等间隔提醒 + 闹钟）完全独立于工作状态，常驻运行

### 上/下班（Duty envelope）
- On duty 表示「工作有权占用注意力」，与「正在计时干活」是两个维度；里面的状态：工作会话（计入 actual work）、休息/私人（手动翻转）、待命 Available/Idle（自动 = 在班且既没干活也没休息）
- 第一次开始工作会话时若未上班 → 弹「开始今天的上班？」确认后记录 on_duty；若当天已下班 → 弹「你已经下班了，重新开工？」记为 reopen（新 DutyPeriod）
- 菜单顶部常驻状态：🟢 上班中 · 10:34（休息中）/ ⚪️ 已下班 · 18:47 / ⚪️ 今天还没上班 + 今日工作时长
- 独立「上班打卡」/「下班打卡…」菜单入口显式切换 on/off duty（已下班再上班会确认 reopen）；间隔提醒（喝水等）与 duty 无关，一直提醒（原「暂停」菜单已移除，提醒开关全部手动控制）
- 菜单状态行显示粗略在岗时长（🟢 上班中 · 在岗 约 3 小时，半小时取整，不显示打卡时刻）；「今日工作」行精确到分钟；顶栏番茄计时精确；主操作（开始/结束工作）用蓝色加粗 attributedTitle 突出
- 「下班打卡…」确认框显示今日汇总并问「这是今天最后一次下班吗？」：今天到此结束（final）/ 暂时下班（可能还回来）；final 后再开工才警告并计为「宣布下班后又开工」，非 final 的重新上班静默通过（正常生活结构）
- 忘记下班被补记的视为 final；统计显示上班段数（duty blocks）和「宣布下班后又开工」次数两个独立指标
- 休息/私人时间：菜单手动开始/结束；开始工作会话或下班时自动结束休息
- **补打卡**（菜单「✍️ 补打卡…」）：一个对话框同时填「上班 / 下班」两个时间（下班留空 = 还在上班）+「今天最后一次下班」勾选；编辑对象是当前开着的上班段，没有则今天最后一段，再没有则新建。两端都可以改早或改晚，不锁死；唯一校验是下班 ≥ 上班和不能是未来，校验失败弹错后保留输入重新弹框。`DutyManager.applyBackfill`：同日其他上班段被新区间盖住的删掉、部分重叠的裁掉；往前补的时段记一条「补打卡」工作段；下班时结束 stretch 和休息（休息开始晚于下班则删掉）；最后把当天工作段/休息裁进 duty envelope 并去重叠（`dedupeOverlaps`，后段让前段、<1 分钟丢弃）。启动时 `removeOverlappingSegments()` 对全部工作段去重叠，重复补打卡造成的双倍统计自动修复
- 忘记下班：下次启动检测到隔天仍 on duty → 弹窗「用最后一段工作结束时间 / 手动输入」，推断值在统计里标 `~`
- 工作时间窗（默认 9:30–18:00，可改可关）：到点弹「开始上班？」、超时弹下班确认，只提醒、从不自动打卡
- 菜单栏图标旁：会话中显示 emoji+分钟，休息 ☕️，在班待命 ⏱，下班无
- 数据：dutyPeriods / breakPeriods 存 UserDefaults

### 闹钟系统
- 按具体时间（时:分）触发提醒，区别于按间隔的提醒系统
- 每个闹钟可独立设置提醒强度（强/软/跟随系统），但超级免打扰模式下始终静音
- 每个闹钟可选每周哪几天响（7 个星期几勾选框，全选=每天，全不选=只响一次后自动禁用）；旧数据 weekdays 为 nil 时回退 repeatDaily 语义
- 支持贪睡（5分钟后再提醒），可按闹钟单独开关
- 非重复闹钟触发后自动禁用
- 菜单栏可添加/编辑/删除/开关闹钟

### 菜单栏
- 菜单栏图标：像素猫图标
- 显示/隐藏猫咪
- 当前模式切换（正常/安静/超级免打扰）
- 提醒列表（开关/编辑/添加/删除），显示每项间隔
- 闹钟列表（开关/编辑/添加/删除），显示时间和强度
- **猫咪大小滑条**（0.5x ~ 3.0x）
- **皮肤子菜单**（内置 default + `~/Library/Application Support/DeskPet/Skins/` 下的外部皮肤，「打开皮肤文件夹…」）
- 始终置顶开关（控制猫窗口是否浮动在所有窗口之上，默认开启）
- 猫叫声音开关
- 开机自启动开关（SMAppService）
- 语言切换（中文 / English）
- 暂停（30分钟/1小时/到明天/立即恢复）
- 测试软提醒/强提醒
- 所有菜单和对话框支持中英双语

### 皮肤系统（Skin）
- `CatFrames.spritesDir` 不再固定：由 `SettingsManager.shared.skinName` 决定（默认 `"default"` = Bundle 内 `Sprites/`，其他名字 = `~/Library/Application Support/DeskPet/Skins/<name>/`）；外部文件夹丢失时自动回退内置
- 外部皮肤与 `Sprites/` 布局完全相同：`<state>/[group/]N.png`，帧名接受 `0.png`、`00.png`、`000.png`，每个文件夹最多 64 帧
- `CatFrames.listSkins()` = default + 所有含 `idle/` 帧的外部文件夹；`ensureSkinsRootDir()` 建目录
- 每皮肤 `icon/0.png`、`paw_print/0.png` 可选，缺则回退 default 皮肤
- 菜单「皮肤 / Skin」子菜单：列出皮肤 + 勾选当前 + 「打开皮肤文件夹…」（创建并在 Finder 中显示）；子菜单每次打开时重新扫描文件夹，放入新皮肤无需重启
- **两层动作库**（skin.json，可选）：
  - 第 1 层核心状态固定在代码里（`CatFrames.coreFolderNames`：idle / lying_down / sleeping / walk_left / walk_right / reminder / dragged / attacking / clicked），皮肤按文件夹名提供；`"aliases": {"sleep": "lying_down", "celebrate": "reminder"}` 让皮肤保留自己的文件夹名（规范名存在且有帧时优先，否则找指向它的 alias）；缺的核心文件夹按原逻辑回退（hasDedicatedSprites 门控、idle 回退）
  - 第 2 层额外动作是数据：皮肤根目录下任何非核心、非保留（icon/paw_print）、非 alias 源的有帧文件夹自动成为待机随机动作，`CatFrames.extraActions()` 列出；`"extras": {"coding": {"weight": 5, "duration": 15, "frameInterval": 0.5, "wiggle": false}}` 可调（默认 weight 2 / duration 90s / 0.5s 帧 / 不晃；weight 0 = 禁用）。weight 是每 5s 待机 tick 相对概率（走路 = 6），duration 秒后回 idle
  - extras 还有两个可选字段：`"when": "idle" | "before_sleep" | "after_sleep"`（默认 idle = 待机随机；后两个是过渡，不参与随机，`CatFrames.transitionAction()` 按 weight 选一个）和 `"loop": false`（帧播一遍就结束，忽略 duration；idle 默认 true，过渡默认 false）。`startCustomAction(_:then:)` + `customActionNextState` 决定播完去哪（before_sleep → sleeping），`finishCustomAction()` 由帧定时器（播一遍）或行为循环（到时长）调用。before_sleep 的文件夹若有与当前趴姿同名的动作组（`yawn/side/`）优先用它
  - `sleeping` 是核心状态：`frameDir` 找不到 sleeping 帧时回退 lying_down（`CatFrames.sleepingSharesLyingFrames`），此时 `setCatState(.sleeping)` 沿用趴着的动作组（`sleepPoseHint` 跨过渡动作保留）；`states.sleeping.frameInterval` 缺省时回退 `states.lying_down`
  - 行为循环里没有写死的动作分支：`CatState.custom` + `AppDelegate.currentCustomAction`，`startCustomAction()` → `setCatState(.custom)` 走同一套 group 选择 / 帧加载 / `resizeCatWindow`，所以每个动作可有不同宽高比
  - 内置 `Sprites/skin.json` 把 playing / chasing_tail / belly_up / grooming 声明为 extras，默认猫行为不变
  - `"states": {"idle": {"frameInterval": 0.1}}` 覆盖核心状态帧速（GIF 拆帧的皮肤通常要 0.1s）；`"rendering": "pixel" | "smooth"` 强制渲染方式，省略 = 放大 ≥2× 才用 nearest-neighbor；`"scale": 0.6` 皮肤级窗口大小倍率（与猫咪大小滑条相乘，`CatFrames.skinScale()`，满画布素材一般 0.5~0.7）；`"reminderScale": 2` 强提醒放大倍数（默认 3）
- 皮肤 `icon/0.png` 只换菜单栏小图标，Dock 图标固定用内置图标（`CatFrames.builtinIcon()`）
  - 「打开皮肤文件夹…」会在 Skins/ 根目录生成 README.txt（`CatFrames.skinsReadme`）说明布局与 skin.json
- 切换流程 `applySkinChange()`：`CatFrames.clearCache()` → 重载当前状态帧（同 catScaleChanged）→ `resizeCatWindow` 适配新宽高比 → 刷新菜单栏图标（Dock 不变）；强提醒放大期间不动窗口
- **像素风渲染**：`MouseTransparentImageView` 自绘（`wantsUpdateLayer = false`，否则 layer-backed NSImageView 直接把图塞进 layer 忽略插值）：源图像素长边 ×2 ≤ 目标显示像素（即放大 ≥2×）时用 `.none`（nearest-neighbor），否则 `.high`；`pixelArtOverride` 由 skin.json `rendering` 强制；`downsampled()` 只缩不放，小帧原样缓存
- 第三方素材文件夹（如 `xiaodouni/`，Live2D 模型 + GIF）在 .gitignore 里，只用来生成外部皮肤，不进仓库
- 第三方角色素材（非开源授权）只放外部皮肤文件夹，**永远不要提交进仓库**；外部皮肤改动不需要 rebuild，内置 `Sprites/` 改动仍需 clean build

### 自定义素材
- 放 PNG 到 `Sprites/` 对应文件夹（或外部皮肤文件夹），命名 `0.png, 1.png, 2.png...`（也接受 `00.png` 零填充），app 自动切换为图片动画
- 新增一个待机动作 = 新建一个文件夹放帧（可选在 skin.json 的 extras 里调权重/时长），不用改代码
- `Sprites/icon/0.png` 替换图标，需用 sips 生成全套尺寸到 Assets.xcassets
- **动作组**：在状态文件夹内创建子文件夹，每个子文件夹为一个动作组。切换状态时随机选择一个动作组播放。兼容旧的扁平布局
- **新素材先压缩**：AI 出图常把光晕藏在全透明像素的 RGB 里，文件会大一倍；用 PIL 清掉 alpha=0 的 RGB、量化成 256 色调色板 PNG（`quantize(256, FASTOCTREE, 不抖动)` + `optimize`），1536×1024 一帧从 ~600KB–1MB 降到 ~70KB，显示尺寸下肉眼无差。画布保持 1536×1024 不裁剪（窗口按画布比例定大小，裁了猫会变大）；运行时内存与源图分辨率无关（加载时缩到显示尺寸再缓存）
- **注意**：内置 `Sprites/` 添加新素材后必须 clean build（Cmd+Shift+K），增量 build 不会同步新资源文件；外部皮肤文件夹不需要 rebuild

## 关键实现细节

### 窗口架构
- **猫窗口** (CatWindow)：动态大小，根据 sprite 比例 + catScale 滑条自适应
- **气泡栈** (softBubbles: [SoftBubble])：每条软提醒一个 SoftBubbleWindow（canBecomeKey，FirstMouseButton 让 OK 一击即中）作为猫窗口的 child window，`layoutSoftBubbles()` 在猫移动/缩放时重排；无按钮的 toast 走 `showSoftToast`，ignoresMouseEvents；`setSoftStackHidden` 在强提醒期间摘下/装回
- **遮罩窗口** (OverlayWindow)：强提醒时全屏半透明遮罩 + 白底卡片在猫下方
- 三个窗口完全分离，互不干扰

### 窗口自适应机制
- `resizeCatWindow(for:)` 根据首帧图片宽高比 + `catScale` 计算窗口大小
- `setCatState()` 切换状态时自动 resize（dragged 除外）
- `draggedWindowHeight` = 窗口高度 × 1.3
- `onDragEnd()` 调用 `layoutCatContent()` 恢复（不再硬编码 150x100）

### zzZ 睡觉动画
- sleeping 状态用 `sleeping/` 的帧，没有则复用 lying_down 的 sprite
- `zzzLabel` 叠加在猫窗口内，sleeping 时显示 z → zZ → zZz 循环浮动
- `startZzzAnimation()` / `stopZzzAnimation()` 在 setCatState 时自动管理

### 拖拽实现
- `CatWindow` 继承 NSWindow，override `canBecomeKey`/`canBecomeMain` 返回 `true`
- `DraggableCatView` 作为 contentView，override `hitTest` 让整个 bounds 响应点击
- 窗口 `backgroundColor` 设为 `NSColor.white.withAlphaComponent(0.005)`（解决透明区域无法点击）
- `MouseTransparentTextField`/`MouseTransparentImageView` 的 `hitTest` 返回 `nil`，鼠标事件穿透
- **提醒期间禁止拖拽**：`isReminding` 为 true 时 mouseDown 直接 return

### 提醒遮罩
- `OverlayWindow` override `canBecomeKey`/`canBecomeMain` 返回 `true`
- `.floating` level（不用 `.screenSaver`，否则按钮无法点击）
- 白底圆角卡片定位在猫窗口正下方，猫在卡片上层
- ESC 键兜底关闭（keyCode 53）

### 行为循环
- 5 秒 tick，idle → lyingDown →（yawn）→ sleeping（+zzZ）→（stretch）→ idle 循环，括号内是皮肤提供时才播的过渡
- 从 idle 状态随机触发：走路(权重 6)、冲刺(2)、换屏(1) + 皮肤 extras（内置：playing 3 / chasing_tail 2 / belly_up 2 / grooming 3）；每 tick 总体 1/6 概率动起来，再按权重分配
- 节奏（用户定的口味：像真猫一样爱睡，醒着时每个活动 1~2 分钟、多换花样）：`restTicks` 每段只在进入状态时掷一次（`restLimit` 在 `setCatState` 清空）——idle 安静 6~10 tick → 趴下；趴 18~60 tick → 70% 入睡 / 30% 起来；深睡 48~120 tick（4~10 分钟）→ 醒。`recentActivities` 记最近两个活动，下次挑选时排除，避免连着重复。模拟占比约 清醒 36% / 趴着 25% / 睡觉 39%，一次清醒约 4.6 分钟、3 个活动，每小时约 15 个活动。旧写法每 tick 重掷阈值、活动只有 10~20s，占比是 10% / 16% / 74%
- 走路每次随机速度（2.5~8 pts/step）+ ease-in-out 加减速曲线
- 额外动作进入 `CatState.custom`，`currentCustomAction` 记文件夹名，`customActionEndsAt`（duration ±20%）到点自动回 idle
- 超级免打扰模式不影响行为循环（以前会强制 sleeping，已去掉）
- 拖拽、提醒和攻击状态下行为循环暂停；custom 动作中只检查是否到时

### 音效
- `Sounds/` 顶层的音频文件（aiff/wav/mp3/m4a/caf）是随机猫叫池，`playRandomSound()` 每次随机挑一个（点击、拖拽、提醒、打卡等）；一个都没有时回退系统 Purr
- `Sounds/<动作文件夹名>/` 是该额外动作的专属音效：`startCustomAction` 里 `playActionSound(extra.name)` 随机播一个，没有这个文件夹就不出声（不会回退成猫叫）。`Sounds/yawn/` 给打哈欠，`Sounds/stretch/`、`Sounds/playing/` 等同理，不用改代码
- 都受「猫叫声音」开关和超级免打扰约束，音量 0.3；`Sounds/` 是 folder reference，加文件后同样要 clean build
- Windows 版 SoundManager 只读顶层文件，子文件夹音效未移植

### 点击攻击
- 每轮设定随机阈值 5-15 次点击
- 达到阈值后触发 attacking 状态，挥爪攻击动画 2.5s
- 攻击结束后重置计数器并生成新的随机阈值

### 多语言
- `AppLanguage` 枚举（chinese/english），存 UserDefaults
- `buildMenu()` 内所有文本根据 `L` 属性切换
- 编辑/添加/删除提醒对话框同步切换
- 强提醒按钮文字同步切换

### 提醒定时器
- ReminderManager 为每个 enabled 的 ReminderItem 创建独立 Timer
- 强度不在 ReminderItem 上设，由 GlobalMode.strength 统一决定
- schema 变更时需 `defaults delete com.deskpet.cat` 清除旧数据

### 番茄钟实现
- FocusManager 单例：start/stop/cancel/restoreOnLaunch，计划模式用一次性 Timer 到点触发 focusSessionTimeUp
- 强提醒复用 showHardReminder：hardReminderButtonTitle 覆盖按钮文字、hardReminderShowsSnooze 隐藏贪睡，dismissHardReminder 时重置
- 遮罩卡片文字超过 12 字符时字号从 24 降到 18 防溢出
- 菜单打开时通过 NSMenuDelegate.menuWillOpen 刷新「已 X 分钟」，statusItem.button.imagePosition = .imageLeft 让图标旁能显示计时文字
- 统计窗口为 NSAlert + NSScrollView/NSTextView（460x300 等宽字体）

### 闹钟管理器
- AlarmManager 每 15 秒 tick 检查当前时间是否匹配闹钟
- 每个闹钟每天只触发一次（firedToday 集合跟踪）
- 午夜自动清空 firedToday
- 贪睡通过独立 Timer 实现，5 分钟后重新触发
- 非重复闹钟触发后自动 disable

## 构建与运行

```bash
# 确保 Xcode 命令行工具指向 Xcode.app
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer

# 构建（若 xcode-select 不可用，直接用完整路径）
/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild \
  -project DeskPet.xcodeproj -scheme DeskPet -configuration Release build

# 运行
open ~/Library/Developer/Xcode/DerivedData/DeskPet-*/Build/Products/Release/DeskPet.app
```

或在 Xcode 中打开 `DeskPet.xcodeproj`，Cmd+R 运行。

### 打包分发

```bash
# Release 构建
xcodebuild -project DeskPet.xcodeproj -scheme DeskPet -configuration Release clean build

# 创建 DMG
hdiutil create -volname DeskPet -srcfolder Build/Products/Release/DeskPet.app \
  -ov -format UDZO DeskPet.dmg
```

## 已踩过的坑

1. **borderless NSWindow 不接收鼠标** — 必须 override `canBecomeKey`/`canBecomeMain` 返回 `true`
2. **透明窗口点击穿透** — `backgroundColor = .clear` 会让整个窗口对 macOS hitTest 不可见，用 0.5% alpha 白色背景解决
3. **NSTextField 拦截鼠标** — 即使 label 模式也会吃掉 hitTest，需要子类化返回 `nil`
4. **`acceptsFirstMouse` 必须 override** — 否则第一次点击只激活窗口不传递事件
5. **强提醒 `.screenSaver` level 锁死** — 按钮无法获取焦点，改用 `.floating` + OverlayWindow
6. **气泡放在猫窗口内会重叠** — 改为独立窗口悬浮在猫正上方
7. **强提醒重复猫** — overlay 内画大猫 + 猫窗口放大 = 两只猫叠加，去掉 overlay 内的猫只保留窗口缩放
8. **强提醒按钮不可见** — 半透明遮罩上的按钮看不清，改为白底卡片内放按钮
9. **Xcode 增量 build 不同步新资源** — Sprites 文件夹内新增文件需 clean build 才会拷贝到 app bundle
10. **onDragEnd 硬编码 150x100** — 拖拽后 imageView 缩小，改用 `layoutCatContent()` 动态计算
11. **动作组初始化未设 currentSpriteGroup** — 首次 idle 不走 setCatState，需在 checkForPNGSprites 中手动设置
12. **脚印和猫不在同一图层** — 脚印窗口曾写死 `.floating`，关掉「始终置顶」后猫是 `.normal`，脚印会浮在盖住猫的窗口上面；现在脚印 level 跟猫窗口一致并 `order(.below)` 排在猫下面，切换置顶时同步更新

## TBD

### 高优先
- [ ] 提醒升级机制：连续忽略软提醒 N 次后自动升级为强提醒

### 视觉与动画
- [ ] AI 辅助补帧 — 用少量关键帧生成中间帧
- [ ] 尾巴独立摆动
- [ ] 眨眼独立于其他动画
- [ ] 节日主题皮肤

### 行为系统
- [ ] 随机行为状态机 — 权重化状态切换而非固定时间
- [ ] 鼠标跟随 — 猫的眼睛/头跟着鼠标转
- [ ] 看窗外场景 — 猫走到屏幕边缘趴着往外看
- [ ] 踩键盘 — 用户长时间不操作时猫走到当前窗口上

### 提醒系统增强
- [ ] 每个提醒独立设置强度覆盖（可选，默认跟随全局模式）
- [ ] 提醒历史记录 — 今天喝了几次水、休息了几次
- [ ] 智能提醒间隔 — 根据用户活跃度调整

### 系统集成
- [ ] 多显示器支持 — 猫可以在不同屏幕间走动
- [ ] 低电量模式 — 降低动画帧率
- [ ] 系统通知集成（可选通道）
- [ ] Shortcuts/快捷指令 支持

### 个性化
- [ ] 多只猫 / 不同猫咪角色
- [ ] 猫咪皮肤商店 / 导入
- [ ] 自定义猫叫声音
- [ ] 猫咪名字
