# TokenUsageDisplay

macOS 状态栏小工具：把 Kimi / DeepSeek / 火山方舟 / 智谱 / 阿里云 的额度与余额钉在状态栏上，快用完时一眼可见。

![状态栏与面板截图](docs/images/screenshot.png)

## 个人使用场景

这是作者的自用工具：日常同时使用 Kimi Coding Plan（kimi CLI 编码）、DeepSeek（配在 Claude Code 里）、火山方舟（arkcli 管理）三个服务，经常额度用完了才后知后觉，于是写了它。零配置自动检测就是围绕这三个 CLI 的本地登录态做的——同样配置的用户开箱即用；其他环境未经充分测试，遇到问题欢迎提 Issue / PR。

## 功能

- **状态栏一眼可见**：圆点 + 已用百分比；用量超 80% 变橙、超 95% 变红，健康时保持低调的黑白
- **Kimi Coding Plan**：自动复用 kimi CLI 的本地登录态（OAuth），零配置开箱即用；周配额 / 滚动窗口 / 月配额 / 加油包多窗口分组展示，按重置时间排序；状态栏百分比优先显示"最先咬人"的短窗口
- **时间进度标线**：带重置时间的配额进度条上叠加一条竖线，线落在窗口已流逝的时间比例处——用量填充超过线 = 用量超前于时间（该省着用），远低于线 = 余量宽松（可以多用）
- **DeepSeek**：账户余额监控；可手动填 API Key，也能自动从 Claude Code 的配置里识别
- **火山方舟 ARK**：账户余额；支持手动 AK/SK，也能自动复用 arkcli SSO 登录的 STS 临时凭证（临期自动续签）
- **智谱 GLM Coding Plan**：自动复用 ZCode 的本地登录态，查询周额度 / 滚动窗口配额用量，无需手动填 Key
- **智谱迷你鹅（第二账号）**：迷你鹅专属 GLM 新账号的用量卡片——经本机 SSH 别名让迷你鹅自查官方配额接口，只回传用量 JSON，key 不出迷你鹅；不提供官网控制台链接（避免误开成迈步鹅网页登录的账号）
- **阿里云**：账户余额监控；手动填 RAM 子账号 AccessKey（建议 AliyunBSSReadOnlyAccess 只读权限），调用费用中心 QueryAccountBalance
- **Cursor**：订阅额度监控；自动复用 Cursor 编辑器的本地登录态（零配置），Auto / API 双池用量 + 计费周期重置时间，团队版显示美元用量
- **迷你鹅状态**：通过本机 SSH 别名只读采集 CPU、内存/Swap、内盘数据卷 `/System/Volumes/Data`（不用只读系统卷 `/` 的百分比）、外置盘 `/Volumes/mini1T`、网络与中央健康检查；外盘没挂上时该行显示「未挂载」，不把内盘数字当成外盘；内存按 Activity Monitor 口径（App + Wired + Compressed），`top` 的含缓存值仅在详情参考；CPU/内存/网络按成功采样显示活动监视器风格趋势曲线，不在迷你鹅安装服务
- **富兰克林状态**：通过本机 SSH 别名 `franklin` 只读采集 Ubuntu 的 CPU、内存/Swap、根盘 `/`、外网连通性与网络速率；卡片复用迷你鹅的展示格式，但不显示外盘和迷你鹅中央健康字段；根盘同样按 85% 告警、90% 危急
- **M1G 状态**：通过本机 SSH 别名 `m1goose`（LAN 优先、离办公室回退 Tailscale）只读采集与迷你鹅同类的 macOS 指标：CPU、内存/Swap、内盘数据卷、`/Volumes/mini1T` 挂载状态、网络与外网连通性；M1 没有迷你鹅中央健康心跳时健康字段显示 `--`
- **Cmd+Shift+T** 全局热键呼出浮动面板（Carbon 热键，无需辅助功能权限）
- 自动刷新（1 分钟 ~ 1 小时可调）、开机自启动、全中文界面
- 迷你鹅 / 富兰克林 / M1G 主机卡片采用两列紧凑瓦片：CPU 与内存、内盘与外盘并排，趋势线压缩显示；健康、开机时长与上次采集时间合并到一行

## 下载

不想自己编译：去 [Releases](https://github.com/strikegoose/TokenUsageDisplay/releases) 下载打包好的 `TokenUsageDisplay.app`（ad-hoc 签名）。解压后拖入"应用程序"，首次打开如被 Gatekeeper 拦截：右键 → 打开，或在 系统设置 → 隐私与安全性 中点"仍要打开"。

## 系统要求

- macOS 14.0+
- Swift 5.9+ 工具链（安装 Xcode Command Line Tools 即可，不需要完整 Xcode）

## 构建与运行

```bash
./build.sh
open TokenUsageDisplay.app
```

运行测试：`./test.sh`

构建产物是项目根目录下的 `TokenUsageDisplay.app`（ad-hoc 签名，首次打开如遇 Gatekeeper 提示，在 系统设置 → 隐私与安全性 中允许即可）。纯 SwiftPM，零第三方依赖，没有 Xcode 工程文件。

## 使用

首次启动会自动检测本机已有的登录态（kimi CLI / Claude Code / arkcli），检测到的服务开箱即用。点击状态栏图标 → 设置 → 服务，可手动添加/编辑服务、测试连接。

## 数据安全

- 所有配置与凭证只保存在本机 `~/.config/tokenusage/`，不上传、不进 git
- Kimi 复用 `~/.kimi-code/` 的 OAuth token；火山方舟复用 `~/.arkcli/` 的 STS 临时凭证；智谱复用 `~/.zcode/v2/config.json` 的 API Key；Cursor 复用编辑器本地数据库的登录会话——均为本地只读复用
- 旧版「Claude Code 接入模型」配置（如 `cc-profiles.json`、`cc-settings-backup.json`）不会被新版自动读取或删除；确认不再回滚后可手动清理
- DeepSeek / 阿里云需手动填 Key（阿里云填 RAM 子账号 AccessKey），以明文文件保存在 `~/.config/tokenusage/keys/`（权限 0600，仅当前用户可读）
- 网络请求只发往各服务官方 API，无任何第三方上报
- README 截图中的余额与用量为演示数据，已打码，不代表真实账户

## License

[MIT](LICENSE)
