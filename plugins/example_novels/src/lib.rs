//! Example novel-sound book source plugin.
//!
//! Implements the third-party `json-v1` protocol described in
//! NOVEL_PLUGINS.md. The host loads this module as WASI Preview 1 and calls
//! `novel_request` for every route; the module answers with an HTTP status
//! and a JSON body.
//!
//! ABI (see rust/src/novel_wasm/engine.rs):
//!   exports `memory`, `novel_alloc(i32) -> i32`, `novel_free(i32, i32)`,
//!   `novel_request(i32, i32) -> i64`
//!   imports `fq_novel_v1.invoke(operation, pointer, length) -> i32`
//!   imports `fq_novel_v1.receive(pointer, length) -> i32`
//!
//! `novel_request` receives `{"path":"/v1/meta","query":""}` and returns a
//! packed `(address << 32) | length`; the buffer holds a 4-byte big-endian
//! status followed by the UTF-8 JSON body.
//!
//! This source ships with a small self-contained corpus so it works with no
//! network access at all. Each route is answered from the in-module data, so
//! the plugin is fully deterministic and needs no HTTPS host allowlist.

use std::alloc::{alloc, dealloc, Layout};

use serde_json::{json, Value};

// ---------------------------------------------------------------------------
// Corpus
// ---------------------------------------------------------------------------

struct Chapter {
    id: &'static str,
    title: &'static str,
    volume: &'static str,
    paragraphs: &'static [&'static str],
}

struct Book {
    id: &'static str,
    title: &'static str,
    author: &'static str,
    intro: &'static str,
    cover: &'static str,
    score: f64,
    tags: &'static [&'static str],
    chapters: &'static [Chapter],
}

const CHAPTERS_ONE: &[Chapter] = &[
    Chapter {
        id: "c1",
        title: "第一章 旧站台的清晨",
        volume: "第一卷",
        paragraphs: &[
            "清晨五点四十分，末班车的灯光从站台尽头滑过来，像一条被反复折叠的银线。",
            "林砚把背包往肩上提了提，指尖还留着昨夜抄录卡片时沾到的墨渍。",
            "站台的广播念着一个早已不存在的站名，声音被雾气磨得很钝。",
            "他翻开那本没有书名的册子，第一页只有一行字：去有海的地方。",
        ],
    },
    Chapter {
        id: "c2",
        title: "第二章 潮汐表",
        volume: "第一卷",
        paragraphs: &[
            "海边的城市总有一本潮汐表，谁都可以翻，谁都不真的看。",
            "守表人说，一天里只有两次潮水值得记录：一次涨，一次退。",
            "林砚把这句话抄进册子的第二页，笔尖在纸上停了很久。",
            "远处传来汽笛，声音被风撕成两截，又被海浪拼了回去。",
        ],
    },
    Chapter {
        id: "c3",
        title: "第三章 旧港的灯塔",
        volume: "第一卷",
        paragraphs: &[
            "灯塔已经很多年没有亮了，但守塔人依然每天擦拭透镜。",
            "他说，光束熄掉之后，海面反而更安静一些。",
            "林砚在塔基的裂缝里找到一枚铜制的号码牌，编号是零。",
            "他把它放进口袋，心想这大概是某条航线的起点。",
        ],
    },
];

const CHAPTERS_TWO: &[Chapter] = &[
    Chapter {
        id: "c1",
        title: "第一章 玻璃厂",
        volume: "第二卷",
        paragraphs: &[
            "玻璃厂在冬天会发出细碎的响声，像有人在里面翻动一整柜玻璃器皿。",
            "她第一次进去是为了躲雨，后来是为了躲开另一件事。",
            "熔炉的光把每个人的脸都照成同一种颜色。",
            "领班说，能在这里待够三年的人，都不会再问问题。",
        ],
    },
    Chapter {
        id: "c2",
        title: "第二章 第七号窑",
        volume: "第二卷",
        paragraphs: &[
            "第七号窑的温度总是比别处高一点，工人们叫它多嘴的窑。",
            "有一年冬天，一炉玻璃在冷却时自己裂开，裂纹像一张摊开的地图。",
            "她把那块碎片收进围裙口袋，一直留到离开这座城市。",
            "多年以后她才看懂，那不是裂纹，是一份清单。",
        ],
    },
];

const BOOKS: &[Book] = &[
    Book {
        id: "sea_of_slow_light",
        title: "慢光之海",
        author: "沈砚秋",
        intro: "一个关于旧站台、潮汐表与从未点亮的灯塔的故事。少年循着一本无名册子的指引，走向有海的地方。",
        cover: "https://example.invalid/cover/sea_of_slow_light.jpg",
        score: 9.2,
        tags: &["治愈", "文学", "长篇"],
        chapters: CHAPTERS_ONE,
    },
    Book {
        id: "glassworks_number_seven",
        title: "第七号窑",
        author: "陆迟",
        intro: "玻璃厂的三百天。领班、熔炉，以及一块自己裂开的玻璃。这里记录着那些不再被问起的问题。",
        cover: "https://example.invalid/cover/glassworks_number_seven.jpg",
        score: 8.7,
        tags: &["现实", "短篇集"],
        chapters: CHAPTERS_TWO,
    },
    Book {
        id: "night_shift_cartography",
        title: "夜班制图",
        author: "周未",
        intro: "值夜班的人开始绘制一座不存在的城市。每条街道都通向某个人的旧地址，而门牌号总是空着。",
        cover: "https://example.invalid/cover/night_shift_cartography.jpg",
        score: 8.4,
        tags: &["悬疑", "奇幻"],
        chapters: CHAPTERS_TWO,
    },
    Book {
        id: "the_last_cartographer",
        title: "最后的制图师",
        author: "周未",
        intro: "制图师的最后一趟差事：从地图上抹去一条已经不再存在的河。",
        cover: "https://example.invalid/cover/the_last_cartographer.jpg",
        score: 7.9,
        tags: &["悬疑"],
        chapters: CHAPTERS_ONE,
    },
    Book {
        id: "smallest_station",
        title: "最小的站",
        author: "林一",
        intro: "所有线路的尽头都有一座小站，站名只有一个字。这里收录了四十七次抵达与离开。",
        cover: "https://example.invalid/cover/smallest_station.jpg",
        score: 8.9,
        tags: &["短篇", "治愈"],
        chapters: CHAPTERS_ONE,
    },
    Book {
        id: "salt_and_letter",
        title: "盐与信",
        author: "沈砚秋",
        intro: "海边的邮局只寄一种信：写给还没发生的事。退回的信堆满了整面墙。",
        cover: "https://example.invalid/cover/salt_and_letter.jpg",
        score: 9.0,
        tags: &["文学", "书信"],
        chapters: CHAPTERS_TWO,
    },
];

// ---------------------------------------------------------------------------
// Host imports
// ---------------------------------------------------------------------------

// Imports provided by the host.
//
// The host registers these under the `fq_novel_v1` module name (see the
// `linker.func_wrap("fq_novel_v1", ...)` calls in
// rust/src/novel_wasm/engine.rs), so the import module must be named exactly
// that - a `fq_novel_v1_invoke` symbol would register under a different
// module and fail to resolve at instantiation time.
//
// The `invoke` operation performs an HTTPS request on the module's behalf;
// the returned length is the size of the reply that `receive` then copies
// into module memory.
//
// This source answers every route from its own corpus and never reaches the
// network, so the two imports are unused. They are still declared because a
// source that does call out needs them, and the host resolves them by module
// and name.
#[link(wasm_import_module = "fq_novel_v1")]
#[allow(dead_code)]
extern "C" {
    fn invoke(operation: i32, pointer: i32, length: i32) -> i32;
    fn receive(pointer: i32, length: i32) -> i32;
}

// ---------------------------------------------------------------------------
// Memory helpers
// ---------------------------------------------------------------------------

/// Allocates `length` bytes and returns the address.
///
/// The host frees this buffer with `novel_free`, so the layout used here must
/// match the one used in `novel_free` exactly.
fn alloc_bytes(length: usize) -> i32 {
    if length == 0 {
        return 0;
    }
    let layout = Layout::from_size_align(length, 1).expect("valid layout");
    // A zero-sized allocation returns a dangling pointer; round the size up so
    // the host's matching free sees the same layout.
    let size = layout.size().max(1);
    let layout = Layout::from_size_align(size, 1).expect("valid layout");
    unsafe { alloc(layout) as i32 }
}

unsafe fn free_bytes(pointer: i32, length: usize) {
    if pointer == 0 || length == 0 {
        return;
    }
    let size = length.max(1);
    if let Ok(layout) = Layout::from_size_align(size, 1) {
        dealloc(pointer as *mut u8, layout);
    }
}

/// Copies a byte slice into module memory and returns its address.
fn write_bytes(bytes: &[u8]) -> i32 {
    let pointer = alloc_bytes(bytes.len());
    if pointer == 0 {
        return 0;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), pointer as *mut u8, bytes.len());
    }
    pointer
}

// ---------------------------------------------------------------------------
// Response building
// ---------------------------------------------------------------------------

/// Builds the reply frame: a 4-byte big-endian status followed by the body.
fn build_frame(status: u16, body: &str) -> Vec<u8> {
    let body = body.as_bytes();
    let mut frame = Vec::with_capacity(4 + body.len());
    frame.extend_from_slice(&status.to_be_bytes());
    frame.extend_from_slice(body);
    frame
}

fn json_response(status: u16, value: Value) -> Vec<u8> {
    build_frame(status, &value.to_string())
}

fn error_response(status: u16, message: &str) -> Vec<u8> {
    json_response(status, json!({ "error": message }))
}

// ---------------------------------------------------------------------------
// Data projection
// ---------------------------------------------------------------------------

fn book_json(book: &Book) -> Value {
    json!({
        "bookId": book.id,
        "title": book.title,
        "author": book.author,
        "intro": book.intro,
        "coverUrl": book.cover,
        "score": book.score,
        "tags": book.tags,
    })
}

fn chapter_json(chapter: &Chapter) -> Value {
    json!({
        "chapterId": chapter.id,
        "title": chapter.title,
        "volumeName": chapter.volume,
    })
}

/// Ranks a book against a search term.
///
/// The score is deliberately simple and deterministic: a title hit outranks an
/// author hit, and a tag hit contributes the least. Ties break on the book
/// id so the ordering never depends on iteration order.
fn match_score(book: &Book, needle: &str) -> Option<f64> {
    let mut score = 0.0f64;
    if book.title.contains(needle) {
        score += 10.0;
    }
    if book.author.contains(needle) {
        score += 6.0;
    }
    if book.intro.contains(needle) {
        score += 2.0;
    }
    for tag in book.tags {
        if tag.contains(needle) {
            score += 3.0;
        }
    }
    if score == 0.0 {
        None
    } else {
        Some(score)
    }
}

fn search_books(needle: &str) -> Vec<&'static Book> {
    let mut hits: Vec<(&'static Book, f64)> = BOOKS
        .iter()
        .filter_map(|book| match_score(book, needle).map(|score| (book, score)))
        .collect();
    // Highest relevance first; the id keeps the order stable for equal scores.
    hits.sort_by(|left, right| {
        right
            .1
            .partial_cmp(&left.1)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| left.0.id.cmp(right.0.id))
    });
    hits.into_iter().map(|(book, _)| book).collect()
}

/// Parses a `cursor` into a page offset.
///
/// The cursor is the decimal index of the first item on the page. A cursor
/// that is not a number is treated as the start of the list rather than an
/// error, so a malformed cursor never breaks paging.
fn parse_cursor(cursor: &str) -> usize {
    cursor.trim().parse::<usize>().unwrap_or(0)
}

fn paginate<'a, T>(items: &'a [T], cursor: &str, page_size: usize) -> (&'a [T], Option<String>) {
    let start = parse_cursor(cursor).min(items.len());
    let end = (start + page_size).min(items.len());
    let next = if end < items.len() {
        Some(end.to_string())
    } else {
        None
    };
    (&items[start..end], next)
}

/// Extracts a query parameter from a raw query string.
///
/// The host passes the query string verbatim; only the first occurrence of a
/// key counts, and a key without `=` has an empty value.
fn query_param(query: &str, key: &str) -> Option<String> {
    for pair in query.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (name, value) = match pair.split_once('=') {
            Some((name, value)) => (name, value),
            None => (pair, ""),
        };
        if name == key {
            return Some(percent_decode(value));
        }
    }
    None
}

/// Decodes the percent escapes the host leaves in query strings.
///
/// `+` is not treated as a space: the host builds the query string itself and
/// never encodes spaces that way, so treating it as a literal keeps a search
/// for "a+b" exact.
fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' && index + 2 < bytes.len() {
            let high = (bytes[index + 1] as char).to_digit(16);
            let low = (bytes[index + 2] as char).to_digit(16);
            if let (Some(high), Some(low)) = (high, low) {
                out.push((high * 16 + low) as u8);
                index += 3;
                continue;
            }
        }
        out.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Splits a path into its non-empty segments.
fn path_segments(path: &str) -> Vec<&str> {
    path.split('/').filter(|part| !part.is_empty()).collect()
}

// ---------------------------------------------------------------------------
// Route handlers
// ---------------------------------------------------------------------------

fn handle_meta() -> Vec<u8> {
    json_response(
        200,
        json!({
            "sourceId": "example_novels",
            "apiVersion": 1,
            "name": "示例书源",
            "capabilities": {
                "home": 1,
                "bookReviews": 1,
                "categories": 1,
                "rankings": 1,
            },
            "channels": [
                { "id": "recommended", "title": "推荐", "kind": "book" },
                { "id": "literature", "title": "文学", "kind": "book" },
                { "id": "suspense", "title": "悬疑", "kind": "book" },
            ],
        }),
    )
}

fn handle_search(query: &str) -> Vec<u8> {
    let needle = query_param(query, "q").unwrap_or_default();
    let trimmed = needle.trim();
    if trimmed.is_empty() {
        return json_response(200, json!({ "items": [], "nextCursor": Value::Null }));
    }
    let hits = search_books(trimmed);
    let (page, next) = paginate(&hits, query_param(query, "cursor").unwrap_or_default().as_str(), 20);
    json_response(
        200,
        json!({
            "items": page.iter().map(|book| book_json(book)).collect::<Vec<_>>(),
            "nextCursor": next,
        }),
    )
}

fn handle_home(channel: &str, query: &str) -> Vec<u8> {
    let filter: Vec<&Book> = match channel {
        "literature" => BOOKS
            .iter()
            .filter(|book| book.tags.contains(&"文学"))
            .collect(),
        "suspense" => BOOKS.iter().filter(|book| book.tags.contains(&"悬疑")).collect(),
        _ => BOOKS.iter().collect(),
    };
    let (page, next) = paginate(&filter, query_param(query, "cursor").unwrap_or_default().as_str(), 20);
    json_response(
        200,
        json!({
            "items": page.iter().map(|book| book_json(book)).collect::<Vec<_>>(),
            "nextCursor": next,
        }),
    )
}

fn handle_book(book_id: &str) -> Vec<u8> {
    match BOOKS.iter().find(|book| book.id == book_id) {
        Some(book) => json_response(200, book_json(book)),
        None => error_response(404, "书籍不存在"),
    }
}

fn handle_chapters(book_id: &str, query: &str) -> Vec<u8> {
    let Some(book) = BOOKS.iter().find(|book| book.id == book_id) else {
        return error_response(404, "书籍不存在");
    };
    let (page, next) = paginate(
        &book.chapters,
        query_param(query, "cursor").unwrap_or_default().as_str(),
        50,
    );
    json_response(
        200,
        json!({
            "items": page.iter().map(|chapter| chapter_json(chapter)).collect::<Vec<_>>(),
            "nextCursor": next,
        }),
    )
}

fn handle_chapter(book_id: &str, chapter_id: &str) -> Vec<u8> {
    let Some(book) = BOOKS.iter().find(|book| book.id == book_id) else {
        return error_response(404, "书籍不存在");
    };
    let Some(chapter) = book.chapters.iter().find(|item| item.id == chapter_id) else {
        return error_response(404, "章节不存在");
    };
    // `paraIndex` is the upstream paragraph number. The reader uses it to
    // match paragraph-level comments, so it is emitted for every paragraph.
    let blocks: Vec<Value> = chapter
        .paragraphs
        .iter()
        .enumerate()
        .map(|(index, text)| {
            json!({
                "type": "paragraph",
                "text": text,
                "paraIndex": index,
            })
        })
        .collect();
    json_response(
        200,
        json!({
            "blocks": blocks,
            "illustrationsChecked": true,
        }),
    )
}

fn handle_reviews(book_id: &str) -> Vec<u8> {
    if !BOOKS.iter().any(|book| book.id == book_id) {
        return error_response(404, "书籍不存在");
    }
    json_response(
        200,
        json!({
            "items": [
                {
                    "id": "r1",
                    "text": "节奏很慢，但读完以后会记得其中某一段。",
                    "userName": "读者甲",
                    "score": 9,
                    "replyCount": 1,
                },
                {
                    "id": "r2",
                    "text": "像是把一个很久以前的傍晚重新走了一遍。",
                    "userName": "读者乙",
                    "score": 8,
                    "replyCount": 0,
                },
            ],
            "totalCount": 2,
        }),
    )
}

fn handle_categories() -> Vec<u8> {
    json_response(
        200,
        json!({
            "tabs": [
                {
                    "id": "genre",
                    "name": "题材",
                    "dims": [],
                    "tiles": [
                        { "name": "文学" },
                        { "name": "悬疑" },
                        { "name": "治愈" },
                        { "name": "现实" },
                    ],
                }
            ],
            "dims": [],
            "tiles": [
                { "name": "文学" },
                { "name": "悬疑" },
                { "name": "治愈" },
                { "name": "现实" },
            ],
        }),
    )
}

fn handle_rankings() -> Vec<u8> {
    json_response(
        200,
        json!({
            "rankId": "example_score",
            "tabs": [
                { "id": "score", "name": "评分榜", "algo": "score" }
            ],
            "categories": [
                { "id": "all", "name": "全部" }
            ],
        }),
    )
}

fn handle_ranking(rank_id: &str) -> Vec<u8> {
    if rank_id != "example_score" {
        return error_response(404, "榜单不存在");
    }
    let mut ranked: Vec<&Book> = BOOKS.iter().collect();
    ranked.sort_by(|left, right| {
        right
            .score
            .partial_cmp(&left.score)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| left.id.cmp(right.id))
    });
    json_response(
        200,
        json!({
            "entries": ranked
                .iter()
                .map(|book| json!({
                    "id": book.id,
                    "title": book.title,
                    "author": book.author,
                    "coverUrl": book.cover,
                    "score": book.score,
                }))
                .collect::<Vec<_>>(),
            "hasMore": false,
        }),
    )
}

/// Routes one request to its handler.
///
/// The route table mirrors the paths in NOVEL_PLUGINS.md. Anything the
/// plugin does not implement answers with 404 rather than a host error, so an
/// unsupported capability degrades cleanly.
fn route(path: &str, query: &str) -> Vec<u8> {
    let segments = path_segments(path);
    match segments.as_slice() {
        ["v1", "meta"] => handle_meta(),
        ["v1", "search"] => handle_search(query),
        ["v1", "home", channel] => handle_home(channel, query),
        ["v1", "categories"] => handle_categories(),
        ["v1", "rankings"] => handle_rankings(),
        ["v1", "rankings", rank_id] => handle_ranking(rank_id),
        ["v1", "books", book_id] => handle_book(book_id),
        ["v1", "books", book_id, "chapters"] => handle_chapters(book_id, query),
        ["v1", "books", book_id, "chapters", chapter_id] => handle_chapter(book_id, chapter_id),
        ["v1", "books", book_id, "reviews"] => handle_reviews(book_id),
        _ => error_response(404, "接口不存在"),
    }
}

// ---------------------------------------------------------------------------
// Exported ABI
// ---------------------------------------------------------------------------

/// Allocates `length` bytes for the host to write a request into.
///
/// The host calls `novel_free` with the same pointer and length afterwards,
/// so the two must agree on the layout.
#[no_mangle]
pub extern "C" fn novel_alloc(length: i32) -> i32 {
    if length <= 0 {
        return 0;
    }
    alloc_bytes(length as usize)
}

/// Releases a buffer previously handed out by `novel_alloc`.
#[no_mangle]
pub extern "C" fn novel_free(pointer: i32, length: i32) {
    if pointer <= 0 || length <= 0 {
        return;
    }
    unsafe { free_bytes(pointer, length as usize) }
}

/// Answers one host request.
///
/// `pointer`/`length` describe a UTF-8 JSON object with `path` and `query`.
/// The return value packs the reply address in the high 32 bits and the reply
/// length in the low 32 bits; the reply starts with a 4-byte big-endian
/// status followed by the JSON body.
#[no_mangle]
pub extern "C" fn novel_request(pointer: i32, length: i32) -> i64 {
    if pointer <= 0 || length <= 0 {
        return 0;
    }
    let mut request_bytes = vec![0u8; length as usize];
    unsafe {
        std::ptr::copy_nonoverlapping(pointer as *const u8, request_bytes.as_mut_ptr(), length as usize);
    }
    let request: Value = match serde_json::from_slice(&request_bytes) {
        Ok(value) => value,
        Err(_) => {
            let frame = error_response(400, "请求参数无效");
            let address = write_bytes(&frame);
            return pack(address, frame.len());
        }
    };
    let path = request.get("path").and_then(Value::as_str).unwrap_or_default();
    let query = request.get("query").and_then(Value::as_str).unwrap_or_default();
    let frame = route(path, query);
    let address = write_bytes(&frame);
    pack(address, frame.len())
}

/// Packs an address and a length into the single i64 the host expects.
fn pack(address: i32, length: usize) -> i64 {
    (((address as u64) << 32) | (length as u64 & 0xffff_ffff)) as i64
}
