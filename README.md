<p align="center">
  <img src="docs/app-icon.png" width="128" alt="PendingNet 应用图标" />
</p>
<h1 align="center">PendingNet</h1>

macOS 14 和 iOS 17 起可使用的 Apple Network Relay 控制面板。当前源码使用 SwiftUI 和 NERelayManager。旧版客户端源码保留在仓库中，两个应用目标均已解除对 sing-box、Libbox、特权助手和 Packet Tunnel 的依赖。

## 使用中继

- **服务端**　按 [Envoy 中继说明](deploy/relay/README.md) 部署。下方旧协议安装命令不创建中继。
- **添加节点**　点击“导入”，粘贴 HTTPS Relay 订阅链接，一行一条。每条链接返回一个节点的地址和认证信息，使用未签名的单中继 `.mobileconfig` 格式。分流模式和公共规则由客户端管理。原有 Reality 和 Hysteria2 节点需要由服务器提供对应的 Relay 订阅。
- **开关与节点**　启用后切换节点或模式会更新系统配置。退出面板后由系统继续管理。升级前请断开旧版隧道、系统代理和后台服务。停用后可删除节点。
- **分流**　黑名单只中继匹配域名，白名单直连匹配域名，全局清空域名条件。首次使用公共规则时需要联网，后续读取本地缓存。默认白名单使用 [Clash-FX 的国内常用应用域名表](https://github.com/Clash-FX/cn-apps-direct-domains)，覆盖常用国内应用及服务域名。黑名单使用 [Loyalsoldier 的 gfw 列表](https://github.com/Loyalsoldier/v2ray-rules-dat)。点击“更新规则”刷新当前模式的公共规则。订阅中的描述文件可保留其自带规则，仅在本机保存。
- **同步**　节点地址及认证信息使用 iCloud 钥匙串，当前选择和分流模式由每台设备分别记忆。使用自带规则的节点需要在目标设备重新导入原始订阅。

支持携带 IP 地址和服务器公钥的 `pendingnet://relay` 离线节点链接。测延迟显示 TCP 握手时间，只有 HTTP/3 的普通节点显示 QUIC 握手时间。macOS 27 和 iOS 27 可添加 PendingNet 控制中心开关。

## 服务端统计

在已部署统计工具的服务器执行 `sudo pendingnet-traffic` 查看各用户和总上传、下载字节。共用认证的中继流量归入 `relay-shared`。详见[计量口径与独立凭据](deploy/relay/README.md#服务器流量)。客户端不展示流量或管理页面。

## 构建

在 macOS 上进入 app 目录，运行 `xcodegen generate`，用 Xcode 打开 PendingNet.xcodeproj 并选择 PendingNet 或 PendingNetIOS。签名描述文件必须包含 Network Extensions 的 relay 权限以及项目声明的钥匙串和 iCloud 权限。无需构建 Libbox。macOS 保留 Sparkle 更新支持。

## 旧版服务端和客户端

以下说明适用于旧协议及已发布的旧版客户端。它们可与独立的 Envoy 服务并存。

**VPS 部署脚本**

```sh
curl -fsSL https://raw.githubusercontent.com/syncmeta/PendingNet/main/deploy/vps-install.sh | sudo bash
```

- **macOS** ： [Releases](https://github.com/syncmeta/PendingNet/releases)
- **iPhone / iPad** ： [TestFlight](https://testflight.apple.com/join/g9jrafTR)

### 服务端更改端口

运行 `sudo pendingnet`，选择 **15. 更改端口**，分别输入 Reality TCP 和 Hysteria2 UDP 的新端口；留空保持原值，确认后应用。端口范围为 1–65535，两个协议可以使用相同数字。操作保留现有密钥、证书和用户，检查端口占用，备份原配置，并在重启失败时尝试恢复原配置和服务。原本停止的代理服务会保持停止。

也可通过命令查看或修改：

```sh
sudo pendingnet ports
sudo pendingnet ports --reality 8443 --hysteria2 9443
```

更改前请先在 VPS 防火墙和云安全组放行对应的 TCP / UDP 端口。应用会短暂中断代理连接；客户端需刷新节点配置，使用标准链接的客户端需重新导入节点链接。此选项只更改代理端口，管理接口地址保持原值。

### 分享与删除节点

连接页的节点「详情」可复制或分享标准 VLESS Reality / Hysteria2 链接；已在本机导入同一台 VPS 管理权限时，还可签发十分钟有效、一次性的 `pendingnet://` 普通配对链接。标准链接使用现有节点密钥，配对链接为接收方建立独立用户。链接含访问凭据，请只交给可信的人。

iOS 列表左滑可删除 VPS，确认后先断开当前连接，再删除同步记录和访问凭据；删除标记防止旧设备恢复节点。重新导入可恢复。删除客户端节点不会卸载 VPS，也不会撤销服务器端用户。管理页也支持删除本机管理记录和管理员凭据，iOS 左滑显示删除；连接节点继续保留。繁体中文系统现在可匹配 `zh-Hant` 界面资源。

## 仓库结构

```
cmd/pendingnet-server/   VPS 端：安装、部署、接管、配对、状态
cmd/sbtally/             本机统计的命令行
internal/pnserver/       服务端核心：状态、HTTP API、Release 下载校验、systemd
internal/pairing/        .pdn 的生成与严格校验
internal/source/         Clash API 的 WebSocket 连接流订阅
internal/core/           流量累加、SQLite 存储、查询
internal/daemon/         统计守护进程 + 本地 HTTP/SSE 接口
internal/sbconfig/       sing-box 配置的导入与生成
app/SBTallyCore/         Swift 共享层（模型、配置生成、Keychain、控制协议）+ 全部 Swift 测试
app/Relay/               当前 macOS 和 iOS 共用的中继面板
app/SBTally/             旧版 macOS app 与当前签名文件
app/PendingNetHelper/    macOS 特权助手（root，按代码签名校验 XPC 调用方）
app/PendingNetIOS/       旧版 iOS app 与当前签名文件
app/PacketTunnel/        iOS Packet Tunnel Extension（内嵌 libbox）
scripts/                 构建、签名、公证、发布、App Store Connect 查询
deploy/                  vps-install.sh（VPS 一键部署）+ 本机 launchd 部署脚本（早期的自用统计服务）
```

**技术栈**：Go 1.26（`modernc.org/sqlite` 纯 Go 实现，不用 cgo；`github.com/coder/websocket`）·
Swift 6 / SwiftUI · NetworkExtension · sing-box libbox · XcodeGen · Sparkle 2 · systemd · Xray-core · Hysteria2

## 许可

[MIT](LICENSE)

第三方运行时 / 库：sing-box · Xray-core · Hysteria2 · Sparkle 2 · `modernc.org/sqlite` 等，各遵其原协议。

### 链接归属（0.3.46 起）

签发前必须选择归属用户。应用管理页和 VPS `sudo pendingnet` 菜单均可选择已有用户，或明确新建用户。重复签发 PendingNet 配对链接会复用所选用户，设备继承同一归属；VLESS 使用该用户的独立凭据并计入其流量。

非交互式命令先用 `pendingnet users list` 或 `pendingnet users add --name <名称>` 获取用户 ID，再使用 `pendingnet links --user <用户ID> --kind pair` 或 `--kind node`。管理员需显式创建 `users add --name <名称> --admin`，再使用 `--kind manage --user <管理员ID>`。缺少用户、用户已撤销或角色不符时拒绝签发。旧客户端需要升级后才能通过管理页签发链接；已有节点和配对设备继续有效。
