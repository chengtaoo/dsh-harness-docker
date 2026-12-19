# DeepSeek Harness Windows 离线桌面版与 Docker 多用户部署

**Windows 11 x64** 请看 [桌面版说明](desktop/README.md)。下载 [Release 附件](https://github.com/chengtaoo/dsh-harness-docker/releases) 中的离线 ZIP，完整解压后双击 `win-unpacked\DeepSeek Harness.exe`。桌面版基于 `0.3.0-rc.4`，独立运行，无需 Docker。下文为服务器版说明。

> **非官方项目**。这是社区对 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)（`dsh`）的第三方容器化封装，
> 由使用者自行维护，**与 DeepSeek AI 无隶属或背书关系**。`dsh` 本身采用 MIT 许可证，本项目在其之上增加了授权网关与多用户隔离。
> 请勿使用 DeepSeek 的商标或品牌标识暗示官方关联。

当前 Docker 默认版本已更新为官方 `dsh-v0.3.0-rc.2`。Windows x64 桌面离线构建脚本位于 [`desktop/`](desktop/)，源码固定到官方提交并提供 GitHub Actions 构建入口。

把 DeepSeek 官方开源的 `dsh` 打包成带授权的 Docker 镜像，
部署在没有互联网的内网服务器上，通过浏览器分发给同事使用。

- **镜像**：`dsh-harness:0.3.0-rc.2`（基于官方 npm 发布包 `@deepseek-ai/dsh@0.3.0-rc.2`）
- **授权**：授权码 + 登录会话，SQLite 存储，无需额外数据库
- **隔离**：每位同事拥有独立的 dsh 实例、独立会话历史、独立工作目录
- **离线**：所有依赖已固化进镜像，运行时不需要任何外网访问

---

<details>
<summary><b>English summary</b> (click to expand)</summary>

A licence-gated, offline-deployable Docker packaging of
[DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh`),
an open-source agent harness by DeepSeek AI.

**Unofficial.** This is a third-party packaging, not affiliated with or endorsed by DeepSeek AI.
`dsh` itself is MIT-licensed; this project adds a licence gateway and per-user isolation on top.

**Why a gateway is needed.** `dsh web` is single-user by design: one process means one session
list, one workspace and one `DSH_HOME`, and the launch token it prints is regenerated on every
start, so it cannot be handed to colleagues as a password. The gateway here authenticates users
against a licence store, starts **one isolated `dsh` process per licence key**, and performs
dsh's token exchange server-side so browsers never see it.

**Features**

- Licence-key login with SQLite storage (no external database)
- Per-user isolation: separate process, `DSH_HOME`, session history and workspace
- Per-user model configuration that survives instance recycling
- Fully offline: no runtime internet access required (`--network none` verified)
- Works against any OpenAI-compatible endpoint on an intranet (vLLM / SGLang / Ollama / one-api)
- Ship as a single `docker load`-able tarball or a registry image

**One dsh limitation this works around.** dsh offers its settings subsystem only to pages
opened from a loopback hostname, so colleagues reaching the UI by IP get an inert Models page.
`GATEWAY_ENABLE_LAN_SETTINGS=1` has the gateway correct that judgement as it serves the client
bundle. The flag guards no security boundary, and every user already owns a separate instance —
see §5.5.

**Quick start**

```bash
# Pull from Docker Hub (public image), or: docker load -i dsh-harness-0.1.5-rc.1.tar.gz
docker pull dockertest416/dsh-harness:0.1.5-rc.1
docker tag dockertest416/dsh-harness:0.1.5-rc.1 dsh-harness:0.1.5-rc.1

cp .env.example .env && vi .env      # set DSH_LLM_BASE_URL and DSH_LLM_MODEL
docker compose up -d
docker compose exec dsh dsh-license add --label "alice" --days 365
```

Then open `http://<server>:8080` and enter the licence key.
See the Chinese documentation below for the full guide.

</details>

---

## 一、交付物清单

| 文件 | 作用 |
|---|---|
| `Dockerfile` | 镜像定义 |
| `auth/gateway.mjs` | 授权网关：登录校验、按授权码拉起独立实例、反向代理 |
| `auth/admin.mjs` | 授权码管理命令行（容器内 `dsh-license`） |
| `auth/lib.mjs` | SQLite 授权库读写 |
| `auth/render-config.mjs` | 把环境变量渲染成 dsh 配置 |
| `auth/capture-proxy.mjs` | 诊断代理：记录 dsh 发给模型服务的完整请求（排查模型侧问题用） |
| `entrypoint.sh` | 容器启动脚本 |
| `docker-compose.yml` | 推荐的单容器多用户部署编排 |
| `.env.example` | 环境变量模板 |
| `examples/default-preset-ptc.cordis.yml` | 预设覆盖示例：把默认预设改为 PTC |
| `build.sh` | 构建并导出离线 tar 包 |
| `dist/dsh-harness-0.1.5-rc.1.tar.gz` | **可直接导入的镜像包**（适合内网离线分发） |
| `dockertest416/dsh-harness` | Docker Hub **公开**仓库，标签 `0.1.5-rc.1` 与 `latest` |
| `_probe/accept.mjs` | 部署后自检脚本：登录、代理、`/api`、WebSocket 全链路 |
| `_probe/diagnose-endpoint.sh` | 模型端点逐项诊断 |
| `_probe/replay-bisect.sh` | 用真实请求体逐项剥离，定位被拒字段 |
| `_probe/mock-llm.mjs` | 本地模拟 OpenAI 端点，没有模型服务时可用于自测 |

`_probe/` 只是测试脚手架，不会被打进镜像（已在 `.dockerignore` 中排除）。

---

## 二、架构与设计取舍

```
同事浏览器
    │  http://<服务器IP>:8080
    ▼
┌─────────────────────────────────────────────────────────┐
│ 容器 dsh-harness                                         │
│                                                          │
│  ┌────────────────────────────────────────────────────┐ │
│  │ 授权网关 :8080  ← 唯一对外暴露的进程                │ │
│  │  · 校验授权码、签发登录 Cookie                       │ │
│  │  · 按授权码路由到对应用户实例                        │ │
│  └───────┬──────────────────┬─────────────────────────┘ │
│          │                  │                            │
│    127.0.0.1:3101      127.0.0.1:3102                    │
│    ┌─────▼─────┐        ┌─────▼─────┐                    │
│    │ dsh web   │        │ dsh web   │   ← 仅监听回环     │
│    │ 张三      │        │ 李四      │                    │
│    ├───────────┤        ├───────────┤                    │
│    │home 独立  │        │home 独立  │                    │
│    │目录 独立  │        │目录 独立  │                    │
│    └───────────┘        └───────────┘                    │
└─────────────────────────────────────────────────────────┘
```

### 为什么要加这一层网关

dsh 自身**没有多用户概念**，直接暴露会踩三个坑：

1. **只有一个「用户」**。一个 `dsh web` 进程 = 一份会话列表、一份工作目录、一份配置。
   所有连上来的浏览器共享同一份数据，同事之间能互相看到甚至改动对方的会话和文件。
   → 网关按授权码为每人拉起**独立进程**，各自独立的 `DSH_HOME` 与工作目录。

2. **没有可分发的凭证**。dsh 启动时打印的 `?token=...` 是**每次启动随机生成**的，
   打印在容器日志里，重启就变，无法当作固定密码发给同事。
   → 网关在**服务端**完成 token 兑换并保管换来 Cookie，浏览器全程接触不到它。
   同事只面对授权码，与 dsh 内部机制完全解耦。

3. **`--host 0.0.0.0` 被官方明确禁止**（官方理由是"会把远程代码执行能力暴露到网络"）。
   → 网关让 dsh 只监听 `127.0.0.1`，由网关承担对外暴露和鉴权，正好符合官方预期的部署姿势。

### 隔离强度

| 项目 | 是否隔离 |
|---|---|
| 会话历史 | ✅ 每人独立 `DSH_HOME/sessions` |
| 工作目录 | ✅ `/workspace/<备注>-<授权码后缀>` |
| 模型凭证与设置 | ✅ 每人独立 `settings.yaml` / `.credentials.yaml` |
| 登录体系 | ✅ 每人独立 dsh 会话密钥 |
| **容器本身的算力** | ❌ 共享同一台服务器的 CPU / 内存 |

> 隔离的是**数据与工作区**，不是**算力**。同事之间无法看到对方的内容，
> 但一个人跑重任务会占用共同的 CPU。如果需要连算力也隔离，见 §8.3。

---

## 三、快速开始（在服务器上）

**方式一**：从 Docker Hub 拉取（服务器能访问 Docker Hub 时，公开仓库无需登录）

```bash
docker pull dockertest416/dsh-harness:0.1.5-rc.1
docker tag dockertest416/dsh-harness:0.1.5-rc.1 dsh-harness:0.1.5-rc.1
```

**方式二**：离线导入 tar 包（内网无外网时）

假设你已经拿到 `dsh-harness-0.1.5-rc.1.tar.gz`。

```bash
docker load -i dsh-harness-0.1.5-rc.1.tar.gz
```

然后继续：

```bash
# 2. 准备目录与配置
mkdir -p /opt/dsh && cd /opt/dsh
#   把 docker-compose.yml、.env.example 复制过来
cp .env.example .env
vi .env                      # 至少改 DSH_LLM_BASE_URL 和 DSH_LLM_MODEL

# 3. 启动
docker compose up -d

# 4. 给自己发一个授权码
docker compose exec dsh dsh-license add --label "管理员" --days 3650 --max-devices 5
```

浏览器打开 `http://<服务器IP>:8080`，输入上一步输出的授权码即可进入。

> 授权码显示形如 `DSH-8BWA-BGEF-EA3D-B86V`。输入时不区分大小写和横线，
> 漏掉 `DSH-` 前缀也能识别。

---

## 四、离线部署完整流程

### 4.1 在有互联网的机器上构建

```bash
cd dsh-docker
./build.sh 0.1.5-rc.1
```

产物在 `dist/`：

```
dsh-harness-0.1.5-rc.1.tar.gz
dsh-harness-0.1.5-rc.1.tar.gz.sha256
```

### 4.2 传输到内网

用你们既有的方式（U 盘、跳板机、内网文件服务器）把 `dist/` 下的两个文件传进去。

**务必校验完整性**：

```bash
sha256sum -c dsh-harness-0.1.5-rc.1.tar.gz.sha256
```

### 4.3 在内网服务器上导入并启动

```bash
docker load -i dsh-harness-0.1.5-rc.1.tar.gz
docker images | grep dsh-harness     # 确认导入成功
```

然后按 §三 的步骤 2–4 启动。

### 4.4 验证部署

```bash
# 健康检查：应返回 gateway ok
curl -s http://127.0.0.1:8080/__auth/healthz

# 确认模型配置正确（应打印你的内网地址和模型名）
docker compose exec dsh sh -c 'cat /data/users/*/dsh-home/settings.yaml | head -20'
```

**完整自检**（推荐在正式交付给同事前跑一次）。
先按 §六 发一个测试授权码，然后用自检脚本验证登录、代理、接口与 WebSocket 全链路：

```bash
node _probe/accept.mjs 8080 DSH-XXXX-XXXX-XXXX-XXXX 测试
```

预期输出七项 `PASS`：

```
PASS  [测试] 未登录访问被拦截
PASS  [测试] 授权码登录成功
PASS  [测试] 专属实例已就绪
PASS  [测试] Web UI 正常返回
PASS  [测试]  /api 通过信任围栏
PASS  [测试] 未授权 WebSocket 被拒
PASS  [测试] 授权 WebSocket 建立成功
```

这些检查覆盖了内网部署中最容易出问题的环节：
容器到模型服务的连通性、dsh 的 Host/Origin 信任围栏、以及长连接代理。

> 自检脚本需要 Node.js 18+。若运维机上没有，也可以在能访问该地址的任意机器上执行，
> 把 `8080` 换成实际端口即可。没有真实模型服务时，可先用 `_probe/mock-llm.mjs` 起一个模拟端点，
> 验证整条链路是否通畅。

---

## 五、模型接入配置（重点）

### 5.1 最小配置

只需要在 `.env` 里改两项：

```ini
DSH_LLM_BASE_URL=http://10.0.0.5:8000/v1
DSH_LLM_MODEL=deepseek-chat
```

支持 vLLM、SGLang、Ollama、Xinference、one-api、FastChat 等任何 OpenAI 格式服务，
也支持 DeepSeek 官方 API。

**关于 `/v1` 后缀**——两种服务端实现不一样，这是最容易填错的地方：

| 服务端 | 地址写法 |
|---|---|
| 官方 DeepSeek API | `https://api.deepseek.com`（**不带** `/v1`） |
| 自建推理服务 | `http://10.0.0.5:8000/v1`（**通常要带**） |

判断方法：在能访问该服务的机器上执行下面这条，返回模型列表的地址就是对的。

```bash
curl -H "Authorization: Bearer 你的密钥" https://api.deepseek.com/models
```

### 5.1.1 使用 DeepSeek 官方 API

官方 API 的模型名与自建服务不同，且**官方模型名会随版本更新**，以
[官方文档](https://api-docs.deepseek.com/quick_start/pricing) 为准。
截至本文撰写时（2026-09）为 `deepseek-flash` 与 `deepseek-v4-pro`：

```ini
DSH_LLM_BASE_URL=https://api.deepseek.com
DSH_LLM_API_KEY=sk-你的密钥
DSH_LLM_MODEL=deepseek-flash
DSH_LLM_MODELS=deepseek-flash:DeepSeek Flash,deepseek-v4-pro:DeepSeek V4 Pro
DSH_LLM_PROVIDER_LABEL=DeepSeek 官方
DSH_LLM_CONTEXT_WINDOW=1048576
DSH_LLM_MAX_TOKENS=8192
DSH_LLM_SUPPORTS_DEVELOPER_ROLE=false
DSH_LLM_MAX_TOKENS_FIELD=max_tokens
DSH_LLM_THINKING_FORMAT=deepseek
```

> ⚠️ 官方 API 走公网。如果你的服务器是**完全离线**的内网环境，这条路径不可用，
> 必须改用内网自建模型服务。容器需要能出网访问 `api.deepseek.com`。

### 5.1.2 `docker-compose.yml` 与 `.env` 的分工

本方案有两个配置文件，职责严格分开，不要混用：

| 文件 | 放什么 | 是否进 git |
|---|---|---|
| `docker-compose.yml` | **结构**：镜像、端口、挂载、变量名 | ✅ 会提交到公开仓库 |
| `.env` | **值**：模型地址、密钥、容量参数 | ❌ 已被 `.gitignore` 排除 |

**为什么必须这样分**：`docker-compose.yml` 是仓库的一部分，任何人都能看到。
密钥一旦写进那里，`git push` 就等于把密钥公开发布。放进不被跟踪的 `.env` 才能避免。

**工作机制**：Docker Compose 启动时会自动读取同目录的 `.env`，
用它替换 compose 文件里的 `${变量名}`。这里有两个很常见的误解：

- ❌ **`.env` 不会自动传进容器**。它只用于替换 compose 文件里的占位符；
  要让变量真正进入容器，必须在 compose 里显式写 `environment:`（本方案已经写好）。
- ❌ **compose 里没有 `${}` 时，`.env` 完全不起作用**。
  如果你把配置写成了字面值，那么改 `.env` 不会有任何效果，且不会有任何报错提示。

**改配置的正确姿势**：只编辑 `.env`，然后重建容器。

```bash
vi .env
docker compose up -d      # 重建容器使新值生效
```

### 5.2 配置是怎么生效的

容器启动时会校验配置并失败即停（不会出现"能启动但一用就报错"）。
每位同事首次登录时，会基于同一份环境变量为他生成独立的
`/data/users/<用户>/dsh-home/settings.yaml`：

```yaml
llm-pi-ai:
  providers:
    intranet:
      displayName: 内网 DeepSeek
      apiKeyEnv: DSH_INTRANET_LLM_KEY
      api: openai-completions
      baseURL: http://10.0.0.5:8000/v1
      models:
        - id: deepseek-chat
          contextWindow: 131072
          maxTokens: 8192
      compat:
        supportsDeveloperRole: false
        maxTokensField: max_tokens
agent-default-model:
  provider: intranet
  model: deepseek-chat
```

> 这个文件由环境变量生成，**每次重启会覆盖**。
> 若你希望手工精调或让同事在网页里改模型设置，删掉文件首行的
> `# Generated by dsh-docker from environment variables.` 注释即可——
> 网关识别到该标记消失后就不再覆盖它。

### 5.3 兼容性排错（内网部署最容易卡在这里）

多数内网推理服务只实现了 OpenAI 协议的子集。按报错对症调整：

| 现象 | 调整 |
|---|---|
| 400，提示不识别 `developer` role | `DSH_LLM_SUPPORTS_DEVELOPER_ROLE=false`（默认已是） |
| 400，提示 `max_tokens` 不是有效参数 | `DSH_LLM_MAX_TOKENS_FIELD=max_completion_tokens` |
| 400，提示上下文超限 | 调小 `DSH_LLM_CONTEXT_WINDOW`，要与服务端实际配置一致 |
| 400，提示输出长度超限 | 调小 `DSH_LLM_MAX_TOKENS` |
| 401 / 403 | 检查 `DSH_LLM_API_KEY`；服务端若不做校验，随便填一个占位值 |
| 连接被拒 | 容器内能否解析该主机名？建议直接用 IP。见 §9.3 |

**先用 curl 在容器里直接验证模型服务**，能快速定位是模型侧还是 dsh 侧的问题：

```bash
docker compose exec dsh curl -s http://10.0.0.5:8000/v1/models
docker compose exec dsh curl -s http://10.0.0.5:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"deepseek-chat","messages":[{"role":"user","content":"hi"}],"max_tokens":16}'
```

### 5.4 暴露多个模型给同事切换

```ini
DSH_LLM_MODELS=deepseek-chat:DeepSeek Chat,deepseek-reasoner:DeepSeek R1
DSH_LLM_MODEL=deepseek-chat
```

第一个为默认模型，同事可在网页的模型选择器里切换。

---

### 5.5 同事能否自行配置模型？

dsh 自带「设置 → 模型」页面。因为本方案为每位同事分配了**独立的 `DSH_HOME`**，
同事的修改只会写进他自己的 `settings.yaml`，不会影响别人，也不会影响你 `.env` 里的配置。

**但这里有一个 dsh 自身的限制，必须知道。**

#### ⚠️ 非回环访问时，配置页默认不可用

dsh 内部有这样一段判断：

```js
isLoopback: transport?.ownsHost === true || pageLocation === void 0
          || isLoopbackHostname(pageLocation.hostname)
```

`pageLocation` 就是浏览器地址栏。然后：

```js
persistence = isLoopback ? 'host' : 'memory'   // 非回环 → memory
```

`memory` 模式下配置加载函数会**直接返回、什么都不做**，于是页面报：

> 加载提供方目录失败: settings are unavailable in this browser

| 同事的访问方式 | isLoopback | 配置页 |
|---|---|---|
| `http://localhost:8080` | true | ✅ 正常 |
| `http://内网IP:8080` | false | ❌ 报错 |

**这跟模型、端口、HTTP/HTTPS、容器化都无关**，纯粹由"用 IP 访问"触发。
注意：自己在本机用 `localhost` 测试时**发现不了**这个问题，必须用内网 IP 测。

#### 开启方案：让网关修正这一判断

在 `.env` 里加一行即可：

```ini
GATEWAY_ENABLE_LAN_SETTINGS=1
```

网关会在把客户端代码发给浏览器时，把上面那段判断改成 `isLoopback: true`。
`isLoopback` 在 dsh 中**只被配置页和通用设置页读取**，不守护任何安全边界；
且每位同事本就是独立实例、独立 `DSH_HOME`，改的只是自己的配置。

**这个补丁的代价要说清楚**：

- 它改写的是 dsh 的**生成代码**，属于版本相关的适配
- dsh 升级后如果那行代码变了，补丁会**自动失效并回退为原样**（不会把页面弄坏），
  此时需要重新确认匹配串。网关日志会打印 `LAN settings patch applied` 或 `off`
- 关闭该开关时，返回给浏览器的代码与官方**逐字节一致**

**验证是否生效**：

```bash
# 容器日志应显示 enabled
docker compose logs dsh | grep 'LAN settings'

# 拉取客户端代码，确认已被改写
curl -s -b <你的cookie> "http://<服务器>:<端口>/plugins/??@deepseek-ai/dsh-client-connection/client.js" | grep -c 'isLoopback: true,'
```

#### ⚠️ 首次启用后，老用户需要硬刷新一次

dsh 用 `public, max-age=31536000, immutable` 发送客户端代码（因为其 URL 带构建版本号），
而本补丁改的是**内容**、URL 不变，`&rev=` 又不能改（dsh 会拒绝不匹配的版本号）。

后果：**在启用补丁之前访问过的浏览器，会把未打补丁的代码缓存一年**，
启用补丁后它不来取新的，看起来就像"补丁没生效、报错和之前一样"。

网关已对补丁后的响应改用 `no-cache` + ETag（浏览器必定重新校验，未变化时走 304
不产生实际流量），所以**新访问者不会再遇到这个问题**。但已经被缓存过的那批浏览器
需要一次性操作：

- 让同事按 **`Ctrl + Shift + R`**（硬刷新）一次即可，之后自动走 `no-cache`
- 或者用无痕窗口验证：无痕下正常 → 确认就是缓存问题

> 排查时容易误判：服务端日志显示 `patch applied`、`curl` 拉到的也是改写后的字节，
> 但浏览器仍用旧副本。**判断标准是浏览器实际执行了什么，不是服务端返回了什么。**

#### 如果你不想用补丁

不开这个开关也能用，只是同事改不了模型设置：

| 功能 | 同事能否使用 |
|---|---|
| 对话、写代码 | ✅ 正常 |
| 输入框敲 `/model` 切换模型 | ✅ 通常可用（走会话模型目录，不走配置页） |
| 设置 → 模型页面 | ❌ 不可用 |

你在 `.env` 里用 `DSH_LLM_MODELS` 配好要开放的模型即可，同事用 `/model` 切换。

#### 配置归属规则（与补丁无关，一直有效）

配置的归属是这样划分的：

| 配置 | 归属 | 行为 |
|---|---|---|
| `settings.yaml`<br>（模型列表、默认模型、兼容开关） | **同事自己** | 首次登录时由 `.env` 生成一份初始值；之后同事在界面上的修改**永久保留** |
| `.credentials.yaml` 中被 `DSH_LLM_API_KEY` 指定的密钥 | **管理员** | 每次启动都从 `.env` 刷新，便于你集中轮换泄露的密钥 |
| 其他密钥（同事自己新增的 provider 所用的 key） | 同事自己 | 保留不动 |

**你想收回配置权**时，在 `.env` 里加一行：

```ini
DSH_CONFIG_OVERWRITE=1
```

这样每次启动都会用 `.env` 重新生成 `settings.yaml`，同事的本地修改会被覆盖，
界面上也就改不动了。**只想重置某一个人的配置**，删掉他的文件即可：

```bash
docker compose exec dsh rm /data/users/<目录名>/dsh-home/settings.yaml
docker compose restart dsh
```

> ⚠️ 一个容易踩的坑：dsh 的配置写入器**会保留注释**，所以无法靠"注释还在不在"
> 判断文件是自动生成的还是被改过的。早期实现按这个判断去覆盖，结果同事在界面上
> 改的模型在实例回收后**静默丢失**（不报错、无提示）。现在改为一旦文件存在就不再覆盖。
> 回归测试见 `_probe/test-settings-persist.sh`。

## 六、授权码管理

所有命令通过 `docker compose exec dsh dsh-license <子命令>` 执行，**容器运行中即可操作，无需重启**。

### 6.1 常用操作

```bash
# 新增：有效期 365 天，最多 2 台设备同时在线
docker compose exec dsh dsh-license add --label "张三" --days 365 --max-devices 2

# 新增：永久有效、不限设备
docker compose exec dsh dsh-license add --label "李四"

# 新增：自定义授权码
docker compose exec dsh dsh-license add --label "王五" --key DSH-TEAM-2026-DEMO-0001 --days 90

# 查看全部
docker compose exec dsh dsh-license list

# 吊销（立即阻断访问）
docker compose exec dsh dsh-license revoke DSH-8BWA-BGEF-EA3D-B86V

# 恢复
docker compose exec dsh dsh-license restore DSH-8BWA-BGEF-EA3D-B86V

# 彻底删除
docker compose exec dsh dsh-license remove DSH-8BWA-BGEF-EA3D-B86V

# 导出全部授权码（便于登记造册）
docker compose exec dsh dsh-license export
```

### 6.2 参数说明

| 参数 | 含义 |
|---|---|
| `--label` | 备注，同时用作该用户工作目录名的一部分 |
| `--days N` | N 天后过期；省略或 `0` 表示永久 |
| `--max-devices N` | 允许同时在线的浏览器会话数；`0` 或省略表示不限 |
| `--key` | 指定授权码内容；省略则随机生成 |

### 6.3 查看在线情况与审计

```bash
# 当前在线会话
docker compose exec dsh dsh-license sessions

# 踢下线（按授权码或会话 ID 前缀）
docker compose exec dsh dsh-license kick DSH-8BWA-BGEF-EA3D-B86V

# 操作审计（登录、失败、实例回收等）
docker compose exec dsh dsh-license audit --limit 50
```

### 6.4 吊销的实际效果

- **访问**：立即阻断。被吊销的同事下一次请求就会被弹回登录页。
- **实例**：最多 60 秒内被回收（网关每分钟巡检一次）。
- **数据**：工作目录和会话历史**保留**，不会删除。若需彻底清除，见 §9.2。

---

## 七、日常运维

### 7.1 日志

```bash
docker compose logs -f dsh              # 网关日志
docker compose exec dsh tail -f /data/logs/dsh-张三-XXXXX.log   # 某位用户的 dsh 日志
```

每位用户的 dsh 输出单独记录在 `/data/logs/dsh-<用户>.log`，便于排查个体问题。

### 7.2 数据布局

```
/data/
├── auth.db                    # 授权库（SQLite）
├── instances.json             # 当前实例状态快照
├── logs/                      # 日志
│   ├── dsh-张三-XXXXX.log
│   └── dsh-李四-XXXXX.log
└── users/
    └── 张三-XXXXX/
        ├── dsh-home/          # 该用户的 DSH_HOME
        │   ├── settings.yaml
        │   ├── .credentials.yaml
        │   └── sessions/      # 会话历史
        ├── home/              # 该用户的 HOME
        └── ...

/workspace/
└── 张三-XXXXX/                # 该用户的工作目录
```

### 7.3 备份

需要备份的只有两处：

```bash
# 授权库（含所有授权码与审计记录）
docker compose exec dsh dsh-license export > licenses-backup.txt
docker run --rm -v dsh-data:/data -v $(pwd):/backup alpine \
  tar czf /backup/dsh-data-$(date +%F).tar.gz -C /data auth.db

# 用户工作目录
tar czf workspaces-$(date +%F).tar.gz workspaces/
```

会话历史位于 `/data/users/*/dsh-home/sessions/`，若要保留请一并备份 `dsh-data` 卷。

### 7.4 升级到新的 dsh 版本

```bash
./build.sh 0.1.6        # 在有外网的机器上构建新版本
# 传输到内网后：
docker load -i dsh-harness-0.1.6.tar.gz
# 修改 docker-compose.yml 中的 image 标签
docker compose up -d
```

`/data` 卷不受影响，授权码和用户数据都会保留。

### 7.5 调整容量

```ini
GATEWAY_MAX_INSTANCES=20    # 同时在线人数上限
GATEWAY_IDLE_MINUTES=15     # 闲置多久回收实例
GATEWAY_SESSION_TTL_HOURS=24 # 登录态保持时长
```

改完 `docker compose up -d` 生效。

**内存估算**（实测值，非估算）：

| 状态 | 占用 |
|---|---|
| 无人在线（仅网关） | 约 90 MB |
| 每个在线用户 | 约 600 MB |

每个用户是一个完整的 dsh 进程，加载了大量插件，因此单实例开销不小。
按 `100MB + 在线人数 × 600MB` 估算，默认 `GATEWAY_MAX_INSTANCES=10`
对应约 **6GB** 内存。服务器内存紧张时请调小该值——用户闲置后实例会被回收，
内存随之释放，下次登录再自动拉起。

---

## 八、安全说明

### 8.1 已经做到的

- dsh 进程只监听 `127.0.0.1`，无法绕过网关直接访问
- dsh 内部的启动 token 与签名 Cookie 由网关在服务端保管，浏览器不可见
- 登录 Cookie 带 `HttpOnly`，具备防篡改 HMAC 签名
- 授权码校验用索引查询，登录失败有频率限制（5 分钟内 10 次）
- 登录、失败、吊销、实例回收均写入审计表
- 每位同事的工作目录独立，容器内文件权限为 `0700`

### 8.2 需要你注意的

1. **网关本身是明文 HTTP**。内网若不完全可信，建议在前面加一层 HTTPS。
   nginx 示例：

   ```nginx
   server {
     listen 443 ssl;
     server_name dsh.intranet;
     ssl_certificate     /etc/ssl/dsh.crt;
     ssl_certificate_key /etc/ssl/dsh.key;

     location / {
       proxy_pass http://127.0.0.1:8080;
       proxy_http_version 1.1;
       proxy_set_header Host $host;
       proxy_set_header Upgrade $http_upgrade;
       proxy_set_header Connection "upgrade";
       proxy_read_timeout 3600s;   # 长连接，勿用默认 60s
       proxy_buffering off;        # SSE 需要
     }
   }
   ```

2. **dsh 的 Agent 具备执行 shell 命令和读写文件的能力**。
   它的沙箱默认把写入限制在各自的工作目录内（`workspace-write`），
   敏感操作会向浏览器发起确认。请勿设置 `DSH_PERMISSION_MODE=danger-full-access`，
   那会关闭全部确认并对所有用户生效。

3. **工作目录属主是 root**。容器以 root 运行，`./workspaces/` 下的文件在宿主机上属主为 root。
   如需调整，把 `docker-compose.yml` 里的挂载改为你希望的属主目录，并相应调整容器用户。

4. **授权码等同于身份凭证**。请像对待密码一样分发（建议一对一发送），
   并利用 `--max-devices` 限制同时在线数。怀疑泄露时立即 `revoke` 并补发。

### 8.3 如果需要连算力也隔离

当前方案共享容器算力。若某位同事的任务会影响他人，可以改为**一人一容器**：

```bash
docker run -d --name dsh-zhangsan -p 8081:8080 \
  -v dsh-data-zhangsan:/data -v /srv/code/zhangsan:/workspace \
  --cpus 2 --memory 4g \
  -e DSH_LLM_BASE_URL=http://10.0.0.5:8000/v1 \
  -e DSH_LLM_MODEL=deepseek-chat \
  dsh-harness:0.1.5-rc.1
```

此时可以关闭网关的授权（每人独占容器，靠端口和网络策略控制），
或保留授权用于审计。用 `--cpus` / `--memory` 精确限制每人用量。

---

## 九、常见问题

### 9.1 同事打开页面显示「正在准备工作环境」

这是正常的：每位同事首次登录时，网关要为他拉起一个专属实例。
容器启动时已在后台预热过模块缓存，正常情况下 **约 7–10 秒**即可进入。
页面每 3 秒自动刷新，无需手动操作。

若超过 2 分钟仍未进入：

```bash
docker compose logs dsh | tail -30
docker compose exec dsh cat /data/logs/dsh-<用户名>.log | tail -40
```

常见原因是模型地址填错导致启动校验未通过。另外，实例是**串行启动**的——
如果多位同事在同一秒内首次登录，后一位会等前一位启动完成，属正常排队。

### 9.2 想彻底删除某位同事的数据

```bash
docker compose exec dsh dsh-license remove DSH-XXXX-XXXX-XXXX-XXXX
docker compose exec dsh rm -rf /data/users/<目录名> /workspace/<目录名>
```

（先 `dsh-license list` 确认目录名，形如 `张三-MAWHP`。）

### 9.3 容器内连不上内网模型服务

1. 确认用的是 IP 而非主机名——容器有自己的 DNS，内网域名通常解析不了。
   必须用域名时，给 `dsh` 服务加 `extra_hosts`：

   ```yaml
   extra_hosts:
     - "vllm.intranet:10.0.0.5"
   ```

2. 从容器内部测试连通性：

   ```bash
   docker compose exec dsh curl -v http://10.0.0.5:8000/v1/models
   ```

3. 确认服务器本身的防火墙允许容器网段访问模型服务端口。

### 9.4 页面能打开但发消息报错

先看该用户的 dsh 日志 `docker compose exec dsh tail -50 /data/logs/dsh-<用户>.log`。
多数是 §5.3 的兼容性问题。也可在网页的「设置 → 模型」里确认 provider 是否为 `intranet`。

### 9.5 修改了 `.env` 后配置没生效

生成过的 `settings.yaml` 不会被覆盖。要么删掉它让容器重新生成：

```bash
docker compose exec dsh rm /data/users/<目录名>/dsh-home/settings.yaml
docker compose restart dsh
```

要么直接编辑该文件（编辑后可长期保留，不再被覆盖）。

### 9.6 授权库损坏或想重置

```bash
docker compose down
docker run --rm -v dsh-data:/data alpine rm -f /data/auth.db
docker compose up -d
```

**注意**：这会清除全部授权码和审计记录，用户工作目录不受影响。
操作前建议先 `dsh-license export` 备份授权码清单。

---

### 9.7 某些推理服务上部分预设无法使用

**现象**：同事能登录、能选模型，但一发消息就报 422，例如：

```
Messages token length must be in (0, 1048576], but got 0.
```

**原因**：不同**智能体预设**发送给模型服务的请求形状不同。

| 预设 | 工具呈现方式 | 对推理服务的要求 |
|---|---|---|
| 标准 / 创造 | 逐个独立的 OpenAI 工具定义（各带完整 JSON Schema） | 较高 |
| PTC | 同样的工具集，但以**生成的 SDK** 形式交给模型 | 较低 |
| 极简 | 不发送任何工具 | 最低 |

部分推理服务（实测遇到的是华为昇腾 **MindIE Server**）无法处理第一种形状，
但对 PTC 的形状完全接受。**这不是本方案的缺陷，也不是容器问题**。

**诊断方法**：先确认是哪一个环节。本项目的 `_probe/` 提供了两个工具：

```bash
# 1) 逐项二分：定位是哪个字段被拒
bash _probe/replay-bisect.sh http://你的模型地址/v1 你的密钥

# 2) 抓真实请求：dsh 直连模型服务，网关看不到这些请求
docker exec -d dsh node /app/auth/capture-proxy.mjs \
  --target http://你的模型地址 --port 1080
# 然后把 .env 的地址临时改为 http://127.0.0.1:1080/v1 并重启，复现后看 /data/logs/captured/
```

**两种解决方向**：

1. **换预设**（最快）。把默认预设改为 PTC，功能不减：

   ```bash
   docker cp examples/default-preset-ptc.cordis.yml dsh:/data/overlays/
   docker compose restart dsh
   ```

2. **换适配层**（根治）。在模型服务前加一层与官方 API 完全兼容的网关，
   使其能接受完整的工具定义。实测这样处理之后四种预设都能正常工作。

> 注意：`_probe/diagnose-endpoint.sh` 早期版本用 `node` 生成测试载荷，
> 在未装 Node 的服务器上会产出空载荷导致**假阳性**。该问题已修复，
> 现在载荷为空时会跳过而非发送。

## 十、环境变量全表

| 变量 | 默认值 | 说明 |
|---|---|---|
| `DSH_IMAGE` | `dsh-harness:0.1.5-rc.1` | 镜像名。用仓库镜像时改为 `dockertest416/dsh-harness:0.1.5-rc.1` |
| `DSH_PORT` | `8080` | 宿主机对外端口（容器内始终是 8080） |
| `DSH_LLM_BASE_URL` | **必填** | 模型服务地址。官方 API 不带 `/v1`，自建服务通常要带 |
| `DSH_LLM_API_KEY` | `sk-intranet` | 模型服务密钥 |
| `DSH_LLM_MODEL` | `deepseek-flash` | 默认模型 ID |
| `DSH_LLM_MODELS` | 空 | 界面可切换的模型，逗号分隔，可写 `id:显示名` |
| `DSH_LLM_PROVIDER_LABEL` | `模型服务` | 界面上显示的服务名 |
| `DSH_LLM_CONTEXT_WINDOW` | `131072` | 上下文窗口 |
| `DSH_LLM_MAX_TOKENS` | `32768` | 单次最大输出 |
| `DSH_LLM_SUPPORTS_DEVELOPER_ROLE` | `false` | 兼容开关 |
| `DSH_LLM_MAX_TOKENS_FIELD` | `max_tokens` | 兼容开关。留空则用 dsh 默认的 `max_completion_tokens` |
| `DSH_LLM_THINKING_FORMAT` | 空 | 仅 DeepSeek 系模型设为 `deepseek` |
| `DSH_LLM_REASONING_EFFORT` | 空 | `off` / `low` / `high` / `max` |
| `GATEWAY_ENABLE_LAN_SETTINGS` | 未设置 | 设为 `1` 修复非回环访问时配置页不可用（见 §5.5） |
| `DSH_CONFIG_OVERWRITE` | 未设置 | 设为 `1` 则每次启动都用 `.env` 重写用户配置（收回配置权） |
| `GATEWAY_PORT` | `8080` | 容器内监听端口（一般不必改） |
| `GATEWAY_SESSION_TTL_HOURS` | `12` | 登录态时长 |
| `GATEWAY_IDLE_MINUTES` | `30` | 闲置回收实例的阈值 |
| `GATEWAY_MAX_INSTANCES` | `10` | 同时在线人数上限（每人约 600MB 内存） |
| `GATEWAY_WORKSPACE_ROOT` | `/workspace` | 工作目录根 |
| `GATEWAY_INSTANCE_PORT_BASE` | `3100` | 内部实例端口起始值 |
| `GATEWAY_AUTH_DISABLED` | 未设置 | 设为 `1` 关闭授权（**仅调试用**） |
| `DSH_PERMISSION_MODE` | `workspace-write` | 沙箱模式，**不要**设为 `danger-full-access` |

---

## 十一、已验证项

本方案在交付前已完成以下实测（Docker Desktop / Linux 容器 / Node 24）：

- 镜像构建、容器启动、配置预检（配置错误会在启动时即失败，不会拖到用时才暴露）
- 授权码生成／列表／吊销／恢复／删除／审计
- 登录流程：正确码通过、错误码拒绝、大小写与横线容错、漏输前缀容错、失败频率限制
- 未登录访问拦截、登录后正常加载 Web UI
- `/api` 接口穿透（dsh 的 Host/Origin 信任围栏）
- WebSocket 升级代理（`/api/remote.mux`，未授权返回 401，已授权返回 101）
- 模型链路：真实调用 OpenAI 兼容端点并取得回复
- **多用户隔离**：两个授权码 → 两个独立实例、独立端口、独立 `DSH_HOME`、独立工作目录
- **吊销生效**：访问立即阻断、实例在一个巡检周期内回收、其他用户不受影响
- **闲置回收**：实测 95 秒回收（60 秒阈值 + 巡检周期），进程清零，用户数据保留
- **断网启动**：以 `--network none` 完全断网运行，容器正常启动、实例就绪、Web UI 正常加载
- **离线分发**：`docker save` → `docker load` 全流程验证，导入耗时约 13 秒
- **文档流程**：按 README 的 compose 步骤从零部署并跑通全部验收项
- **配置持久化**：用户在界面上改的模型配置，实例回收重启后仍然保留（`_probe/test-settings-persist.sh`）
- **非回环设置页修复**：开关关闭时返回字节与官方一致；开启时精确改写该判断（原始判断残留 0 次）
- **发布镜像**：删除全部本地镜像 → 匿名拉取 → 检查内容 → 启动 → 功能验证，五步全过

各项的实测脚本保存在 `_probe/`，可随时复跑。

---

## 十二、更新记录

### 2026-09 内网实测后的修复

在内网（华为昇腾 MindIE Server + 自建网关）实际部署后，发现并修复了以下问题：

| 问题 | 现象 | 处理 |
|---|---|---|
| **非回环访问配置页不可用** | 同事用 IP 访问时「设置 → 模型」报 `settings are unavailable in this browser`；用 localhost 测试发现不了 | 新增 `GATEWAY_ENABLE_LAN_SETTINGS=1` 开关，网关在发送客户端代码时修正该判断（§5.5） |
| **界面配置静默丢失** | dsh 的配置写入器保留注释，导致"标记注释判断归属"失效，同事改的模型在实例回收后被覆盖 | 改为文件存在即不覆盖；新增 `DSH_CONFIG_OVERWRITE=1` 作为管理员管控开关 |
| **部分预设报 422** | 标准 / 创造预设被 MindIE 拒绝，PTC / 极简正常 | 属后端兼容性，非本方案问题；提供 `_probe/` 诊断工具与预设切换方案（§9.7） |
| **诊断脚本假阳性** | 脚本用 `node` 生成载荷，服务器未装 Node 时发出空 body，被误读为服务端拒绝 | 改为纯 bash 构造；载荷为空时跳过而非发送 |

**关于「配置页」这条的定位过程**（留作参考，避免重复踩坑）：
本地用 `localhost` 测试一切正常 → 内网用 IP 访问即失败。
根因是 dsh 内部 `isLoopbackHostname(pageLocation.hostname)` 判断，
`pageLocation` 就是浏览器地址栏，**用 IP 访问必然为 false**，
于是设置子系统降级到 `memory` 模式（加载函数直接返回）。
所以这类问题**必须用内网 IP 复现**，本地 localhost 测不出来。

---

## 附：许可证

本仓库（容器化封装、授权网关、部署工具）采用 **MIT** 许可证，见 [`LICENSE`](LICENSE)。

DeepSeek Harness 本身是独立作品，同样采用 MIT 许可证，构建镜像时会从 npm 安装其发布包。
再分发相关的第三方组件与义务见 [`NOTICE`](NOTICE)。

本项目为**非官方**第三方封装，与 DeepSeek AI 无隶属或背书关系。
