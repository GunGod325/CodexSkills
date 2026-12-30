---
name: arknights-daily
description: 在 Windows 上用本机 MAA 做明日方舟日常。按需同步仓库，在选关图上显示库存和剩余理智，等用户选关后在后台刷图，只在出错和整轮结束时提醒。用户说“帮我做明日方舟日常”“帮我做明日方舟日日常”“用 MAA 清理智”“方舟收菜”“更新明日方舟库存”，或在明确的明日方舟上下文中回复选关编号、说“做日常”或“继续”时使用。只问攻略、询问功能或要求修改技能时不启动游戏。
---

# 明日方舟日常

使用本技能目录内的 `scripts/daily.ps1` 和本机 MaaCore，通过 ADB 控制模拟器。始终使用后台命令，不操作桌面窗口、鼠标或键盘，不使用 `-Pick`。不要改写 MAA 配置、切换账号、吃药或碎石。没有 Windows、MAA 或可用的模拟器配置时，说明缺少的条件。MAA 下载地址为 https://maa.plus/ 。

每次执行日常都从本机 MAA 的 config/gui.new.json 重新读取 Current 方案，在内存中复制任务、勾选状态、参数和执行顺序，包括切换主题。按用户本次选关替换关卡，不缓存之前的任务顺序，不回写配置。遇到不支持的任务或与后台安全限制冲突的设置，明确报告并停止，不私自删改。仓库预检只执行唤醒和识别。

## 开始与选关

1. 以本文件所在目录为基准，解析脚本绝对路径。通过 64 位 Windows PowerShell 5.1 在当前用户环境中执行，保留输出和退出码。实际运行需要能看见 MAA 进程、连接本地 ADB、访问用户缓存。按宿主要求申请相应权限。不要假设对话工作目录是项目目录。
2. 收到做日常的请求时，先执行以下命令。将示意路径替换为实际路径，后续命令只换末尾参数。

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<技能目录>\scripts\daily.ps1" -Chat -ListStages
```

脚本自动搜索 MAA，读取本机启用的任务。库存最近一次完整同步距今不足 24 小时则复用，否则先唤醒游戏并识别仓库。明确要求强制更新库存时改用 `-Chat -UpdateDepot`。两者都需要跟踪到结束。识别失败立即告知，不展示旧图。若用户只要求更新仓库，到同步结果为止。

3. 仅在退出码为 0 且本次输出“已生成选关图”后，查看并在聊天中嵌入本次输出的“MAA 工作目录”下的 `stages.png`，保留图中的编号映射。同步仓库时脚本顺带截取游戏首页的理智区域。发图时附上图中的剩余理智、上限和读取时间。复用库存时标注“上次读取”。没有读数或看不清时写“未获取”，不推算、不为理智另开游戏或重扫仓库。
4. 等用户选关，不沿用上次关卡。按本轮图片把编号、名称或代码解析为唯一开放关卡。无对应图、编号不明或选择有歧义时先澄清。取消则结束。选好后直接执行 `-Chat -Stage 关卡代码`，仅传入本轮列表中的代码，不能把原话拼进命令。关卡关闭时重新展示开放列表。用户要求继续时从上次明确失败的步骤恢复，先确认没有同一任务在跑，不重放已完成的日常。

## 跟踪和反馈

- 选关之后只在新错误和整轮结束时通知。使用 `-Chat` 让脚本监听 MaaCore、记录详细进度、过滤重试并汇总结果。不要播报启动、普通进度和单项完成。用户主动询问时再简短回答。
- 在同一次工具调用内持续等待进程退出，让工具内部收取标准输出，不要让模型定时醒来读日志或截图。支持 functions.exec 时可用以下示例。先将技能路径替换为实际绝对路径，执行不同步骤时替换末尾参数和权限说明。路径和关卡代码都不能直接使用未经核对的用户输入。

```js
// @exec: {"yield_time_ms": 3600000}
const cmd = String.raw`powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "<技能目录>\scripts\daily.ps1" -Chat -ListStages`
let r = await tools.exec_command({cmd, sandbox_permissions:"require_escalated", justification:"是否允许本机 MAA 后台检查库存并生成选关图？", yield_time_ms:10000})
let out = ""
while (r.session_id != null) {
  out += r.output || ""
  if (out.includes("[MAA-ERROR]")) { text(out); out = ""; await yield_control() }
  r = await tools.write_stdin({session_id:r.session_id, chars:"", yield_time_ms:5000})
}
text({exit_code:r.exit_code, output:out+(r.output||"")})
```

- 收到本次 `[MAA-ERROR]` 立即在聊天中报告具体任务、关卡和已知错误，提醒核查。仍在运行时用 functions.wait 长等待同一 cell，不重复启动。后续有新错误再报。不要擅自重跑、改设置或关闭游戏。若停在登录页，请用户自行登录，不索取凭据。
- 只有退出码为 0、有 `[MAA-DONE]` 且没有失败，才报告日常全部完成。一次性转述脚本确认的关卡、次数、掉落和战后理智，缺失字段不推测。预检和选关只认“已生成选关图”。已报过错误时简要说明结束状态，`[MAA-END]` 不代表成功。非零退出、意外中断或缺少正常结束标记也要明确报告。
- 仅在输出缺失或用户要求时核对工作目录（通常为 `%LOCALAPPDATA%\MaaDaily`）中的 `daily.log` 或 `debug\asst.log` 本次新增部分。不要展示原始账号、设备标识或验证码。

## 只检查

用 `-ListStages -CheckOnly` 检查库存时效，或 `-ValidateCore -Stage 关卡代码` 验证队列。两者不启动游戏。离线测试使用同目录下的 `scripts/test-offline.ps1`。
