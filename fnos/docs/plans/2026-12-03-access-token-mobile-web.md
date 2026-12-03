# 访问令牌：手机端、Web 控制端与出包 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 superpowers:subagent-driven-development（推荐）或 superpowers:executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 安卓、iOS、鸿蒙手机版和 Web 控制端都能填写访问令牌；被服务器拒绝时给出明确提示，并且不再自动重试。各平台安装包整理到 `fnos/dist/clients/`。

**架构：** 三个手机端都通过 minirtc 连接，令牌放进 `MiniRtcParams.access_token`（第二份计划已在 minirtc 里实现）；被拒时 minirtc 上报信令状态 7（`MiniRtcSignalUnauthorized`）。Web 控制端不走 minirtc，是浏览器里的 JavaScript：令牌拼进 `signalingUrl` 的 query。浏览器拿不到握手的 HTTP 状态码，所以改用“连续 3 次连接还没建立就被关闭”来判断令牌可能有问题，然后停止重试。Web 控制端的改动做成补丁 `fnos/patches/crossdesk-web-client/`，在组装服务端时打上，因此服务端要升到 `1.7.8-cob.11`。

**技术栈：** Java + JNI（安卓）、Swift + Objective-C++（iOS）、ArkTS + C++（鸿蒙）、原生 JavaScript + `node:test`（Web）、bash（组装与出包）、GitHub Actions。

**规格：** `fnos/docs/specs/2026-12-03-access-token-design.md` 第 8、9 节。前两份计划已完成：服务端（cob.10）和 minirtc、桌面端、命令行（CI 版本 `v1.7.8-1-20261203`）。

---

## 执行约定

同前两份计划：Codex 写代码，Claude 审查、测试、提交（作者 Cob，不加 Claude 署名）。任务 1–4 改动的文件互不重叠，可以**并行**交给 Codex。

以下步骤由 **Claude 执行**：
- 推送和触发 CI（用户已同意本功能的推送流程，每次仍要汇报）；
- 下载产物、签名、整理分发目录；
- 服务端打包与冒烟测试。

各平台都会用到的状态码：minirtc 的 `MiniRtcSignalStatus` 中，`6` 是 `MiniRtcSignalTlsCertError`，`7` 是 `MiniRtcSignalUnauthorized`（CLI 实测日志 `Signal status: 7` 已证实）。

文案已在 `localization/catalog.json` 里，三个手机端的资源也已生成，直接引用中文原文即可：`访问令牌`、`访问令牌（可选）`、`访问令牌无效或缺失，请在设置里检查`。**任务 1–3 不要改 `catalog.json`**。确实需要新文案时，在最终报告里列出来，由 Claude 统一添加并生成。

令牌的合法格式各端统一为：空，或只含 `A-Z a-z 0-9 _ -`、最长 127 个字符。服务器发的令牌是 `cdt_` 加 43 位，客户端不强制前缀，与桌面端的 `ConfigCenter::ValidAccessToken` 一致。

## 文件结构

| 文件 | 职责 |
|---|---|
| `apps/android/native/rtc_bridge.cpp` | `nCreate` 多接收一个 `token` 参数，填进 `MiniRtcParams.access_token` |
| `apps/android/app/src/main/java/cn/crossdesk/mobile/NativeSession.java` | 构造参数加令牌；状态 7 的处理 |
| `apps/android/app/src/main/java/cn/crossdesk/mobile/MainActivity.java` | 设置页令牌输入框、保存到 `SharedPreferences("settings")` 的 `token`、状态标签、`serverKey()` 包含令牌 |
| `apps/ios/CrossDeskMobile/RemoteSessionModel.swift` | `SignalServerConfiguration.accessToken`；状态 7 |
| `apps/ios/CrossDeskMobile/ContentView.swift` | 设置页令牌输入框 |
| `apps/ios/CrossDeskMobile/Bridge/CrossDeskRTCBridge.{h,mm}` | `configureWithSignalHost:signalPort:accessToken:`；`MakeParams` 传令牌 |
| `apps/harmony/native/mobile_session.cpp` | `start` 指令读 `token`，填进参数 |
| `apps/harmony/entry/src/main/ets/mobile/MobileController.ets`、设置页 `.ets` | 保存、发送令牌；状态 7 提示 |
| `fnos/patches/crossdesk-web-client/0001-access-token.patch` | Web 控制端改动（由 `fnos/.build/web-dev` 导出） |
| `fnos/scripts/web-dev.sh` | Web 补丁的 init / export / test 工作流 |
| `fnos/scripts/assemble-server.sh` | 组装时打补丁 |
| `fnos/scripts/collect-clients.sh` | 下载 CI 产物，签安卓包，整理到 `fnos/dist/clients/<版本>/` |

---

### 任务 1：安卓

**文件：**
- 修改：`apps/android/native/rtc_bridge.cpp`（第 62、301、379–390 行附近）
- 修改：`apps/android/app/src/main/java/cn/crossdesk/mobile/NativeSession.java`（第 88、110、216、441 行附近）
- 修改：`apps/android/app/src/main/java/cn/crossdesk/mobile/MainActivity.java`（第 141、563、630–640、703–707、878–897 行附近）

- [ ] **步骤 1：原生层**

`Session` 结构体（第 62 行）的字符串成员里加 `token`。`nCreate` 的签名在 `jstring port` 之后加 `jstring token`：

```cpp
extern "C" JNIEXPORT jlong JNICALL JNI_METHOD(nCreate)(
    JNIEnv* env, jclass, jobject owner, jstring host, jint port, jstring token, jstring identity,
    jstring log_path, jstring certificates, jstring trust_key, jboolean controller_only) {
  ...
    s->host = String(env, host); s->port = port; s->token = String(env, token);
```

组装参数处（第 301 行之后）加：

```cpp
  std::snprintf(p.access_token, sizeof(p.access_token), "%s", s->token.c_str());
```

令牌不要写进任何日志。

- [ ] **步骤 2：NativeSession**

- 构造函数改成 `NativeSession(Context context, String host, int port, String token, String remote, String password, Listener listener)`，保存到 `private final String token;`（`null` 当作 `""`）。
- 第 110 行改为 `nCreate(this, host, port, token, identity, ...)`；第 441 行的 native 声明同步加上 `String token`。
- 第 216 行 `if (status == 6) fail(...)` 之前加：

```java
                    if (status == 7) { fail(L10n.tr("访问令牌无效或缺失，请在设置里检查")); return; }
```

这样做是因为 `fail()` 会关闭这个会话，不会再重试（minirtc 收到 401 后本来也不会自动重连）。

- [ ] **步骤 3：MainActivity**

- 第 141 行读取配置时加 `token=preferences.getString("token","");`，并新增字段 `private String token="";`。
- 第 563 行和第 883 行的 `new NativeSession(this,host,port,...)` 改为 `new NativeSession(this,host,port,token,...)`。
- `serverKey()` 的返回值里加上令牌（例如 `host+":"+port+"#"+token.hashCode()`）。这样改了令牌之后 `ensureSignaling()` 会重新连接。先用 `grep -n "serverKey()" MainActivity.java` 看它的实现，再改。公告缓存的 `announcementServer` 也用 `serverKey()`：改令牌会清空公告，这可以接受。
- 设置页（第 633 行 `number=field(...)` 那一行）：在端口输入框之后加令牌输入框：

```java
EditText tokenField=field(L10n.tr("访问令牌（可选）"),InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD);tokenField.setText(custom?token:"");ui.gap(inputs,8);inputs.addView(tokenField,ui.size(-1,48));
```

  `saveServer(address,number)` 的两处调用（“完成”按钮和 `backAction`）都改为 `saveServer(address,number,tokenField)`。
- 关闭“使用自定义服务器”时（第 636 行），在恢复默认地址的同时把令牌清空：`token="";` 并且 `putString("token","")`。
- `saveServer` 增加第三个参数，在端口校验之后加：

```java
String value2=tokenField.getText().toString().trim();
if(value2.length()>127||!value2.matches("[A-Za-z0-9_-]*")){tokenField.setError(L10n.tr("访问令牌无效或缺失，请在设置里检查"));return false;}
token=value2;
```

  保存时一并 `putString("token",token)`。
- 状态标签（第 897 行）：`signalError` 里含有“访问令牌”时，显示 `L10n.tr("访问令牌无效或缺失，请在设置里检查")`（红色）。实现方式：先看 `signalError` 是怎么赋值的（`grep -n "signalError=" MainActivity.java`）。如果它来自 `NativeSession.fail()` 的文字，那么步骤 2 的文字就会原样带过来，判断 `signalError.contains("访问令牌")` 即可。

- [ ] **步骤 4：静态检查**

本机没有安卓 SDK，编译放在任务 6 的 CI 里。这里先确认改动都接上了：

```bash
grep -n "nCreate" apps/android/native/rtc_bridge.cpp apps/android/app/src/main/java/cn/crossdesk/mobile/NativeSession.java
grep -n "new NativeSession(" apps/android/app/src/main/java/cn/crossdesk/mobile/*.java
```

预期：native 签名、Java 声明、调用处三者的参数顺序一致（host, port, token, identity, …）；所有 `new NativeSession(` 都是 7 个参数。还要用 `grep -rn "new NativeSession(" apps/android` 确认没有别的调用处（例如 `RemoteSessionService.java`）漏改。

- [ ] **步骤 5：提交**

```bash
git add apps/android && git commit -m "[fnos] android: access token setting, pass to minirtc, unauthorized message"
```

---

### 任务 2：iOS

**文件：**
- 修改：`apps/ios/CrossDeskMobile/RemoteSessionModel.swift`（第 273–298 行、第 584–620 行、第 1419 行、第 1491 行附近）
- 修改：`apps/ios/CrossDeskMobile/ContentView.swift`（第 1069–1130 行、第 1225–1260 行附近）
- 修改：`apps/ios/CrossDeskMobile/Bridge/CrossDeskRTCBridge.h`、`CrossDeskRTCBridge.mm`（第 99、516、663–705 行附近）

- [ ] **步骤 1：配置结构**

`SignalServerConfiguration` 改为：

```swift
struct SignalServerConfiguration: Equatable {
    let host: String
    let signalPort: Int
    var accessToken: String = ""

    var historyEndpoint: String { CrossDeskRTCBridge.historyEndpoint(host, port: signalPort) }
    var history: ConnectionHistory { ConnectionHistory(endpoint: historyEndpoint) }

    static let official = Self(host: "api.crossdesk.cn", signalPort: 9099)
    private static let customServerKey = "crossdesk.mobile.custom-signal-server"

    static func validAccessToken(_ token: String) -> Bool {
        token.utf8.count <= 127 && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    static func loadCustom() -> Self? {
        guard let saved = UserDefaults.standard.dictionary(forKey: customServerKey),
              let host = (saved["host"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let port = saved["port"] as? Int, (1...65535).contains(port) else { return nil }
        let token = (saved["token"] as? String) ?? ""
        return Self(host: host, signalPort: port, accessToken: validAccessToken(token) ? token : "")
    }

    static func saveCustom(_ server: Self?) {
        if let server {
            UserDefaults.standard.set(["host": server.host, "port": server.signalPort, "token": server.accessToken], forKey: customServerKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customServerKey)
        }
    }
}
```

令牌存在 UserDefaults 里，与服务器地址放在同一处，和规格一致。历史记录仍然只按地址和端口区分，不含令牌。

- [ ] **步骤 2：桥接层**

- `CrossDeskRTCBridge.h`：`configureWithSignalHost:signalPort:` 改为 `- (void)configureWithSignalHost:(NSString *)host signalPort:(NSInteger)signalPort accessToken:(NSString *)accessToken;`。
- `.mm`：`RTCState` 加 `std::string access_token;`（第 99 行旁边）。在 `configureWith...` 里取出 `accessToken.UTF8String`（`nil` 当作空串），“是否没变”的判断加上 `self->_state->access_token == token_value`，赋值处加 `self->_state->access_token = token_value;`。第 983 行清空 `signal_host` 的地方同样清空 `access_token`。
- `MakeParams` 里 `signal_server_ip` 之后加：

```objc
  CopyCString(params.access_token, sizeof(params.access_token), state.access_token);
```

- 用 `grep -rn "configureWithSignalHost" apps/ios` 找出所有调用处，都传入 `server.accessToken`（服务器是官方地址时传 `""`）。

- [ ] **步骤 3：状态 7**

`RemoteSessionModel.swift` 第 1419 行的 `case 6:` 之后加：

```swift
        case 7: signalStatus = NSLocalizedString("访问令牌无效或缺失，请在设置里检查", comment: ""); signalHasError = true
```

第 1491 行的 `case 6:` 是另一处状态分支，看清它的用途：如果是控制连接的状态处理，也给 7 加上同样的提示，并结束这次连接。

- [ ] **步骤 4：设置页**

`ContentView.swift`：
- 加 `@State private var customServerToken: String`，初始化为 `server?.accessToken ?? ""`。
- 在端口 `TextField`（第 1127 行）之后，仿照它的写法加一个 `SecureField(NSLocalizedString("访问令牌（可选）", comment: ""), text: $customServerToken)`，并设 `.textInputAutocapitalization(.never)`、`.autocorrectionDisabled()`。
- 第 1228 行清空字段时也清空令牌。
- `validateAndApplyServerConfiguration()` 的端口校验之后加：

```swift
        let token = customServerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SignalServerConfiguration.validAccessToken(token) else {
            serverConfigurationError = NSLocalizedString("访问令牌无效或缺失，请在设置里检查", comment: "")
            return
        }
        customServerToken = token
```

  最后一行改为 `session.setCustomServer(SignalServerConfiguration(host: host, signalPort: portNumber, accessToken: token))`。
- 只改了令牌也要触发重连：`setCustomServer` 里的 `guard server != customServer` 会因为 `Equatable` 自动比较令牌，无需另改。确认 `setCustomServer` 之后会调用 `configureWithSignalHost...`。

- [ ] **步骤 5：静态检查**

本机没有 Xcode，编译放在任务 6 的 CI 里。

```bash
grep -rn "configureWithSignalHost" apps/ios
grep -n "accessToken" apps/ios/CrossDeskMobile/*.swift apps/ios/CrossDeskMobile/Bridge/*
```

预期：声明、实现和所有调用处都带 `accessToken:`。

- [ ] **步骤 6：提交**

```bash
git add apps/ios && git commit -m "[fnos] ios: access token setting, pass to minirtc, unauthorized message"
```

---

### 任务 3：鸿蒙手机版

**文件：**
- 修改：`apps/harmony/native/mobile_session.cpp`（第 237、300 行附近，以及信令状态回调 `Signal`）
- 修改：`apps/harmony/entry/src/main/ets/mobile/MobileController.ets`（第 53、168、232、250–256 行附近，以及处理身份信令状态的地方）
- 修改：显示服务器设置的 `.ets` 页面（用 `grep -rln "saveSettings(" apps/harmony/entry/src/main/ets` 找）

鸿蒙 PC 版用的是桌面端共享界面，第二份计划已经覆盖，这里不改。

- [ ] **步骤 1：原生层**

- 成员加 `std::string token_;`。
- `Execute` 的 `start` 分支（第 300 行）加 `token_=v.value("token","");`。
- `Parameters()` 中 `signal_server_ip` 之后加 `std::snprintf(p.access_token,sizeof(p.access_token),"%s",token_.c_str());`。

- [ ] **步骤 2：ArkTS**

- 状态对象（第 53 行附近）加 `token: string = '';`。
- 第 168 行读配置时加 `this.state.token = this.store.text('token', '');`。
- 第 232 行 `start` 消息加 `token: this.state.token,`。
- `saveSettings(server: string, port: string, token: string)` 增加校验 `/^[A-Za-z0-9_-]{0,127}$/`，不合法时设置错误提示 `tr("访问令牌无效或缺失，请在设置里检查")`，并按该函数现有的失败处理方式返回；合法则 `this.store.put('token', token); this.state.token = token;`，再按现有流程重连。
- 找到身份连接（不是控制连接）的信令状态处理（`grep -n "status === 6\|signal" MobileController.ets`，与第 598 行控制连接的分支区分开）。状态为 7 时，在首页状态区显示 `tr("访问令牌无效或缺失，请在设置里检查")`，用错误样式，与 TLS 错误（状态 6）一样处理。
- 设置页：在端口输入框之后加 `TextInput({ placeholder: tr("访问令牌（可选）"), text: ... }).type(InputType.Password)`，保存时把值传给 `saveSettings` 的第三个参数。

- [ ] **步骤 3：静态检查**

```bash
grep -rn "saveSettings(" apps/harmony/entry/src/main/ets
grep -n "token" apps/harmony/native/mobile_session.cpp
```

预期：所有 `saveSettings(` 调用都是 3 个参数。鸿蒙的编译需要 DevEco 工具链，见任务 7。

- [ ] **步骤 4：提交**

```bash
git add apps/harmony && git commit -m "[fnos] harmony mobile: access token setting, pass to minirtc, unauthorized message"
```

---

### 任务 4：Web 控制端补丁

**文件：**
- 创建：`fnos/scripts/web-dev.sh`
- 在开发副本 `fnos/.build/web-dev`（git 仓库，标签 `base`）里修改：`web_client.js`、`index.html`、`tests/web_client_signaling_test.js`
- 导出：`fnos/patches/crossdesk-web-client/0001-access-token.patch`

- [ ] **步骤 1：开发副本脚本**

```bash
#!/bin/bash
# Web 控制端补丁的开发流程：init 建开发副本，test 跑上游的 node 测试，export 导出补丁
set -euo pipefail
FNOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${FNOS_DIR}/upstream/crossdesk-web-client"
DEV="${FNOS_DIR}/.build/web-dev"
PATCHES="${FNOS_DIR}/patches/crossdesk-web-client"
case "${1:-}" in
  init)
    rm -rf "$DEV"; mkdir -p "$DEV"
    (cd "$SRC" && git archive HEAD) | tar -x -C "$DEV"
    cd "$DEV" && git init -q && git add -A && git -c user.name=Cob -c user.email=Cob@88.com commit -qm base && git tag base
    for p in "$PATCHES"/*.patch; do [ -e "$p" ] && git apply "$p"; done; echo "开发副本：$DEV" ;;
  test)
    cd "$DEV" && node --test tests/ ;;
  export)
    mkdir -p "$PATCHES"; cd "$DEV" && git add -A && git diff --cached base -- . ':!tests' > "$PATCHES/0001-access-token.patch"
    echo "已导出 $PATCHES/0001-access-token.patch（$(wc -l < "$PATCHES/0001-access-token.patch") 行）" ;;
  *) echo "用法：$0 init|test|export" >&2; exit 2 ;;
esac
```

补丁不包含 `tests/`，因为组装时会删掉 `tests` 目录。测试只在开发副本里跑。

运行：`bash fnos/scripts/web-dev.sh init && bash fnos/scripts/web-dev.sh test`
预期：上游已有测试全部通过（以此为基线）。

- [ ] **步骤 2：写失败的测试**

在 `fnos/.build/web-dev/tests/web_client_signaling_test.js` 末尾加测试，用文件里现成的 `createClient()` 辅助函数。它的 `elements` 和 `localStorage` 模拟要能提供 `access-token` 输入框和存储；如果 `createClient` 没有 `localStorage`，就在辅助函数里加一个简单的 `Map` 实现。

```js
test("signaling URL carries the saved access token", async () => {
  const client = createClient({ storage: { "crossdesk.accessToken": "cdt_abc-_1" } });
  await settle();
  assert.match(client.sockets[0].url, /[?&]token=cdt_abc-_1(&|$)/);
});

test("no token parameter when none is saved", async () => {
  const client = createClient();
  await settle();
  assert.doesNotMatch(client.sockets[0].url, /token=/);
});

test("three closes before open stop reconnecting and show the token hint", async () => {
  const client = createClient({ storage: { "crossdesk.accessToken": "cdt_bad" } });
  await settle();
  for (let i = 0; i < 3; i++) {
    const socket = client.sockets.at(-1);
    socket.dispatchEvent(new Event("close"));   // 未触发 open 就关闭
    client.runTimers();                          // 触发重连定时器（按 createClient 实际提供的方法名调整）
    await settle();
  }
  assert.equal(client.sockets.length, 3);        // 第 3 次失败后不再新建连接
  assert.match(client.feedback(), /访问令牌/);
});
```

`createClient` 的参数、`sockets`、计时器推进和读取提示文字的方法，都以该测试文件里的实际实现为准。缺什么就在辅助函数里补什么，并保持上游已有测试不变。`MockSocket` 默认 `readyState = OPEN`，并且可能会自动触发 `open`；“关闭前未打开”的用例需要能关掉自动 `open`，按实际代码处理。

运行：`bash fnos/scripts/web-dev.sh test`
预期：新加的 3 个测试失败，其余通过。

- [ ] **步骤 3：实现**

`web_client.js`：

```js
const ACCESS_TOKEN_KEY = "crossdesk.accessToken";
const ACCESS_TOKEN_PATTERN = /^[A-Za-z0-9_-]{0,127}$/;
const TOKEN_SUSPECT_FAILURES = 3;
let preOpenFailures = 0;
let tokenSuspected = false;

function loadAccessToken() {
  try {
    const value = window.localStorage?.getItem(ACCESS_TOKEN_KEY) || "";
    return ACCESS_TOKEN_PATTERN.test(value) ? value : "";
  } catch (err) { return ""; }
}

function signalingUrlWithToken(base, token) {
  if (!token) return base;
  const url = new URL(base);
  url.searchParams.set("token", token);
  return url.toString();
}
```

- `connectSignaling` 里 `new WebSocket(CONFIG.signalingUrl)` 改为 `new WebSocket(signalingUrlWithToken(CONFIG.signalingUrl, loadAccessToken()))`。另外两处使用 `CONFIG.signalingUrl` 的地方（第 1530、1677 行，用于显示和会话记录）保持不变，不要带令牌。
- 在这个 socket 的 `open` 事件里加 `socket.crossdeskOpened = true; preOpenFailures = 0; tokenSuspected = false;`。
- 在 `close` 事件里，原有的 `scheduleReconnect("socket_closed")` 之前加：

```js
    if (!socket.crossdeskOpened && ++preOpenFailures >= TOKEN_SUSPECT_FAILURES) {
      tokenSuspected = true;
      loginRejected = true;            // 复用上游“停止自动重连”的开关
      setSignalingConnectionState(SignalingConnectionState.disconnected);
      setConnectionFeedback("无法连接服务器：访问令牌可能无效、已吊销或未填写，也可能是网络问题。请检查访问令牌后点击连接重试。", "error");
      return;
    }
```

  `error` 事件之后浏览器还会触发 `close`，所以只在 `close` 里计数，`error` 里不计数。
- `retrySignalingNow()` 里同时清零：`preOpenFailures = 0; tokenSuspected = false;`。用户点击“连接”时，如果 `tokenSuspected` 为真，先调用 `retrySignalingNow()`（在 `connect()` 开头处理）。

`index.html`：在密码输入框那个 `<div class="option">` 之后加：

```html
              <div class="option">
                <label for="access-token">访问令牌（可选）</label>
                <input
                  id="access-token"
                  type="password"
                  value=""
                  placeholder="自托管服务器发放的令牌，没有可不填"
                  autocomplete="off"
                  maxlength="127"
                />
              </div>
```

`web_client.js` 的 `elements` 里加 `accessTokenInput: document.getElementById("access-token")`。页面加载时把 `loadAccessToken()` 的值填进去。它的 `change` 事件处理：值合法就写入 localStorage（空值则 `removeItem`），然后调用 `retrySignalingNow()`；值不合法就 `setConnectionFeedback("访问令牌只能包含字母、数字、_ 和 -", "error")`，不保存。这个输入框不属于设备 ID 和密码的必填校验，不要让 `updateConnectAvailability` 依赖它。

- [ ] **步骤 4：运行测试**

运行：`bash fnos/scripts/web-dev.sh test`
预期：全部通过。

- [ ] **步骤 5：导出补丁并接入组装**

运行：`bash fnos/scripts/web-dev.sh export`

`fnos/scripts/assemble-server.sh` 第 43 行 `cp -a ...` 之后加：

```bash
for p in "${FNOS_DIR}/patches/crossdesk-web-client/"*.patch; do
  [ -e "$p" ] || continue
  patch -d "${APPD}/share/web-client" -p1 --forward --quiet < "$p" || die "Web 控制端补丁打不上：$(basename "$p")"
done
```

然后检查：

```bash
bash fnos/scripts/assemble-server.sh >/dev/null && grep -c 'id="access-token"' fnos/crossdesk-server/app/share/web-client/index.html
```

预期输出 `1`（组装产物的路径以脚本里 `APPD` 的实际值为准）。

- [ ] **步骤 6：提交**

```bash
git add fnos/scripts/web-dev.sh fnos/scripts/assemble-server.sh fnos/patches/crossdesk-web-client
git commit -m "[fnos] web client: access token field and token-suspect stop (patch)"
```

---

### 任务 5：服务端 1.7.8-cob.11（Claude 执行）

Web 控制端随服务端一起分发，所以服务端要重新打包。

- [x] **步骤 1：版本号**

`fnos/crossdesk-server/manifest` 的 `version` 改为 `1.7.8-cob.11`（通用 Linux 包的版本号如果单独存放，一并修改：`grep -rn "1.7.8-cob.10" fnos --include=*.sh --include=manifest --include=*.md`）。

- [x] **步骤 2：打包**

运行：`bash fnos/scripts/build.sh server && bash fnos/scripts/build.sh linux-server`
预期：产出 `fnos/dist/fnos/crossdesk-server-1.7.8-cob.11.fpk` 和 `fnos/dist/linux/` 下 cob.11 的 deb、rpm、tar.gz（amd64、arm64 各一份）。打包脚本会自动只保留最新 2 个版本，并在输出里列出删掉的旧包，要把删除情况汇报给用户。

- [x] **步骤 3：冒烟测试**

运行：`bash fnos/scripts/tests/linux-server-smoke.sh`，组合与 cob.10 相同（Debian 12 deb；Debian 11 deb 和 tar.gz；Rocky 9 rpm 和 tar.gz）。另外检查装好后 `/opt/crossdesk-server/share/web-client/index.html` 里有 `id="access-token"`。

- [x] **步骤 4：Web 控制端的浏览器实测**

本机如果有 Chromium（`which chromium chromium-browser google-chrome`），就用无头模式加 Puppeteer 或 `--remote-debugging-port` 打开装好的 Web 控制端，填入有效令牌和错误令牌，各截图一张，确认提示文字。如果没有浏览器，就在最终报告里写明，由用户在 NAS 升级后用电脑浏览器实测。

- [x] **步骤 5：提交**

```bash
git add fnos/crossdesk-server/manifest && git commit -m "[fnos] server: 1.7.8-cob.11 (web client access token)"
```

---

### 任务 6：CI 编译手机端（Claude 执行）

- [x] **步骤 1：推送并触发**

推送到全部远端（遵守推送规则）。最后一个提交的信息里带 `[skip ci]`，避免按默认版本号自动跑一遍。然后手动触发 `build.yml`（`desktop_version=1.7.8`、`patch=2`），产物版本为 `v1.7.8-2-<日期>`，对应 cob.2。安卓、iOS 由 `build.yml` 里的 `build-android`、`build-ios` 任务编译（第一份 CI 已证实会产出 `crossdesk-android-arm64-unsigned-*`、`crossdesk-ios-arm64-unsigned-*`）。

- [ ] **步骤 2：等待并排错**

所有任务结束后，失败的任务下载日志，交给 Codex 修改，再推送重跑。

---

### 任务 7：出包（Claude 执行）

- [x] **步骤 1：安卓签名工具**

使用本机 `/config/.local/android-build-tools/android-16/` 的 Android Build Tools 36.1.0，已用 CI 的 APK 验证 `zipalign` 和 `apksigner`。

- [x] **步骤 2：自用签名密钥**

```bash
mkdir -p /config/.local/crossdesk-signing && chmod 700 /config/.local/crossdesk-signing
keytool -genkeypair -keystore /config/.local/crossdesk-signing/android.p12 -storetype PKCS12 \
  -alias crossdesk -keyalg RSA -keysize 4096 -validity 36500 -dname "CN=Cob, O=Cob" \
  -storepass:file /config/.local/crossdesk-signing/android.pass
```

`android.pass` 用 `openssl rand -base64 24` 生成，权限 600。密钥和密码只放在这个目录里，**不进仓库、不进文档**。以后升级安装包必须使用同一把密钥，这一点要告诉用户，并建议用户自己另外备份这两个文件。

- [x] **步骤 3：整理脚本 `fnos/scripts/collect-clients.sh`**

参数是 CI 的运行 ID 和版本号（例如 `v1.7.8-2-20261204`）。脚本做这些事：
1. 用 GitHub API 下载该运行的产物：Windows 安装包和便携版、macOS arm64/x64、Linux amd64/arm64（deb）、安卓 unsigned、iOS unsigned，每个放进单独的空目录解压；
2. 安卓：先 `zipalign -P 16 4` 保持 CI 要求的 16 KB 原生库对齐，再用 `apksigner sign --ks .../android.p12 --ks-pass file:.../android.pass` 签名，最后验证签名和对齐；
3. iOS：如果产物已经是 `.ipa` 就直接用；如果是 `.app`，就打成 `Payload/CrossDesk.app` 结构的 `.ipa`；
4. 全部放到 `fnos/dist/clients/<版本>/`，生成 `SHA256SUMS`；
5. 保留最新 2 个版本目录，删除更旧的目录，并打印删除了哪些。

令牌、GitHub 凭据都不能写进脚本或文件。凭据在运行时通过 `git credential fill` 获取。

- [ ] **步骤 4：鸿蒙**

鸿蒙手机版和 PC 版的编译需要 DevEco Studio 或 Command Line Tools，而下载需要华为账号登录，必须由用户本人操作。到这一步时询问用户：要么下载好 macOS 版命令行工具交给我，装进 `mac-build` 虚拟机编译未签名的 `.hap`；要么这次先跳过鸿蒙。用户同意之前不要动 NAS。

- [ ] **步骤 5：记录**

把产物清单（文件名、大小、sha256）追加到本计划末尾的“出包记录”。发布到哪里（GitHub Release、Gitea）按全局“发版平台默认规则”**先问用户**，本计划不自动发布。

---

## 出包记录

- 服务端 `1.7.8-cob.11` 已生成一个飞牛 FPK，以及 amd64、arm64 的 deb、rpm、tar.gz。包目录保留了 `cob.10` 与 `cob.11`。
- amd64 的五组冒烟测试均通过，覆盖 Debian 12 的 deb、Debian 11 的 deb 和 tar.gz，以及 Rocky 9 的 rpm 和 tar.gz。五组均检查了安装后的 Web 令牌输入框、握手鉴权、配置重启和卸载。
- Chrome 实测使用安装在 Debian 12 测试环境的 `cob.11`。错误令牌在三次握手失败后显示提示并停止重连。改用有效令牌后信令握手返回 101，连接按钮恢复可用。截图在 `fnos/dist/verification/`。
- `fnos` 的 `084fe256` 已同步到五个配置的推送远端。GitHub Actions 手动构建输入为 `desktop_version=1.7.8`、`patch=2`。安卓与 iOS 的编译任务均通过。[CI 运行记录](https://github.com/mawanglin/crossdesk/actions/runs/47087493002)

- Windows x64、Linux amd64/arm64、macOS x64 的构建通过。macOS arm64 在首次运行及两次单项重跑中都因托管 runner 容量不足而取消，编译未启动。因该产物缺失，完整整理目录尚未生成。
- 下表的 10 个文件已下载到 `fnos/dist/clients/v1.7.8-2-20261203-partial/` 并通过 SHA-256 验证。安卓 APK 已校验签名和 16 KB 对齐。iOS IPA 需签名后安装。鸿蒙 HAP 等待 DevEco 工具。

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `crossdesk-android-arm64-signed-v1.7.8-2-20261203.apk` | 29671586 | `07bfca2b1ba6027c21015ab02f60938afb60380c01ea6c168e3d3d5400b7c870` |
| `crossdesk-ios-arm64-unsigned-v1.7.8-20261203.ipa` | 9875398 | `44b3aa77359ebc2e28d233334223997531573e23355a0701e7f0c10de00ec29e` |
| `crossdesk-ios-arm64-unsigned-v1.7.8-20261203.zip` | 14097247 | `1e5a1dff1bbf21ce8add4e8863ed4cb5da2845e9e93739df064b265c56ced2ae` |
| `crossdesk-linux-amd64-v1.7.8-2-20261203.deb` | 22544076 | `29f5b61aad8a942ac6b7a8cbf88c3157b71850b7662adfd1233b6ea6855a70e6` |
| `crossdesk-linux-arm64-v1.7.8-2-20261203.deb` | 20753336 | `d17dab0ee553a650a7e107fc12114905722361a32592b8ce112a1dfb2a0204b6` |
| `crossdesk-macos-x64-v1.7.8-2-20261203.pkg` | 31281067 | `49d436ccac5d26b05bbea917fc88a637dc5a30d32a5d4c4543d279181ef120ef` |
| `crossdesk-virtual-desktop-xfce-linux-amd64-v1.7.8-2-20261203.deb` | 22544132 | `caceaa3a7a830c76d8fe7957cf926739b9872aba333a929e30569cc902824a6f` |
| `crossdesk-virtual-desktop-xfce-linux-arm64-v1.7.8-2-20261203.deb` | 20753388 | `fdf0990d59db4031afcda98a653df688e24df75f1c180bf13763fd1d295b3d8b` |
| `crossdesk-win-x64-portable-v1.7.8-2-20261203.zip` | 28369318 | `c2e7020c273d46f6968dc23201a584312e5798f250ca93556b425c7720ce0193` |
| `crossdesk-win-x64-v1.7.8-2-20261203.exe` | 20214772 | `9d43fee9c2d2f21f9bf60f52fb677b5530654ee87333f63949d308ade52afec7` |
