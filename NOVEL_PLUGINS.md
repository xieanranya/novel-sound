# 小说书源插件

## 安装与更新

Android、iOS、Windows、macOS 和 Linux 使用同一个 ZIP 插件协议。可从首页 **导入插件** 或 **设置 → 书源插件** 打开管理页。确认插件名称、版本、公钥和可访问的站点后，软件会启用已导入的书源。

同一份 ZIP 可在这五个平台导入。旧发行签名可在确认后迁移到当前受信发行签名，新插件以空白私有存储启动。同一签名的正常更新需要更高版本。登录、账号导入、听书、短剧和漫画需要插件声明并实现相应能力。

Windows 登录使用独立的 WebView2 配置文件。macOS 和 iOS 使用系统 WebKit，Linux 使用 WebKitGTK，浏览器资料按书源和发布者隔离，并保留到应用退出或主动清除。登录完成后由插件保存其会话，清除登录时也会清除该书源的浏览器资料。

每个 ZIP 的根目录包含三个文件。

| 文件 | 内容 |
| --- | --- |
| `manifest.json` | UTF-8 清单，包含 `manifestVersion`、`apiVersion`、`sourceId`、`name`、`version`、`protocol`、`httpsHosts`、`publisher` 和 `moduleSha256`。版本字段使用三个数字段，两项协议版本均为 `1`。 |
| `manifest.sig` | 对清单原始字节生成的 64 字节 Ed25519 签名。`publisher` 为 Base64 编码的 32 字节公钥，`moduleSha256` 为模块的十六进制 SHA-256。 |
| `source.wasm` | WASI Preview 1 WebAssembly 模块，由 Wasmi 在应用内解释执行。 |

第三方 ZIP 使用 `json-v1`，在模块内实现下方的 `/v1` JSON 路径和数据模型。受信发行签名的 ZIP 可使用 `native-v1` 响应格式，清单中的 `bookstoreFeed` 声明首页能力。模块导出 `memory`、`novel_alloc(i32) -> i32`、`novel_free(i32,i32)`、`novel_request(i32,i32) -> i64`。请求参数为 UTF-8 JSON 对象 `{"path":"/v1/meta","query":""}`，返回高 32 位为地址、低 32 位为长度，内存中依次写入 4 字节大端状态码和 UTF-8 JSON。宿主读取后调用 `novel_free`。

模块可导入 `fq_novel_v1.invoke(operation, pointer, length)` 和 `fq_novel_v1.receive(pointer, length)`。前者返回响应长度或负数错误码，后者将结果复制到模块内存。操作 0 接收 `method`、`url`、`headers`、`body`、`timeoutMs` 和 `limit` 字段，返回状态、头和 Base64 正文。HTTPS 仅允许清单内的域名与公网地址。操作 1、2、3 分别读取、写入、删除插件私有的键，写入以一个 NUL 字节分隔键和数据。模块可使用 WASI 的时钟和随机数，密封存储由宿主管理。每次响应最多 8 MiB，模块内存上限 64 MiB。

### 网页登录

模块可在 `GET /v1/meta` 返回 `login` 对象，声明 `entryUrl`、`cookieUrl`、`navigationHosts` 和 `sessionCookies`。入口和 Cookie 地址使用 HTTPS，域名须列入 `navigationHosts`，Cookie 域名也须列入 ZIP 清单的 `httpsHosts`。当用户点击「完成登录」且至少有一个声明的会话 Cookie 时，应用将该地址的 Cookie 经 `POST /v1/auth/complete` 交给插件。插件负责检查会话、保存状态和决定是否接受登录。退出时应用调用 `POST /v1/auth/clear`，再清理该插件的浏览器会话。两条接口成功时返回 HTTP 200。

登录窗口按书源 ID 和签名发布者隔离浏览器资料。Android 9 及以上在系统 WebView 不支持多 Profile 时，可使用应用内的独立登录进程和按插件分配的 WebView 数据目录。插件可将登录态保存在加密私有存储中。支持账号导入的插件声明 `"accountImport": 1`，并处理 `POST /v1/account/records`。请求包含 `collection`（`shelf` 或 `history`）、可选的 `cursor` 和 `use_current_session`。模块返回 `items` 和可选的 `nextCursor`。每条记录包含 `bookId`、`title`、`author`、`coverUrl` 和毫秒时间 `time`。应用先预览，再由用户确认合并。

### 听书、短剧和漫画

提供听书服务的插件在 `/v1/meta` 的 `capabilities` 中声明 `"audioProvider": 1`。应用把听书搜索、频道、专辑、音色、播放及字幕时间轴请求交给该插件。插件接收 `/api/v1/audio/…`、`/api/v1/books/…`、`/api/v1/chapters/…`、`/api/v1/search/media` 和 `/api/v1/recommend/media-home` 请求，返回对应的媒体数据。设备上的播放、离线文件和系统朗读由应用处理。

插件用 `"mediaCatalog": 1` 声明短剧、漫剧和漫画接口。短剧和漫剧可由书源首页频道提供。`/v1/home/{channel}` 返回的剧集卡片包含 `id`、`title` 和 `kind`（`video` 为短剧，`manju` 为漫剧），可附 `seriesId`、`episodeId` 和封面。应用通过对应书源读取剧集目录和播放地址。漫画分章请求可调用操作 4，把最多 8 MiB 的 PNG、JPEG、GIF 或 WebP 写入宿主的媒体缓存。宿主返回文件名，模块可用 `/src/<文件名>` 引用。

漫画分章请求也可调用操作 6，由宿主并行下载并缓存按横条倒序存放的分页图片。参数为 `images`（每项为 `[HTTPS URL, 横条数]`）、`userAgent`、`referer` 和 `requestedWith`。横条数为 2 至 20，传入 0 时直接缓存原图。返回的 JSON 数组与输入顺序一致，成功项为缓存文件名，失败项为 `null`。操作只在带媒体缓存的漫画分章请求中可用，沿用同一份 HTTPS 白名单和单章预算。

操作 7 以相同顺序返回按需加载的 `/src/manga-page/…` 地址，章节接口无需等待整章下载。它沿用操作 6 的请求字段，每个 `images` 项改为 `[[HTTPS URL, …], 横条数]`，每页最多三个备用地址。模块可分批注册，继续遵循单次宿主调用的输入大小限制。书源白名单在登记时校验，宿主在阅读器请求图片时下载、还原并缓存该页。

### 插件签名

主程序内置随发行版使用的公钥。自建变体可在编译各平台的 Rust 核心时设置 `FQ_NOVEL_WASM_PUBLISHER`。迁移自有签名时，用 `FQ_NOVEL_WASM_LEGACY_PUBLISHER` 指定旧公钥。两个变量只接收公钥。更新同一发布者的包时，递增版本并沿用对应的 Ed25519 私钥。

### 构建七猫小说 ZIP

七猫使用第三方 `json-v1` 协议。1.0.1 版将七猫聚合的必读榜、推荐榜、匠心榜和礼物榜接入首页与排行榜页面，支持切换男生榜和女生榜。小说搜索可按评分、连载状态和字数筛选。正文支持 HTTPS 插图。沿用旧签名的 ZIP 可从 1.0.0 直接导入更新。

1.0.2 版支持纯文本章节的段评、本章评论与回复，图文和 EPUB 章节也可显示本章评论。阅读器需要支持第三方正文的 `paraIndex`、评论的 `chapterEndIndex` 和 `nextCursor`。

安装 Rust 的 `wasm32-wasip1` 目标和 OpenSSL 后，在仓库根目录构建并打包。首次签名时用 `openssl genpkey -algorithm ED25519 -out path/to/qimao-publisher.pem` 在仓库外生成私钥。后续版本使用同一把私钥和更高的版本号。

```powershell
cargo build --manifest-path plugins/qimao/Cargo.toml --locked --release --target wasm32-wasip1 --target-dir rust/target/qimao
pwsh ./scripts/package_novel_zip.ps1 -Source qimao -Module rust/target/qimao/wasm32-wasip1/release/qimao_novel_source.wasm -SigningKey path/to/qimao-publisher.pem -Version 1.0.2 -Output dist/plugins/qimao-plugin-1.0.2.zip
```

### 构建禁漫天堂 ZIP

插件迁移了附件书源中的三个首页栏目、类别和题材浏览、关键词及 JM ID 搜索、作品详情、目录和漫画分页。1.0.1 版使用操作 7 按页加载，长章节需要含该操作的应用构建。已适配上游访客可访问的内容。原 MD3 的账号表单、自动签到和图片诊断界面暂未迁移。

首次签名可用 `openssl genpkey -algorithm ED25519 -out path/to/jmcomic-publisher.pem` 在仓库外生成专用密钥。后续版本保留同一密钥并递增版本号。

```powershell
cargo build --manifest-path plugins/jmcomic/Cargo.toml --locked --release --target wasm32-wasip1 --target-dir rust/target/jmcomic
pwsh ./scripts/package_novel_zip.ps1 -Source jmcomic -Module rust/target/jmcomic/wasm32-wasip1/release/jmcomic_novel_source.wasm -SigningKey path/to/jmcomic-publisher.pem -Version 1.0.1 -Output dist/plugins/jmcomic-plugin-1.0.1.zip
```

## 书籍详情与内容协议

主程序为所有书源提供相同的书籍详情布局。模块提供书名、作者、简介、封面、分卷目录和正文。受信发行签名的 `native-v1` 模块通过 `bookstoreFeed` 提供目录、首页和配套接口。评论回复列表使用 POST，ZIP 请求附带 `"method":"POST"` 并在查询字符串中传递参数。

第三方 JSON 接口使用 GET。成功返回状态 200 和 UTF-8 JSON。导入时主程序检查 `/v1/meta` 中的来源标识和接口版本。封面与正文图片使用 HTTPS 绝对 URL。

| 路径 | 参数和响应 |
| --- | --- |
| `/v1/meta` | `{"sourceId":"example_novels","apiVersion":1}` |
| `/v1/search` | 参数 `q` 和可选 `cursor`。返回 `{"items":[书籍对象],"nextCursor":null}`。 |
| `/v1/books/{bookId}` | 返回书籍对象。必填 `bookId`、`title`，可选 `author`、`intro`、`coverUrl`。 |
| `/v1/books/{bookId}/chapters` | 可选 `cursor`。按阅读顺序返回 `{"items":[章节对象],"nextCursor":null}`。章节必填 `chapterId`、`title`，可选 `volumeName`。 |
| `/v1/books/{bookId}/chapters/{chapterId}` | 返回 `{"blocks":[{"type":"paragraph","text":"正文"}],"illustrationsChecked":true}`。段落块可提供非负整数 `paraIndex`，供阅读器与同一章节的段评条目匹配。图片块为 `{"type":"image","url":"https://…","alt":"说明"}`。 |

书籍和章节 ID 使用长度为 1 至 128 的 ASCII 字母、数字、横线或下划线。ID 应跨请求和插件版本保持稳定。`sourceId` 为以小写字母开头的 1 至 32 位小写字母、数字、横线或下划线。分页游标为字符串，最后一页返回 `null` 或省略。对于只有文本的源，`illustrationsChecked` 可省略。


## 可选能力与首页

新插件在 `/v1/meta` 返回可选的 `capabilities` 对象，键为能力名，值为实现版本。宿主目前识别版本 `1`。保留原有清单字段和包签名。旧宿主仍可安装使用基础接口。

```json
{
  "sourceId": "example_novels",
  "apiVersion": 1,
  "capabilities": {"home": 1, "bookReviews": 1},
  "channels": [
    {"id": "recommended", "title": "推荐", "kind": "book"},
    {"id": "completed", "title": "完本", "kind": "book"}
  ]
}
```

栏目 ID 在升级时保持稳定。首页保存每个插件的栏目顺序和显隐。支持 `home` 的第三方 ZIP 实现 `GET /v1/home/{channelId}?cursor=…&filters=…`，返回 `{"items":[书籍对象],"nextCursor":null}`，沿用搜索结果的书籍对象和游标；可选返回 `filters`（结构同下方 `searchFilters`，若非空则更新当前栏目的筛选选项，选择远端筛选条件时经 `filters` 查询参数传递 JSON 对象并从第一页重新加载）。只有基础小说能力的插件仍可搜索和阅读。

同时声明 `rankings` 的插件，其首个可见栏目会展示榜单预览。首页可选返回 `rankPreview`，其中 `rankId` 和 `tabs` 沿用排行榜目录格式，`algo` 指明预览对应的榜单，`categoryId` 指明分类，`entries` 沿用排行榜页的条目格式。`algo` 应出现在 `tabs` 中。宿主优先显示首页随附的预览。首页没有可用预览时，宿主先显示栏目内容，再通过排行榜目录和榜单页接口加载预览。点击榜名会通过现有榜单页接口更新榜单区域。

| 能力 | 第三方接口 |
| --- | --- |
| `bookReviews` | `GET /v1/books/{bookId}/reviews?offset=0` 返回 `items`、`totalCount` 和可选整数 `nextOffset`。条目包含 `id`、`text`，可提供 `imageUrls`、`userName`、`userAvatar`、`score` 和 `replyCount`。 |
| `commentReplies`、`chapterReviews` | `GET /v1/books/{bookId}/reviews/{commentId}/replies`、`GET /v1/books/{bookId}/chapters/{chapterId}/reviews` 和 `GET /v1/books/{bookId}/chapters/{chapterId}/paragraphs/{index}/reviews`。在章节内读回复时，回复路径在 `{bookId}` 后带 `/chapters/{chapterId}`。回复和段落评论响应包含 `items`、可选的 `totalCount` 与字符串 `nextCursor`，后续请求用 `cursor` 回传。章节段评索引包含 `version` 和 `items`，每项至少提供非负 `index` 与 `count`。可用 `chapterEndIndex` 指定章末评论的索引。 |
| `audio` | `GET /v1/books/{bookId}/voices` 返回 `items`，每个声音包含 `id` 和 `title`。 `GET /v1/books/{bookId}/chapters/{chapterId}/audio?voice=…` 返回 HTTPS `url`，可提供正整数 `durationMs` 和媒体密钥字段 `keyHex`。 |
| `audioTimeline` | `GET /v1/books/{bookId}/chapters/{chapterId}/subtitles?voice=…` 返回 `items`，每项为 `startMs` 和 `text`。可用 `timepoints` 同级接口提供正文定位时间点。 |
| `searchCue`、`searchSuggestions`、`hotSearch` | `GET /v1/search/cue`、`GET /v1/search/suggestions?q=…` 和 `GET /v1/search/hot`。提示词返回字符串数组 `words`，建议返回 `items` 中的 `text`，热搜返回 `items` 中的 `title`、可选 `hotValue` 和 `badge`。 |
| `categories`、`rankings`、`author`、`relatedWorks`、`adaptation` | `GET /v1/categories?tab=…`、`GET /v1/rankings`、`GET /v1/rankings/{rankId}`、`GET /v1/authors/{authorId}`、`GET /v1/books/{bookId}/related` 和 `GET /v1/books/{bookId}/adaptation`。分类返回 `tabs`、`dims` 和 `tiles`，各项包含 `name`。榜单返回 `rankId`、`tabs`、`categories`，榜单页返回 `entries` 和 `hasMore`。作者返回 `name` 和 `works`，相关作品返回 `items`。改编匹配返回 `seriesId` 和可选的 `chapters`。 |

应用按接口能力查找已安装的模块。发布者签名按协议和安装记录检查。旧的来源专用本地 API 已移除，书源可通过插件协议提供相同内容。

分类响应可额外提供 `groups`（每组包含 `name` 和有序的 `tiles`）与可选筛选组 `filters`（结构同下方 `searchFilters`）。保留原有 `dims` 和 `tiles` 可兼容旧版宿主。带 `selection` 字符串的标签支持 `GET /v1/category-results?selection=…&cursor=…&filters=…`，宿主原样传递筛选条件、可选游标和远端筛选 JSON 对象。结果使用 `items` 和 `nextCursor`，并可额外返回 `filters`（若非空则更新当前分类结果页的筛选选项），作品字段与书城相同。

新可选接口返回的封面、评论图片和音频 URL 应使用清单中的 HTTPS 域名。旧版基础书源的插图格式继续按原协议读取。

从展示顺序编号迁移到原始段落编号的书源可在 `/v1/meta` 的 `capabilities` 中声明 `"sourceParagraphIds": 1`。声明后，正文的 `paraIndex` 使用上游段落编号，与评论索引一致。标题、续行和缺少编号的段落可省略 `paraIndex`。宿主在打开章节时刷新此次迁移前的正文缓存。

评论和回复条目可提供整数 `diggCount` 和发布时间 `createdAt`（Unix 秒或毫秒）。上游只提供格式化时间时，可通过 `timeLabel` 传入日期文字。回复条目可用 `replyToUserName` 提供被回复用户的昵称。

评论和回复的 `text` 可用 Unicode 表情提供纯文字回退。插件可同时给条目提供保留方括号标记的 `emojiText`，并在同一页响应的 `emojiImages` 对象里为标记提供 Base64 编码的静态 VP8X WebP。宿主支持每页前 64 张、单张不超过 8 KiB、边长不超过 256 像素的素材，并在对应的正文位置显示。未声明素材的标记沿用文字。表情图片随插件模块提供。

## 搜索筛选

主程序按插件能力显示搜索分类。基础搜索提供小说，声明 `mediaCatalog` 后加入短剧、漫剧、漫画，声明 `audioProvider` 后加入听书。支持多种作品类型的插件还提供综合搜索。

插件可在 `/v1/meta` 通过 `searchFilters` 声明筛选组及选项。每组可用 `categories` 指定适用的分类，值为 `general`、`book`、`video`、`manju`、`manga`、`audio`。省略时适用于综合、小说。某个分类没有适用的筛选组时，搜索页不显示筛选菜单。每组单选，按插件返回顺序显示。一份插件最多提供 8 组，每组最多 24 个选项。

```json
{
  "searchFilters": [
    {"id":"rating","title":"评分不限","field":"score","options":[
      {"id":"nine","title":"9 分及以上","min":9}
    ]},
    {"id":"period","title":"时间不限","options":[
      {"id":"recent","title":"近期作品"}
    ]}
  ]
}
```

- 带 `field` 的分组由主程序对已加载的搜索项筛选。支持 `score`、`creationStatus` 和 `wordNumber`。JSON 搜索结果的 `score` 使用大于 0 且不超过 10 的数值。数值范围含 `min`，不含 `max`，至少填写一端。缺少该字段的作品不命中。
- 省略 `field` 的分组由 `json-v1` 插件处理。主程序在 `GET /v1/search` 的 `filters` 查询参数传递 JSON 对象，例如 `{"period":"recent"}`。修改条件从第一页重新请求，后续页继续传递相同条件。明确声明适用于媒体分类的远端条件通过相同参数传给 `GET /api/v1/search/media`。不选任何远端条件时省略 `filters`。

## 独立服务

`fqapi_server` 使用同一套签名 ZIP 和 WebAssembly 运行时。构建命令适用于服务的 Windows 和 Linux 工作流。

```sh
cargo build --manifest-path rust/Cargo.toml --locked --release --no-default-features --features service --bin fqapi_server
```

给服务准备独立的插件目录和密钥文件。密钥文件是 32 字节随机数据的 Base64 文本，可用 `openssl rand -base64 32` 生成。保留同一份密钥以读取已加密的插件状态。升级旧服务时，启动参数改用 `--plugin-dir` 和 `--storage-key-file`，再安装新版 ZIP。旧设备池、过滤文件和来源选择参数已退役。

```sh
fqapi_server --plugin-dir ./sources --storage-key-file ./storage.key plugin-inspect ./source.zip
fqapi_server --plugin-dir ./sources --storage-key-file ./storage.key plugin-install ./source.zip
fqapi_server --plugin-dir ./sources --storage-key-file ./storage.key plugin-list
fqapi_server --plugin-dir ./sources --storage-key-file ./storage.key --listen 127.0.0.1:18081
```

通过 `GET /sources/{sourceId}` 加插件原有路径访问内容。例如，`json-v1` 搜索用 `/sources/{sourceId}/v1/search?q=作品名`，`native-v1` 搜索用 `/sources/{sourceId}/api/v1/search?query=作品名`。媒体接口沿用插件声明的路径。旧通用书籍详情和目录 URL 交给声明 `bookstoreFeed` 的受信插件。缺插件或模块执行失败时服务返回错误，插件正常返回的 HTTP 状态和正文原样转发。

HTTP 仅在回环地址提供读取接口。管理员先停止服务，再用 `plugin-remove SOURCE` 卸载，或用 `plugin-post SOURCE PATH --body-stdin` 将会话和账号操作的 JSON 从标准输入交给指定插件。登录入口和会话格式仍由插件定义。迁移受信发布者时，先用 `plugin-inspect` 核对发布者，再将旧发布者公钥作为 `plugin-install` 的第二个参数确认迁移。
