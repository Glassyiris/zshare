<div align="center">
  <img src="./web/icon.svg" width="84" height="84" alt="zshare">
  <h1>zshare</h1>
  <p><strong>轻量级内网文件、代码与报告分享工作台</strong></p>
  <p>纯 Zig 0.17.1 单二进制 · 零 C 依赖 · 零 CDN · 严格 CSP · 划选行/段落协作评论</p>
  <p>
    <a href="#快速开始">快速开始</a> ·
    <a href="#核心特性">核心特性</a> ·
    <a href="#快捷键">快捷键</a> ·
    <a href="#内网部署">内网部署</a> ·
    <a href="#http-api">HTTP API</a>
  </p>
  <p><a href="./README.md">English</a> · 简体中文</p>
</div>

---

> [!IMPORTANT]
> `zshare` 面向受控内网设计：无需登录、不要求上传密钥、不提供全站分享列表。**能访问服务且知道完整链接的人即可阅读与评论，请勿上传密钥、Token 或敏感凭据。**

## 核心特性

| 场景 | 能力 |
| --- | --- |
| **首页工作台** | 支持在线粘贴 Markdown / 代码 / 纯文本 / HTML（自动识别格式、`Ctrl/⌘ + Enter` 发布）与整页拖拽上传单文件或 `.zip` / `.tar` / `.tar.gz` 归档 |
| **暖白纸面 & 深色主题** | 默认暖白纸面阅读质感，一键切换暖炭深色模式（`t`），统一同心圆角与无干扰排版 |
| **Markdown 报告** | 客户端 `marked` + `DOMPurify` 安全清洗渲染；支持 GFM 表格、任务列表、脚注、Admonition 提示块、代码高亮与复制、目录大纲、宽屏、字号切换、演示模式与图片灯箱 |
| **源码预览** | 内置 `highlight.js`（含 Zig、Dockerfile 等），支持无缝行号槽、`Wrap` 换行、`Copy code`、拖选多行或 `Shift + 点击` 生成 `#L10-L25` 锚点链接 |
| **CSV / TSV 表格** | RFC 4180 完整解析，支持固定表头与行号列、点击表头按数值/文本排序、实时过滤（`/`）、单元格换行切换、一键复制为 TSV、分片加载大表及 `Preview / Source` 切换 |
| **图片工作台** | 支持 PNG / JPEG / GIF / SVG / WebP / AVIF / ICO / BMP，自动展示分辨率与体积，支持棋盘格 / 纸面 / 暗色背景与 `Fit` / `100%` 缩放 |
| **目录与 HTML 报告** | 目录页支持即时过滤（`/`）并内联渲染 `README.md`；HTML 全屏沉浸预览，同分享相对资源正常加载且受沙箱 CSP 隔离 |
| **划选评论与协作** | 类 Google Docs 体验：划选文字或代码多行后在右侧锚定添加评论，他人打开直接垂直对齐渲染，无评论时正文居中；HTML 报告评论抽屉默认半透明、悬停变实；支持回复、解决/重开、作者删除校验与昵称本地记忆 |

## 快速开始

### Docker

```sh
docker run -d --name zshare --read-only \
  -p 127.0.0.1:18080:8080 \
  -e ZSHARE_URL=http://127.0.0.1:18080 \
  -v zshare-data:/data \
  ghcr.io/glassyiris/zshare:latest
```

打开 **http://127.0.0.1:18080/**。`ZSHARE_URL` 填客户端实际访问的地址，含非默认端口。使用 TLS 反代时，改填对外的 HTTPS origin，反代保留原始 `Host`；按上例映射，反代上游为 `http://127.0.0.1:18080`。服务没有登录鉴权，不要直接暴露公网：`-p 18080:8080` 默认发布到宿主机所有接口，同一 Docker 网络的其他容器也可以直连后端。

镜像以 `65532:65532` 运行。重建容器时复用命名卷即可保留分享和评论；绑定宿主机目录时须确保容器用户可写。

仅推送新的 `v*` Git 标签时才构建并发布 `linux/amd64` 与 `linux/arm64` 镜像。镜像标签与 Git 标签同名：`v0.0.1.beta.1` 仅发布 `:v0.0.1.beta.1`；`v1.2.3` 这样的正式版本号还会更新 `:latest`。首个正式标签发布前，可使用已发布的预发布标签，或运行 `docker build -t zshare:local .` 并将示例镜像名换成 `zshare:local`。

### 从源码构建

仅需 **Zig 0.17.1**，**零系统 C 动态库依赖、无需 `pkg-config`**。构建时自动拉取锁定版本的 `marked`、`DOMPurify` 与 `highlight.js` 并全部嵌入单二进制。

```sh
# 1. 编译与测试
zig build -Doptimize=ReleaseSafe
zig build test

# 2. 启动服务（默认监听 127.0.0.1:8080）
./zig-out/bin/zshare serve

# 3. 浏览器打开 http://localhost:8080/，或通过 CLI 发布
./zig-out/bin/zshare publish --name '巡检报告' ./report.md
./zig-out/bin/zshare publish --name '交互报告' --entry index.html ./dist
./zig-out/bin/zshare publish --name '归档报告' ./report.zip
```

**交叉编译到内网 Linux（零外部动态库依赖）：**

```sh
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe
```

> [!TIP]
> 分发二进制时可一并附带 `zig-out/share/licenses/zshare/` 下的第三方开源协议文件。

### 发布行为说明

- 发布成功后 stdout 输出一行 JSON：`url` 为分享目录，`entry_url` 为入口文件。
- 默认入口优先级：显式 `--entry` → 根目录 `index.html` → 根目录 `README.md` → 唯一文件 → 分享目录（显式入口不存在时整个上传失败）。
- 落盘结构为 `YYYY-MM-DD/UUID/分享名/文件相对路径`（日期取服务端 UTC）；限时到期标记（`.expires:at`）与评论日志（`.comments:v1.jsonl`）存放于同 UUID 目录下，随过期清理自动删除。

## 快捷键

| 按键 | 功能 |
| --- | --- |
| `[` / `b` | 展开或收起文件侧栏 |
| `m` | 打开或关闭评论面板（划选后按 `m` 直接添加评论） |
| `t` | 切换暖白纸面 / 暖炭深色主题 |
| `w` | 切换宽屏模式（Markdown）或自动换行（代码） |
| `f` | 进入 / 退出 Markdown 演示模式 |
| `c` | 复制当前分享链接 |
| `/` | 目录页 / CSV 表格快速过滤 |
| `Shift + 点击` | 代码页选中行范围并生成锚点 |
| `?` / `Esc` | 打开快捷键面板 / 关闭当前浮层 |

## 项目结构

```text
zshare/
├── build.zig             # Zig 构建脚本，将 web/ 与第三方锁定静态资源嵌入二进制
├── build.zig.zon         # 依赖清单与哈希锁定
├── src/                  # 纯 Zig 后端
│   ├── main.zig          # CLI 入口（serve / publish）
│   ├── server.zig        # HTTP 路由、上传、静态资源与评论 API
│   ├── view.zig          # 视图层入口、静态资源与 CSP 响应分发
│   ├── view/             # 视图子模块（types / html / directory / page）
│   ├── comments.zig      # 追加写 JSONL 评论存储、归属哈希校验与状态折叠
│   ├── upload.zig        # 纯 Zig 流式解包（zip / tar / tar.gz）与路径校验
│   ├── retention.zig     # 有效期解析与后台定时清理
│   ├── paths.zig         # 路径安全校验与 URL 编解码
│   └── protocol.zig      # 请求头、MIME 与 Origin 解析
└── web/                  # 前端静态资源（零框架、无构建步骤）
    ├── icon.svg          # 品牌矢量图标与 Favicon
    ├── pages/            # 首页工作台（paste.html）
    ├── styles/           # 暖白纸面 / 暖炭深色样式表（view.css）
    └── scripts/          # 主题、视图交互、评论引擎、粘贴上传脚本
```

## 安全模型与限制

- **预览上限**：Markdown 与文本源码预览上限 `2 MiB`（超过 `256 KiB` 或含超长行降级纯文本，超过 `10,000` 行不生成行号）；下载（`?download=1`）始终返回原始字节。
- **沙箱与 CSP**：全屏 HTML 预览按原文档流式提供，外部 CDN、跨域 API、表单提交与顶层跳转受沙箱 CSP 限制；Markdown 仅允许同分享相对路径图片与 `data:` URI，外链图片会被拦截。浏览器沙箱并非网络防火墙，请勿将不可信 HTML 当作可安全运行的程序。
- **归档安全**：自动解包 `.zip`（Store / Deflate）、`.tar`、`.tar.gz`、`.tgz`（单 gzip 成员），不递归解包内部归档，拒绝符号链接、特殊文件、越界路径与重名条目。单次上传上限 `128 MiB`，解包上限 `512 MiB` 与 `10,000` 条目，相对路径最多 `32` 层、`1,023` UTF-8 字节。
- **评论鉴权与轮询**：浏览器首次自动生成本地密钥并通过 `X-Zshare-Client-Secret` 提交，服务端仅持久化其 SHA-256 哈希用于作者删除校验；昵称保存于浏览器 `localStorage` 跨分享复用；面板打开时通过 `?since=<seq>` 增量拉取（无变更返回 `204` 并指数退避）。

## 内网部署

| 环境变量 | 默认值 | 用途 |
| --- | --- | --- |
| `ZSHARE_URL` | `http://localhost:8080` | 人员与 Agent 访问的主站外部 origin |
| `ZSHARE_CA_FILE` | 系统证书库 | CLI 访问私有 HTTPS 时的受信任 PEM CA 证书 |
| `ZSHARE_CONTENT_URL` | 空 | 可选独立内容 origin；留空时内容走主站 `/raw` 前缀并带 sandbox CSP |
| `ZSHARE_LISTEN` | `127.0.0.1:8080`（镜像：`0.0.0.0:8080`） | 后端监听地址与端口 |
| `ZSHARE_ALLOW_NON_LOOPBACK` | `0`（镜像：`1`） | `1` 允许监听非回环地址；`0` 仅允许回环；其他值拒绝启动 |
| `ZSHARE_DATA_DIR` | `./data`（镜像：`/data`） | 持久化数据目录（由服务账号独占写入） |

- 限时分享（10 分钟 / 1 小时 / 1 天 / 1 周 / 30 天 / 1 年 / 永久）到期后所有视图、下载、内容资源与评论 API 均返回 `404`；服务启动时及每 5 分钟后台自动清理过期数据。
- 默认无需额外域名：内容通过主站 `/raw/<日期>/<UUID>/...` 提供并附带 `sandbox allow-scripts` CSP（不透明 origin，无法调用主站 API 或读取主站页面）。如需更强隔离，可另设不同 host 的 `ZSHARE_CONTENT_URL`。
- NGINX 反代参考（由 NGINX 终止 TLS 并处理 `100 Continue`，不转发 Cookie 与 `Expect`）：

```nginx
location / {
    allow 10.0.0.0/8;
    deny all;
    client_max_body_size 128m;
    client_body_timeout 30s;
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $http_host;
    proxy_set_header Cookie "";
    proxy_set_header Expect "";
    proxy_request_buffering off;
    proxy_read_timeout 60s;
    proxy_send_timeout 60s;
}
```

## HTTP API

### 发布分享

`POST /api/v1/shares`（仅主站可用）。请求头包含 `X-Zshare-Name`，可选 `X-Zshare-Entry` 和 `X-Zshare-Expires-In`（十进制秒数，`0`–`31536000`，省略或 `0` 为永久）。请求体直接发送原始字节，不用 multipart：

| `Content-Type` | 请求体 |
| --- | --- |
| `application/octet-stream` | 单文件，必须提供 `X-Zshare-Filename` |
| `application/zip` | ZIP 归档 |
| `application/x-tar` | TAR 归档（CLI 上传目录使用此类型） |
| `application/gzip` | TAR.GZ 归档 |

成功返回 `201` 与 `{"url":"…","entry_url":"…"}`。浏览器可在主站通过 `?view=source` 查看源码、通过 `?download=1` 下载原件。

### 评论协作

基路径：`/api/v1/shares/<date>/<uuid>/<name>/comments`（仅主站同源可用；写请求需携带 `Content-Type: application/json` 与 `X-Zshare-Client-Secret`）：

| 方法与路径 | 说明 |
| --- | --- |
| `GET .../comments?file=<rel>[&since=<seq>]` | 读取文件评论与最新 `seq`；无变更返回 `204` |
| `POST .../comments` | 创建评论线程（支持 `general`、`text` 划词、`lines` 行范围锚点），返回 `201` |
| `POST .../comments/<thread_id>/replies` | 回复评论线程，返回 `201` |
| `PATCH .../comments/<thread_id>` | 标记解决或重新打开（`{"resolved": true\|false}`） |
| `DELETE .../comments/<thread_id>/<item_id>` | 删除本人发布的评论或线程（校验 `X-Zshare-Client-Secret` 哈希） |
