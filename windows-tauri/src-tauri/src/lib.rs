use chrono::{Datelike, Local};
use reqwest::header::{ACCEPT, AUTHORIZATION, REFERER, USER_AGENT};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{collections::HashMap, fs, path::PathBuf};
use tauri::{image::Image, menu::{Menu, MenuItem}, tray::TrayIconBuilder, Manager};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
struct AppConfig {
    api_key: String,
    platform_authorization: String,
    refresh_interval_seconds: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct BalanceResponse {
    is_available: bool,
    balance_infos: Vec<BalanceInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct BalanceInfo {
    currency: String,
    total_balance: String,
    granted_balance: String,
    topped_up_balance: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct ModelUsage {
    model: String,
    input_tokens: i64,
    output_tokens: i64,
    total_tokens: i64,
    request_count: i64,
    amount: f64,
    currency: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct DailyUsage {
    date: String,
    label: String,
    total_tokens: i64,
    amount: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct UsageSummary {
    today_tokens: i64,
    today_amount: f64,
    month_tokens: i64,
    month_amount: f64,
    currency: String,
    model_usages: Vec<ModelUsage>,
    daily_usages: Vec<DailyUsage>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
struct Snapshot {
    balance: Option<BalanceResponse>,
    usage: Option<UsageSummary>,
    usage_error: Option<String>,
    last_error: Option<String>,
    last_refresh_at: Option<String>,
}

#[derive(Debug, Default, Clone)]
struct ModelAccumulator {
    input_tokens: i64,
    output_tokens: i64,
    total_tokens: i64,
    request_count: i64,
    amount: f64,
}

#[derive(Debug, Default, Clone)]
struct DayAccumulator {
    total_tokens: i64,
    amount: f64,
}

#[tauri::command]
async fn load_config() -> Result<AppConfig, String> {
    Ok(read_config_or_default())
}

#[tauri::command]
async fn save_config(config: AppConfig) -> Result<(), String> {
    write_config(&config).map_err(|error| error.to_string())
}

#[tauri::command]
async fn refresh_now() -> Result<Snapshot, String> {
    let config = read_config_or_default();
    let mut snapshot = Snapshot::default();

    if config.api_key.trim().is_empty() {
        snapshot.last_error = Some("请先设置 DeepSeek API Key。".to_string());
        snapshot.last_refresh_at = Some(now_text());
        return Ok(snapshot);
    }

    match fetch_balance(&config.api_key).await {
        Ok(balance) => snapshot.balance = Some(balance),
        Err(error) => snapshot.last_error = Some(format!("余额接口请求失败：{error}")),
    }

    match fetch_usage(&config).await {
        Ok(usage) => snapshot.usage = Some(usage),
        Err(error) => snapshot.usage_error = Some(format!("用量接口请求失败：{error}")),
    }

    snapshot.last_refresh_at = Some(now_text());
    Ok(snapshot)
}

#[tauri::command]
async fn read_platform_authorization_from_browser() -> Result<String, String> {
    // LevelDB 文件扫描是阻塞 IO，放到 blocking 线程，避免卡住 Tauri 主运行时。
    tokio::task::spawn_blocking(read_platform_authorization_from_browser_files)
        .await
        .map_err(|error| format!("浏览器读取任务失败：{error}"))?
        .map_err(|error| error.to_string())
}

// 汇总 Chrome/Edge 中扫描到的候选 token，并选择最像 DeepSeek Platform 登录态的一个。
fn read_platform_authorization_from_browser_files() -> anyhow::Result<String> {
    let mut tokens = Vec::new();

    for base in chromium_user_data_bases() {
        for dir in find_leveldb_directories(&base) {
            tokens.extend(scan_leveldb_directory(&dir));
        }
    }

    tokens
        .into_iter()
        .filter(|token| is_likely_platform_user_token(token))
        .max_by_key(|token| platform_token_score(token))
        .ok_or_else(|| anyhow::anyhow!("未从 Chrome/Edge 本地存储读取到 platform.deepseek.com 的 userToken"))
}

// Windows 上 Chrome 和 Edge 的用户数据目录会随安装来源不同落在不同基础路径。
fn chromium_user_data_bases() -> Vec<PathBuf> {
    let mut bases = Vec::new();

    if let Some(local_data) = dirs::data_local_dir() {
        bases.push(local_data.join("Google").join("Chrome").join("User Data"));
        bases.push(local_data.join("Microsoft").join("Edge").join("User Data"));
    }

    if let Some(data_dir) = dirs::data_dir() {
        bases.push(data_dir.join("Google").join("Chrome"));
        bases.push(data_dir.join("Microsoft Edge"));
    }

    bases
}

// localStorage/sessionStorage 最终都存成 LevelDB，只收集这些目录，减少无关文件扫描。
fn find_leveldb_directories(base: &PathBuf) -> Vec<PathBuf> {
    let mut results = Vec::new();
    visit_dirs(base, &mut |path| {
        let path_text = path.to_string_lossy();
        if path.file_name().and_then(|name| name.to_str()) == Some("leveldb")
            && (path_text.contains("Local Storage") || path_text.contains("Session Storage"))
        {
            results.push(path.to_path_buf());
        }
    });
    results
}

fn visit_dirs<F>(dir: &PathBuf, callback: &mut F)
where
    F: FnMut(&PathBuf),
{
    let Ok(entries) = fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            callback(&path);
            visit_dirs(&path, callback);
        }
    }
}

// LevelDB 文件里是二进制混排文本，只读取 ldb/log 并从中提取候选字符串。
fn scan_leveldb_directory(directory: &PathBuf) -> Vec<String> {
    let Ok(entries) = fs::read_dir(directory) else { return Vec::new() };
    let mut tokens = Vec::new();

    for entry in entries.flatten() {
        let path = entry.path();
        let extension = path.extension().and_then(|value| value.to_str()).unwrap_or_default().to_ascii_lowercase();
        if extension != "ldb" && extension != "log" {
            continue;
        }

        if let Ok(data) = fs::read(&path) {
            tokens.extend(extract_tokens_from_leveldb_data(&data));
        }
    }

    tokens
}

// 先确认文件属于 platform.deepseek.com，再围绕 userToken 关键字截取附近的 token 片段。
fn extract_tokens_from_leveldb_data(data: &[u8]) -> Vec<String> {
    if !contains_bytes(data, b"platform.deepseek.com") {
        return Vec::new();
    }

    let mut tokens = Vec::new();
    for needle in [b"userToken".as_slice(), b"Token".as_slice()] {
        let mut start = 0;
        while let Some(index) = find_bytes_from(data, needle, start) {
            tokens.extend(ascii_token_runs_near(data, index, 260, 140));
            start = index + needle.len();
        }
    }

    tokens.sort();
    tokens.dedup();
    tokens
}

// LevelDB 没有直接给出纯 JSON，这里扫描连续的 token 字符串作为候选值。
fn ascii_token_runs_near(data: &[u8], center: usize, forward_window: usize, backward_window: usize) -> Vec<String> {
    let start = center.saturating_sub(backward_window);
    let end = data.len().min(center + forward_window);
    let mut results = Vec::new();
    let mut index = start;

    while index < end {
        while index < end && !is_token_byte(data[index]) {
            index += 1;
        }

        let run_start = index;
        while index < end && is_token_byte(data[index]) {
            index += 1;
        }

        let run_len = index.saturating_sub(run_start);
        if (40..=200).contains(&run_len) {
            if let Ok(token) = String::from_utf8(data[run_start..index].to_vec()) {
                results.push(token);
            }
        }
    }

    results
}

// 候选 token 只允许常见 Base64/Base64URL 字符，过滤掉普通文本和路径。
fn is_token_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'+' | b'-' | b'/' | b'=')
}

fn contains_bytes(data: &[u8], needle: &[u8]) -> bool {
    find_bytes_from(data, needle, 0).is_some()
}

fn find_bytes_from(data: &[u8], needle: &[u8], start: usize) -> Option<usize> {
    if needle.is_empty() || data.len() < needle.len() || start >= data.len() {
        return None;
    }

    (start..=data.len().saturating_sub(needle.len()))
        .find(|&index| &data[index..index + needle.len()] == needle)
}

// 浏览器存储里会混入 JWT、API Key、时间戳等内容，这里做一层保守判断。
fn is_likely_platform_user_token(token: &str) -> bool {
    if token.len() < 40 || token.len() > 200 {
        return false;
    }
    if !token.bytes().all(is_token_byte) {
        return false;
    }

    let lower = token.to_ascii_lowercase();
    if matches!(lower.as_str(), "true" | "false" | "system" | "cny") {
        return false;
    }
    if token.starts_with("eyJ") || token.starts_with("app_") || token.starts_with('/') {
        return false;
    }
    if token.contains("http") || token.contains("META") || token.contains("2025") || token.contains("2026") {
        return false;
    }

    token.contains('+') || token.contains('/') || token.len() >= 60
}

// 多个候选值同时出现时，优先选择长度和字符分布更接近 Platform userToken 的字符串。
fn platform_token_score(token: &str) -> i32 {
    let mut score = 0;
    if token.contains('+') {
        score += 25;
    }
    if token.contains('/') {
        score += 25;
    }
    if (50..=100).contains(&token.len()) {
        score += 35;
    }
    if (40..=120).contains(&token.len()) {
        score += 15;
    }
    if token.starts_with('/') || token.starts_with("eyJ") || token.contains("2025") || token.contains("2026") {
        score -= 100;
    }
    score
}

// 余额接口走 DeepSeek OpenAI 兼容 API 域名，只需要用户的 API Key。
async fn fetch_balance(api_key: &str) -> anyhow::Result<BalanceResponse> {
    let client = reqwest::Client::new();
    let response = client
        .get("https://api.deepseek.com/user/balance")
        .header(AUTHORIZATION, format!("Bearer {}", api_key.trim()))
        .header(ACCEPT, "application/json")
        .send()
        .await?;

    let status = response.status();
    let body = response.text().await?;
    if !status.is_success() {
        anyhow::bail!("HTTP {status}: {body}");
    }

    Ok(serde_json::from_str(&body)?)
}

// 用量页数据需要同时请求 token 数量和费用，再合并成前端展示结构。
async fn fetch_usage(config: &AppConfig) -> anyhow::Result<UsageSummary> {
    let now = Local::now();
    let year = now.year();
    let month = now.month();

    let amount_url = format!("https://platform.deepseek.com/api/v0/usage/amount?month={month}&year={year}");
    let cost_url = format!("https://platform.deepseek.com/api/v0/usage/cost?month={month}&year={year}");

    let amount_json = fetch_platform_json(&amount_url, &config.authorization_for_platform()).await?;
    let cost_json = fetch_platform_json(&cost_url, &config.authorization_for_platform()).await?;

    build_usage_summary(&amount_json, &cost_json)
}

// Platform 接口模拟浏览器请求头，Authorization 优先使用浏览器登录态 token。
async fn fetch_platform_json(url: &str, authorization: &str) -> anyhow::Result<Value> {
    let client = reqwest::Client::new();
    let response = client
        .get(url)
        .header(AUTHORIZATION, authorization)
        .header(ACCEPT, "*/*")
        .header(USER_AGENT, "Mozilla/5.0 (Windows NT 10.0; Win64; x64) DeepSeekMonitor/1.0")
        .header(REFERER, "https://platform.deepseek.com/usage")
        .send()
        .await?;

    let status = response.status();
    let body = response.text().await?;
    if !status.is_success() {
        anyhow::bail!("HTTP {status}: {body}");
    }

    Ok(serde_json::from_str(&body)?)
}

// amount 负责 token 数，cost 负责费用；这里按模型维度和日期维度合并。
fn build_usage_summary(amount_json: &Value, cost_json: &Value) -> anyhow::Result<UsageSummary> {
    let amount_payload = extract_usage_payload(amount_json)?;
    let cost_payload = extract_usage_payload(cost_json)?;

    let today = Local::now().date_naive();
    let today_key = today.format("%Y-%m-%d").to_string();
    let mut models: HashMap<String, ModelAccumulator> = HashMap::new();
    let mut daily: HashMap<String, DayAccumulator> = HashMap::new();

    for record in amount_payload.total {
        let model = record.get("model").and_then(Value::as_str).unwrap_or("Unknown").to_string();
        let tokens = token_breakdown(record);
        let item = models.entry(model).or_default();
        item.input_tokens += tokens.0;
        item.output_tokens += tokens.1;
        item.total_tokens += tokens.2;
        item.request_count += tokens.3;
    }

    for record in cost_payload.total {
        let model = record.get("model").and_then(Value::as_str).unwrap_or("Unknown").to_string();
        models.entry(model).or_default().amount += usage_cost(record);
    }

    for day in amount_payload.days {
        if let Some(date) = day.get("date").and_then(Value::as_str) {
            let tokens = day
                .get("data")
                .and_then(Value::as_array)
                .map(|items| items.iter().map(|item| token_breakdown(item).2).sum())
                .unwrap_or(0);
            daily.entry(date.to_string()).or_default().total_tokens += tokens;
        }
    }

    for day in cost_payload.days {
        if let Some(date) = day.get("date").and_then(Value::as_str) {
            let amount = day
                .get("data")
                .and_then(Value::as_array)
                .map(|items| items.iter().map(usage_cost).sum())
                .unwrap_or(0.0);
            daily.entry(date.to_string()).or_default().amount += amount;
        }
    }

    let mut model_usages: Vec<ModelUsage> = models
        .into_iter()
        .filter(|(_, value)| value.total_tokens > 0 || value.amount > 0.0)
        .map(|(model, value)| ModelUsage {
            model: display_model_name(&model),
            input_tokens: value.input_tokens,
            output_tokens: value.output_tokens,
            total_tokens: value.total_tokens,
            request_count: value.request_count,
            amount: value.amount,
            currency: "CNY".to_string(),
        })
        .collect();

    model_usages.sort_by(|a, b| b.amount.partial_cmp(&a.amount).unwrap_or(std::cmp::Ordering::Equal));

    let daily_usages: Vec<DailyUsage> = (0..7)
        .rev()
        .filter_map(|offset| today.checked_sub_signed(chrono::Duration::days(offset)))
        .map(|date| {
            let key = date.format("%Y-%m-%d").to_string();
            let value = daily.get(&key).cloned().unwrap_or_default();
            DailyUsage {
                date: key,
                label: date.format("%-m/%-d").to_string(),
                total_tokens: value.total_tokens,
                amount: value.amount,
            }
        })
        .collect();

    let today_value = daily.get(&today_key).cloned().unwrap_or_default();
    let month_tokens = daily.values().map(|value| value.total_tokens).sum();
    let month_amount = daily.values().map(|value| value.amount).sum();

    Ok(UsageSummary {
        today_tokens: today_value.total_tokens,
        today_amount: today_value.amount,
        month_tokens,
        month_amount,
        currency: "CNY".to_string(),
        model_usages,
        daily_usages,
    })
}

struct UsagePayload<'a> {
    total: Vec<&'a Value>,
    days: Vec<&'a Value>,
}

// biz_data 可能是对象或数组，统一转换成后续逻辑需要的 total/days 集合。
fn extract_usage_payload(value: &Value) -> anyhow::Result<UsagePayload<'_>> {
    let raw = value
        .get("data")
        .and_then(|data| data.get("biz_data"))
        .ok_or_else(|| anyhow::anyhow!("用量接口缺少 data.biz_data"))?;

    let payload = if raw.is_array() {
        raw.as_array().and_then(|items| items.first()).ok_or_else(|| anyhow::anyhow!("biz_data 为空数组"))?
    } else {
        raw
    };

    let total = payload
        .get("total")
        .and_then(Value::as_array)
        .map(|items| items.iter().collect())
        .unwrap_or_default();

    let days = payload
        .get("days")
        .and_then(Value::as_array)
        .map(|items| items.iter().collect())
        .unwrap_or_default();

    Ok(UsagePayload { total, days })
}

// 输入 token 包含 prompt 与缓存命中/未命中，输出 token 来自 RESPONSE_TOKEN。
fn token_breakdown(record: &Value) -> (i64, i64, i64, i64) {
    let prompt = usage_int(record, "PROMPT_TOKEN");
    let cache_hit = usage_int(record, "PROMPT_CACHE_HIT_TOKEN");
    let cache_miss = usage_int(record, "PROMPT_CACHE_MISS_TOKEN");
    let response = usage_int(record, "RESPONSE_TOKEN");
    let request = usage_int(record, "REQUEST");
    let input = prompt + cache_hit + cache_miss;
    (input, response, input + response, request)
}

fn usage_int(record: &Value, usage_type: &str) -> i64 {
    usage_entry(record, usage_type)
        .and_then(|entry| entry.get("amount"))
        .and_then(|amount| amount.as_str().and_then(|text| text.parse::<f64>().ok()).or_else(|| amount.as_f64()))
        .map(|value| value as i64)
        .unwrap_or(0)
}

fn usage_cost(record: &Value) -> f64 {
    record
        .get("usage")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter(|item| item.get("type").and_then(Value::as_str) != Some("REQUEST"))
                .map(|item| item.get("amount").and_then(|amount| amount.as_str().and_then(|text| text.parse::<f64>().ok()).or_else(|| amount.as_f64())).unwrap_or(0.0))
                .sum()
        })
        .unwrap_or(0.0)
}

fn usage_entry<'a>(record: &'a Value, usage_type: &str) -> Option<&'a Value> {
    record
        .get("usage")
        .and_then(Value::as_array)
        .and_then(|items| items.iter().find(|item| item.get("type").and_then(Value::as_str) == Some(usage_type)))
}

fn display_model_name(raw: &str) -> String {
    match raw {
        "deepseek-v4-pro" => "V4 Pro".to_string(),
        "deepseek-v4-flash" => "V4 Flash".to_string(),
        _ => raw.to_string(),
    }
}

fn now_text() -> String {
    Local::now().format("%H:%M:%S").to_string()
}

fn config_path() -> anyhow::Result<PathBuf> {
    let mut dir = dirs::config_dir().ok_or_else(|| anyhow::anyhow!("无法获取配置目录"))?;
    dir.push("DeepSeekMonitor");
    fs::create_dir_all(&dir)?;
    dir.push("config.json");
    Ok(dir)
}

fn read_config() -> anyhow::Result<AppConfig> {
    let path = config_path()?;
    if !path.exists() {
        return Ok(AppConfig::default_with_interval());
    }
    Ok(normalize_config(serde_json::from_str(&fs::read_to_string(path)?)?))
}

fn read_config_or_default() -> AppConfig {
    read_config().unwrap_or_else(|_| AppConfig::default_with_interval())
}

fn normalize_config(mut config: AppConfig) -> AppConfig {
    if config.refresh_interval_seconds < 60 {
        config.refresh_interval_seconds = 300;
    }
    config
}

// 写入前统一修正异常刷新间隔，避免旧配置或手填配置导致过于频繁的刷新。
fn write_config(config: &AppConfig) -> anyhow::Result<()> {
    let normalized = normalize_config(config.clone());
    fs::write(config_path()?, serde_json::to_string_pretty(&normalized)?)?;
    Ok(())
}

trait DefaultConfig {
    fn default_with_interval() -> Self;
    fn authorization_for_platform(&self) -> String;
}

impl DefaultConfig for AppConfig {
    fn default_with_interval() -> Self {
        Self { api_key: String::new(), platform_authorization: String::new(), refresh_interval_seconds: 300 }
    }

    // 用户可以保存完整 Bearer，也可以只保存 token；请求前统一补齐前缀。
    fn authorization_for_platform(&self) -> String {
        let raw = self.platform_authorization.trim();
        if raw.is_empty() {
            return format!("Bearer {}", self.api_key.trim());
        }
        if raw.to_lowercase().starts_with("bearer ") {
            raw.to_string()
        } else {
            format!("Bearer {raw}")
        }
    }
}

pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            let show = MenuItem::with_id(app, "show", "显示", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "退出", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&show, &quit])?;
            let icon = Image::from_bytes(include_bytes!("../icons/icon.png"))?;

            TrayIconBuilder::new()
                .icon(icon)
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_tray_icon_event(|tray, _event| {
                    if let Some(window) = tray.app_handle().get_webview_window("main") {
                        let _ = window.show();
                        let _ = window.set_focus();
                    }
                })
                .on_menu_event(|app, event| match event.id().as_ref() {
                    "show" => {
                        if let Some(window) = app.get_webview_window("main") {
                            let _ = window.show();
                            let _ = window.set_focus();
                        }
                    }
                    "quit" => app.exit(0),
                    _ => {}
                })
                .build(app)?;

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![load_config, save_config, refresh_now, read_platform_authorization_from_browser])
        .run(tauri::generate_context!())
        .expect("error while running DeepSeek Monitor");
}
