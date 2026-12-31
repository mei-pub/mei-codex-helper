#!/bin/bash
# MeiCodexHelper 引擎 — 所有功能的单一入口
# 用法: engine.sh <install|start|stop|restart|restart-service|status|status-json|log|launch-chatgpt|open-config|open-logs|doctor|uninstall>
set -u

APP_NAME="MeiCodexHelper"
AS="$HOME/Library/Application Support/MeiCodexHelper"
OLD_AS="$HOME/Library/Application Support/ChatGPTChinaHelper"
RES="$(cd "$(dirname "$0")" && pwd)"   # app bundle Resources
CFG="$AS/config.json"
LOGS="$AS/logs"
CERTS="$AS/certs"
LABEL_RELAY="com.income.chatgpt-relay"
LABEL_TLS="com.income.codex-tlsproxy"
LABEL_WATCH="com.income.chatgpt-netwatch"
LABEL_RC="com.income.codex-remote-control"   # 远程控制 daemon (本机作为受控端; launchd KeepAlive 托管)
PY=/usr/bin/python3
UID_N=$(id -u)
AGENTS="$LABEL_RELAY $LABEL_TLS $LABEL_WATCH"

# ---------- 配置 ----------
cfg_get() {
  if [ ! -f "$CFG" ]; then echo "$2"; return; fi
  $PY -c "import json;d=json.load(open('$CFG'));print(d.get('$1','$2'))" 2>/dev/null || echo "$2"
}
# 读取配置(键名历史兼容: 新键优先, 旧键回退)
cfg_get_any() {
  if [ ! -f "$CFG" ]; then echo "$3"; return; fi
  $PY -c "import json;d=json.load(open('$CFG'));print(d.get('$1', d.get('$2', '$3')))" 2>/dev/null || echo "$3"
}

write_default_config() {
  [ -f "$CFG" ] && return 0
  mkdir -p "$AS"
  cat > "$CFG" <<'EOF'
{
  "proxy_socks_host": "127.0.0.1",
  "proxy_socks_port": 7890,
  "relay_tls_port": 8943,
  "relay_plain_port": 8945,
  "connect_proxy_port": 8944,
  "impersonate": "safari17_0",
  "upstream_host": "chatgpt.com",
  "remote_control": true,
  "watch_interval_sec": 60
}
EOF
  echo "已生成默认配置 $CFG"
}

# ---------- 旧版迁移 ----------
migrate_old() {
  [ -d "$OLD_AS" ] || return 0
  mkdir -p "$AS"
  [ -f "$OLD_AS/config.json" ] && [ ! -f "$CFG" ] && cp "$OLD_AS/config.json" "$CFG" && echo "已迁移旧配置"
  if [ -d "$OLD_AS/certs" ] && [ ! -f "$AS/certs/ca.pem" ]; then
    mkdir -p "$CERTS"; cp "$OLD_AS/certs/"*.pem "$CERTS/" 2>/dev/null && echo "已迁移证书"
  fi
}

# ---------- 证书 ----------
ensure_certs() {
  mkdir -p "$CERTS"
  if [ ! -f "$CERTS/ca.pem" ]; then
    if [ -f "$HOME/.codex/relay-certs/ca.pem" ] && [ -f "$HOME/.codex/relay-certs/cert.pem" ] && [ -f "$HOME/.codex/relay-certs/key.pem" ]; then
      cp "$HOME/.codex/relay-certs/"{ca.pem,cert.pem,key.pem} "$CERTS/"
      echo "已复用现有证书"
    else
      cd "$CERTS"
      openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 3650 \
        -subj "/CN=MeiCodexHelper Local CA" \
        -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
      openssl req -newkey rsa:2048 -nodes -keyout key.pem -out leaf.csr -subj "/CN=localhost" 2>/dev/null
      openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out cert.pem -days 3650 \
        -extfile <(printf "subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n") 2>/dev/null
      cat ca.pem >> cert.pem; rm -f leaf.csr
      echo "已生成新证书链"
    fi
  fi
  if ! security find-certificate -c "MeiCodexHelper Local CA" "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1 \
     && ! security find-certificate -c "ChatGPT Local Relay CA" "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1 \
     && [ -f "$CERTS/ca.pem" ]; then
    echo ">>> 即将弹出钥匙串授权窗口, 请输入密码点「允许」..."
    security add-trusted-cert -r trustRoot -k "$HOME/Library/Keychains/login.keychain-db" "$CERTS/ca.pem" && echo "证书已信任" || echo "⚠️ 证书信任未完成(HTTPS请求会失败)"
  fi
}

# ---------- 依赖 ----------
ensure_curl_cffi() {
  $PY -c "from curl_cffi import requests" 2>/dev/null && return 0
  echo "安装 curl_cffi (经代理)..."
  SOCKS=$(cfg_get_any proxy_socks_host clash_socks_host 127.0.0.1):$(cfg_get_any proxy_socks_port clash_socks_port 7890)
  $PY -m pip install --user --quiet --proxy "http://$SOCKS" curl_cffi 2>&1 | tail -1
  $PY -c "from curl_cffi import requests" 2>/dev/null && echo "curl_cffi OK" || echo "⚠️ curl_cffi 安装失败"
}

# ---------- codex 配置 ----------
patch_codex_config() {
  CT="$HOME/.codex/config.toml"
  TLS_PORT=$(cfg_get relay_tls_port 8943)
  [ -f "$CT" ] && cp "$CT" "$CT.bak-cnhelper"
  # base_url 用真实域: 满足远程控制注册挑战的 origin 绑定;
  # 流量经 ~/.codex/.env 的 HTTPS_PROXY(8944 MITM) -> relay 连接池 -> Safari 指纹出海
  if grep -q '^chatgpt_base_url' "$CT" 2>/dev/null; then
    sed -i '' 's#^chatgpt_base_url *= .*#chatgpt_base_url = "https://chatgpt.com"#' "$CT"
  else
    printf 'chatgpt_base_url = "https://chatgpt.com"\n\n' | cat - "$CT" > /tmp/ct.new && mv /tmp/ct.new "$CT"
  fi
  echo "config.toml 已配置 base_url=https://chatgpt.com (经 8944 MITM)"
}

# codex 进程会读 $CODEX_HOME/.env 里的代理设置; 主目录与远程控制 daemon 目录各一份。
# 注意 CA 覆盖变量必须在进程环境里才生效 (见 write_rc_agent)
write_codex_env() {  # $1=目标文件
  CP="http://127.0.0.1:$(cfg_get connect_proxy_port 8944)"
  cat > "$1" <<EOF
# Managed by MeiCodexHelper
HTTP_PROXY=$CP
HTTPS_PROXY=$CP
ALL_PROXY=$CP
WS_PROXY=$CP
WSS_PROXY=$CP
NO_PROXY=localhost,127.0.0.1,::1
CODEX_HTTP_PROXY=$CP
CODEX_ALL_PROXY=$CP
CODEX_NO_PROXY=localhost,127.0.0.1,::1
SSL_CERT_FILE=$CERTS/ca.pem
CODEX_CA_CERTIFICATE=$CERTS/ca.pem
EOF
}

patch_codex_env() {
  EV="$HOME/.codex/.env"
  CP="http://127.0.0.1:$(cfg_get connect_proxy_port 8944)"
  [ -f "$EV" ] && cp "$EV" "$EV.bak-cnhelper"
  write_codex_env "$EV"
  echo ".env 已配置 (代理→$CP, CA→certs)"
}

# ---------- 远程控制 daemon (本机作为受控端) ----------
# 前台嵌入 app-server, 交给 launchd KeepAlive: 登录自启、退出即拉起。
# 旧做法是 `codex remote-control start` 在子 shell 里拉起后台托管 daemon、输出丢弃 ——
# 它的定时更新器曾发出重启信号后没有重新拉起 (2026-11-21), daemon 从此「停止」且无从查因。
RC_HOME="$HOME/.codex-daemon-home"

rc_enabled() { [ "$(cfg_get remote_control true)" = "True" ] || [ "$(cfg_get remote_control true)" = "true" ]; }

rc_bin() {  # daemon 可执行文件: 优先 codex 托管包, 缺失时退回桌面端内置 CLI
  local m="$HOME/.codex/packages/app-server-daemon/current/bin/codex"
  local b="/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
  [ -x "$m" ] && { echo "$m"; return; }
  echo "$b"
}

rc_daemon_up() {  # 兼认旧形态 (后台托管 daemon) 以免升级瞬间误报停止
  pgrep -f "bin/codex remote-control --no-daemon" >/dev/null || pgrep -f "app-server --remote-control" >/dev/null
}

rc_pid() { launchctl print "gui/$UID_N/$LABEL_RC" 2>/dev/null | awk '/^[[:space:]]*pid =/{print $3; exit}'; }

rc_wait_stable() {  # 刚 (重)启的 daemon, 首个实例常撞上服务端尚未过期的旧会话 (409) 而退出, launchd 节流
                    # ~10s 后重拉才连上。等同一 pid 连续存活 5s 再返回, 免得面板刚重启完先红十几秒
  launchctl print "gui/$UID_N/$LABEL_RC" >/dev/null 2>&1 || return 1
  local t0=$SECONDS p="" s=0 n
  while [ $((SECONDS - t0)) -lt 40 ]; do
    n="$(rc_pid)"
    if [ -n "$n" ] && [ "$n" = "$p" ]; then s=$((s + 1)); else p="$n"; s=0; fi
    [ "$s" -ge 5 ] && return 0
    sleep 1
  done
  return 1
}

setup_remote_control() {
  rc_enabled || return 0
  MAIN="$HOME/.codex"; ALT="$RC_HOME"
  PLAIN_PORT=$(cfg_get relay_plain_port 8945)
  if [ ! -f "$MAIN/config.toml" ]; then
    echo "⚠️ 未找到 ~/.codex/config.toml, 远程控制 daemon 未配置 (请先安装 ChatGPT 桌面端)"
    return 0
  fi
  mkdir -p "$ALT"
  # daemon 用独立 CODEX_HOME: 配置每次安装都按主配置重新生成 (桌面端会持续改写插件市场/MCP 等),
  # 仅 base_url 换成明文中继; .env 同理 —— 旧版只在缺失时拷一份, 之后 CA/端口变化不会跟进
  sed "s#^chatgpt_base_url *= .*#chatgpt_base_url = \"http://127.0.0.1:$PLAIN_PORT\"#" "$MAIN/config.toml" > "$ALT/config.toml"
  chmod 600 "$ALT/config.toml"
  ln -sf "$MAIN/auth.json" "$ALT/auth.json"
  [ -e "$ALT/packages" ] || ln -sf "$MAIN/packages" "$ALT/packages"
  if [ -d "$MAIN/app-server-daemon" ] && [ ! -L "$MAIN/app-server-daemon" ]; then
    mv "$MAIN/app-server-daemon" "$ALT/app-server-daemon"
  fi
  [ -L "$MAIN/app-server-daemon" ] || ln -s "$ALT/app-server-daemon" "$MAIN/app-server-daemon"
  write_codex_env "$ALT/.env"
  echo "远程控制支持已配置 (daemon 明文 $PLAIN_PORT)"
}

stop_legacy_rc() {  # 清掉旧形态: 后台托管 daemon 及其更新循环 (后者会再拉起一个 daemon, 与托管 agent 重复)
  CODEX_HOME="$RC_HOME" "$(rc_bin)" remote-control stop >/dev/null 2>&1
  pkill -f "app-server --remote-control" 2>/dev/null
  for p in $(pgrep -f "app-server daemon pid-update-loop"); do
    ps eww -p "$p" -o command= | grep -q "CODEX_HOME=$RC_HOME" && kill "$p" 2>/dev/null
  done
  return 0
}

# ---------- LaunchAgents ----------
install_agents() {
  mkdir -p "$HOME/Library/LaunchAgents" "$LOGS"
  WATCH=$(cfg_get watch_interval_sec 60)
  cat > "$HOME/Library/LaunchAgents/$LABEL_RELAY.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>Label</key><string>$LABEL_RELAY</string>
<key>ProgramArguments</key><array><string>$PY</string><string>$AS/bin/relay.py</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$LOGS/relay.out</string><key>StandardErrorPath</key><string>$LOGS/relay.err</string>
</dict></plist>
EOF
  cat > "$HOME/Library/LaunchAgents/$LABEL_TLS.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>Label</key><string>$LABEL_TLS</string>
<key>ProgramArguments</key><array><string>$PY</string><string>$AS/bin/tlsproxy.py</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$LOGS/tlsproxy.out</string><key>StandardErrorPath</key><string>$LOGS/tlsproxy.err</string>
</dict></plist>
EOF
  cat > "$HOME/Library/LaunchAgents/$LABEL_WATCH.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>Label</key><string>$LABEL_WATCH</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$AS/bin/netwatch.sh</string></array>
<key>StartInterval</key><integer>$WATCH</integer><key>RunAtLoad</key><true/>
<key>StandardErrorPath</key><string>$LOGS/netwatch.err</string>
</dict></plist>
EOF
  write_rc_agent
  echo "LaunchAgents 已生成"
}

write_rc_agent() {
  rc_enabled || { rm -f "$HOME/Library/LaunchAgents/$LABEL_RC.plist"; return 0; }
  RC_BIN="$(rc_bin)"
  # 没有可执行文件 / daemon 配置 (桌面端未安装) 就不建 agent, 免得 launchd 空转重拉
  [ -x "$RC_BIN" ] && [ -f "$RC_HOME/config.toml" ] || { rm -f "$HOME/Library/LaunchAgents/$LABEL_RC.plist"; return 0; }
  # launchd 只带 CODEX_HOME 不够: codex 虽会按 $CODEX_HOME/.env 里的代理设置走 CONNECT 代理, 但 HTTP 客户端
  # 判断 CA 覆盖 (CODEX_CA_CERTIFICATE / SSL_CERT_FILE) 看的是进程环境 —— 缺了就只用系统根证书, 不信任本地
  # MITM CA, 写死真实域的请求 (如 models 刷新, 不看 chatgpt_base_url) 握手必败。故把 .env 逐项写进启动环境
  [ -f "$RC_HOME/.env" ] || write_codex_env "$RC_HOME/.env"
  RC_ENV=""
  while IFS= read -r line; do
    case "$line" in ''|'#'*) ;; *=*)
      RC_ENV="$RC_ENV<key>${line%%=*}</key><string>$(printf '%s' "${line#*=}" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')</string>" ;;
    esac
  done < "$RC_HOME/.env"
  cat > "$HOME/Library/LaunchAgents/$LABEL_RC.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>Label</key><string>$LABEL_RC</string>
<key>ProgramArguments</key><array><string>$RC_BIN</string><string>remote-control</string><string>--no-daemon</string></array>
<key>EnvironmentVariables</key><dict>
<key>CODEX_HOME</key><string>$RC_HOME</string>$RC_ENV
</dict>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>10</integer>
<key>StandardOutPath</key><string>$LOGS/remote-control.out</string><key>StandardErrorPath</key><string>$LOGS/remote-control.err</string>
</dict></plist>
EOF
}

load_rc_agent() {
  rc_enabled || return 0
  write_rc_agent   # 每次按当前 .env 重新生成: 升级后未重跑安装也能自愈 (旧 plist 的启动环境不带 CA/代理变量)
  stop_legacy_rc
  [ -f "$HOME/Library/LaunchAgents/$LABEL_RC.plist" ] || return 0   # 无可执行文件/配置时不建 agent
  launchctl unload "$HOME/Library/LaunchAgents/$LABEL_RC.plist" >/dev/null 2>&1
  launchctl load "$HOME/Library/LaunchAgents/$LABEL_RC.plist" >/dev/null 2>&1 && echo "  $LABEL_RC 已加载"
}

load_agents() {
  for L in $AGENTS; do
    launchctl unload "$HOME/Library/LaunchAgents/$L.plist" >/dev/null 2>&1
    launchctl load "$HOME/Library/LaunchAgents/$L.plist" >/dev/null 2>&1 && echo "  $L 已加载"
  done
  load_rc_agent
}

# ---------- 状态 ----------
port_up() { lsof -nP -iTCP:$1 -sTCP:LISTEN >/dev/null 2>&1; }
wait_ports() {  # launchctl load 返回时进程未必已监听: 等中继/代理端口就绪 (最多 10 秒), 免得随后的状态误报「停止」
  local TLS PLAIN CP i
  TLS=$(cfg_get relay_tls_port 8943); PLAIN=$(cfg_get relay_plain_port 8945); CP=$(cfg_get connect_proxy_port 8944)
  for i in 1 2 3 4 5 6 7 8 9 10; do
    port_up "$TLS" && port_up "$PLAIN" && port_up "$CP" && return 0
    sleep 1
  done
  return 1
}
socks_up() { curl -s -m 3 -o /dev/null -x socks5h://127.0.0.1:$1 "https://www.gstatic.com/generate_204" 2>/dev/null; }

collect_status() {  # 每行: id|名称|ok|down
  TLS=$(cfg_get relay_tls_port 8943); PLAIN=$(cfg_get relay_plain_port 8945)
  CP=$(cfg_get connect_proxy_port 8944); SOCKS=$(cfg_get_any proxy_socks_port clash_socks_port 7890)
  port_up "$TLS"    && echo "relay|Relay 中继 · HTTPS :$TLS|ok" || echo "relay|Relay 中继 · HTTPS :$TLS|down"
  port_up "$PLAIN"  && echo "relayplain|Relay 中继 · 明文 :$PLAIN|ok" || echo "relayplain|Relay 中继 · 明文 :$PLAIN|down"
  port_up "$CP"     && echo "connect|CONNECT 代理 · :$CP|ok" || echo "connect|CONNECT 代理 · :$CP|down"
  socks_up "$SOCKS" && echo "proxy|上游代理 (SOCKS :$SOCKS)|ok" || echo "proxy|上游代理 (SOCKS :$SOCKS)|down"
  pgrep -x ChatGPT >/dev/null && echo "chatgpt|ChatGPT 桌面端|ok" || echo "chatgpt|ChatGPT 桌面端|down"
  rc_enabled && { rc_daemon_up && echo "daemon|远程控制 Daemon|ok" || echo "daemon|远程控制 Daemon|down"; }
  true
}

# ---------- 命令 ----------
migrate_config_keys() {
  [ -f "$CFG" ] || return 0
  $PY - <<'PYEOF'
import json, os
p = os.path.expanduser('~/Library/Application Support/MeiCodexHelper/config.json')
d = json.load(open(p))
ch = False
for old, new in (('clash_socks_host','proxy_socks_host'), ('clash_socks_port','proxy_socks_port')):
    if old in d and new not in d:
        d[new] = d.pop(old); ch = True
    elif old in d:
        d.pop(old); ch = True
if ch:
    json.dump(d, open(p,'w'), indent=2, ensure_ascii=False); print('配置键已迁移为 proxy_socks_*')
PYEOF
}

cmd_install() {
  echo "== $APP_NAME 安装 =="
  migrate_old
  migrate_config_keys
  write_default_config
  mkdir -p "$AS/bin" "$LOGS"
  cp "$RES/relay.py" "$RES/tlsproxy.py" "$RES/paths.py" "$RES/__init__.py" "$AS/bin/" 2>/dev/null
  cp "$RES/netwatch.sh" "$AS/bin/" 2>/dev/null
  chmod +x "$AS/bin/"*.sh
  ensure_certs
  ensure_curl_cffi
  patch_codex_config
  patch_codex_env
  setup_remote_control
  install_agents
  load_agents
  wait_ports
  if rc_enabled; then rc_wait_stable; else sleep 3; fi
  echo "== 安装完成 =="
  cmd_status
}

cmd_start()   { load_agents; wait_ports; rc_enabled && rc_wait_stable; echo "服务已启动"; }
cmd_stop()    {
  for L in $AGENTS $LABEL_RC; do launchctl unload "$HOME/Library/LaunchAgents/$L.plist" >/dev/null 2>&1; done
  echo "服务已停止"
}
cmd_restart() { cmd_stop; sleep 1; cmd_start; }
cmd_restart_service() {
  case "${2:-all}" in
    relay)    launchctl kickstart -k gui/$UID_N/$LABEL_RELAY >/dev/null 2>&1 && echo "Relay 已重启" ;;
    tlsproxy) launchctl kickstart -k gui/$UID_N/$LABEL_TLS >/dev/null 2>&1 && echo "CONNECT 代理已重启" ;;
    watch)    launchctl kickstart -k gui/$UID_N/$LABEL_WATCH >/dev/null 2>&1 && echo "看门狗已重启" ;;
    # kickstart -k: launchd 原地终止并重新拉起, 不存在旧实例还在退出、新实例起不来的窗口
    # daemon 不用 kickstart: launchd 不会重读 plist, 启动环境 (代理 / CA 变量) 的变化要重载才生效
    daemon)   if ! rc_enabled; then echo "远程控制支持未启用 (可在设置里开启后重试)"
              else load_rc_agent; rc_wait_stable
                   if [ -f "$HOME/Library/LaunchAgents/$LABEL_RC.plist" ]; then echo "远程控制 Daemon 已重启"
                   else echo "远程控制 Daemon 未能启动 (未找到 codex 或 ~/.codex/config.toml)"; fi; fi ;;
    *) cmd_restart ;;
  esac
}

cmd_status() {
  collect_status | while IFS='|' read -r id name st; do
    if [ "$st" = "ok" ]; then echo "$name: ● 正常"; else echo "$name: ○ 停止"; fi
  done
}

cmd_status_json() {
  collect_status > /tmp/.mdx_status.$$
  $PY -c "
import json
rows=[l.split('|') for l in open('/tmp/.mdx_status.$$').read().strip().splitlines() if l]
print(json.dumps([{'id':r[0],'name':r[1],'state':('ok' if r[2]=='ok' else 'down')} for r in rows], ensure_ascii=False))
"
  rm -f /tmp/.mdx_status.$$
}

cmd_log() {
  N="${3:-300}"
  case "${2:-relay}" in
    tlsproxy) tail -n "$N" "$LOGS/tlsproxy.log" 2>/dev/null || tail -n "$N" "$LOGS/tlsproxy.out" 2>/dev/null ;;
    *)        tail -n "$N" "$LOGS/relay-access.log" 2>/dev/null || tail -n "$N" "$LOGS/relay.out" 2>/dev/null ;;
  esac
}

cmd_launch_chatgpt() {
  SOCKS="socks5://$(cfg_get_any proxy_socks_host clash_socks_host 127.0.0.1):$(cfg_get_any proxy_socks_port clash_socks_port 7890)"
  CP="http://127.0.0.1:$(cfg_get connect_proxy_port 8944)"
  if pgrep -x ChatGPT >/dev/null; then echo "ChatGPT 已在运行(需代理参数请先退出再冷启动)"; open -a ChatGPT; exit 0; fi
  # NODE_USE_ENV_PROXY 管得到: 经全局 agent、或自行按该变量建代理 agent 的 Node 连接。
  # 管不到: 不传 agent 的 ws 客户端 —— ws 自带 createConnection, Node 对此一律直连; 远程控制的
  # 「控制器」WS 即属此类: 进程内拦不住, 也不能把它的后端地址改到本地中继 (见 doctor)。
  # NODE_EXTRA_CA_CERTS 仍保留: 桌面端自身不认它 (Electron fuse 关闭), 但被它拉起的独立 node 程序 (标准 Node) 认。
  open -a ChatGPT \
    --env "HTTPS_PROXY=$CP" --env "https_proxy=$CP" --env "ALL_PROXY=$SOCKS" \
    --env "NO_PROXY=localhost,127.0.0.1,::1" \
    --env "NODE_USE_ENV_PROXY=1" \
    --env "SSL_CERT_FILE=$CERTS/ca.pem" --env "CODEX_CA_CERTIFICATE=$CERTS/ca.pem" \
    --env "NODE_EXTRA_CA_CERTS=$CERTS/ca.pem" \
    --env "WS_PROXY=$CP" --env "WSS_PROXY=$CP" \
    --args --proxy-server="$SOCKS"
  echo "ChatGPT 已带增强参数冷启动"
}

cmd_restart_chatgpt() {
  if pgrep -x ChatGPT >/dev/null 2>&1; then
    osascript -e 'tell application "ChatGPT" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -x ChatGPT >/dev/null 2>&1 || break
      sleep 0.5
    done
    if pgrep -x ChatGPT >/dev/null 2>&1; then
      pkill -TERM -x ChatGPT >/dev/null 2>&1 || true
      for _ in 1 2 3 4; do
        pgrep -x ChatGPT >/dev/null 2>&1 || break
        sleep 0.5
      done
    fi
    if pgrep -x ChatGPT >/dev/null 2>&1; then
      pkill -KILL -x ChatGPT >/dev/null 2>&1 || true
      sleep 0.4
    fi
  fi
  cmd_launch_chatgpt
}

cmd_chatgpt_info() {
  PID=$(pgrep -x ChatGPT 2>/dev/null | head -n 1 || true)
  if [ -z "$PID" ]; then
    echo '{"running":false,"pid":null,"injected":false}'
    return
  fi
  CMDLINE=$(ps -p "$PID" -o command= 2>/dev/null || true)
  if echo "$CMDLINE" | grep -q -- '--proxy-server='; then
    echo "{\"running\":true,\"pid\":$PID,\"injected\":true}"
  else
    echo "{\"running\":true,\"pid\":$PID,\"injected\":false}"
  fi
}

cmd_doctor() {
  echo "== 诊断 =="
  cmd_status
  TLS_PORT=$(cfg_get relay_tls_port 8943)
  echo "-- Relay 自检:"
  curl -s -m 6 --cacert "$CERTS/ca.pem" -o /dev/null -w "  HTTPS 状态码: %{http_code} (401/403=链路通)\n" "https://127.0.0.1:$TLS_PORT/api/codex/accounts/check" || echo "  ✗ 连不上"
  echo "-- rustls 信任:"
  env -i HOME="$HOME" PATH=/usr/bin:/bin SSL_CERT_FILE="$CERTS/ca.pem" "$(rc_bin)" doctor 2>/dev/null | grep "inference URL" | head -1 | sed 's/^/  /' || echo "  (codex 不可用,跳过)"
  echo "-- 远程控制 · 本机作为受控端:"
  if rc_enabled; then
    if launchctl print "gui/$UID_N/$LABEL_RC" >/dev/null 2>&1; then M="launchd 托管"; else M="launchd 未托管"; fi
    if rc_daemon_up; then
      echo "  Daemon: 运行中 ($M)"
      # 隧道看活连接, 不看日志: 日志里最近一条常是上一个实例退出时的「隧道结束」(重启服务后尤其如此)
      RC_PLAIN=$(cfg_get relay_plain_port 8945)
      RC_LIVE=$(lsof -a -nP -p "$(rc_pid)" -iTCP -sTCP:ESTABLISHED 2>/dev/null | /usr/bin/grep -a -c -- "->127.0.0.1:$RC_PLAIN")
      if [ "${RC_LIVE:-0}" -gt 0 ]; then
        echo "  注册隧道: ● 在线 (daemon → 中继 :$RC_PLAIN)"
      else
        RC_LAST=$(tail -n 2000 "$LOGS/relay-access.log" 2>/dev/null | grep -a "WS /wham/remote/control/server" | tail -1)
        echo "  注册隧道: ○ 未见活连接 (daemon 启动后数秒内建立; 刚重启时首个实例常撞上服务端旧会话 409, 随后自动重连)"
        echo "    日志最近一条: ${RC_LAST:-(尚无记录)}"
      fi
    else
      echo "  Daemon: ✗ 未运行 ($M), 见 $LOGS/remote-control.err"
    fi
    # 启动环境必须显式带代理 / CA 变量 (见 write_rc_agent); 缺了 daemon 仍能注册, 但写死真实域的请求全部失败
    if /usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:CODEX_CA_CERTIFICATE" \
         "$HOME/Library/LaunchAgents/$LABEL_RC.plist" >/dev/null 2>&1; then
      echo "  启动环境: 已带代理 / CA 变量"
    else
      echo "  启动环境: ✗ 缺代理 / CA 变量 (旧版 plist) → 重跑「安装/修复」或重启服务"
    fi
    # 只看当前这个 daemon 实例启动之后的失败 (修复前的旧记录不该继续告警)
    RC_T=$(grep -a "failed to refresh available models" "$LOGS/remote-control.err" 2>/dev/null | tail -1 \
             | grep -a -o -m 1 -E "20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}")
    RC_E=$(date -j -u -f "%Y-%m-%dT%H:%M:%S" "$RC_T" +%s 2>/dev/null)
    RC_S=$(date -j -f "%a %b %d %T %Y" "$(ps -o lstart= -p "$(rc_pid)" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//')" +%s 2>/dev/null)
    if [ -n "$RC_E" ] && [ -n "$RC_S" ] && [ "$RC_E" -gt "$RC_S" ]; then
      echo "  ⚠ 当前 daemon 刷新模型列表失败: 见 $LOGS/remote-control.err"
    fi
  else
    echo "  远程控制支持已关闭"
  fi
  echo "-- 远程控制 · 本机作为控制器:"
  # 控制器 WS 由桌面端的 Node 工具进程用 ws 库直连 chatgpt.com:443, 不认任何代理变量 (NODE_USE_ENV_PROXY
  # 对它无效)。也没法改道经本地中继: 挑战里的 origin 被两头钉死在真实域上 —— 桌面端要求它等于自己的
  # 后端源, 服务端要求签名里的 origin 等于自己下发的 (改写过的挑战签出来的证明, 服务端回
  # 403 device key signed payload mismatch)。所以这条连接不经过本工具, 通不通只取决于直连。
  UP=$(cfg_get upstream_host chatgpt.com)
  IP=$(dscacheutil -q host -a name "$UP" 2>/dev/null | awk '/^ip_address:/{print $2; exit}')
  DR=$($PY -c "
import socket, ssl, sys
try:
    s = socket.create_connection(('$UP', 443), 5)
except Exception as e:
    print('tcp', type(e).__name__); sys.exit()
try:
    ssl.create_default_context().wrap_socket(s, server_hostname='$UP')
    print('ok')
except Exception as e:
    print('tls', type(e).__name__)
" 2>/dev/null)
  case "$DR" in
    ok)   echo "  桌面端直连 $UP:443: ✓ 可达 (解析 ${IP:-失败})" ;;
    tcp*) echo "  桌面端直连 $UP:443: ✗ 连不上 (解析 ${IP:-失败})" ;;
    tls*) echo "  桌面端直连 $UP:443: ✗ TLS 握手失败 (解析 ${IP:-失败})" ;;
    *)    echo "  桌面端直连 $UP:443: ? 探测没有结果" ;;
  esac
  case "$DR" in
    ok) ;;
    *)  echo "    → 授权能成功, 但连接远程环境会失败: 需要桌面端到 $UP 的直连可达 (系统层的网络通道), 本工具不接管这条连接" ;;
  esac
  DLOG=$(ls -t "$HOME"/Library/Logs/com.openai.codex/*/*/*/*.log 2>/dev/null | head -1)   # 年/月/日/codex-desktop-*.log
  DLAST=$(/usr/bin/grep -a -o -E 'connect_from_config_apply_failed errorMessage="[^"]*"' "$DLOG" 2>/dev/null | tail -1 | sed 's/.*errorMessage=//')
  echo "  桌面端日志最近一次连接结果: ${DLAST:-(尚无连接远程环境的记录)}"
  echo "-- 日志目录: $LOGS/"
}

cmd_uninstall() {
  [ "${2:-}" = "--yes" ] || { echo "请使用 engine.sh uninstall --yes 确认"; exit 1; }
  cmd_stop
  stop_legacy_rc
  CT="$HOME/.codex/config.toml"
  sed -i '' '/^chatgpt_base_url/d' "$CT" 2>/dev/null
  [ -f "$HOME/.codex/.env.bak-cnhelper" ] && cp "$HOME/.codex/.env.bak-cnhelper" "$HOME/.codex/.env" && echo ".env 已还原"
  for L in $AGENTS $LABEL_RC; do rm -f "$HOME/Library/LaunchAgents/$L.plist"; done
  echo "已卸载(证书保留在 $CERTS)"
}

case "${1:-}" in
  install) cmd_install "$@" ;;
  start) cmd_start ;;
  stop) cmd_stop ;;
  restart) cmd_restart ;;
  restart-service) cmd_restart_service "$@" ;;
  status) cmd_status ;;
  status-json) cmd_status_json ;;
  log) cmd_log "$@" ;;
  launch-chatgpt) cmd_launch_chatgpt ;;
  restart-chatgpt) cmd_restart_chatgpt ;;
  chatgpt-info) cmd_chatgpt_info ;;
  open-config) mkdir -p "$AS"; [ -f "$CFG" ] || write_default_config; open -t "$CFG" ;;
  open-logs) mkdir -p "$LOGS"; open "$LOGS" ;;
  doctor) cmd_doctor ;;
  uninstall) cmd_uninstall "$@" ;;
  *) echo "用法: engine.sh {install|start|stop|restart|restart-service <relay|tlsproxy|watch|daemon>|status|status-json|log <relay|tlsproxy> [n]|launch-chatgpt|restart-chatgpt|chatgpt-info|open-config|open-logs|doctor|uninstall --yes}"; exit 1 ;;
esac
