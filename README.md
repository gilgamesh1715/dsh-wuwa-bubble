# dsh-wuwa-bubble

一个独立的 DSH Desktop 插件：在 WuwaTappo 桌宠旁边显示 Codex 桌宠风格的对话气泡，并接管 DSH 的审批与余额显示。

它**不修改 WuwaTappo 的页面或文件**：只通过 CDP 读取 `.cat-mainbox` 的位置，气泡本身是一个独立的置顶透明 WPF 小窗。

## 功能

### 气泡与桌宠

- 只在 DSH 有工作运行时显示，展示当前请求和正在生成的回复片段。
- 运行中右上角为三个点，完成后变为绿色勾；完成气泡停留 **30 秒**后自动收起。
- 点击完成气泡右上角的勾，立即清掉这次完成内容并回到无任务的初始余额模式。
- 初始余额 / 手动点开的完成内容气泡，**10 秒无操作**自动缩回小鲸鱼图标。
- 桌宠左侧时气泡左对齐向右展开，桌宠在右侧时右对齐向左展开，底边始终贴在桌宠上方。
- 拖桌宠时气泡和小图标一起跟随；位置读取通过页面 `requestAnimationFrame` 事件驱动，不靠低速轮询。

### 交互

- 桌宠底部数值条的左右侧常驻一个小的 DeepSeek 鲸鱼图标：点击开关气泡，空闲时点开显示上次完成的工作（没有完成记录时显示余额）。
- 双击气泡：在任务内容与 **DeepSeek 账户 / API 的真实剩余金额**之间切换（不再显示上下文剩余 token）。
- 双击右上角三个点：打开 DSH，已打开则把窗口调到最前。
- 待审批时直接显示「拒绝 / 允许这一次」，审批状态会一直保留，不会自动收起，也不会自动交还 DSH。
- 进入待审批或任务完成（完成 / 出错）状态时播放一次 Windows 通知音（`Windows Notify System Generic.wav`）。

### 游戏模式

- 当前台是铺满显示器的游戏或全屏视频（并排除 DSH、WuwaTappo、桌面）时，气泡和小图标自动变为 20% 半透明（与 WuwaTappo 游戏模式的透明度一致）。
- 半透明时同时启用鼠标穿透（`WS_EX_TRANSPARENT`）并禁用命中测试，点击不会误触。
- 退出全屏或切回 DSH 后恢复不透明并可交互。

### WuwaTappo 关闭时

- 小鲸鱼图标和气泡仍保留在最后位置；此时可以直接拖动小图标自由移动，位置保存到 `anchor.json`，DSH 重启后仍会恢复。
- WuwaTappo 重新打开后，自动回到桌宠旁边继续联动。
- 审批、余额、完成保留等逻辑在桌宠离线时继续工作。

## 安装

前置：

- Windows + DSH Desktop（开发验证版本 `0.3.0-rc.5`）。
- Windows PowerShell 5.1（DSH Desktop 默认环境即可）。
- WuwaTappo 开启 CDP 调试端口，默认 `9222`（不开 WuwaTappo 也能先用，只是走离线锚点模式）。

### 另一台 Windows 电脑直接安装

不需要 `npm install`，也没有第三方依赖，整个目录复制过去即可。

1. 在本仓库页面点 **Code → Download ZIP**（或从 Releases 下载 zip），解压。
2. 打开 DSH Desktop → **Plugins** → **Add plugin**，选择解压出来的 `dsh-wuwa-bubble` 文件夹。
3. 在 Plugins 里启用 `dsh-wuwa-bubble`；如果弹出审批，点允许。
4. 之后正常发消息即可。WuwaTappo 开着会自动贴到桌宠旁边；关着则以屏幕左下角为锚点，可拖动小鲸鱼图标自行摆位置。

注意：请选择**包含 `package.json` 和 `cordis.patch.yml` 的那一层目录**即可。

本地开发时也可以在 DSH 的 profile `package.json` 用 `link:` 指向本目录；安装或启用动作可能需要审批。

## 配置

配置位于 `cordis.patch.yml` 的 `config`：

| 选项 | 默认值 | 说明 |
| --- | --- | --- |
| `enabled` | `true` | 是否启用插件 |
| `cdpPort` | `9222` | WuwaTappo 的 CDP 端口 |
| `approvalFallbackMs` | `0` | 气泡审批超时后交还 DSH 原生审批的毫秒数；`0` 表示不自动交还 |
| `doneHoldMs` | `30000` | 完成气泡停留时间（毫秒） |
| `balanceTtlMs` | `60000` | 余额缓存时间（毫秒） |

## 余额来源

按顺序尝试：

1. DSH `credentials` 中的 `DEEPSEEK_API_KEY` → `https://api.deepseek.com/user/balance`
2. DSH 登录账号的 `deepseekAccount.getBalance()`

两者都不可用时气泡显示「暂时读不到余额」，不会读取或记录 API key 明文。点开余额视图会触发一次刷新。

## 运行时文件

Windows 下的 `%LOCALAPPDATA%\dsh-wuwa-bubble\`：

| 文件 | 说明 |
| --- | --- |
| `state.json` | Host 写给 helper 的当前显示状态 |
| `action.jsonl` | helper 写给 Host 的审批 / 余额刷新 / 完成操作 |
| `ready.txt` | helper 就绪标记 |
| `anchor.json` | 桌宠离线时的定位锚点 |
| `host.log` / `helper.log` | 排查日志 |

## 文件结构

```text
index.js                 Host 插件：DSH 事件、审批、余额、状态写入
lib/cdp.js               WuwaTappo CDP 只读位置读取
lib/balance.js           DeepSeek 账户 / API 余额读取
helper/bubble.ps1        独立 WPF 气泡窗口、小图标、拖动、音效、游戏模式
helper/deepseek.png      DSH DeepSeek 鲸鱼图标
cordis.patch.yml         插件 bundle 声明与默认配置
```

## 已知限制

- 目前按单个活动会话维护气泡；同时运行多个 DSH 会话时，气泡会显示最近更新的一路。
- 仅支持 Windows（WPF + PowerShell 5.1 + Win32）。
- 需要 WuwaTappo 的 CDP 端口可访问才能联动；离线时使用拖动保存的锚点。

## License

MIT
