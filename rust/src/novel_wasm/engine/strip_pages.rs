use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ring::hmac;
use serde::Serialize;
use tokio::sync::Semaphore;

use super::*;

const PREFIX: &str = "/src/manga-page/";
const MAX_TICKET: usize = 4096;
const PAGE_BUDGET: Duration = Duration::from_secs(18);
static KEY: Lazy<hmac::Key> =
    Lazy::new(|| hmac::Key::new(hmac::HMAC_SHA256, &rand::random::<[u8; 32]>()));
static DOWNLOADS: Semaphore = Semaphore::const_new(COMIC_DOWNLOAD_CONCURRENCY);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Registration {
    images: Vec<(Vec<String>, usize)>,
    user_agent: String,
    referer: String,
    requested_with: String,
}

#[derive(Serialize, Deserialize)]
struct StripPage {
    urls: Vec<String>,
    strips: usize,
    headers: Vec<(String, String)>,
}

pub(crate) enum StripPageError {
    Invalid,
    Unavailable,
}

pub(super) fn register(hosts: &BTreeSet<String>, input: &[u8]) -> Result<Vec<u8>, i32> {
    let registration: Registration = serde_json::from_slice(input).map_err(|_| -1)?;
    let headers = vec![
        ("user-agent".to_owned(), registration.user_agent),
        ("referer".to_owned(), registration.referer),
        ("x-requested-with".to_owned(), registration.requested_with),
    ];
    if headers.iter().any(|(_, value)| {
        value.len() > 512 || reqwest::header::HeaderValue::from_str(value).is_err()
    }) {
        return Err(-1);
    }
    let pages = registration
        .images
        .into_iter()
        .map(|(urls, strips)| {
            if !(1..=3).contains(&urls.len()) || !matches!(strips, 0 | 2..=20) {
                return Err(-1);
            }
            for url in &urls {
                let address = checked_https_url(url)?;
                if !address.domain().is_some_and(|host| hosts.contains(host)) {
                    return Err(-1);
                }
            }
            sign(&StripPage {
                urls,
                strips,
                headers: headers.clone(),
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
    encode(&json!(pages)).map_err(|_| -1)
}

fn sign(page: &StripPage) -> Result<String, i32> {
    let bytes = serde_json::to_vec(page).map_err(|_| -1)?;
    let payload = URL_SAFE_NO_PAD.encode(&bytes);
    let tag = URL_SAFE_NO_PAD.encode(hmac::sign(&KEY, &bytes));
    let token = format!("{payload}.{tag}");
    if token.len() > MAX_TICKET {
        return Err(-2);
    }
    Ok(format!("{PREFIX}{token}"))
}

fn verify(token: &str) -> Result<(StripPage, String), StripPageError> {
    if token.len() > MAX_TICKET {
        return Err(StripPageError::Invalid);
    }
    let (payload, tag) = token.split_once('.').ok_or(StripPageError::Invalid)?;
    let bytes = URL_SAFE_NO_PAD
        .decode(payload)
        .map_err(|_| StripPageError::Invalid)?;
    let tag = URL_SAFE_NO_PAD
        .decode(tag)
        .map_err(|_| StripPageError::Invalid)?;
    hmac::verify(&KEY, &bytes, &tag).map_err(|_| StripPageError::Invalid)?;
    let page = serde_json::from_slice(&bytes).map_err(|_| StripPageError::Invalid)?;
    let hash = hex::encode(
        Sha256::new()
            .chain_update(b"manga-strip-page/1\0")
            .chain_update(bytes)
            .finalize(),
    );
    Ok((page, hash))
}

fn cached_name(cache: &Path, hash: &str) -> Option<String> {
    ["webp", "jpg", "png", "gif"]
        .into_iter()
        .find_map(|format| {
            let name = format!("img_{hash}.{format}");
            cache.join(&name).is_file().then_some(name)
        })
}

pub(crate) async fn resolve_strip_page(
    cache: &Path,
    token: &str,
) -> Result<String, StripPageError> {
    let (page, hash) = verify(token)?;
    if let Some(name) = cached_name(cache, &hash) {
        return Ok(name);
    }
    let deadline = Instant::now() + PAGE_BUDGET;
    let _permit = tokio::time::timeout(PAGE_BUDGET, DOWNLOADS.acquire())
        .await
        .map_err(|_| StripPageError::Unavailable)?
        .map_err(|_| StripPageError::Unavailable)?;
    if let Some(name) = cached_name(cache, &hash) {
        return Ok(name);
    }
    // Only URLs verified against the plugin manifest at registration can
    // reach this point. The HTTPS client still checks DNS and TLS on each fetch.
    let hosts: BTreeSet<String> = page
        .urls
        .iter()
        .filter_map(|url| checked_https_url(url).ok()?.domain().map(str::to_owned))
        .collect();
    for url in page.urls {
        let bytes = match fetch_strip_image(&hosts, url, &page.headers, page.strips, deadline).await
        {
            Ok(bytes) => bytes,
            Err(-401 | -403 | -429) => break,
            Err(_) => continue,
        };
        let cache = cache.to_path_buf();
        return tokio::task::spawn_blocking(move || cache_image_to(&cache, &bytes, &hash))
            .await
            .map_err(|_| StripPageError::Unavailable)?
            .map_err(|_| StripPageError::Unavailable);
    }
    Err(StripPageError::Unavailable)
}

