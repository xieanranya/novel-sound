//! Plugin-host contract test.
//!
//! Builds a signed plugin package the same way `scripts/package_novel_zip.ps1`
//! does, hands it to the real host runtime, and drives it through the
//! `json-v1` routes. The point is to prove the whole chain at once:
//! manifest validation, Ed25519 verification, module instantiation, the
//! `novel_request` ABI, and the route table.
//!
//! The WebAssembly module is not checked in; the test reads it from
//! `NOVEL_TEST_PLUGIN_WASM` (or the default build path). CI builds the
//! plugin before running this test and points the variable at the artifact.

use std::io::Write;

use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use super::engine::{Runtime, REQUEST_BUDGET};
use super::package;

/// Locates the plugin module the test drives.
///
/// CI builds the plugin with
/// `cargo build --manifest-path plugins/example_novels/Cargo.toml --release
/// --target wasm32-wasip1` and exports `NOVEL_TEST_PLUGIN_WASM`.
fn plugin_module() -> Vec<u8> {
    let path = std::env::var("NOVEL_TEST_PLUGIN_WASM").unwrap_or_else(|_| {
        "rust/target/example_novels/wasm32-wasip1/release/example_novel_source.wasm".to_string()
    });
    let bytes = std::fs::read(&path)
        .unwrap_or_else(|error| panic!("cannot read the plugin module at {path}: {error}"));
    assert!(
        bytes.starts_with(b"\0asm"),
        "the plugin module at {path} is not a WebAssembly binary"
    );
    bytes
}

/// A throwaway Ed25519 key pair for the test.
///
/// `ring` derives a key pair from a seed, so the test never carries a
/// publisher secret in the repository. The seed is a fixed constant on
/// purpose: the signature only has to verify against the public key that the
/// manifest declares, and a fixed seed keeps the package deterministic.
fn test_key_pair(seed: [u8; 32]) -> ring::signature::Ed25519KeyPair {
    ring::signature::Ed25519KeyPair::from_seed_unchecked(&seed)
        .expect("the fixed test seed is a valid Ed25519 seed")
}

/// The manifest the test packages.
fn manifest_for(publisher: &str, module: &[u8]) -> Value {
    json!({
        "manifestVersion": 1,
        "apiVersion": 1,
        "sourceId": "example_novels",
        "name": "示例书源",
        "version": "1.0.0",
        "protocol": "json-v1",
        "httpsHosts": [],
        "publisher": publisher,
        "moduleSha256": hex::encode(Sha256::digest(module)),
    })
}

/// Builds a signed plugin package in memory.
///
/// This mirrors the packaging script: the manifest is serialized once, its
/// exact bytes are signed, and the archive holds the manifest, the signature
/// and the module.
fn signed_package(module: &[u8]) -> Vec<u8> {
    let key_pair = test_key_pair([0x42u8; 32]);
    let publisher = STANDARD.encode(key_pair.public_key().as_ref());
    let manifest_bytes = serde_json::to_vec(&manifest_for(&publisher, module))
        .expect("the manifest serializes");
    let signature = key_pair.sign(&manifest_bytes).expect("the manifest signs");
    build_archive(&manifest_bytes, signature.as_ref(), module)
}

/// Packs the three archive entries.
fn build_archive(manifest_bytes: &[u8], signature: &[u8], module: &[u8]) -> Vec<u8> {
    let mut archive = Vec::new();
    {
        let mut writer = zip::ZipWriter::new(std::io::Cursor::new(&mut archive));
        let options: zip::write::FileOptions<'_, ()> = zip::write::FileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);
        writer.start_file("manifest.json", options).expect("manifest entry");
        writer.write_all(manifest_bytes).expect("manifest bytes");
        writer.start_file("manifest.sig", options).expect("signature entry");
        writer.write_all(signature).expect("signature bytes");
        writer.start_file("source.wasm", options).expect("module entry");
        writer.write_all(module).expect("module bytes");
        writer.finish().expect("the archive closes");
    }
    archive
}

/// Builds a runtime over a signed package.
fn runtime() -> Runtime {
    let module = plugin_module();
    let archive = signed_package(&module);
    let parsed = package::read_package(&archive, false).expect("the package verifies");
    assert_eq!(parsed.manifest.source_id, "example_novels");
    assert_eq!(parsed.manifest.version, "1.0.0");
    assert_eq!(parsed.manifest.protocol, "json-v1");
    Runtime::new(std::env::temp_dir().join("fq-novel-plugin-test"), &parsed)
        .expect("the module instantiates")
}

/// Drives one request and returns the status and the decoded body.
fn request(runtime: &mut Runtime, path: &str, query: &str) -> (u16, Value) {
    let (status, body) = runtime.request("GET", path, query).expect("the request succeeds");
    let value = serde_json::from_slice(&body).expect("the body is JSON");
    (status, value)
}

#[test]
fn the_package_verifies_and_the_module_answers_the_meta_route() {
    let mut runtime = runtime();
    let (status, meta) = request(&mut runtime, "/v1/meta", "");
    assert_eq!(status, 200);
    assert_eq!(meta["sourceId"], "example_novels");
    assert_eq!(meta["apiVersion"], 1);
    assert_eq!(meta["capabilities"]["home"], 1);
    let channels = meta["channels"].as_array().expect("the channel list is an array");
    assert!(!channels.is_empty(), "the source declares at least one channel");
}

#[test]
fn a_package_whose_module_was_tampered_with_is_rejected() {
    let module = plugin_module();
    let mut archive = signed_package(&module);

    // Flip one byte inside the stored module. The manifest digest no longer
    // matches, so the host must refuse the package.
    let position = archive
        .windows(4)
        .position(|window| window == b"source")
        .expect("the module entry name is in the archive")
        + 16;
    archive[position] ^= 0xff;

    let error = package::read_package(&archive, false).expect_err("the tampered package is refused");
    assert!(
        error.contains("签名或模块校验失败"),
        "the rejection names the verification failure, got: {error}"
    );
}

#[test]
fn a_package_signed_by_another_key_is_rejected() {
    let module = plugin_module();

    // The manifest declares one publisher but the signature belongs to
    // another key, so the signature does not verify against the declared
    // publisher.
    let signer = test_key_pair([0x24u8; 32]);
    let declared = test_key_pair([0x42u8; 32]);
    let publisher = STANDARD.encode(declared.public_key().as_ref());
    let manifest_bytes = serde_json::to_vec(&manifest_for(&publisher, &module))
        .expect("the manifest serializes");
    let signature = signer.sign(&manifest_bytes).expect("the manifest signs");
    let archive = build_archive(&manifest_bytes, signature.as_ref(), &module);

    let error = package::read_package(&archive, false).expect_err("the mismatched package is refused");
    assert!(
        error.contains("签名或模块校验失败"),
        "the rejection names the verification failure, got: {error}"
    );
}

#[test]
fn an_archive_with_an_extra_entry_is_rejected() {
    let module = plugin_module();
    let key_pair = test_key_pair([0x42u8; 32]);
    let publisher = STANDARD.encode(key_pair.public_key().as_ref());
    let manifest_bytes = serde_json::to_vec(&manifest_for(&publisher, &module))
        .expect("the manifest serializes");
    let signature = key_pair.sign(&manifest_bytes).expect("the manifest signs");

    let mut archive = Vec::new();
    {
        let mut writer = zip::ZipWriter::new(std::io::Cursor::new(&mut archive));
        let options: zip::write::FileOptions<'_, ()> = zip::write::FileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);
        writer.start_file("manifest.json", options).expect("manifest entry");
        writer.write_all(&manifest_bytes).expect("manifest bytes");
        writer.start_file("manifest.sig", options).expect("signature entry");
        writer.write_all(signature.as_ref()).expect("signature bytes");
        writer.start_file("source.wasm", options).expect("module entry");
        writer.write_all(&module).expect("module bytes");
        writer.start_file("extra.txt", options).expect("extra entry");
        writer.write_all(b"not allowed").expect("extra bytes");
        writer.finish().expect("the archive closes");
    }

    let error = package::read_package(&archive, false).expect_err("the extra entry is refused");
    assert!(
        error.contains("未知条目"),
        "the rejection names the unknown entry, got: {error}"
    );
}

#[test]
fn the_search_route_ranks_a_title_hit_above_an_author_hit() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/search", "q=%E6%B5%B7");
    assert_eq!(status, 200);
    let items = body["items"].as_array().expect("the search returns items");
    assert!(!items.is_empty(), "the corpus matches the query");
    // "海" appears in the title of the first book and in no author's name.
    assert_eq!(items[0]["title"], "慢光之海");
}

#[test]
fn the_search_route_matches_the_author() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/search", "q=%E5%91%A8%E6%9C%AA");
    assert_eq!(status, 200);
    let items = body["items"].as_array().expect("the search returns items");
    assert_eq!(items.len(), 2, "both books by the author match");
    assert!(
        items.iter().all(|item| item["author"] == "周未"),
        "every hit is by the author"
    );
}

#[test]
fn an_empty_search_returns_no_items() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/search", "q=");
    assert_eq!(status, 200);
    assert!(body["items"].as_array().expect("items is an array").is_empty());
    assert!(body["nextCursor"].is_null(), "the last page has no cursor");
}

#[test]
fn the_book_route_returns_the_detail_fields() {
    let mut runtime = runtime();
    let (status, book) = request(&mut runtime, "/v1/books/sea_of_slow_light", "");
    assert_eq!(status, 200);
    assert_eq!(book["title"], "慢光之海");
    assert_eq!(book["author"], "沈砚秋");
    assert!(book["coverUrl"].as_str().expect("a cover url").starts_with("https://"));
}

#[test]
fn an_unknown_book_returns_not_found() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/books/does_not_exist", "");
    assert_eq!(status, 404);
    assert!(body["error"].is_string(), "the error body names the failure");
}

#[test]
fn the_chapter_route_numbers_every_paragraph() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/books/sea_of_slow_light/chapters/c1", "");
    assert_eq!(status, 200);
    let blocks = body["blocks"].as_array().expect("the blocks are an array");
    assert_eq!(blocks.len(), 4);
    for (index, block) in blocks.iter().enumerate() {
        assert_eq!(block["type"], "paragraph");
        assert_eq!(block["paraIndex"], index, "paraIndex matches the position");
    }
    assert_eq!(body["illustrationsChecked"], true);
}

#[test]
fn the_chapter_route_rejects_an_unknown_chapter() {
    let mut runtime = runtime();
    let (status, _) = request(&mut runtime, "/v1/books/sea_of_slow_light/chapters/c99", "");
    assert_eq!(status, 404);
}

#[test]
fn the_chapters_route_lists_the_chapters_in_order() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/books/sea_of_slow_light/chapters", "");
    assert_eq!(status, 200);
    let items = body["items"].as_array().expect("the chapter list is an array");
    assert_eq!(items.len(), 3);
    assert_eq!(items[0]["chapterId"], "c1");
    assert_eq!(items[0]["volumeName"], "第一卷");
}

#[test]
fn an_unknown_route_returns_not_found() {
    let mut runtime = runtime();
    let (status, _) = request(&mut runtime, "/v1/not/a/route", "");
    assert_eq!(status, 404);
}

#[test]
fn the_home_route_filters_by_channel() {
    let mut runtime = runtime();
    let (status, body) = request(&mut runtime, "/v1/home/literature", "");
    assert_eq!(status, 200);
    let items = body["items"].as_array().expect("the home route returns items");
    assert!(!items.is_empty(), "the literature channel has books");
    assert!(
        items.iter().all(|item| {
            item["tags"]
                .as_array()
                .expect("tags is an array")
                .contains(&json!("文学"))
        }),
        "every book on the literature channel carries the tag"
    );
}

#[test]
fn the_host_budget_bounds_a_request() {
    // The host grants every request a fixed budget. A plugin that never
    // returns would trip it, so the budget is part of the contract the
    // plugin is written against.
    assert!(REQUEST_BUDGET.as_secs() >= 5, "the request budget is usable");
}
