# 访问令牌：minirtc 与桌面端 / 命令行 / 飞牛桌面 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** minirtc 支持访问令牌参数，识别服务器的 401 并停止自动重连；桌面端（Windows / macOS / Linux）、无界面模式、命令行、MCP、飞牛 crossdesk-desktop 都能填写令牌，被拒绝时显示明确提示。

**架构：** minirtc 放在新建的 fork `mawanglin/minirtc` 的 `cob` 分支上，crossdesk 的子模块改为指向它。令牌作为 `MiniRtcParams.access_token` 传给 minirtc，由 minirtc 拼进 wss 地址的 query。各应用只负责保存令牌、把它传进去，以及显示新的信令状态 `MiniRtcSignalUnauthorized`。飞牛 crossdesk-desktop 仍用官方无界面客户端，靠“令牌写进地址”的方式，不用重新编译。

**技术栈：** C++17（minirtc、桌面端、controller 库）、Slint UI、TypeScript（MCP）、Go + bash（飞牛桌面）、Python（本地化生成）、GitHub Actions（桌面端编译）。

**规格：** `fnos/docs/specs/2026-12-03-access-token-design.md` 第 7、8 节。服务端已经完成（`2026-12-03-access-token-server.md`，版本 1.7.8-cob.10）。手机端、Web 控制端和出包另见 `2026-12-03-access-token-mobile-web.md`。

---

## 执行约定

同服务端计划：每个任务由 Claude 用 `codex exec` 交给 Codex，Claude 审查 diff、跑测试、提交（作者 Cob，不加 Claude 署名）。以下几类步骤由 **Claude 执行**：
- 建仓库、推送：已获用户同意建 minirtc 仓库，并把 `cob` 分支推到它的各个远端。**crossdesk 仓库推到 GitHub 触发 CI 之前，要先问用户。**
- 需要 sudo、chroot 或 bwrap 的测试。
- 下载 CI 产物，并做真实客户端的实测。

minirtc 的改动在子模块目录 `deps/submodules/minirtc` 里的 `cob` 分支上提交；crossdesk 仓库只提交子模块指针和 `.gitmodules`。

## 文件结构

| 文件 | 职责 |
|---|---|
| minirtc `src/common/signal_server_address.h` | 新增 `WithAccessToken(url, token)`：替换或追加 query 里的 `token`，并做百分号编码 |
| minirtc `src/api/minirtc.h` | `MiniRtcParams` 末尾加 `access_token[128]`；`MiniRtcSignalStatus` 末尾加 `MiniRtcSignalUnauthorized` |
| minirtc `src/ws/ws_client.{h,cpp}` | 新状态 `WsUnauthorized`；握手返回 401 时设置该状态，并停止自动重连，手动重连时清除 |
| minirtc `src/pc/peer_connection.cpp` | 用 `WithAccessToken` 生成 `uri_`；把 `WsUnauthorized` 映射成 `MiniRtcSignalUnauthorized` |
| minirtc `tests/signal_server_address_test.cpp`、`xmake.lua` | 单元测试 |
| `apps/desktop/src/config_center/config_center.{h,cpp}`、`signal_server_settings.h` | 令牌的保存和读取；参与“服务器设置是否变化”的比较 |
| `apps/desktop/src/gui/runtime/gui_runtime.cpp`、`peer_event_handler.cpp` | 传参；处理新状态 |
| `apps/desktop/src/gui/ui/main_window.slint`、`gui/application/gui_application.cpp` | “访问令牌”输入框；状态栏提示 |
| `apps/desktop/src/platform/windows/gui/application/local_host_application.cpp` | Windows 后台服务进程同步令牌（与服务器地址同样处理） |
| `apps/desktop/src/platform/linux/headless/headless_{settings,console}.cpp` | `settings set access_token`；`status` 显示令牌被拒 |
| `localization/catalog.json` 及生成结果 | 新文案（12 种语言） |
| `libs/controller/include/controller_session.h`、`src/controller_session.cpp` | `SessionOptions.access_token`；401 失败原因 |
| `apps/cli/main.cpp` | `--token`、环境变量 `CROSSDESK_TOKEN` |
| `apps/mcp/src/{common,main,native}.ts` | 配置项 `token`，通过环境变量交给 `crossdesk-cli` |
| `fnos/proxy/desktop.go`、`fnos/frontend/desktop-status/*`、`fnos/crossdesk-desktop/cmd/{launch.sh,common.sh,install_callback}` | 飞牛桌面的 `CDD_TOKEN` |

---

### 任务 1：建 minirtc fork 并切换子模块（Claude 执行）

**文件：**
- 修改：`.gitmodules`
- 子模块：`deps/submodules/minirtc`（新增远端，建 `cob` 分支）

- [ ] **步骤 1：在 GitHub 建空仓库 `mawanglin/minirtc`（公开）**

本机没有 `gh`。从 GCM 取凭据（只放环境变量，不落盘），再调 GitHub API：

```bash
CRED="$(printf 'protocol=https\nhost=github.com\nusername=mawanglin\n\n' | git credential fill)"
TOKEN="$(echo "$CRED" | sed -n 's/^password=//p')"
curl -sf -H "Authorization: token $TOKEN" https://api.github.com/user/repos \
  -d '{"name":"minirtc","description":"Fork of kunkundi/minirtc with access token support (cob branch)","private":false}' | grep -o '"full_name": *"[^"]*"'
unset TOKEN CRED
```

预期：输出 `"full_name": "mawanglin/minirtc"`。仓库已经存在时返回 422，跳过即可。

- [ ] **步骤 2：在三台 Gitea 建仓库 `home/mawanglin.minirtc`**

`nas.virson.cn` 的令牌在 `/config/.gcm/gitea-local.store`。另外两台（`bird.virson.cn`、`main.virson.cn`）用 `git credential fill` 取 crossdesk 推送时用过的凭据，以 Basic 认证调 API：

```bash
for h in bird.virson.cn main.virson.cn nas.virson.cn; do
  CRED="$(printf 'protocol=https\nhost=%s:10088\n\n' "$h" | git credential fill)"
  U="$(echo "$CRED" | sed -n 's/^username=//p')"; P="$(echo "$CRED" | sed -n 's/^password=//p')"
  code=$(curl -s -o /dev/null -w '%{http_code}' -u "$U:$P" -H 'Content-Type: application/json' \
    "https://${h}:10088/api/v1/orgs/home/repos" -d '{"name":"mawanglin.minirtc","private":true}')
  echo "$h $code"; unset CRED U P
done
```

预期：每台返回 `201`（新建）或 `409`（已存在）。如果 `home` 是用户而不是组织，接口改成 `/api/v1/user/repos`。先用 `GET /api/v1/orgs/home` 判断：返回 404 说明 `home` 不是组织。

- [ ] **步骤 3：子模块加远端，建 `cob` 分支，推送**

```bash
cd deps/submodules/minirtc
git checkout -b cob
git remote add github_2008 https://github.com/mawanglin/minirtc.git
git remote add gitea_bird https://bird.virson.cn:10088/home/mawanglin.minirtc.git
git remote add gitea_jdxb https://main.virson.cn:10088/home/mawanglin.minirtc.git
git remote add gitea_local https://nas.virson.cn:10088/home/mawanglin.minirtc.git
git remote set-url --push origin DISABLE
for r in github_2008 gitea_bird gitea_jdxb gitea_local; do timeout 300 git push "$r" cob; done
```

遵守推送规则：每个远端失败后最多再重试 2 次，最后给出成功和失败的汇总表。

- [ ] **步骤 4：子模块地址指向 fork**

`.gitmodules` 中 `deps/submodules/minirtc` 一节改为：

```
[submodule "deps/submodules/minirtc"]
	path = deps/submodules/minirtc
	url = https://github.com/mawanglin/minirtc.git
	branch = cob
```

运行：`git submodule sync deps/submodules/minirtc && git -C deps/submodules/minirtc remote -v | head -2`

检查 `.github/workflows/*.yml` 里有没有写死 `kunkundi/minirtc` 的地方：`grep -rn "kunkundi/minirtc" .github`。有的话一并改成 `mawanglin/minirtc`。

- [ ] **步骤 5：提交**

```bash
git add .gitmodules .github
git commit -m "[fnos] minirtc submodule now tracks mawanglin/minirtc (cob)"
```

---

### 任务 2：minirtc——令牌拼进地址

**文件（`deps/submodules/minirtc`，`cob` 分支）：**
- 修改：`src/common/signal_server_address.h`
- 创建：`tests/signal_server_address_test.cpp`
- 修改：`xmake.lua`（加测试目标）

- [ ] **步骤 1：写失败的测试**

```cpp
// tests/signal_server_address_test.cpp
#include "signal_server_address.h"

#include <iostream>
#include <string>

int main() {
  int failures = 0;
  auto expect = [&failures](const std::string& got, const std::string& want) {
    if (got != want) { std::cerr << "FAIL: got " << got << " want " << want << std::endl; ++failures; }
  };
  using minirtc::WithAccessToken;
  const std::string t = "cdt_AbC-_09";
  expect(WithAccessToken("wss://h:9099", ""), "wss://h:9099");
  expect(WithAccessToken("wss://h:9099", t), "wss://h:9099/?token=cdt_AbC-_09");
  expect(WithAccessToken("wss://h:9099/sig", t), "wss://h:9099/sig?token=cdt_AbC-_09");
  expect(WithAccessToken("wss://h:9099/?a=1", t), "wss://h:9099/?a=1&token=cdt_AbC-_09");
  expect(WithAccessToken("wss://h:9099/?token=old&a=1", t), "wss://h:9099/?a=1&token=cdt_AbC-_09");
  expect(WithAccessToken("wss://h:9099/?a=1&token=old", t), "wss://h:9099/?a=1&token=cdt_AbC-_09");
  expect(WithAccessToken("wss://h:9099/?token=old", t), "wss://h:9099/?token=cdt_AbC-_09");
  expect(WithAccessToken("wss://[::1]:9099", t), "wss://[::1]:9099/?token=cdt_AbC-_09");
  expect(WithAccessToken("wss://h:9099", "a b&c"), "wss://h:9099/?token=a%20b%26c");
  expect(WithAccessToken("wss://h:9099/?xtoken=1", t), "wss://h:9099/?xtoken=1&token=cdt_AbC-_09");
  if (failures) { std::cerr << failures << " failure(s)" << std::endl; return 1; }
  return 0;
}
```

`xmake.lua` 末尾加：

```lua
target("signal_server_address_test")
    set_kind("binary")
    set_default(false)
    add_files("tests/signal_server_address_test.cpp")
    add_includedirs("src/common")
```

- [ ] **步骤 2：运行确认失败**

运行：`g++ -std=c++17 -Isrc/common tests/signal_server_address_test.cpp -o /tmp/ssa_test && /tmp/ssa_test`（在子模块目录内）
预期：编译失败，提示 `WithAccessToken` 未定义。

- [ ] **步骤 3：实现**

先看头文件里的命名空间（`grep -n namespace src/common/signal_server_address.h`），把函数放进同一个命名空间，测试里的 `minirtc::` 也按实际改。在 `struct SignalServerAddress` 之后加：

```cpp
// 把访问令牌放进 query 的 token 参数：替换已有的 token，其余参数保持原顺序。
// token 为空时原样返回。url 来自 SignalServerAddress::Url()，不含 #fragment。
inline std::string WithAccessToken(const std::string& url, const std::string& token) {
  if (token.empty()) return url;
  std::string encoded;
  static const char* hex = "0123456789ABCDEF";
  for (unsigned char c : token) {
    if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
        c == '-' || c == '_' || c == '.' || c == '~') {
      encoded.push_back(static_cast<char>(c));
    } else {
      encoded.push_back('%'); encoded.push_back(hex[c >> 4]); encoded.push_back(hex[c & 15]);
    }
  }
  const auto scheme_end = url.find("://");
  const auto path_start = url.find('/', scheme_end == std::string::npos ? 0 : scheme_end + 3);
  std::string base = path_start == std::string::npos ? url + "/" : url;
  std::string query;
  const auto q = base.find('?');
  if (q != std::string::npos) { query = base.substr(q + 1); base.erase(q); }
  std::string kept;
  size_t start = 0;
  while (start <= query.size() && !query.empty()) {
    size_t end = query.find('&', start);
    if (end == std::string::npos) end = query.size();
    const auto pair = query.substr(start, end - start);
    if (!pair.empty() && pair.substr(0, pair.find('=')) != "token") {
      if (!kept.empty()) kept.push_back('&');
      kept += pair;
    }
    start = end + 1;
  }
  return base + "?" + (kept.empty() ? "" : kept + "&") + "token=" + encoded;
}
```

- [ ] **步骤 4：运行确认通过**

运行：同步骤 2
预期：退出码 0，没有输出。

- [ ] **步骤 5：在子模块里提交**

```bash
git -C deps/submodules/minirtc add src/common/signal_server_address.h tests/signal_server_address_test.cpp xmake.lua
git -C deps/submodules/minirtc commit -m "Add WithAccessToken to put the access token into the signaling URL query"
```

---

### 任务 3：minirtc——参数、401 状态、停止自动重连

**文件（`deps/submodules/minirtc`，`cob` 分支）：**
- 修改：`src/api/minirtc.h`、`src/ws/ws_client.h`、`src/ws/ws_client.cpp`、`src/pc/peer_connection.h`、`src/pc/peer_connection.cpp`

- [ ] **步骤 1：公共接口**

`src/api/minirtc.h`：
- `enum MiniRtcSignalStatus` 末尾（`MiniRtcSignalTlsCertError` 之后）加：

```cpp
  /// The server rejected the access token (HTTP 401 at the WebSocket handshake).
  /// Automatic reconnects stop until MiniRtcReconnectSignal or a new MiniRtcInit.
  MiniRtcSignalUnauthorized
```

- `MiniRtcParams` 结构体**末尾**（`desktop_encoding_mode` 之后）加：

```cpp
  /// Optional server access token, sent as the "token" query parameter of the
  /// signaling URL. Empty means none. Never logged.
  char access_token[128];
```

放在末尾，是为了不改变已有字段的偏移。所有应用都用 `MiniRtcParams p{}` 初始化，新字段默认为空。

- [ ] **步骤 2：WsClient**

`ws_client.h`：
- `enum WsStatus` 末尾加 `WsUnauthorized`。
- `WsClient` 私有成员加 `std::atomic<bool> unauthorized_{false};`。

`ws_client.cpp`：
1. `OnFail` 里，在计算 `certificate_failed` 之前加：

```cpp
  if (con && con->get_response_code() == websocketpp::http::status_code::unauthorized) {
    LOG_WARN("Signaling server rejected the access token (HTTP 401); automatic reconnect stopped");
    unauthorized_ = true;
    SetStatus(WsUnauthorized);
    return;  // 不重连：令牌不会自己变好，等应用改设置或手动重连
  }
```

2. 找出所有触发**自动**重连的入口（`AsyncReConnect`、`ScheduleReconnect(false)`、ping 超时、`VerifySignal` 等，可以用 `grep -n "AsyncReConnect\|ScheduleReconnect" src/ws/ws_client.cpp` 列出来），在入口函数开头加：

```cpp
  if (unauthorized_) return;
```

手动重连（`ScheduleReconnect(true)`，即 `MiniRtcReconnectSignal` 走的路径）和新的 `Connect()` 要先执行 `unauthorized_ = false;`，再继续原来的流程。

3. 不要在任何日志里输出 `uri_` 或令牌。新增的日志只能写固定文字。

- [ ] **步骤 3：PeerConnection**

`peer_connection.h` 私有成员加 `std::string access_token_;`。

`peer_connection.cpp`：
1. 在读取直连参数的地方（同一段代码里还有 `cfg_signal_server_port_ = std::to_string(signal_server_port_);`）加：

```cpp
    access_token_.assign(params.access_token,
                         strnlen(params.access_token, sizeof(params.access_token)));
```

INI 模式（`use_cfg_file`）不读令牌，`access_token_` 保持为空。

2. `uri_ = address->Url(signal_server_port_);` 改为：

```cpp
  uri_ = WithAccessToken(address->Url(signal_server_port_), access_token_);
```

（命名空间前缀按任务 2 的实际情况加。）

3. 在 `ws_status` 映射的 lambda 里，`WsTlsCertError` 分支之后加：

```cpp
    } else if (WsStatus::WsUnauthorized == ws_status) {
      ws_status_ = WsStatus::WsUnauthorized;
      SetSignalStatus(MiniRtcSignalStatus::MiniRtcSignalUnauthorized);
      ClearPeerConnections("signal access token rejected");
      on_signal_status_(MiniRtcSignalStatus::MiniRtcSignalUnauthorized, user_id_.data(),
                        user_id_.size(), user_data_);
```

4. 状态转字符串的 `switch` 里（`case MiniRtcSignalTlsCertError: return "tls_cert_error";` 之后）加 `case MiniRtcSignalStatus::MiniRtcSignalUnauthorized: return "unauthorized";`。

5. 用 `grep -rn "MiniRtcSignalTlsCertError\|WsTlsCertError" src` 检查其他按状态分支的地方（例如“是否在线”的判断），让 `Unauthorized` 和 `TlsCertError` 一样当作“离线”。

- [ ] **步骤 4：编译检查**（Claude 执行）

minirtc 不单独编译，跟着桌面端在 CI 里编。本地先做一次语法检查：

```bash
cd deps/submodules/minirtc
g++ -std=c++17 -fsyntax-only -Isrc/api -Isrc/common -Isrc/ws -Isrc/log -Ithirdparty/websocketpp/include \
  -Ithirdparty/asio/include -DASIO_STANDALONE src/ws/ws_client.cpp 2>&1 | head -20
```

头文件路径按 `xmake.lua` 里 `ws` 目标的 includedirs 调整。缺第三方头文件（例如 openssl）时，改为只检查 `peer_connection.cpp` 以外能独立编译的部分，其余交给任务 10 的 CI。

- [ ] **步骤 5：在子模块里提交**

```bash
git -C deps/submodules/minirtc add -A src
git -C deps/submodules/minirtc commit -m "Access token parameter; report HTTP 401 as MiniRtcSignalUnauthorized and stop automatic reconnects"
```

---

### 任务 4：本地化文案

**文件：**
- 修改：`localization/catalog.json`
- 生成：`python3 localization/generate.py` 的输出（桌面、Android、iOS、鸿蒙的资源文件）

- [ ] **步骤 1：加文案**

`catalog.json` 的 `strings` 以中文原文为键，每条 12 种语言。按已有条目的格式加 4 条：

| 中文（键） | en |
|---|---|
| `访问令牌` | `Access token` |
| `访问令牌（可选）` | `Access token (optional)` |
| `访问令牌无效或缺失，请在设置里检查` | `Access token invalid or missing. Check it in settings.` |
| `令牌被拒` | `Token rejected` |

其余 10 种语言（ru、zh-Hant、ja、ko、de、fr、es、pt-BR、tr、he）由 Codex 翻译，风格参照相邻条目。

在 `desktop` 节里加 key → 中文原文的映射：`server_access_token` → `访问令牌（可选）`、`signal_unauthorized` → `访问令牌无效或缺失，请在设置里检查`、`console_unauthorized` → `令牌被拒`、`console_setting_access_token` → `访问令牌`。如果 Slint 的 `UiStrings` 由 `slint` 节生成，也在那里加 `server-token`（`访问令牌（可选）`）和 `token-error`（`访问令牌无效或缺失，请在设置里检查`）。先看 `localization/README.md` 的“维护资源”一节和 `generate.py`，按它的约定来。

- [ ] **步骤 2：生成并检查**

运行：`python3 localization/generate.py && git status --short`
预期：生成脚本没有报错；改动的文件只有 `catalog.json` 和各平台的生成文件。用 `git diff --stat` 确认没有大面积的无关改动。

- [ ] **步骤 3：提交**

```bash
git add localization apps
git commit -m "[fnos] localization: access token strings"
```

---

### 任务 5：桌面端——保存令牌、传参、处理新状态

**文件：**
- 修改：`apps/desktop/src/config_center/config_center.h`、`config_center.cpp`、`signal_server_settings.h`
- 修改：`apps/desktop/src/gui/runtime/gui_runtime.cpp`、`peer_event_handler.cpp`、`runtime_state.h`（若状态字段在这里）
- 修改：`apps/desktop/src/platform/windows/gui/application/local_host_application.cpp`

- [ ] **步骤 1：ConfigCenter**

`config_center.h` 加：

```cpp
  // 自托管服务器的访问令牌；空表示不带。只允许 base64url 字符和下划线，最长 127。
  int SetAccessToken(const std::string& token);
  std::string GetAccessToken() const;
  static bool ValidAccessToken(const std::string& token);
```

私有成员加 `std::string access_token_ = "";`。

`config_center.cpp`：
- 实现：

```cpp
bool ConfigCenter::ValidAccessToken(const std::string& token) {
  if (token.size() > 127) return false;
  for (unsigned char c : token)
    if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'))
      return false;
  return true;
}

int ConfigCenter::SetAccessToken(const std::string& token) {
  if (!ValidAccessToken(token)) return -1;
  if (StoreValues({{"signal_server_token", token}}) != 0) return -1;
  access_token_ = token;
  return 0;
}

std::string ConfigCenter::GetAccessToken() const { return access_token_; }
```

- 加载配置时，紧挨读 `signal_server_host` 的地方（约第 209 行）读 `signal_server_token`，不合法就当作空。
- 凡是读、写、复制 `signal_server_host` 的地方（约第 357、400、429–463 行，用 `grep -n signal_server_host config_center.cpp` 找全），都同样处理 `signal_server_token`，保证导入导出和 Windows 前后台同步时令牌不丢。

- [ ] **步骤 2：服务器设置的比较要包含令牌**

`signal_server_settings.h` 的 `GetSignalServerSettings` 改成返回 4 个元素：最后加 `self_hosted ? config.GetAccessToken() : std::string()`。然后用 `grep -rn "GetSignalServerSettings" apps libs` 找到所有调用处，让结构化绑定和比较都适配 4 元组（例如 `const auto [_, address, port] = ...` 改成 `const auto [_, address, port, token] = ...`，没用到的变量按项目习惯处理）。这样只改令牌也算“服务器变了”，会触发重连。

- [ ] **步骤 3：传参**

`gui_runtime.cpp` 里拷贝 `params_.signal_server_ip` 的地方（约第 341 行）之后加：

```cpp
  const std::string access_token =
      config_center_->IsSelfHosted() ? config_center_->GetAccessToken() : std::string();
  std::snprintf(params_.access_token, sizeof(params_.access_token), "%s", access_token.c_str());
```

用 `grep -rn "params_.signal_server_ip\|MiniRtcParams" apps/desktop/src` 检查有没有别的地方单独创建 `MiniRtcParams`（例如远程会话每个连接各建一个 peer）。有的话都按同样的方式传令牌。

- [ ] **步骤 4：新状态**

`peer_event_handler.cpp` 里两处状态分支（自身连接，以及 `C-` 开头的远程会话）在 `MiniRtcSignalTlsCertError` 分支后各加：

```cpp
    } else if (MiniRtcSignalStatus::MiniRtcSignalUnauthorized == status) {
      runtime->signal_connected_ = false;   // 远程会话分支里是 props->signal_connected_ = false;
      LOG_WARN("Signaling server rejected the access token");
```

在自身连接的分支里，如果当前运行在无界面模式，再调用 `HeadlessConsole::Instance().SetUnauthorized(true);`（任务 7 实现），连上时（`MiniRtcSignalConnected`）调用 `SetUnauthorized(false)`。无界面相关代码只在 Linux 编译，所以这两处要包在 `#if defined(__linux__) && !defined(__OHOS__)` 里，与文件中已有的写法保持一致。

- [ ] **步骤 5：Windows 后台服务**

`local_host_application.cpp` 第 26 行的 `std::tuple(config.IsSelfHosted(), config.GetSignalServerHost(), ...)`，以及第 311 行附近比较 `message.at("server")` 的地方：前台和后台进程之间同步服务器设置时，要把令牌一起带上并参与比较。消息里新增字段 `token`，读取时用 `message.value("token", "")`，兼容没有这个字段的旧消息。

- [ ] **步骤 6：提交**

```bash
git add apps/desktop/src
git commit -m "[fnos] desktop: store access token, pass it to minirtc, handle unauthorized status"
```

---

### 任务 6：桌面端界面——输入框和状态提示

**文件：**
- 修改：`apps/desktop/src/gui/ui/main_window.slint`
- 修改：`apps/desktop/src/gui/application/gui_application.cpp`
- 修改：`apps/desktop/src/gui/ui/ui_localization.h`（如果 `UiStrings` 在这里赋值）

- [ ] **步骤 1：Slint**

1. 在两处 `in-out property <string> server-port`（第 125 行的 `UiStrings`，以及第 876 行的窗口属性）旁边分别加 `server-token`：`UiStrings` 里加 `in-out property <string> server-token: "Access token (optional)";` 和 `in-out property <string> token-error: "Access token invalid or missing. Check it in settings.";`；窗口里加 `in-out property <string> server-token: "";`。
2. 第 722 行附近 `in property <bool> signal-tls-error` 旁边加 `in property <bool> signal-unauthorized: false;`。
3. 自托管设置对话框（第 3596 行起）：
   - 高度从 `root.self-host-settings-error == "" ? 266px : 322px` 改为 `... ? 330px : 386px`。
   - 在端口输入框（`y: 144px`）之后插入：

```slint
            Text { x: 18px; y: 184px; width: parent.width - 36px; height: 20px; text: UiStrings.server-token; color: #34445a; font-size: 12px; overflow: elide; vertical-alignment: center; }
            RoundedLineEdit {
                x: 18px; y: 208px; width: parent.width - 36px; height: 30px;
                surrounding-background: #f8fafc;
                normal-outline-color: UiSurface.edge;
                text <=> root.server-token; input-type: InputType.password;
            }
```

   - 错误文字的 `y: 186px` 改成 `y: 250px`。
4. 状态栏（第 2283、2292 行）：颜色条件里 `root.signal-tls-error` 的地方加上 `|| root.signal-unauthorized`；文字三元表达式里，在 `root.signal-tls-error ? UiStrings.tls-error` 之前加 `root.signal-unauthorized ? UiStrings.token-error :`。第 2304 行的 `!root.signal-tls-error` 改为 `!root.signal-tls-error && !root.signal-unauthorized`。
5. 如果 `RoundedLineEdit` 没有 `input-type` 属性，就去掉 `input-type: InputType.password;`，改成明文显示。令牌本来在服务端后台就是可见的，明文显示可以接受。

- [ ] **步骤 2：C++ 接线**

`gui_application.cpp`：
- 往界面填服务器地址的两处（第 1836 行 `main->set_server_host(signal_server_ip_self_);` 和第 2272 行）旁边加 `main->set_server_token(UiText(config_center_->GetAccessToken()));`。
- 取消、重置设置界面的地方（`ResetSettingsUi`，以及 `cancel-self-hosted-settings` 的回调）同样恢复令牌。用 `grep -n "set_server_port" gui_application.cpp` 找全所有需要同步的位置。
- `ValidateSelfHostedSettingsFromUi` 里，端口校验之后加：

```cpp
  std::string trimmed = std::string(main->get_server_token());
  trimmed.erase(0, trimmed.find_first_not_of(" \t"));
  trimmed.erase(trimmed.find_last_not_of(" \t") + 1);
  if (!ConfigCenter::ValidAccessToken(trimmed)) {
    main->set_self_host_settings_error(UiText(localization::Literal("访问令牌无效或缺失，请在设置里检查", localization_language_index_)));
    return false;
  }
  main->set_server_token(UiText(trimmed));
```

（首尾空白的裁剪可以改写成文件里已有的 trim 工具函数，有的话优先用。）
- `PersistSettingsFromUi` 里 `SetServerEndpoint(...)` 那个条件中，加上 `|| (has_endpoint && config_center_->SetAccessToken(std::string(main->get_server_token())) != 0)`。保存失败的处理和地址保存失败相同。
- 第 3744 行 `main->set_signal_tls_error(...)` 之后加：

```cpp
    main->set_signal_unauthorized(signal_status_ == MiniRtcSignalStatus::MiniRtcSignalUnauthorized);
```

- 文案赋值（`ui_localization.h` 第 179 行 `strings.set_tls_error(...)` 附近）加 `set_server_token` 和 `set_token_error`，取任务 4 新增的本地化键。

- [ ] **步骤 3：提交**

```bash
git add apps/desktop/src
git commit -m "[fnos] desktop UI: access token field in self-hosted settings, unauthorized status"
```

---

### 任务 7：Linux 无界面模式

**文件：**
- 修改：`apps/desktop/src/platform/linux/headless/headless_settings.cpp`
- 修改：`apps/desktop/src/platform/linux/headless/headless_console.{h,cpp}`

- [ ] **步骤 1：设置项**

`headless_settings.cpp` 的设置表（第 38–48 行）在 `server_port` 之后加：

```cpp
      {"access_token", "console_setting_access_token",
       config.GetAccessToken().empty() ? "none" : config.GetAccessToken().substr(0, 8) + "…",
       "cdt_… / none"},
```

列表里只显示前 8 位。
- 第 59–60 行的 `network` 判断加上 `|| key == "access_token"`，这样改完会重连。
- 在 `server_port` 分支（第 102 行）之后加：

```cpp
  } else if (key == "access_token") {
    const std::string token = input == "none" ? std::string() : input;
    if (!ConfigCenter::ValidAccessToken(token)) return {false, SettingEffect::none, "console_settings_invalid_value"};
    canonical = token.empty() ? "none" : token.substr(0, 8) + "…";
    save = [&config, token] { return config.SetAccessToken(token); };
```

返回结构和失败键名以文件里实际的写法为准（看 `server_port` 分支怎么返回“值无效”）。第 150 行“值没变就不保存”的比较，对 `access_token` 要比较完整令牌，不能比较打码后的值。

- [ ] **步骤 2：状态显示**

`headless_console.h` 加：

```cpp
  void SetUnauthorized(bool value) { unauthorized_ = value; }
```

以及成员 `std::atomic<bool> unauthorized_{false};`、`bool displayed_unauthorized_ = false;`。

`headless_console.cpp`：
- `ShowStatus` 里状态文字改为：`Text(connected ? "console_online" : unauthorized_ ? "console_unauthorized" : "console_offline")`，并记录 `displayed_unauthorized_ = unauthorized_;`。
- `Poll` 里的 `changed` 加上 `|| displayed_unauthorized_ != unauthorized_`。

- [ ] **步骤 3：提交**

```bash
git add apps/desktop/src/platform/linux/headless
git commit -m "[fnos] headless: settings set access_token; status shows token rejected"
```

---

### 任务 8：controller 库、命令行、MCP

**文件：**
- 修改：`libs/controller/include/controller_session.h`、`libs/controller/src/controller_session.cpp`
- 修改：`apps/cli/main.cpp`
- 修改：`apps/mcp/src/common.ts`、`apps/mcp/src/main.ts`、`apps/mcp/src/native.ts`

- [ ] **步骤 1：controller**

`SessionOptions` 加 `std::string access_token;`。`Parameters()` 里 `signal_server_ip` 之后加：

```cpp
  std::snprintf(p.access_token, sizeof(p.access_token), "%s", options_.access_token.c_str());
```

状态处理里 `MiniRtcSignalTlsCertError` 分支之后加：

```cpp
      if (e.code == MiniRtcSignalUnauthorized) {
        Fail("access_token_rejected");
        break;
      }
```

再找出失败原因转成人能读的文字的地方（`grep -rn "tls_certificate_error" apps/cli libs/controller apps/mcp/src`），每处都加上 `access_token_rejected` → “服务器拒绝了访问令牌（无效、已吊销或缺失）”。英文界面用 “The server rejected the access token (invalid, revoked or missing)”。

- [ ] **步骤 2：命令行**

`apps/cli/main.cpp`：
- 解析参数时，`--port` 分支旁边加 `else if (a == "--token") options.access_token = value;`。
- 解析前先读环境变量：`if (const char* t = std::getenv("CROSSDESK_TOKEN")) options.access_token = t;`（命令行参数在后，会覆盖它）。
- 帮助文本（第 1032–1038 行）的三处 `[--server host] [--port 9099]` 后面都加 ` [--token cdt_…]`。在帮助末尾加一句说明：`--token 也可以用环境变量 CROSSDESK_TOKEN 传，避免出现在进程列表里`。
- 令牌格式不合法时（字符集同 `ConfigCenter::ValidAccessToken`）报错并以参数错误的退出码退出，与现有参数错误的处理一致。

- [ ] **步骤 3：MCP**

- `common.ts`：配置 schema（`server`、`port` 所在的对象）加 `token: z.string().max(127).regex(/^[A-Za-z0-9_-]*$/).optional(),`。如果这个 schema 是“每次连接的参数”，而不是持久配置，就找到持久配置的 schema（`main.ts` 第 64 行附近 `config.server` 的来源），加在那里。
- `main.ts`：交互式配置问完服务器之后，追加一问 `访问令牌（自托管服务器需要，没有就直接回车）：`，存进配置。
- `native.ts`：构造函数增加参数 `token: string`（放在 `logs` 之后），`env: { ...nativeEnvironment(), ...(token ? { CROSSDESK_TOKEN: token } : {}) }`；令牌**不要**放进 argv。调用 `new …(binary, server, port, logs, …)` 的地方一并传入配置里的令牌。
- 运行 `cd apps/mcp && npm ci && npm run build && npm test`（以 `package.json` 里实际的脚本名为准）。

- [ ] **步骤 4：提交**

```bash
git add libs/controller apps/cli apps/mcp
git commit -m "[fnos] cli/mcp: access token (--token, CROSSDESK_TOKEN, MCP config)"
```

---

### 任务 9：飞牛 crossdesk-desktop 的令牌

**文件：**
- 修改：`fnos/proxy/desktop.go`、`fnos/proxy/desktop_test.go`
- 修改：`fnos/frontend/desktop-status/`（index.html、app.js）
- 修改：`fnos/crossdesk-desktop/cmd/common.sh`、`launch.sh`、`install_callback`
- 修改：`fnos/crossdesk-desktop/manifest`（版本 `1.7.8-cob.2`）
- 测试：`fnos/scripts/tests/desktop-cmd-test.sh`

- [ ] **步骤 1：写失败的 Go 测试**

在 `desktop_test.go` 加：

```go
func TestDesktopTokenValidation(t *testing.T) {
	base := map[string]string{"CDD_SIZE": "1920x1080", "CDD_SERVER": "custom", "CDD_HOST": "nas.example.com", "CDD_PORT": "9099"}
	good := "cdt_" + strings.Repeat("A", 43)
	for _, tc := range []struct {
		v  string
		ok bool
	}{{"", true}, {good, true}, {"cdt_short", false}, {good + "x", false}, {"cdt_" + strings.Repeat("A", 42) + "?", false}} {
		m := map[string]string{}
		for k, v := range base {
			m[k] = v
		}
		m["CDD_TOKEN"] = tc.v
		err := validateDesktop(m, map[string]string{"CDD_TOKEN": tc.v})
		if (err == nil) != tc.ok {
			t.Errorf("CDD_TOKEN=%q err=%v", tc.v, err)
		}
	}
}
```

校验函数的实际名字和签名以 `desktop.go` 为准（第 60–90 行附近，负责校验 `CDD_HOST`、`CDD_PORT` 的那个函数），测试里的调用也按实际改。

- [ ] **步骤 2：实现**

- `desktopKeys` 加 `"CDD_TOKEN"`。
- 校验里加：

```go
var reDeskToken = regexp.MustCompile(`^(cdt_[A-Za-z0-9_-]{43})?$`)
...
	if !reDeskToken.MatchString(m["CDD_TOKEN"]) {
		return fmt.Errorf("访问令牌格式不对（应为 cdt_ 开头的 47 位字符串）")
	}
```

- 状态接口返回设置时，`CDD_TOKEN` 只给管理员看（非管理员本来就拿不到设置的话，不用额外处理；先看第 126–135 行确认）。
- `common.sh`：`load_settings` 默认值里加 `CDD_TOKEN=""`。
- `install_callback`：默认配置的 printf 末尾加 `CDD_TOKEN=\n`。
- `launch.sh` 第 40–41 行改为：

```bash
if [ "$CDD_SERVER" = custom ]; then
  host="$CDD_HOST"
  # 官方无界面客户端没有令牌设置，把令牌写进地址（minirtc 会原样带进 wss 地址的 query）
  [ -n "$CDD_TOKEN" ] && host="${CDD_HOST}/?token=${CDD_TOKEN}"
  printf 'settings set server_host %s\nsettings set server_port %s\nsettings set self_hosted on\n' "$host" "$CDD_PORT" >&3
```

- 前端 `desktop-status`：在服务器地址和端口输入框后面加“访问令牌”输入框（`id="CDD_TOKEN"`，`autocomplete="off"`，提示文字“在 crossdesk-server 配置页的「访问令牌」里新建后复制过来”），并把它加进 app.js 的字段列表，读写方式和 `CDD_HOST` 相同。

- [ ] **步骤 3：脚本测试**

在 `desktop-cmd-test.sh` 里仿照现有用例加一条：设置 `CDD_SERVER=custom`、`CDD_HOST=nas.example.com`、`CDD_PORT=9099`、`CDD_TOKEN=cdt_<43 个 A>`，断言写给假 crossdesk 的输入里有 `settings set server_host nas.example.com/?token=cdt_AAAA…`；不设令牌时断言是 `settings set server_host nas.example.com`。

- [ ] **步骤 4：运行测试**

运行：`(cd fnos/proxy && PATH=/config/.local/go/bin:$PATH go test ./...) && bash fnos/scripts/tests/desktop-cmd-test.sh && node --check fnos/frontend/desktop-status/app.js`
预期：全部通过。

- [ ] **步骤 5：打包并实测**（Claude 执行）

1. manifest 版本改为 `1.7.8-cob.2`，运行 `bash fnos/scripts/build.sh desktop`（子命令名以 `build.sh` 为准）。
2. 实测方法与服务端计划任务 13 的步骤 5 相同：在 `bookworm-test` 里跑 cob.10 服务端，新建令牌；在桌面 rootfs 里用 `launch.sh` 生成的命令启动官方无界面客户端，确认能上线。

- [ ] **步骤 6：提交**

```bash
git add fnos/proxy fnos/frontend/desktop-status fnos/crossdesk-desktop fnos/scripts/tests/desktop-cmd-test.sh
git commit -m "[fnos] desktop fpk: access token setting (written into server address); 1.7.8-cob.2"
```

---

### 任务 10：CI 编译和真实客户端实测（Claude 执行）

- [ ] **步骤 1：推送 minirtc 的 `cob` 分支到所有远端，并更新子模块指针**

```bash
for r in github_2008 gitea_bird gitea_jdxb gitea_local; do timeout 300 git -C deps/submodules/minirtc push "$r" cob; done
git add deps/submodules/minirtc && git commit -m "[fnos] minirtc: access token and unauthorized status"
```

遵守推送规则（失败最多重试 2 次，最后汇总）。

- [ ] **步骤 2：版本号**

先查桌面端版本号能不能带后缀：`grep -n "desktop_version\|CROSSDESK_VERSION" .github/workflows/build.yml | head` 和 `grep -rn "CROSSDESK_VERSION" xmake.lua | head`。
- 能带后缀：CI 用 `workflow_dispatch` 触发，填 `desktop_version=1.7.8-cob.1`。
- 只接受 `x.y.z`：保持上游版本号，在发布说明里写明对应 cob.1。

把结论写进本计划，然后再继续。

- [ ] **步骤 3：征得用户同意后，把 crossdesk 的 `fnos` 分支推到 `github_2008`，触发 `build.yml` 和 `build-cli.yml`**

用 `curl` 调 GitHub API 查看运行结果（`/repos/mawanglin/crossdesk/actions/runs?branch=fnos`），等 Linux、Windows、macOS 和 CLI 的任务都结束。macOS 任务常因排队被取消，被取消时可以改用 NAS 上的 `mac-build` 虚拟机，这部分放到第三份计划里做。编译失败时下载日志，修好后再推。

- [ ] **步骤 4：用 CI 产物的 Linux deb 实测**

下载 Linux 产物（deb），装进 `/var/tmp/crossdesk-fnos/desktop-amd64/rootfs` 的副本里。服务端用 cob.10，跑在 `bookworm-test` 里，搭法与服务端计划任务 13 的步骤 5 相同。依次确认：

| 操作 | 预期 |
|---|---|
| `settings set access_token <有效令牌>`，自托管指向 127.0.0.1:19099 | `status` 显示在线，有设备 ID；服务端 `token devices` 能看到这台设备 |
| 改成错误令牌 | `status` 显示“令牌被拒”；之后 2 分钟里服务端日志只多 1 次被拒的握手（不再自动重试） |
| 改回有效令牌 | 自动重连并上线 |
| 服务端吊销该令牌 | 客户端掉线，显示“令牌被拒”，不再重试 |
| 官方原版 deb 把令牌写进地址 | 仍能上线（兼容性） |

- [ ] **步骤 5：CLI 实测**

用 CI 产物里的 `crossdesk-cli`：`CROSSDESK_TOKEN=<有效令牌> crossdesk-cli view <上一步那台设备的 ID> --server 127.0.0.1 --port 19099`（参数按 `--help` 调整），确认能进入连接流程。换成错误令牌，确认很快以“服务器拒绝了访问令牌”失败退出。

- [ ] **步骤 6：记录结果**

把实测结果追加到本计划末尾的“实测记录”一节。各平台安装包的整理和发布放在第三份计划里。

---

## 实测记录

- 版本号（任务 10 步骤 2）：`build.yml` 的 `desktop_version` 只接受纯数字（`^v?[0-9]+(\.[0-9]+){1,3}$`），另有补丁号 `patch`。桌面端用 `desktop_version=1.7.8`、`patch=1`，产物版本为 `v1.7.8-1-<日期>`，对应 cob.1。
- 飞牛 crossdesk-desktop 1.7.8-cob.2 已打包。“令牌写进地址”的方式已在服务端计划任务 13 步骤 5 中用官方无界面客户端实测通过；`launch.sh` 拼地址由 `desktop-cmd-test.sh` 覆盖。
- CI（2026-12-03，`fnos` 分支 `1846c8e3`，`desktop_version=1.7.8`、`patch=1`）：Build and Release 全部通过（Linux amd64/arm64、Windows x64、macOS arm64/x64，另有未签名的 Android、iOS）；CLI native builds 五个平台全部通过。fork 的 Actions 需要先在网页上手动启用一次。
- 真实客户端实测（cob.10 服务端跑在 `bookworm-test`，CI 编出的 `crossdesk-linux-amd64-v1.7.8-1-20261203.deb` 以无界面模式运行）：

  | 操作 | 客户端 | 服务端被拒计数（invalid） |
  |---|---|---|
  | `settings set access_token <有效>` | 在线，设备 ID 836628156 | 0 |
  | 改成错误令牌，30 秒后 | 令牌被拒 | 1 |
  | 再过 120 秒 | 令牌被拒 | 1（没有自动重试） |
  | 改回有效令牌 | 在线 | 1 |
  | 服务端吊销该令牌，30 秒后 | 令牌被拒；服务端日志 `Closed 1 connection(s) of revoked access token` | 2 |
  | 吊销后 90 秒 | 令牌被拒 | 2（没有自动重试） |
  | 官方原版客户端，令牌写进地址 | 在线 | — |
  | CLI，`CROSSDESK_TOKEN=<有效>` | 通过信令登录，失败在随便填的密码（`incorrect_password`） | — |
  | CLI，`CROSSDESK_TOKEN=<错误>` | 20 毫秒内以 `access_token_rejected` 退出，提示“The server rejected the access token” | — |

- 泄露检查：服务端日志和 CLI 诊断日志里没有完整令牌。客户端目录里，除了 `config.ini`，公告缓存 `announcement_catalog/*.json` 的 `scope` 也含带令牌的完整地址：minirtc 用 `uri_` 作公告缓存作用域。已改为用不带令牌的地址（minirtc `a011326`）。第二轮 CI（`7f7a78cd`，全部通过）的 Linux 包复查：令牌只在 `config.ini` 里，公告缓存 `scope` 为 `["wss://127.0.0.1:19099","<设备 ID>"]`，服务端日志 0 处。
- CLI 的令牌格式错误提示和帮助说明原为中文，与 CLI 其余英文输出不一致，已改成英文。
