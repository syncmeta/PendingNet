# PendingNet 的 Envoy 中继

本目录独立于旧版 VPS 一键脚本。现有 Reality、Hysteria2、管理服务可以保持运行。中继需要可解析的域名、系统信任的证书，以及同一端口的 TCP 和 UDP 入站。默认端口 19444。当前配置使用 IPv4 出站。

HTTP/2 与 HTTP/3 均要求完整的 Authorization 请求头。Envoy 通过 RBAC 做精确匹配，未授权的请求应返回 403。配置包含凭据，不要提交配置、描述文件或日志。每位用户应使用独立凭据。Envoy 将 CONNECT-UDP 标注为 Alpha，升级后请重新验证。

## 本机验证

在独立的临时目录内执行以下命令。使用 Envoy 1.40.2 以及 Python 虚拟环境。将 RELAY 指向本目录的绝对路径。

```sh
umask 077
python3 -m venv venv
venv/bin/pip install aioquic==1.9.3 h2==4.4.1
openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -days 1 -keyout key.pem -out cert.pem
openssl rand -hex 32 > auth
python3 "$RELAY/config.py" --cert cert.pem --key key.pem --auth-file auth > envoy.json
envoy --mode validate -c envoy.json
envoy --disable-hot-restart --concurrency 1 -c envoy.json &
pid=$!
trap 'kill "$pid"' EXIT
sleep 1
venv/bin/python "$RELAY/smoke.py"
```

测试包含两个 HTTP 版本各自的 CONNECT、CONNECT-UDP 回显和错误认证。UDP 在 HTTP/2 使用 Capsule，在 HTTP/3 使用 Datagram。测试只在回环地址上监听。

## Debian 部署

使用带 systemd、cgroup v2 和 BPF 地址过滤的主机。先核对 Envoy 官方发布的二进制摘要，将可执行文件安装到 `/opt/pendingnet-envoy/envoy`。使用独立的 root 私有目录 `/etc/pendingnet-relay`，将证书链和私钥分别链接到其中的 cert.pem 和 key.pem。在该目录创建权限为 0600 的 users.json，键为用户 ID，值为每位用户唯一的完整 Authorization 值。迁移时将旧共享凭据的键设为 relay-shared。

从本目录以 root 运行以下命令。先检查目标端口和单元名称未被占用。

```sh
umask 077
python3 config.py --address 0.0.0.0 --port 19444 \
  --cert /run/credentials/pendingnet-relay.service/cert.pem \
  --key /run/credentials/pendingnet-relay.service/key.pem \
  --users-file /etc/pendingnet-relay/users.json \
  --traffic-log /var/log/pendingnet-relay/bytes > /etc/pendingnet-relay/relay.json
install -m 644 pendingnet-relay.service /etc/systemd/system/
install -m 755 traffic.py /usr/local/bin/pendingnet-traffic
install -m 644 pendingnet-traffic.service pendingnet-traffic.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now pendingnet-traffic.timer
systemctl enable --now pendingnet-relay
systemctl is-active pendingnet-relay
```

服务通过 systemd LoadCredential 读取文件，证书续期后需重启服务。单元禁止访问大部分私有地址，允许本地 systemd-resolved 的 127.0.0.53。若使用其他内网 DNS，应按实际解析器调整地址策略。另需在主机层限制访问本机公网管理端口并检查云防火墙。停用中继可运行 `systemctl disable --now pendingnet-relay`，不影响旧协议。

## 苹果端验收

1. 在已签名的真机版本上导入可信的单中继描述文件，或填写两个 HTTPS 中继地址和认证头。先关闭系统中重复安装的描述文件和旧版代理。
2. 验证黑名单命中、未命中、精确域名、排除域名。切换全局后确认旧列表已清空。切回白名单，检查系统能否容纳整份域名表。
3. 切换两个节点并核对实际出口。退出应用、锁屏唤醒、切换 Wi-Fi 和蜂窝网络后再次核对。系统显示启用仅代表配置状态。
4. 在受控测试网络单独验证 HTTP/2、HTTP/3 和 UDP 不通时的回退。比较同一线路下旧客户端与原生面板的延迟、吞吐和耗电。

## 服务器流量

执行 `sudo pendingnet-traffic` 查看 JSON。字段 `users` 为分用户累计，`total` 为所有用户合计，`relay` 是已经包含在上述数字中的中继部分。上传与下载均按字节计量。程序只读旧版 `user-traffic.json`，将相同用户 ID 的 Reality、Hysteria2 与中继计数相加。旧版 `pendingnet traffic` 仍保持原有统计范围。

Envoy 仅记录成功隧道的用户 ID、上传和下载字节数。连接结束并刷盘后入账，UDP 包含 HTTP Capsule 封装，计数与网卡流量有差异。每 15 分钟检查一次计数文件，达到 1 MiB 后轮转并汇总到 `/var/lib/pendingnet-traffic/relay.json`。不要用其他轮转工具处理这个计数文件。

多个设备共用同一凭据时只能合并计量。分用户使用时在 users.json 中为每个已有用户的 usr_ ID 指定不同的认证值，并将相应值单独写入该用户的中继节点。修改或撤销凭据后需重新生成 relay.json 并重启 pendingnet-relay。旧服务端的用户撤销操作不会自动撤销独立的中继凭据。
