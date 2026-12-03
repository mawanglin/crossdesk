# 服务器访问令牌 + 中继限流（服务端与管理入口）实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** crossdesk-server 在 WebSocket 握手时校验访问令牌，提供令牌管理接口、管理后台页面、飞牛配置页和 `crossdesk-server-ctl` 三个管理入口，并加上中继限流和连接数限制。

**架构：** 服务端改动做成补丁 `fnos/patches/crossdesk-server/0002-access-tokens.patch`。新代码集中在 `src/access/`，包括三个可单测的单元：`AccessGate`（握手判定、失败封禁、拒绝统计）、`AccessTokenStore`（SQLite 和内存缓存）、`TokenApi`（HTTP 接口）。`SignalServer` 只做接线：validate 钩子、吊销断线、定时落库。飞牛配置页和 ctl 都通过 Go 代理里的 `TokenClient`，带本机内部密钥调用服务端接口。

**技术栈：** C++17、websocketpp 0.8.2、SQLite、OpenSSL 3、xmake（在 Debian 12 构建 chroot 里编译）；Go（`fnos/proxy`）；bash（`cmd/*`、ctl、测试脚本）。

**规格：** `fnos/docs/specs/2026-12-03-access-token-design.md`。本计划覆盖规格第 4、5、6 节，以及第 11 节中与服务端相关的测试。minirtc 和客户端另有两份计划：`2026-12-03-access-token-minirtc-desktop.md`、`2026-12-03-access-token-mobile-web.md`。

---

## 执行约定（Codex 实现，Claude 审查）

- 每个任务由 Claude 用 `codex exec` 交给 Codex。工作目录为仓库根 `/workspace/Personal/fnos.fpk.crossdesk/mawanglin.crossdesk`，提示里给出本计划路径和任务编号，并要求“只做该任务，做完不要提交”。
- **需要 sudo 或 chroot 的步骤由 Claude 执行**：C++ 编译和测试（`scripts/server-dev.sh test`）、冒烟测试。Codex 在沙箱里跑不了这些。Go 测试和 `cmd-main-test.sh` 由 Codex 自己跑。
- Claude 审查每个任务的 diff：对照本计划和规格，跑该任务的测试，确认通过后再提交。提交作者为 Cob，提交信息格式为 `[fnos] ...`，不加 Claude 署名。
- 服务端 C++ 的改动都在开发副本 `fnos/.build/srv-dev` 里做（任务 1 建立），**不要直接改 `fnos/upstream/crossdesk-server` 子模块**。每个 C++ 任务完成后执行 `scripts/server-dev.sh export` 更新补丁文件，再提交补丁。

## 与规格的偏差（实现时以此为准，任务 1 一并更新规格）

1. **改动类接口一律用 POST 子路径**，不用 PATCH 和 DELETE。上游 `OnHttp` 按方法分流：非 POST 请求走只读数据库和只读控制器，PATCH/DELETE 会落到只读通道上。新的路径是：`POST /api/admin/tokens/{id}/rename|revoke|restore|delete`。
2. 错误响应为 `{"error":"<英文代码>","message":"<中文说明>"}`，与上游的 `{"error":"<代码>"}` 兼容。
3. `CD_CONN_PER_IP_PER_MIN` 的取值范围是 **20–10000**，因为上游会把小于 20 的值抬到 20。
4. `CD_TURN_DEVICE_QUOTA` 实际按 **TURN 用户名**计数。用户名格式是 `过期时间:设备ID`，同一设备每次领凭据的用户名都不同，所以这项限制的是单份凭据的分配数，不严格等于“每台设备”。配置页的说明文字写“每份中继凭据”。

## 文件结构

| 文件 | 职责 |
|---|---|
| 创建 `fnos/scripts/server-dev.sh` | 建立和导出服务端开发副本；在 chroot 里编译并运行 C++ 测试 |
| 补丁内新增 `src/access/access_gate.{h,cpp}` | 解析握手地址里的 token；判定接受或拒绝；失败封禁；24 小时拒绝统计 |
| 补丁内新增 `src/access/access_token_store.{h,cpp}` | 令牌表和设备表的读写、内存缓存、常量时间查找、延迟落库、在线设备计数 |
| 补丁内新增 `src/access/token_api.{h,cpp}` | `/api/admin/tokens*` 接口：鉴权（管理员会话，或本机内部密钥）、路由、JSON |
| 补丁内新增 `tests/access_gate_test.cpp`、`tests/access_token_store_test.cpp`、`tests/token_api_test.cpp` | 单元测试（沿用上游 `expect` 风格，自带 main） |
| 补丁修改 `xmake.lua` | 新增 `access` 目标和三个测试目标；`server` 依赖 `access` |
| 补丁修改 `src/admin/admin_controller.h` | `AdminHttpRequest` 末尾加 `internal_key` 字段 |
| 补丁修改 `src/signal_server.{h,cpp}` | validate 钩子、令牌绑定、登录时记设备、吊销断线、HTTP 路由、定时落库 |
| 补丁修改 `src/admin/web/{index.html,admin.js}`、`src/admin/admin_controller.cpp` | 管理后台“令牌”页 |
| 修改 `fnos/proxy/settings.go` | 7 个新配置项的默认值和校验；`CD_INTERNAL_KEY` 列为密钥 |
| 创建 `fnos/proxy/tokens.go` | `TokenClient`（带内部密钥访问本机接口）、`crossdesk-fnos-proxy token` 子命令 |
| 修改 `fnos/proxy/api.go`、`router.go`、`main.go` | 配置页的 `/config/api/tokens*` 转发；反向代理删除外来的内部密钥请求头；注册子命令 |
| 修改 `fnos/frontend/server-config/{index.html,app.js,style.css}` | “访问令牌”栏、限流设置、警告条 |
| 修改 `fnos/crossdesk-server/cmd/{common.sh,main}` | 新配置项、补全内部密钥、把环境变量交给服务端、coturn 限流参数、`ulimit` |
| 修改 `fnos/linux/crossdesk-server-ctl`、`fnos/linux/README.md` | `token` 子命令、新的 `set` 键、`init` 自动建令牌、`info` 警告 |
| 修改 `fnos/scripts/tests/cmd-main-test.sh`、`linux-server-smoke.sh` | 新增测试用例 |
| 修改 `fnos/crossdesk-server/manifest` | 版本号 `1.7.8-cob.10` |

---

### 任务 1：服务端开发副本脚本，更新规格偏差

**文件：**
- 创建：`fnos/scripts/server-dev.sh`
- 修改：`fnos/docs/specs/2026-12-03-access-token-design.md`（第 4.5、5 节按上面的“偏差”改写）

- [ ] **步骤 1：编写脚本**

```bash
#!/bin/bash
# 服务端补丁开发副本。
#   server-dev.sh init        用子模块源码 + 现有补丁（除 0002）建 fnos/.build/srv-dev（git 仓库，基线提交 base），再打上 0002（如有）
#   server-dev.sh export      把 srv-dev 相对 base 的改动导出为 patches/crossdesk-server/0002-access-tokens.patch
#   server-dev.sh test [目标…] 在 Debian 12 构建 chroot 里编译并运行测试目标（默认三个 access 测试）
#   server-dev.sh build       在 chroot 里编译 crossdesk_server（只验证能编过）
# shellcheck source=lib/common.sh
# shellcheck source-path=SCRIPTDIR
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
DEV="${BUILD_DIR}/srv-dev"
PATCH="${FNOS_DIR}/patches/crossdesk-server/0002-access-tokens.patch"
TESTS_DEFAULT=(access_gate_test access_token_store_test token_api_test)

case "${1:-}" in
  init)
    [ -e "$DEV" ] && die "${DEV} 已存在；确认没有未导出的改动后先手动删除"
    mkdir -p "$BUILD_DIR"
    cp -a "${FNOS_DIR}/upstream/crossdesk-server" "$DEV"
    find "$DEV" -name .git -prune -exec rm -rf {} +
    for p in "${FNOS_DIR}"/patches/crossdesk-server/*.patch; do
      [ "$p" = "$PATCH" ] && continue
      patch -d "$DEV" -p1 --forward --batch < "$p" || die "补丁打不上：$(basename "$p")"
    done
    git -C "$DEV" init -q && git -C "$DEV" add -A && git -C "$DEV" -c user.name=Cob -c user.email=Cob@88.com commit -qm base
    git -C "$DEV" tag base
    [ -f "$PATCH" ] && { patch -d "$DEV" -p1 --forward --batch < "$PATCH" || die "0002 打不上"; }
    log "开发副本就绪：${DEV}" ;;
  export)
    [ -d "$DEV/.git" ] || die "先运行 init"
    git -C "$DEV" add -A
    git -C "$DEV" diff --cached --binary base -- . ':(exclude)build' ':(exclude).xmake' > "$PATCH"
    git -C "$DEV" reset -q
    log "已导出 $(basename "$PATCH")（$(wc -l < "$PATCH") 行）" ;;
  test)
    shift; targets=("$@"); [ ${#targets[@]} -eq 0 ] && targets=("${TESTS_DEFAULT[@]}")
    cmd="cd /build/srv-dev && xmake f -m release -y >/dev/null"
    for t in "${targets[@]}"; do cmd+=" && xmake build -y ${t} && xmake run ${t} && echo PASS:${t}"; done
    chroot_run "$cmd" ;;
  build)
    chroot_run "cd /build/srv-dev && xmake f -m release -y >/dev/null && xmake build -y crossdesk_server" ;;
  *) die "用法：server-dev.sh init | export | test [目标…] | build" ;;
esac
```

- [ ] **步骤 2：确认 chroot 里能看到 `/build/srv-dev`**

运行：`grep -n "chroot_run\|/build" fnos/scripts/lib/common.sh | head`
预期：`chroot_run` 把 `${BUILD_DIR}` 绑定到 chroot 的 `/build`（`build-server-bin.sh` 也是用 `/build/$(basename "$SRC")`）。如果不是，按实际挂载点修改脚本里的 `/build/srv-dev`。

- [ ] **步骤 3：建立副本并验证**（Claude 执行）

运行：`chmod +x fnos/scripts/server-dev.sh && fnos/scripts/server-dev.sh init && fnos/scripts/server-dev.sh build`
预期：最后输出 `build ok!`。

- [ ] **步骤 4：把偏差写进规格**

在规格第 4.5 节把接口表改成下面这样，并在表后加一句“改动类接口只用 POST：上游按方法把非 POST 请求分到只读数据库”：

| 方法 | 路径 | 作用 |
|---|---|---|
| GET | `/api/admin/tokens` | 列表和最近 24 小时的拒绝统计 |
| POST | `/api/admin/tokens` `{name}` | 新建 |
| POST | `/api/admin/tokens/{id}/rename` `{name}` | 改名 |
| POST | `/api/admin/tokens/{id}/revoke` | 吊销并断开在线连接 |
| POST | `/api/admin/tokens/{id}/restore` | 恢复 |
| POST | `/api/admin/tokens/{id}/delete` | 删除并断开在线连接 |
| GET | `/api/admin/tokens/{id}/devices` | 该令牌登录过的设备 |

错误格式改为 `{"error":"<代码>","message":"<中文说明>"}`。第 5 节把 `CD_CONN_PER_IP_PER_MIN` 的范围改成 20–10000；`CD_TURN_DEVICE_QUOTA` 的含义改为“每份中继凭据（用户名 = 过期时间:设备 ID）同时占用的分配数”。

- [ ] **步骤 5：提交**

```bash
git add fnos/scripts/server-dev.sh fnos/docs/specs/2026-12-03-access-token-design.md
git commit -m "[fnos] server-dev.sh for patch development; spec: POST-only token API, limits"
```

---

### 任务 2：AccessGate（握手判定、封禁、统计）

**文件（都在 `fnos/.build/srv-dev` 里）：**
- 创建：`src/access/access_gate.h`、`src/access/access_gate.cpp`
- 创建：`tests/access_gate_test.cpp`
- 修改：`xmake.lua`

- [ ] **步骤 1：在 `xmake.lua` 加目标**

在 `target("negotiation")` 前插入：

```lua
target("access")
    set_kind("object")
    add_deps("log")
    add_files("src/access/*.cpp")
    add_includedirs("src/access", {public = true})
    add_includedirs("src", "src/admin", "src/log")
```

在 `target("server")` 的 `add_deps(...)` 里加上 `"access"`。文件末尾加：

```lua
target("access_gate_test")
    set_kind("binary")
    set_default(false)
    add_deps("access")
    add_files("tests/access_gate_test.cpp")
    add_includedirs("src/access", "src/log")
```

- [ ] **步骤 2：写头文件**

```cpp
// src/access/access_gate.h
#ifndef _ACCESS_GATE_H_
#define _ACCESS_GATE_H_

#include <array>
#include <chrono>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <string>

struct AccessDecision {
  enum Kind { kAccept, kMissing, kInvalid, kBanned };
  Kind kind = kAccept;
  uint64_t token_id = 0;  // 0：没有绑定令牌（开关打开时放行的无令牌连接）
};

struct AccessRejectStats {
  uint64_t missing = 0, invalid = 0, banned = 0;
};

// 只在网络线程调用 Check；Stats 可在任意线程调用。
class AccessGate {
 public:
  using Clock = std::chrono::steady_clock;
  // 返回有效（未吊销）令牌的 id；无效返回 nullopt。
  using Lookup = std::function<std::optional<uint64_t>(const std::string&)>;

  AccessGate(Lookup lookup, bool allow_tokenless, int max_failures = 30,
             std::chrono::seconds window = std::chrono::minutes(10),
             std::chrono::seconds ban = std::chrono::minutes(10));

  // resource 是握手请求的 resource（路径 + 可选 ?query）
  AccessDecision Check(const std::string& resource, const std::string& source_ip,
                       Clock::time_point now);
  AccessRejectStats Stats(Clock::time_point now) const;
  bool AllowTokenless() const { return allow_tokenless_; }

  // 取 query 里的 token 参数（会做 %XX 解码）。没有或为空返回 nullopt；
  // 出现多次时 *duplicate = true，并返回 nullopt。
  static std::optional<std::string> ExtractToken(const std::string& resource,
                                                 bool* duplicate);

 private:
  struct Failures {
    int count = 0;
    Clock::time_point window_start{};
    Clock::time_point banned_until{};
  };
  struct Bucket {
    int64_t hour = -1;
    AccessRejectStats stats;
  };
  void Reject(AccessDecision::Kind kind, const std::string& ip,
              Clock::time_point now);
  void Count(AccessDecision::Kind kind, Clock::time_point now);

  Lookup lookup_;
  bool allow_tokenless_;
  int max_failures_;
  std::chrono::seconds window_, ban_;
  std::map<std::string, Failures> failures_;  // 只在网络线程访问
  mutable std::mutex stats_mutex_;
  std::array<Bucket, 24> buckets_{};
};

#endif
```

- [ ] **步骤 3：写失败的测试**

```cpp
// tests/access_gate_test.cpp
#include "access_gate.h"

#include <iostream>
#include <string>

int main() {
  int failures = 0;
  auto expect = [&failures](bool ok, const std::string& what) {
    if (!ok) { std::cerr << "FAIL: " << what << std::endl; ++failures; }
  };
  using K = AccessDecision;
  auto lookup = [](const std::string& t) -> std::optional<uint64_t> {
    if (t == "cdt_good") return 7;
    return std::nullopt;
  };
  const auto t0 = AccessGate::Clock::now();

  bool dup = false;
  expect(AccessGate::ExtractToken("/?token=cdt_good", &dup) == std::string("cdt_good"), "plain token");
  expect(AccessGate::ExtractToken("/x?a=1&token=cdt%5Fgood&b=2", &dup) == std::string("cdt_good"), "decoded among params");
  expect(!AccessGate::ExtractToken("/", &dup) && !dup, "no query");
  expect(!AccessGate::ExtractToken("/?token=", &dup) && !dup, "empty value is missing");
  expect(!AccessGate::ExtractToken("/?token=a&token=b", &dup) && dup, "duplicate");
  expect(!AccessGate::ExtractToken("/?xtoken=a", &dup) && !dup, "other key");

  {  // 开关关闭
    AccessGate gate(lookup, false);
    auto d = gate.Check("/?token=cdt_good", "1.1.1.1", t0);
    expect(d.kind == K::kAccept && d.token_id == 7, "valid accepted");
    expect(gate.Check("/", "1.1.1.1", t0).kind == K::kMissing, "missing rejected when off");
    expect(gate.Check("/?token=bad", "1.1.1.1", t0).kind == K::kInvalid, "invalid rejected");
    expect(gate.Check("/?token=a&token=b", "1.1.1.1", t0).kind == K::kInvalid, "duplicate invalid");
  }
  {  // 开关打开
    AccessGate gate(lookup, true);
    auto d = gate.Check("/", "1.1.1.1", t0);
    expect(d.kind == K::kAccept && d.token_id == 0, "missing accepted when on");
    expect(gate.Check("/?token=bad", "1.1.1.1", t0).kind == K::kInvalid, "invalid still rejected when on");
  }
  {  // 封禁：10 分钟内失败 3 次封 10 分钟（测试用小阈值）
    AccessGate gate(lookup, false, 3, std::chrono::minutes(10), std::chrono::minutes(10));
    for (int i = 0; i < 3; ++i) gate.Check("/?token=bad", "2.2.2.2", t0);
    expect(gate.Check("/?token=cdt_good", "2.2.2.2", t0 + std::chrono::seconds(1)).kind == K::kBanned,
           "banned even with valid token");
    expect(gate.Check("/?token=cdt_good", "3.3.3.3", t0).kind == K::kAccept, "other ip unaffected");
    expect(gate.Check("/?token=cdt_good", "2.2.2.2", t0 + std::chrono::minutes(11)).kind == K::kAccept,
           "ban expires");
    // 窗口过期后计数重置
    AccessGate g2(lookup, false, 3);
    g2.Check("/?token=bad", "4.4.4.4", t0);
    g2.Check("/?token=bad", "4.4.4.4", t0);
    g2.Check("/?token=bad", "4.4.4.4", t0 + std::chrono::minutes(11));
    expect(g2.Check("/?token=cdt_good", "4.4.4.4", t0 + std::chrono::minutes(11)).kind == K::kAccept,
           "window resets count");
  }
  {  // 统计
    AccessGate gate(lookup, false, 100);
    gate.Check("/", "5.5.5.5", t0);
    gate.Check("/?token=bad", "5.5.5.5", t0);
    gate.Check("/?token=bad", "5.5.5.5", t0 + std::chrono::hours(2));
    auto s = gate.Stats(t0 + std::chrono::hours(2));
    expect(s.missing == 1 && s.invalid == 2 && s.banned == 0, "stats within 24h");
    s = gate.Stats(t0 + std::chrono::hours(25));
    expect(s.missing == 0 && s.invalid == 1, "stats drop buckets older than 24h");
  }

  if (failures) { std::cerr << failures << " failure(s)" << std::endl; return 1; }
  return 0;
}
```

- [ ] **步骤 4：运行测试确认失败**（Claude 执行）

运行：`fnos/scripts/server-dev.sh test access_gate_test`
预期：编译失败，报 `access_gate.cpp` 不存在，或者链接时找不到 `AccessGate::Check`。

- [ ] **步骤 5：实现**

```cpp
// src/access/access_gate.cpp
#include "access_gate.h"

#include <cctype>
#include <vector>

#include "log.h"

namespace {
int Hex(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}
std::string Decode(const std::string& in) {
  std::string out;
  for (size_t i = 0; i < in.size(); ++i) {
    if (in[i] == '%' && i + 2 < in.size() && Hex(in[i + 1]) >= 0 && Hex(in[i + 2]) >= 0) {
      out.push_back(static_cast<char>(Hex(in[i + 1]) * 16 + Hex(in[i + 2])));
      i += 2;
    } else if (in[i] == '+') {
      out.push_back(' ');
    } else {
      out.push_back(in[i]);
    }
  }
  return out;
}
constexpr size_t kMaxTrackedSources = 10000;
}  // namespace

AccessGate::AccessGate(Lookup lookup, bool allow_tokenless, int max_failures,
                       std::chrono::seconds window, std::chrono::seconds ban)
    : lookup_(std::move(lookup)), allow_tokenless_(allow_tokenless),
      max_failures_(max_failures), window_(window), ban_(ban) {}

std::optional<std::string> AccessGate::ExtractToken(const std::string& resource,
                                                    bool* duplicate) {
  *duplicate = false;
  const auto q = resource.find('?');
  if (q == std::string::npos) return std::nullopt;
  std::optional<std::string> found;
  size_t start = q + 1;
  while (start <= resource.size()) {
    size_t end = resource.find('&', start);
    if (end == std::string::npos) end = resource.size();
    const auto pair = resource.substr(start, end - start);
    const auto eq = pair.find('=');
    if (eq != std::string::npos && pair.substr(0, eq) == "token") {
      if (found) { *duplicate = true; return std::nullopt; }
      found = Decode(pair.substr(eq + 1));
    }
    start = end + 1;
  }
  if (found && found->empty()) return std::nullopt;
  return found;
}

void AccessGate::Count(AccessDecision::Kind kind, Clock::time_point now) {
  const int64_t hour =
      std::chrono::duration_cast<std::chrono::hours>(now.time_since_epoch()).count();
  std::lock_guard<std::mutex> lock(stats_mutex_);
  auto& b = buckets_[static_cast<size_t>(hour % 24)];
  if (b.hour != hour) { b.hour = hour; b.stats = {}; }
  if (kind == AccessDecision::kMissing) ++b.stats.missing;
  else if (kind == AccessDecision::kInvalid) ++b.stats.invalid;
  else if (kind == AccessDecision::kBanned) ++b.stats.banned;
}

AccessRejectStats AccessGate::Stats(Clock::time_point now) const {
  const int64_t hour =
      std::chrono::duration_cast<std::chrono::hours>(now.time_since_epoch()).count();
  AccessRejectStats total;
  std::lock_guard<std::mutex> lock(stats_mutex_);
  for (const auto& b : buckets_) {
    if (b.hour < 0 || hour - b.hour >= 24) continue;
    total.missing += b.stats.missing;
    total.invalid += b.stats.invalid;
    total.banned += b.stats.banned;
  }
  return total;
}

void AccessGate::Reject(AccessDecision::Kind kind, const std::string& ip,
                        Clock::time_point now) {
  Count(kind, now);
  if (kind == AccessDecision::kBanned) return;
  if (failures_.size() >= kMaxTrackedSources) {
    for (auto it = failures_.begin(); it != failures_.end();) {
      if (now >= it->second.banned_until && now - it->second.window_start >= window_)
        it = failures_.erase(it);
      else
        ++it;
    }
    if (failures_.size() >= kMaxTrackedSources) return;
  }
  auto& f = failures_[ip];
  if (f.count == 0 || now - f.window_start >= window_) { f.count = 0; f.window_start = now; }
  if (++f.count >= max_failures_) {
    f.banned_until = now + ban_;
    f.count = 0;
    LOG_WARN("Access token failures from {} reached {}; blocked for {}s", ip,
             max_failures_, ban_.count());
  }
}

AccessDecision AccessGate::Check(const std::string& resource,
                                 const std::string& source_ip,
                                 Clock::time_point now) {
  AccessDecision d;
  auto it = failures_.find(source_ip);
  if (it != failures_.end() && now < it->second.banned_until) {
    d.kind = AccessDecision::kBanned;
    Reject(d.kind, source_ip, now);
    return d;
  }
  bool duplicate = false;
  const auto token = ExtractToken(resource, &duplicate);
  if (duplicate) {
    d.kind = AccessDecision::kInvalid;
  } else if (!token) {
    if (allow_tokenless_) return d;  // kAccept，token_id = 0
    d.kind = AccessDecision::kMissing;
  } else if (auto id = lookup_(*token)) {
    d.token_id = *id;
    return d;
  } else {
    d.kind = AccessDecision::kInvalid;
  }
  Reject(d.kind, source_ip, now);
  return d;
}
```

说明：上游日志头文件是 `src/log/log.h`，`access` 目标已经把 `src/log` 加进 includedirs；如果宏名不是 `LOG_WARN`，以 `src/log/log.h` 为准。

- [ ] **步骤 6：运行测试确认通过**（Claude 执行）

运行：`fnos/scripts/server-dev.sh test access_gate_test`
预期：输出 `PASS:access_gate_test`。

- [ ] **步骤 7：导出补丁并提交**

```bash
fnos/scripts/server-dev.sh export
git add fnos/patches/crossdesk-server/0002-access-tokens.patch
git commit -m "[fnos] server: AccessGate (token check, failure ban, reject stats)"
```

---

### 任务 3：AccessTokenStore（SQLite 和内存缓存）

**文件（`fnos/.build/srv-dev` 内）：**
- 创建：`src/access/access_token_store.h`、`src/access/access_token_store.cpp`
- 创建：`tests/access_token_store_test.cpp`
- 修改：`xmake.lua`

- [ ] **步骤 1：加测试目标**

```lua
target("access_token_store_test")
    set_kind("binary")
    set_default(false)
    add_deps("access")
    add_files("tests/access_token_store_test.cpp")
    add_includedirs("src/access", "src/log")
```

- [ ] **步骤 2：写头文件**

```cpp
// src/access/access_token_store.h
#ifndef _ACCESS_TOKEN_STORE_H_
#define _ACCESS_TOKEN_STORE_H_

#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

struct sqlite3;

struct AccessToken {
  uint64_t id = 0;
  std::string name, token;
  int64_t created_at = 0, last_used_at = 0, revoked_at = 0;  // revoked_at 为 0 表示有效
  std::string last_used_ip;
  size_t device_count = 0;
};

struct AccessTokenDevice {
  std::string device_id;
  int64_t first_seen_at = 0, last_seen_at = 0;
  bool online = false;
};

class AccessTokenError : public std::runtime_error {
 public:
  AccessTokenError(int status, std::string code, const std::string& message)
      : std::runtime_error(message), status(status), code(std::move(code)) {}
  int status;        // HTTP 状态：400、404、409
  std::string code;  // invalid_name、not_found、name_taken
};

// 线程安全。Lookup / RecordUse / RecordDevice / SetOffline 只动内存，可在网络线程调用；
// 其余方法会读写数据库，只在工作线程调用。
class AccessTokenStore {
 public:
  using Now = std::function<int64_t()>;  // Unix 秒
  explicit AccessTokenStore(const std::string& db_path, Now now = nullptr);
  ~AccessTokenStore();
  AccessTokenStore(const AccessTokenStore&) = delete;
  AccessTokenStore& operator=(const AccessTokenStore&) = delete;

  std::vector<AccessToken> List();
  AccessToken Create(const std::string& name);
  AccessToken Rename(uint64_t id, const std::string& name);
  AccessToken SetRevoked(uint64_t id, bool revoked);
  void Delete(uint64_t id);
  std::vector<AccessTokenDevice> Devices(uint64_t id);

  std::optional<uint64_t> Lookup(const std::string& token) const;
  std::string Label(uint64_t id) const;  // “名称(cdt_xxxx…)”，用于日志
  size_t ActiveCount() const;
  void RecordUse(uint64_t id, const std::string& ip);
  void RecordDevice(uint64_t id, const std::string& device_id);
  void SetOffline(uint64_t id, const std::string& device_id);
  // 把内存里的最后使用时间和设备记录写库；force=false 时距上次写库不足 60 秒就跳过。
  void Flush(bool force = false);

  static std::string Generate();                       // cdt_ + 43 位 base64url
  static std::string Mask(const std::string& token);   // cdt_xxxx…
  static bool ValidName(const std::string& name);      // 1–64 字节，不含控制字符，首尾非空白

 private:
  struct Cached { uint64_t id; std::string token, name; };
  void LoadCache();                  // 调用方持有 mutex_
  AccessToken Get(uint64_t id);      // 调用方持有 mutex_
  void Exec(const char* sql);
  sqlite3* db_ = nullptr;
  Now now_;
  mutable std::mutex mutex_;
  std::map<std::string, Cached> by_hash_;  // sha256(hex) → 有效令牌
  std::map<uint64_t, std::string> labels_;
  std::map<uint64_t, std::pair<int64_t, std::string>> pending_use_;
  std::map<std::pair<uint64_t, std::string>, int64_t> pending_devices_;
  std::map<std::pair<uint64_t, std::string>, int> online_;
  int64_t last_flush_ = 0;
};

#endif
```

- [ ] **步骤 3：写失败的测试**

```cpp
// tests/access_token_store_test.cpp
#include "access_token_store.h"

#include <cstdio>
#include <iostream>
#include <string>
#include <unistd.h>

int main() {
  int failures = 0;
  auto expect = [&failures](bool ok, const std::string& what) {
    if (!ok) { std::cerr << "FAIL: " << what << std::endl; ++failures; }
  };
  char tmpl[] = "/tmp/access-token-test-XXXXXX";
  const std::string dir = mkdtemp(tmpl);
  const std::string db = dir + "/t.db";
  int64_t clock = 1000;
  auto now = [&clock] { return clock; };

  const auto g = AccessTokenStore::Generate();
  expect(g.size() == 47 && g.rfind("cdt_", 0) == 0, "generated format");
  expect(g.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_", 4) == std::string::npos,
         "base64url alphabet");
  expect(AccessTokenStore::Mask(g) == g.substr(0, 8) + "…", "mask");
  expect(!AccessTokenStore::ValidName("") && !AccessTokenStore::ValidName(" a") &&
         !AccessTokenStore::ValidName(std::string(65, 'a')) && AccessTokenStore::ValidName("Cob 的手机"),
         "name rules");

  uint64_t id = 0;
  std::string token;
  {
    AccessTokenStore s(db, now);
    auto t = s.Create("Cob 电脑");
    id = t.id; token = t.token;
    expect(t.revoked_at == 0 && t.created_at == 1000, "created");
    try { s.Create("Cob 电脑"); expect(false, "duplicate name must throw"); }
    catch (const AccessTokenError& e) { expect(e.status == 409, "duplicate is 409"); }
    try { s.Rename(999, "x"); expect(false, "rename missing must throw"); }
    catch (const AccessTokenError& e) { expect(e.status == 404, "missing is 404"); }
    expect(s.Lookup(token) == id, "lookup valid");
    expect(!s.Lookup(token + "x") && !s.Lookup(""), "lookup invalid");
    expect(s.ActiveCount() == 1, "active count");

    s.RecordUse(id, "1.2.3.4");
    s.RecordDevice(id, "123456789");
    s.Flush(false);  // 距上次写库不足 60 秒，仍要写：首次 Flush 时 last_flush_ 为 0
    clock = 1010;
    auto devs = s.Devices(id);
    expect(devs.size() == 1 && devs[0].device_id == "123456789" && devs[0].online, "device online");
    s.SetOffline(id, "123456789");
    expect(!s.Devices(id)[0].online, "device offline");

    s.SetRevoked(id, true);
    expect(!s.Lookup(token), "revoked not found");
    expect(s.ActiveCount() == 0, "active count after revoke");
    s.SetRevoked(id, false);
    expect(s.Lookup(token) == id, "restored");
    s.Rename(id, "Cob 笔记本");
    expect(s.Label(id) == "Cob 笔记本(" + token.substr(0, 8) + "…)", "label");
  }
  {  // 重新打开：数据持久化
    AccessTokenStore s(db, now);
    auto list = s.List();
    expect(list.size() == 1 && list[0].name == "Cob 笔记本" && list[0].token == token, "persisted");
    expect(list[0].last_used_ip == "1.2.3.4" && list[0].last_used_at == 1000, "last use persisted");
    expect(list[0].device_count == 1, "device count");
    expect(s.Lookup(token) == id, "cache loaded");
    s.Delete(id);
    expect(s.List().empty() && !s.Lookup(token) && s.Devices(id).empty(), "deleted with devices");
  }
  std::remove((db + "-wal").c_str()); std::remove((db + "-shm").c_str());
  std::remove(db.c_str()); rmdir(dir.c_str());
  if (failures) { std::cerr << failures << " failure(s)" << std::endl; return 1; }
  return 0;
}
```

注意：`Devices(id)` 必须先把内存里未落库的设备记录一起算上（或在内部先 `Flush(true)`），否则测试里 `Flush(false)` 之后再改的数据看不到。实现里统一做法：`Devices()`、`List()` 开头调用 `Flush(true)`。

- [ ] **步骤 4：运行测试确认失败**（Claude 执行）

运行：`fnos/scripts/server-dev.sh test access_token_store_test`
预期：编译或链接失败（实现还不存在）。

- [ ] **步骤 5：实现**

```cpp
// src/access/access_token_store.cpp
#include "access_token_store.h"

#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <openssl/sha.h>
#include <sqlite3.h>

#include <chrono>
#include <cstdio>

namespace {
int64_t UnixNow() {
  return std::chrono::duration_cast<std::chrono::seconds>(
             std::chrono::system_clock::now().time_since_epoch()).count();
}
std::string Sha256Hex(const std::string& s) {
  unsigned char d[SHA256_DIGEST_LENGTH];
  SHA256(reinterpret_cast<const unsigned char*>(s.data()), s.size(), d);
  static const char* hex = "0123456789abcdef";
  std::string out;
  for (unsigned char c : d) { out.push_back(hex[c >> 4]); out.push_back(hex[c & 15]); }
  return out;
}
struct Stmt {
  sqlite3_stmt* s = nullptr;
  Stmt(sqlite3* db, const char* sql) {
    if (sqlite3_prepare_v2(db, sql, -1, &s, nullptr) != SQLITE_OK)
      throw std::runtime_error(std::string("sqlite prepare: ") + sqlite3_errmsg(db));
  }
  ~Stmt() { sqlite3_finalize(s); }
  Stmt& Bind(int i, int64_t v) { sqlite3_bind_int64(s, i, v); return *this; }
  Stmt& Bind(int i, const std::string& v) { sqlite3_bind_text(s, i, v.c_str(), -1, SQLITE_TRANSIENT); return *this; }
  bool Step() {
    int rc = sqlite3_step(s);
    if (rc == SQLITE_ROW) return true;
    if (rc == SQLITE_DONE) return false;
    throw std::runtime_error(std::string("sqlite step: ") + sqlite3_errmsg(sqlite3_db_handle(s)));
  }
  int64_t Int(int i) { return sqlite3_column_int64(s, i); }
  std::string Text(int i) { auto p = sqlite3_column_text(s, i); return p ? reinterpret_cast<const char*>(p) : ""; }
};
const AccessTokenError kNotFound(404, "not_found", "令牌不存在");
}  // namespace

AccessTokenStore::AccessTokenStore(const std::string& db_path, Now now)
    : now_(now ? std::move(now) : Now(UnixNow)) {
  if (sqlite3_open_v2(db_path.c_str(), &db_, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nullptr) != SQLITE_OK)
    throw std::runtime_error("open access token db failed");
  sqlite3_busy_timeout(db_, 1000);
  Exec("PRAGMA journal_mode=WAL;");
  Exec("CREATE TABLE IF NOT EXISTS access_tokens ("
       "id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, token TEXT NOT NULL, "
       "token_sha256 TEXT NOT NULL UNIQUE, created_at INTEGER NOT NULL, "
       "last_used_at INTEGER NOT NULL DEFAULT 0, last_used_ip TEXT NOT NULL DEFAULT '', "
       "revoked_at INTEGER NOT NULL DEFAULT 0);");
  Exec("CREATE TABLE IF NOT EXISTS access_token_devices ("
       "token_id INTEGER NOT NULL, device_id TEXT NOT NULL, first_seen_at INTEGER NOT NULL, "
       "last_seen_at INTEGER NOT NULL, PRIMARY KEY (token_id, device_id));");
  std::lock_guard<std::mutex> lock(mutex_);
  LoadCache();
}

AccessTokenStore::~AccessTokenStore() {
  try { Flush(true); } catch (...) {}
  sqlite3_close(db_);
}

void AccessTokenStore::Exec(const char* sql) {
  char* err = nullptr;
  if (sqlite3_exec(db_, sql, nullptr, nullptr, &err) != SQLITE_OK) {
    std::string m = err ? err : "unknown";
    sqlite3_free(err);
    throw std::runtime_error("sqlite: " + m);
  }
}

void AccessTokenStore::LoadCache() {
  by_hash_.clear(); labels_.clear();
  Stmt q(db_, "SELECT id, name, token, token_sha256, revoked_at FROM access_tokens");
  while (q.Step()) {
    const uint64_t id = static_cast<uint64_t>(q.Int(0));
    labels_[id] = q.Text(1) + "(" + Mask(q.Text(2)) + ")";
    if (q.Int(4) == 0) by_hash_[q.Text(3)] = {id, q.Text(2), q.Text(1)};
  }
}

std::string AccessTokenStore::Generate() {
  unsigned char raw[32];
  if (RAND_bytes(raw, sizeof raw) != 1) throw std::runtime_error("RAND_bytes failed");
  unsigned char b64[48];
  const int n = EVP_EncodeBlock(b64, raw, sizeof raw);  // 44 字符，末尾一个 '='
  std::string s(reinterpret_cast<char*>(b64), static_cast<size_t>(n));
  while (!s.empty() && s.back() == '=') s.pop_back();
  for (auto& c : s) { if (c == '+') c = '-'; else if (c == '/') c = '_'; }
  return "cdt_" + s;
}

std::string AccessTokenStore::Mask(const std::string& token) {
  return token.substr(0, 8) + "…";
}

bool AccessTokenStore::ValidName(const std::string& name) {
  if (name.empty() || name.size() > 64) return false;
  if (name.front() == ' ' || name.back() == ' ') return false;
  for (unsigned char c : name) if (c < 0x20 || c == 0x7f) return false;
  return true;
}

std::optional<uint64_t> AccessTokenStore::Lookup(const std::string& token) const {
  if (token.size() != 47) return std::nullopt;
  const auto h = Sha256Hex(token);
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = by_hash_.find(h);
  if (it == by_hash_.end()) return std::nullopt;
  if (CRYPTO_memcmp(it->second.token.data(), token.data(), token.size()) != 0) return std::nullopt;
  return it->second.id;
}

std::string AccessTokenStore::Label(uint64_t id) const {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = labels_.find(id);
  return it == labels_.end() ? "#" + std::to_string(id) : it->second;
}

size_t AccessTokenStore::ActiveCount() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return by_hash_.size();
}

void AccessTokenStore::RecordUse(uint64_t id, const std::string& ip) {
  std::lock_guard<std::mutex> lock(mutex_);
  pending_use_[id] = {now_(), ip};
}

void AccessTokenStore::RecordDevice(uint64_t id, const std::string& device_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  pending_devices_[{id, device_id}] = now_();
  ++online_[{id, device_id}];
}

void AccessTokenStore::SetOffline(uint64_t id, const std::string& device_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = online_.find({id, device_id});
  if (it != online_.end() && --it->second <= 0) online_.erase(it);
}

void AccessTokenStore::Flush(bool force) {
  std::lock_guard<std::mutex> lock(mutex_);
  const auto t = now_();
  if (!force && last_flush_ != 0 && t - last_flush_ < 60) return;
  last_flush_ = t;
  if (pending_use_.empty() && pending_devices_.empty()) return;
  Exec("BEGIN");
  try {
    for (const auto& [id, use] : pending_use_) {
      Stmt(db_, "UPDATE access_tokens SET last_used_at=?1, last_used_ip=?2 WHERE id=?3")
          .Bind(1, use.first).Bind(2, use.second).Bind(3, static_cast<int64_t>(id)).Step();
    }
    for (const auto& [key, seen] : pending_devices_) {
      Stmt(db_, "INSERT INTO access_token_devices(token_id, device_id, first_seen_at, last_seen_at) "
                "SELECT ?1, ?2, ?3, ?3 WHERE EXISTS (SELECT 1 FROM access_tokens WHERE id=?1) "
                "ON CONFLICT(token_id, device_id) DO UPDATE SET last_seen_at=excluded.last_seen_at")
          .Bind(1, static_cast<int64_t>(key.first)).Bind(2, key.second).Bind(3, seen).Step();
    }
    Exec("COMMIT");
  } catch (...) {
    Exec("ROLLBACK");
    throw;
  }
  pending_use_.clear();
  pending_devices_.clear();
}

AccessToken AccessTokenStore::Get(uint64_t id) {
  Stmt q(db_, "SELECT t.id, t.name, t.token, t.created_at, t.last_used_at, t.last_used_ip, t.revoked_at, "
              "(SELECT COUNT(*) FROM access_token_devices d WHERE d.token_id=t.id) "
              "FROM access_tokens t WHERE t.id=?1");
  q.Bind(1, static_cast<int64_t>(id));
  if (!q.Step()) throw kNotFound;
  AccessToken t;
  t.id = static_cast<uint64_t>(q.Int(0)); t.name = q.Text(1); t.token = q.Text(2);
  t.created_at = q.Int(3); t.last_used_at = q.Int(4); t.last_used_ip = q.Text(5);
  t.revoked_at = q.Int(6); t.device_count = static_cast<size_t>(q.Int(7));
  return t;
}

std::vector<AccessToken> AccessTokenStore::List() {
  Flush(true);
  std::lock_guard<std::mutex> lock(mutex_);
  std::vector<uint64_t> ids;
  { Stmt q(db_, "SELECT id FROM access_tokens ORDER BY id"); while (q.Step()) ids.push_back(static_cast<uint64_t>(q.Int(0))); }
  std::vector<AccessToken> out;
  for (auto id : ids) out.push_back(Get(id));
  return out;
}

AccessToken AccessTokenStore::Create(const std::string& name) {
  if (!ValidName(name)) throw AccessTokenError(400, "invalid_name", "名称需为 1–64 字节，不能含控制字符，首尾不能是空格");
  std::lock_guard<std::mutex> lock(mutex_);
  { Stmt q(db_, "SELECT 1 FROM access_tokens WHERE name=?1"); q.Bind(1, name);
    if (q.Step()) throw AccessTokenError(409, "name_taken", "名称已被使用"); }
  const auto token = Generate();
  Stmt(db_, "INSERT INTO access_tokens(name, token, token_sha256, created_at) VALUES(?1, ?2, ?3, ?4)")
      .Bind(1, name).Bind(2, token).Bind(3, Sha256Hex(token)).Bind(4, now_()).Step();
  const auto id = static_cast<uint64_t>(sqlite3_last_insert_rowid(db_));
  LoadCache();
  return Get(id);
}

AccessToken AccessTokenStore::Rename(uint64_t id, const std::string& name) {
  if (!ValidName(name)) throw AccessTokenError(400, "invalid_name", "名称需为 1–64 字节，不能含控制字符，首尾不能是空格");
  std::lock_guard<std::mutex> lock(mutex_);
  Get(id);
  { Stmt q(db_, "SELECT 1 FROM access_tokens WHERE name=?1 AND id<>?2"); q.Bind(1, name).Bind(2, static_cast<int64_t>(id));
    if (q.Step()) throw AccessTokenError(409, "name_taken", "名称已被使用"); }
  Stmt(db_, "UPDATE access_tokens SET name=?1 WHERE id=?2").Bind(1, name).Bind(2, static_cast<int64_t>(id)).Step();
  LoadCache();
  return Get(id);
}

AccessToken AccessTokenStore::SetRevoked(uint64_t id, bool revoked) {
  std::lock_guard<std::mutex> lock(mutex_);
  Get(id);
  Stmt(db_, "UPDATE access_tokens SET revoked_at=?1 WHERE id=?2")
      .Bind(1, revoked ? now_() : 0).Bind(2, static_cast<int64_t>(id)).Step();
  LoadCache();
  return Get(id);
}

void AccessTokenStore::Delete(uint64_t id) {
  std::lock_guard<std::mutex> lock(mutex_);
  Get(id);
  Exec("BEGIN");
  Stmt(db_, "DELETE FROM access_token_devices WHERE token_id=?1").Bind(1, static_cast<int64_t>(id)).Step();
  Stmt(db_, "DELETE FROM access_tokens WHERE id=?1").Bind(1, static_cast<int64_t>(id)).Step();
  Exec("COMMIT");
  pending_use_.erase(id);
  for (auto it = pending_devices_.begin(); it != pending_devices_.end();)
    it = it->first.first == id ? pending_devices_.erase(it) : std::next(it);
  LoadCache();
}

std::vector<AccessTokenDevice> AccessTokenStore::Devices(uint64_t id) {
  Flush(true);
  std::lock_guard<std::mutex> lock(mutex_);
  std::vector<AccessTokenDevice> out;
  Stmt q(db_, "SELECT device_id, first_seen_at, last_seen_at FROM access_token_devices "
              "WHERE token_id=?1 ORDER BY last_seen_at DESC");
  q.Bind(1, static_cast<int64_t>(id));
  while (q.Step()) {
    AccessTokenDevice d{q.Text(0), q.Int(1), q.Int(2), false};
    d.online = online_.count({id, d.device_id}) > 0;
    out.push_back(std::move(d));
  }
  return out;
}
```

注意：`Flush(true)` 和 `List()` 都会加锁，所以 `List()`、`Devices()` 必须**先调用 `Flush(true)` 再加锁**（代码里已经这样写），不能在持锁时调用。

- [ ] **步骤 6：运行测试确认通过**（Claude 执行）

运行：`fnos/scripts/server-dev.sh test access_token_store_test`
预期：`PASS:access_token_store_test`。

- [ ] **步骤 7：导出补丁并提交**

```bash
fnos/scripts/server-dev.sh export
git add fnos/patches/crossdesk-server/0002-access-tokens.patch
git commit -m "[fnos] server: AccessTokenStore (sqlite, cache, deferred writes)"
```

---

### 任务 4：TokenApi（令牌管理接口）

**文件（`fnos/.build/srv-dev` 内）：**
- 创建：`src/access/token_api.h`、`src/access/token_api.cpp`
- 创建：`tests/token_api_test.cpp`
- 修改：`src/admin/admin_controller.h`（`AdminHttpRequest` 末尾加字段）
- 修改：`xmake.lua`

- [ ] **步骤 1：给 `AdminHttpRequest` 加字段**

在 `src/admin/admin_controller.h` 的 `struct AdminHttpRequest` 里，`source_address` 之后加：

```cpp
  std::string internal_key;    // X-CrossDesk-Internal-Key 请求头，只有令牌接口使用
```

- [ ] **步骤 2：加测试目标**

```lua
target("token_api_test")
    set_kind("binary")
    set_default(false)
    add_deps("access", "admin", "transmission", "device_db_manager", "presence")
    add_files("tests/token_api_test.cpp")
    add_includedirs("src", "src/access", "src/admin", "src/device_db_manager", "src/log")
```

（依赖列表与上游的 `admin_controller_test` 相同，用来链接 `AdminAuth`。）

- [ ] **步骤 3：写头文件**

```cpp
// src/access/token_api.h
#ifndef _TOKEN_API_H_
#define _TOKEN_API_H_

#include <cstdint>
#include <functional>
#include <string>

#include "access_gate.h"
#include "access_token_store.h"
#include "admin_controller.h"  // AdminHttpRequest / AdminHttpResponse

class AdminAuth;

class TokenApi {
 public:
  // on_disconnect：令牌被吊销或删除后调用，由调用方切回网络线程断开相关连接。
  TokenApi(AccessTokenStore* store, const AccessGate* gate, AdminAuth* auth,
           std::string internal_key, std::function<void(uint64_t)> on_disconnect);
  static bool IsRoute(const std::string& resource);
  AdminHttpResponse Handle(const AdminHttpRequest& request);

 private:
  bool Authorized(const AdminHttpRequest& request, bool* via_session) const;
  AccessTokenStore* store_;
  const AccessGate* gate_;
  AdminAuth* auth_;
  std::string internal_key_;
  std::function<void(uint64_t)> on_disconnect_;
};

#endif
```

- [ ] **步骤 4：写失败的测试**

```cpp
// tests/token_api_test.cpp
#include "token_api.h"

#include <cstdio>
#include <iostream>
#include <nlohmann/json.hpp>
#include <string>
#include <unistd.h>

#include "admin_auth.h"

using nlohmann::json;

int main() {
  int failures = 0;
  auto expect = [&failures](bool ok, const std::string& what) {
    if (!ok) { std::cerr << "FAIL: " << what << std::endl; ++failures; }
  };
  char tmpl[] = "/tmp/token-api-test-XXXXXX";
  const std::string dir = mkdtemp(tmpl);
  AccessTokenStore store(dir + "/t.db");
  AccessGate gate([&store](const std::string& t) { return store.Lookup(t); }, false);
  AdminAuth auth("admin", "pass-1234", std::chrono::seconds(600));
  std::vector<uint64_t> disconnected;
  TokenApi api(&store, &gate, &auth, "k3y", [&](uint64_t id) { disconnected.push_back(id); });

  auto req = [](std::string method, std::string path, std::string body = "") {
    AdminHttpRequest r;
    r.method = std::move(method); r.resource = std::move(path); r.body = std::move(body);
    r.content_type = "application/json"; r.source_address = "127.0.0.1"; r.internal_key = "k3y";
    return r;
  };

  expect(TokenApi::IsRoute("/api/admin/tokens") && TokenApi::IsRoute("/api/admin/tokens/3/revoke?x=1") &&
         !TokenApi::IsRoute("/api/admin/tokensx") && !TokenApi::IsRoute("/api/admin/stats"), "IsRoute");

  // 鉴权
  auto r = req("GET", "/api/admin/tokens"); r.internal_key = "bad";
  expect(api.Handle(r).status == 401, "wrong key");
  r = req("GET", "/api/admin/tokens"); r.source_address = "10.0.0.5";
  expect(api.Handle(r).status == 401, "key only from loopback");
  r = req("GET", "/api/admin/tokens"); r.source_address = "::1";
  expect(api.Handle(r).status == 200, "ipv6 loopback ok");
  {
    auto token = auth.Login("admin", "pass-1234");
    expect(token.has_value(), "admin login");
    AdminHttpRequest s = req("POST", "/api/admin/tokens", R"({"name":"via-session"})");
    s.internal_key.clear(); s.source_address = "8.8.8.8";
    s.cookie = "cd_admin_session=" + *token;
    expect(api.Handle(s).status == 403, "session POST without csrf");
    s.csrf_token = *auth.CsrfToken(*token);
    expect(api.Handle(s).status == 201, "session POST with csrf");
  }

  // 增删改
  auto created = api.Handle(req("POST", "/api/admin/tokens", R"({"name":"Cob 手机"})"));
  expect(created.status == 201, "create 201");
  auto t = json::parse(created.body);
  const auto id = t["id"].get<uint64_t>();
  expect(t["token"].get<std::string>().rfind("cdt_", 0) == 0 && t["revoked"] == false, "create body");
  expect(api.Handle(req("POST", "/api/admin/tokens", R"({"name":"Cob 手机"})")).status == 409, "dup 409");
  expect(api.Handle(req("POST", "/api/admin/tokens", R"({"name":""})")).status == 400, "bad name 400");
  expect(api.Handle(req("POST", "/api/admin/tokens", "not json")).status == 400, "bad json 400");
  auto e = json::parse(api.Handle(req("POST", "/api/admin/tokens", R"({"name":""})")).body);
  expect(e["error"] == "invalid_name" && !e["message"].get<std::string>().empty(), "error format");

  const auto base = "/api/admin/tokens/" + std::to_string(id);
  expect(api.Handle(req("POST", base + "/rename", R"({"name":"Cob 旧手机"})")).status == 200, "rename");
  expect(api.Handle(req("POST", base + "/revoke")).status == 200, "revoke");
  expect(disconnected.size() == 1 && disconnected[0] == id, "revoke disconnects");
  expect(!store.Lookup(t["token"].get<std::string>()), "revoked in store");
  expect(api.Handle(req("POST", base + "/restore")).status == 200, "restore");
  expect(api.Handle(req("GET", base + "/devices")).status == 200, "devices");
  expect(api.Handle(req("POST", "/api/admin/tokens/999/revoke")).status == 404, "missing 404");
  expect(api.Handle(req("POST", base + "/nope")).status == 404, "unknown action 404");
  expect(api.Handle(req("GET", base + "/revoke")).status == 405, "wrong method 405");

  auto list = json::parse(api.Handle(req("GET", "/api/admin/tokens")).body);
  expect(list["tokens"].size() == 2 && list["allow_tokenless"] == false, "list");
  expect(list["rejected_24h"].contains("missing") && list["rejected_24h"].contains("invalid") &&
         list["rejected_24h"].contains("banned"), "stats in list");

  expect(api.Handle(req("POST", base + "/delete")).status == 200, "delete");
  expect(disconnected.size() == 2, "delete disconnects");
  expect(json::parse(api.Handle(req("GET", "/api/admin/tokens")).body)["tokens"].size() == 1, "deleted");

  std::system(("rm -rf " + dir).c_str());
  if (failures) { std::cerr << failures << " failure(s)" << std::endl; return 1; }
  return 0;
}
```

- [ ] **步骤 5：运行测试确认失败**（Claude 执行）

运行：`fnos/scripts/server-dev.sh test token_api_test`
预期：编译或链接失败。

- [ ] **步骤 6：实现**

```cpp
// src/access/token_api.cpp
#include "token_api.h"

#include <openssl/crypto.h>
#include <openssl/sha.h>

#include <chrono>
#include <nlohmann/json.hpp>

#include "admin_auth.h"

using nlohmann::json;

namespace {
constexpr char kPrefix[] = "/api/admin/tokens";
constexpr char kSessionCookie[] = "cd_admin_session";

std::string PathOf(const std::string& resource) {
  return resource.substr(0, resource.find('?'));
}
AdminHttpResponse Json(int status, const json& body) {
  return {status, "application/json; charset=utf-8", {{"Cache-Control", "no-store"}}, body.dump()};
}
AdminHttpResponse Error(int status, const std::string& code, const std::string& message) {
  return Json(status, {{"error", code}, {"message", message}});
}
bool SameSecret(const std::string& a, const std::string& b) {
  unsigned char x[SHA256_DIGEST_LENGTH], y[SHA256_DIGEST_LENGTH];
  SHA256(reinterpret_cast<const unsigned char*>(a.data()), a.size(), x);
  SHA256(reinterpret_cast<const unsigned char*>(b.data()), b.size(), y);
  return CRYPTO_memcmp(x, y, sizeof x) == 0;
}
json ToJson(const AccessToken& t) {
  return {{"id", t.id}, {"name", t.name}, {"token", t.token}, {"created_at", t.created_at},
          {"last_used_at", t.last_used_at}, {"last_used_ip", t.last_used_ip},
          {"revoked", t.revoked_at != 0}, {"revoked_at", t.revoked_at},
          {"device_count", t.device_count}};
}
}  // namespace

TokenApi::TokenApi(AccessTokenStore* store, const AccessGate* gate, AdminAuth* auth,
                   std::string internal_key, std::function<void(uint64_t)> on_disconnect)
    : store_(store), gate_(gate), auth_(auth), internal_key_(std::move(internal_key)),
      on_disconnect_(std::move(on_disconnect)) {}

bool TokenApi::IsRoute(const std::string& resource) {
  const auto p = PathOf(resource);
  return p == kPrefix || p.rfind(std::string(kPrefix) + "/", 0) == 0;
}

bool TokenApi::Authorized(const AdminHttpRequest& r, bool* via_session) const {
  *via_session = false;
  const bool loopback = r.source_address == "127.0.0.1" || r.source_address == "::1";
  if (!internal_key_.empty() && !r.internal_key.empty() && loopback &&
      SameSecret(r.internal_key, internal_key_))
    return true;
  if (auth_ && auth_->IsEnabled()) {
    const auto session = AdminAuth::ExtractCookie(r.cookie, kSessionCookie);
    if (!session.empty() && auth_->ValidateSession(session)) { *via_session = true; return true; }
  }
  return false;
}

AdminHttpResponse TokenApi::Handle(const AdminHttpRequest& r) {
  bool via_session = false;
  if (!Authorized(r, &via_session)) return Error(401, "unauthorized", "需要管理员登录或本机内部密钥");
  if (r.method == "POST") {
    if (via_session &&
        !auth_->ValidateCsrf(AdminAuth::ExtractCookie(r.cookie, kSessionCookie), r.csrf_token))
      return Error(403, "invalid_csrf", "CSRF 校验失败，请刷新页面");
  }
  const auto path = PathOf(r.resource);
  const auto tail = path.substr(sizeof(kPrefix) - 1);  // "" 或 "/{id}/{action}"
  try {
    auto name_from_body = [&r]() -> std::string {
      const auto body = json::parse(r.body.empty() ? "{}" : r.body, nullptr, false);
      if (body.is_discarded() || !body.is_object())
        throw AccessTokenError(400, "invalid_json", "请求体必须是 JSON 对象");
      if (!body.contains("name") || !body["name"].is_string())
        throw AccessTokenError(400, "invalid_name", "缺少名称");
      return body["name"].get<std::string>();
    };
    if (tail.empty() || tail == "/") {
      if (r.method == "GET") {
        json list = json::array();
        for (const auto& t : store_->List()) list.push_back(ToJson(t));
        const auto s = gate_->Stats(AccessGate::Clock::now());
        return Json(200, {{"tokens", list}, {"allow_tokenless", gate_->AllowTokenless()},
                          {"rejected_24h", {{"missing", s.missing}, {"invalid", s.invalid}, {"banned", s.banned}}}});
      }
      if (r.method == "POST") return Json(201, ToJson(store_->Create(name_from_body())));
      return Error(405, "method_not_allowed", "不支持的方法");
    }
    // /{id}/{action}
    const auto slash = tail.find('/', 1);
    if (slash == std::string::npos) return Error(404, "not_found", "接口不存在");
    const auto id_text = tail.substr(1, slash - 1);
    const auto action = tail.substr(slash + 1);
    if (id_text.empty() || id_text.size() > 18 ||
        id_text.find_first_not_of("0123456789") != std::string::npos)
      return Error(404, "not_found", "令牌不存在");
    const uint64_t id = std::stoull(id_text);
    if (action == "devices") {
      if (r.method != "GET") return Error(405, "method_not_allowed", "不支持的方法");
      json list = json::array();
      for (const auto& d : store_->Devices(id))
        list.push_back({{"device_id", d.device_id}, {"first_seen_at", d.first_seen_at},
                        {"last_seen_at", d.last_seen_at}, {"online", d.online}});
      return Json(200, {{"devices", list}});
    }
    if (action != "rename" && action != "revoke" && action != "restore" && action != "delete")
      return Error(404, "not_found", "接口不存在");
    if (r.method != "POST") return Error(405, "method_not_allowed", "不支持的方法");
    if (action == "rename") return Json(200, ToJson(store_->Rename(id, name_from_body())));
    if (action == "revoke") {
      auto t = store_->SetRevoked(id, true);
      if (on_disconnect_) on_disconnect_(id);
      return Json(200, ToJson(t));
    }
    if (action == "restore") return Json(200, ToJson(store_->SetRevoked(id, false)));
    store_->Delete(id);
    if (on_disconnect_) on_disconnect_(id);
    return Json(200, {{"ok", true}});
  } catch (const AccessTokenError& e) {
    return Error(e.status, e.code, e.what());
  }
}
```

- [ ] **步骤 7：运行测试确认通过**（Claude 执行）

运行：`fnos/scripts/server-dev.sh test token_api_test`
预期：`PASS:token_api_test`。如果 `AdminAuth::CsrfToken` 或 `Login` 的返回值与测试里用法不同，以 `src/admin/admin_auth.h` 为准修改**测试**，不要改 `AdminAuth`。

- [ ] **步骤 8：导出补丁并提交**

```bash
fnos/scripts/server-dev.sh export
git add fnos/patches/crossdesk-server/0002-access-tokens.patch
git commit -m "[fnos] server: TokenApi (/api/admin/tokens, session or loopback internal key)"
```

---

### 任务 5：接入 SignalServer

**文件（`fnos/.build/srv-dev` 内）：**
- 修改：`src/signal_server.h`、`src/signal_server.cpp`

- [ ] **步骤 1：头文件**

`src/signal_server.h`：
- 在 include 区加 `#include "access_gate.h"`、`#include "access_token_store.h"`、`#include "token_api.h"`。
- `ConnectionState` 里加 `uint64_t access_token_id = 0;  // 握手时绑定的令牌，0 表示无令牌`。
- `SignalServer` 的 public 区在 `OnOpen` 旁边加 `bool OnValidate(websocketpp::connection_hdl hdl);`。
- private 区加：

```cpp
  void CloseTokenConnections(uint64_t token_id);  // 网络线程
  std::unique_ptr<AccessTokenStore> access_tokens_;
  std::unique_ptr<AccessGate> access_gate_;
  std::unique_ptr<TokenApi> token_api_;
```

- [ ] **步骤 2：构造函数里创建对象、注册钩子**

在 `admin_auth_ = std::make_unique<AdminAuth>();` 之后加：

```cpp
  access_tokens_ = std::make_unique<AccessTokenStore>(db_path);
  const char* allow_env = std::getenv("CROSSDESK_ALLOW_TOKENLESS");
  const bool allow_tokenless = allow_env && std::string(allow_env) == "1";
  access_gate_ = std::make_unique<AccessGate>(
      [store = access_tokens_.get()](const std::string& t) { return store->Lookup(t); },
      allow_tokenless);
  const char* key_env = std::getenv("CROSSDESK_INTERNAL_KEY");
  token_api_ = std::make_unique<TokenApi>(
      access_tokens_.get(), access_gate_.get(), admin_auth_.get(),
      key_env ? std::string(key_env) : std::string(),
      [this](uint64_t id) {
        server_.get_io_service().post([this, id] { CloseTokenConnections(id); });
      });
  LOG_INFO("Access tokens: active={} allow_tokenless={}", access_tokens_->ActiveCount(),
           allow_tokenless);
  if (allow_tokenless) LOG_WARN("Clients without an access token are allowed (CROSSDESK_ALLOW_TOKENLESS=1)");
```

在 `server_.set_open_handler(...)` 之前加：

```cpp
  server_.set_validate_handler(
      std::bind(&SignalServer::OnValidate, this, std::placeholders::_1));
```

- [ ] **步骤 3：实现 OnValidate 和 CloseTokenConnections**

放在 `SignalServer::OnOpen` 之前：

```cpp
bool SignalServer::OnValidate(websocketpp::connection_hdl hdl) {
  auto it = connections_.find(hdl);
  if (it == connections_.end()) return false;
  websocketpp::lib::error_code ec;
  auto con = server_.get_con_from_hdl(hdl, ec);
  if (ec) return false;
  const auto decision =
      access_gate_->Check(con->get_resource(), it->second->source_address, Clock::now());
  if (decision.kind != AccessDecision::kAccept) {
    static const char* kReasons[] = {"accept", "token_missing", "token_invalid", "token_banned"};
    ++handshake_failure_reasons_[kReasons[decision.kind]];
    con->set_status(websocketpp::http::status_code::unauthorized);
    con->set_body("{\"error\":\"unauthorized\"}");
    return false;
  }
  it->second->access_token_id = decision.token_id;
  if (decision.token_id) access_tokens_->RecordUse(decision.token_id, it->second->source_address);
  return true;
}

void SignalServer::CloseTokenConnections(uint64_t token_id) {
  std::vector<websocketpp::connection_hdl> targets;
  for (const auto& [hdl, state] : connections_)
    if (state->access_token_id == token_id) targets.push_back(hdl);
  for (const auto& hdl : targets)
    CloseConnection(hdl, "access token revoked", websocketpp::close::status::policy_violation);
  if (!targets.empty())
    LOG_INFO("Closed {} connection(s) of revoked access token {}", targets.size(),
             access_tokens_->Label(token_id));
}
```

（`CloseConnection` 的第三个参数如果有默认值或类型不同，按 `signal_server.h` 里的声明调整。）

- [ ] **步骤 4：OnOpen 日志带上令牌标签**

把 `OnOpen` 里的 `LOG_INFO("Websocket connection [{}] opened", state.id);` 改成：

```cpp
  LOG_INFO("Websocket connection [{}] opened token={}", state.id,
           state.access_token_id ? access_tokens_->Label(state.access_token_id) : std::string("none"));
```

- [ ] **步骤 5：登录成功时记录设备，连接结束时标记离线**

在登录成功回调里（`it->second->device_id = login_id;` 之后，约第 1377 行）加：

```cpp
          if (it->second->access_token_id)
            access_tokens_->RecordDevice(it->second->access_token_id, login_id);
```

在 `FinishConnection` 的 `connections_.erase(it);` 之前加：

```cpp
  if (state->access_token_id && !state->device_id.empty())
    access_tokens_->SetOffline(state->access_token_id, state->device_id);
```

如果同一个连接会以不同 `login_id` 多次登录（重连复用连接），先找到 `device_id` 被覆盖的地方：旧值非空且与新值不同时，先对旧值调用 `SetOffline`。

- [ ] **步骤 6：OnHttp 把令牌路由交给 TokenApi**

在 `AdminHttpRequest request{...}` 初始化列表末尾（`it->second->source_address` 之后）加上 `con->get_request_header("X-CrossDesk-Internal-Key")`。

在工作线程 lambda 里，把：

```cpp
          if (admin) {
            auto* controller = ...
            response = controller->Handle(request);
          } else {
```

改成：

```cpp
          if (admin && TokenApi::IsRoute(request.resource)) {
            response = token_api_->Handle(request);
          } else if (admin) {
            auto* controller = reader ? admin_read_controller_.get()
                                      : admin_controller_.get();
            response = controller->Handle(request);
          } else {
```

- [ ] **步骤 7：定时落库**

在 `ScheduleMaintenance()` 的定时回调里（与其他维护任务同一处）加：

```cpp
    maintenance_worker_->Submit([this] {
      try { access_tokens_->Flush(false); }
      catch (const std::exception& e) { LOG_WARN("Access token flush failed: {}", e.what()); }
    });
```

`Submit` 返回 `false`（队列满）时忽略即可，下次维护会再写。

- [ ] **步骤 8：编译并跑全部测试**（Claude 执行）

运行：`fnos/scripts/server-dev.sh build && fnos/scripts/server-dev.sh test access_gate_test access_token_store_test token_api_test admin_controller_test admin_auth_test`
预期：编译通过，5 个 `PASS:`。

- [ ] **步骤 9：确认日志不含完整地址**

运行：`grep -n "get_resource\|get_uri" fnos/.build/srv-dev/src/signal_server.cpp`
预期：只有 `OnHttp` 和 `OnValidate` 两处调用，并且都没有出现在 `LOG_*` 参数里。

- [ ] **步骤 10：导出补丁并提交**

```bash
fnos/scripts/server-dev.sh export
git add fnos/patches/crossdesk-server/0002-access-tokens.patch
git commit -m "[fnos] server: check access token at websocket handshake; revoke closes connections"
```

---

### 任务 6：管理后台“令牌”页

**文件（`fnos/.build/srv-dev` 内）：**
- 修改：`src/admin/admin_controller.cpp`（`IsAdminPagePath` 加 `/admin/tokens`）
- 修改：`src/admin/web/index.html`、`src/admin/web/admin.js`、`src/admin/web/admin.css`

- [ ] **步骤 1：路由**

`IsAdminPagePath` 的返回条件里加 `|| path == "/admin/tokens"`。

- [ ] **步骤 2：导航和页面骨架（index.html）**

在 `data-page-link="risk"` 那个 `<a>` 之后加：

```html
          <a href="/admin/tokens" data-page-link="tokens" data-i18n="Access tokens">Access tokens</a>
```

在 `risk-page` 的 `</section>` 之后加：

```html
        <section id="tokens-page" class="hidden" data-page="tokens" aria-labelledby="tokens-title">
          <div class="page-head">
            <div><h1 id="tokens-title" data-i18n="Access tokens">Access tokens</h1></div>
            <button id="tokens-refresh" type="button" data-i18n="Refresh">Refresh</button>
          </div>
          <p id="tokens-warning" class="warning hidden" data-i18n="Clients without an access token are allowed">Clients without an access token are allowed</p>
          <div class="risk-summary" aria-live="polite">
            <div class="panel"><span data-i18n="Active tokens">Active tokens</span><strong id="tokens-active">—</strong></div>
            <div class="panel"><span data-i18n="Rejected (24h)">Rejected (24h)</span><strong id="tokens-rejected">—</strong></div>
          </div>
          <form id="tokens-form" class="panel">
            <label><span data-i18n="Name">Name</span><input id="tokens-name" maxlength="64" required></label>
            <button type="submit" data-i18n="Create token">Create token</button>
          </form>
          <p id="tokens-error" class="error" role="alert"></p>
          <div class="panel"><table class="tokens-table">
            <thead><tr><th data-i18n="Name">Name</th><th data-i18n="Token">Token</th><th data-i18n="Status">Status</th>
              <th data-i18n="Last used">Last used</th><th data-i18n="Devices">Devices</th><th></th></tr></thead>
            <tbody id="tokens-rows"></tbody>
          </table></div>
        </section>
```

页头和面板的 class 名按 `risk-page` 实际使用的为准（打开 index.html 第 310 行附近对照），保持风格一致。

- [ ] **步骤 3：脚本（admin.js）**

1. `currentPage` 的判断加上 `pagePath === '/admin/tokens' ? 'tokens'`，`pageLabels` 加 `tokens: 'Access tokens'`。
2. `showDashboard()` 里仿照 risk：`if (currentPage === 'tokens') { loadTokens(); if (!listTimer) listTimer = setInterval(loadTokens, 10000); }`。
3. 中文词条表里加：

```js
      "Access tokens": "访问令牌", "Active tokens": "有效令牌", "Rejected (24h)": "24 小时内拒绝",
      "Create token": "新建令牌", "Token": "令牌", "Last used": "最后使用", "Devices": "设备",
      "Revoke": "吊销", "Restore": "恢复", "Delete": "删除", "Rename": "改名", "Show": "显示", "Copy": "复制",
      "Active": "有效", "Revoked": "已吊销", "Never": "从未",
      "Clients without an access token are allowed": "当前允许不带令牌的客户端连接，任何人都能使用本服务器。可在服务器配置里关闭。",
```

4. 新增函数（放在 risk 相关代码之后）。CSRF 令牌和请求封装沿用文件里已有的变量和写法（例如通知页的 `csrf_token` 与 `X-CrossDesk-CSRF` 请求头）：

```js
    const tokensElement = id => document.getElementById(`tokens-${id}`);
    async function tokensRequest(path, body) {
      const init = body === undefined ? {credentials: 'same-origin'}
        : {method: 'POST', credentials: 'same-origin',
           headers: {'Content-Type': 'application/json', 'X-CrossDesk-CSRF': csrf_token},
           body: JSON.stringify(body)};
      const response = await fetch(`/api/admin/tokens${path}`, init);
      const data = await response.json().catch(() => ({}));
      if (response.status === 401) { showLogin(); throw new Error('unauthorized'); }
      if (!response.ok) throw new Error(data.message || data.error || response.statusText);
      return data;
    }
    function tokenTime(seconds) { return seconds ? new Date(seconds * 1000).toLocaleString() : t('Never'); }
    async function loadTokens() {
      try {
        const data = await tokensRequest('');
        tokensElement('warning').classList.toggle('hidden', !data.allow_tokenless);
        tokensElement('active').textContent = data.tokens.filter(x => !x.revoked).length;
        const r = data.rejected_24h;
        tokensElement('rejected').textContent = r.missing + r.invalid + r.banned;
        const rows = tokensElement('rows');
        rows.replaceChildren(...data.tokens.map(item => {
          const tr = document.createElement('tr');
          const cell = text => { const td = document.createElement('td'); td.textContent = text; tr.append(td); return td; };
          cell(item.name);
          const tokenCell = cell(item.token.slice(0, 8) + '…');
          cell(t(item.revoked ? 'Revoked' : 'Active'));
          cell(`${tokenTime(item.last_used_at)} ${item.last_used_ip || ''}`);
          cell(String(item.device_count));
          const actions = cell('');
          const button = (label, fn) => { const b = document.createElement('button'); b.type = 'button'; b.textContent = t(label); b.addEventListener('click', fn); actions.append(b); };
          button('Show', () => { tokenCell.textContent = item.token; });
          button('Copy', () => navigator.clipboard.writeText(item.token));
          button('Rename', async () => { const name = prompt(t('Name'), item.name); if (name) { await tokensRequest(`/${item.id}/rename`, {name}).catch(tokensFail); loadTokens(); } });
          button(item.revoked ? 'Restore' : 'Revoke', async () => { await tokensRequest(`/${item.id}/${item.revoked ? 'restore' : 'revoke'}`, {}).catch(tokensFail); loadTokens(); });
          button('Delete', async () => { if (confirm(`${t('Delete')} ${item.name}?`)) { await tokensRequest(`/${item.id}/delete`, {}).catch(tokensFail); loadTokens(); } });
          return tr;
        }));
        setMessage('tokens-error', '');
      } catch (error) { tokensFail(error); }
    }
    function tokensFail(error) { if (error.message !== 'unauthorized') setMessage('tokens-error', error.message); }
    tokensElement('refresh').addEventListener('click', loadTokens);
    tokensElement('form').addEventListener('submit', async event => {
      event.preventDefault();
      try { await tokensRequest('', {name: tokensElement('name').value.trim()}); tokensElement('form').reset(); loadTokens(); }
      catch (error) { tokensFail(error); }
    });
```

如果文件里的 CSRF 变量名不是 `csrf_token`，或者没有 `setMessage`、`t`、`showLogin`，改用文件里实际存在的同类函数和变量（`grep -n "X-CrossDesk-CSRF\|function setMessage\|function t(" src/admin/web/admin.js`）。

5. 总览页：在总览数据加载完成后再请求一次 `/api/admin/tokens`，`allow_tokenless` 为 true 时在总览页顶部显示同一条警告（给总览页加一个 `id="overview-tokenless-warning"` 的 `<p class="warning hidden">`）。

- [ ] **步骤 4：样式**

`admin.css` 末尾加：

```css
.tokens-table { width: 100%; border-collapse: collapse; }
.tokens-table td, .tokens-table th { padding: 6px 8px; text-align: left; border-bottom: 1px solid var(--border, #e5e7eb); }
.tokens-table td:nth-child(2) { font-family: ui-monospace, monospace; word-break: break-all; }
.tokens-table button { margin-right: 4px; }
#tokens-form { display: flex; gap: 8px; align-items: end; }
.warning { padding: 8px 12px; border-radius: 6px; background: #fef3c7; color: #92400e; }
```

（如果上游已经有 `.warning` 类，删掉最后一行，不要覆盖。）

- [ ] **步骤 5：编译验证**（Claude 执行）

运行：`fnos/scripts/server-dev.sh build && fnos/scripts/server-dev.sh test admin_controller_test`
预期：编译通过，`PASS:admin_controller_test`。页面的实际效果在任务 13 的冒烟测试和 NAS 实测里检查。

- [ ] **步骤 6：导出补丁并提交**

```bash
fnos/scripts/server-dev.sh export
git add fnos/patches/crossdesk-server/0002-access-tokens.patch
git commit -m "[fnos] server: admin dashboard access tokens page"
```

---

### 任务 7：配置项校验（Go）

**文件：**
- 修改：`fnos/proxy/settings.go`
- 测试：`fnos/proxy/settings_test.go`

- [ ] **步骤 1：写失败的测试**

在 `settings_test.go` 末尾加：

```go
func TestLimitSettings(t *testing.T) {
	cur := DefaultSettings()
	ok := map[string]string{
		"CD_ALLOW_TOKENLESS": "1", "CD_TURN_SESSION_MBPS": "0", "CD_TURN_TOTAL_MBPS": "100000",
		"CD_TURN_DEVICE_QUOTA": "10", "CD_TURN_TOTAL_QUOTA": "0", "CD_MAX_CONNECTIONS": "1",
		"CD_CONN_PER_IP_PER_MIN": "20",
	}
	if err := ValidateUpdate(ok, cur); err != nil {
		t.Fatalf("合法值被拒：%v", err)
	}
	bad := []map[string]string{
		{"CD_ALLOW_TOKENLESS": "yes"}, {"CD_TURN_SESSION_MBPS": "-1"}, {"CD_TURN_TOTAL_MBPS": "100001"},
		{"CD_TURN_DEVICE_QUOTA": "1.5"}, {"CD_MAX_CONNECTIONS": "0"}, {"CD_MAX_CONNECTIONS": "100001"},
		{"CD_CONN_PER_IP_PER_MIN": "19"}, {"CD_CONN_PER_IP_PER_MIN": "10001"}, {"CD_TURN_TOTAL_QUOTA": "007"},
		{"CD_INTERNAL_KEY": "abc"},
	}
	for _, b := range bad {
		if err := ValidateUpdate(b, cur); err == nil {
			t.Errorf("非法值被接受：%v", b)
		}
	}
	d := DefaultSettings()
	want := map[string]string{"CD_ALLOW_TOKENLESS": "0", "CD_TURN_SESSION_MBPS": "0", "CD_TURN_TOTAL_MBPS": "0",
		"CD_TURN_DEVICE_QUOTA": "10", "CD_TURN_TOTAL_QUOTA": "200", "CD_MAX_CONNECTIONS": "500", "CD_CONN_PER_IP_PER_MIN": "60"}
	for k, v := range want {
		if d[k] != v {
			t.Errorf("默认值 %s=%q，期望 %q", k, d[k], v)
		}
	}
	if _, ok := PublicView(map[string]string{"CD_INTERNAL_KEY": "secret"})["CD_INTERNAL_KEY"]; ok {
		t.Error("PublicView 不应返回内部密钥")
	}
}
```

- [ ] **步骤 2：运行测试确认失败**

运行：`cd fnos/proxy && go test -run TestLimitSettings ./...`
预期：FAIL（默认值缺失，新键被拒）。

- [ ] **步骤 3：实现**

`secretKeys` 改为：

```go
var secretKeys = map[string]bool{"COTURN_AUTH_SECRET": true, "COTURN_STATELESS_NONCE_SECRET": true, "CD_INTERNAL_KEY": true}
```

`DefaultSettings()` 的 map 里加：

```go
		"CD_ALLOW_TOKENLESS": "0", "CD_TURN_SESSION_MBPS": "0", "CD_TURN_TOTAL_MBPS": "0",
		"CD_TURN_DEVICE_QUOTA": "10", "CD_TURN_TOTAL_QUOTA": "200",
		"CD_MAX_CONNECTIONS": "500", "CD_CONN_PER_IP_PER_MIN": "60",
```

在 `port` 函数后加：

```go
func intRange(v string, lo, hi int) error {
	n, err := strconv.Atoi(v)
	if err != nil || n < lo || n > hi || strconv.Itoa(n) != v {
		return fmt.Errorf("必须是 %d–%d 的整数", lo, hi)
	}
	return nil
}
```

`validateOne` 的 `switch` 里（`default` 之前）加：

```go
	case "CD_ALLOW_TOKENLESS":
		if v != "0" && v != "1" {
			return fmt.Errorf("只能是 0 或 1")
		}
	case "CD_TURN_SESSION_MBPS", "CD_TURN_TOTAL_MBPS", "CD_TURN_DEVICE_QUOTA", "CD_TURN_TOTAL_QUOTA":
		return intRange(v, 0, 100000)
	case "CD_MAX_CONNECTIONS":
		return intRange(v, 1, 100000)
	case "CD_CONN_PER_IP_PER_MIN":
		return intRange(v, 20, 10000)
```

- [ ] **步骤 4：运行全部 Go 测试确认通过**

运行：`cd fnos/proxy && go test ./...`
预期：`ok`。

- [ ] **步骤 5：提交**

```bash
git add fnos/proxy/settings.go fnos/proxy/settings_test.go
git commit -m "[fnos] proxy: settings for access token switch and relay/connection limits"
```

---

### 任务 8：TokenClient、配置页接口、`token` 子命令、代理删请求头

**文件：**
- 创建：`fnos/proxy/tokens.go`、`fnos/proxy/tokens_test.go`
- 修改：`fnos/proxy/api.go`（`ServeHTTP` 加路由）、`fnos/proxy/router.go`（Director 删头）、`fnos/proxy/main.go`（子命令）
- 测试：`fnos/proxy/router_test.go`

- [ ] **步骤 1：写失败的测试**

```go
// fnos/proxy/tokens_test.go
package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeServer 模拟服务端 /api/admin/tokens，记录收到的密钥头
func fakeServer(t *testing.T, gotKey *string) *httptest.Server {
	return httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		*gotKey = r.Header.Get("X-CrossDesk-Internal-Key")
		w.Header().Set("Content-Type", "application/json")
		switch {
		case r.Method == "GET" && r.URL.Path == "/api/admin/tokens":
			io.WriteString(w, `{"tokens":[{"id":1,"name":"默认","token":"cdt_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","revoked":false,"created_at":1,"last_used_at":0,"last_used_ip":"","device_count":0}],"allow_tokenless":false,"rejected_24h":{"missing":0,"invalid":0,"banned":0}}`)
		case r.Method == "POST" && r.URL.Path == "/api/admin/tokens":
			b, _ := io.ReadAll(r.Body)
			var in map[string]string
			json.Unmarshal(b, &in)
			w.WriteHeader(201)
			json.NewEncoder(w).Encode(map[string]any{"id": 2, "name": in["name"], "token": "cdt_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", "revoked": false})
		case r.Method == "POST" && r.URL.Path == "/api/admin/tokens/1/revoke":
			io.WriteString(w, `{"id":1,"name":"默认","revoked":true}`)
		default:
			w.WriteHeader(404)
			io.WriteString(w, `{"error":"not_found","message":"接口不存在"}`)
		}
	}))
}

func writeSettings(t *testing.T, extra string) string {
	p := filepath.Join(t.TempDir(), "settings.env")
	os.WriteFile(p, []byte("CD_SIGNAL_PORT=9099\nCD_INTERNAL_KEY=k3y\n"+extra), 0o600)
	return p
}

func TestTokenClientSendsKey(t *testing.T) {
	var got string
	srv := fakeServer(t, &got)
	defer srv.Close()
	c := &TokenClient{SettingsFile: writeSettings(t, ""), BaseURL: srv.URL}
	code, body, err := c.Do("GET", "", nil)
	if err != nil || code != 200 || !strings.Contains(string(body), "默认") {
		t.Fatalf("code=%d err=%v body=%s", code, err, body)
	}
	if got != "k3y" {
		t.Fatalf("内部密钥头=%q", got)
	}
}

func TestTokenCLI(t *testing.T) {
	var got string
	srv := fakeServer(t, &got)
	defer srv.Close()
	c := &TokenClient{SettingsFile: writeSettings(t, ""), BaseURL: srv.URL}
	var out bytes.Buffer
	if err := runToken(c, []string{"list"}, &out); err != nil || !strings.Contains(out.String(), "默认") {
		t.Fatalf("list：%v %s", err, out.String())
	}
	out.Reset()
	if err := runToken(c, []string{"add", "Cob 手机"}, &out); err != nil || !strings.Contains(out.String(), "cdt_BBBB") {
		t.Fatalf("add：%v %s", err, out.String())
	}
	out.Reset()
	if err := runToken(c, []string{"revoke", "默认"}, &out); err != nil {
		t.Fatalf("revoke by name：%v", err)
	}
	if err := runToken(c, []string{"revoke", "cdt_AAAA"}, &out); err != nil {
		t.Fatalf("revoke by prefix：%v", err)
	}
	if err := runToken(c, []string{"revoke", "不存在"}, &out); err == nil {
		t.Fatal("找不到的令牌应报错")
	}
	if err := runToken(c, []string{"bogus"}, &out); err == nil {
		t.Fatal("未知子命令应报错")
	}
}

func TestConfigTokensAdminOnly(t *testing.T) {
	var got string
	srv := fakeServer(t, &got)
	defer srv.Close()
	a := &API{SettingsFile: writeSettings(t, ""), Tokens: &TokenClient{BaseURL: srv.URL}}
	a.Tokens.SettingsFile = a.SettingsFile
	req := httptest.NewRequest("GET", "/config/api/tokens", nil)
	rec := httptest.NewRecorder()
	a.ServeHTTP(rec, req)
	if rec.Code != 403 {
		t.Fatalf("非管理员应 403，得到 %d", rec.Code)
	}
	req = httptest.NewRequest("GET", "/config/api/tokens", nil)
	req.Header.Set("X-Trim-Isadmin", "true")
	rec = httptest.NewRecorder()
	a.ServeHTTP(rec, req)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "默认") {
		t.Fatalf("管理员 GET：%d %s", rec.Code, rec.Body.String())
	}
	req = httptest.NewRequest("POST", "/config/api/tokens/1/revoke", strings.NewReader("{}"))
	req.Header.Set("X-Trim-Isadmin", "true")
	rec = httptest.NewRecorder()
	a.ServeHTTP(rec, req)
	if rec.Code != 200 {
		t.Fatalf("revoke：%d", rec.Code)
	}
	for _, p := range []string{"/config/api/tokens/1/../../stats", "/config/api/tokens/x/revoke", "/config/api/tokens/1/explode"} {
		req = httptest.NewRequest("POST", p, nil)
		req.Header.Set("X-Trim-Isadmin", "true")
		rec = httptest.NewRecorder()
		a.ServeHTTP(rec, req)
		if rec.Code != 404 {
			t.Errorf("%s 应 404，得到 %d", p, rec.Code)
		}
	}
}
```

在 `router_test.go` 加一个测试：用 `httptest.NewServer` 作为 `AdminUpstream`，客户端请求 `/api/admin/stats` 时带 `X-CrossDesk-Internal-Key: x`，断言上游收到的请求里这个头为空。按该文件里已有测试构造 `Router` 的方式来写。

- [ ] **步骤 2：运行测试确认失败**

运行：`cd fnos/proxy && go test ./...`
预期：编译失败（`TokenClient`、`runToken`、`API.Tokens` 未定义）。

- [ ] **步骤 3：实现 tokens.go**

```go
package main

// 访问令牌管理：带本机内部密钥（CD_INTERNAL_KEY）调用服务端 /api/admin/tokens。
// 飞牛配置页（/config/api/tokens…）和 crossdesk-server-ctl token 都走这里。

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type TokenClient struct {
	SettingsFile string
	BaseURL      string // 仅测试注入；为空时用 https://127.0.0.1:<CD_SIGNAL_PORT>
	client       *http.Client
}

func (c *TokenClient) http() *http.Client {
	if c.client == nil {
		c.client = &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
			TLSClientConfig: &tls.Config{InsecureSkipVerify: true}, // 回环连接，证书是公网域名的
		}}
	}
	return c.client
}

// Do 发请求；path 是 /api/admin/tokens 之后的部分（"" 或 "/1/revoke"）。返回状态码和响应体。
func (c *TokenClient) Do(method, path string, body any) (int, []byte, error) {
	s, err := ParseSettings(c.SettingsFile)
	if err != nil {
		return 0, nil, err
	}
	if s["CD_INTERNAL_KEY"] == "" {
		return 0, nil, fmt.Errorf("配置里缺少 CD_INTERNAL_KEY，请重启服务后重试")
	}
	base := c.BaseURL
	if base == "" {
		base = "https://127.0.0.1:" + s["CD_SIGNAL_PORT"]
	}
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, base+"/api/admin/tokens"+path, rd)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("X-CrossDesk-Internal-Key", s["CD_INTERNAL_KEY"])
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http().Do(req)
	if err != nil {
		return 0, nil, fmt.Errorf("连不上信令服务（服务是否在运行？）：%w", err)
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	return resp.StatusCode, b, err
}

var reTokenSub = regexp.MustCompile(`^/[0-9]{1,18}/(rename|revoke|restore|delete|devices)$`)

// tokens 处理配置页的 /config/api/tokens…（仅飞牛管理员），原样转发状态码和响应体。
func (a *API) tokens(w http.ResponseWriter, r *http.Request) {
	if !isAdmin(r) {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "需要飞牛管理员"})
		return
	}
	sub := strings.TrimPrefix(r.URL.Path, "/config/api/tokens")
	ok := (sub == "" && (r.Method == http.MethodGet || r.Method == http.MethodPost)) ||
		(reTokenSub.MatchString(sub) && (r.Method == http.MethodPost) != strings.HasSuffix(sub, "/devices"))
	if !ok {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "接口不存在"})
		return
	}
	var body any
	if r.Method == http.MethodPost {
		var m map[string]any
		if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&m); err != nil && err != io.EOF {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "请求体必须是 JSON"})
			return
		}
		if m == nil {
			m = map[string]any{}
		}
		body = m
	}
	c := a.Tokens
	if c == nil {
		c = &TokenClient{SettingsFile: a.SettingsFile}
	}
	code, b, err := c.Do(r.Method, sub, body)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	w.Write(b)
}

type tokenItem struct {
	ID          uint64 `json:"id"`
	Name        string `json:"name"`
	Token       string `json:"token"`
	Revoked     bool   `json:"revoked"`
	CreatedAt   int64  `json:"created_at"`
	LastUsedAt  int64  `json:"last_used_at"`
	LastUsedIP  string `json:"last_used_ip"`
	DeviceCount int    `json:"device_count"`
}

func apiError(code int, b []byte) error {
	var e struct{ Error, Message string }
	json.Unmarshal(b, &e)
	if e.Message != "" {
		return fmt.Errorf("%s", e.Message)
	}
	return fmt.Errorf("服务端返回 %d %s", code, e.Error)
}

func listTokens(c *TokenClient) ([]tokenItem, error) {
	code, b, err := c.Do("GET", "", nil)
	if err != nil {
		return nil, err
	}
	if code != 200 {
		return nil, apiError(code, b)
	}
	var out struct{ Tokens []tokenItem }
	if err := json.Unmarshal(b, &out); err != nil {
		return nil, err
	}
	return out.Tokens, nil
}

// findToken 按名称、id 或令牌前缀（至少 8 个字符）找唯一一个令牌。
func findToken(c *TokenClient, key string) (tokenItem, error) {
	list, err := listTokens(c)
	if err != nil {
		return tokenItem{}, err
	}
	var hits []tokenItem
	for _, t := range list {
		if t.Name == key || strconv.FormatUint(t.ID, 10) == key || (len(key) >= 8 && strings.HasPrefix(t.Token, key)) {
			hits = append(hits, t)
		}
	}
	switch len(hits) {
	case 0:
		return tokenItem{}, fmt.Errorf("找不到令牌 %q", key)
	case 1:
		return hits[0], nil
	}
	return tokenItem{}, fmt.Errorf("%q 匹配到 %d 个令牌，请写全名称或更长的前缀", key, len(hits))
}

func fmtTime(s int64) string {
	if s == 0 {
		return "从未"
	}
	return time.Unix(s, 0).Format("2006-01-02 15:04")
}

// runToken 实现 crossdesk-fnos-proxy token <settings> <子命令>。
func runToken(c *TokenClient, args []string, out io.Writer) error {
	if len(args) == 0 {
		return fmt.Errorf("用法：token list | add <名称> | show <名称/前缀> | revoke | restore | delete | devices <名称/前缀>")
	}
	need := func() (tokenItem, error) {
		if len(args) != 2 {
			return tokenItem{}, fmt.Errorf("用法：token %s <名称、id 或令牌前缀>", args[0])
		}
		return findToken(c, args[1])
	}
	post := func(path string, body any) ([]byte, error) {
		code, b, err := c.Do("POST", path, body)
		if err == nil && code/100 != 2 {
			err = apiError(code, b)
		}
		return b, err
	}
	switch args[0] {
	case "list":
		list, err := listTokens(c)
		if err != nil {
			return err
		}
		if len(list) == 0 {
			fmt.Fprintln(out, "还没有访问令牌。用 token add <名称> 创建。")
		}
		for _, t := range list {
			st := "有效"
			if t.Revoked {
				st = "已吊销"
			}
			fmt.Fprintf(out, "%-4d %-20s %s…  %-6s 最后使用 %s %s  设备 %d\n", t.ID, t.Name, t.Token[:8], st, fmtTime(t.LastUsedAt), t.LastUsedIP, t.DeviceCount)
		}
	case "add":
		if len(args) != 2 {
			return fmt.Errorf("用法：token add <名称>")
		}
		b, err := post("", map[string]string{"name": args[1]})
		if err != nil {
			return err
		}
		var t tokenItem
		json.Unmarshal(b, &t)
		fmt.Fprintf(out, "已创建令牌“%s”：\n%s\n", t.Name, t.Token)
	case "show":
		t, err := need()
		if err != nil {
			return err
		}
		fmt.Fprintln(out, t.Token)
	case "revoke", "restore", "delete":
		t, err := need()
		if err != nil {
			return err
		}
		if _, err := post(fmt.Sprintf("/%d/%s", t.ID, args[0]), map[string]string{}); err != nil {
			return err
		}
		fmt.Fprintf(out, "已%s“%s”\n", map[string]string{"revoke": "吊销", "restore": "恢复", "delete": "删除"}[args[0]], t.Name)
	case "devices":
		t, err := need()
		if err != nil {
			return err
		}
		code, b, err := c.Do("GET", fmt.Sprintf("/%d/devices", t.ID), nil)
		if err != nil {
			return err
		}
		if code != 200 {
			return apiError(code, b)
		}
		var d struct {
			Devices []struct {
				DeviceID   string `json:"device_id"`
				LastSeenAt int64  `json:"last_seen_at"`
				Online     bool   `json:"online"`
			}
		}
		json.Unmarshal(b, &d)
		for _, x := range d.Devices {
			on := "离线"
			if x.Online {
				on = "在线"
			}
			fmt.Fprintf(out, "%s  %s  最后出现 %s\n", x.DeviceID, on, fmtTime(x.LastSeenAt))
		}
	default:
		return fmt.Errorf("未知子命令 %q", args[0])
	}
	return nil
}
```

- [ ] **步骤 4：接入 API、Router、main**

`api.go`：`type API struct` 加字段 `Tokens *TokenClient // 为空时按 SettingsFile 创建`。`ServeHTTP` 的 `switch` 里第一条加：

```go
	case r.URL.Path == "/config/api/tokens" || strings.HasPrefix(r.URL.Path, "/config/api/tokens/"):
		a.tokens(w, r)
```

`router.go`：`rp.Director` 里 `req.Host = t.Host` 之后加：

```go
			req.Header.Del("X-CrossDesk-Internal-Key") // 内部密钥只能由本程序自己发，不能经网关从外面带进来
```

`main.go`：在现有 `set` 子命令的分支旁边加：

```go
	if len(os.Args) >= 3 && os.Args[1] == "token" {
		if err := runToken(&TokenClient{SettingsFile: os.Args[2]}, os.Args[3:], os.Stdout); err != nil {
			fmt.Fprintln(os.Stderr, "错误："+err.Error())
			os.Exit(1)
		}
		return
	}
```

（按 `main.go` 里 `set` 子命令的实际写法调整；`fmt`、`os` 已导入就不重复导入。）

- [ ] **步骤 5：运行全部 Go 测试确认通过**

运行：`cd fnos/proxy && go vet ./... && go test ./...`
预期：`ok`。

- [ ] **步骤 6：提交**

```bash
git add fnos/proxy
git commit -m "[fnos] proxy: token client, /config/api/tokens, token subcommand; strip internal key header"
```

---

### 任务 9：飞牛配置页的令牌栏和限流设置

**文件：**
- 修改：`fnos/frontend/server-config/index.html`、`app.js`、`style.css`

- [ ] **步骤 1：HTML**

在“客户端怎么填”卡片之后、“设置”卡片之前插入：

```html
    <section class="card" id="tokens-card">
      <h2>访问令牌</h2>
      <p id="tokens-banner" class="warn" hidden></p>
      <p class="muted">每个人或每台设备一个令牌，在客户端“自定义服务器”的“访问令牌”里填写。
        官方原版客户端可以把令牌写进服务器地址：<code id="tokens-example">—</code></p>
      <p class="muted">最近 24 小时被拒绝的连接：<span id="tokens-rejected">—</span></p>
      <form id="tokens-form" class="row">
        <label>新令牌名称<input id="tokens-name" maxlength="64" placeholder="例如 Cob 的手机" autocomplete="off"></label>
        <button type="submit">新建</button>
      </form>
      <table class="tokens"><thead><tr><th>名称</th><th>令牌</th><th>状态</th><th>最后使用</th><th>设备</th><th></th></tr></thead>
        <tbody id="tokens-rows"></tbody></table>
      <p id="tokens-admin-only" class="warn" hidden>需要飞牛管理员才能查看和管理令牌。</p>
    </section>
```

在“设置”表单里、“管理后台用户名/密码”那一行之后、提示文字之前插入：

```html
        <h3>访问控制与限流</h3>
        <label class="check"><input id="CD_ALLOW_TOKENLESS" type="checkbox"> 允许不带令牌的客户端连接（不建议，打开后任何人都能使用本服务器）</label>
        <div class="row">
          <label>单个中继会话带宽上限（Mbps，0 不限）<input id="CD_TURN_SESSION_MBPS" inputmode="numeric"></label>
          <label>中继总带宽上限（Mbps，0 不限）<input id="CD_TURN_TOTAL_MBPS" inputmode="numeric"></label>
        </div>
        <div class="row">
          <label>每份中继凭据的分配数（0 不限）<input id="CD_TURN_DEVICE_QUOTA" inputmode="numeric"></label>
          <label>中继分配总数（0 不限）<input id="CD_TURN_TOTAL_QUOTA" inputmode="numeric"></label>
        </div>
        <div class="row">
          <label>信令最大连接数（1–100000）<input id="CD_MAX_CONNECTIONS" inputmode="numeric"></label>
          <label>每 IP 每分钟新建连接数（20–10000）<input id="CD_CONN_PER_IP_PER_MIN" inputmode="numeric"></label>
        </div>
```

- [ ] **步骤 2：JS（表单字段）**

`FIELDS` 末尾加上 7 个键：`"CD_ALLOW_TOKENLESS", "CD_TURN_SESSION_MBPS", "CD_TURN_TOTAL_MBPS", "CD_TURN_DEVICE_QUOTA", "CD_TURN_TOTAL_QUOTA", "CD_MAX_CONNECTIONS", "CD_CONN_PER_IP_PER_MIN"`。

复选框的值要换算。加两个小函数，并把 `load()` 和提交处理里读写 `$(f).value` 的地方改用它们：

```js
function getField(f) { const el = $(f); return el.type === "checkbox" ? (el.checked ? "1" : "0") : el.value.trim(); }
function setField(f, v) { const el = $(f); if (el.type === "checkbox") el.checked = v === "1"; else el.value = v; }
```

- `load()` 里 `$(f).value = s[f] ?? ""` 改成 `setField(f, s[f] ?? "")`。
- submit 里 `const v = $(f).value.trim();` 改成 `const v = getField(f);`。
- 勾选“允许不带令牌”时，提交前 `confirm("打开后任何人都能使用本服务器的信令和中继。确定打开？")`，取消就不提交。

- [ ] **步骤 3：JS（令牌栏）**

在 `load` 函数之后加：

```js
async function tokensApi(path, body) {
  const init = body === undefined ? { cache: "no-store" }
    : { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) };
  const r = await fetch("api/tokens" + path, init);
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.message || j.error || r.statusText);
  return j;
}

function fmtTime(s) { return s ? new Date(s * 1000).toLocaleString() : "从未"; }

async function loadTokens(isAdminUser, settings, hint) {
  $("tokens-admin-only").hidden = isAdminUser;
  $("tokens-form").hidden = !isAdminUser;
  const banner = $("tokens-banner");
  if (!isAdminUser) { $("tokens-rows").replaceChildren(); banner.hidden = true; return; }
  let data;
  try { data = await tokensApi(""); }
  catch (err) { banner.textContent = "读取令牌失败：" + err.message; banner.hidden = false; return; }
  const active = data.tokens.filter((t) => !t.revoked);
  if (settings.CD_ALLOW_TOKENLESS === "1") {
    banner.textContent = "当前允许不带令牌的客户端连接，任何人都能使用本服务器。建议在下面的设置里关闭。";
    banner.hidden = false;
  } else if (!active.length) {
    banner.textContent = "还没有有效的访问令牌，所有客户端都会被拒绝。请先新建一个。";
    banner.hidden = false;
  } else banner.hidden = true;
  const r = data.rejected_24h;
  $("tokens-rejected").textContent = `${r.missing + r.invalid + r.banned} 次（未带令牌 ${r.missing}，令牌无效 ${r.invalid}，封禁中 ${r.banned}）`;
  const sample = active[0] ? active[0].token : "<令牌>";
  $("tokens-example").textContent = hint.host ? `${hint.host}/?token=${sample}` : "（请先填写公网地址）";
  $("tokens-rows").replaceChildren(...data.tokens.map((t) => {
    const tr = document.createElement("tr");
    const td = (text) => { const c = document.createElement("td"); c.textContent = text; tr.append(c); return c; };
    td(t.name);
    const tok = td(t.token.slice(0, 8) + "…"); tok.className = "mono";
    td(t.revoked ? "已吊销" : "有效");
    td(fmtTime(t.last_used_at) + (t.last_used_ip ? " " + t.last_used_ip : ""));
    const dev = td(String(t.device_count));
    const ops = td("");
    const btn = (label, fn) => { const b = document.createElement("button"); b.type = "button"; b.className = "secondary small"; b.textContent = label; b.onclick = fn; ops.append(b); };
    btn("显示", () => (tok.textContent = t.token));
    btn("复制", async () => { try { await navigator.clipboard.writeText(t.token); toast("已复制"); } catch { toast("复制失败，请点“显示”后手动复制", true); } });
    btn("设备", async () => {
      try {
        const d = await tokensApi(`/${t.id}/devices`);
        dev.textContent = d.devices.length ? d.devices.map((x) => `${x.device_id}${x.online ? "（在线）" : ""}`).join("、") : "无";
      } catch (err) { toast(err.message, true); }
    });
    btn("改名", async () => { const n = prompt("新名称", t.name); if (n && n.trim() !== t.name) await tokenAction(`/${t.id}/rename`, { name: n.trim() }); });
    btn(t.revoked ? "恢复" : "吊销", () => tokenAction(`/${t.id}/${t.revoked ? "restore" : "revoke"}`, {}));
    btn("删除", async () => { if (confirm(`删除令牌“${t.name}”？用它的设备会立即断开。`)) await tokenAction(`/${t.id}/delete`, {}); });
    return tr;
  }));
}

async function tokenAction(path, body) {
  try { await tokensApi(path, body); toast("已完成"); load(); }
  catch (err) { toast(err.message, true); }
}

$("tokens-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const name = $("tokens-name").value.trim();
  if (!name) return toast("请填写名称", true);
  try { const t = await tokensApi("", { name }); $("tokens-name").value = ""; toast("已创建：" + t.name); load(); }
  catch (err) { toast(err.message, true); }
});
```

在 `load()` 末尾（`$("log").textContent = ...` 之后）加：`loadTokens(!!info.isAdmin, s, hint);`

- [ ] **步骤 4：样式**

`style.css` 末尾加：

```css
table.tokens { width: 100%; border-collapse: collapse; margin-top: 8px; font-size: 14px; }
table.tokens td, table.tokens th { padding: 6px 4px; text-align: left; border-bottom: 1px solid #e5e7eb; vertical-align: top; }
table.tokens .mono { font-family: ui-monospace, monospace; word-break: break-all; }
button.small { padding: 2px 8px; font-size: 12px; margin: 0 4px 4px 0; }
label.check { display: flex; gap: 8px; align-items: center; }
```

- [ ] **步骤 5：检查**

运行：`node --check fnos/frontend/server-config/app.js`
预期：没有输出（语法正确）。页面的实际交互在任务 13 之后到 NAS 上检查。

- [ ] **步骤 6：提交**

```bash
git add fnos/frontend/server-config
git commit -m "[fnos] server config page: access tokens section, limit settings, warnings"
```

---

### 任务 10：启动脚本（配置项、内部密钥、环境变量、coturn 限流、ulimit）

**文件：**
- 修改：`fnos/crossdesk-server/cmd/common.sh`、`fnos/crossdesk-server/cmd/main`
- 测试：`fnos/scripts/tests/cmd-main-test.sh`

- [ ] **步骤 1：写失败的测试**

先读 `cmd-main-test.sh`，了解它怎么伪造 `crossdesk_server` 和 `turnserver`（假程序会把参数和环境写到文件里）。仿照现有用例，在末尾加用例 14 和 15：

- **用例 14（默认值和环境变量）**：用一份**不含**新键、也**不含** `CD_INTERNAL_KEY` 的 settings.env 启动，断言：
  1. 启动后 settings.env 里多出一行 `CD_INTERNAL_KEY=`，值为 64 位十六进制，文件权限仍是 600；
  2. 假 `crossdesk_server` 收到的环境里有 `CROSSDESK_ALLOW_TOKENLESS=0`、`CROSSDESK_INTERNAL_KEY=<同一个值>`、`CROSSDESK_MAX_CONNECTIONS=500`、`CROSSDESK_HANDSHAKE_SOURCE_PER_MINUTE=60`、`COTURN_CREDENTIAL_TTL_SECONDS=600`；
  3. 假 `turnserver` 的参数里有 `--user-quota=10`、`--total-quota=200`，没有 `--max-bps` 和 `--bps-capacity`。
- **用例 15（限流参数）**：settings.env 里写 `CD_TURN_SESSION_MBPS=8`、`CD_TURN_TOTAL_MBPS=100`、`CD_TURN_DEVICE_QUOTA=0`、`CD_ALLOW_TOKENLESS=1`，断言 turnserver 参数含 `--max-bps=1000000` 和 `--bps-capacity=12500000`，**不含** `--user-quota`；服务端环境里 `CROSSDESK_ALLOW_TOKENLESS=1`。

- [ ] **步骤 2：运行测试确认失败**

运行：`bash fnos/scripts/tests/cmd-main-test.sh`
预期：用例 14、15 FAIL。

- [ ] **步骤 3：实现 common.sh**

`load_settings` 的默认值里加一行：

```bash
  CD_ALLOW_TOKENLESS=0; CD_TURN_SESSION_MBPS=0; CD_TURN_TOTAL_MBPS=0; CD_TURN_DEVICE_QUOTA=10
  CD_TURN_TOTAL_QUOTA=200; CD_MAX_CONNECTIONS=500; CD_CONN_PER_IP_PER_MIN=60; CD_INTERNAL_KEY=""
```

`write_default_settings` 的 heredoc 里，`CD_ADMIN_PASS=` 之后加：

```
CD_ALLOW_TOKENLESS=0
CD_TURN_SESSION_MBPS=0
CD_TURN_TOTAL_MBPS=0
CD_TURN_DEVICE_QUOTA=10
CD_TURN_TOTAL_QUOTA=200
CD_MAX_CONNECTIONS=500
CD_CONN_PER_IP_PER_MIN=60
CD_INTERNAL_KEY=$(openssl rand -hex 32)
```

新增函数（放在 `write_default_settings` 之后）：

```bash
# 老版本升级上来的配置没有内部密钥：补一个（追加一行，保持 600）。load_settings 之后调用。
ensure_internal_key() {
  [ -n "$CD_INTERNAL_KEY" ] && return 0
  [ -f "$SETTINGS" ] || return 0
  CD_INTERNAL_KEY="$(openssl rand -hex 32)"
  ( umask 077; printf 'CD_INTERNAL_KEY=%s\n' "$CD_INTERNAL_KEY" >> "$SETTINGS" )
  chmod 600 "$SETTINGS"
}
```

- [ ] **步骤 4：实现 main**

在启动流程里 `load_settings` 之后、启动任何进程之前调用 `ensure_internal_key`，并加：

```bash
  # 文件数软上限提到硬上限：上游按软上限估算能接的连接数，1024 会把连接数压到 700 多
  ulimit -n "$(ulimit -H -n)" 2>/dev/null || true
```

`start_one crossdesk_server env ...` 的变量列表里加：

```bash
    CROSSDESK_ALLOW_TOKENLESS="$CD_ALLOW_TOKENLESS" CROSSDESK_INTERNAL_KEY="$CD_INTERNAL_KEY" \
    CROSSDESK_MAX_CONNECTIONS="$CD_MAX_CONNECTIONS" CROSSDESK_HANDSHAKE_SOURCE_PER_MINUTE="$CD_CONN_PER_IP_PER_MIN" \
    COTURN_CREDENTIAL_TTL_SECONDS=600 \
```

在 `start_one turnserver ...` 之前加：

```bash
  # 限流：Mbps → 字节/秒（× 125000）；0 表示不限，不传参数
  [ "$CD_TURN_SESSION_MBPS" != 0 ] && turn_args+=(--max-bps="$((CD_TURN_SESSION_MBPS * 125000))")
  [ "$CD_TURN_TOTAL_MBPS" != 0 ] && turn_args+=(--bps-capacity="$((CD_TURN_TOTAL_MBPS * 125000))")
  [ "$CD_TURN_DEVICE_QUOTA" != 0 ] && turn_args+=(--user-quota="$CD_TURN_DEVICE_QUOTA")
  [ "$CD_TURN_TOTAL_QUOTA" != 0 ] && turn_args+=(--total-quota="$CD_TURN_TOTAL_QUOTA")
```

（脚本开了 `set -e` 的话，`[ ... ] && ...` 在条件为假时会让函数返回非零；改用 `if [ ... ]; then ...; fi` 写法。）

- [ ] **步骤 5：确认 coturn 支持这些参数**

运行：`fnos/.build/out/x86_64/bin/turnserver --help 2>&1 | grep -E "max-bps|bps-capacity|user-quota|total-quota"`（路径按 `build-server-bin.sh` 的输出目录调整；没有现成产物就在 chroot 里查 coturn 源码的 `mainrelay.c`）
预期：4 个参数都存在。

- [ ] **步骤 6：运行测试确认通过**

运行：`bash fnos/scripts/tests/cmd-main-test.sh && shellcheck fnos/crossdesk-server/cmd/main fnos/crossdesk-server/cmd/common.sh`
预期：15 个用例全部通过，shellcheck 没有新警告。

- [ ] **步骤 7：提交**

```bash
git add fnos/crossdesk-server/cmd fnos/scripts/tests/cmd-main-test.sh
git commit -m "[fnos] server cmd: access token env, internal key, coturn limits, raise fd limit"
```

---

### 任务 11：crossdesk-server-ctl 和 Linux README

**文件：**
- 修改：`fnos/linux/crossdesk-server-ctl`、`fnos/linux/README.md`

- [ ] **步骤 1：`set` 的键名映射**

在 ctl 里把小写键映射到配置键的地方（已有 `web_port` → `CD_WEB_PORT` 之类的表）加：

```
allow_tokenless      → CD_ALLOW_TOKENLESS
turn_session_mbps    → CD_TURN_SESSION_MBPS
turn_total_mbps      → CD_TURN_TOTAL_MBPS
turn_device_quota    → CD_TURN_DEVICE_QUOTA
turn_total_quota     → CD_TURN_TOTAL_QUOTA
max_connections      → CD_MAX_CONNECTIONS
conn_per_ip_per_min  → CD_CONN_PER_IP_PER_MIN
```

`allow_tokenless` 额外接受 `on/off/yes/no/true/false`，统一换成 `1`/`0` 再交给 `crossdesk-fnos-proxy set` 校验。

- [ ] **步骤 2：`token` 子命令**

```bash
cmd_token() {
  [ "$(id -u)" = 0 ] || die "需要 root"
  "${APP}/bin/crossdesk-fnos-proxy" token "$SETTINGS" "$@"
}
```

在主 `case` 里加 `token) shift; cmd_token "$@" ;;`，帮助文本里加：

```
  token list                      列出访问令牌
  token add <名称>                 新建令牌并显示
  token show <名称|id|前缀>         显示完整令牌
  token revoke|restore|delete <名称|id|前缀>
  token devices <名称|id|前缀>      该令牌登录过的设备
```

- [ ] **步骤 3：`init` 自动建令牌**

`init` 写完配置后：如果服务正在运行（`systemctl is-active --quiet crossdesk-server`，或没有 systemd 时 `cmd/main status` 显示 crossdesk_server 为 running），就执行 `cmd_token add 默认`，忽略“名称已被使用”的错误；否则打印：

```
服务启动后创建第一个访问令牌：
  sudo systemctl enable --now crossdesk-server
  sudo crossdesk-server-ctl token add 默认
```

- [ ] **步骤 4：`info`**

`info` 输出里加：

```bash
  if [ "$CD_ALLOW_TOKENLESS" = 1 ]; then
    echo "⚠ 当前允许不带令牌的客户端连接，任何人都能使用本服务器。关闭：crossdesk-server-ctl set allow_tokenless=0"
  fi
  echo "访问令牌：$("${APP}/bin/crossdesk-fnos-proxy" token "$SETTINGS" list 2>/dev/null | grep -c ' 有效 ' || true) 个有效（crossdesk-server-ctl token list 查看）"
  echo "客户端在“访问令牌”里填令牌；官方原版客户端把地址写成 ${CD_PUBLIC_HOST}/?token=<令牌>"
```

- [ ] **步骤 5：README**

在“Web 控制端的登录密码”一节之前插入新的一节：

```markdown
## 访问令牌

服务器默认**只接受带有效访问令牌的客户端**：没有令牌，或令牌无效、已吊销，连接时就会被拒绝（HTTP 401），拿不到信令和中继。

```bash
sudo crossdesk-server-ctl token add "Cob 的手机"     # 新建并显示令牌
sudo crossdesk-server-ctl token list                 # 列表
sudo crossdesk-server-ctl token revoke "Cob 的手机"  # 吊销：用它的设备立即断开
```

- 新版客户端：在“自定义服务器”的“访问令牌”里填写。
- 官方原版客户端：把服务器地址写成 `desk.example.com/?token=<令牌>`。
- 同一 IP 10 分钟内令牌校验失败 30 次，封禁 10 分钟。
- 临时允许不带令牌的客户端（不建议）：`sudo crossdesk-server-ctl set allow_tokenless=on`。

## 限流

| 配置 | 含义 | 默认 |
|---|---|---|
| `turn_session_mbps` | 单个中继会话带宽上限（Mbps），0 不限 | 0 |
| `turn_total_mbps` | 中继总带宽上限（Mbps），0 不限 | 0 |
| `turn_device_quota` | 每份中继凭据同时占用的分配数，0 不限 | 10 |
| `turn_total_quota` | 中继分配总数，0 不限 | 200 |
| `max_connections` | 信令最大连接数 | 500 |
| `conn_per_ip_per_min` | 每 IP 每分钟新建连接数（20–10000） | 60 |

例如上行 100M 的家庭宽带：`sudo crossdesk-server-ctl set turn_total_mbps=60`。
```

- [ ] **步骤 6：检查**

运行：`shellcheck fnos/linux/crossdesk-server-ctl && bash -n fnos/linux/crossdesk-server-ctl`
预期：没有输出。

- [ ] **步骤 7：提交**

```bash
git add fnos/linux/crossdesk-server-ctl fnos/linux/README.md
git commit -m "[fnos] linux ctl: token subcommands, limit settings, init creates default token"
```

---

### 任务 12：冒烟测试加令牌用例

**文件：**
- 修改：`fnos/scripts/tests/linux-server-smoke.sh`

- [ ] **步骤 1：在管理后台登录检查之后，加“4c. 访问令牌”**

```bash
echo "== 4c. 访问令牌"
ws_code() {  # $1 = 查询串（含 ?），输出握手状态码；101 时 curl 会一直挂着，靠 --max-time 结束
  curl -sk --http1.1 -o /dev/null -w '%{http_code}' --max-time 3 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "https://127.0.0.1:9099/$1" || true
}
crossdesk-server-ctl token add smoke > /tmp/tok.out || fail "token add"
TOK="$(grep -o 'cdt_[A-Za-z0-9_-]\{43\}' /tmp/tok.out | head -1)"
[ -n "$TOK" ] || fail "没拿到令牌"
[ "$(ws_code "")" = 401 ] || fail "不带令牌应 401"
[ "$(ws_code "?token=cdt_bad")" = 401 ] || fail "无效令牌应 401"
[ "$(ws_code "?token=${TOK}")" = 101 ] || fail "有效令牌应 101"
crossdesk-server-ctl token list | grep -q smoke || fail "token list"
# 吊销断开在线连接：后台挂一个连接，吊销后它应在 5 秒内结束
curl -sk --http1.1 -o /dev/null --max-time 30 -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
  "https://127.0.0.1:9099/?token=${TOK}" & HOLD=$!
sleep 2
crossdesk-server-ctl token revoke smoke > /dev/null || fail "token revoke"
for _ in 1 2 3 4 5; do kill -0 "$HOLD" 2>/dev/null || break; sleep 1; done
kill -0 "$HOLD" 2>/dev/null && { kill "$HOLD"; fail "吊销后连接没有断开"; }
[ "$(ws_code "?token=${TOK}")" = 401 ] || fail "吊销后应 401"
crossdesk-server-ctl token restore smoke > /dev/null || fail "token restore"
[ "$(ws_code "?token=${TOK}")" = 101 ] || fail "恢复后应 101"
grep -q "$TOK" /var/lib/crossdesk-server/logs/*.log && fail "日志里出现了完整令牌"
grep -q '^CD_INTERNAL_KEY=[0-9a-f]\{64\}$' /etc/crossdesk-server/settings.env || fail "缺少内部密钥"
# 外部来源带内部密钥无效：用非回环地址访问（本机第一个非回环 IPv4）
EXT_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
if [ -n "$EXT_IP" ]; then
  KEY="$(sed -n 's/^CD_INTERNAL_KEY=//p' /etc/crossdesk-server/settings.env)"
  code="$(curl -sk -o /dev/null -w '%{http_code}' -H "X-CrossDesk-Internal-Key: ${KEY}" "https://${EXT_IP}:9099/api/admin/tokens")"
  [ "$code" = 401 ] || fail "非回环来源带内部密钥应 401，得到 ${code}"
fi
```

`9099` 按脚本里实际使用的信令端口变量替换。如果 `cleanup_procs` 依赖的进程名单要包含 curl，就在 `fail` 前 `kill "$HOLD" 2>/dev/null`。

- [ ] **步骤 2：在“set 改配置”那一步加开关检查**

```bash
crossdesk-server-ctl set allow_tokenless=on > /dev/null || fail "set allow_tokenless"
# 服务会重启；等端口重新监听
sleep 2; wait_listen 9099 t || fail "重启后信令端口没监听"
[ "$(ws_code "")" = 101 ] || fail "开关打开后不带令牌应 101"
[ "$(ws_code "?token=cdt_bad")" = 401 ] || fail "开关打开后无效令牌仍应 401"
crossdesk-server-ctl info | grep -q '允许不带令牌' || fail "info 缺少警告"
crossdesk-server-ctl set allow_tokenless=off turn_total_mbps=50 > /dev/null || fail "set 关开关"
sleep 2; wait_listen 9099 t || fail "重启后信令端口没监听"
pgrep -u crossdesk -a turnserver | grep -q -- '--bps-capacity=6250000' || fail "turnserver 没带总带宽限制"
```

（`run` 前台模式下 `set` 触发的重启方式，参照脚本里现有 `set web_port=0` 那一步的写法。）

- [ ] **步骤 3：提交**

```bash
git add fnos/scripts/tests/linux-server-smoke.sh
git commit -m "[fnos] smoke test: access tokens, revoke disconnect, tokenless switch, relay limit"
```

---

### 任务 13：构建、全量测试、版本号（Claude 执行）

**文件：**
- 修改：`fnos/crossdesk-server/manifest`（`version=1.7.8-cob.10`）
- 修改：`fnos/linux` 和打包脚本里的版本号（如果打包脚本从 manifest 读取，就不用改）

- [ ] **步骤 1：改版本号**

把 `fnos/crossdesk-server/manifest` 的 `version` 改成 `1.7.8-cob.10`。运行 `grep -rn "cob\.9" fnos --include=* | grep -v dist/ | grep -v docs/` 检查是否还有别处要改。

- [ ] **步骤 2：完整构建**

运行：`bash fnos/scripts/build.sh server`
预期：生成 `fnos/dist/fnos/crossdesk-server_1.7.8-cob.10_x86.fpk`（文件名以实际为准），以及 `fnos/dist/linux/` 下 cob.10 的 deb/rpm/tar.gz（amd64 和 arm64）。按保留规则，删掉 cob.8 的产物，并在回复里列出删了哪些。

- [ ] **步骤 3：全部单元测试**

运行：
```bash
fnos/scripts/server-dev.sh test access_gate_test access_token_store_test token_api_test admin_controller_test admin_auth_test
(cd fnos/proxy && go test ./...)
bash fnos/scripts/tests/cmd-main-test.sh
```
预期：全部通过。

- [ ] **步骤 4：冒烟测试（5 种组合）**

```bash
for c in "bullseye-amd64 deb" "bullseye-amd64 tar.gz" "bookworm-test deb" "rocky9-root rpm" "rocky9-root tar.gz"; do
  set -- $c
  bash fnos/scripts/tests/linux-server-smoke.sh "/var/tmp/crossdesk-fnos/$1" fnos/dist/linux/*cob.10*"$( [ "$2" = rpm ] && echo x86_64.rpm || { [ "$2" = deb ] && echo amd64.deb || echo linux_amd64.tar.gz; })" || break
done
```
预期：5 次都输出最后的成功行。

- [ ] **步骤 5：用官方无界面客户端实测**

在 `bookworm-test` 里：装好的服务器运行，`token add real` 拿到令牌，用官方 crossdesk deb（之前验证 cli 分支时用过）以无界面模式启动，`settings set server_host 127.0.0.1/?token=<令牌>`、`server_port 9099`、`self_hosted on`，再按 `status` 确认已上线；然后把令牌改成 `cdt_bad`，确认上不了线，服务端 `token list` 里的最后使用时间也跟着更新。

- [ ] **步骤 6：提交**

```bash
git add fnos/crossdesk-server/manifest
git commit -m "[fnos] server: access tokens and relay limits; 1.7.8-cob.10"
```

推送和装到 NAS 不在本任务里：做完后向用户汇报，由用户决定什么时候推送、什么时候升级 NAS（升级即生效，NAS 上的桌面会掉线，需要按规格第 10 节的清单操作）。
