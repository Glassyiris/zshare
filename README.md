<div align="center">
  <img src="./web/icon.svg" width="84" height="84" alt="zshare">
  <h1>zshare</h1>
  <p><strong>Lightweight intranet workbench for sharing files, code, and reports</strong></p>
  <p>Pure Zig 0.17.1 single binary · Zero C dependencies · Zero CDN · Strict CSP · Inline line &amp; text review comments</p>
  <p>
    <a href="#quick-start">Quick Start</a> ·
    <a href="#key-features">Key Features</a> ·
    <a href="#keyboard-shortcuts">Shortcuts</a> ·
    <a href="#intranet-deployment">Deployment</a> ·
    <a href="#http-api">HTTP API</a>
  </p>
  <p>English · <a href="./README_CN.md">简体中文</a></p>
</div>

---

> [!IMPORTANT]
> `zshare` is designed for controlled intranets: no login, no upload token, and no site-wide share listing. **Anyone who can reach the service and knows the full link can view and comment. Do not upload secrets, tokens, or sensitive credentials.**

## Key Features

| Scenario | Capabilities |
| --- | --- |
| **Home Workbench** | Online paste for Markdown / code / plain text / HTML (auto-detects format, `Ctrl/⌘ + Enter` to publish) and full-page drag-and-drop upload for single files or `.zip` / `.tar` / `.tar.gz` archives |
| **Warm Paper & Dark Theme** | Warm-paper reading surface by default with one-key toggle to warm charcoal dark mode (`t`), unified concentric radii, and distraction-free typography |
| **Markdown Reports** | Client-side sanitized rendering with `marked` + `DOMPurify`; embedded offline **KaTeX** (inline `$...$`, display `$$...$$`, and fenced `math` equations) and on-demand sandboxed **Mermaid** diagrams (warm light/dark palettes, source toggle, and lightbox zoom); supports GFM tables, task lists, footnotes, admonitions, syntax highlighting with copy buttons, table of contents outline, wide view, font size controls, presentation mode, and image lightbox |
| **Source Code Preview** | Built-in `highlight.js` (including Zig, Dockerfile, and more) with a seamless line-number gutter, `Wrap` toggle, `Copy code`, and drag-select or `Shift + Click` to generate `#L10-L25` anchor links |
| **CSV / TSV Tables** | Full RFC 4180 parsing with sticky headers and row numbers, click-to-sort (numeric/text), live filtering (`/`), cell wrapping toggle, one-click copy as TSV, chunked loading for large tables, and `Preview / Source` switching |
| **Image Workbench** | Supports PNG / JPEG / GIF / SVG / WebP / AVIF / ICO / BMP, automatically displays dimensions and file size, with checkerboard / paper / dark backgrounds and `Fit` / `100%` zoom |
| **Directories & HTML Reports** | Directory view supports instant filtering (`/`) and inline `README.md` rendering; fullscreen immersive HTML preview with same-share relative assets loaded normally under a sandboxed CSP |
| **Inline Comments & Collaboration** | Google Docs-like experience: highlight text or multiple code lines to anchor a comment on the right; supports **± Suggest edit** inline red/green diffs and one-click **Apply suggestion / Replace** (automatically shifting downstream line anchors); uncommented pages stay centered, and the HTML comment drawer defaults to semi-transparent on hover |
| **In-Page Editing, History & Diff** | Zero-modal in-page editing (`e`) tailored by file type: **Markdown** split live preview with formatting toolbar, **CSV/TSV** inline spreadsheet cell editing (add/delete rows, add/rename columns), **Code** synchronized line-number editor keeping comments visible, and **HTML source** sandboxed live split preview; **CLI `zshare update`** preserves URLs and comments; optimistic locking (`base_rev`), right-hand **History** drawer, standalone **Diff page (`?view=diff`)** with Split/Unified views, word-level highlights, revision pair / pasted-text comparison, and one-click **Restore**; optional **Owner-only** edit policy (browser secret or inline `edit_token` unlock) |

## Quick Start

### Docker

```sh
docker run -d --name zshare --read-only \
  -p 127.0.0.1:18080:8080 \
  -e ZSHARE_URL=http://127.0.0.1:18080 \
  -v zshare-data:/data \
  ghcr.io/glassyiris/zshare:latest
```

Open **http://127.0.0.1:18080/**. `ZSHARE_URL` is the address clients use, including any non-default port. Behind a TLS proxy, set it to the public HTTPS origin and preserve the original `Host`. For the mapping above, proxy to `http://127.0.0.1:18080`. Do not expose this unauthenticated service to the Internet: `-p 18080:8080` publishes on all host interfaces by default, and peers on the same Docker network can reach the backend directly.

The image runs as `65532:65532`. Reuse the named volume to retain shares and comments; if using a bind mount, make it writable by that container user.

Only pushing a new `v*` Git tag builds and publishes the `linux/amd64` and `linux/arm64` images. The image tag matches the Git tag: `v0.0.1.beta.1` publishes only `:v0.0.1.beta.1`; a stable tag such as `v1.2.3` also updates `:latest`. Before the first stable tag, use a published prerelease tag or build locally with `docker build -t zshare:local .` and substitute `zshare:local` above.

### From source

Only requires **Zig 0.17.1**, with **zero system C dynamic library dependencies and no `pkg-config`**. During the build, pinned versions of `marked`, `DOMPurify`, `highlight.js`, `KaTeX`, and `Mermaid` are automatically fetched and embedded into a single binary.

```sh
# 1. Build and test
zig build -Doptimize=ReleaseSafe
zig build test

# 2. Start the server (listens on 127.0.0.1:8080 by default)
./zig-out/bin/zshare serve

# 3. Open http://localhost:8080/ in a browser, or publish / update via CLI
./zig-out/bin/zshare publish --name 'Inspection Report' ./report.md
./zig-out/bin/zshare publish --name 'Interactive Report' --entry index.html ./dist
./zig-out/bin/zshare publish --name 'Protected Spec' --owner-only ./spec.md
./zig-out/bin/zshare update --token '<edit_token>' 'http://localhost:8080/2026-12-01/<uuid>/Protected%20Spec/' ./spec-v2.md
```

**Cross-compile for intranet Linux (zero external dynamic library dependencies):**

```sh
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe
```

> [!TIP]
> When distributing the binary, you can include the third-party open-source license files located under `zig-out/share/licenses/zshare/`.

### Publishing Behavior

- On success, stdout outputs a single line of JSON: `url` is the share directory, and `entry_url` is the entry file.
- Default entry priority: explicit `--entry` → root `index.html` → root `README.md` → the sole file → share directory (if an explicit entry does not exist, the entire upload fails).
- On-disk layout is `YYYY-MM-DD/UUID/<share-name>/<relative-path>` (date uses server UTC). Expiration markers (`.expires:at`), edit policies (`.policy:v1.json`), revision snapshots (`.revisions:v1/`), and comment logs (`.comments:v1.jsonl`) are stored in the same UUID directory and automatically removed during expiration cleanup.

## Keyboard Shortcuts

| Key | Action |
| --- | --- |
| `[` / `b` | Expand or collapse the file sidebar |
| `e` | Open in-page document editor for text files (`⌘/Ctrl + S` to save) |
| `m` | Open or close the comments panel (press `m` after selecting text/lines to add a comment directly) |
| `t` | Toggle warm paper / warm charcoal dark theme |
| `w` | Toggle wide mode (Markdown) or word wrap (code) |
| `f` | Enter / exit Markdown presentation mode |
| `c` | Copy the current share link |
| `/` | Quick filter in directory view / CSV table |
| `Shift + Click` | Select a line range and generate an anchor in code view |
| `?` / `Esc` | Open the shortcuts panel / close the active overlay |

## Project Structure

```text
zshare/
├── build.zig             # Zig build script embedding web/ and pinned third-party static assets
├── build.zig.zon         # Dependency manifest and hash pinning
├── src/                  # Pure Zig backend
│   ├── main.zig          # CLI entry point (serve / publish / update)
│   ├── server.zig        # HTTP routing, uploads, updates, static assets, and edit/comment APIs
│   ├── view.zig          # View layer entry, static assets, and CSP response dispatch
│   ├── view/             # View submodules (types / html / directory / page)
│   ├── comments.zig      # Append-only JSONL comment store, suggestions, line shifting, and ownership checks
│   ├── edits.zig         # Atomic file updates, optimistic locking, owner-only policy, revisions, and anchor replacement
│   ├── upload.zig        # Pure Zig streaming extraction (zip / tar / tar.gz) and path validation
│   ├── retention.zig     # Expiration parsing and periodic background cleanup
│   ├── paths.zig         # Path safety validation and URL encoding/decoding
│   └── protocol.zig      # Request headers, MIME detection, and Origin parsing
└── web/                  # Frontend static assets (zero frameworks, no build step)
    ├── icon.svg          # Brand vector icon and favicon
    ├── pages/            # Home workbench (paste.html), HTML live preview sandbox (preview-frame.html), and Mermaid sandbox (mermaid-frame.html)
    ├── styles/           # Warm paper / warm charcoal dark stylesheet (view.css)
    └── scripts/          # Theme, viewer, polymorphic editor (editor.js), standalone diff (diff.js), comments, and paste scripts
```

## Security Model & Limits

- **Preview limits**: Markdown and text source previews are capped at `2 MiB` (files over `256 KiB` or containing overly long lines fall back to plain text; files over `10,000` lines omit line numbers). Downloads (`?download=1`) always return the raw bytes.
- **Sandboxing & CSP**: Fullscreen HTML previews are streamed as-is, while external CDNs, cross-origin APIs, form submissions, and top-level navigation are restricted by a sandboxed CSP. Markdown only allows same-share relative images and `data:` URIs; external images are blocked. Browser sandboxing is not a network firewall—do not treat untrusted HTML as safe executable code.
- **Archive safety**: Automatically extracts `.zip` (Store / Deflate), `.tar`, `.tar.gz`, and `.tgz` (single gzip member) without recursively extracting nested archives, and rejects symlinks, special files, path traversal, and duplicate entries. Single uploads are capped at `128 MiB`; extraction is capped at `512 MiB` and `10,000` entries; relative paths may be at most `32` levels deep and `1,023` UTF-8 bytes.
- **Comment auth & polling**: On first use, the browser automatically generates a local secret and sends it via `X-Zshare-Client-Secret`; the server persists only its SHA-256 hash to verify author deletions. Nicknames are stored in browser `localStorage` and reused across shares. While the panel is open, updates are polled incrementally via `?since=<seq>` (returns `204` with exponential backoff when unchanged).

## Intranet Deployment

| Environment Variable | Default | Purpose |
| --- | --- | --- |
| `ZSHARE_URL` | `http://localhost:8080` | External main-site origin accessed by users and agents |
| `ZSHARE_CA_FILE` | System trust store | Trusted PEM CA certificate for CLI access over private HTTPS |
| `ZSHARE_CONTENT_URL` | Empty | Optional dedicated content origin; when empty, content is served under the main site's `/raw` prefix with a sandbox CSP |
| `ZSHARE_LISTEN` | `127.0.0.1:8080` (image: `0.0.0.0:8080`) | Backend listen address and port |
| `ZSHARE_ALLOW_NON_LOOPBACK` | `0` (image: `1`) | `1` permits a non-loopback listener; `0` restricts it to loopback. Other values are rejected. |
| `ZSHARE_DATA_DIR` | `./data` (image: `/data`) | Persistent data directory (exclusively writable by the service account) |
| `ZSHARE_EDIT_TOKEN` | Empty | Edit token used by `zshare update` for `owner-only` shares (can also be passed via `--token`) |

- Expiring shares (10 min / 1 hour / 1 day / 1 week / 30 days / 1 year / permanent) return `404` across all views, downloads, content assets, and comment APIs once expired; expired data is automatically cleaned up on startup and every 5 minutes in the background.
- No extra domain required by default: content is served through `/raw/<date>/<uuid>/...` on the main site with a `sandbox allow-scripts` CSP (opaque origin, unable to call main-site APIs or read main-site pages). For stronger isolation, configure `ZSHARE_CONTENT_URL` on a separate host.
- NGINX reverse proxy reference (NGINX terminates TLS and handles `100 Continue`, without forwarding `Cookie` or `Expect`):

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

### Publish & Update Shares

- `POST /api/v1/shares` (main site only): include `X-Zshare-Name`, and optionally `X-Zshare-Entry`, `X-Zshare-Expires-In` (decimal seconds, `0`–`31536000`), and `X-Zshare-Edit-Policy` (`open` | `owner`). With `owner`, if neither `X-Zshare-Client-Secret` nor `X-Zshare-Edit-Token` is sent, the server generates an `edit_token` and returns it in the `201` JSON response.
- `PUT /api/v1/shares/<date>/<uuid>/<name>`: in-place bundle or single-file update (used by `zshare update`), preserving URL, expiration, policy, comments, and revisions. Owner-only shares require `X-Zshare-Edit-Token` or the original `X-Zshare-Client-Secret`.

Send raw bytes directly in the request body without multipart encoding:

| `Content-Type` | Request Body |
| --- | --- |
| `application/octet-stream` | Single file; `X-Zshare-Filename` is required |
| `application/zip` | ZIP archive |
| `application/x-tar` | TAR archive (used by the CLI when uploading directories) |
| `application/gzip` | TAR.GZ archive |

Returns `201` (publish) or `200` (update) with `{"url":"…","entry_url":"…"}`. In the browser, append `?view=source` for raw source, `?view=diff` for the standalone revision diff workbench, or `?download=1` to download the original bytes.

### In-Page Edits & Revision History

Base path: `/api/v1/shares/<date>/<uuid>/<name>` (write endpoints enforce same-origin checks, `owner-only` policy, and `base_rev` optimistic locking):

| Method & Path | Description |
| --- | --- |
| `PUT .../files/<relative>` | Atomically update a UTF-8 text file (`{"content","base_rev","author","summary"}`), saving a revision snapshot first |
| `GET .../revisions?file=<rel>` | List snapshots, current `current_rev`, edit policy, and `can_edit` status |
| `GET .../revisions/<rev_id>` | Fetch snapshot contents for diff comparison |
| `POST .../revisions/<rev_id>/restore` | Restore a file to a previous snapshot (backing up the current version first) |

### Comments & Suggestions

Base path: `/api/v1/shares/<date>/<uuid>/<name>/comments` (same-origin main site only; write requests must include `Content-Type: application/json` and `X-Zshare-Client-Secret`):

| Method & Path | Description |
| --- | --- |
| `GET .../comments?file=<rel>[&since=<seq>]` | Fetch file comments and latest `seq`; returns `204` if unchanged |
| `POST .../comments` | Create a comment thread (supports `file`, `text` highlight, `lines` range anchors, and optional `suggestion`); returns `201` |
| `POST .../comments/<thread_id>/replies` | Reply to a comment thread; returns `201` |
| `POST .../comments/<thread_id>/apply` | Replace the anchored text/lines with the suggestion or comment body, saving a snapshot and shifting downstream line anchors |
| `PATCH .../comments/<thread_id>` | Mark as resolved or reopen (`{"resolved": true\|false}`) |
| `DELETE .../comments/<thread_id>/<item_id>` | Delete a comment or thread authored by the caller (verified via `X-Zshare-Client-Secret` hash) |
